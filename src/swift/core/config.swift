import Foundation

/// User-editable settings, persisted at ~/.pixelzen/config.json.
///
/// Every field declares its default right here: on load, the stored JSON is laid over the
/// defaults, so a missing key (new setting, older file) simply takes its default.
struct Config: Codable, Equatable {
	var apiKeys = APIKeys()
	var textToSpeech = TextToSpeechSettings()
	var speechToText = SpeechToTextSettings()
	/// Hold a key in any app, speak, let go: the text is pasted where you're typing.
	var dictation = DictationSettings()
	/// Zen's global shortcuts (⌘J to talk…), each changeable or off in Settings → Keyboard.
	var shortcuts = ShortcutSettings()
	/// Hold ⌥⌘ to show Zen something with the pointer (docs/zen/SHOW-ME-PLAN.md §9), with a ring around it.
	var show = ShowSettings()
	/// Interactive first-run practice steps and the "Try these" card (docs/zen/SHOW-ME-PLAN.md §11).
	var firstRun = FirstRunSettings()

	/// Little eyes blink in the notch now and then while Zen waits.
	/// Unused: Zen no longer peeks out of the notch on its own. Kept so existing config files round-trip.
	var isZenShownWhenIdle = false
	/// Opt-in dormant eye-peek from the notch (Settings → General → Peek from the notch). Off by default so idle CPU
	/// stays at zero redraws until explicitly turned on.
	var isNotchPeekEnabled = false
	var pet = PetSettings()
	/// Which screen the island appears on.
	var notchDisplay = NotchDisplay.followPointer
	var islandSize = IslandSize.comfy
	/// The notch is the main way in; the menu bar icon is optional.
	var isMenuBarIconShown = true
	/// How much Zen does without asking first (Settings → Privacy).
	var trust = TrustSettings()
	/// Zen keeps lasting facts (preferences, people, accounts) as plain files in ~/.pixelzen/memory.
	var isMemoryEnabled = true
	/// Whisper handles languages Parakeet doesn't ("hi", "kn"…); empty: English only.
	var otherLanguages: [String] = []

	/// "Hey Zen" wakes Zen with no key (docs/zen/WAKE-PLAN.md). Off until you turn it on.
	var wake = WakeSettings()
	/// When Zen listens for an answer after a reply, without the talk key (docs/zen/EXIT-PLAN.md).
	var followUp = FollowUpMode.always
	/// Unused (replaced by `followUp`; a stored `false` becomes `never`). Kept so existing config files round-trip.
	var isFollowUpEnabled = true
	var followUpSeconds = 6.0
	/// Unused (replaced by `sendAfterPauseSeconds`). Kept so existing config files round-trip.
	var endOfSpeechSeconds = 1.4
	/// Unused (replaced by `pauseBeforeSending`, which Silero measures). Kept so existing config files round-trip.
	var sendAfterPauseSeconds = 5.0
	/// When you're not holding the talk key (a follow-up, or talking from the menu), this much silence after you've
	/// spoken sends what you said; more when you trail off on "and…" or "um…" (`EndOfSpeech`). Holding ⌥ sends the
	/// moment you let go.
	var pauseBeforeSending = 0.8
	/// Talk over Zen while it speaks to stop it and change your request. For now only with headphones (`BargeInMic`).
	var isInterruptByVoiceEnabled = true
	/// Show replies in the voice bar without speaking them.
	var isSilentMode = false
	/// How fast Zen's own pointer glides to what it clicks while it works on your screen (`PointerPace`).
	var pointerPace = PointerPace.normal
	/// Light trackpad taps when Zen starts listening, hands the pointer back, asks before acting, or finishes.
	var isHapticsEnabled = true
	/// Silent mode said for a while ("be quiet for an hour", `SettingCommand`) ends then, also after a relaunch. nil:
	/// until it's turned off.
	var silentModeUntil: Date? = nil
	/// Which microphone to listen with: nil = the system default, `MicrophoneChoice.builtIn`, or a device UID.
	var microphone: String? = nil
	/// What other apps' sound does while Zen listens or speaks.
	var otherAudio = OtherAudioBehavior.lower
	/// What `lower` takes other apps down to: a share of their volume.
	var otherAudioLevel = 0.2

