import Testing

@testable import PixelZen

/// A card that waits for you costs next to nothing once Zen has said it (FOUNDATION-PLAN §11).
@Suite struct WaitingCardTests {
	/// Zen stays lively while it listens, works or talks; on a card that waits, it rests after a while.
	@MainActor @Test func cardsThatWaitAreNamedByWhatTheySay() {
		let model = HUDModel()
		model.isVisible = true
		for phase in [
			HUDPhase.listening, .followUp, .dictating, .transcribing, .thinking, .looking, .speaking, .dropZone,
		] {
			model.phase = phase
			#expect(ZenFace.waitingCard(model) == nil, "\(phase)")
		}
		model.phase = .moment
		model.status = "Task done"
		model.text = "All five haikus are saved."
		let done = ZenFace.waitingCard(model)
		#expect(done == "moment|Task done|All five haikus are saved.")
		for phase in [HUDPhase.confirm, .replied, .notice, .error] {
			model.phase = phase
			#expect(ZenFace.waitingCard(model) != nil, "\(phase)")
			#expect(ZenFace.waitingCard(model) != done, "\(phase)")
		}
		// Another card wakes Zen again.
		model.phase = .moment
		model.text = "Two files are saved."
		#expect(ZenFace.waitingCard(model) != done)
		// Hidden, nothing waits.
		model.isVisible = false
		#expect(ZenFace.waitingCard(model) == nil)
	}

	@Test func aTransparentWindowIsNotSeen() {
		#expect(OnScreen.isSeen(isVisible: true, alpha: 1, isUncovered: true))
		#expect(OnScreen.isSeen(isVisible: true, alpha: 0.5, isUncovered: true))
		#expect(!OnScreen.isSeen(isVisible: true, alpha: 0, isUncovered: true))
		#expect(!OnScreen.isSeen(isVisible: true, alpha: 1, isUncovered: false))
		#expect(!OnScreen.isSeen(isVisible: false, alpha: 1, isUncovered: true))
	}
}
