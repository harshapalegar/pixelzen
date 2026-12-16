import Foundation

/// App-wide constants. Provider-specific ones (endpoints, models) live in each provider's file.
enum Constants {
	// MARK: Files (~/.pixelzen)

	static let zenDirectory = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".pixelzen")
	static let configFile = zenDirectory.appendingPathComponent("config.json")
	static let logFile = zenDirectory.appendingPathComponent("zen.log")
	static let memoryDirectory = zenDirectory.appendingPathComponent("memory")
	static let memoryIndexFile = memoryDirectory.appendingPathComponent("MEMORY.md")
	/// Instructions appended to Claude Code's system prompt (written by Settings, read by the brain).
	static let promptFile = zenDirectory.appendingPathComponent("system_prompt.md")
	/// The brain writes its built-in prompt here so Settings can show and restore it.
	static let defaultPromptFile = zenDirectory.appendingPathComponent("default_system_prompt.md")
	/// The brain appends one line per conversation start or move here (see session.ts), for the Threads window.
	static let threadsFile = zenDirectory.appendingPathComponent("threads.jsonl")
	/// One line per task session: id, name and the thread that started it (written by the brain).
	static let tasksFile = zenDirectory.appendingPathComponent("tasks.jsonl")
	/// The brain's current foreground session id.
	static let sessionFile = zenDirectory.appendingPathComponent("session_id")
	/// Recent dictations (a week's worth), one JSON line each.
	static let dictationsFile = zenDirectory.appendingPathComponent("dictations.jsonl")
	/// The current conversation's walkthrough, one record per change (SHOW-ME-PLAN §6a), so a relaunch can show it
	/// paused. Removed when the conversation changes.
	static let walkthroughFile = zenDirectory.appendingPathComponent("walkthrough.jsonl")
	/// Zen's own copy of every conversation (the brain mirrors each transcript here), kept whatever Claude Code
	/// cleans up.
	static let threadsDirectory = zenDirectory.appendingPathComponent("threads")
	/// Where Zen's Claude Code runs unless Settings picks a folder, so its sessions are a project of their own.
	static let workspaceDirectory = zenDirectory.appendingPathComponent("workspace")
	/// Where Claude Code keeps session transcripts, one folder per working directory.
	static let claudeProjectsDirectory = URL(fileURLWithPath: NSHomeDirectory())
		.appendingPathComponent(".claude/projects")

	// MARK: Threads

	/// Context window of the models Zen offers; Claude Code compacts a conversation as it nears this.
	static func contextWindow(model: String) -> Int {
		model.contains("haiku-4") ? 200_000 : 1_000_000
	}

	// MARK: Defaults keys and Info.plist keys

	/// Dev-only hooks (demo recordings, HUD previews): `defaults write <bundle id> ZenDevHooks -bool true`.
	static let devHooksDefaultsKey = "ZenDevHooks"
	/// `defaults write com.pixelzen.app ZenWakeDebug -bool true`, then relaunch: the log gets each sound heard while
	/// waiting for "Hey Zen" and what Parakeet made of it, to find why Zen doesn't wake for someone. Off by default,
	/// since it puts what's said near the Mac in the log.
	static let wakeDebugDefaultsKey = "ZenWakeDebug"
	/// Dev-only (with ZenDevHooks): Apple's live recognizer quits right after it starts, as macOS's speech service
	/// did with the disk full (`AppleSpeechSession.isBreakTest`). Read at each listen, no relaunch needed.
	static let breakAppleSpeechDefaultsKey = "ZenTestBreakAppleSpeech"
	static let sayNotification = Notification.Name("com.pixelzen.app.say")
	static let previewHUDNotification = Notification.Name("com.pixelzen.app.previewHUD")
	/// Dev-only: run a menu action by name (stop, newConversation, sendToBackground, stopBackground, state, permissions…).
	static let actionNotification = Notification.Name("com.pixelzen.app.action")

	// MARK: Audio

	/// Microphone audio is 16 kHz mono signed 16-bit PCM everywhere after capture.
	static let micSampleRate: Double = 16000
	static let micBytesPerSecond = 32000

	/// Spelling hints for speech-to-text, so "Zen" isn't heard as "bowl" and "Claude" as "cloud".
	static let speechKeyterms = ["Zen", "Claude", "Claude Code"]

	// MARK: Voice loop timing (seconds)

	/// Mic audio kept from before speech-to-text connects, so the first words aren't lost. Long enough for a listen
	/// started by "Hey Zen": the phrase is checked after 1.25 s of speech (about 1.9 s of audio with the pre-roll),
	/// read in about 0.1 s, and the turn begins with all of it.
	static let micRingBufferSeconds = 6.0
	/// No speech at all after ⌘J for this long cancels listening (once you speak, only Enter sends).
	static let manualNoSpeechTimeout = 20.0
	/// Longest single utterance before it is sent anyway, if Enter never comes.
	static let maxUtteranceSeconds = 600.0
	/// A dictation shows its bar and lowers other apps only once the key is held this long.
	static let dictationRevealSeconds = 0.2
	/// Long work says what it's doing once it has run this long, and then at most this often.
	static let progressAfterSeconds = 4.0
	/// Screen-control work says what it's doing sooner so multi-step actions don't feel silent.
	static let screenProgressAfterSeconds = 2.8
	static let progressEverySeconds = 12.0
	/// Small talk on the on-device model that takes longer than this goes to the engine instead.
	static let smallTalkTimeoutSeconds = 2.5
	/// A finished-sounding sentence is sent after this short a pause, while Zen keeps listening (R4).
	static let earlyStartPauseSeconds = 0.35
	/// A hands-free turn whose last word says you're mid-thought ("and…", "um…") waits at least this long.
	static let midThoughtPauseSeconds = 2.4
	/// A hands-free turn whose words have no closing ". ? !" (you stopped mid-sentence) waits at least this long.
	static let unfinishedPauseSeconds = 1.8
	/// Parakeet's read of a pause that's slow to come (a busy Neural Engine) is waited for this much past the pause.
	static let pauseReadWaitSeconds = 0.6
	/// A listen whose live words stopped (Apple's speech service quit) waits this long for Parakeet to finish loading,
	/// then says it couldn't hear rather than wait on. Loading takes 2 s once macOS has compiled the model, about a
	/// minute when it compiles it again, and 87–93 s when it did with the disk nearly full (1–2 Dec). Talking again
	/// in the meantime starts a new listen, so a long wait costs nothing.
	static let parakeetLoadWaitSeconds = 150.0
	/// Speech Silero must hear before it may end a turn with no live words to go by (a click or a cough is shorter).
	static let minSpeechSeconds = 0.5
	/// Without Silero (still loading), a hands-free turn ends after the live words or mic level are quiet this long.
	static let levelPauseSeconds = 2.0
	/// Talking over Zen: this much audio from before it stopped is part of what you said.
	static let bargeInPreRollSeconds = 1.0
	/// Checking speech over Zen's voice for Zen's own words: this much audio, from just before the speech began.
	static let cutInCheckMinSeconds = 1.0
	static let cutInCheckMaxSeconds = 3.0
	/// After hearing Zen's own voice, speech over it isn't checked again for this long.
	static let echoQuietSeconds = 1.5
	/// After you cut Zen off, a pause shorter than this doesn't end what you're saying (the setting's, if longer).
	static let cutInPauseSeconds = 1.5
	/// You cut Zen off and no words followed for this long: it carries on where it stopped.
	static let cutInNoWordsSeconds = 3.0
	/// The sentence playing when Zen was cut off counts as heard once this share of it has played.
	static let heardShare = 0.8
	/// After two interruptions with no words in a minute, Zen stops listening while it speaks for this long.
	static let bargeInOffSeconds = 600.0
	/// A short sound over Zen's voice: this much of it is checked for "stop" or "wait".
	static let shortSoundSeconds = 1.2
	/// Lid closed, a Bluetooth headset's mic stays open this long after a request, waiting for the reply to talk over.
	static let headsetMicHoldSeconds = 20.0
	/// Words added within this long of a request that's still running go into it, rather than wait behind it.
	static let steerWindowSeconds = 30.0
	/// For this long after Zen asked something, "okay", "no" or "perfect" on their own answer it rather than end the
	/// conversation (docs/zen/EXIT-PLAN.md).
	static let answerWindowSeconds = 120.0
	/// Batch transcribers have no live text, so this mic level counts as speech.
	static let batchSpeechLevel = 0.12
	/// The speaker's audio engine pauses once it has been silent this long, so an idle Zen holds no output
	/// device open (a reply right after another reuses the running engine).
	static let speakerIdleSeconds = 3.0
	/// Woken for a reply on its way, the output stays up this long waiting for it.
	static let speakerWarmSeconds = 12.0
	/// Zen's voice while you might be talking over it (a share of full volume).
	static let speakerDipVolume: Float = 0.3

	// MARK: Brain

	static let maxBrainRestarts = 5
	/// A brain that ran this long and then stopped isn't in a crash loop.
	static let brainSteadySeconds: TimeInterval = 60
	/// A voice that gives no sound for this long isn't going to: the macOS voice says the rest. A sentence takes
	/// Kokoro well under a second, and a few on a Mac that's very busy.
	static let voiceSilenceSeconds: TimeInterval = 8
	/// How long past its expected end a reply's audio may run before the speaker gives up on it (an output that
	/// vanished mid-sentence never reports the rest as played).
	static let speakerStallGrace: TimeInterval = 4
	/// Other apps stay lowered this long after you've asked something, while Zen works on it: the answer usually comes
	/// sooner, without the music pumping up and back down in between. Longer work lets it back up.
	static let duckWhileWorkingSeconds: TimeInterval = 15
	/// Audio reported as played this much sooner than it could have finished was dropped by a change of output.
	static let speakerDroppedSlack: TimeInterval = 0.5
	/// How many times one reply is played again after its output changed or stalled before it gives up (one switch of
	/// a headset's mode can change the output twice).
	static let speakerMaxReplays = 6
	/// A headset switching modes is briefly gone: the speaker tries this many times, this far apart, to start on it.
	static let speakerRestartTries = 10
	static let speakerRestartSeconds: TimeInterval = 0.3
	/// How long Bluetooth headphones may send silence after their mic opens before Zen calls it silent: they
	/// switch into call mode (the hands-free link) first, which takes a second or two.
	static let bluetoothMicGrace: TimeInterval = 5

	// MARK: Terms

	/// The Terms of Service and Privacy Policy version users agree to in setup. Bump it (to the pages' new
	/// effective date) when a change needs agreeing to again: setup then asks once more before Zen starts.
	static let termsVersion = "2026-11-25"
	static let termsURL = URL(string: "https://pixelzen.app/terms/?ref=pixelzen-app")!
	static let privacyURL = URL(string: "https://pixelzen.app/privacy/?ref=pixelzen-app")!
	static let supportURL = URL(string: "https://pixelzen.app/support/?ref=pixelzen-app")!
	/// The public source repository (AGPL-3.0-only).
	static let sourceRepositoryURL = URL(string: "https://github.com/harshapalegar/pixelzen")!
	/// The exact source this build came from: its version's tag (AGPL section 6 "equivalent access").
	static func sourceURL(version: String) -> URL {
		sourceRepositoryURL.appendingPathComponent("tree").appendingPathComponent("v\(version)")
	}

	// MARK: Updates

	/// The latest release (site/public/update.json, written by release.sh). Copies up to 1.0.8 read latest.json
	/// instead: it stays on the last release signed with the local certificate, the only signer they accept, and
	/// that release moves them onto this feed (docs/zen/UPDATES.md, "Developer ID switch").
	static let updateFeedURL = URL(string: "https://pixelzen.app/update.json")!
	/// The feed copies up to 1.0.8 read. Read instead while update.json isn't published yet (it is from the first
	/// release made with the new release.sh): same shape, and a missing new feed is not a reason to show an error.
	static let legacyUpdateFeedURL = URL(string: "https://pixelzen.app/latest.json")!
	/// The Apple Developer team that signs and notarizes PixelZen (its Developer ID Application certificate).
	/// Updates signed by this team are trusted even by a copy still signed with the local certificate.
	static let developerTeamID = "D77677M767"
	static let updateCheckSeconds: TimeInterval = 6 * 60 * 60
}
