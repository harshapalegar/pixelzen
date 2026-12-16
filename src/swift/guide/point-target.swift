import AppKit
import ApplicationServices

struct PointTarget {
	enum Selection: Equatable {
		case element(Int)
		case coordinate(x: Double, y: Double)

		init(element: Int?, coordinate: [Double]?) throws {
			switch (element, coordinate) {
			case (.some, .some):
				throw ControlError(message: "point_at accepts either element or coordinate, but not both.")
			case (.none, .none):
				throw ControlError(message: "point_at needs either element or coordinate.")
			case (.some(let number), .none):
				self = .element(number)
			case (.none, .some(let point)):
				guard point.count == 2, point.allSatisfy(\.isFinite) else {
					throw ControlError(message: "point_at needs coordinate as two finite numbers: [x, y].")
				}
				self = .coordinate(x: point[0], y: point[1])
			}
		}
	}

	struct Step: Decodable {
		let index: Int
		let total: Int
	}

	struct Anchor {
		let ref: AXUIElement
		let window: AXUIElement?
		let label: String
		let kind: String
		let app: String
		var isInMenu = false
		var menu: PointMenu?
	}

	enum Placement: Equatable {
		case onscreen
		case offscreen(edge: RingEdge, windowFrame: CGRect)
	}

	struct Geometry: Equatable {
		/// The actual control frame, before the ring's minimum size is applied.
		let frame: CGRect
		let placement: Placement
		let display: Int

		init(frame: CGRect, visibleArea: CGRect? = nil, displays: [CGRect] = []) {
			self.frame = frame
			if let visibleArea, let edge = PointTarget.edge(of: frame, outside: visibleArea) {
				placement = .offscreen(edge: edge, windowFrame: visibleArea)
				display = PointTarget.displayNumber(for: visibleArea, in: displays)
			} else {
				placement = .onscreen
				display = PointTarget.displayNumber(for: frame, in: displays)
			}
		}

		var ringFrame: CGRect {
			let width = max(24, frame.width)
			let height = max(24, frame.height)
			return CGRect(x: frame.midX - width / 2, y: frame.midY - height / 2, width: width, height: height)
		}
	}

	let selection: Selection
	let geometry: Geometry
	let anchor: Anchor?
	let label: String
	let kind: String
	let app: String
	let caption: String
	let say: String?
	let step: Step?
	let refresh: (() -> Geometry?)?
	var shortcut: String? = nil
	var coordinateWindow: RingWindow? = nil

	var answer: String {
		let target = label.isEmpty ? caption : label
		let first = "Pointing at \"\(Self.oneLine(target))\" (\(Self.oneLine(kind))) in \(Self.oneLine(app))."
		if case .offscreen(let edge, _) = geometry.placement { return first + " " + Self.scrollCaption(edge) + "." }
		if anchor?.isInMenu == true {
			return first + (shortcut.map { " Shortcut: \($0)." } ?? " No keyboard shortcut.")
		}
		return first
	}

	var logLine: String {
		let source: String
		switch selection {
		case .element(let number): source = "element \(number)"
		case .coordinate(let x, let y): source = "coordinate \(x),\(y)"
		}
		return
			"guide: point \(source) \"\(Self.oneLine(label))\" \(Self.oneLine(kind)) in \(Self.oneLine(app)) (display \(geometry.display))"
	}

