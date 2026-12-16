import AppKit

/// A ring display that can say where it drew the ring and caption (RingPanel; a fake in tests).
@MainActor protocol GuideRing: RingDisplay {
	var shownLayout: RingLayout? { get }
}

extension RingPanel: GuideRing {}

/// The ring and Zen together: showing a ring flies Zen out to it, ending it flies Zen home
/// (docs/zen/SHOW-ME-PLAN.md §3). `PointSession.shared.display` is set to one of these.
@MainActor final class GuideStage: RingDisplay {
	/// Zen re-perches only when the ring moved further than this (points), so scrolling doesn't keep it flapping.
	static let reperchDistance: CGFloat = 40

	private let ring: GuideRing
	private let flight: GuideFlying
	/// The ring Zen last perched beside.
	private var perchedRing: CGRect?
	private var isHidden = false
	/// With Reduce Motion on it's just the ring and its caption: Zen stays home (roadmap §7, item 2).
	var isReducedMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

	init(ring: GuideRing, flight: GuideFlying) {
		self.ring = ring
		self.flight = flight
	}

	var shownFrame: CGRect? { ring.shownFrame }

	func show(_ spec: RingSpec) {
		ring.show(spec)
		isHidden = false
		flyToRing(control: spec.frame, isMove: false)
	}

	func move(to frame: CGRect) {
		ring.move(to: frame)
		let wasHidden = isHidden
		isHidden = false
		guard let layout = ring.shownLayout, let ringRect = layout.ringRect else { return }
		if !wasHidden, let last = perchedRing,
			hypot(ringRect.midX - last.midX, ringRect.midY - last.midY) <= Self.reperchDistance
		{
			return
		}
		flyToRing(control: frame, isMove: true)
	}

	func showOffscreen(edge: RingEdge, windowFrame: CGRect, caption: String) {
		ring.showOffscreen(edge: edge, windowFrame: windowFrame, caption: caption)
		let wasHidden = isHidden
		isHidden = false
		guard !isReducedMotion(), let layout = ring.shownLayout, let arrow = layout.arrowRect else { return }
		// The tracker sends the arrow again on every read while the control is out of view: Zen stays put.
		if !wasHidden, let last = perchedRing,
			hypot(arrow.midX - last.midX, arrow.midY - last.midY) <= Self.reperchDistance
		{
			return
		}
		perchedRing = arrow
		flight.retarget(
			to: FlightTarget(ring: arrow, control: arrow, caption: layout.captionRect), captionSide: layout.captionSide)
	}

	func hide() {
		ring.hide()
		flight.hide()
		isHidden = true
	}

	func end(_ reason: RingEnding) {
		ring.end(reason)
		flight.flyHome(completion: nil)
		perchedRing = nil
		isHidden = false
	}

	private func flyToRing(control: CGRect, isMove: Bool) {
		guard !isReducedMotion(), let layout = ring.shownLayout, let ringRect = layout.ringRect else { return }
		perchedRing = ringRect
		let target = FlightTarget(ring: ringRect, control: control, caption: layout.captionRect)
		if isMove {
			flight.retarget(to: target, captionSide: layout.captionSide)
		} else {
			flight.fly(to: target, captionSide: layout.captionSide)
		}
	}
}
