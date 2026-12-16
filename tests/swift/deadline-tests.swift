import Foundation
import Testing
import os

@testable import PixelZen

/// Work that may never end (a stuck model) is waited for only so long.
@Suite struct DeadlineTests {
	struct Broken: Error {}

	/// Never answers, and doesn't notice it's cancelled.
	private static func stuck() async -> String {
		await withCheckedContinuation { done in
			DispatchQueue.global().asyncAfter(deadline: .now() + 20) { done.resume(returning: "late") }
		}
	}

	@Test(.timeLimit(.minutes(1))) func workThatNeverAnswersIsLeftBehind() async {
		let started = Date()
		await #expect(throws: Deadline.Passed.self) {
			try await Deadline.run(within: 0.1) { await Self.stuck() }
		}
		await #expect(throws: Deadline.Passed.self) {
			try await Deadline.run(within: 0.1, stopsLate: true) { await Self.stuck() }
		}
		#expect(Date().timeIntervalSince(started) < 5)
	}

	@Test(.timeLimit(.minutes(1))) func workInTimeIsTheAnswer() async throws {
		#expect(try await Deadline.run(within: 30) { "done" } == "done")
		// A failure comes at once, not once the time is up.
		let started = Date()
		await #expect(throws: Broken.self) { try await Deadline.run(within: 30) { throw Broken() } }
		#expect(Date().timeIntervalSince(started) < 15)
		// The deadline passing after the answer changes nothing (it would resume twice, and crash).
		#expect(try await Deadline.run(within: 0.05) { "done" } == "done")
		try await Task.sleep(nanoseconds: 200_000_000)
	}

	@Test(.timeLimit(.minutes(1)), arguments: [true, false])
	func overdueWorkIsToldToStopOnlyIfAsked(stopsLate: Bool) async throws {
		let wasCancelled = OSAllocatedUnfairLock<Bool?>(initialState: nil)
		await #expect(throws: Deadline.Passed.self) {
			try await Deadline.run(within: 0.05, stopsLate: stopsLate) {
				try? await Task.sleep(nanoseconds: 1_000_000_000)
				wasCancelled.withLock { $0 = Task.isCancelled }
			}
		}
		for _ in 0..<300 where wasCancelled.withLock({ $0 }) == nil { try await Task.sleep(nanoseconds: 10_000_000) }
		#expect(wasCancelled.withLock { $0 } == stopsLate)
	}
}
