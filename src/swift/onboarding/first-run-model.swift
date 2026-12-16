import Foundation

/// Persisted state for the interactive first run and its "Try these" card (docs/zen/SHOW-ME-PLAN.md §11).
struct FirstRunSettings: Codable, Equatable, Sendable {
	/// The five "try it" steps were completed or skipped.
	var isDone = false
	/// The post-first-run "Try these" card was dismissed.
	var isTryTheseDismissed = false

	init(isDone: Bool = false, isTryTheseDismissed: Bool = false) {
		self.isDone = isDone
		self.isTryTheseDismissed = isTryTheseDismissed
	}

	init(from decoder: Decoder) throws {
		let fields = try decoder.container(keyedBy: CodingKeys.self)
		isDone = (try? fields.decode(Bool.self, forKey: .isDone)) ?? false
		isTryTheseDismissed = (try? fields.decode(Bool.self, forKey: .isTryTheseDismissed)) ?? false
	}
}

/// The five real hands-on steps at the end of onboarding (docs/zen/SHOW-ME-PLAN.md §11).
enum FirstRunStep: Int, CaseIterable, Identifiable, Codable, Sendable {
	case sayHi = 0
	case pointWifi = 1
	case showThis = 2
	case dictate = 3
	case smallJob = 4

	var id: Int { rawValue }
	/// One-based display index (1…5).
	var number: Int { rawValue + 1 }

	var shortLabel: String {
		switch self {
		case .sayHi: return "Say hi"
		case .pointWifi: return "Watch Zen point"
		case .showThis: return "Show Zen something"
		case .dictate: return "Dictate here"
		case .smallJob: return "Hand Zen a job"
		}
	}

	var title: String {
		switch self {
		case .sayHi: return "Say hi."
		case .pointWifi: return "Watch me point."
		case .showThis: return "Show Zen something."
		case .dictate: return "Dictate right here."
		case .smallJob: return "Hand me a small job."
		}
	}

	var mood: ZenMood {
		switch self {
		case .sayHi: return .listen
		case .pointWifi: return .looking
		case .showThis: return .curious
		case .dictate: return .speak
		case .smallJob: return .think
		}
	}

	/// Concrete phrase the user can say for this step.
	var promptExample: String {
		switch self {
		case .sayHi: return "Hi Zen"
		case .pointWifi: return "Where's my Wi-Fi setting?"
		case .showThis: return "What's this?"
		case .dictate: return "Testing dictation in PixelZen."
		case .smallJob: return "Make a folder called Test on my Desktop"
		}
	}

	/// Instruction tailored to the user's configured keys in `DictationSettings`.
	func instruction(dictation: DictationSettings) -> String {
		switch self {
		case .sayHi:
			return "Hold \(dictation.talkLabel) and say hi. Let go when you finish."
		case .pointWifi:
			return "Hold \(dictation.talkLabel) and ask where your Wi-Fi setting is. Zen will ring it for you."
		case .showThis:
			return "Hover over the Wi-Fi icon in your menu bar, hold \(dictation.showLabel), and ask what it is."
		case .dictate:
			return
				"Click the box below, hold \(dictation.dictateLabel), and speak. Your words land right where you type."
		case .smallJob:
			return
				"Hold \(dictation.talkLabel) and ask Zen to make a folder on your Desktop. If it should ask first (Settings → Privacy), you'll see a confirm card."
		}
	}

	/// Short cue shown inside the step's stage card.
	func cue(dictation: DictationSettings) -> String {
		switch self {
		case .sayHi: return "Hold \(dictation.talkLabel) and say"
		case .pointWifi: return "Hold \(dictation.talkLabel) and ask"
		case .showThis: return "Hover Wi-Fi, hold \(dictation.showLabel) and ask"
		case .dictate: return "Click the box, hold \(dictation.dictateLabel) and speak"
		case .smallJob: return "Hold \(dictation.talkLabel) and say"
		}
	}

