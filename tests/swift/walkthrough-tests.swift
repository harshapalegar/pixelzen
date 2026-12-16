import Foundation
import Testing

@testable import PixelZen

struct WalkthroughTests {
	private func plan(_ count: Int = 6) throws -> Walkthrough {
		try #require(
			Walkthrough(
				goal: "Find FileVault",
				instructions: (0..<count).map { .init(caption: "Step \($0 + 1)", say: "Go to step \($0 + 1)") }))
	}

	@Test func nextFinishesAllSixSteps() throws {
		var plan = try plan()
		#expect(plan.index == 1)
		for index in 2...6 {
			#expect(plan.move(.next) == .stepDone)
			#expect(plan.index == index)
		}
		#expect(plan.move(.next) == .finished)
		#expect(plan.phase == .finished)
		#expect(plan.summary == "6 done, 0 skipped")
	}

	@Test func backReopensThePreviousStep() throws {
		var plan = try plan()
		#expect(plan.move(.back) == nil)
		#expect(plan.index == 1)
		_ = plan.move(.next)
		_ = plan.move(.next)
		#expect(plan.move(.back) == .stepChanged)
		#expect(plan.index == 2)
		#expect(plan.steps.map(\.status) == [.done, .current, .pending, .pending, .pending, .pending])
	}

	@Test func skipCountsInTheSummary() throws {
		var plan = try plan()
		_ = plan.move(.next)
		#expect(plan.move(.skip) == .stepSkipped)
		#expect(plan.steps[1].status == .skipped)
		#expect(plan.index == 3)
		for _ in 3...6 { _ = plan.move(.next) }
		#expect(plan.summary == "5 done, 1 skipped")
	}

	@Test func longPlanIsCutAndReported() throws {
		let plan = try plan(21)
		#expect(plan.steps.count == 20)
		#expect(plan.omitted == 1)
		#expect(plan.planNote == "Kept the first 20 steps. 1 remaining step was left out.")
		#expect(try self.plan(20).planNote == nil)
		#expect(Walkthrough(goal: "Empty", instructions: []) == nil)
	}

	@Test func clickMustBeInsideAndChangeSomething() {
		let frame = CGRect(x: 10, y: 10, width: 30, height: 20)
		let before = WalkthroughEvidence.Reading(value: 0)
		let after = WalkthroughEvidence.Reading(value: 1)
		#expect(
			WalkthroughEvidence.completes(
				.click, before: before, after: after, clickInFrame: frame.contains(CGPoint(x: 20, y: 20))))
		#expect(
			!WalkthroughEvidence.completes(
				.click, before: before, after: after, clickInFrame: frame.contains(CGPoint(x: 5, y: 20))))
		#expect(!WalkthroughEvidence.completes(.click, before: before, after: before, clickInFrame: true))
		#expect(
			WalkthroughEvidence.completes(.click, before: before, after: before, clickInFrame: false, saidNext: true))
	}

	@Test func evidenceCoversFieldsWindowsSheetsAndPages() {
		let before = WalkthroughEvidence.Reading(fieldHasText: false, window: 1, title: 2, sheets: [], address: 3)
		var reading = before
		reading.fieldHasText = true
		#expect(WalkthroughEvidence.completes(.field, before: before, after: reading, clickInFrame: false))
		#expect(!WalkthroughEvidence.completes(.field, before: reading, after: reading, clickInFrame: false))
		for change in [
			WalkthroughEvidence.Reading(window: 2),
			WalkthroughEvidence.Reading(title: 3),
			WalkthroughEvidence.Reading(sheets: [4]),
			WalkthroughEvidence.Reading(address: 4),
		] {
			#expect(WalkthroughEvidence.completes(.navigation, before: before, after: change, clickInFrame: false))
			#expect(WalkthroughEvidence.completes(.click, before: before, after: change, clickInFrame: true))
			#expect(!WalkthroughEvidence.completes(.click, before: before, after: change, clickInFrame: false))
		}
		#expect(!WalkthroughEvidence.completes(.automatic, before: before, after: .init(), clickInFrame: true))
		#expect(!WalkthroughEvidence.completes(.spoken, before: before, after: reading, clickInFrame: true))
	}

	@Test func failedStepWaitsForRetryOrSkip() throws {
		var plan = try plan()
		#expect(plan.move(.fail) == .failed)
		#expect(plan.current.status == .failed)
		#expect(Walkthrough.failurePrompt == "That didn't work. Try again, or skip it?")
		#expect(plan.move(.next) == nil)
		#expect(plan.move(.resume) == nil)
		#expect(plan.move(.detour(awayFor: 11)) == .paused)
		#expect(plan.move(.resume) == .failed)
		#expect(plan.current.status == .failed)
		#expect(plan.move(.retry) == .stepChanged)
		#expect(plan.current.status == .current)
		#expect(plan.move(.fail) == .failed)
		#expect(plan.move(.skip) == .stepSkipped)
		#expect(plan.index == 2)
	}

	@Test func detourPausesOnlyAfterTenSecondsAndKeepsTheStep() throws {
		var plan = try plan()
		_ = plan.move(.next)
		_ = plan.move(.next)
		#expect(plan.move(.detour(awayFor: 9)) == nil)
		#expect(plan.move(.detour(awayFor: 10)) == nil)
		#expect(plan.phase == .running)
		#expect(plan.move(.detour(awayFor: 11)) == .paused)
		#expect(plan.phase == .paused)
		#expect(plan.move(.next) == nil)
		#expect(plan.move(.resume) == .resumed)
		#expect(plan.index == 3)
		#expect(plan.phase == .running)
	}

	@Test func roundTripAndFutureFields() throws {
		var plan = try plan()
		_ = plan.move(.next)
		let data = try JSONEncoder().encode(plan)
		#expect(try JSONDecoder().decode(Walkthrough.self, from: data) == plan)
		var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
		object["futureOption"] = ["flag": true]
		var steps = try #require(object["steps"] as? [[String: Any]])
		steps[1]["moreEvidence"] = 42
		object["steps"] = steps
		let newer = try JSONSerialization.data(withJSONObject: object)
		#expect(try JSONDecoder().decode(Walkthrough.self, from: newer) == plan)
		object["index"] = 99
		let malformed = try JSONSerialization.data(withJSONObject: object)
		#expect(throws: DecodingError.self) { try JSONDecoder().decode(Walkthrough.self, from: malformed) }
		#expect(plan.pausedForRestore().phase == .paused)
		#expect(plan.pausedForRestore().index == 2)
	}

	@Test @MainActor func journalOnlyAppendsAndCanIgnoreAnIncompleteRecord() throws {
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		let file = folder.appendingPathComponent("thread.jsonl")
		defer { try? FileManager.default.removeItem(at: folder) }
		var plan = try plan()
		try WalkthroughJournal.append(plan, to: file)
		let initial = try Data(contentsOf: file)
		let handle = try FileHandle(forWritingTo: file)
		try handle.seekToEnd()
		try handle.write(contentsOf: Data("{".utf8))
		try handle.close()
		#expect(try WalkthroughJournal.latest(in: file) == plan)
		_ = plan.move(.next)
		try WalkthroughJournal.append(plan, to: file)
		#expect(try Data(contentsOf: file).starts(with: initial))
		#expect(try WalkthroughJournal.latest(in: file) == plan)
	}

	@Test @MainActor func readOnlyWalkthroughOnlyChangesGuidance() throws {
		let display = Display()
		let points = PointSession(display: display)
		let session = WalkthroughSession(points: points)
		var trust = TrustSettings()
		trust.level = .readOnly
		#expect(TrustPolicy.decide(tool: "mcp__zen__guide_steps", input: "pay now", settings: trust) == .allow)
		#expect(TrustPolicy.decide(tool: "mcp__zen__press", input: "pay now", settings: trust) != .allow)
		var updates = [WalkthroughEvent]()
		session.onEvent = { updates.append($0) }
		_ = try session.start(id: UUID(), instructions: try plan().steps.map(\.instruction), job: nil)
		for move: Walkthrough.Move in [
			.next, .back, .skip, .detour(awayFor: 11), .resume, .fail, .retry, .stop,
		] {
			session.move(move)
		}
		#expect(display.calls == 0)
		#expect(
			updates.map(\.kind) == [
				.stepDone, .stepChanged, .stepSkipped, .paused, .resumed, .failed, .stepChanged, .finished,
			])
		#expect(updates.last?.message == "0 done, 1 skipped")
		#expect(session.progress?.phase == .finished)
		#expect(!session.handleUtterance("next"))
	}

	@Test func voiceCommandsAreWholeUtterances() {
		#expect(WalkthroughVoiceCommand.classify("Next.") == .next)
		#expect(WalkthroughVoiceCommand.classify(" done ") == .next)
		#expect(WalkthroughVoiceCommand.classify("Back!") == .back)
		#expect(WalkthroughVoiceCommand.classify("Skip") == .skip)
		#expect(WalkthroughVoiceCommand.classify("STOP") == .stop)
		#expect(WalkthroughVoiceCommand.classify("Continue.") == .resume)
		#expect(WalkthroughVoiceCommand.classify("Try again") == .retry)
		#expect(WalkthroughVoiceCommand.classify("What's next?") == nil)
		#expect(WalkthroughVoiceCommand.classify("Back up my files") == nil)
	}

	@Test func commandsMayHaveWordsAroundThem() {
		for said in ["Okay, continue others.", "Continue with the rest", "okay, carry on please", "Keep going"] {
			#expect(WalkthroughVoiceCommand.classify(said) == .resume, "\(said)")
		}
		for said in ["Okay, next.", "That's done", "Yes, I've done it", "Go to the next step, please"] {
			#expect(WalkthroughVoiceCommand.classify(said) == .next, "\(said)")
		}
		#expect(WalkthroughVoiceCommand.classify("Skip this one please") == .skip)
		#expect(WalkthroughVoiceCommand.classify("Okay, go back") == .back)
		for said in [
			"Okay", "Yes, please", "Continue the report I was writing", "Skip the intro of this video",
			"Go back to the notch", "Done? Is it", "Next week I have a meeting", "Okay, now what", "",
		] {
			#expect(WalkthroughVoiceCommand.classify(said) == nil, "\(said)")
		}
	}

	@Test func aJumpTakesThePlanAlong() throws {
		var plan = try plan(5)
		// The step left counts as done, those jumped over as skipped.
		#expect(plan.move(.jump(to: 3)) == .stepChanged)
		#expect(plan.steps.map(\.status) == [.done, .skipped, .current, .pending, .pending])
		// One that had failed didn't get done; it works from paused too.
		_ = plan.move(.fail)
		_ = plan.move(.detour(awayFor: 11))
		#expect(plan.move(.jump(to: 4)) == .stepChanged)
		#expect(plan.phase == .running && plan.index == 4)
		#expect(plan.steps.map(\.status) == [.done, .skipped, .skipped, .current, .pending])
		#expect(plan.move(.jump(to: 2)) == .stepChanged)
		#expect(plan.steps.map(\.status) == [.done, .current, .skipped, .pending, .pending])
		#expect(plan.move(.jump(to: 6)) == nil && plan.move(.jump(to: 0)) == nil)
		_ = plan.move(.stop)
		#expect(plan.move(.jump(to: 1)) == nil)
	}

	@Test func aClickOnSomethingUnreadableIsEnough() {
		typealias Reading = WalkthroughEvidence.Reading
		let wait = WalkthroughEvidence.unreadableWait
		func isEnough(
			_ kind: Walkthrough.EvidenceKind, _ before: Reading?, after seconds: TimeInterval, isBrowser: Bool = false
		) -> Bool {
			WalkthroughEvidence.clickIsEnough(kind, before: before, sinceClick: seconds, isBrowser: isBrowser)
		}
		#expect(isEnough(.automatic, Reading(window: 1), after: wait) == true)
		#expect(isEnough(.automatic, nil, after: wait) == true)
		#expect(isEnough(.automatic, Reading(), after: wait - 0.1) == false)
		#expect(isEnough(.automatic, Reading(), after: wait, isBrowser: true) == false)
		// It can be read, and stayed as it was: that's still asked about.
		#expect(isEnough(.automatic, Reading(value: 0), after: 60) == false)
		#expect(isEnough(.field, Reading(), after: 60) == false)
	}

	@MainActor private func openSession(_ count: Int = 4) throws -> (
		session: WalkthroughSession, id: UUID, events: () -> [WalkthroughEvent]
	) {
		let session = WalkthroughSession(points: PointSession(display: Display()))
		let log = EventLog()
		session.onEvent = { log.events.append($0) }
		let id = UUID()
		_ = try session.start(id: id, instructions: try plan(count).steps.map(\.instruction), job: nil)
		return (session, id, { log.events })
	}

	@MainActor private final class EventLog { var events: [WalkthroughEvent] = [] }

	/// 16 Dec: "That didn't work", then "Okay, continue others": point_at for step 2 was refused and the plan stayed at 1.
	@Test @MainActor func afterYouSpeakTheEngineMayPointAtAnyStep() throws {
		let (session, id, _) = try openSession()
		session.move(.fail)
		let second = PointTarget.Step(index: 2, total: 4)
		#expect(throws: ControlError.self) { try session.checkPoint(second, id: id, job: nil) }
		session.personAsked("What about the other ones?")
		try session.checkPoint(second, id: id, job: nil)
		// Not a task's point, nor a step the plan hasn't got.
		#expect(throws: ControlError.self) { try session.checkPoint(second, id: id, job: "t1") }
		#expect(throws: ControlError.self) {
			try session.checkPoint(.init(index: 5, total: 4), id: id, job: nil)
		}
		// The plan moving on by itself ends that.
		session.move(.skip)
		#expect(throws: ControlError.self) {
			try session.checkPoint(.init(index: 4, total: 4), id: id, job: nil)
		}
	}

	@Test @MainActor func continueGoesPastAFailedStep() throws {
		let (session, _, events) = try openSession()
		session.move(.fail)
		#expect(session.progress?.isFailed == true)  // the card shows Try again and Skip
		#expect(session.handleUtterance("Okay, continue others"))
		#expect(session.walkthrough?.index == 2 && session.progress?.isFailed == false)
		#expect(events().last?.kind == .stepSkipped && events().last?.reread == true)
		// Nothing to continue: the step is under way, so it's for the engine.
		#expect(!session.handleUtterance("continue"))
		// Away and back at one that had failed: pointed at again, not just asked about again.
		session.move(.fail)
		session.move(.detour(awayFor: 11))
		#expect(session.continueOn())
		#expect(session.walkthrough?.current.status == .current && events().last?.reread == true)
		// "Next" while it's paused goes on and moves.
		session.move(.detour(awayFor: 11))
		#expect(session.handleUtterance("next"))
		#expect(session.walkthrough?.index == 3 && session.walkthrough?.phase == .running)
	}

	@Test @MainActor func comingBackToAFailedStepIsntSaidAgain() throws {
		let (session, _, events) = try openSession()
		session.move(.fail)
		#expect(events().last?.message == Walkthrough.failurePrompt)
		session.move(.detour(awayFor: 11))
		session.move(.resume)
		#expect(events().last?.kind == .failed && events().last?.message == nil)
	}

	@Test @MainActor func aWalkthroughPausedAWhileOnlyTakesContinueAndEnds() throws {
		let (session, _, events) = try openSession()
		session.becomeQuiet()
		#expect(!session.isQuiet)  // it isn't paused
		session.move(.detour(awayFor: 11))
		#expect(session.command(in: "next") == .next)
		session.becomeQuiet()
		#expect(session.isQuiet)
		#expect(session.command(in: "next") == nil && session.command(in: "go back") == nil)
		#expect(session.command(in: "continue") == .resume)
		#expect(session.handleUtterance("continue") && !session.isQuiet)

		session.expire()
		#expect(session.walkthrough == nil && session.progress == nil)
		#expect(events().last?.kind == .finished)
		let count = events().count
		session.expire()
		#expect(events().count == count)
	}

	@Test @MainActor func aNewWalkthroughTakesAnOldOnesPlaceOnceYouAsk() throws {
		let (session, id, _) = try openSession()
		let steps = try plan(2).steps.map(\.instruction)
		#expect(throws: ControlError.self) { _ = try session.start(id: UUID(), instructions: steps, job: nil) }
		session.personAsked("Show me how to change the sound")
		#expect(throws: ControlError.self) { _ = try session.start(id: UUID(), instructions: steps, job: "t1") }
		_ = try session.start(id: UUID(), instructions: steps, job: nil)
		#expect(session.walkthrough?.id != id && session.walkthrough?.steps.count == 2)
		#expect(session.walkthrough?.goal == "Show me how to change the sound")
	}

	@Test @MainActor func onlyARecentWalkthroughComesBack() throws {
		let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
		defer { try? FileManager.default.removeItem(at: file) }
		#expect(!WalkthroughJournal.isRecent(file))
		try WalkthroughJournal.append(try plan(), to: file)
		#expect(WalkthroughJournal.isRecent(file))
		#expect(!WalkthroughJournal.isRecent(file, now: Date().addingTimeInterval(Walkthrough.endsAfter + 1)))
	}

	@Test func backFromFailedStepResetsItToPending() throws {
		var plan = try plan()
		_ = plan.move(.next)
		#expect(plan.index == 2)
		#expect(plan.move(.fail) == .failed)
		#expect(plan.move(.back) == .stepChanged)
		#expect(plan.index == 1)
		#expect(plan.steps[1].status == .pending)
		#expect(plan.move(.next) == .stepDone)
		#expect(plan.index == 2)
		#expect(plan.current.status == .current)
	}

	@Test @MainActor func restoreSyncCheckPointAndIdleMonitoring() throws {
		let display = Display()
		let points = PointSession(display: display)
		let session = WalkthroughSession(points: points, observesMac: true)
		let id = UUID()
		let instructions = try plan(3).steps.map(\.instruction)
		_ = try session.start(id: id, instructions: instructions, job: nil)
		// Before any point_at, nothing is on screen so no polling timer runs.
		#expect(!session.hasActiveTimer)
		#expect(!session.hasWorkspaceObserver)

		#expect(throws: ControlError.self) {
			try session.checkPoint(.init(index: 2, total: 3), id: id, job: nil)
		}
		#expect(throws: ControlError.self) {
			try session.checkPoint(.init(index: 1, total: 3), id: UUID(), job: nil)
		}
		try session.checkPoint(.init(index: 1, total: 3), id: id, job: nil)

		var saved = try #require(session.walkthrough)
		_ = saved.move(.next)
		session.restore(saved)
		#expect(session.walkthrough?.phase == .paused)
		#expect(session.walkthrough?.index == 2)
		#expect(!session.hasActiveTimer)
		#expect(!session.hasWorkspaceObserver)

		var synced: [WalkthroughEvent] = []
		session.onEvent = { synced.append($0) }
		session.syncPausedPlan()
		#expect(synced.count == 1)
		#expect(synced.first?.kind == .paused)
		#expect(synced.first?.index == 2)
		#expect(synced.first?.reread == false)

		session.clear()
		#expect(session.walkthrough == nil)
		#expect(!session.hasActiveTimer)
		#expect(!session.hasWorkspaceObserver)
	}

	@Test func browserRereadsWhenReadyOrAfterFiveSeconds() {
		#expect(!WalkthroughEvidence.shouldReread(isBrowser: true, busy: true, elapsed: 4.9))
		#expect(!WalkthroughEvidence.shouldReread(isBrowser: true, busy: nil, elapsed: 4.9))
		#expect(WalkthroughEvidence.shouldReread(isBrowser: true, busy: true, elapsed: 5))
		#expect(WalkthroughEvidence.shouldReread(isBrowser: true, busy: false, elapsed: 0.5))
		#expect(WalkthroughEvidence.shouldReread(isBrowser: false, busy: nil, elapsed: 0))
	}

	@MainActor private final class Display: RingDisplay {
		private(set) var calls = 0
		var shownFrame: CGRect? { nil }
		func show(_ ring: RingSpec) { calls += 1 }
		func showOffscreen(edge: RingEdge, windowFrame: CGRect, caption: String) { calls += 1 }
		func move(to frame: CGRect) { calls += 1 }
		func hide() { calls += 1 }
		func end(_ reason: RingEnding) { calls += 1 }
	}
}
