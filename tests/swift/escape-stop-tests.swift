import Foundation
import Testing

@testable import PixelZen

/// Esc while Zen uses the screen out of sight stops whatever is using it (docs/zen/FOUNDATION-PLAN.md §4).
@Suite struct EscapeStopTests {
	private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
	private func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }

	private func whom(
		isWorking: Bool = false, isCardOpen: Bool = false, tasks: [String] = ["t1", "t2"], usedAt: [String: Date]
	) -> EscapeStop.Whom {
		EscapeStop.whom(
			isWorking: isWorking, isCardOpen: isCardOpen, tasks: tasks, usedAt: usedAt, now: now, within: 6)
	}

	@Test func nobodyWhenNothingUsedTheScreen() {
		#expect(whom(usedAt: [:]).isNobody)
		#expect(whom(isWorking: true, usedAt: [:]).isNobody)
	}

	@Test func theTaskThatJustUsedItStops() {
		#expect(whom(usedAt: ["t2": ago(2)]) == .init(jobs: ["t2"]))
		#expect(whom(usedAt: ["t1": ago(1), "t2": ago(5)]) == .init(jobs: ["t1", "t2"]))
	}

	@Test func aWhileAgoDoesntCount() {
		#expect(whom(usedAt: ["t1": ago(7), "t2": ago(2)]) == .init(jobs: ["t2"]))
		#expect(whom(usedAt: ["t1": ago(6)]).isNobody)
	}

	@Test func onlyATaskThatsGoingStops() {
		#expect(whom(tasks: ["t2"], usedAt: ["t1": ago(1)]).isNobody)
	}

	@Test func yourRequestStopsOnlyWhileItWorksOutOfSight() {
		#expect(whom(isWorking: true, usedAt: ["": ago(1)]) == .init(isYours: true))
		#expect(whom(isWorking: false, usedAt: ["": ago(1)]).isNobody)
		#expect(whom(isWorking: true, usedAt: ["": ago(1), "t1": ago(1)]) == .init(isYours: true, jobs: ["t1"]))
	}

	@Test func anOpenCardIsClosedFirstAndTheTaskGoesOn() {
		#expect(whom(isCardOpen: true, usedAt: ["t1": ago(1)]).isNobody)
		// Your request working out of sight still stops, as it always did.
		#expect(whom(isWorking: true, isCardOpen: true, usedAt: ["": ago(1), "t1": ago(1)]) == .init(isYours: true))
	}
}