	static func resolve(
		_ selection: Selection, caption: String, say: String? = nil, step: Step? = nil,
		lists: ControlLists, mapping: ScreenMapping?, displays: [CGRect], hasAccessibility: Bool,
		currentLabel: (UIElements.Element) -> String? = UIElements.currentLabel,
		isPrivateElement: (AXUIElement) -> Bool = UIElements.isInsideSecureField,
		read: @escaping (Anchor, [CGRect]) -> Geometry? = liveGeometry,
		hit: (CGPoint) throws -> Anchor? = liveHit
	) throws -> PointTarget {
		if let step, step.index < 1 || step.index > step.total {
			throw ControlError(message: "point_at needs a step index between 1 and total.")
		}
		let caption = shortenedCaption(caption)
		let anchor: Anchor
		var shortcut: String?
		switch selection {
		case .element(let number):
			guard let (list, element) = lists.find(number) else {
				throw ControlError(
					message: "There's no [\(number)] in the latest lists; call ui_elements to list again.")
			}
			try checkApp(list.app)
			guard element.kind != "password field", !isPrivateElement(element.ref) else {
				throw ControlError(message: "Zen doesn't point into password fields.")
			}
			if element.place != .menu,
				let problem = ControlLists.problem(
					number: number, listed: element.label, isLatestList: lists.isLatest(list), isApproved: false,
					label: { currentLabel(element) }, hasWindow: { true })
			{
				throw ControlError(message: problem)
			}
			let isInMenu = element.place == .menu
			var menu: PointMenu?
			if isInMenu {
				guard let path = PointMenu(item: element.ref, listedPath: element.label) else {
					throw ControlError(message: "That menu item has changed. Call ui_elements again with scope menu.")
				}
				shortcut = MenuShortcut.read(element.ref)
				try path.open(in: list.app)
				menu = path
			}
			anchor = Anchor(
				ref: element.ref, window: isInMenu ? nil : list.window, label: element.label, kind: element.kind,
				app: list.app.localizedName ?? "the app", isInMenu: isInMenu, menu: menu)
		case .coordinate(let x, let y):
			let point = try screenPoint(x: x, y: y, mapping: mapping)
			if let found = try hasAccessibility ? hit(point) : nil {
				anchor = found
			} else {
				let (app, window) = try appAt(point)
				return PointTarget(
					selection: selection,
					geometry: Geometry(
						frame: CGRect(x: point.x - 0.5, y: point.y - 0.5, width: 1, height: 1), displays: displays),
					anchor: nil, label: caption, kind: "screen location",
					app: app, caption: caption, say: say, step: step, refresh: nil, coordinateWindow: window)
			}
		}
		let refresh = { read(anchor, displays) }
		guard let geometry = refresh() else { throw ControlError(message: "That control is gone; list again") }
		return PointTarget(
			selection: selection, geometry: geometry, anchor: anchor, label: anchor.label, kind: anchor.kind,
			app: anchor.app, caption: caption, say: say, step: step, refresh: refresh, shortcut: shortcut)
	}

	static func screenPoint(x: Double, y: Double, mapping: ScreenMapping?) throws -> CGPoint {
		guard let mapping else {
			throw ControlError(message: "Take a screenshot before using coordinate with point_at.")
		}
		let size = mapping.imageSize
		guard x.isFinite, y.isFinite, x >= 0, y >= 0, x < size.width, y < size.height else {
			throw ControlError(message: "That coordinate is outside the latest screenshot.")
		}
		return CGPoint(x: mapping.frame.minX + x / mapping.scale, y: mapping.frame.minY + y / mapping.scale)
	}

	static func shortenedCaption(_ caption: String) -> String {
		let text = oneLine(caption)
		let prefix = text.prefix(60)
		guard prefix.endIndex != text.endIndex else { return text }
		let room = prefix.dropLast()
		if text[prefix.index(before: prefix.endIndex)].isWhitespace { return String(room) + "…" }
		if let space = room.lastIndex(where: \.isWhitespace), space != room.startIndex {
			return room[..<space].trimmingCharacters(in: .whitespaces) + "…"
		}
		return String(room) + "…"
	}

	private static func oneLine(_ text: String) -> String { UIElements.cleaned(text, limit: .max) ?? "" }

	static func scrollCaption(_ edge: RingEdge) -> String {
		switch edge {
		case .top: "Scroll up a little"
		case .bottom: "Scroll down a little"
		case .left: "Scroll left a little"
		case .right: "Scroll right a little"
		}
	}

	private static func edge(of frame: CGRect, outside view: CGRect) -> RingEdge? {
		let above = view.minY - frame.maxY
		let below = frame.minY - view.maxY
		let left = view.minX - frame.maxX
		let right = frame.minX - view.maxX
		return [(above, RingEdge.top), (below, .bottom), (left, .left), (right, .right)]
			.filter { $0.0 >= 0 }.max { $0.0 < $1.0 }?.1
	}

