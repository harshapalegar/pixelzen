import AppKit

/// One "Show Zen" hold (docs/zen/SHOW-ME-PLAN.md §9c): the flames at the pointer and the pointer's trail, from the
/// moment the ⌥⌘ chord is revealed until it's sent or cancelled. The controller owns the listen; this owns what's drawn
/// and sampled, and leaves nothing running between holds.
@MainActor final class ShowZen {
	let flames: ShowOverlay
	let sampler: PointerSampler
	private let pointer: () -> CGPoint?
	/// The flames are up and the trail is being sampled.
	private(set) var isRevealed = false

	init(
		flames: ShowOverlay, sampler: PointerSampler? = nil,
		pointer: @escaping () -> CGPoint? = { CGEvent(source: nil)?.location }
	) {
		self.flames = flames
		self.sampler = sampler ?? PointerSampler()
		self.pointer = pointer
	}

	/// The chord was held long enough: the flames light up at the pointer and follow it.
	func reveal() {
		guard !isRevealed, let start = pointer() else { return }
		isRevealed = true
		Log.info(message: ShowLog.started)
		flames.ignite(at: start)
		sampler.start(
			onPointer: { [weak self] point in self?.flames.follow(pointer: point) },
			onPoint: { [weak self] change in
				self?.flames.point(at: change.thing)
				if case .control = change.thing { Haptics.tap(.alignment) }
				if let line = change.logLine { Log.info(message: line) }
			})
	}

	/// Esc, another key, a tap: the flames puff out and nothing is kept.
	func cancel(_ reason: ShowCancellation) {
		guard isRevealed else { return }
		isRevealed = false
		sampler.stop()
		flames.end(.cancelled)
		Log.info(message: ShowLog.cancelled(reason))
	}

	/// Let go: the flames close and fly to the notch, and `done` gets the trail with its last reading at the release
	/// point (nil when nothing was shown).
	func send(then done: @escaping (PointerTrail?) -> Void) {
		guard isRevealed else { return done(nil) }
		isRevealed = false
		flames.end(.sent)
		sampler.finish { trail in done(trail) }
	}
}
