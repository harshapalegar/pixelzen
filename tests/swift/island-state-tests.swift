import Foundation
import Testing

@testable import PixelZen

/// The conversation card: replies and steps land under the request they're for.
@MainActor @Suite struct IslandStateTests {
	private func summary(_ state: IslandState) -> [String] {
		state.exchanges.map { exchange in
			let steps = exchange.steps.isEmpty ? "" : " [\(exchange.steps.joined(separator: ", "))]"
			return "\(exchange.seq.map(String.init) ?? "-") \(exchange.prompt)\(steps) → \(exchange.reply ?? "…")"
		}
	}

	@Test func aReplyGoesUnderItsOwnRequest() {
		let state = IslandState()
		state.asked(prompt: "First", seq: 1)
		state.started(seq: 1)
		state.asked(prompt: "Second", seq: 2)  // queued behind it
		state.step(label: "Reading Gmail")
		state.replied(text: "One", seq: 1)
		state.started(seq: 2)
		state.step(label: "Opening Notes")
		state.replied(text: "Two", seq: 2)
		#expect(summary(state) == ["1 First [Reading Gmail] → One", "2 Second [Opening Notes] → Two"])
	}

	@Test func whatNobodyAskedForStandsOnItsOwn() {
		let state = IslandState()
		state.asked(prompt: "First", seq: 1)
		state.replied(text: "The download is done.", seq: nil)
		state.replied(text: "One", seq: 1)
		#expect(summary(state) == ["1 First → One", "-  → The download is done."])
	}

	@Test func aSecondReplyToARequestDoesNotReplaceTheFirst() {
		let state = IslandState()
		state.asked(prompt: "First", seq: 1)
		state.replied(text: "One", seq: 1)
		state.replied(text: "And one more thing.", seq: 1)
		#expect(summary(state) == ["1 First → One", "1  → And one more thing."])
	}

	/// The request went out while you were still talking, and its first step came before you'd finished.
	@Test func anEarlyAnswerWaitsForItsRequest() {
		let state = IslandState()
		state.started(seq: 1)
		state.step(label: "Reading the calendar")
		state.asked(prompt: "What's on today?", seq: 1)
		state.replied(text: "Nothing.", seq: 1)
		#expect(summary(state) == ["1 What's on today? [Reading the calendar] → Nothing."])
	}

	@Test func anEarlyRequestYouTalkedPastLeavesNothing() {
		let state = IslandState()
		state.asked(prompt: "Before", seq: 1)
		state.replied(text: "Yes", seq: 1)
		state.started(seq: 2)
		state.step(label: "Reading the calendar")
		state.dropped(seq: 2)
		state.step(label: "Late")  // of what was dropped
		#expect(summary(state) == ["1 Before → Yes"])
		state.asked(prompt: "What you really said", seq: 3)
		#expect(summary(state) == ["1 Before → Yes", "3 What you really said → …"])
	}

	@Test func droppingNeverTakesWhatYouAsked() {
		let state = IslandState()
		state.asked(prompt: "Kept", seq: 4)
		state.dropped(seq: 4)
		#expect(summary(state) == ["4 Kept → …"])
	}

	@Test func lateStepsAreNobodys() {
		let state = IslandState()
		state.asked(prompt: "First", seq: 1)
		state.started(seq: 1)
		state.rested()  // stopped
		state.step(label: "Clicking Save")
		#expect(summary(state) == ["1 First → …"])
		#expect(state.workingSeq == nil)
	}

	@Test func theSameStepTwiceIsOne() {
		let state = IslandState()
		state.asked(prompt: "First", seq: 1)
		state.started(seq: 1)
		state.step(label: "Clicking")
		state.step(label: "Clicking")
		state.step(label: "Typing")
		state.step(label: "Clicking")
		#expect(summary(state) == ["1 First [Clicking, Typing, Clicking] → …"])
	}

	@Test func aClearedConversationStaysCleared() {
		let state = IslandState()
		state.asked(prompt: "First", seq: 1)
		state.started(seq: 2)
		state.clearConversation()
		#expect(state.exchanges.isEmpty && state.workingSeq == nil)
		// What was under way then doesn't come back with its next step; what's asked next has its own.
		state.started(seq: 2)
		state.step(label: "Late")
		#expect(state.exchanges.isEmpty)
		state.started(seq: 3)
		state.step(label: "Early")
		#expect(summary(state) == ["3  [Early] → …"])
	}