	/// Brief reassuring detail under the stage card.
	var detail: String {
		switch self {
		case .sayHi: return "Your voice stays on this Mac."
		case .pointWifi: return "Zen flies out of the notch and puts a ring on the control."
		case .showThis: return "A ring snaps around what you point at, and Zen takes it from there."
		case .dictate: return "Offline, private dictation that works in any app."
		case .smallJob: return "Zen does the job, or asks you first when your Privacy setting says so."
		}
	}

	/// Key caps matching the user's configured trigger for this step.
	func glyphs(dictation: DictationSettings) -> [KeyGlyph] {
		switch self {
		case .sayHi, .pointWifi, .smallJob: return dictation.talkGlyphs
		case .showThis: return dictation.showGlyphs
		case .dictate: return dictation.dictateGlyphs
		}
	}

	/// Short status shown briefly when this step's live signal arrives.
	var doneNote: String {
		switch self {
		case .sayHi: return "Heard you!"
		case .pointWifi: return "Pointed!"
		case .showThis: return "Shown!"
		case .dictate: return "Dictated!"
		case .smallJob: return "Job done!"
		}
	}

	/// Whether `event` satisfies this step.
	func matches(_ event: FirstRunEvent) -> Bool {
		switch (self, event) {
		case (.sayHi, .heardSpeech):
			return true
		case (.pointWifi, .pointed):
			return true
		case (.showThis, .showSent):
			return true
		case (.dictate, .dictated(let text)):
			return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
		case (.smallJob, .confirmShown), (.smallJob, .jobDone):
			return true
		default:
			return false
		}
	}
}

/// Progress state of one first-run step.
enum FirstRunStepStatus: String, Codable, Equatable, Sendable {
	case pending
	case current
	case done
	case skipped
}

/// Plain signals fed by the controller while the interactive first run is open.
enum FirstRunEvent: Equatable, Sendable {
	/// Step 1: Zen heard a spoken utterance after holding the talk key.
	case heardSpeech
	/// Step 2: Zen pointed at a control with `point_at`.
	case pointed
	/// Step 3: The user held the Show Zen chord (⌥⌘) over something and sent it.
	case showSent
	/// Step 4: Dictation produced text into the practice box.
	case dictated(String)
	/// Step 5: A confirmation card was shown for a job.
	case confirmShown
	/// Step 5: A request that ran a command or changed files finished (no card on Full trust).
	case jobDone
}

/// Overall lifecycle of the interactive first run.
enum FirstRunPhase: String, Codable, Equatable, Sendable {
	/// Walking through the five try-it steps.
	case active
	/// Finished or skipped; showing the six-idea "Try these" card.
	case tryThese
	/// "Try these" card dismissed.
	case dismissed
}

/// State change emitted by a `FirstRunModel` transition.
enum FirstRunChange: Equatable, Sendable {
	case completed(FirstRunStep, next: FirstRunStep?)
	case skipped(FirstRunStep, next: FirstRunStep?)
	case skippedAll
	case finished
	case dismissedTryThese
	case replayed
}

/// One concrete suggestion on the post-onboarding "Try these" card.
struct TryTheseIdea: Identifiable, Equatable, Sendable {
	let id: String
	let icon: String
	let prompt: String
	let detail: String

