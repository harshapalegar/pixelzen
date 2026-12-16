import AppKit
import ApplicationServices

struct WalkthroughProgress: Equatable {
	let index: Int
	let total: Int
	let caption: String
	let phase: Walkthrough.Phase
	/// The step didn't work: the card offers Try again and Skip.
	var isFailed = false
}

/// The app sends this payload with a `walkthroughEvent` bridge command. Indices are one-based.
struct WalkthroughEvent: Codable, Equatable {
	enum Kind: String, Codable {
		case stepDone, stepSkipped, stepChanged, paused, resumed, failed, finished
	}

	let kind: Kind
	let id: UUID
	let job: String?
	let index: Int
	let total: Int
	let previousIndex: Int
	let caption: String
	let say: String
	let message: String?
	let reread: Bool
}

@MainActor final class WalkthroughSession {
	static let shared = WalkthroughSession(points: .shared, observesMac: true)

	private struct Attempt {
		let id = UUID()
		let reader: WalkthroughEvidenceReader?
		var before: WalkthroughEvidence.Reading?
		var clickedAt: TimeInterval?
		var lostAt: TimeInterval?
	}

	private struct PageWait {
		let id = UUID()
		let reader: WalkthroughEvidenceReader
		let started: TimeInterval
		let event: WalkthroughEvent
	}

	private(set) var walkthrough: Walkthrough?
	private(set) var progress: WalkthroughProgress?
	var onProgress: ((WalkthroughProgress?) -> Void)?
	var onSave: ((Walkthrough) -> Void)?
	var onEvent: ((WalkthroughEvent) -> Void)?
	/// Supplied by the controller from the initiating request.
	private var requestGoal: String?
	/// You've said something since the plan last moved: the engine may point at any step, or start another plan.
	private var hasPersonSpoken = false

	private let points: PointSession
	private let observesMac: Bool
	private let queue = DispatchQueue(label: "zen.guide.walkthrough", qos: .userInitiated)
	private var job: String?
	private var appPID: pid_t?
	private var awaySince: TimeInterval?
	private var resumesOnReturn = false
	private var attempt: Attempt?
	private var pageWait: PageWait?
	nonisolated(unsafe) private var timer: Task<Void, Never>?
	nonisolated(unsafe) private var detourTimer: Task<Void, Never>?
	nonisolated(unsafe) private var workspaceObserver: NSObjectProtocol?
	private var readsInFlight = false

	var hasActiveTimer: Bool { timer != nil || detourTimer != nil }
	var hasWorkspaceObserver: Bool { workspaceObserver != nil }

	init(points: PointSession, observesMac: Bool = false) {
		self.points = points
		self.observesMac = observesMac
		points.onWalkthroughClick = { [weak self] id, point, frame in
			self?.pointClicked(id, inside: frame.contains(point))
		}
		points.onWalkthroughEnd = { [weak self] id, reason in self?.pointEnded(id, reason: reason) }
	}

	deinit {
		timer?.cancel()
		detourTimer?.cancel()
		if let workspaceObserver {
			NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
		}
	}

	/// A request of yours goes to the engine: what it does with the walkthrough is for that.
	func personAsked(_ text: String) {
		requestGoal = text
		hasPersonSpoken = true
	}

	/// Whether what `job` (nil: the conversation) does now is for something you just said.
	private func isAsked(by job: String?) -> Bool { job == nil && hasPersonSpoken }

	func start(id: UUID, instructions: [Walkthrough.Instruction], job: String?) throws -> String {
		if let open = walkthrough, open.phase != .finished {
			guard isAsked(by: job) else {
				throw ControlError(
					message: "A walkthrough is already open. Continue it or stop it before starting another.")
			}
			Log.info(message: "guide: walkthrough at step \(open.index) of \(open.steps.count) gives way to a new one")
		}
		guard
			let plan = Walkthrough(
				id: id, goal: requestGoal ?? instructions.first?.say ?? "", instructions: instructions)
		else {
			throw ControlError(message: "guide_steps needs at least one step.")
		}
		clear()
		hasPersonSpoken = false
		self.job = job
		walkthrough = plan
		publish(plan)
		logStep(plan)
		syncMonitoring()
		let answer = "Walkthrough ready. Re-read the screen and point at step 1 of \(plan.steps.count)."
		return [answer, plan.planNote].compactMap { $0 }.joined(separator: " ")
	}

