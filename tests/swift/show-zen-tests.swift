import AppKit
import Testing

@testable import PixelZen

/// One Show Zen hold as the controller drives it (SHOW-ME-PLAN §9c): the flames and the sampler come and go together.
@MainActor @Suite struct ShowZenTests {
	private final class Flames: ShowOverlay {
		var calls: [String] = []
		var shownFrame: CGRect? { nil }
		func ignite(at pointer: CGPoint) { calls.append("ignite \(Int(pointer.x)),\(Int(pointer.y))") }
		func follow(pointer: CGPoint) { calls.append("follow") }
		func point(at thing: ShownThing) { calls.append("point") }
		func end(_ ending: ShowEnding) { calls.append("end \(ending.rawValue)") }
	}

	private func make(_ flames: Flames, pointer: CGPoint? = CGPoint(x: 40, y: 60)) -> ShowZen {
		let sampler = PointerSampler(pointer: { pointer }, makeRead: { { _ in .area } })
		return ShowZen(flames: flames, sampler: sampler, pointer: { pointer })
	}

	@Test func revealLightsTheFlamesAndSamples() {
		let flames = Flames()
		let show = make(flames)
		show.reveal()
		#expect(show.isRevealed)
		#expect(flames.calls.first == "ignite 40,60")
		#expect(show.sampler.session != nil)
		show.reveal()  // a second reveal changes nothing
		#expect(flames.calls.filter { $0.hasPrefix("ignite") }.count == 1)
		show.cancel(.escape)
	}

	@Test func cancelPuffsOutAndStopsSampling() {
		let flames = Flames()
		let show = make(flames)
		show.cancel(.key)  // nothing shown yet: nothing to end
		#expect(flames.calls.isEmpty)
		show.reveal()
		show.cancel(.escape)
		#expect(!show.isRevealed)
		#expect(flames.calls.last == "end cancelled")
		#expect(show.sampler.session == nil)
	}

	@Test func sendEndsTheFlamesAndHandsOverTheTrail() async {
		let flames = Flames()
		let show = make(flames)
		show.reveal()
		let trail: PointerTrail? = await withCheckedContinuation { done in show.send { done.resume(returning: $0) } }
		#expect(trail != nil)
		#expect(flames.calls.last == "end sent")
		#expect(show.sampler.session == nil)
		#expect(!show.isRevealed)
	}

	@Test func sendWithoutARevealHasNothingShown() {
		let flames = Flames()
		let show = make(flames)
		var isDone = false
		var hasTrail = true
		show.send { trail in
			isDone = true
			hasTrail = trail != nil
		}
		#expect(isDone && !hasTrail)
		#expect(flames.calls.isEmpty)
	}

	@Test func noPointerNoFlames() {
		let flames = Flames()
		let show = make(flames, pointer: nil)
		show.reveal()
		#expect(!show.isRevealed)
		#expect(flames.calls.isEmpty)
	}
}
