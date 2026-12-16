import AppKit
import Foundation
import Testing

@testable import PixelZen

/// Pure state transitions (6b.1–6b.6), `Walkthrough` bridging, and light/dark snapshot tests for §6b walkthrough card.
@Suite struct WalkthroughCardTests {
	private let sixInstructions = [
		"Open System Settings",
		"Scroll to Privacy & Security",
		"Click Security",
		"Click Turn On beside FileVault",
		"Choose iCloud recovery",
		"Confirm with your password",
	]

	// MARK: - 6b.1 Start

	@Test func startInitialisesStepOneOfTotal() {
		let state = try! #require(
			WalkthroughCardState.start(title: "Turn on FileVault", instructions: sixInstructions))
		#expect(state.title == "Turn on FileVault")
		#expect(state.stepIndex == 1)
		#expect(state.stepTotal == 6)
		#expect(state.instruction == "Open System Settings")
		#expect(state.status == .running)
		#expect(state.headline == "Step 1 of 6: Open System Settings")
		#expect(state.steps.count == 6)
		#expect(state.steps[0].status == .current)
		#expect(state.steps.dropFirst().allSatisfy { $0.status == .pending })
		#expect(!state.canGoBack)
		#expect(state.canGoNext)
		#expect(state.canStop)
		#expect(WalkthroughCardState.start(title: "Empty", instructions: []) == nil)
	}

	// MARK: - 6b.2 Next

	@Test func nextMarksCurrentDoneAndAdvances() {
		var state = try! #require(
			WalkthroughCardState.start(title: "Turn on FileVault", instructions: sixInstructions))
		state = state.advancingNext()
		#expect(state.stepIndex == 2)
		#expect(state.steps[0].status == .done)
		#expect(state.steps[1].status == .current)
		#expect(state.canGoBack)

		state = state.advancingNext()
		#expect(state.stepIndex == 3)
		#expect(state.headline == "Step 3 of 6: Click Security")
		#expect(state.doneCount == 2)
		#expect(abs(state.progressFraction - (2.0 / 6.0)) < 0.001)
	}

	// MARK: - 6b.3 Back

	@Test func backReturnsAbandonedStepToPendingAndClampsAtStepOne() {
		var state = try! #require(
			WalkthroughCardState.start(title: "Turn on FileVault", instructions: sixInstructions))
		// Back on step 1 stays at step 1.
		#expect(state.goingBack() == state)

		// Advance to step 3, then go back to step 2.
		state = state.advancingNext().advancingNext()
		#expect(state.stepIndex == 3)
		let backed = state.goingBack()
		#expect(backed.stepIndex == 2)
		#expect(backed.steps[0].status == .done)
		#expect(backed.steps[1].status == .current)
		#expect(backed.steps[2].status == .pending)
		#expect(backed.headline == "Step 2 of 6: Scroll to Privacy & Security")
	}

	// MARK: - 6b.4 Pause & 6b.5 Resume

	@Test func pauseAndResumeKeepStepAndShowContinuePrompt() {
		let step3 = try! #require(
			WalkthroughCardState.start(title: "Turn on FileVault", instructions: sixInstructions)
		)
		.advancingNext()
		.advancingNext()

		let paused = step3.pausing()
		#expect(paused.status == .paused)
		#expect(paused.stepIndex == 3)
		#expect(paused.headline == "Paused at step 3 of 6 · Continue")
		#expect(paused.canContinue)
		#expect(!paused.canGoNext)
		#expect(!paused.canGoBack)
		#expect(paused.canStop)

		let resumed = paused.resuming()
		#expect(resumed.status == .running)
		#expect(resumed.stepIndex == 3)
		#expect(resumed.headline == "Step 3 of 6: Click Security")
		#expect(!resumed.canContinue)
		#expect(resumed.canGoNext)
	}

	// MARK: - 6b.6 Finish (all done, skipped, and stopped early)

	@Test func finishFormatsAllDoneAndSkippedAndHasThreeSecondDisplayDuration() {
		var state = try! #require(
			WalkthroughCardState.start(title: "Turn on FileVault", instructions: sixInstructions))
		for _ in 0..<6 {
			state = state.advancingNext()
		}
		#expect(state.status == .finished(done: 6, skipped: 0, stopped: false))
		#expect(state.headline == "All 6 steps done")
		#expect(state.progressFraction == 1.0)
		#expect(!state.canStop)
		#expect(WalkthroughCardState.finishedDisplayDuration == 3.0)

		// Skipping one step gives "5 done, 1 skipped".
		var skippedRun = try! #require(
			WalkthroughCardState.start(title: "Turn on FileVault", instructions: sixInstructions))
		skippedRun = skippedRun.advancingNext()
		skippedRun = skippedRun.skipping()
		for _ in 0..<4 {
			skippedRun = skippedRun.advancingNext()
		}
		#expect(skippedRun.status == .finished(done: 5, skipped: 1, stopped: false))
		#expect(skippedRun.skippedCount == 1)
		#expect(skippedRun.doneCount == 5)
		#expect(skippedRun.headline == "5 done, 1 skipped")

		// Stopping early marks stopped and leaves unfinished step pending.
		let stopped = try! #require(
			WalkthroughCardState.start(title: "Turn on FileVault", instructions: sixInstructions)
		)
		.advancingNext()
		.stopping()
		#expect(stopped.status == .finished(done: 1, skipped: 0, stopped: true))
		#expect(stopped.headline == "Stopped at step 2 of 6")
	}

	// MARK: - Waiting, failed, retry, and §6a Walkthrough / WalkthroughProgress bridging

	@Test func waitingAndFailedStatesAndBridgingFromWalkthroughModel() {
		let instructions = sixInstructions.map { Walkthrough.Instruction(caption: $0, say: $0) }
		var walkthrough = try! #require(Walkthrough(goal: "Turn on FileVault", instructions: instructions))
		_ = walkthrough.move(.next)
		_ = walkthrough.move(.skip)

		// Running state bridged from §6a Walkthrough.
		let runningCard = WalkthroughCardState(walkthrough: walkthrough)
		#expect(runningCard.title == "Turn on FileVault")
		#expect(runningCard.stepIndex == 3)
		#expect(runningCard.stepTotal == 6)
		#expect(runningCard.steps[0].status == .done)
		#expect(runningCard.steps[1].status == .skipped)
		#expect(runningCard.steps[2].status == .current)
		#expect(runningCard.headline == "Step 3 of 6: Click Security")

		// Waiting state bridged from §6a Walkthrough.
		let waitingCard = WalkthroughCardState(walkthrough: walkthrough, isWaiting: true)
		#expect(waitingCard.status == .waiting)
		#expect(waitingCard.steps[2].status == .waiting)
		#expect(waitingCard.statusBadge == "Waiting...")
		#expect(waitingCard.voiceOverAnnouncement.contains("Waiting"))

		// Failed state bridged from §6a Walkthrough (never silently retried).
		_ = walkthrough.move(.fail)
		let failedCard = WalkthroughCardState(walkthrough: walkthrough)
		#expect(failedCard.status == .failed(prompt: Walkthrough.failurePrompt))
		#expect(failedCard.canRetry)
		#expect(failedCard.canSkip)
		#expect(failedCard.detail == Walkthrough.failurePrompt)
		#expect(failedCard.retrying().status == .running)

		// Lightweight WalkthroughProgress bridge.
		let progress = WalkthroughProgress(index: 3, total: 6, caption: "Click Security", phase: .paused)
		let pausedFromProgress = WalkthroughCardState(progress: progress, title: "Turn on FileVault")
		#expect(pausedFromProgress.status == .paused)
		#expect(pausedFromProgress.headline == "Paused at step 3 of 6 · Continue")
	}

	// MARK: - Card snapshots in light and dark themes

	@MainActor @Test func walkthroughCardPreviewRendersBothThemes() {
		let state = WalkthroughCardState(
			title: "Turn on FileVault", stepIndex: 3, stepTotal: 6, instruction: "Click Security")
		for theme in WalkthroughCardTheme.allCases {
			let image = WalkthroughCardPreview.render(state: state, theme: theme, showsControls: true)
			#expect(image != nil)
			#expect((image?.width ?? 0) > 200)
			#expect((image?.height ?? 0) > 100)
		}

		if ProcessInfo.processInfo.environment["PIXELZEN_WRITE_CARD_PREVIEWS"] == "1" {
			let dir = URL(
				fileURLWithPath:
					"/private/tmp/claude-501/-Users-harshapalegar-pixelzen/b32f9285-2130-41a7-a57d-f3fc3475aabb/scratchpad/card"
			)
			let written = WalkthroughCardPreview.renderGallery(to: dir)
			#expect(written.count == 16)
		}
	}
}