	func restore(_ saved: Walkthrough) {
		clear()
		let plan = saved.pausedForRestore()
		guard plan.phase != .finished else { return }
		walkthrough = plan
		publish(plan, save: false)
		syncMonitoring()
	}

	/// Called when changing threads. A saved running record will be restored as paused.
	func clear() {
		dismissAttempt()
		pageWait = nil
		stopPollingTimer()
		cancelDetourTimer()
		removeWorkspaceObserver()
		walkthrough = nil
		job = nil
		appPID = nil
		awaySince = nil
		resumesOnReturn = false
		isQuiet = false
		if progress != nil {
			progress = nil
			onProgress?(nil)
		}
	}

	func checkPoint(_ step: PointTarget.Step, id: UUID?, job: String?) throws {
		guard let plan = walkthrough, plan.id == id, self.job == job, plan.phase != .finished else {
			throw ControlError(message: "There is no active guide_steps plan for this point_at.")
		}
		guard step.total == plan.steps.count, (1...plan.steps.count).contains(step.index) else {
			throw ControlError(message: "The walkthrough has \(plan.steps.count) steps.")
		}
		guard isAsked(by: job) || isExpected(step, in: plan) else {
			throw ControlError(
				message:
					"The walkthrough is at step \(plan.index). Wait for it to ask for a step before calling point_at.")
		}
	}

	/// The step the plan asked for, with nothing of it on screen yet.
	private func isExpected(_ step: PointTarget.Step, in plan: Walkthrough) -> Bool {
		step.index == plan.index && plan.phase == .running && plan.current.status == .current && pageWait == nil
			&& attempt == nil
	}

	func makeReader(for target: PointTarget) -> WalkthroughEvidenceReader? {
		targetApp(target).map { WalkthroughEvidenceReader(app: $0, target: target.anchor) }
	}

	func show(
		_ target: PointTarget, id: UUID?, job: String?, reader: WalkthroughEvidenceReader?,
		before: WalkthroughEvidence.Reading?
	) throws {
		guard let step = target.step else { return }
		try checkPoint(step, id: id, job: job)
		guard var plan = walkthrough else { return }
		if !isExpected(step, in: plan) {
			// You said to go on (or back) and the engine points there: the plan follows.
			_ = plan.move(.jump(to: step.index))
			dismissAttempt()
			pageWait = nil
			logStep(plan)
		}
		hasPersonSpoken = false
		resumesOnReturn = false
		appPID = reader?.pid
		awaySince = nil
		plan.setEvidence(reader?.kind ?? .spoken)
		walkthrough = plan
		publish(plan, save: false)
		let attempt = Attempt(reader: reader, before: before)
		self.attempt = attempt
		points.show(target, speaks: job == nil, walkthroughAttempt: attempt.id)
		onSave?(plan)
		cancelDetourTimer()
		syncMonitoring()
		tick()
	}

	/// The command said, if it's one for the walkthrough. Paused a while, only those that can't mean anything else are:
	/// "next" and "back" are for the music or the browser by then.
	func command(in text: String) -> WalkthroughVoiceCommand? {
		guard let plan = walkthrough, plan.phase != .finished, let command = WalkthroughVoiceCommand.classify(text)
		else { return nil }
		if isQuiet, command != .resume, command != .stop { return nil }
		return command
	}

	/// Whether `text` was a command that changed something. One that doesn't ("continue" at a step under way) goes to the
	/// engine, which knows where the walkthrough is.
	@discardableResult func handleUtterance(_ text: String) -> Bool {
		guard let plan = walkthrough, let command = command(in: text) else { return false }
		switch command {
		case .resume: return continueOn()
		// "Next" on a step that didn't look done: you know better.
		case .next where plan.current.status == .failed: return move(.skip, isResuming: true)
		default: return move(command.move, isResuming: true)
		}
	}