	private static func displayNumber(for frame: CGRect, in displays: [CGRect]) -> Int {
		let center = CGPoint(x: frame.midX, y: frame.midY)
		if let index = displays.firstIndex(where: { $0.contains(center) }) { return index + 1 }
		let overlaps = displays.map { $0.intersection(frame) }
		let best = overlaps.indices.max {
			overlaps[$0].width * overlaps[$0].height < overlaps[$1].width * overlaps[$1].height
		}
		return (best ?? 0) + 1
	}

	private static let frameAttributes = [kAXPositionAttribute, kAXSizeAttribute] as CFArray

	static func frame(of element: AXUIElement) -> CGRect? {
		var values: CFArray?
		let result = AXUIElementCopyMultipleAttributeValues(element, frameAttributes, [], &values)
		let position: AXValue?
		let extent: AXValue?
		if result == .success, let parts = values as? [AnyObject], parts.count == 2,
			parts.allSatisfy({ CFGetTypeID($0) == AXValueGetTypeID() })
		{
			position = (parts[0] as! AXValue)
			extent = (parts[1] as! AXValue)
		} else {
			// Some apps can answer the individual reads but do not implement the combined call.
			guard result != .success, result != .cannotComplete, result != .invalidUIElement else { return nil }
			position = UIElements.attribute(element, kAXPositionAttribute)
			extent = UIElements.attribute(element, kAXSizeAttribute)
		}
		var origin = CGPoint.zero
		var size = CGSize.zero
		guard let position, let extent, AXValueGetValue(position, .cgPoint, &origin),
			AXValueGetValue(extent, .cgSize, &size),
			let frame = UIElements.sane(CGRect(origin: origin, size: size)), !frame.isEmpty
		else { return nil }
		return frame
	}

	// Accessibility reads the control's current frame and the scroll areas that can clip it.
	static func liveGeometry(_ anchor: Anchor, displays: [CGRect]) -> Geometry? {
		guard let frame = frame(of: anchor.ref) else { return nil }
		if anchor.isInMenu { return Geometry(frame: frame, displays: displays) }
		let window: AXUIElement? = UIElements.attribute(anchor.ref, kAXWindowAttribute) ?? anchor.window
		let windowFrame = window.flatMap(Self.frame)
		if window != nil, windowFrame == nil { return nil }
		return geometry(
			frame: frame, windowFrame: windowFrame, clips: clippingAreas(anchor.ref, window: window),
			displays: displays)
	}

	static func clippingAreas(_ element: AXUIElement, window: AXUIElement?) -> [AXUIElement] {
		var clips: [AXUIElement] = []
		var child = element
		for _ in 0..<32 {
			guard let parent: AXUIElement = UIElements.attribute(child, kAXParentAttribute),
				!CFEqual(child, parent), window.map({ !CFEqual($0, parent) }) ?? true
			else { break }
			let role: String? = UIElements.attribute(parent, kAXRoleAttribute)
			if role == kAXScrollAreaRole as String { clips.append(parent) }
			child = parent
		}
		return clips
	}

	static func geometry(
		frame: CGRect, windowFrame: CGRect?, clips: [AXUIElement], displays: [CGRect]
	) -> Geometry {
		var visible = windowFrame
		for clip in clips.compactMap(Self.frame) {
			let intersection = visible?.intersection(clip) ?? clip
			if !intersection.isEmpty { visible = intersection }
		}
		// Multi-display windows use the target's display when it is visible there, otherwise the largest visible part.
		if let area = visible, !displays.isEmpty {
			let center = CGPoint(x: frame.midX, y: frame.midY)
			let onScreen = displays.map { $0.intersection(area) }.filter { !$0.isEmpty }
			visible =
				onScreen.first { $0.contains(center) }
				?? onScreen.max { $0.width * $0.height < $1.width * $1.height }
				?? area
		}
		return Geometry(frame: frame, visibleArea: visible, displays: displays)
	}

