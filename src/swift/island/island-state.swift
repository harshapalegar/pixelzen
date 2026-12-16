import SwiftUI

/// Tracks whether Zen's compact live screen-working strip is active in the notch (LIVE-SCREEN-PLAN N1).
/// Starts when Zen looks at or acts on the screen, stays live across steps, and ends after `idleTimeout` (~3 s)
/// with no screen step, or immediately on a result, Esc, or Stop. Pure, so it's tested.
struct ScreenWorkStrip: Equatable {
	/// How long without a screen step before the compact working strip ends.
	static let idleTimeout: TimeInterval = 3.0

	private(set) var isActive = false
	private(set) var step = ""
	/// Who is using the screen: "" for your request, a task's id, or nil when idle.
	private(set) var owner: String?
	private(set) var lastStepAt: Date?

	mutating func recordStep(_ label: String, owner: String?, at date: Date = Date()) {
		isActive = true
		let cleaned = label.trimmingCharacters(in: .whitespacesAndNewlines)
		if !cleaned.isEmpty {
			step = cleaned
		} else if step.isEmpty {
			step = "Working on your screen"
		}
		self.owner = owner
		lastStepAt = date
	}

	mutating func updateLabel(_ label: String, owner: String?, at date: Date? = nil) {
		guard isActive else { return }
		let cleaned = label.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !cleaned.isEmpty else { return }
		if self.owner == nil || owner == nil || self.owner == owner {
			step = cleaned
			if let date { lastStepAt = date }
		}
	}

	/// Refreshes the idle timer without re-opening a strip that already ended.
	mutating func touch(owner: String? = nil, at date: Date = Date()) {
		guard isActive else { return }
		if let owner, let current = self.owner, current != owner { return }
		lastStepAt = date
	}

	/// Ends the strip once `idleTimeout` has elapsed since the last screen step. Returns whether it ended.
	@discardableResult mutating func expireIfNeeded(at date: Date = Date()) -> Bool {
		guard isActive, let lastStepAt else { return false }
		guard date.timeIntervalSince(lastStepAt) >= Self.idleTimeout else { return false }
		end()
		return true
	}

	/// Ends the strip immediately (a result, Esc, or Stop). When `owner` is given, ends only if it matches.
	mutating func end(owner targetOwner: String? = nil) {
		if let targetOwner, let owner, owner != targetOwner { return }
		isActive = false
		step = ""
		owner = nil
		lastStepAt = nil
	}
}

/// What the resting island and the expanded view show (Paper boards 02, 03, 07): the conversation so far, the
/// tasks running, the engine, and whether Zen is paused. The controller keeps it current.
@MainActor final class IslandState: ObservableObject {
	static let shared = IslandState()

	struct Exchange: Identifiable, Equatable {
		let id = UUID()
		/// The request's number. Replies and steps find theirs by it: a reply used to land under whatever was asked last.
		var seq: Int?
		/// Empty for what nobody asked for, and while an answer is there before its request (see `asked`).
		var prompt: String
		var steps: [String] = []
		var reply: String?
		let date = Date()
	}

	struct Task: Identifiable, Equatable {
		let id: String
		let name: String
		/// What it has done so far, oldest first ("Title slide", "Revenue summary"…).
		var labels: [String] = []
		var isDone = false
		let startedAt = Date()
		var finishedAt: Date?
		/// Its last reply (a finished task's result).
		var result: String?
		/// How it ended: done, failed, stopped or interrupted.
		var outcome: BrainBridge.TaskStatus?
		/// Where it is while it isn't done: running, queued, waiting for you or paused.
		var progress = BrainBridge.TaskStatus.running
		/// The steps the brain says it has done (its card lists only the latest).
		var stepCount = 0
		/// Cut off, and the brain has it saved: Continue carries it on, Discard puts it away. Until then it stays.
		var canContinue = false
		/// The engine it runs on (`EngineID`'s raw value, or a newer PixelZen's): its card says which.
		var engine = EngineID.claude.rawValue
		/// It waits for you to do something only you can (FOUNDATION-PLAN §6): its card says what, with Open and Done.
		var yourTurn: YourTurnWait?

		/// "Claude", "ChatGPT", or the name a newer PixelZen gave its engine.
		var engineTitle: String { EngineID(rawValue: engine)?.title ?? engine }

		/// "Done", "Failed", "Stopped", "Interrupted" on a finished card.
		var outcomeTitle: String {
			switch outcome {
			case .failed: return "Failed"
			case .stopped: return "Stopped"
			case .interrupted: return "Interrupted"
			case .unknown: return "Outcome unknown"
			case .done, .running, .queued, .waiting, .paused, nil: return "Done"
			}
		}

