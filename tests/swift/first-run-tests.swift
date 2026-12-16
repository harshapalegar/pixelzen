import Foundation
import Testing

@testable import PixelZen

@Suite struct FirstRunModelTests {
	@Test func startsOnSayHiWithFiveSteps() {
		let model = FirstRunModel()
		#expect(model.phase == .active)
		#expect(model.isActive)
		#expect(!model.isFinished)
		#expect(!model.isShowingTryThese)
		#expect(model.currentStep == .sayHi)
		#expect(model.steps.count == 5)
		#expect(model.status(of: .sayHi) == .current)
		#expect(model.status(of: .pointWifi) == .pending)
		#expect(model.status(of: .showThis) == .pending)
		#expect(model.status(of: .dictate) == .pending)
		#expect(model.status(of: .smallJob) == .pending)
		#expect(model.completedCount == 0)
		#expect(model.skippedCount == 0)
		#expect(model.progressFraction == 0)
	}

	@Test func advancesThroughEveryStepOnMatchingSignals() {
		var model = FirstRunModel()

		#expect(model.receive(.heardSpeech) == .completed(.sayHi, next: .pointWifi))
		#expect(model.status(of: .sayHi) == .done)
		#expect(model.status(of: .pointWifi) == .current)
		#expect(model.currentStep == .pointWifi)

		#expect(model.receive(.pointed) == .completed(.pointWifi, next: .showThis))
		#expect(model.status(of: .pointWifi) == .done)
		#expect(model.currentStep == .showThis)

		#expect(model.receive(.showSent) == .completed(.showThis, next: .dictate))
		#expect(model.status(of: .showThis) == .done)
		#expect(model.currentStep == .dictate)

		#expect(model.receive(.dictated("  Hello PixelZen  ")) == .completed(.dictate, next: .smallJob))
		#expect(model.status(of: .dictate) == .done)
		#expect(model.lastDictatedText == "Hello PixelZen")
		#expect(model.currentStep == .smallJob)

		#expect(model.receive(.confirmShown) == .completed(.smallJob, next: nil))
		#expect(model.status(of: .smallJob) == .done)
		#expect(model.currentStep == nil)
		#expect(model.phase == .tryThese)
		#expect(model.isFinished)
		#expect(model.isShowingTryThese)
		#expect(!model.isTryTheseDismissed)
		#expect(model.completedCount == 5)
		#expect(model.skippedCount == 0)
		#expect(model.progressFraction == 1)
		#expect(model.summary == "All 5 done")
	}

	/// On Full trust a job asks nothing: the job finishing counts as well as a confirm card (review finding 13).
	@Test func aFinishedJobCompletesTheLastStepWithoutACard() {
		var model = FirstRunModel()
		_ = model.receive(.heardSpeech)
		_ = model.receive(.pointed)
		_ = model.receive(.showSent)
		_ = model.receive(.dictated("hello"))
		#expect(model.receive(.jobDone) == .completed(.smallJob, next: nil))
		#expect(model.phase == .tryThese)
		var early = FirstRunModel()
		#expect(early.receive(.jobDone) == nil)  // only the last step takes it
	}

	@Test func ignoresUnrelatedAndEmptySignals() {
		var model = FirstRunModel()
		// On step 1 (.sayHi), other events do nothing.
		#expect(model.receive(.pointed) == nil)
		#expect(model.receive(.showSent) == nil)
		#expect(model.receive(.dictated("hello")) == nil)
		#expect(model.receive(.confirmShown) == nil)
		#expect(model.currentStep == .sayHi)

		// Advance to .dictate and verify blank text does not advance.
		#expect(model.receive(.heardSpeech) == .completed(.sayHi, next: .pointWifi))
		#expect(model.receive(.heardSpeech) == nil)
		#expect(model.receive(.pointed) == .completed(.pointWifi, next: .showThis))
		#expect(model.receive(.pointed) == nil)
		#expect(model.receive(.showSent) == .completed(.showThis, next: .dictate))
		#expect(model.receive(.dictated("")) == nil)
		#expect(model.receive(.dictated("   \n\t  ")) == nil)
		#expect(model.currentStep == .dictate)

		// Finish and confirm signals are ignored while on Try these or dismissed.
		#expect(model.receive(.dictated("hi")) == .completed(.dictate, next: .smallJob))
		#expect(model.receive(.confirmShown) == .completed(.smallJob, next: nil))
		#expect(model.receive(.heardSpeech) == nil)
		#expect(model.receive(.confirmShown) == nil)
		#expect(model.dismissTryThese() == .dismissedTryThese)
		#expect(model.receive(.heardSpeech) == nil)
	}

