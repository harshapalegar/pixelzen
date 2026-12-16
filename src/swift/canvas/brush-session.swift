import AppKit

/// One ⌥⌃ brush, from the reveal until it has faded (docs/zen/SKETCH-PLAN.md §2). It samples the pointer at the
/// screen's refresh rate and draws, on the canvas's `brush` layer:
///
/// - the ribbon: the last 0.7 s of the pointer's path, fading behind it (`ribbon`, B2);
/// - the tip: a soft dot at the pointer, so people watching can find it when it stops;
/// - the spotlight: after a 0.4 s rest, a soft ring around the control under the pointer (or a circle);
/// - snaps: a finished gesture (a loop, an underline, a flick) drawn clean for 2 s (`recognise`, B3).
///
/// The brush never listens and never takes a click. When it ends, the ribbon is left to fade, then the link stops and
/// the canvas closes its panel: nothing runs between brushes.
@MainActor final class BrushSession {
	typealias Ribbon = (_ samples: [BrushSample], _ now: TimeInterval, _ style: CanvasStyle, _ colour: CanvasColour) ->
		CanvasDrawing
	typealias Recognise = (_ stroke: [BrushSample]) -> BrushSnap?

	static let fadeSeconds = 0.7
	static let restSeconds = 0.4
	/// A pause this long ends a stroke: what was drawn since the last pause is checked for a gesture.
	static let strokePauseSeconds = 0.25
	static let snapSeconds = 2.0
	static let tipRadius: CGFloat = 9

	private let canvas: CanvasDrawingSurface
	private let settings: () -> BrushSettings
	private let ribbon: Ribbon
	private let recognise: Recognise?
	private let control: (CGPoint) -> BrushControl?
	private let pointer: () -> CGPoint?
	private let isReducedMotion: () -> Bool
	private let clock: () -> TimeInterval

	private(set) var isActive = false
	private(set) var isLocked = false
	/// The ribbon's samples (the last `fadeSeconds`).
	private var samples: [BrushSample] = []
	/// The current stroke since the last pause, for gestures.
	private var stroke: [BrushSample] = []
	private var lastMoveAt: TimeInterval = 0
	private var isSpotlit = false
	private var snapCount = 0
	private var displayLink: CADisplayLink?
	private var snapRemovals: [String: Task<Void, Never>] = [:]

	init(
		canvas: CanvasDrawingSurface, settings: @escaping () -> BrushSettings, ribbon: @escaping Ribbon,
		recognise: Recognise? = nil, control: @escaping (CGPoint) -> BrushControl? = { _ in nil },
		pointer: @escaping () -> CGPoint? = { CGEvent(source: nil)?.location },
		isReducedMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
		clock: @escaping () -> TimeInterval = { CACurrentMediaTime() }
	) {
		self.canvas = canvas
		self.settings = settings
		self.ribbon = ribbon
		self.recognise = recognise
		self.control = control
		self.pointer = pointer
		self.isReducedMotion = isReducedMotion
		self.clock = clock
	}

	// MARK: - The chord's events

	/// Held 0.2 s: the brush appears at the pointer.
	func reveal() {
		guard !isActive else { return }
		isActive = true
		samples = []
		stroke = []
		isSpotlit = false
		lastMoveAt = clock()
		Log.info(message: "brush: started")
		step()
		startLink()
	}

	/// Double-tapped: stays on until ⌥⌃ again or Esc. A lock can come before the reveal.
	func lock() {
		if !isActive { reveal() }
		isLocked = true
		Log.info(message: "brush: locked")
	}

	/// Let go: no more tip or spotlight, the ribbon fades out on its own, a gesture in progress still snaps.
	func end() {
		guard isActive else { return }
		isActive = false
		isLocked = false
		finishStroke()
		canvas.remove(id: Self.tipID, fade: 0.2)
		canvas.remove(id: Self.spotID, fade: 0.2)
		isSpotlit = false
		Log.info(message: "brush: ended")
		if samples.isEmpty { stopLink() }  // else the link runs until the ribbon has faded
	}

	/// Another key or Esc: everything goes at once.
	func cancel() {
		let wasActive = isActive || displayLink != nil
		isActive = false
		isLocked = false
		stopLink()
		samples = []
		stroke = []
		isSpotlit = false
		for task in snapRemovals.values { task.cancel() }
		snapRemovals = [:]
		canvas.clear(.brush, fade: 0.1)
		if wasActive { Log.info(message: "brush: cancelled") }
	}

	// MARK: - Each frame

