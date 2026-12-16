import AppKit

// The seams of "Zen draws" (docs/zen/SKETCH-PLAN.md), so its packages can be built side by side:
//
//   K   ScreenCanvas (Claude): panels, layers, Core Animation rendering of `CanvasDrawing`s, anchors.
//   B1  the ⌥⌃ chord (ChatGPT): `DictationIntent.brush` and `BrushChordEvent`s out of the key router.
//   B2  the brush's look (ribbon geometry: `BrushRibbon`), B3 gestures (`BrushGestures`) (ChatGPT).
//   S2  sketch shapes and their layout (`SketchLayout`) (Gemini).
//
// Everything here is plain data: points are global screen points with a top-left origin (as in UIElements and the
// ring), times are seconds. Builders produce `CanvasDrawing`s; only ScreenCanvas turns them into layers.

// MARK: - What gets drawn

/// The drawing layers, each with its own rule for who can see it.
enum CanvasLayer: String, CaseIterable, Sendable {
	/// The 1.2 ring and its caption: never in captures.
	case ring
	/// Zen's sketches: hidden from captures unless "Show Zen's drawings in screen sharing" is on.
	case sketch
	/// The ⌥⌃ brush: meant for people watching, so shown in screen sharing and recordings unless turned off.
	case brush
}

/// How strokes look. The brush offers all three; sketches use `ink` or `pixel`.
enum CanvasStyle: String, Codable, CaseIterable, Sendable {
	/// A soft hand-drawn line with a seeded wobble: never the same twice, stable while it follows its anchor.
	case ink
	/// Snapped to a 2 pt grid with stepped corners: Zen's own look.
	case pixel
	/// A bright line with a soft glow (brush only). Light, never fire.
	case neon
}

/// Colours from Zen's palette. Every stroke also gets a thin dark outline so it reads on light and dark screens
/// (the ring's rule: `RingRenderer.outerOutlineColor`).
enum CanvasColour: String, Codable, CaseIterable, Sendable {
	case sky, mint, sun, coral, violet, paper

	var hex: UInt32 {
		switch self {
		case .sky: 0x5CCCF9  // the ring's accent
		case .mint: 0x5FE3A1
		case .sun: 0xFFD25C
		case .coral: 0xFF7A6B
		case .violet: 0xA98BFF
		case .paper: 0xF3F2EE
		}
	}

	func cgColor(alpha: CGFloat = 1) -> CGColor {
		CGColor(
			srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
			blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
	}
}

/// One line or filled outline. The renderer builds a smooth path through `points` (Catmull-Rom for `ink` and
/// `neon`, straight segments for `pixel`) and reveals it from the first point to the last over `drawSeconds`.
struct CanvasStroke: Equatable, Sendable {
	enum Fill: Equatable, Sendable {
		/// A line of `width` points.
		case line
		/// A translucent marker band (`highlight`): drawn at `width`, 35% opacity, flat caps.
		case marker
		/// `points` is a closed outline filled with the colour (a brush ribbon, an arrow head, a number badge).
		case solid
	}

	var points: [CGPoint]
	var closed = false
	var width: CGFloat = 3
	var fill = Fill.line
	var colour = CanvasColour.sky
	/// 0…1, for strokes that fade (the brush's tail).
	var opacity: CGFloat = 1
	var style = CanvasStyle.ink
	/// How long the reveal takes once the stroke starts; 0 shows it whole at once (Reduce Motion, replay jumps).
	var drawSeconds: Double = 0.35
}

/// A short piece of text (a label, a number, a card's lines), drawn in the caption's dark pill unless `bare`.
struct CanvasText: Equatable, Sendable {
	var text: String
	/// The pill's (or bare text's) frame.
	var frame: CGRect
	var fontSize: CGFloat = 15
	var isBold = false
	var bare = false
	var colour = CanvasColour.paper
	/// Centred in `frame` (a number in its badge); otherwise left-aligned.
	var isCentred = false
}

/// What one shape (or one brush moment) puts on screen: strokes, in drawing order, then texts, which fade in once
/// the strokes are drawn. `accessibilityLabel` is what VoiceOver hears ("Arrow from Inspector to Timeline").
struct CanvasDrawing: Equatable, Sendable {
	var strokes: [CanvasStroke] = []
	var texts: [CanvasText] = []
	var accessibilityLabel = ""