	@Test func skipAtEveryStepReachesTryThese() {
		var model = FirstRunModel()
		#expect(model.skip() == .skipped(.sayHi, next: .pointWifi))
		#expect(model.status(of: .sayHi) == .skipped)
		#expect(model.currentStep == .pointWifi)

		#expect(model.skip() == .skipped(.pointWifi, next: .showThis))
		#expect(model.status(of: .pointWifi) == .skipped)

		#expect(model.skip() == .skipped(.showThis, next: .dictate))
		#expect(model.status(of: .showThis) == .skipped)

		#expect(model.skip() == .skipped(.dictate, next: .smallJob))
		#expect(model.status(of: .dictate) == .skipped)

		#expect(model.skip() == .skipped(.smallJob, next: nil))
		#expect(model.status(of: .smallJob) == .skipped)
		#expect(model.currentStep == nil)
		#expect(model.phase == .tryThese)
		#expect(model.completedCount == 0)
		#expect(model.skippedCount == 5)
		#expect(model.summary == "Skipped")
		// Further skips do nothing once finished.
		#expect(model.skip() == nil)
	}

	@Test func mixedDoneAndSkippedSummarisesAccurately() {
		var model = FirstRunModel()
		#expect(model.receive(.heardSpeech) == .completed(.sayHi, next: .pointWifi))
		#expect(model.skip() == .skipped(.pointWifi, next: .showThis))
		#expect(model.receive(.showSent) == .completed(.showThis, next: .dictate))
		#expect(model.skip() == .skipped(.dictate, next: .smallJob))
		#expect(model.receive(.confirmShown) == .completed(.smallJob, next: nil))
		#expect(model.phase == .tryThese)
		#expect(model.completedCount == 3)
		#expect(model.skippedCount == 2)
		#expect(model.summary == "3 done, 2 skipped")
	}

	@Test func skipAllPreservesDoneStepsAndLeavesTryThese() {
		var fromStart = FirstRunModel()
		#expect(fromStart.skipAll() == .skippedAll)
		#expect(fromStart.phase == .tryThese)
		#expect(fromStart.currentStep == nil)
		#expect(fromStart.skippedCount == 5)
		#expect(fromStart.skipAll() == nil)

		var midWay = FirstRunModel()
		midWay.receive(.heardSpeech)
		midWay.receive(.pointed)
		#expect(midWay.skipAll() == .skippedAll)
		#expect(midWay.status(of: .sayHi) == .done)
		#expect(midWay.status(of: .pointWifi) == .done)
		#expect(midWay.status(of: .showThis) == .skipped)
		#expect(midWay.status(of: .dictate) == .skipped)
		#expect(midWay.status(of: .smallJob) == .skipped)
		#expect(midWay.phase == .tryThese)
		#expect(midWay.summary == "2 done, 3 skipped")
	}

	@Test func finishLeavesTryTheseAndDismissClosesIt() {
		var model = FirstRunModel()
		#expect(model.dismissTryThese() == nil)  // cannot dismiss before reaching Try these
		#expect(model.finish() == .finished)
		#expect(model.phase == .tryThese)
		#expect(model.isShowingTryThese)
		#expect(model.finish() == nil)

		#expect(model.dismissTryThese() == .dismissedTryThese)
		#expect(model.phase == .dismissed)
		#expect(model.isTryTheseDismissed)
		#expect(!model.isShowingTryThese)
		#expect(model.dismissTryThese() == nil)
	}

