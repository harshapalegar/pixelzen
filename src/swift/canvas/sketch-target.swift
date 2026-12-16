import AppKit
import ApplicationServices

/// Decoded payload of a `sketch` tool call (src/typescript/control.ts).
struct SketchInput: Equatable, Sendable {
	struct Target: Decodable, Equatable, Sendable {
		var element: Int?
		var coordinate: [Double]?
		var region: [Double]?
	}

	struct Shape: Decodable, Equatable, Sendable {
		var shape: String
		var target: Target?
		var from: Target?
		var to: Target?
		var n: Int?
		var text: String?
		var points: [[Double]]?
		var title: String?
		var body: String?
		var say: Int?
	}
}

/// Validates and resolves `sketch` targets into anchored frames and laid-out `CanvasDrawing`s
/// (docs/zen/SKETCH-PLAN.md §1, package S1). Mirrors `PointTarget` for element lookup, screenshot coordinate mapping,
/// `NeverLookAt` apps and password-field refusal.
enum SketchTarget {
	static let maxShapes = 8
	static let coordinateBoxSize: CGFloat = 24

	enum Selection: Equatable, Sendable {
		case element(Int)
		case coordinate(x: Double, y: Double)
		case region(x: Double, y: Double, width: Double, height: Double)

		init(from input: SketchInput.Target, field: String = "target") throws {
			let count =
				(input.element != nil ? 1 : 0) + (input.coordinate != nil ? 1 : 0) + (input.region != nil ? 1 : 0)
			if count == 0 {
				throw ControlError(message: "sketch \(field) needs one of element, coordinate or region.")
			}
			if count > 1 {
				throw ControlError(message: "sketch \(field) accepts only one of element, coordinate or region.")
			}
			if let number = input.element {
				guard number >= 1 else {
					throw ControlError(message: "sketch \(field) element must be a positive integer.")
				}
				self = .element(number)
			} else if let point = input.coordinate {
				guard point.count == 2, point.allSatisfy(\.isFinite) else {
					throw ControlError(message: "sketch \(field) coordinate needs [x, y] as two finite numbers.")
				}
				self = .coordinate(x: point[0], y: point[1])
			} else if let rect = input.region {
				guard rect.count == 4, rect.allSatisfy(\.isFinite), rect[2] > 0, rect[3] > 0 else {
					throw ControlError(
						message: "sketch \(field) region needs [x, y, width, height] with positive width and height.")
				}
				self = .region(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
			} else {
				throw ControlError(message: "sketch \(field) needs one of element, coordinate or region.")
			}
		}
	}

	/// How a resolved shape stays attached to the live screen while visible (consumed by `SketchSession`).
	enum Anchor {
		/// Accessibility element (tracked through `RingFrameReader` + `RingTracker`).
		case element(PointTarget)
		/// Screen coordinate inside a window (tracked through `RingFrameReader` + `PatchTracker` / window frame).
		case coordinate(PointTarget)
		/// Rectangle inside a window (follows the window's frame, hides when covered or on another Space).
		case region(rect: CGRect, window: RingWindow?)
		/// Freehand path inside a window (translates with the window's frame).
		case path(points: [CGPoint], window: RingWindow?)
	}

	struct ResolvedTarget {
		let frame: CGRect
		let anchor: Anchor
		let label: String
		let app: String
		let displayFrame: CGRect
		let windowID: CGWindowID?
	}

	struct ResolvedShape {
		let index: Int
		let shape: SketchShape
		let target: ResolvedTarget
		let to: ResolvedTarget?
		let say: Int?
		let style: CanvasStyle
		let colour: CanvasColour
		let seed: UInt64
		let drawing: CanvasDrawing
		let description: String

		var placement: SketchPlacement {
			SketchPlacement(
				target: target.frame, to: to?.frame, screen: target.displayFrame, style: style, colour: colour,
				seed: seed)
		}
	}

	struct ResolvedSketch {
		let shapes: [ResolvedShape]
		let caption: String?
		let add: Bool
		let displayFrame: CGRect
		let answer: String
		let logLine: String
	}

	/// True when any shape in `shapes` references an accessibility `element` number.
	static func needsAccessibility(_ shapes: [SketchInput.Shape]) -> Bool {
		shapes.contains { $0.target?.element != nil || $0.from?.element != nil || $0.to?.element != nil }
	}