	@Test func keepsTheLastTwelve() {
		let state = IslandState()
		for seq in 1...15 { state.asked(prompt: "\(seq)", seq: seq) }
		#expect(state.exchanges.map(\.seq) == (4...15).map { $0 })
	}

	// MARK: Tasks

	@Test func runningTasksComeBeforeFinishedOnes() {
		let state = IslandState()
		for id in ["a", "b", "c"] { state.taskStarted(id: id, name: id) }
		#expect(state.shownTasks.map(\.id) == ["b", "c"])
		state.taskFinished(id: "b")
		state.taskFinished(id: "c", status: .failed)
		#expect(state.shownTasks.map(\.id) == ["a", "c"])  // a can still be opened and stopped
		state.taskFinished(id: "a")
		#expect(state.shownTasks.map(\.id) == ["b", "c"])
	}

	@Test func aTaskPickedUpAgainIsNoLongerDone() {
		let state = IslandState()
		state.taskStarted(id: "a", name: "Report")
		let finished = Date(timeIntervalSinceReferenceDate: 800_000_000)
		state.taskFinished(id: "a", status: .failed, at: finished)
		#expect(state.tasks[0].outcomeTitle == "Failed")
		state.taskStarted(id: "a", name: "Report")
		#expect(!state.tasks[0].isDone && state.tasks[0].outcome == nil && state.tasks[0].finishedAt == nil)
		// Ten minutes after it first finished.
		state.removeTask(id: "a", finishedAt: finished)
		#expect(state.tasks.map(\.id) == ["a"])
		let again = finished.addingTimeInterval(590)
		state.taskFinished(id: "a", at: again)
		state.removeTask(id: "a", finishedAt: finished)
		#expect(state.tasks.map(\.id) == ["a"])
		state.removeTask(id: "a", finishedAt: again)
		#expect(state.tasks.isEmpty)
	}

	@Test func aTaskWaitingForYouSaysSo() {
		let state = IslandState()
		state.taskGoing(id: "a", name: "Report", status: .waiting)
		#expect(state.tasks[0].footnote(now: Date()) == "Waiting for you")
		#expect(!state.tasks[0].isDone && state.runningTasks.count == 1)
		state.taskGoing(id: "a", name: "Report", status: .running)
		#expect(state.tasks[0].footnote(now: Date()) == "Working on it")
		state.taskGoing(id: "b", name: "Deck", status: .queued)
		#expect(state.tasks.map(\.progressTitle) == ["Working on it", "Queued"])
	}

	@Test func aPausedTaskIsntAtWorkButKeepsItsCard() {
		let state = IslandState()
		state.taskGoing(id: "p", name: "Song", status: .paused)
		#expect(state.tasks[0].isPaused && state.runningTasks.isEmpty && state.shownTasks.map(\.id) == ["p"])
		state.taskStarted(id: "a", name: "Report")
		state.taskStarted(id: "d", name: "Done one")
		state.taskFinished(id: "d")
		#expect(state.runningTasks.map(\.id) == ["a"])
		#expect(state.shownTasks.map(\.id) == ["p", "a"])  // before what has finished
		state.taskGoing(id: "p", name: "Song", status: .running)
		#expect(state.runningTasks.map(\.id) == ["p", "a"])
		state.taskFinished(id: "p")
		#expect(!state.tasks[0].isPaused)
	}

	@Test func aPausedWalkthroughGivesTheNotchBack() throws {
		let state = IslandState()
		let running = try #require(WalkthroughCardState.start(title: "Wallpaper", instructions: ["One", "Two"]))
		state.walkthrough = running
		state.taskStarted(id: "a", name: "Report")
		#expect(state.restingWalkthrough == running)  // you're in it
		state.walkthrough = running.pausing()
		#expect(state.restingWalkthrough == nil)  // the task is what's happening
		state.taskFinished(id: "a")
		#expect(state.restingWalkthrough != nil)
		state.isWalkthroughQuiet = true
		#expect(state.restingWalkthrough == nil && state.walkthrough != nil)
	}