	@Test func replayResetsFromAnyPhase() {
		var model = FirstRunModel()
		model.receive(.heardSpeech)
		model.receive(.pointed)
		model.receive(.showSent)
		model.receive(.dictated("hello"))
		model.receive(.confirmShown)
		model.dismissTryThese()
		#expect(model.phase == .dismissed)
		#expect(model.lastDictatedText == "hello")

		#expect(model.replay() == .replayed)
		#expect(model.phase == .active)
		#expect(model.currentStep == .sayHi)
		#expect(model.completedCount == 0)
		#expect(model.skippedCount == 0)
		#expect(model.lastDictatedText.isEmpty)
		#expect(model.lastCompletedStep == nil)
		#expect(model.status(of: .sayHi) == .current)
		#expect(model.status(of: .smallJob) == .pending)
	}

	@Test func restoresFromPersistedSettings() {
		let pending = FirstRunModel(settings: FirstRunSettings(isDone: false, isTryTheseDismissed: false))
		#expect(pending.phase == .active)
		#expect(pending.currentStep == .sayHi)

		let showingCard = FirstRunModel(settings: FirstRunSettings(isDone: true, isTryTheseDismissed: false))
		#expect(showingCard.phase == .tryThese)
		#expect(showingCard.currentStep == nil)

		let dismissed = FirstRunModel(settings: FirstRunSettings(isDone: true, isTryTheseDismissed: true))
		#expect(dismissed.phase == .dismissed)
		#expect(dismissed.currentStep == nil)
	}

	@Test func usesConfiguredKeyLabelsFromDictationSettings() {
		var dictation = DictationSettings()
		#expect(FirstRunStep.sayHi.instruction(dictation: dictation).contains(dictation.talkLabel))
		#expect(FirstRunStep.showThis.instruction(dictation: dictation).contains(dictation.showLabel))
		#expect(FirstRunStep.showThis.glyphs(dictation: dictation) == dictation.showGlyphs)
		#expect(FirstRunStep.dictate.instruction(dictation: dictation).contains(dictation.dictateLabel))

		dictation.key = .rightCommand
		dictation.dictationKey = .rightOption
		#expect(FirstRunStep.sayHi.instruction(dictation: dictation).contains("right ⌘"))
		#expect(FirstRunStep.showThis.instruction(dictation: dictation).contains("right ⌘ ⌥"))
		#expect(FirstRunStep.showThis.glyphs(dictation: dictation) == [DictationKey.rightCommand.glyph, .option])
		#expect(FirstRunStep.dictate.instruction(dictation: dictation).contains("right ⌥"))

		let ideas = TryTheseIdea.defaults(dictation: dictation)
		#expect(ideas.count == 6)
		#expect(ideas.first?.prompt.contains("right ⌘ ⌥") == true)
		#expect(ideas.contains { $0.prompt.contains("FileVault") })
		#expect(ideas.contains { $0.prompt.contains("right ⌥") })
	}
}

@Suite struct FirstRunPersistenceTests {
	@Test func oldConfigWithoutFirstRunLoadsDefaults() throws {
		let legacy = #"{"isSilentMode": true, "hasCompletedOnboarding": true}"#
		let config = try Config.decoded(data: Data(legacy.utf8))
		#expect(config.isSilentMode)
		#expect(config.hasCompletedOnboarding)
		#expect(config.firstRun == FirstRunSettings(isDone: false, isTryTheseDismissed: false))
	}

	@Test func configRoundTripsFirstRunFields() throws {
		var original = Config()
		original.firstRun.isDone = true
		original.firstRun.isTryTheseDismissed = true
		let encoded = try JSONEncoder().encode(original)
		let decoded = try Config.decoded(data: encoded)
		#expect(decoded == original)
		#expect(decoded.firstRun.isDone)
		#expect(decoded.firstRun.isTryTheseDismissed)
	}