	/// Maps a screenshot pixel `[x, y]` to a global screen point using `mapping`'s scale.
	static func screenPoint(x: Double, y: Double, mapping: ScreenMapping?) throws -> CGPoint {
		guard let mapping else {
			throw ControlError(message: "Take a screenshot before using coordinate with sketch.")
		}
		let size = mapping.imageSize
		guard x.isFinite, y.isFinite, x >= 0, y >= 0, x < size.width, y < size.height else {
			throw ControlError(message: "That coordinate is outside the latest screenshot.")
		}
		return CGPoint(x: mapping.frame.minX + x / mapping.scale, y: mapping.frame.minY + y / mapping.scale)
	}

	/// Maps a screenshot rectangle `[x, y, width, height]` to global screen points using `mapping`'s scale.
	static func screenRect(x: Double, y: Double, width: Double, height: Double, mapping: ScreenMapping?) throws
		-> CGRect
	{
		guard let mapping else {
			throw ControlError(message: "Take a screenshot before using region with sketch.")
		}
		let size = mapping.imageSize
		guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0,
			x >= 0, y >= 0, x + width <= size.width, y + height <= size.height
		else {
			throw ControlError(message: "That region is outside the latest screenshot.")
		}
		return CGRect(
			x: mapping.frame.minX + x / mapping.scale,
			y: mapping.frame.minY + y / mapping.scale,
			width: width / mapping.scale,
			height: height / mapping.scale)
	}

	/// Small target square centred on a bare screen coordinate (matching `SketchPlacement.target`).
	static func coordinateFrame(around point: CGPoint) -> CGRect {
		CGRect(
			x: point.x - coordinateBoxSize / 2,
			y: point.y - coordinateBoxSize / 2,
			width: coordinateBoxSize,
			height: coordinateBoxSize)
	}