	/// Which assistant Zen thinks with (Settings → AI, or "ask ChatGPT…" mid-thread).
	var engine = EngineID.claude
	/// The ChatGPT engine's model and effort (Codex).
	var codexModel = ""
	var codexEffort = "high"
	/// Say "ask ChatGPT" or "ask Claude" to switch engines mid-thread.
	var isVoiceSwitchEnabled = true
	/// When one engine hits its plan limit, offer the other.
	var isEngineFallbackEnabled = true

	var isChromeEnabled = true
	var screenAccess = ScreenAccess.auto
	var claudeModel = ClaudeModel.opus
	var claudeEffort = ClaudeEffort.medium
	/// nil = Zen's own workspace (~/.pixelzen/workspace), which keeps its sessions apart from yours.
	var workingDirectory: String? = nil
	/// Download new versions in the background and install them when Zen is idle (Settings → General).
	var isAutoUpdateEnabled = true
	/// The first-run setup was finished (it checks Claude Code, the login, the mic and the voice).
	var hasCompletedOnboarding = false
	/// The version What's new was last shown for, or that was installed (`WhatsNew`): its card comes once per update.
	var lastSeenVersion: String? = nil
	/// The Terms and Privacy Policy the user agreed to in setup, and when. Kept only on this Mac.
	var acceptedTerms: AcceptedTerms? = nil

	/// Zen starts only once the current Terms are agreed to (see `Constants.termsVersion`).
	var hasAcceptedCurrentTerms: Bool { acceptedTerms?.version == Constants.termsVersion }
}

struct AcceptedTerms: Codable, Equatable {
	let version: String
	/// ISO 8601, e.g. "2026-11-25T13:40:00Z".
	let acceptedAt: String

	static func now() -> AcceptedTerms {
		AcceptedTerms(version: Constants.termsVersion, acceptedAt: ISO8601DateFormatter().string(from: Date()))
	}
}

/// The frontier models Zen offers. A stored choice that isn't one of them (older builds offered
/// Sonnet, Haiku and "Claude Code's default") becomes Opus.
enum ClaudeModel: String, Codable, CaseIterable {
	case opus = "claude-opus-5-5"
	case fable = "claude-fable-5-2"

	init(from decoder: Decoder) throws {
		self = ClaudeModel(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .opus
	}

	var title: String {
		switch self {
		case .opus: return "Claude Opus 5.5"
		case .fable: return "Claude Fable 5.2"
		}
	}

	var subtitle: String {
		switch self {
		case .opus: return "Recommended: frontier capability at voice speed"
		case .fable: return "Most capable, slower replies"
		}
	}
}

/// How hard Claude thinks before answering. Higher is more thorough and slower.
/// How hard Claude thinks. Zen never goes below medium: a voice request is a real task, and lighter thinking
/// gets it wrong. A `low` saved by an older version reads as medium.
enum ClaudeEffort: String, Codable, CaseIterable {
	case medium, high, xhigh, max

	init(from decoder: Decoder) throws {
		self = ClaudeEffort(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .medium
	}

	var title: String {
		switch self {
		case .medium: return "Medium"
		case .high: return "High"
		case .xhigh: return "Extra high"
		case .max: return "Max"
		}
	}

	var subtitle: String {
		switch self {
		case .medium: return "Recommended: quick and capable (the minimum)"
		case .high: return "More thorough, slower"
		case .xhigh: return "Deep work on hard tasks"
		case .max: return "Slowest, thinks the longest"
		}
	}
}

enum NotchDisplay: String, Codable, CaseIterable {
	case followPointer, builtIn, main

	init(from decoder: Decoder) throws {
		self = NotchDisplay(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .followPointer
	}

	var title: String {
		switch self {
		case .followPointer: return "Follow pointer"
		case .builtIn: return "Built-in display"
		case .main: return "Main display"
		}
	}
}

enum IslandSize: String, Codable, CaseIterable {
	case compact, comfy

