import AppKit

// The seam between "what to point at" (PointTarget, PointSession, RingTracker) and "how it looks" (RingPanel and the
// flight), so they can be built side by side (docs/zen/SHOW-ME-PLAN.md, packages 2a and 2b). Frames are global screen
// points with a top-left origin, as in UIElements.

/// The outline a ring takes, from the kind of control it goes around.
enum RingShape: Equatable, Sendable {
	/// A switch or a capsule button: fully rounded ends.
	case pill
	/// Most buttons, fields and icons.
	case rounded(radius: CGFloat)
	/// A table or list row, a menu item: nearly square.
	case row

	/// The shape for a control kind as `UIElements` names it ("switch", "button", "row", "menu item"…).
	static func forKind(_ kind: String) -> RingShape {
		switch kind {
		case "switch", "toggle": .pill
		case "row", "cell", "menu item", "outline row": .row
		default: .rounded(radius: 6)
		}
	}
}

/// The side of a window a control has scrolled off.
enum RingEdge: Equatable, Sendable {
	case top, bottom, left, right
}

/// One ring to show: around `frame`, with `caption` beside it.
struct RingSpec: Equatable, Sendable {
	var frame: CGRect
	/// At most 60 characters (PointTarget cuts it).
	var caption: String
	var shape: RingShape
	/// "Step 3 of 6", when a walkthrough shows it.
	var step: (index: Int, total: Int)?
	/// Menus need a level above the open menu.
	var isInMenu = false

	static func == (a: RingSpec, b: RingSpec) -> Bool {
		a.frame == b.frame && a.caption == b.caption && a.shape == b.shape && a.step?.index == b.step?.index
			&& a.step?.total == b.step?.total && a.isInMenu == b.isInMenu
	}
}

/// Why a ring went away, for the `guide: ring ended (…)` log line.
enum RingEnding: String, Sendable {
	case clicked, escape, thanks, gone, moved, timeout, replaced
	case menuClosed = "menu closed"

	var caption: String? {
		self == .moved ? "It moved. Ask me again." : nil
	}
}

/// What draws rings. One ring at a time: `show` replaces whatever was up.
@MainActor protocol RingDisplay: AnyObject {
	func show(_ ring: RingSpec)
	/// The control moved: the ring follows (animated unless Reduce Motion is on).
	func move(to frame: CGRect)
	/// The control is out of view: an arrow at `windowFrame`'s `edge` with `caption`.
	func showOffscreen(edge: RingEdge, windowFrame: CGRect, caption: String)
	/// Covered, on another Space, minimised: hidden until `show` or `move` again.
	func hide()
	/// Gone for good; panels closed, nothing left running.
	func end(_ reason: RingEnding)
	/// The ring's panel frame right now, or nil when nothing is shown (for harnesses).
	var shownFrame: CGRect? { get }
}