	/// Resolves all shapes in a `sketch` call, lays them out with `SketchLayout`, and builds the engine reply.
	static func resolve(
		shapes inputs: [SketchInput.Shape],
		caption: String?,
		add: Bool,
		lists: ControlLists,
		mapping: ScreenMapping?,
		displays: [CGRect],
		hasAccessibility: Bool,
		reduceMotion: Bool = false,
		style: CanvasStyle = .ink,
		seedBase: UInt64 = UInt64.random(in: 1...UInt64.max),
		currentLabel: (UIElements.Element) -> String? = UIElements.currentLabel,
		isPrivateElement: (AXUIElement) -> Bool = UIElements.isInsideSecureField,
		read: @escaping (PointTarget.Anchor, [CGRect]) -> PointTarget.Geometry? = PointTarget.liveGeometry,
		hit: (CGPoint) throws -> PointTarget.Anchor? = PointTarget.liveHit,
		windowAt: (CGPoint) throws -> (app: String, window: RingWindow?) = liveWindowAt
	) throws -> ResolvedSketch {
		guard !inputs.isEmpty else {
			throw ControlError(message: "sketch needs 1 to \(maxShapes) shapes.")
		}
		guard inputs.count <= maxShapes else {
			throw ControlError(message: "sketch accepts at most \(maxShapes) shapes at once.")
		}

		struct Parsed {
			let index: Int
			let shape: SketchShape
			let target: ResolvedTarget
			let to: ResolvedTarget?
			let say: Int?
		}

		var parsed: [Parsed] = []
		parsed.reserveCapacity(inputs.count)

		for (index, input) in inputs.enumerated() {
			let number = index + 1
			if let say = input.say, say < 0 {
				throw ControlError(message: "sketch shape \(number) say must be a non-negative sentence index.")
			}

			let kind: SketchShape
			let target: ResolvedTarget
			var toTarget: ResolvedTarget?

			switch input.shape {
			case "circle", "box", "underline", "highlight", "bracket", "number", "label", "card":
				guard input.from == nil else {
					throw ControlError(message: "sketch shape \(number) (\(input.shape)) uses target, not from.")
				}
				guard let rawTarget = input.target else {
					throw ControlError(
						message: "sketch shape \(number) (\(input.shape)) needs target (element, coordinate or region)."
					)
				}
				let selection = try Selection(from: rawTarget, field: "shape \(number) target")
				target = try resolveSelection(
					selection, lists: lists, mapping: mapping, displays: displays,
					hasAccessibility: hasAccessibility, currentLabel: currentLabel,
					isPrivateElement: isPrivateElement, read: read, hit: hit, windowAt: windowAt)
				switch input.shape {
				case "circle": kind = .circle
				case "box": kind = .box
				case "underline": kind = .underline
				case "highlight": kind = .highlight
				case "bracket": kind = .bracket
				case "number":
					guard let n = input.n, n >= 1 else {
						throw ControlError(message: "sketch shape \(number) (number) needs a positive integer n.")
					}
					kind = .number(n)
				case "label":
					guard let text = input.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
						throw ControlError(message: "sketch shape \(number) (label) needs non-empty text.")
					}
					kind = .label(text)
				case "card":
					guard let title = input.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
						throw ControlError(message: "sketch shape \(number) (card) needs a non-empty title.")
					}
					kind = .card(title: title, body: input.body ?? "")
				default:
					throw ControlError(message: "sketch shape \(number) has unknown shape \"\(input.shape)\".")
				}

			case "arrow":
				if input.target != nil, input.from != nil {
					throw ControlError(
						message: "sketch shape \(number) (arrow) accepts either target or from, not both.")
				}
				guard let rawStart = input.target ?? input.from else {
					throw ControlError(message: "sketch shape \(number) (arrow) needs target (or from) and to.")
				}
				guard let rawTo = input.to else {
					throw ControlError(message: "sketch shape \(number) (arrow) needs to.")
				}
				let startSelection = try Selection(from: rawStart, field: "shape \(number) target")
				let endSelection = try Selection(from: rawTo, field: "shape \(number) to")
				target = try resolveSelection(
					startSelection, lists: lists, mapping: mapping, displays: displays,
					hasAccessibility: hasAccessibility, currentLabel: currentLabel,
					isPrivateElement: isPrivateElement, read: read, hit: hit, windowAt: windowAt)
				toTarget = try resolveSelection(
					endSelection, lists: lists, mapping: mapping, displays: displays,
					hasAccessibility: hasAccessibility, currentLabel: currentLabel,
					isPrivateElement: isPrivateElement, read: read, hit: hit, windowAt: windowAt)
				kind = .arrow

			case "path":
				guard input.from == nil else {
					throw ControlError(message: "sketch shape \(number) (path) uses points, not from.")
				}
				guard let rawPoints = input.points, rawPoints.count >= 2 else {
					throw ControlError(message: "sketch shape \(number) (path) needs at least two [x, y] points.")
				}
				var screenPoints: [CGPoint] = []
				screenPoints.reserveCapacity(rawPoints.count)
				for pair in rawPoints {
					guard pair.count == 2 else {
						throw ControlError(message: "sketch shape \(number) (path) points must be [x, y] pairs.")
					}
					screenPoints.append(try screenPoint(x: pair[0], y: pair[1], mapping: mapping))
				}
				let sampleIndices = pathPrivacySampleIndices(count: screenPoints.count)
				var firstWindow: (app: String, window: RingWindow?)?
				for idx in sampleIndices {
					let pt = screenPoints[idx]
					if hasAccessibility { _ = try hit(pt) }
					let found = try windowAt(pt)
					if firstWindow == nil { firstWindow = found }
				}
				let bounds = pathBounds(screenPoints)
				let screen = displayFrame(for: bounds, in: displays, fallback: mapping?.frame)
				if let rawTarget = input.target {
					let selection = try Selection(from: rawTarget, field: "shape \(number) target")
					let resolved = try resolveSelection(
						selection, lists: lists, mapping: mapping, displays: displays,
						hasAccessibility: hasAccessibility, currentLabel: currentLabel,
						isPrivateElement: isPrivateElement, read: read, hit: hit, windowAt: windowAt)
					target = ResolvedTarget(
						frame: bounds,
						anchor: .path(points: screenPoints, window: firstWindow?.window),
						label: resolved.label,
						app: resolved.app,
						displayFrame: screen,
						windowID: firstWindow?.window?.id ?? resolved.windowID)
				} else {
					target = ResolvedTarget(
						frame: bounds,
						anchor: .path(points: screenPoints, window: firstWindow?.window),
						label: "",
						app: firstWindow?.app ?? "the current screen",
						displayFrame: screen,
						windowID: firstWindow?.window?.id)
				}
				kind = .path(screenPoints)

			default:
				throw ControlError(message: "sketch shape \(number) has unknown shape \"\(input.shape)\".")
			}