	init(from decoder: Decoder) throws {
		self = IslandSize(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .comfy
	}
}

/// Saying "Hey Zen" to talk, with no key (docs/zen/WAKE-PLAN.md).
struct WakeSettings: Codable, Equatable {
	/// Off until you turn it on: while it's on, the mic stays open whenever Zen is at rest (macOS shows the orange
	/// dot). What it hears stays in memory on this Mac.
	var isEnabled = false
	/// Also wake on "Zen, …" without "hey".
	var isRelaxed = false
	/// Keep Bluetooth headphones' own mic open for it when they're the only mic. They stay in call mode meanwhile,
	/// so everything plays at phone-call quality.
	var allowsHeadsetMic = false
	/// Pause while another app has the mic open (a call). Off for an app that never lets go of it (Krisp, a voice
	/// channel left open).
	var pausesForOtherApps = true
	/// The one-time card offering it was shown.
	var hasOffered = false
}

/// When Zen listens for you after a reply, with no key. By default after every reply, so you can keep talking;
/// "thanks", "that's all" or "bye" end the conversation instead (`Closer`). A stored value that isn't one of these
/// becomes `always`: that includes "afterQuestions", 1.0.10's default, which left Zen almost never listening (it's
/// told not to end on a question).
enum FollowUpMode: String, Codable, CaseIterable {
	case always, whenAsked, never

	init(from decoder: Decoder) throws {
		self = FollowUpMode(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .always
	}

	var title: String {
		switch self {
		case .always: return "After every reply"
		case .whenAsked: return "When Zen asks"
		case .never: return "Never"
		}
	}

	var subtitle: String {
		switch self {
		case .always: return "Keep talking for a few seconds"
		case .whenAsked: return "Only after a question"
		case .never: return "Press the talk key each time"
		}
	}
}

/// Other apps' sound while Zen listens or speaks. Lower and mute keep Zen's own voice as it is.
enum OtherAudioBehavior: String, Codable, CaseIterable {
	case lower, mute, pauseMedia, nothing

	var title: String {
		switch self {
		case .lower: return "Lower audio"
		case .mute: return "Mute"
		case .pauseMedia: return "Pause media"
		case .nothing: return "Do nothing"
		}
	}

	var subtitle: String {
		switch self {
		case .lower: return "Turn other apps down"
		case .mute: return "Silence other apps"
		case .pauseMedia: return "Music, Spotify and VLC"
		case .nothing: return "Leave other apps alone"
		}
	}
}

/// Whether the agent may see and operate the screen: screenshots, pointer and keyboard.
/// A stored value that isn't one of these (older builds offered "ask") becomes `auto`.
enum ScreenAccess: String, Codable, CaseIterable {
	case auto, off

	init(from decoder: Decoder) throws {
		self = ScreenAccess(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .auto
	}
}

// MARK: - Persistence

extension Config {
	private static let saveQueue = DispatchQueue(label: "zen.config")

	/// Reads the config at launch (before anything else runs, so this one read is synchronous).
	static func load() -> Config {
		PrivateFolder.prepare()
		var config = Config()
		do {
			let read = try read(data: Data(contentsOf: Constants.configFile))
			config = read.config
			if !read.reset.isEmpty {
				// The save below writes their defaults: the file as it was is kept beside it.
				Log.info(message: "config: couldn't read \(read.reset.joined(separator: ", ")), using their defaults")
				keepUnreadableCopy(of: Constants.configFile)
			}
		} catch CocoaError.fileReadNoSuchFile {
			Log.info(message: "config: none yet, using defaults")
		} catch {
			Log.info(message: "config: unreadable (\(error)), using defaults")
			keepUnreadableCopy(of: Constants.configFile)
		}
		// OPENAI_API_KEY in the environment used to be copied into the file here: no voice Zen offers uses a key,
		// so a secret meant for the shell isn't written to disk.
		config.save()  // writes back new defaults and the current shape
		return config
	}

	/// What's on disk, just to look at it. Unlike `load` it writes nothing back: that put the config as it was over a
	/// change still on its way to the disk.
	static func stored(file: URL = Constants.configFile) -> Config {
		(try? Data(contentsOf: file)).flatMap { try? decoded(data: $0) } ?? Config()
	}

	private static let pendingLock = NSLock()
	/// The newest config not written yet. A slider sends dozens of changes a second: they fold into one write.
	nonisolated(unsafe) private static var pending: Config?

	/// Saves in the background. Changes made while a write waits are folded into it, so the last change always wins.
	func save() {
		Self.pendingLock.lock()
		let isQueued = Self.pending != nil
		Self.pending = self
		Self.pendingLock.unlock()
		guard !isQueued else { return }
		Self.saveQueue.async {
			Self.pendingLock.lock()
			let config = Self.pending
			Self.pending = nil
			Self.pendingLock.unlock()
			guard let config else { return }
			let encoder = JSONEncoder()
			encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
			do {
				try encoder.encode(config).write(to: Constants.configFile, options: .atomic)
				chmod(Constants.configFile.path, 0o600)
			} catch {
				Log.info(message: "config: save failed: \(error)")
			}
		}
	}