	@Test func aRestartInterruptsWhatTheBrainWasRunning() {
		let state = IslandState()
		state.taskStarted(id: "a", name: "Rename files")
		state.taskGoing(id: "b", name: "Report", status: .waiting)
		state.taskGoing(id: "p", name: "Paused one", status: .paused)
		state.taskStarted(id: "d", name: "Done one")
		let done = Date(timeIntervalSinceReferenceDate: 800_000_000)
		state.taskFinished(id: "d", at: done)
		let restart = done.addingTimeInterval(60)
		state.tasksInterrupted(at: restart)
		let byId = Dictionary(uniqueKeysWithValues: state.tasks.map { ($0.id, $0) })
		// Not gone, and not done: interrupted.
		#expect(byId["a"]?.outcomeTitle == "Interrupted" && byId["a"]?.isDone == true)
		#expect(byId["b"]?.outcomeTitle == "Interrupted")
		#expect(byId["a"]?.isDoneWell == false)
		#expect(byId["a"]?.footnote(now: restart.addingTimeInterval(120)) == "Ended · 2m ago")
		// A paused one isn't cut off, and a finished one keeps its outcome and time.
		#expect(byId["p"]?.isDone == false && byId["p"]?.progressTitle == "Paused")
		#expect(byId["d"]?.outcomeTitle == "Done" && byId["d"]?.finishedAt == done)
		#expect(byId["d"]?.footnote(now: done.addingTimeInterval(120)) == "Finished · 2m ago")
		// The brain then says the same: nothing changes but the time.
		state.taskFinished(id: "a", status: .interrupted, at: restart)
		#expect(state.tasks.first { $0.id == "a" }?.outcomeTitle == "Interrupted")
	}

	@Test func aCutOffTaskWaitsForContinueOrDiscard() {
		let state = IslandState()
		let at = Date(timeIntervalSinceReferenceDate: 800_000_000)
		// After a launch the app knows nothing of it: the brain's event brings its name, its count and its latest steps.
		state.taskCutOff(id: "a", name: "Numbered files", step: 12, labels: ["Write file 11", "Write file 12"], at: at)
		let card = state.tasks[0]
		#expect(card.isDone && card.isCutOff && card.canContinue && !card.isDoneWell)
		#expect(card.outcomeTitle == "Interrupted")
		#expect(card.steps == 12)
		#expect(card.footnote(now: at.addingTimeInterval(3600)) == "Cut off after step 12")
		// Finished cards leave after ten minutes; one waiting for Continue or Discard doesn't.
		state.removeTask(id: "a", finishedAt: at)
		#expect(state.tasks.count == 1)
		// Continue: it's going again, counting on from where it was.
		state.taskGoing(id: "a", name: "Numbered files", status: .running)
		state.taskStep(id: "a", label: "Write file 13")
		#expect(!state.tasks[0].isDone && !state.tasks[0].canContinue && state.tasks[0].steps == 13)
		#expect(state.tasks[0].footnote(now: at) == "Working on it")
	}

	@Test func aCardTheAppHadKeepsItsStepsWhenTheBrainSaysItWasCutOff() {
		let state = IslandState()
		state.taskStarted(id: "a", name: "Rename files")
		for label in ["One", "Two", "Three"] { state.taskStep(id: "a", label: label) }
		let restart = Date(timeIntervalSinceReferenceDate: 800_000_000)
		state.tasksInterrupted(at: restart)
		#expect(state.tasks[0].footnote(now: restart) == "Ended · just now")  // the old brain is gone; not yet back
		state.taskCutOff(id: "a", name: "Rename files", step: 3, labels: [], at: restart.addingTimeInterval(2))
		#expect(state.tasks[0].labels == ["One", "Two", "Three"])
		#expect(state.tasks[0].finishedAt == restart)
		#expect(state.tasks[0].footnote(now: restart) == "Cut off after step 3")
		state.taskCutOff(id: "b", name: "Report", step: 0, labels: [])
		#expect(state.tasks[1].footnote(now: restart) == "Cut off before its first step")
		#expect(state.tasks.map(\.id) == ["a", "b"])
	}

	/// Each card says which engine runs its task: what the brain said, Claude for a brain that doesn't say.
	@Test func aTaskKeepsItsEngine() {
		let state = IslandState()
		state.taskGoing(id: "a", name: "Haikus", status: .running, engine: "chatgpt")
		state.taskStarted(id: "b", name: "Report")
		#expect(state.tasks.map(\.engine) == ["chatgpt", "claude"])
		#expect(state.tasks.map(\.engineTitle) == ["ChatGPT", "Claude"])
		state.taskCutOff(id: "a", name: "Haikus", step: 2, labels: [], engine: "chatgpt")
		state.taskCutOff(id: "c", name: "Plan", step: 1, labels: [], engine: "gemini")
		#expect(state.tasks.first { $0.id == "a" }?.engine == "chatgpt")
		#expect(state.tasks.first { $0.id == "c" }?.engineTitle == "gemini")
		// Carried on: it runs on the engine the brain says it does.
		state.taskGoing(id: "a", name: "Haikus", status: .running, engine: "chatgpt")
		#expect(state.tasks.first { $0.id == "a" }?.isDone == false)
		#expect(state.tasks.first { $0.id == "a" }?.engine == "chatgpt")
	}