			parsed.append(Parsed(index: index, shape: kind, target: target, to: toTarget, say: input.say))
		}

		// Lay each shape out, passing the other shapes' targets as `avoid`.
		var resolvedShapes: [ResolvedShape] = []
		resolvedShapes.reserveCapacity(parsed.count)

		for item in parsed {
			var avoid: [CGRect] = []
			for other in parsed where other.index != item.index {
				avoid.append(other.target.frame)
				if let otherTo = other.to { avoid.append(otherTo.frame) }
			}
			let colour = defaultColour(for: item.shape)
			let seed = seedBase &+ UInt64(item.index + 1) &* 0x9E37_79B9_7F4A_7C15
			let placement = SketchPlacement(
				target: item.target.frame,
				to: item.to?.frame,
				screen: item.target.displayFrame,
				avoid: avoid,
				style: style,
				colour: colour,
				seed: seed,
				reduceMotion: reduceMotion)
			var drawing = SketchLayout.drawing(for: item.shape, at: placement)
			drawing.accessibilityLabel = accessibilityLabel(
				for: item.shape, targetLabel: item.target.label, toLabel: item.to?.label)
			let description = shapeDescription(
				for: item.shape, targetLabel: item.target.label, toLabel: item.to?.label)
			resolvedShapes.append(
				ResolvedShape(
					index: item.index,
					shape: item.shape,
					target: item.target,
					to: item.to,
					say: item.say,
					style: style,
					colour: colour,
					seed: seed,
					drawing: drawing,
					description: description))
		}

		let descriptions = resolvedShapes.map(\.description)
		let primaryDisplay =
			resolvedShapes.first?.target.displayFrame
			?? mapping?.frame
			?? displays.first
			?? CGRect(x: 0, y: 0, width: 1440, height: 900)
		let cleanCaption = caption.map { PointTarget.shortenedCaption($0) }.flatMap { $0.isEmpty ? nil : $0 }