	/// Everything it covers (for overlap checks and the panel's dirty area).
	var bounds: CGRect {
		var rect = CGRect.null
		for stroke in strokes {
			for point in stroke.points { rect = rect.union(CGRect(origin: point, size: .zero)) }
			if !stroke.points.isEmpty { rect = rect.insetBy(dx: -stroke.width, dy: -stroke.width) }
		}
		for text in texts { rect = rect.union(text.frame) }
		return rect
	}

	/// The same drawing moved by `delta` (a shape following its anchor without being laid out again).
	func offset(by delta: CGVector) -> CanvasDrawing {
		var copy = self
		copy.strokes = strokes.map { stroke in
			var moved = stroke
			moved.points = stroke.points.map { CGPoint(x: $0.x + delta.dx, y: $0.y + delta.dy) }
			return moved
		}
		copy.texts = texts.map { text in
			var moved = text
			moved.frame = text.frame.offsetBy(dx: delta.dx, dy: delta.dy)
			return moved
		}
		return copy
	}
}

// MARK: - Sketches (S2 builds `SketchLayout`)

/// The shapes Zen can draw with the `sketch` tool.
enum SketchShape: Equatable, Sendable {
	/// An ellipse around the target, never on it.
	case circle
	case box
	case underline
	/// A translucent marker stroke over the target.
	case highlight
	/// A curved arrow from `SketchItem.target` to `SketchItem.to`, routed around both and around `avoid`.
	case arrow
	/// A bracket beside a column of controls (the target's frame is the column's union).
	case bracket
	/// A numbered badge (1, 2, 3…) at the target's top-left corner, for an order.
	case number(Int)
	/// Short text with a leader line to the target.
	case label(String)
	/// A freehand line through points (screen points), for a gesture like "drag from here to here".
	case path([CGPoint])
	/// A small explanation card beside the target: a title and up to two lines.
	case card(title: String, body: String)
}

/// Where a shape is laid out: its target's frame now, plus what it must keep clear of.
struct SketchPlacement: Equatable, Sendable {
	/// The target's frame (an element's frame, a region, or a small square around a coordinate).
	var target: CGRect
	/// The arrow's end, for `.arrow`.
	var to: CGRect?
	/// The visible frame of the display the target is on: nothing is laid out past it.
	var screen: CGRect
	/// Other shapes' and targets' frames a label, card or arrow should not cover.
	var avoid: [CGRect] = []
	var style = CanvasStyle.ink
	var colour = CanvasColour.sky
	/// Seeds the ink wobble: the same seed gives the same line, so a shape doesn't shimmer as it follows.
	var seed: UInt64 = 1
	/// Reduce Motion: every stroke's `drawSeconds` is 0.
	var reduceMotion = false
}

/// Lays shapes out (S2). Pure: same input, same drawing. The default draw times are the plan's: about 350 ms for a
/// circle, 250 ms for an underline, 400 ms for an arrow.
protocol SketchLayingOut {
	static func drawing(for shape: SketchShape, at placement: SketchPlacement) -> CanvasDrawing
	/// Where Zen's body rides while the shape draws: the first stroke's start, for the pen's flight.
	static func penStart(for shape: SketchShape, at placement: SketchPlacement) -> CGPoint
}

// MARK: - The ⌥⌃ brush (B1 chord, B2 ribbon, B3 gestures)

/// What the key router tells the controller about the ⌥⌃ chord (B1).
enum BrushChordEvent: Equatable, Sendable {
	/// Held 0.2 s with no other key: show the brush.
	case reveal
	/// Let go (or ⌥⌃ again while locked): the brush fades out.
	case end
	/// Double-tapped: the brush stays on until ⌥⌃ again or Esc.
	case lock
	/// Another key, Esc, or the chord let go before 0.2 s: nothing was shown, or what was shown goes at once.
	case cancel
}

/// One pointer sample while brushing, taken at the screen's refresh rate.
struct BrushSample: Equatable, Sendable {
	var point: CGPoint
	var time: TimeInterval
}

/// Brush settings (Settings → Keyboard). Stored with the dictation settings.
struct BrushSettings: Codable, Equatable, Sendable {
	var isEnabled = true
	var style = CanvasStyle.ink
	var colour = CanvasColour.sky
	/// Visible to Zoom, Meet, QuickTime and ⇧⌘5. Zen's own screenshots never include it.
	var showsInSharing = true
	/// Darken the rest of the screen slightly while resting on something.
	var dimsWhileResting = false
}

/// Turns the recent samples into the fading ribbon (B2). Pure.
protocol BrushRibbonBuilding {
	/// The ribbon at `now`: width from speed (slow ≈ 14 pt, fast ≈ 4 pt), a tapered tail, each point fading over
	/// `fadeSeconds` (0.7 s), as solid strokes. Samples older than `fadeSeconds` are left out.
	static func ribbon(_ samples: [BrushSample], now: TimeInterval, style: CanvasStyle, colour: CanvasColour)
		-> CanvasDrawing
}

/// A gesture recognised from one stroke (B3), before snapping.
enum BrushGesture: Equatable, Sendable {
	/// The stroke came back near its start after turning more than 300°: `bounds` is the loop's box.
	case loop(bounds: CGRect)
	/// Nearly horizontal (within 12°), from `from` to `to`.
	case underline(from: CGPoint, to: CGPoint)
	/// A straight, fast (over 800 pt/s) stroke from `from`, ending at `to`.
	case flick(from: CGPoint, to: CGPoint)
}

/// What the brush draws for a gesture once it's matched to the screen (B3 decides, ScreenCanvas draws).
enum BrushSnap: Equatable, Sendable {
	/// A clean ring around the control inside the loop, for 2 s, following the control.
	case ring(frame: CGRect, kind: String)
	/// A clean underline under the control or line of text.
	case underline(under: CGRect)
	/// An arrow from the flick's start to the control it ended on.
	case arrow(from: CGPoint, to: CGRect)
	/// No control there: the stroke's own shape, smoothed, fading.
	case freeform([CGPoint])
}

/// A control under or inside a stroke, as the brush asks for it (from accessibility; nil when there's none).
struct BrushControl: Equatable, Sendable {
	var frame: CGRect
	var kind: String
	var label: String
}

/// Recognises a finished stroke and snaps it (B3). Pure apart from `control`, which the caller backs with
/// accessibility (`UIElements`) and tests back with fixtures.
protocol BrushGestureRecognising {
	static func gesture(in stroke: [BrushSample]) -> BrushGesture?
	/// `control(at:)` is the control under a point; `controls(in:)` the controls inside a rectangle.
	static func snap(
		_ gesture: BrushGesture, stroke: [BrushSample], control: (CGPoint) -> BrushControl?,
		controls: (CGRect) -> [BrushControl]
	) -> BrushSnap
}

// MARK: - The canvas (K)

/// What ScreenCanvas offers its users (sketch sessions, the brush, later the ring). Main-actor; panels exist only
/// while something is on them, and nothing runs when nothing is drawn.
@MainActor protocol CanvasDrawingSurface: AnyObject {
	/// Puts `drawing` on `layer` under `id` (replacing what had that id), revealing its strokes in order.
	func put(_ drawing: CanvasDrawing, id: String, layer: CanvasLayer)
	/// Moves an existing drawing without revealing it again (a shape following its anchor).
	func move(id: String, to drawing: CanvasDrawing)
	/// Hides it while its anchor is covered or on another Space; `put` or `move` shows it again.
	func hide(id: String)
	/// Fades it out over `seconds` and forgets it.
	func remove(id: String, fade seconds: Double)
	/// Removes everything on `layer` (Esc, a new request).
	func clear(_ layer: CanvasLayer, fade seconds: Double)
	/// The ids on screen now and their bounds, for harnesses (`canvasFrames` dev hook).
	var shown: [String: CGRect] { get }
}