	@Test func partialAndInvalidFirstRunFieldsKeepDefaultsAndSiblings() throws {
		let partial = #"{"firstRun": {"isDone": true}}"#
		let parsed = try Config.decoded(data: Data(partial.utf8))
		#expect(parsed.firstRun.isDone)
		#expect(!parsed.firstRun.isTryTheseDismissed)

		let invalid = #"{"firstRun": {"isDone": "yes", "isTryTheseDismissed": true}, "isSilentMode": true}"#
		let read = try Config.read(data: Data(invalid.utf8))
		#expect(!read.config.firstRun.isDone)
		#expect(read.config.firstRun.isTryTheseDismissed)
		#expect(read.config.isSilentMode)
	}
}

@MainActor @Suite struct FirstRunSessionAndHooksTests {
	@Test func sessionNotifiesHooksAcrossLifecycle() {
		var stepsSeen: [FirstRunStep?] = []
		var finishCount = 0
		var dismissCount = 0
		var replayCount = 0
		var persisted: [FirstRunSettings] = []

		let session = FirstRunSession(
			model: FirstRunModel(),
			hooks: FirstRunHooks(
				onStep: { stepsSeen.append($0) },
				onFinish: { _ in finishCount += 1 },
				onDismissTryThese: { dismissCount += 1 },
				onReplay: { replayCount += 1 },
				onPersist: { persisted.append($0) }
			)
		)

		session.receive(.heardSpeech)
		session.receive(.pointed)
		session.receive(.showSent)
		session.receive(.dictated("Hello from test"))
		#expect(session.practiceText == "Hello from test")
		session.receive(.confirmShown)

		#expect(stepsSeen == [.pointWifi, .showThis, .dictate, .smallJob, nil])
		#expect(finishCount == 1)
		#expect(persisted.last == FirstRunSettings(isDone: true, isTryTheseDismissed: false))

		session.dismissTryThese()
		#expect(dismissCount == 1)
		#expect(persisted.last == FirstRunSettings(isDone: true, isTryTheseDismissed: true))

		session.replay()
		#expect(replayCount == 1)
		#expect(session.practiceText.isEmpty)
		#expect(stepsSeen.last == .sayHi)
		#expect(persisted.last == FirstRunSettings(isDone: false, isTryTheseDismissed: false))
	}

	@Test func settingsReplayResetsFlagsAndFiresHookOrNotification() {
		var config = Config()
		config.firstRun.isDone = true
		config.firstRun.isTryTheseDismissed = true
		let settings = SettingsModel(config: config)

		var hookCalled = false
		settings.onReplayFirstRun = { hookCalled = true }
		settings.replayFirstRun()
		#expect(hookCalled)
		#expect(!settings.config.firstRun.isDone)
		#expect(!settings.config.firstRun.isTryTheseDismissed)

		// Without a closure wired, posts `.replayFirstRun`.
		settings.onReplayFirstRun = nil
		settings.config.firstRun.isDone = true
		var receivedNotification = false
		let token = NotificationCenter.default.addObserver(
			forName: .replayFirstRun, object: nil, queue: nil
		) { _ in
			receivedNotification = true
		}
		defer { NotificationCenter.default.removeObserver(token) }
		settings.replayFirstRun()
		#expect(receivedNotification)
		#expect(!settings.config.firstRun.isDone)
	}

	@Test func rendersEveryStepAndTryTheseCardToPNG() throws {
		let envDir = ProcessInfo.processInfo.environment["FIRST_RUN_PREVIEW_DIR"]
		let outputDir: URL
		let shouldCleanUp: Bool
		if let envDir, !envDir.isEmpty {
			outputDir = URL(fileURLWithPath: envDir)
			shouldCleanUp = false
		} else {
			outputDir = FileManager.default.temporaryDirectory
				.appendingPathComponent("first-run-preview-\(UUID().uuidString)")
			shouldCleanUp = true
		}
		defer { if shouldCleanUp { try? FileManager.default.removeItem(at: outputDir) } }

		let files = FirstRunPreview.renderGallery(to: outputDir)
		#expect(files.count == 9)
		for url in files {
			let data = try Data(contentsOf: url)
			#expect(data.count > 1000)
		}
	}
}