		return ResolvedSketch(
			shapes: resolvedShapes,
			caption: cleanCaption,
			add: add,
			displayFrame: primaryDisplay,
			answer: answer(for: descriptions),
			logLine: logLine(for: descriptions))
	}

	/// Default Zen palette colour for a shape: warm sun highlighter for `.highlight`, sky accent for everything else.
	static func defaultColour(for shape: SketchShape) -> CanvasColour {
		if case .highlight = shape { return .sun }
		return .sky
	}

	/// Specific VoiceOver description for a shape ("Circle around Inspector", "Arrow from Inspector to Timeline").
	static func accessibilityLabel(for shape: SketchShape, targetLabel: String, toLabel: String?) -> String {
		let target = cleanedLabel(targetLabel)
		let dest = toLabel.map(cleanedLabel) ?? ""
		switch shape {
		case .circle: return target.isEmpty ? "Circle" : "Circle around \(target)"
		case .box: return target.isEmpty ? "Box" : "Box around \(target)"
		case .underline: return target.isEmpty ? "Underline" : "Underline under \(target)"
		case .highlight: return target.isEmpty ? "Highlight" : "Highlight on \(target)"
		case .arrow:
			if !target.isEmpty, !dest.isEmpty { return "Arrow from \(target) to \(dest)" }
			if !dest.isEmpty { return "Arrow to \(dest)" }
			if !target.isEmpty { return "Arrow from \(target)" }
			return "Arrow"
		case .bracket: return target.isEmpty ? "Bracket" : "Bracket beside \(target)"
		case .number(let n): return target.isEmpty ? "Number \(n)" : "Number \(n) on \(target)"
		case .label(let text):
			let cleaned = cleanedLabel(text)
			if cleaned.isEmpty { return target.isEmpty ? "Label" : "Label on \(target)" }
			return target.isEmpty ? "Label: \(cleaned)" : "Label \"\(cleaned)\" on \(target)"
		case .path: return "Path"
		case .card(let title, let body):
			let cleanTitle = cleanedLabel(title)
			let cleanBody = cleanedLabel(body)
			if !cleanTitle.isEmpty, !cleanBody.isEmpty { return "Card: \(cleanTitle) — \(cleanBody)" }
			if !cleanTitle.isEmpty { return "Card: \(cleanTitle)" }
			return cleanBody.isEmpty ? "Card" : "Card: \(cleanBody)"
		}
	}

	/// Short phrase per shape for tool results and logs (`circle around "Inspector"`, `arrow to "Timeline"`).
	static func shapeDescription(for shape: SketchShape, targetLabel: String, toLabel: String?) -> String {
		let target = cleanedLabel(targetLabel)
		let dest = toLabel.map(cleanedLabel) ?? ""
		switch shape {
		case .circle: return target.isEmpty ? "circle" : "circle around \"\(target)\""
		case .box: return target.isEmpty ? "box" : "box around \"\(target)\""
		case .underline: return target.isEmpty ? "underline" : "underline under \"\(target)\""
		case .highlight: return target.isEmpty ? "highlight" : "highlight on \"\(target)\""
		case .arrow:
			if !target.isEmpty, !dest.isEmpty { return "arrow from \"\(target)\" to \"\(dest)\"" }
			if !dest.isEmpty { return "arrow to \"\(dest)\"" }
			if !target.isEmpty { return "arrow from \"\(target)\"" }
			return "arrow"
		case .bracket: return target.isEmpty ? "bracket" : "bracket beside \"\(target)\""
		case .number(let n): return target.isEmpty ? "number \(n)" : "number \(n) on \"\(target)\""
		case .label(let text):
			let cleaned = cleanedLabel(text)
			return cleaned.isEmpty ? "label" : "label \"\(cleaned)\""
		case .path: return "path"
		case .card(let title, _):
			let cleaned = cleanedLabel(title)
			return cleaned.isEmpty ? "card" : "card \"\(cleaned)\""
		}
	}

	static func answer(for descriptions: [String]) -> String {
		let count = descriptions.count
		return "Drew \(count) shape\(count == 1 ? "" : "s"): \(descriptions.joined(separator: ", "))."
	}

	static func logLine(for descriptions: [String]) -> String {
		let count = descriptions.count
		return "sketch: drew \(count) shape\(count == 1 ? "" : "s") (\(descriptions.joined(separator: ", ")))"
	}

	// MARK: - Selection resolution

	private static func resolveSelection(
		_ selection: Selection,
		lists: ControlLists,
		mapping: ScreenMapping?,
		displays: [CGRect],
		hasAccessibility: Bool,
		currentLabel: (UIElements.Element) -> String?,
		isPrivateElement: (AXUIElement) -> Bool,
		read: @escaping (PointTarget.Anchor, [CGRect]) -> PointTarget.Geometry?,
		hit: (CGPoint) throws -> PointTarget.Anchor?,
		windowAt: (CGPoint) throws -> (app: String, window: RingWindow?)
	) throws -> ResolvedTarget {
		switch selection {
		case .element(let number):
			let resolved = try PointTarget.resolve(
				.element(number), caption: "", lists: lists, mapping: mapping, displays: displays,
				hasAccessibility: hasAccessibility, currentLabel: currentLabel,
				isPrivateElement: isPrivateElement, read: read, hit: hit)
			let screen = displayFrame(for: resolved.geometry.frame, in: displays, fallback: mapping?.frame)
			return ResolvedTarget(
				frame: resolved.geometry.frame,
				anchor: .element(resolved),
				label: resolved.label,
				app: resolved.app,
				displayFrame: screen,
				windowID: resolved.anchor.flatMap(windowID(for:)))

		case .coordinate(let x, let y):
			let point = try screenPoint(x: x, y: y, mapping: mapping)
			if let anchor = try hasAccessibility ? hit(point) : nil,
				let geometry = read(anchor, displays)
			{
				let resolved = PointTarget(
					selection: .coordinate(x: x, y: y),
					geometry: geometry,
					anchor: anchor,
					label: anchor.label,
					kind: anchor.kind,
					app: anchor.app,
					caption: anchor.label,
					say: nil,
					step: nil,
					refresh: { read(anchor, displays) })
				let screen = displayFrame(for: geometry.frame, in: displays, fallback: mapping?.frame)
				return ResolvedTarget(
					frame: geometry.frame,
					anchor: .element(resolved),
					label: anchor.label,
					app: anchor.app,
					displayFrame: screen,
					windowID: windowID(for: anchor))
			}
			let (app, window) = try windowAt(point)
			let box = coordinateFrame(around: point)
			let geometry = PointTarget.Geometry(frame: box, displays: displays)
			let resolved = PointTarget(
				selection: .coordinate(x: x, y: y),
				geometry: geometry,
				anchor: nil,
				label: "",
				kind: "screen location",
				app: app,
				caption: "",
				say: nil,
				step: nil,
				refresh: nil,
				coordinateWindow: window)
			let screen = displayFrame(for: box, in: displays, fallback: mapping?.frame)
			return ResolvedTarget(
				frame: box,
				anchor: .coordinate(resolved),
				label: "",
				app: app,
				displayFrame: screen,
				windowID: window?.id)

		case .region(let x, let y, let width, let height):
			let rect = try screenRect(x: x, y: y, width: width, height: height, mapping: mapping)
			let probes = regionPrivacyProbes(in: rect)
			var primary: (app: String, window: RingWindow?)?
			for probe in probes {
				if hasAccessibility { _ = try hit(probe) }
				let found = try windowAt(probe)
				if primary == nil { primary = found }
			}
			let screen = displayFrame(for: rect, in: displays, fallback: mapping?.frame)
			return ResolvedTarget(
				frame: rect,
				anchor: .region(rect: rect, window: primary?.window),
				label: "",
				app: primary?.app ?? "the current screen",
				displayFrame: screen,
				windowID: primary?.window?.id)
		}
	}

	private static func windowID(for anchor: PointTarget.Anchor) -> CGWindowID? {
		guard !anchor.isInMenu else { return nil }
		let axWindow: AXUIElement? = UIElements.attribute(anchor.ref, kAXWindowAttribute) ?? anchor.window
		guard let axWindow else { return nil }
		if let number: CGWindowID = UIElements.attribute(axWindow, "AXWindowNumber") { return number }
		var pid: pid_t = 0
		guard AXUIElementGetPid(anchor.ref, &pid) == .success,
			let frame = PointTarget.frame(of: axWindow),
			let windows = RingWindow.onScreen()
		else { return nil }
		return RingWindow.windowID(for: frame, pid: pid, from: windows)
	}

	static func liveWindowAt(_ point: CGPoint) throws -> (app: String, window: RingWindow?) {
		guard let window = PointTarget.window(at: point, in: RingWindow.onScreen() ?? []) else {
			return ("the current screen", nil)
		}
		let app = NSRunningApplication(processIdentifier: window.pid)
		if NeverLookAt.contains(bundleID: app?.bundleIdentifier, owner: window.owner)
			|| NeverLookAt.contains(bundleID: app?.bundleIdentifier, owner: app?.localizedName)
		{
			throw ControlError(message: "PixelZen is set never to look at \(app?.localizedName ?? window.owner).")
		}
		return (app?.localizedName ?? window.owner, window)
	}

	private static func regionPrivacyProbes(in rect: CGRect) -> [CGPoint] {
		let center = CGPoint(x: rect.midX, y: rect.midY)
		guard rect.width >= 8, rect.height >= 8 else { return [center] }
		let inset = rect.insetBy(dx: min(4, rect.width / 4), dy: min(4, rect.height / 4))
		return [
			center,
			CGPoint(x: inset.minX, y: inset.minY),
			CGPoint(x: inset.maxX, y: inset.minY),
			CGPoint(x: inset.minX, y: inset.maxY),
			CGPoint(x: inset.maxX, y: inset.maxY),
		]
	}

	private static func pathPrivacySampleIndices(count: Int) -> [Int] {
		guard count > 1 else { return count == 1 ? [0] : [] }
		let limit = min(count, 12)
		if limit == count { return Array(0..<count) }
		return (0..<limit).map { i in (i * (count - 1)) / (limit - 1) }
	}

	private static func pathBounds(_ points: [CGPoint]) -> CGRect {
		var rect = CGRect.null
		for pt in points { rect = rect.union(CGRect(origin: pt, size: .zero)) }
		guard !rect.isNull else { return .zero }
		let width = max(coordinateBoxSize, rect.width)
		let height = max(coordinateBoxSize, rect.height)
		return CGRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
	}

	private static func displayFrame(for rect: CGRect, in displays: [CGRect], fallback: CGRect?) -> CGRect {
		if let index = CanvasGeometry.display(for: rect, among: displays) {
			return displays[index]
		}
		return fallback ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
	}

	private static func cleanedLabel(_ text: String) -> String {
		UIElements.cleaned(text, limit: .max) ?? ""
	}
}
