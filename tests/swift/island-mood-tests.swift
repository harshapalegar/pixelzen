import Foundation
import Testing

@testable import PixelZen

@Suite struct ExpandedMoodTests {
	@MainActor @Test func resolvesInlineHUDFirst() {
		let state = IslandState()
		state.pausedUntil = Date().addingTimeInterval(600)
		state.setBackgroundWork("Reading Gmail")
		let hud = HUDModel()
		hud.isInline = true
		hud.isVisible = true

		hud.phase = .listening
		#expect(ExpandedMood.resolve(state: state, hud: hud) == .listen)

		hud.phase = .speaking
		#expect(ExpandedMood.resolve(state: state, hud: hud) == .speak)

		hud.phase = .error
		hud.isConfused = true
		#expect(ExpandedMood.resolve(state: state, hud: hud) == .confused)

		hud.isConfused = false
		#expect(ExpandedMood.resolve(state: state, hud: hud) == .error)

		// A floating or hidden HUD falls through to island state.
		hud.isInline = false
		#expect(ExpandedMood.resolve(state: state, hud: hud) == .sleep)
		hud.isInline = true
		hud.isVisible = false
		#expect(ExpandedMood.resolve(state: state, hud: hud) == .sleep)
	}

	@MainActor @Test func resolvesPausedBackgroundAndTasks() {
		let state = IslandState()
		#expect(ExpandedMood.resolve(state: state, hud: nil) == .awake)

		state.taskStarted(id: "t1", name: "Deck")
		#expect(ExpandedMood.resolve(state: state, hud: nil) == .work)

		state.setBackgroundWork("Thinking")
		#expect(ExpandedMood.resolve(state: state, hud: nil) == .think)

		state.setBackgroundWork("Running tests")
		#expect(ExpandedMood.resolve(state: state, hud: nil) == .work)

		state.pausedUntil = Date().addingTimeInterval(300)
		#expect(ExpandedMood.resolve(state: state, hud: nil) == .sleep)
	}
}

@Suite struct HUDMoodTests {
	@MainActor @Test func mapsPhasesAndToolsToExpressiveMoods() {
		let model = HUDModel()

		model.phase = .looking
		#expect(ZenFace.mood(for: model) == .looking)

		model.phase = .confirm
		#expect(ZenFace.mood(for: model) == .curious)

		model.phase = .thinking
		model.activity = ""
		model.activityIcon = "sparkle"
		#expect(ZenFace.mood(for: model) == .think)

		model.activity = "Reading Xcode"
		model.activityIcon = "eye"
		#expect(ZenFace.mood(for: model) == .looking)

		model.activity = "Running tests"
		model.activityIcon = "terminal"
		#expect(ZenFace.mood(for: model) == .work)

		model.phase = .moment
		model.moment = HUDMoment(label: "Task done", labelColor: ZenColor.mint)
		#expect(ZenFace.mood(for: model) == .happy)
		#expect(ZenFace.extra(for: model) == .confetti)

		model.moment = HUDMoment(label: "Claude limit reached", labelColor: ZenColor.amber)
		#expect(ZenFace.mood(for: model) == .curious)
		#expect(ZenFace.extra(for: model) == .none)
	}

	@Test func notchPeekScheduleHonorsOptInAndEligibility() {
		// Off by default: never peeks.
		#expect(
			!NotchPeekSchedule.canPeek(
				isEnabled: false, isHardware: true, isIdle: true, isPaused: false, isPetOut: false,
				isReducedMotion: false))
		// Eligible when enabled on a hardware notch while truly idle.
		#expect(
			NotchPeekSchedule.canPeek(
				isEnabled: true, isHardware: true, isIdle: true, isPaused: false, isPetOut: false,
				isReducedMotion: false))
		// Suppressed on virtual notch, busy, paused, pet out, or Reduce Motion.
		#expect(
			!NotchPeekSchedule.canPeek(
				isEnabled: true, isHardware: false, isIdle: true, isPaused: false, isPetOut: false,
				isReducedMotion: false))
		#expect(
			!NotchPeekSchedule.canPeek(
				isEnabled: true, isHardware: true, isIdle: false, isPaused: false, isPetOut: false,
				isReducedMotion: false))
		#expect(
			!NotchPeekSchedule.canPeek(
				isEnabled: true, isHardware: true, isIdle: true, isPaused: true, isPetOut: false,
				isReducedMotion: false))
		#expect(
			!NotchPeekSchedule.canPeek(
				isEnabled: true, isHardware: true, isIdle: true, isPaused: false, isPetOut: true,
				isReducedMotion: false))
		#expect(
			!NotchPeekSchedule.canPeek(
				isEnabled: true, isHardware: true, isIdle: true, isPaused: false, isPetOut: false,
				isReducedMotion: true))
		// Delay bounds stay inside [50, 95]s.
		#expect(NotchPeekSchedule.nextDelay(randomUnit: 0) == 50)
		#expect(NotchPeekSchedule.nextDelay(randomUnit: 1) == 95)
		#expect(NotchPeekSchedule.nextDelay(randomUnit: 0.5) == 72.5)
	}
}
