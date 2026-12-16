import Testing

@testable import PixelZen

/// Stop means stop (docs/zen/FOUNDATION-PLAN.md §4): what a stopped task, or your stopped request, still asks for is
/// refused until it's carried on.
@Suite struct ControlGateTests {
	@Test func nobodyIsStoppedAtFirst() {
		let gate = ControlGate()
		#expect(gate.allows("t1"))
		#expect(gate.allows(""))
	}

	@Test func aStoppedTaskIsRefusedUntilItsCarriedOn() {
		var gate = ControlGate()
		gate.stop("t1")
		#expect(!gate.allows("t1"))
		// The others go on.
		#expect(gate.allows("t2"))
		#expect(gate.allows(""))
		gate.carryOn("t1")
		#expect(gate.allows("t1"))
	}

	@Test func runningSentBeforeTheBrainHeardOfTheStopOpensNothing() {
		var gate = ControlGate()
		gate.stop("t1")
		gate.brainSays(job: "t1", isGoing: true)  // on its way when you pressed Stop
		#expect(!gate.allows("t1"))
		gate.brainSays(job: "t1", isGoing: false)  // the brain stopped it
		#expect(!gate.allows("t1"))
		// Now a task that runs again was carried on: the conversation messaged it.
		gate.brainSays(job: "t1", isGoing: true)
		#expect(gate.allows("t1"))
	}

	@Test func aTaskThatEndedAsYouStoppedItSettlesTheStopToo() {
		var gate = ControlGate()
		gate.stop("t1")
		gate.brainSays(job: "t1", isGoing: false)  // done, just before the brain heard
		#expect(!gate.allows("t1"))
		gate.brainSays(job: "t1", isGoing: true)  // messaged afterwards
		#expect(gate.allows("t1"))
	}

	@Test func stoppingAgainKeepsWhatTheBrainSaidOfTheFirstStop() {
		var gate = ControlGate()
		gate.stop("t1")
		gate.brainSays(job: "t1", isGoing: false)
		// Stop on a card that was behind: the brain says nothing of this one.
		gate.stop("t1")
		#expect(!gate.allows("t1"))
		gate.brainSays(job: "t1", isGoing: true)
		#expect(gate.allows("t1"))
	}

	@Test func whatTheBrainSaysOfATaskThatWasntStoppedChangesNothing() {
		var gate = ControlGate()
		gate.brainSays(job: "t1", isGoing: false)
		#expect(gate.allows("t1"))
		gate.brainSays(job: "t1", isGoing: true)
		#expect(gate.allows("t1"))
	}

	@Test func yourStoppedRequestIsRefusedUntilYouAskSomethingNew() {
		var gate = ControlGate()
		gate.stop("")
		#expect(!gate.allows(""))
		#expect(gate.allows("t1"))
		gate.brainRestarted()
		#expect(!gate.allows(""))
		gate.carryOn("")
		#expect(gate.allows(""))
	}

	@Test func afterARestartWhatTheNewBrainSaysIsNews() {
		var gate = ControlGate()
		gate.stop("t1")
		gate.brainRestarted()
		#expect(!gate.allows("t1"))
		gate.brainSays(job: "t1", isGoing: true)
		#expect(gate.allows("t1"))
	}
}