		/// It finished, and well: not failed, stopped or cut off.
		var isDoneWell: Bool { isDone && (outcome == .done || outcome == nil) }

		/// You took the mouse back before it was through: Continue, or a message, sets it going again.
		var isPaused: Bool { !isDone && progress == .paused }

		/// Zen's brain stopped under it.
		var isCutOff: Bool { isDone && outcome == .interrupted }

		/// A card's last line: "Working on it", "Waiting for you"…, then "Finished · 2m ago" ("Ended" if it didn't);
		/// "Cut off after step 4" for one that can be carried on.
		func footnote(now: Date) -> String {
			guard isDone else { return progressTitle }
			if isCutOff, canContinue { return cutOffTitle }
			return "\(isDoneWell ? "Finished" : "Ended") · \(Format.ago(date: finishedAt ?? now, now: now))"
		}

		/// How far a cut-off task got: "Cut off after step 4", or before its first.
		var cutOffTitle: String { steps > 0 ? "Cut off after step \(steps)" : "Cut off before its first step" }

		/// "Working on it", "Your turn", "Waiting for you"… on a card still going.
		var progressTitle: String {
			if yourTurn != nil { return "Your turn" }
			switch progress {
			case .queued: return "Queued"
			case .waiting: return "Waiting for you"
			case .paused: return "Paused"
			case .running, .interrupted, .stopped, .failed, .done, .unknown: return "Working on it"
			}
		}

		/// How many steps it has done: what the brain says, or what this card has seen.
		var steps: Int { max(stepCount, labels.count) }
	}

	/// What a task waits for you to do, and where Open goes.
	struct YourTurnWait: Equatable {
		let what: String
		let destination: YourTurnDestination?
	}

	@Published private(set) var exchanges: [Exchange] = []
	/// The walkthrough under way (SHOW-ME-PLAN §6b): the step on the resting island, the card in the expanded one.
	@Published var walkthrough: WalkthroughCardState?
	/// It has been paused for over a minute (the controller says when).
	@Published var isWalkthroughQuiet = false
	/// What the card's buttons do (the controller sets it).
	var walkthroughActions = WalkthroughCardActions()
	@Published private(set) var tasks: [Task] = []
	/// The request being worked on, whose steps these are (nil: none).
	@Published private(set) var workingSeq: Int?
	@Published var engine = EngineID.claude
	@Published var pausedUntil: Date?
	/// The expanded view is a card beside the desktop Zen rather than hanging from the notch.
	@Published var isFloating = false
	/// The camera housing's height on the island's display (0 without one): the expanded view starts below it.
	@Published var notchInset: CGFloat = 0
	/// The camera housing's width (or the virtual notch's) the expanded view grows out of.
	@Published var notchWidth: CGFloat = 0
	/// Whether there's a real camera housing to grow out of.
	@Published var isHardwareNotch = false
	/// From a camera island, how the expanded view hangs from it (nil from a notch or the menu bar).
	@Published var cameraIsland: IslandChrome?
	/// The expanded view is out (it animates from the notch to its full size, and back before it's put away).
	@Published var isShown = false
	/// The tallest the expanded view may be on its screen.
	@Published var maxHeight: CGFloat = 900
	/// What the conversation is doing out of sight ("Reading Gmail…"), nil when it isn't working.
	@Published private(set) var backgroundWork: String?
	@Published private(set) var backgroundStartedAt = Date()
	/// Zen is acting on or looking at your screen: the resting notch shows the live step and an inline Stop button.
	@Published private(set) var isActingOnScreen = false
	/// Live step label shown in the screen-working strip while `isActingOnScreen` is true.
	@Published private(set) var screenWorkStep: String?
	/// Who is acting on screen ("" for your request, a task's id, or nil).
	@Published private(set) var screenWorkOwner: String?
	/// Inline Stop (■) button in the screen-working strip: does what Esc does for that screen work.
	var onStopScreenWork: (() -> Void)?
	private var screenStrip = ScreenWorkStrip()

	/// Best live label for the screen-working strip: current step, else background work or acting task.
	var screenWorkLabel: String {
		if let step = screenWorkStep, !step.isEmpty { return step }
		if let work = backgroundWork, !work.isEmpty { return work }
		if let owner = screenWorkOwner, !owner.isEmpty, let task = tasks.first(where: { $0.id == owner }) {
			return task.labels.last ?? task.name
		}
		return "Working on your screen"
	}

	func setBackgroundWork(_ work: String?) {
		if work != nil, backgroundWork == nil { backgroundStartedAt = Date() }
		if work != backgroundWork { backgroundWork = work }
	}