	/// Six short, concrete ideas parameterized by the user's configured shortcuts.
	static func defaults(dictation: DictationSettings = DictationSettings()) -> [TryTheseIdea] {
		[
			TryTheseIdea(
				id: "show-zen",
				icon: "scope",
				prompt: "Hold \(dictation.showLabel) on a button: what does this do?",
				detail: "Rings the control under your pointer"
			),
			TryTheseIdea(
				id: "filevault",
				icon: "map",
				prompt: "Walk me through turning on FileVault",
				detail: "Step-by-step rings in System Settings"
			),
			TryTheseIdea(
				id: "point-setting",
				icon: "scope",
				prompt: "Where do I change my trackpad speed?",
				detail: "Zen flies out and rings the control"
			),
			TryTheseIdea(
				id: "dictate-anywhere",
				icon: "text.cursor",
				prompt: "Hold \(dictation.dictateLabel) in any app to dictate",
				detail: "Private, on-device, typed at your cursor"
			),
			TryTheseIdea(
				id: "tidy-desktop",
				icon: "folder.badge.plus",
				prompt: "Tidy the screenshots on my Desktop",
				detail: "Shows a confirm card before moving files"
			),
			TryTheseIdea(
				id: "read-doc",
				icon: "doc.text",
				prompt: "Summarise the PDF I have open",
				detail: "Reads the whole document on your Mac"
			),
		]
	}
}

/// Pure, testable state machine for the interactive first run (docs/zen/SHOW-ME-PLAN.md §11).
struct FirstRunModel: Equatable, Sendable {
	struct StepState: Identifiable, Equatable, Sendable {
		let step: FirstRunStep
		var status: FirstRunStepStatus

		var id: FirstRunStep { step }
	}

	private(set) var steps: [StepState]
	private(set) var currentStep: FirstRunStep?
	private(set) var phase: FirstRunPhase
	private(set) var lastDictatedText = ""
	private(set) var lastCompletedStep: FirstRunStep?

	init(isFirstRunDone: Bool = false, isTryTheseDismissed: Bool = false) {
		if isFirstRunDone {
			steps = FirstRunStep.allCases.map { StepState(step: $0, status: .done) }
			currentStep = nil
			phase = isTryTheseDismissed ? .dismissed : .tryThese
		} else {
			steps = FirstRunStep.allCases.enumerated().map { index, step in
				StepState(step: step, status: index == 0 ? .current : .pending)
			}
			currentStep = .sayHi
			phase = .active
		}
	}

	init(settings: FirstRunSettings) {
		self.init(isFirstRunDone: settings.isDone, isTryTheseDismissed: settings.isTryTheseDismissed)
	}

	var isActive: Bool { phase == .active }
	var isShowingTryThese: Bool { phase == .tryThese }
	var isFinished: Bool { phase != .active }
	var isTryTheseDismissed: Bool { phase == .dismissed }

	var completedCount: Int { steps.count(where: { $0.status == .done }) }
	var skippedCount: Int { steps.count(where: { $0.status == .skipped }) }
	var resolvedCount: Int { completedCount + skippedCount }

	var progressFraction: Double {
		guard !steps.isEmpty else { return 0 }
		return Double(resolvedCount) / Double(steps.count)
	}

	var summary: String {
		if completedCount == steps.count { return "All \(steps.count) done" }
		if completedCount == 0 { return "Skipped" }
		if skippedCount == 0 { return "\(completedCount) done" }
		return "\(completedCount) done, \(skippedCount) skipped"
	}

	var settingsSnapshot: FirstRunSettings {
		FirstRunSettings(isDone: isFinished, isTryTheseDismissed: isTryTheseDismissed)
	}

	func status(of step: FirstRunStep) -> FirstRunStepStatus {
		steps[step.rawValue].status
	}

	/// Advances when `event` matches the active step; ignores unrelated events or inactive phases.
	@discardableResult
	mutating func receive(_ event: FirstRunEvent) -> FirstRunChange? {
		guard phase == .active, let step = currentStep, step.matches(event) else { return nil }
		if case .dictated(let text) = event {
			lastDictatedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
		}
		lastCompletedStep = step
		let next = advance(from: step, marking: .done)
		return .completed(step, next: next)
	}

	/// Skips the current step and advances to the next one (or to the "Try these" card after the last).
	@discardableResult
	mutating func skip() -> FirstRunChange? {
		guard phase == .active, let step = currentStep else { return nil }
		let next = advance(from: step, marking: .skipped)
		return .skipped(step, next: next)
	}