	/// Continue, said or pressed: a paused walkthrough goes on at its step (one that had failed is pointed at again); at
	/// a failed step it goes on past it.
	@discardableResult func continueOn() -> Bool {
		guard let plan = walkthrough else { return false }
		guard plan.current.status == .failed else { return move(.resume) }
		return plan.phase == .paused ? move(.retry, isResuming: true) : move(.skip)
	}

	/// Paused for over a minute: it stays in the open notch, and leaves the resting one free.
	private(set) var isQuiet = false
	func becomeQuiet() { isQuiet = walkthrough?.phase == .paused }

	/// Nobody came back to it: it ends with nothing said or shown, and the brain hears that it did.
	func expire() {
		guard var plan = walkthrough, plan.phase != .finished, plan.move(.stop) != nil else { return }
		Log.info(message: "guide: walkthrough left at step \(plan.index) of \(plan.steps.count); it ended")
		let event = event(for: .finished, plan: plan, previousIndex: plan.index)
		clear()
		onSave?(plan)
		onEvent?(event)
	}

	/// `isResuming`: said while it's paused, it first goes on. Whether anything changed.
	@discardableResult func move(_ move: Walkthrough.Move, isResuming: Bool = false) -> Bool {
		guard var plan = walkthrough else { return false }
		if case .next = move, pageWait != nil { return true }  // the page is still coming
		let previousIndex = plan.index
		let reader = attempt?.reader
		if isResuming { _ = plan.move(.resume) }
		guard let change = plan.move(move) else { return false }
		dismissAttempt()
		pageWait = nil
		walkthrough = plan
		if [.stepDone, .stepSkipped, .stepChanged, .resumed].contains(change) { hasPersonSpoken = false }
		publish(plan)
		switch change {
		case .paused:
			cancelDetourTimer()
			Log.info(message: "guide: walkthrough paused at step \(plan.index)")
		case .finished:
			resumesOnReturn = false
			awaySince = nil
			cancelDetourTimer()
			Log.info(message: "guide: walkthrough finished (\(plan.summary))")
		case .failed:
			Log.info(message: "guide: walkthrough failed at step \(plan.index)")
		default:
			logStep(plan)
		}
		var isComingBack = false
		if case .resume = move { isComingBack = true }
		if isComingBack || isResuming {
			resumesOnReturn = false
			awaySince = nil
			cancelDetourTimer()
		}
		// Back at a step that had failed: its card still asks, but it isn't said again each time you come back.
		let event = event(for: change, plan: plan, previousIndex: previousIndex, isSaid: !isComingBack)
		if change == .stepDone, let reader, reader.isBrowser {
			pageWait = PageWait(reader: reader, started: Self.now, event: event)
		} else {
			onEvent?(event)
		}
		syncMonitoring()
		return true
	}

	/// Tell a restarted brain about the selected thread's paused plan without starting a turn.
	func syncPausedPlan() {
		guard let plan = walkthrough, plan.phase == .paused else { return }
		onEvent?(event(for: .paused, plan: plan, previousIndex: plan.index))
	}

	private func event(
		for change: Walkthrough.Change, plan: Walkthrough, previousIndex: Int, isSaid: Bool = true
	) -> WalkthroughEvent {
		let kind: WalkthroughEvent.Kind
		let message: String?
		switch change {
		case .stepDone: (kind, message) = (.stepDone, nil)
		case .stepSkipped: (kind, message) = (.stepSkipped, nil)
		case .stepChanged: (kind, message) = (.stepChanged, nil)
		case .paused: (kind, message) = (.paused, nil)
		case .resumed: (kind, message) = (.resumed, nil)
		case .failed: (kind, message) = (.failed, isSaid ? Walkthrough.failurePrompt : nil)
		case .finished: (kind, message) = (.finished, plan.summary)
		}
		return WalkthroughEvent(
			kind: kind, id: plan.id, job: job, index: plan.index, total: plan.steps.count,
			previousIndex: previousIndex, caption: plan.current.instruction.caption, say: plan.current.instruction.say,
			message: message, reread: [.stepDone, .stepSkipped, .stepChanged, .resumed].contains(change))
	}