	func noteScreenWork(step: String, owner: String?, at date: Date = Date()) {
		screenStrip.recordStep(step, owner: owner, at: date)
		syncScreenStrip()
	}

	func updateScreenWorkLabel(_ label: String, owner: String?, at date: Date? = nil) {
		screenStrip.updateLabel(label, owner: owner, at: date)
		syncScreenStrip()
	}

	func touchScreenWork(owner: String? = nil, at date: Date = Date()) {
		screenStrip.touch(owner: owner, at: date)
	}

	@discardableResult func expireScreenWorkIfNeeded(at date: Date = Date()) -> Bool {
		let expired = screenStrip.expireIfNeeded(at: date)
		if expired { syncScreenStrip() }
		return expired
	}

	func endScreenWork(owner: String? = nil) {
		screenStrip.end(owner: owner)
		syncScreenStrip()
	}

	func stopScreenWork() {
		onStopScreenWork?()
	}

	private func syncScreenStrip() {
		if isActingOnScreen != screenStrip.isActive { isActingOnScreen = screenStrip.isActive }
		let nextStep: String? = screenStrip.isActive && !screenStrip.step.isEmpty ? screenStrip.step : nil
		if screenWorkStep != nextStep { screenWorkStep = nextStep }
		if screenWorkOwner != screenStrip.owner { screenWorkOwner = screenStrip.owner }
	}

	/// The task opened in the expanded island (board 09 · Task detail), if any.
	@Published var openTaskID: String?
	/// Something is on screen in the big island (listening, a reply…): the resting pill steps aside.
	@Published var isBusy = false

	/// The tasks at work (or waiting for you). A paused one isn't: you took the mouse back, and it does nothing.
	var runningTasks: [Task] { tasks.filter { !$0.isDone && !$0.isPaused } }

	/// The two tasks above the conversation: the latest, running ones first, then paused, then finished ones. Two that had
	/// finished since used to hide one still running, which could then neither be opened nor stopped here.
	var shownTasks: [Task] {
		var shown = runningTasks.suffix(2).map(\.id)
		shown += tasks.filter(\.isPaused).suffix(2 - shown.count).map(\.id)
		shown += tasks.filter(\.isDone).suffix(2 - shown.count).map(\.id)
		return tasks.filter { shown.contains($0.id) }
	}

	/// The walkthrough on the resting notch. A paused one gives way to tasks at work, and after a while to nothing: it
	/// stays in the open notch, with Continue.
	var restingWalkthrough: WalkthroughCardState? {
		guard let walkthrough, walkthrough.canContinue else { return walkthrough }
		return isWalkthroughQuiet || !runningTasks.isEmpty ? nil : walkthrough
	}

	// MARK: Conversation

	func asked(prompt: String, seq: Int) {
		// Its answer (or a step of it) came first: it went out while you were still talking.
		if let i = exchanges.lastIndex(where: { $0.seq == seq && $0.prompt.isEmpty }) {
			exchanges[i].prompt = prompt
		} else {
			append(Exchange(seq: seq, prompt: prompt))
		}
	}

	/// The engine is working on request `seq` now.
	func started(seq: Int) { workingSeq = seq }

	/// Nothing is being worked on any more.
	func rested() {
		if workingSeq != nil { workingSeq = nil }
	}

	/// Something Zen did for request `seq` before the engine began on it ("Read Q4-report.pdf, 38 pages.").
	func step(label: String, seq: Int) {
		guard let i = exchanges.lastIndex(where: { $0.seq == seq }), exchanges[i].steps.last != label else { return }
		exchanges[i].steps.append(label)
	}

	func step(label: String) {
		guard let workingSeq else { return }  // late, for something that was stopped
		if !exchanges.contains(where: { $0.seq == workingSeq }) {
			guard workingSeq > exchanges.compactMap(\.seq).max() ?? clearedSeq else { return }
			append(Exchange(seq: workingSeq, prompt: ""))
		}
		guard let i = exchanges.lastIndex(where: { $0.seq == workingSeq }), exchanges[i].steps.last != label else {
			return
		}
		exchanges[i].steps.append(label)
	}

	/// The reply to request `seq` (nil: nobody asked for it).
	func replied(text: String, seq: Int?) {
		if let seq, let i = exchanges.lastIndex(where: { $0.seq == seq && $0.reply == nil }) {
			exchanges[i].reply = text
		} else {
			append(Exchange(seq: seq, prompt: "", reply: text))
		}
	}

	/// You talked past request `seq`, which had gone out early: it was never asked.
	func dropped(seq: Int) {
		exchanges.removeAll { $0.seq == seq && $0.prompt.isEmpty }
		if workingSeq == seq { workingSeq = nil }
	}