	/// Skips the current and every remaining step, leaving the "Try these" card visible.
	@discardableResult
	mutating func skipAll() -> FirstRunChange? {
		guard phase == .active else { return nil }
		for index in steps.indices where steps[index].status == .current || steps[index].status == .pending {
			steps[index].status = .skipped
		}
		currentStep = nil
		phase = .tryThese
		return .skippedAll
	}

	/// Ends the interactive first run immediately and leaves the "Try these" card visible.
	@discardableResult
	mutating func finish() -> FirstRunChange? {
		guard phase == .active else { return nil }
		for index in steps.indices where steps[index].status == .current || steps[index].status == .pending {
			steps[index].status = .skipped
		}
		currentStep = nil
		phase = .tryThese
		return .finished
	}

	/// Dismisses the post-onboarding "Try these" card.
	@discardableResult
	mutating func dismissTryThese() -> FirstRunChange? {
		guard phase == .tryThese else { return nil }
		phase = .dismissed
		return .dismissedTryThese
	}

	/// Resets every step and restarts from step 1 (`.sayHi`), regardless of the prior phase.
	@discardableResult
	mutating func replay() -> FirstRunChange {
		steps = FirstRunStep.allCases.enumerated().map { index, step in
			StepState(step: step, status: index == 0 ? .current : .pending)
		}
		currentStep = .sayHi
		phase = .active
		lastDictatedText = ""
		lastCompletedStep = nil
		return .replayed
	}

	private mutating func advance(from step: FirstRunStep, marking status: FirstRunStepStatus) -> FirstRunStep? {
		steps[step.rawValue].status = status
		if let next = FirstRunStep(rawValue: step.rawValue + 1) {
			steps[next.rawValue].status = .current
			currentStep = next
			return next
		}
		currentStep = nil
		phase = .tryThese
		return nil
	}
}

/// Integration seam for the app controller and delegate: no edits to `controller.swift` or `app-delegate.swift`
/// are required inside this module.
struct FirstRunHooks {
	/// Called whenever the active step changes (or becomes `nil` on finish / skip all).
	var onStep: ((FirstRunStep?) -> Void)?
	/// Called when the interactive first run completes or is skipped, transitioning to the "Try these" card.
	var onFinish: ((FirstRunModel) -> Void)?
	/// Called when the user dismisses the "Try these" card.
	var onDismissTryThese: (() -> Void)?
	/// Called when the user replays the first run.
	var onReplay: (() -> Void)?
	/// Called when persisted config flags (`isDone`, `isTryTheseDismissed`) change.
	var onPersist: ((FirstRunSettings) -> Void)?

	init(
		onStep: ((FirstRunStep?) -> Void)? = nil,
		onFinish: ((FirstRunModel) -> Void)? = nil,
		onDismissTryThese: (() -> Void)? = nil,
		onReplay: (() -> Void)? = nil,
		onPersist: ((FirstRunSettings) -> Void)? = nil
	) {
		self.onStep = onStep
		self.onFinish = onFinish
		self.onDismissTryThese = onDismissTryThese
		self.onReplay = onReplay
		self.onPersist = onPersist
	}
}

extension Notification.Name {
	/// Posted by Settings → General → "Replay the first run" if `SettingsModel.onReplayFirstRun` isn't wired.
	static let replayFirstRun = Notification.Name("zen.firstRun.replay")
}

/// Live observable bridge around `FirstRunModel` that receives controller signals and drives onboarding views.
@MainActor final class FirstRunSession: ObservableObject {
	static let shared = FirstRunSession()

	@Published private(set) var model: FirstRunModel
	/// Bound to the practice text box inside step 4 (`.dictate`).
	@Published var practiceText = ""
	/// Briefly holds the last completed step's confirmation note for visual feedback.
	@Published private(set) var recentCompletionNote: String?