	private func publish(_ plan: Walkthrough, save: Bool = true) {
		let next = WalkthroughProgress(
			index: plan.index, total: plan.steps.count, caption: plan.current.instruction.caption, phase: plan.phase,
			isFailed: plan.current.status == .failed)
		if plan.phase != .paused { isQuiet = false }
		if progress != next {
			progress = next
			onProgress?(next)
		}
		if save { onSave?(plan) }
	}

	private func logStep(_ plan: Walkthrough) {
		Log.info(message: "guide: walkthrough step \(plan.index) of \(plan.steps.count)")
	}

	private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

	private func syncMonitoring() {
		guard observesMac, let plan = walkthrough, plan.phase != .finished else {
			stopPollingTimer()
			cancelDetourTimer()
			removeWorkspaceObserver()
			return
		}
		if plan.phase == .running, attempt != nil || pageWait != nil {
			startPollingTimer()
		} else {
			stopPollingTimer()
		}
		let needsWorkspace =
			(plan.phase == .running && appPID != nil)
			|| (plan.phase == .paused && resumesOnReturn && appPID != nil)
		if needsWorkspace {
			installWorkspaceObserver()
		} else {
			removeWorkspaceObserver()
		}
	}

	private func startPollingTimer() {
		guard timer == nil else { return }
		timer = Task { [weak self] in
			while !Task.isCancelled {
				try? await Task.sleep(for: .milliseconds(250))
				if Task.isCancelled { return }
				self?.tick()
			}
		}
	}

	private func stopPollingTimer() {
		timer?.cancel()
		timer = nil
	}