	/// Waits for the last change to be on disk (on quit).
	static func flushSaves() { saveQueue.sync {} }

	/// A stored config.json (any version), upgraded and laid over the defaults.
	static func decoded(data: Data) throws -> Config { try read(data: data).config }

	/// `decoded(data:)`, plus the settings that couldn't be read ("otherAudio", "wake.isEnabled"). Each of those takes
	/// its default and everything else is kept, so one value this version doesn't know (a newer version's choice, a
	/// hand edit) never resets onboarding, the terms, the mic or the engine. Throws only when the file isn't a JSON
	/// object at all.
	static func read(data: Data) throws -> (config: Config, reset: [String]) {
		guard let stored = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
			throw CocoaError(.fileReadCorruptFile)
		}
		var upgraded = ConfigMigration.voiceSpeed(
			stored: ConfigMigration.followUpMode(
				stored: ConfigMigration.pasteLastToggle(stored: ConfigMigration.migrated(stored: stored))))
		var reset: [String] = []
		while true {
			do {
				return (try decode(stored: upgraded), reset)
			} catch let error as DecodingError {
				// Each pass drops one stored value, so this ends: at the latest when nothing stored is left.
				guard let path = error.failingPath, let pruned = removing(path: path, from: upgraded) else {
					throw error
				}
				upgraded = pruned.stored
				reset.append(pruned.removed.joined(separator: "."))
			}
		}
	}

	/// `stored` without the value at `path` (a list goes as a whole), and the keys of what was removed. nil when
	/// `stored` has nothing there, so the value that failed was a default.
	static func removing(path: [CodingKey], from stored: [String: Any]) -> (stored: [String: Any], removed: [String])? {
		guard let first = path.first, first.intValue == nil, stored[first.stringValue] != nil else { return nil }
		var result = stored
		if let nested = stored[first.stringValue] as? [String: Any],
			let inner = removing(path: Array(path.dropFirst()), from: nested)
		{
			result[first.stringValue] = inner.stored
			return (result, [first.stringValue] + inner.removed)
		}
		result.removeValue(forKey: first.stringValue)
		return (result, [first.stringValue])
	}

	/// Keeps `file` as it was (config.json.unreadable, private like the config), before defaults are saved over it.
	@discardableResult
	static func keepUnreadableCopy(of file: URL) -> URL? {
		let copy = file.appendingPathExtension("unreadable")
		try? FileManager.default.removeItem(at: copy)
		do {
			try FileManager.default.copyItem(at: file, to: copy)
			chmod(copy.path, 0o600)
			return copy
		} catch {
			Log.info(message: "config: couldn't keep a copy of the unreadable file: \(error)")
			return nil
		}
	}

	/// Lays `stored` over the defaults, then decodes.
	private static func decode(stored: [String: Any]) throws -> Config {
		let defaults = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Config())) as? [String: Any] ?? [:]
		let merged = merge(base: defaults, overlay: stored)
		var config = try JSONDecoder().decode(Config.self, from: JSONSerialization.data(withJSONObject: merged))
		config.textToSpeech.speed = VoiceSpeed.clamped(config.textToSpeech.speed)
		return config
	}

	private static func merge(base: [String: Any], overlay: [String: Any]) -> [String: Any] {
		var result = base
		for (key, value) in overlay {
			// Not a shortcut: the default's key with other modifiers is neither of the two (⌘V, taken from every app).
			if let nested = value as? [String: Any], let baseNested = base[key] as? [String: Any],
				baseNested["keyCode"] == nil
			{
				result[key] = merge(base: baseNested, overlay: nested)
			} else {
				result[key] = value
			}
		}
		return result
	}
}

extension DecodingError {
	/// Where the value that failed sits: for a missing key, the object missing it.
	fileprivate var failingPath: [CodingKey]? {
		switch self {
		case .typeMismatch(_, let context), .valueNotFound(_, let context), .keyNotFound(_, let context),
			.dataCorrupted(let context):
			return context.codingPath
		@unknown default:
			return nil
		}
	}
}