	var hooks: FirstRunHooks

	init(model: FirstRunModel = FirstRunModel(), hooks: FirstRunHooks = FirstRunHooks()) {
		self.model = model
		self.hooks = hooks
	}

	/// Synchronizes the session with persisted config at launch.
	func load(from settings: FirstRunSettings) {
		model = FirstRunModel(settings: settings)
		practiceText = ""
		recentCompletionNote = nil
	}

	/// Thread-safe static entry point for `controller.swift` (can be called from any queue).
	nonisolated static func send(_ event: FirstRunEvent) {
		Task { @MainActor in
			FirstRunSession.shared.receive(event)
		}
	}

	/// Main-actor static entry point for callers already on `@MainActor`.
	static func report(_ event: FirstRunEvent) {
		shared.receive(event)
	}

	@discardableResult
	func receive(_ event: FirstRunEvent) -> FirstRunChange? {
		guard let change = model.receive(event) else { return nil }
		if case .dictated(let text) = event {
			let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
			if practiceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
				practiceText = trimmed
			}
		}
		handle(change)
		return change
	}

	@discardableResult
	func skip() -> FirstRunChange? {
		guard let change = model.skip() else { return nil }
		handle(change)
		return change
	}

	@discardableResult
	func skipAll() -> FirstRunChange? {
		guard let change = model.skipAll() else { return nil }
		handle(change)
		return change
	}

	@discardableResult
	func finish() -> FirstRunChange? {
		guard let change = model.finish() else { return nil }
		handle(change)
		return change
	}

	@discardableResult
	func dismissTryThese() -> FirstRunChange? {
		guard let change = model.dismissTryThese() else { return nil }
		handle(change)
		return change
	}

	@discardableResult
	func replay() -> FirstRunChange {
		practiceText = ""
		recentCompletionNote = nil
		let change = model.replay()
		handle(change)
		return change
	}

	/// Loads a fixed state for off-screen PNG previews without triggering hooks or persistence.
	func setPreviewState(_ previewModel: FirstRunModel, practiceText: String = "", note: String? = nil) {
		self.model = previewModel
		self.practiceText = practiceText
		self.recentCompletionNote = note
	}

	private func handle(_ change: FirstRunChange) {
		switch change {
		case .completed(let step, let next):
			recentCompletionNote = step.doneNote
			Log.info(message: "first-run: step \(step.number) done (\(step.shortLabel))")
			hooks.onStep?(next)
			if next == nil {
				Log.info(message: "first-run: finished (\(model.summary))")
				hooks.onPersist?(model.settingsSnapshot)
				hooks.onFinish?(model)
			}
		case .skipped(let step, let next):
			recentCompletionNote = nil
			Log.info(message: "first-run: step \(step.number) skipped (\(step.shortLabel))")
			hooks.onStep?(next)
			if next == nil {
				Log.info(message: "first-run: finished (\(model.summary))")
				hooks.onPersist?(model.settingsSnapshot)
				hooks.onFinish?(model)
			}
		case .skippedAll:
			recentCompletionNote = nil
			Log.info(message: "first-run: skipped all (\(model.summary))")
			hooks.onStep?(nil)
			hooks.onPersist?(model.settingsSnapshot)
			hooks.onFinish?(model)
		case .finished:
			recentCompletionNote = nil
			Log.info(message: "first-run: finished (\(model.summary))")
			hooks.onStep?(nil)
			hooks.onPersist?(model.settingsSnapshot)
			hooks.onFinish?(model)
		case .dismissedTryThese:
			Log.info(message: "first-run: try-these dismissed")
			hooks.onPersist?(model.settingsSnapshot)
			hooks.onDismissTryThese?()
		case .replayed:
			Log.info(message: "first-run: replayed")
			hooks.onPersist?(model.settingsSnapshot)
			hooks.onStep?(model.currentStep)
			hooks.onReplay?()
		}
	}
}