	func clearConversation() {
		clearedSeq = max(clearedSeq, exchanges.compactMap(\.seq).max() ?? 0, workingSeq ?? 0)
		exchanges = []
		workingSeq = nil
	}

	/// The last request of a conversation that's been cleared.
	private var clearedSeq = 0

	private func append(_ exchange: Exchange) {
		exchanges.append(exchange)
		if exchanges.count > 12 { exchanges.removeFirst(exchanges.count - 12) }
	}

	// MARK: Tasks

	func taskStarted(id: String, name: String) { taskGoing(id: id, name: name, status: .running) }

	/// A task is going: running, queued, waiting for you or paused, on `engine`. Its card shows which.
	func taskGoing(
		id: String, name: String, status: BrainBridge.TaskStatus, engine: String = EngineID.claude.rawValue
	) {
		if let i = tasks.firstIndex(where: { $0.id == id }) {
			// Picked up again: no longer done, nor about to leave the list.
			tasks[i].isDone = false
			tasks[i].outcome = nil
			tasks[i].finishedAt = nil
			tasks[i].progress = status
			tasks[i].canContinue = false
			tasks[i].engine = engine
		} else {
			var task = Task(id: id, name: name)
			task.progress = status
			task.engine = engine
			tasks.append(task)
		}
	}

	func taskStep(id: String, label: String) {
		guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
		// A card that came back with the brain's count (and only its latest steps) counts on from there.
		if tasks[i].stepCount > 0 { tasks[i].stepCount += 1 }
		guard tasks[i].labels.last != label else { return }
		tasks[i].labels.append(label)
	}

	func taskResult(id: String, text: String) {
		if let i = tasks.firstIndex(where: { $0.id == id }) { tasks[i].result = text }
	}

	/// A task waits for you (FOUNDATION-PLAN §6), or still does.
	func taskYourTurn(id: String, what: String, destination: YourTurnDestination?) {
		guard let i = tasks.firstIndex(where: { $0.id == id }), !tasks[i].isDone else { return }
		tasks[i].yourTurn = YourTurnWait(what: what, destination: destination)
	}

	/// It doesn't any more: you're done, you answered it, it was stopped, or the hour went by.
	func taskYourTurnEnded(id: String) {
		guard let i = tasks.firstIndex(where: { $0.id == id }), tasks[i].yourTurn != nil else { return }
		tasks[i].yourTurn = nil
	}

	func taskFinished(id: String, status: BrainBridge.TaskStatus = .done, at date: Date = Date()) {
		guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
		tasks[i].yourTurn = nil
		tasks[i].isDone = true
		tasks[i].outcome = status
		tasks[i].finishedAt = date
		// Finished cards stay a little while (EXPENSE REPORT · DONE), then go.
		DispatchQueue.main.asyncAfter(deadline: .now() + 600) { [weak self] in
			self?.removeTask(id: id, finishedAt: date)
		}
	}

	/// The card of a task that finished then, unless it has been picked up since (it left ten minutes after its first
	/// finish, in the middle of what you'd asked it next or just as that was done). A cut-off one that can be carried
	/// on stays until you pick Continue or Discard.
	func removeTask(id: String, finishedAt date: Date) {
		tasks.removeAll { $0.id == id && $0.isDone && $0.finishedAt == date && !$0.canContinue }
	}

	/// The brain found this task cut off (at launch, or after it restarted): its card says how far it got, lists its
	/// latest steps, and offers Continue and Discard. A card it had is kept, with these steps.
	func taskCutOff(
		id: String, name: String, step: Int, labels: [String], engine: String = EngineID.claude.rawValue,
		at date: Date = Date()
	) {
		if !tasks.contains(where: { $0.id == id }) { tasks.append(Task(id: id, name: name)) }
		guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
		tasks[i].engine = engine
		tasks[i].yourTurn = nil
		tasks[i].isDone = true
		tasks[i].outcome = .interrupted
		tasks[i].finishedAt = tasks[i].finishedAt ?? date
		tasks[i].stepCount = step
		if !labels.isEmpty { tasks[i].labels = labels }
		tasks[i].canContinue = true
	}

	func removeTask(id: String) { tasks.removeAll { $0.id == id } }

	/// Zen's brain stopped under its tasks: the ones it was running say Interrupted (they used to vanish).
	func tasksInterrupted(at date: Date = Date()) {
		for task in tasks where !task.isDone && task.progress.needsTheBrain {
			taskFinished(id: task.id, status: .interrupted, at: date)
		}
	}
}