	@Test func everyOutcomeHasItsTitle() {
		let titles: [(BrainBridge.TaskStatus, String)] = [
			(.done, "Done"), (.failed, "Failed"), (.stopped, "Stopped"), (.interrupted, "Interrupted"),
			(.unknown, "Outcome unknown"),
		]
		for (status, title) in titles {
			let state = IslandState()
			state.taskStarted(id: "a", name: "Report")
			state.taskFinished(id: "a", status: status)
			#expect(state.tasks[0].outcomeTitle == title)
			#expect(state.tasks[0].isDoneWell == (status == .done))
		}
	}

	// MARK: Screen-working strip (N1)

	@Test func screenWorkStripTurnsOnUpdatesAndEndsCleanly() {
		let state = IslandState()
		let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
		// Non-screen background work never activates the screen-working strip.
		state.setBackgroundWork("Reading Gmail")
		#expect(!state.isActingOnScreen)
		#expect(state.screenWorkStep == nil)

		state.noteScreenWork(step: "Pressing Send", owner: "", at: t0)
		#expect(state.isActingOnScreen)
		#expect(state.screenWorkLabel == "Pressing Send")
		#expect(state.screenWorkOwner == "")

		state.updateScreenWorkLabel("Typing into Search", owner: "", at: t0.addingTimeInterval(1))
		#expect(state.screenWorkLabel == "Typing into Search")

		// Still active before ~3 s have passed; expires once 3 s elapse with no screen step.
		#expect(!state.expireScreenWorkIfNeeded(at: t0.addingTimeInterval(3.5)))
		#expect(state.isActingOnScreen)
		#expect(state.expireScreenWorkIfNeeded(at: t0.addingTimeInterval(4.0)))
		#expect(!state.isActingOnScreen)
		#expect(state.screenWorkStep == nil)
		#expect(state.screenWorkOwner == nil)
	}

	@Test func screenWorkStripStopCallbackAndOwnerFiltering() {
		let state = IslandState()
		var stopped = 0
		state.onStopScreenWork = { stopped += 1 }
		state.taskStarted(id: "t1", name: "Deck")
		state.taskStep(id: "t1", label: "Clicking Export")
		state.noteScreenWork(step: "", owner: "t1")
		#expect(state.isActingOnScreen)
		// Falls back to default step label when explicit step is empty, or updates with task step.
		state.updateScreenWorkLabel("Clicking Export", owner: "t1")
		#expect(state.screenWorkLabel == "Clicking Export")

		// Another owner finishing doesn't turn off t1's strip.
		state.endScreenWork(owner: "")
		#expect(state.isActingOnScreen)

		state.stopScreenWork()
		#expect(stopped == 1)
		state.endScreenWork(owner: "t1")
		#expect(!state.isActingOnScreen)
	}
}

/// The expanded view keeps to its screen.
@MainActor @Suite struct IslandLayoutTests {
	@Test func onlyWhatScrollsGivesWay() {
		// top bar, conversation (scrolls), question, composer
		let ideal: [CGFloat] = [64, 420, 180, 70]
		let gives = [false, true, false, false]
		#expect(ScreenColumn.fitted(ideal: ideal, gives: gives, maxHeight: 900) == ideal)
		#expect(ScreenColumn.fitted(ideal: ideal, gives: gives, maxHeight: 600) == [64, 286, 180, 70])
		// Never less than a bit of it, even where that's still too tall.
		#expect(ScreenColumn.fitted(ideal: ideal, gives: gives, maxHeight: 300) == [64, ScreenColumn.least, 180, 70])
		// Something small stays as it is.
		#expect(ScreenColumn.fitted(ideal: [64, 40], gives: [false, true], maxHeight: 80) == [64, 40])
	}

	@Test func aFloatingCardHangsFromItsTop() {
		let safe = CGRect(x: 0, y: 100, width: 1000, height: 800)  // up to 900
		// Grows downwards…
		#expect(NotchIsland.floatingY(top: 700, height: 300, safe: safe) == 400)
		#expect(NotchIsland.floatingY(top: 700, height: 500, safe: safe) == 200)
		// …and up, once it's at the bottom, rather than under the Dock.
		#expect(NotchIsland.floatingY(top: 700, height: 650, safe: safe) == 100)
		// Never past the top: there's the handle to move it by.
		#expect(NotchIsland.floatingY(top: 700, height: 850, safe: safe) == 50)
	}
}
