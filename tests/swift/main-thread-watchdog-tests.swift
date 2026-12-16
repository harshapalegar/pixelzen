import Foundation
import Testing

@testable import PixelZen

@Suite struct MainThreadWatchdogTests {
	/// A judge whose main thread has answered once: Zen has launched.
	private func launched() -> StallJudge {
		var judge = StallJudge()
		_ = judge.tick(at: 0)
		_ = judge.answered(at: 0)
		return judge
	}

	/// Ticks every half second from `start` to `end`, returning what the judge said at each.
	private func ticks(_ judge: inout StallJudge, from start: Double, to end: Double) -> [StallJudge.Verdict] {
		stride(from: start, through: end, by: 0.5).map { judge.tick(at: $0) }
	}

	@Test func aMainThreadThatAnswersIsNeverReported() {
		var judge = StallJudge()
		for second in stride(from: 0.0, to: 60, by: 0.5) {
			#expect(judge.tick(at: second) == .ask)
			#expect(judge.answered(at: second + 0.01) == nil)
		}
	}

	@Test func aShortStallIsLoggedOnceAndItsEndToo() {
		var judge = launched()
		#expect(judge.tick(at: 0) == .ask)
		let verdicts = ticks(&judge, from: 0.5, to: 3)
		#expect(verdicts.filter { if case .slow = $0 { true } else { false } } == [.slow(2)])
		#expect(!verdicts.contains { if case .frozen = $0 { true } else { false } })
		#expect(judge.answered(at: 3.2) == 3.2)
		#expect(judge.tick(at: 3.5) == .ask)  // a fresh question; the next stall is reported again
	}

	@Test func eightSecondsUnansweredIsAFreeze() {
		var judge = launched()
		#expect(judge.tick(at: 100) == .ask)
		let verdicts = ticks(&judge, from: 100.5, to: 108)
		#expect(verdicts.last == .frozen(8))
		#expect(verdicts.dropLast().allSatisfy { if case .frozen = $0 { false } else { true } })
	}

	@Test func aSlowLaunchIsNotAFreeze() {
		// At login, with every other app starting too. Started again, it only started over.
		var judge = StallJudge()
		#expect(judge.tick(at: 0) == .ask)
		let verdicts = ticks(&judge, from: 0.5, to: 29.5)
		#expect(verdicts.filter { if case .slow = $0 { true } else { false } } == [.slow(2)])
		#expect(!verdicts.contains { if case .frozen = $0 { true } else { false } })
		#expect(judge.answered(at: 29.6) == 29.6)
		// From then on, eight seconds are enough.
		#expect(judge.tick(at: 30) == .ask)
		#expect(ticks(&judge, from: 30.5, to: 38).last == .frozen(8))
	}

	@Test func aLaunchThatNeverEndsIsAFreeze() {
		var judge = StallJudge()
		#expect(judge.tick(at: 0) == .ask)
		#expect(ticks(&judge, from: 0.5, to: 30).last == .frozen(30))
	}

	@MainActor @Test func anAlertOpenedFromAMainQueueBlockIsNotAFreeze() {
		// This test runs in a block of the main queue, which runs no other until it ends. An alert's or a menu's own
		// loop, as here, goes on answering.
		var hasAnswered = false
		MainThreadWatchdog.ask { hasAnswered = true }
		for _ in 0..<40 where !hasAnswered { CFRunLoopRunInMode(.defaultMode, 0.05, false) }
		#expect(hasAnswered)
	}

	@Test func sleepIsNotAFreeze() {
		// A question goes out, the Mac sleeps (no ticks), and wakes: the wait starts again from the wake.
		var judge = launched()
		#expect(judge.tick(at: 0) == .ask)
		#expect(judge.tick(at: 0.5) == .waiting)
		#expect(judge.tick(at: 500) == .waiting)
		#expect(judge.askedAt == 500)
		let verdicts = ticks(&judge, from: 500.5, to: 507.5)
		#expect(!verdicts.contains { if case .frozen = $0 { true } else { false } })
		#expect(judge.tick(at: 508) == .frozen(8))
	}

	@Test func aLateAnswerFromAnEarlierQuestionDoesNothing() {
		var judge = StallJudge()
		#expect(judge.answered(at: 1) == nil)
		#expect(judge.tick(at: 2) == .ask)
	}

	@Test func relaunchesAreLimitedToThreeInTenMinutes() {
		let start = Date(timeIntervalSince1970: 1_000_000)
		var budget = RelaunchBudget()
		for minute in 0..<3 {
			let now = start.addingTimeInterval(Double(minute) * 60)
			#expect(budget.allows(at: now))
			budget = budget.recording(now)
		}
		#expect(!budget.allows(at: start.addingTimeInterval(5 * 60)))
		// Ten minutes after the first, it's allowed again, and old entries are dropped as new ones are kept.
		let later = start.addingTimeInterval(10 * 60 + 1)
		#expect(budget.allows(at: later))
		#expect(budget.recording(later).relaunches.count == 3)
	}

	@Test func theRelaunchBudgetSurvivesOnDisk() throws {
		let file = FileManager.default.temporaryDirectory
			.appendingPathComponent("zen-watchdog-\(UUID().uuidString)/relaunches.json")
		defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
		#expect(RelaunchBudget.load(from: file) == RelaunchBudget())
		let budget = RelaunchBudget().recording(Date(timeIntervalSince1970: 1_000_000))
		budget.save(to: file)
		#expect(RelaunchBudget.load(from: file) == budget)
		try Data("not json".utf8).write(to: file)
		#expect(RelaunchBudget.load(from: file) == RelaunchBudget())
	}
}