	static func liveHit(_ point: CGPoint) throws -> Anchor? {
		let system = AXUIElementCreateSystemWide()
		var element: AXUIElement?
		let status = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element)
		if status == .noValue || status == .notImplemented || status == .apiDisabled { return nil }
		guard status == .success, let element else {
			throw ControlError(message: "Zen couldn't confirm that location; take another screenshot.")
		}
		var pid: pid_t = 0
		guard AXUIElementGetPid(element, &pid) == .success,
			let app = NSRunningApplication(processIdentifier: pid)
		else { return nil }
		try checkApp(app)
		if UIElements.isInsideSecureField(element) {
			throw ControlError(message: "Zen doesn't point into password fields.")
		}
		guard let node = UIElements.readInTree(element) else {
			throw ControlError(message: "Zen couldn't confirm that location; take another screenshot.")
		}
		let label = UIElements.label(of: node)
		if ["AXApplication", "AXWindow", "AXUnknown"].contains(node.role)
			|| (label.isEmpty && ["AXGroup", "AXScrollArea", "AXWebArea"].contains(node.role))
		{
			return nil
		}
		let description: String? = UIElements.attribute(element, kAXRoleDescriptionAttribute)
		let kind = UIElements.kinds[node.subrole ?? ""] ?? UIElements.kinds[node.role] ?? description ?? "control"
		let isInMenu = node.role == "AXMenuItem" || node.role == "AXMenuBarItem"
		return Anchor(
			ref: element, window: isInMenu ? nil : containingWindow(of: element, pid: pid, at: point),
			label: label, kind: kind, app: app.localizedName ?? "the app",
			isInMenu: isInMenu, menu: isInMenu ? PointMenu(item: element) : nil)
	}

	/// The window holding an element found by a hit test. Controls inside a System Settings pane (a remote view from
	/// the pane's extension) may give no AXWindow, and a ring without a window never showed (2026-12-07, the Default
	/// web browser pop-up): then its ancestors, then the app's window under the point.
	static func containingWindow(of element: AXUIElement, pid: pid_t, at point: CGPoint) -> AXUIElement? {
		if let window: AXUIElement = UIElements.attribute(element, kAXWindowAttribute) { return window }
		if let top: AXUIElement = UIElements.attribute(element, kAXTopLevelUIElementAttribute),
			UIElements.attribute(top, kAXRoleAttribute) == "AXWindow"
		{
			return top
		}
		var current = element
		for _ in 0..<40 {
			guard let parent: AXUIElement = UIElements.attribute(current, kAXParentAttribute) else { break }
			if UIElements.attribute(parent, kAXRoleAttribute) == "AXWindow" { return parent }
			current = parent
		}
		let windows: [AXUIElement] = UIElements.attribute(AXUIElementCreateApplication(pid), kAXWindowsAttribute) ?? []
		return windows.first { frame(of: $0)?.contains(point) == true }
	}

	private static func checkApp(_ app: NSRunningApplication) throws {
		if NeverLookAt.contains(bundleID: app.bundleIdentifier, owner: app.localizedName) {
			throw ControlError(message: "PixelZen is set never to look at \(app.localizedName ?? "this app").")
		}
	}

	private static func appAt(_ point: CGPoint) throws -> (String, RingWindow?) {
		guard let window = window(at: point, in: RingWindow.onScreen() ?? []) else {
			return ("the current screen", nil)
		}
		let app = NSRunningApplication(processIdentifier: window.pid)
		guard !NeverLookAt.contains(bundleID: app?.bundleIdentifier, owner: window.owner) else {
			throw ControlError(message: "PixelZen is set never to look at \(window.owner).")
		}
		if let app { try checkApp(app) }
		return (app?.localizedName ?? window.owner, window)
	}

	/// The app window under a point, front to back. The Dock keeps a see-through full-screen window at the dock level
	/// (with Stage Manager on, and on some Macs without it), and the menu bar sits above it: neither is what's there.
	static func window(at point: CGPoint, in windows: [RingWindow]) -> RingWindow? {
		windows.first { $0.layer < RingWindow.dockLevel && $0.frame.contains(point) }
	}
}
