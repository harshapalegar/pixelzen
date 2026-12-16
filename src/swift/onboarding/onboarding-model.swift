import AVFoundation
import AppKit
import SwiftUI

/// First-run setup (Paper board 04): six steps in one small dark window, in Zen's own voice.
enum OnboardingStep: Int, CaseIterable, Identifiable {
	case welcome, engine, permissions, fnKey, voice, firstTask

	var id: Int { rawValue }

	var title: String {
		switch self {
		case .welcome: return "Hi, I'm Zen."
		case .engine: return "Who do I think with?"
		case .permissions: return "Lend me your Mac."
		case .fnKey: return "Let me have fn."
		case .voice: return "Give me a voice."
		case .firstTask: return "Try me."
		}
	}

	/// Zen's face on each step.
	var mood: ZenMood {
		switch self {
		case .welcome: return .happy
		case .engine: return .listen
		case .permissions: return .awake
		case .fnKey: return .confused
		case .voice: return .speak
		case .firstTask: return .awake
		}
	}
}

/// What macOS does when the Globe (fn) key is pressed (System Settings → Keyboard → "Press 🌐 key to").
enum FnKeyUsage: Int, Equatable {
	case doNothing = 0
	case changeInputSource = 1
	case showEmoji = 2
	case startDictation = 3
	case unknown = -1

	var title: String {
		switch self {
		case .doNothing: return "Do nothing"
		case .changeInputSource: return "Change input source"
		case .showEmoji: return "Show emoji"
		case .startDictation: return "Start dictation"
		case .unknown: return "Not set"
		}
	}

	/// Reads the setting fresh (it changes while setup is open).
	static func current() -> FnKeyUsage {
		CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
		guard let value = CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString)
		else { return .showEmoji }  // macOS's default on Globe keyboards
		return FnKeyUsage(rawValue: (value as? NSNumber)?.intValue ?? -1) ?? .unknown
	}

	static func openKeyboardSettings() {
		NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
	}
}

@MainActor final class OnboardingModel: ObservableObject {
	@Published var step = OnboardingStep.welcome {
		didSet { stepChanged(from: oldValue) }
	}
	@Published private(set) var engines: [EngineID: EngineCheck] = [.claude: .checking, .chatgpt: .checking]
	@Published private(set) var fnUsage = FnKeyUsage.current()
	/// The talk key is down right now (the first-task keycap lights up).
	@Published private(set) var isTalkKeyDown = false
	/// The talk key reached Zen at least once.
	@Published private(set) var hasHeardTalkKey = false
	/// The "You're all set" moment before the window folds back into the notch.
	@Published private(set) var isAllSet = false
	/// Other dictation apps on this Mac (Wispr Flow, Hex…).
	@Published private(set) var otherDictationApps: [DictationApp] = []
	/// The Terms box on the welcome step. Agreeing is recorded when setup finishes (see `finish()`).
	@Published var isAgreeingToTerms = false
	private var hasSuggestedDictation = false
	/// How other dictation apps are found, and the Globe key's setting (tests pass their own).
	var findDictationApps: () -> [DictationApp] = { DictationApps.installed() }
	var readFnUsage: () -> FnKeyUsage = FnKeyUsage.current
	/// Downloads the voice models (tests don't).
	var startVoiceModels: () -> Void = { VoiceModels.shared.startAll() }
	/// Config, permissions and voice models are shared with Settings.
	let settings: SettingsModel
	let voices = VoiceModels.shared
	/// The five interactive "try it" steps and post-run "Try these" card at the end of setup.
	private(set) var firstRun: FirstRunSession
	var onFinish: (() -> Void)?
	/// The first-task step opened: the assistant starts so holding the key really works.
	var onReadyForFirstTask: (() -> Void)?

	private var watcher: Task<Void, Never>?
	private var keyMonitors: [Any] = []
	/// Previews show a state as given: no live checks.
	private var isPreviewing = false

	init(settings: SettingsModel, firstRun: FirstRunSession = .shared) {
		self.settings = settings
		self.firstRun = firstRun
	}

	var chosenEngine: EngineID {
		get { settings.config.engine }
		set { settings.config.engine = newValue }
	}

	var talkKey: DictationKey { settings.config.dictation.effectiveTalkKey }

	// MARK: Navigation

	var isStepComplete: Bool { isComplete(step: step) }

