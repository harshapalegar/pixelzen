import AppKit

// The seam between "Show Zen" (hold ⌥⌘, docs/zen/SHOW-ME-PLAN.md §9) as keys and pointer samples (9a: the router,
// PointerTrail) and as flames on screen (9b: ShowFlames), so they can be built side by side. Points are global screen
// points with a top-left origin, as in UIElements.

/// What the pointer is on while you show.
enum ShownThing: Equatable, Sendable {
	/// A control: the flames snap around it (`RingShape.forKind(kind)`), with `label` as the caption.
	case control(frame: CGRect, kind: String, label: String)
	/// Nothing Zen can name (a canvas, a photo): a circle stays around the pointer.
	case area
	/// A password field or a never-look-at app: the flames go grey and still, with `reason` as the caption
	/// ("Zen doesn't look at passwords").
	case off(reason: String)
}

/// How a show ended, for the flames' last moment and the `show: …` log line.
enum ShowEnding: String, Sendable {
	/// Sent to Zen: the flames close into a ring, flash, and a spark flies to the notch.
	case sent
	/// Esc, another key, a tap too short: the flames puff into smoke.
	case cancelled
}

/// What draws the flames. One show at a time; every call after `end` until the next `ignite` is ignored.
@MainActor protocol ShowOverlay: AnyObject {
	/// The chord was held long enough: the flames burst out around `pointer`.
	func ignite(at pointer: CGPoint)
	/// The pointer moved: the flames follow it at once (no lag). Snapped flames stay on their control until `point`
	/// says otherwise.
	func follow(pointer: CGPoint)
	/// What the pointer rests on changed (after the 120 ms rest the trail decides).
	func point(at thing: ShownThing)
	/// The show is over. Panels close and nothing is left running once the last animation ends.
	func end(_ ending: ShowEnding)
	/// The overlay's panel frame now, or nil when nothing is shown (for harnesses).
	var shownFrame: CGRect? { get }
}