	/// One frame: a new sample if the pointer moved, then the ribbon, tip and spotlight. Internal for tests.
	func step() {
		let now = clock()
		let brush = settings()
		let reduced = isReducedMotion()
		if isActive, let point = pointer() {
			if let last = samples.last ?? stroke.last, hypot(last.point.x - point.x, last.point.y - point.y) < 0.5 {
				// Still.
			} else {
				let sample = BrushSample(point: point, time: now)
				samples.append(sample)
				stroke.append(sample)
				if stroke.count > 600 { stroke.removeFirst(stroke.count - 600) }
				lastMoveAt = now
				if isSpotlit {
					isSpotlit = false
					canvas.remove(id: Self.spotID, fade: 0.2)
				}
			}
			canvas.put(Self.tip(at: point, colour: brush.colour, reduced: reduced), id: Self.tipID, layer: .brush)
			if !isSpotlit, now - lastMoveAt >= Self.restSeconds {
				isSpotlit = true
				canvas.put(
					Self.spotlight(around: control(point), at: point, colour: brush.colour, reduced: reduced),
					id: Self.spotID, layer: .brush)
			}
			if !stroke.isEmpty, now - lastMoveAt >= Self.strokePauseSeconds { finishStroke() }
		}
		samples.removeAll { now - $0.time > Self.fadeSeconds }
		if reduced || samples.count < 2 {
			canvas.remove(id: Self.ribbonID, fade: 0)
		} else {
			canvas.put(ribbon(samples, now, brush.style, brush.colour), id: Self.ribbonID, layer: .brush)
		}
		if !isActive, samples.isEmpty { stopLink() }
	}

	private func finishStroke() {
		defer { stroke = [] }
		guard stroke.count >= 3, let recognise, let snap = recognise(stroke) else { return }
		let brush = settings()
		snapCount += 1
		let id = "brush.snap.\(snapCount)"
		let drawing = Self.drawing(for: snap, colour: brush.colour, reduced: isReducedMotion())
		canvas.put(drawing, id: id, layer: .brush)
		Log.info(message: "brush: snapped \(snap.logName)")
		snapRemovals[id] = Task { [weak self] in
			do { try await Task.sleep(for: .seconds(Self.snapSeconds)) } catch { return }
			guard let self else { return }
			self.canvas.remove(id: id, fade: 0.3)
			self.snapRemovals.removeValue(forKey: id)
		}
	}

	// MARK: - The display link

	private final class LinkTarget: NSObject {
		weak var session: BrushSession?
		@MainActor @objc func step(_ link: CADisplayLink) { session?.step() }
	}