	func isComplete(step: OnboardingStep) -> Bool {
		switch step {
		case .welcome: return isAgreeingToTerms || settings.config.hasAcceptedCurrentTerms
		case .engine: return engines[chosenEngine]?.isReady == true
		case .permissions:
			return MacPermission.allCases.filter { $0.importance == .required }.allSatisfy {
				settings.permissions.isGranted(permission: $0)
			}
		case .fnKey: return isTalkKeyFree
		// The models keep downloading in the background; Apple's voice fills in meanwhile.
		case .voice, .firstTask: return true
		}
	}

	/// Holding the talk key won't also open the emoji picker (or start Apple's dictation).
	var isTalkKeyFree: Bool { talkKey != .fn || fnUsage == .doNothing }

	func goBack() {
		guard let previous = OnboardingStep(rawValue: step.rawValue - 1) else { return }
		step = previous
	}

	func goForward() {
		guard let next = OnboardingStep(rawValue: step.rawValue + 1) else {
			finish()
			return
		}
		guard isComplete(step: step) else { return }
		step = next
	}

	/// The last step's button: records the agreement (version and time, on this Mac only), then the
	/// "You're all set" moment, then Zen starts.
	func finish() {
		guard isComplete(step: .welcome) else { return }  // Zen never starts without the Terms agreed to
		stopWatching()
		stopKeyMonitor()
		if !settings.config.hasAcceptedCurrentTerms { settings.config.acceptedTerms = .now() }
		settings.config.hasCompletedOnboarding = true
		settings.config.firstRun = firstRun.model.settingsSnapshot
		isAllSet = true
		onFinish?()
	}

	func windowClosed() {
		stopWatching()
		stopKeyMonitor()
	}

	func windowShown() {
		guard watcher == nil else { return }
		stepChanged(from: step == .welcome ? .engine : .welcome)
	}

	private func stepChanged(from previous: OnboardingStep) {
		guard step != previous, !isPreviewing else { return }
		stopWatching()
		if previous == .firstTask { stopKeyMonitor() }
		switch step {
		case .welcome: startVoiceModels()  // the models download while you read
		case .engine: checkEngines()
		case .permissions:
			checkDictationApps()
			watchPermissions()
		case .fnKey: watchFnKey(isComingBack: previous.rawValue > OnboardingStep.fnKey.rawValue)
		case .voice: startVoiceModels()
		case .firstTask:
			if !settings.config.hasAcceptedCurrentTerms, isAgreeingToTerms {
				settings.config.acceptedTerms = .now()
			}
			if !settings.config.firstRun.isDone, !firstRun.model.isActive {
				firstRun.replay()
			}
			startKeyMonitor()
			onReadyForFirstTask?()
		}
	}

	// MARK: Engines

	func checkEngines() {
		Task { @MainActor in
			async let claude = Engines.check(engine: .claude)
			async let chatgpt = Engines.check(engine: .chatgpt)
			let results = await (claude, chatgpt)
			engines[.claude] = results.0
			engines[.chatgpt] = results.1

		}
		watch { [weak self] in
			guard let self else { return true }
			for engine in EngineID.allCases where [.installing, .signingIn].contains(self.engines[engine]) {
				let result = await Engines.check(engine: engine)
				switch (self.engines[engine], result) {
				case (.installing, .missing), (.signingIn, .signedOut): break  // not there yet
				default: self.engines[engine] = result
				}
			}
			return false
		}
	}

	func choose(engine: EngineID) {
		guard engines[engine]?.isReady == true else { return }
		chosenEngine = engine
	}

	func install(engine: EngineID) {
		Terminal.run(command: Engines.installCommand(engine: engine))
		engines[engine] = .installing
	}

	func signIn(engine: EngineID) {
		Terminal.run(command: Engines.signInCommand(engine: engine))
		engines[engine] = .signingIn
	}

	func cancelSignIn(engine: EngineID) {
		Task { @MainActor in engines[engine] = await Engines.check(engine: engine) }
	}

	// MARK: Permissions

	/// The rows of step 3, in order. Automation is asked per app the first time Zen uses one.
	static let permissionRows: [MacPermission] = [.microphone, .accessibility, .screenRecording]