	private func installWorkspaceObserver() {
		guard workspaceObserver == nil else { return }
		workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
			forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
		) { [weak self] notification in
			let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
				.processIdentifier
			MainActor.assumeIsolated { self?.frontAppChanged(to: pid) }
		}
	}

	private func removeWorkspaceObserver() {
		guard let observer = workspaceObserver else { return }
		NSWorkspace.shared.notificationCenter.removeObserver(observer)
		workspaceObserver = nil
	}

	private func frontAppChanged(to front: pid_t?) {
		guard let plan = walkthrough, plan.phase != .finished, let appPID, let front else { return }
		if front == appPID {
			awaySince = nil
			cancelDetourTimer()
			if plan.phase == .paused, resumesOnReturn { move(.resume) }
			return
		}
		guard plan.phase == .running else { return }
		if awaySince == nil { awaySince = Self.now }
		scheduleDetourTimer()
	}

	private func scheduleDetourTimer() {
		guard detourTimer == nil, let since = awaySince else { return }
		let remaining = max(0.05, Walkthrough.detourLimit - (Self.now - since) + 0.05)
		detourTimer = Task { [weak self] in
			try? await Task.sleep(for: .seconds(remaining))
			if Task.isCancelled { return }
			self?.checkDetourTimeout()
		}
	}

	private func cancelDetourTimer() {
		detourTimer?.cancel()
		detourTimer = nil
	}

	private func checkDetourTimeout() {
		detourTimer = nil
		guard let plan = walkthrough, plan.phase == .running, let appPID, let since = awaySince else { return }
		let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
		if front == appPID {
			awaySince = nil
			return
		}
		let awayFor = Self.now - since
		if awayFor > Walkthrough.detourLimit {
			resumesOnReturn = true
			move(.detour(awayFor: awayFor))
		} else {
			scheduleDetourTimer()
		}
	}

	private func targetApp(_ target: PointTarget) -> NSRunningApplication? {
		if let anchor = target.anchor {
			var pid: pid_t = 0
			if AXUIElementGetPid(anchor.ref, &pid) == .success {
				return NSRunningApplication(processIdentifier: pid)
			}
		}
		let front = NSWorkspace.shared.frontmostApplication
		if front?.localizedName == target.app { return front }
		return NSWorkspace.shared.runningApplications.first { $0.localizedName == target.app }
	}

	private func tick() {
		guard observesMac, let plan = walkthrough, plan.phase != .finished else { return }
		let now = Self.now
		if let appPID, let front = NSWorkspace.shared.frontmostApplication?.processIdentifier {
			if front != appPID {
				let since = awaySince ?? now
				awaySince = since
				if plan.phase == .running, now - since > Walkthrough.detourLimit {
					resumesOnReturn = true
					move(.detour(awayFor: now - since))
				}
				if let wait = pageWait, now - wait.started >= WalkthroughEvidence.pageWait {
					finishWaiting(wait)
				}
				return
			}
			awaySince = nil
			if resumesOnReturn { move(.resume) }
		}
		guard walkthrough?.phase == .running else { return }
		if let wait = pageWait {
			if now - wait.started >= WalkthroughEvidence.pageWait {
				finishWaiting(wait)
			} else {
				read(wait.reader, id: wait.id)
			}
		} else if let attempt {
			if let clicked = attempt.clickedAt,
				WalkthroughEvidence.clickIsEnough(
					plan.current.evidence, before: attempt.before, sinceClick: now - clicked,
					isBrowser: attempt.reader?.isBrowser ?? false)
			{
				move(.next)
			} else if expired(attempt, at: now) {
				move(.fail)
			} else if let reader = attempt.reader {
				read(reader, id: attempt.id)
			}
		}
	}

	private func read(_ reader: WalkthroughEvidenceReader, id: UUID) {
		guard !readsInFlight else { return }
		readsInFlight = true
		queue.async { [weak self] in
			let reading = reader.read()
			DispatchQueue.main.async { [weak self] in
				self?.didRead(reading, id: id)
			}
		}
	}

	private func didRead(_ reading: WalkthroughEvidence.Reading?, id: UUID) {
		readsInFlight = false
		guard awaySince == nil, let plan = walkthrough, plan.phase == .running else { return }
		if let wait = pageWait, wait.id == id {
			if WalkthroughEvidence.shouldReread(
				isBrowser: true, busy: reading?.browserBusy, elapsed: Self.now - wait.started)
			{
				finishWaiting(wait)
			}
			return
		}
		guard var attempt, attempt.id == id, let reading else { return }
		if let before = attempt.before {
			if WalkthroughEvidence.completes(
				plan.current.evidence, before: before, after: reading, clickInFrame: attempt.clickedAt != nil)
			{
				move(.next)
			}
		} else if attempt.clickedAt == nil, attempt.lostAt == nil {
			attempt.before = reading
			self.attempt = attempt
		}
	}

	private func finishWaiting(_ wait: PageWait) {
		pageWait = nil
		syncMonitoring()
		onEvent?(wait.event)
	}

	private func expired(_ attempt: Attempt, at now: TimeInterval) -> Bool {
		if let lost = attempt.lostAt, now - lost >= WalkthroughEvidence.pageWait { return true }
		guard let clicked = attempt.clickedAt, attempt.before != nil, walkthrough?.current.evidence != .field
		else { return false }
		return now - clicked >= WalkthroughEvidence.pageWait
	}

	private func pointClicked(_ id: UUID, inside: Bool) {
		guard attempt?.id == id, inside else { return }
		attempt?.clickedAt = Self.now
	}

	private func pointEnded(_ id: UUID, reason: RingEnding) {
		guard attempt?.id == id else { return }
		switch reason {
		case .gone, .moved, .menuClosed:
			// Clicked, it may well be gone because that worked.
			if attempt?.clickedAt == nil || attempt?.before?.value != nil { attempt?.lostAt = Self.now }
		case .escape, .replaced, .thanks:
			attempt = nil
			syncMonitoring()
		default:
			break
		}
	}

	private func dismissAttempt() {
		guard let id = attempt?.id else { return }
		attempt = nil
		points.dismiss(walkthroughAttempt: id)
	}
}
