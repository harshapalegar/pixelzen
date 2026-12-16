import AppKit

/// The pure half of ScreenCanvas (docs/zen/SKETCH-PLAN.md, package K): paths from strokes, which display a drawing
/// goes on, and who may see each layer. Kept apart from the panels so it can be tested without a window server.
enum CanvasGeometry {
	/// The dark outline under every line, so a stroke reads on light and dark screens (the ring's rule).
	static let outlineColour = CGColor(srgbRed: 0x11 / 255, green: 0x11 / 255, blue: 0x10 / 255, alpha: 0.92)
	static let outlineExtra: CGFloat = 2
	static let markerOpacity: CGFloat = 0.35
	/// The caption pill's look (`RingRenderer`): warm obsidian with a sky border.
	static let pillFill = CGColor(srgbRed: 0x12 / 255, green: 0x12 / 255, blue: 0x11 / 255, alpha: 0.95)
	static let pillPadding = CGSize(width: 10, height: 5)

	/// The path through a stroke's points in `origin`'s coordinates (a panel's top-left corner in global points), with a
	/// flipped y so it can go straight onto a geometry-flipped layer. `ink` and `neon` get a Catmull-Rom curve through
	/// the points; `pixel` and filled outlines keep straight segments.
	static func path(for stroke: CanvasStroke, origin: CGPoint) -> CGPath {
		let points = stroke.points.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }
		let path = CGMutablePath()
		guard let first = points.first else { return path }
		if points.count == 1 {
			let r = max(stroke.width / 2, 1)
			path.addEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: r * 2, height: r * 2))
			return path
		}
		path.move(to: first)
		// Filled outlines keep straight edges: an arrow head keeps its corners, and the brush ribbon's bands share
		// their seam points exactly, which a curve through them would pull apart.
		if stroke.style == .pixel || points.count == 2 || stroke.fill == .solid {
			for point in points.dropFirst() { path.addLine(to: point) }
		} else {
			addCatmullRom(points, closed: stroke.closed, to: path)
		}
		if stroke.closed { path.closeSubpath() }
		return path
	}

	/// A centripetal-free (uniform) Catmull-Rom spline through `points`, as cubic Béziers: smooth, and it passes
	/// through every point, so a shape laid out by S2 lands where it was laid out.
	private static func addCatmullRom(_ points: [CGPoint], closed: Bool, to path: CGMutablePath) {
		let n = points.count
		func at(_ i: Int) -> CGPoint {
			if closed { return points[((i % n) + n) % n] }
			return points[min(max(i, 0), n - 1)]
		}
		let segments = closed ? n : n - 1
		for i in 0..<segments {
			let p0 = at(i - 1)
			let p1 = at(i)
			let p2 = at(i + 1)
			let p3 = at(i + 2)
			let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
			let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
			path.addCurve(to: p2, control1: c1, control2: c2)
		}
	}

	/// Which display (in global top-left points) a drawing goes on: the one holding its centre, else the one it
	/// overlaps most, else the first.
	static func display(for bounds: CGRect, among displays: [CGRect]) -> Int? {
		guard !displays.isEmpty else { return nil }
		guard !bounds.isNull else { return 0 }
		let centre = CGPoint(x: bounds.midX, y: bounds.midY)
		if let index = displays.firstIndex(where: { $0.contains(centre) }) { return index }
		func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
		let best = displays.indices.max {
			area(displays[$0].intersection(bounds)) < area(displays[$1].intersection(bounds))
		}
		return best.flatMap { area(displays[$0].intersection(bounds)) > 0 ? $0 : nil } ?? 0
	}

	/// Whether other apps (Zoom, Meet, QuickTime, ⇧⌘5) see a layer. Zen's own screenshots never do: display captures
	/// leave out every PixelZen window.
	static func isShared(_ layer: CanvasLayer, settings: CanvasSettings) -> Bool {
		switch layer {
		case .ring: false
		case .sketch: settings.sketchesShowInSharing
		case .brush: settings.brushShowsInSharing
		}
	}

	/// How long a drawing takes to reveal: its strokes one after another, then its texts' fade.
	static func revealSeconds(_ drawing: CanvasDrawing) -> Double {
		drawing.strokes.reduce(0) { $0 + max(0, $1.drawSeconds) } + (drawing.texts.isEmpty ? 0 : textFadeSeconds)
	}

	static let textFadeSeconds = 0.15
}

/// Who sees what the canvas draws (Settings → Keyboard for the brush; the sketch setting comes with S3).
struct CanvasSettings: Equatable, Sendable {
	var sketchesShowInSharing = false
	var brushShowsInSharing = true
}