	/// For "You're all set": "3 permissions", of the ones you gave. It said 4 whatever you had allowed.
	var permissionSummary: String {
		let count = Self.permissionRows.filter { settings.permissions.isGranted(permission: $0) }.count
		return "\(count) permission\(count == 1 ? "" : "s")"
	}

	func grant(permission: MacPermission) { permission.request() }

	private func watchPermissions() {
		settings.refreshPermissions()
		watch { [weak self] in
			self?.settings.refreshPermissions()
			return false  // keep watching while the step is open
		}
	}

	/// Zen's dictation is on by default. With another dictation app installed it starts off on a first setup
	/// (both would react to a held key and paste twice); running setup again never changes a choice already made.
	func checkDictationApps() {
		otherDictationApps = findDictationApps()
		guard !hasSuggestedDictation else { return }
		hasSuggestedDictation = true
		if !otherDictationApps.isEmpty, !settings.config.hasCompletedOnboarding {
			settings.config.dictation.isEnabled = false
		}
	}

	var isDictationRecommended: Bool { otherDictationApps.isEmpty }

	// MARK: The fn key

	/// Watches the Globe key setting and moves on by itself once it's "Do Nothing"; not when it already was and you came
	/// back here. It sent you forward again within two seconds, so the steps before it were out of reach.
	private func watchFnKey(isComingBack: Bool) {
		fnUsage = readFnUsage()
		var movesOn = !isComingBack || !isTalkKeyFree
		watch { [weak self] in
			guard let self else { return true }
			let usage = self.readFnUsage()
			if usage != self.fnUsage { self.fnUsage = usage }
			if !self.isTalkKeyFree { movesOn = true }
			if self.isTalkKeyFree, movesOn {
				try? await Task.sleep(nanoseconds: 700_000_000)
				if self.step == .fnKey { self.step = .voice }
				return true
			}
			return false
		}
	}

	func useRightCommandInstead() {
		settings.config.dictation.key = .rightCommand
		step = .voice
	}

	// MARK: First task

	/// Lights the keycap while the talk key is held (needs Accessibility, granted two steps back).
	private func startKeyMonitor() {
		stopKeyMonitor()
		let handler: (NSEvent) -> Void = { [weak self] event in
			guard let self else { return }
			let isDown = Self.isTalkKey(key: self.talkKey, down: event)
			if isDown != self.isTalkKeyDown { self.isTalkKeyDown = isDown }
			if isDown { self.hasHeardTalkKey = true }
		}
		if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handler) {
			keyMonitors.append(global)
		}
		if let local = NSEvent.addLocalMonitorForEvents(
			matching: .flagsChanged,
			handler: { event in
				handler(event)
				return event
			})
		{
			keyMonitors.append(local)
		}
	}

	private func stopKeyMonitor() {
		keyMonitors.forEach(NSEvent.removeMonitor)
		keyMonitors = []
		isTalkKeyDown = false
	}

	static func isTalkKey(key: DictationKey, down event: NSEvent) -> Bool {
		let flags = event.cgEvent?.flags.rawValue ?? UInt64(event.modifierFlags.rawValue)
		return (flags & key.deviceMask) != 0
	}

	// MARK: Previews

	/// Dev-only (`PixelZen --render-onboarding`): shows a step with given results, no real checks.
	func setPreviewState(
		step: OnboardingStep, engines: [EngineID: EngineCheck], fnUsage: FnKeyUsage = .doNothing,
		isTalkKeyDown: Bool = false, isAllSet: Bool = false
	) {
		isPreviewing = true
		self.firstRun = FirstRunSession(model: FirstRunModel())
		self.engines = engines
		self.fnUsage = fnUsage
		self.isTalkKeyDown = isTalkKeyDown
		self.hasHeardTalkKey = isTalkKeyDown
		self.isAllSet = isAllSet
		self.step = step
		stopWatching()
		stopKeyMonitor()
		self.isTalkKeyDown = isTalkKeyDown
	}

	// MARK: Watching

	/// Re-runs `check` every second until it returns true or the step changes.
	private func watch(check: @escaping @MainActor () async -> Bool) {
		stopWatching()
		watcher = Task { @MainActor in
			while !Task.isCancelled {
				try? await Task.sleep(nanoseconds: 1_000_000_000)
				guard !Task.isCancelled else { return }
				if await check() { return }
			}
		}
	}

	private func stopWatching() {
		watcher?.cancel()
		watcher = nil
	}
}