	private func startLink() {
		guard displayLink == nil, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
		let target = LinkTarget()
		target.session = self
		let link = screen.displayLink(target: target, selector: #selector(LinkTarget.step(_:)))
		link.add(to: .main, forMode: .common)
		displayLink = link
	}

	private func stopLink() {
		displayLink?.invalidate()
		displayLink = nil
	}

	var isRunning: Bool { displayLink != nil }

	// MARK: - Drawings

	static let ribbonID = "brush.ribbon"
	static let tipID = "brush.tip"
	static let spotID = "brush.spot"

	/// A soft dot at the pointer; with Reduce Motion (no ribbon) a steady ring instead, so the pointer is still easy
	/// to follow.
	static func tip(at point: CGPoint, colour: CanvasColour, reduced: Bool) -> CanvasDrawing {
		let radius = reduced ? tipRadius * 2 : tipRadius
		var dot = CanvasStroke(
			points: circle(centre: point, radius: radius, count: 20), closed: true, width: reduced ? 3 : 1,
			fill: reduced ? .line : .solid, colour: colour, opacity: reduced ? 0.9 : 0.45, drawSeconds: 0)
		dot.style = .ink
		return CanvasDrawing(strokes: [dot])
	}

	/// A soft ring around `control` (its frame, padded), or a circle around the pointer when there's none.
	static func spotlight(around control: BrushControl?, at point: CGPoint, colour: CanvasColour, reduced: Bool)
		-> CanvasDrawing
	{
		let points: [CGPoint]
		if let control, control.frame.width < 900, control.frame.height < 600 {
			points = roundedRect(control.frame.insetBy(dx: -6, dy: -6), radius: 8)
		} else {
			points = circle(centre: point, radius: 36, count: 32)
		}
		let ring = CanvasStroke(
			points: points, closed: true, width: 3, colour: colour, opacity: 0.85, drawSeconds: reduced ? 0 : 0.25)
		return CanvasDrawing(strokes: [ring], accessibilityLabel: control?.label ?? "")
	}

	/// A snapped gesture as a clean drawing.
	static func drawing(for snap: BrushSnap, colour: CanvasColour, reduced: Bool) -> CanvasDrawing {
		let seconds = reduced ? 0.0 : 0.3
		switch snap {
		case .ring(let frame, _):
			let points = roundedRect(frame.insetBy(dx: -6, dy: -6), radius: 8)
			return CanvasDrawing(
				strokes: [CanvasStroke(points: points, closed: true, width: 3, colour: colour, drawSeconds: seconds)])
		case .underline(let under):
			let y = under.maxY + 3
			return CanvasDrawing(strokes: [
				CanvasStroke(
					points: [CGPoint(x: under.minX - 2, y: y), CGPoint(x: under.maxX + 2, y: y)], width: 3,
					colour: colour,
					drawSeconds: seconds * 0.8)
			])
		case .arrow(let from, let to):
			let end = edgePoint(of: to.insetBy(dx: -4, dy: -4), towards: from)
			let angle = atan2(end.y - from.y, end.x - from.x)
			let head = [
				end,
				CGPoint(x: end.x - 12 * cos(angle - 0.45), y: end.y - 12 * sin(angle - 0.45)),
				CGPoint(x: end.x - 12 * cos(angle + 0.45), y: end.y - 12 * sin(angle + 0.45)),
			]
			return CanvasDrawing(strokes: [
				CanvasStroke(points: [from, end], width: 3, colour: colour, drawSeconds: seconds),
				CanvasStroke(points: head, closed: true, fill: .solid, colour: colour, drawSeconds: reduced ? 0 : 0.08),
			])
		case .freeform(let points):
			return CanvasDrawing(strokes: [
				CanvasStroke(points: points, width: 3, colour: colour, opacity: 0.8, drawSeconds: 0)
			])
		}
	}

	static func circle(centre: CGPoint, radius: CGFloat, count: Int) -> [CGPoint] {
		(0..<count).map { i in
			let angle = Double(i) / Double(count) * 2 * .pi
			return CGPoint(x: centre.x + radius * cos(angle), y: centre.y + radius * sin(angle))
		}
	}

	/// A rounded rectangle as points (each corner a quarter circle of 4 points), for the ink line through them.
	static func roundedRect(_ rect: CGRect, radius: CGFloat) -> [CGPoint] {
		let r = min(radius, rect.width / 2, rect.height / 2)
		let corners: [(CGPoint, Double)] = [
			(CGPoint(x: rect.maxX - r, y: rect.minY + r), -.pi / 2),
			(CGPoint(x: rect.maxX - r, y: rect.maxY - r), 0),
			(CGPoint(x: rect.minX + r, y: rect.maxY - r), .pi / 2),
			(CGPoint(x: rect.minX + r, y: rect.minY + r), .pi),
		]
		return corners.flatMap { centre, start in
			(0...3).map { i in
				let angle = start + Double(i) / 3 * .pi / 2
				return CGPoint(x: centre.x + r * cos(angle), y: centre.y + r * sin(angle))
			}
		}
	}

	/// Where the line from `rect`'s centre towards `point` leaves `rect`.
	static func edgePoint(of rect: CGRect, towards point: CGPoint) -> CGPoint {
		let centre = CGPoint(x: rect.midX, y: rect.midY)
		let dx = point.x - centre.x
		let dy = point.y - centre.y
		guard dx != 0 || dy != 0 else { return centre }
		let scale = min(
			dx == 0 ? .infinity : (rect.width / 2) / abs(dx), dy == 0 ? .infinity : (rect.height / 2) / abs(dy))
		return CGPoint(x: centre.x + dx * scale, y: centre.y + dy * scale)
	}
}

extension BrushSnap {
	var logName: String {
		switch self {
		case .ring(_, let kind): "ring around a \(kind)"
		case .underline: "underline"
		case .arrow: "arrow"
		case .freeform: "freeform"
		}
	}
}

extension BrushSession {
	/// The control under `point` from accessibility, or nil (nothing there, a password field, a never-look-at app).
	static func liveControl(at point: CGPoint) -> BrushControl? {
		guard let anchor = try? PointTarget.liveHit(point), let frame = PointTarget.frame(of: anchor.ref) else {
			return nil
		}
		return BrushControl(frame: frame, kind: anchor.kind, label: anchor.label)
	}

	/// The controls inside `rect`, found by probing a grid of points in it (a loop asks once, when it's finished).
	static func liveControls(in rect: CGRect) -> [BrushControl] {
		guard !rect.isNull, rect.width > 0, rect.height > 0 else { return [] }
		var found: [BrushControl] = []
		for row in 0..<5 {
			for column in 0..<5 {
				let point = CGPoint(
					x: rect.minX + (CGFloat(column) + 0.5) * rect.width / 5,
					y: rect.minY + (CGFloat(row) + 0.5) * rect.height / 5)
				if let control = liveControl(at: point), !found.contains(where: { $0.frame == control.frame }) {
					found.append(control)
				}
			}
		}
		return found
	}

	/// B3 on a finished stroke, against the live screen.
	static func liveSnap(_ stroke: [BrushSample]) -> BrushSnap? {
		guard let gesture = BrushGestures.gesture(in: stroke) else { return nil }
		return BrushGestures.snap(gesture, stroke: stroke, control: liveControl(at:), controls: liveControls(in:))
	}
}
