import AVFoundation
import AppKit
import Carbon.HIToolbox
import Network

/// The voice loop: ⌘J -> speech-to-text -> Enter -> brain (Agent SDK) -> text-to-speech -> follow-up.
///
/// The microphone is only open while Zen is listening to you; the rest of the time it's released
/// for other apps. Main thread only.
final class Controller {
	enum ListenMode: Equatable {
		/// ⌘J pressed.
		case manual
		/// Right after a reply, no ⌘J needed.
		case followUp
		/// The dictation key: what you say is pasted where you were when it began (`DictationTarget`), not sent to Zen.
		case dictation(DictationTarget)

		/// What's said goes to Zen (not pasted into an app).
		var isForZen: Bool {
			if case .dictation = self { return false }
			return true
		}
	}

	enum State: Equatable {
		case starting
		case idle
		case listening(ListenMode)
		case thinking
		/// Reading a reply aloud; `then` is what to listen for afterwards.
		case speaking(then: ListenMode?)
	}

	/// What the brain is doing with the last request.
	private enum BrainTask {
		case idle
		case working
		/// Interrupted by the user: the result still on its way is dropped.
		case cancelled
	}

	/// One utterance being captured. Callbacks from an older one are ignored by identity.
	private final class Listening {
		var mode: ListenMode
		let session: SpeechToTextSession
		/// When the audio it hears begins: now, or a moment ago when you talked over Zen (that audio is kept).
		let startedAt: Date
		var lastChangeAt = Date()
		/// When it moved off a mic that sent only silence: the next one's silence is judged from here (capture
		/// reopens a moment later, on its own queue).
		var micSwitchedAt = Date.distantPast
		var segments: [String] = []
		var interim = ""
		/// Batch transcribers give no live text, so speech is detected from the mic level.
		var hasHeardSpeech = false
		var isFinishing = false
		var isHandsFreeTalk = false
		/// Started by holding the talk key (push-to-talk) and not locked hands-free.
		var isHeldTalkKey = false
		/// Hands-free voice turn (follow-up, wake word, barge-in, or talk without holding ⌥).
		var isHandsFree: Bool { mode == .followUp || !isHeldTalkKey }
		/// Shown on screen and ducking other apps. A dictation waits a moment first, since a quick
		/// fn shortcut (fn-Delete) is dropped and shouldn't flash the bar or dip the music.
		var isRevealed = true
		var tick: Timer?
		/// For the turn's timing: when you stopped talking, and when Zen decided the turn was over.
		var spokeAt: Date?
		var endedAt: Date?
		/// Begun by "Hey Zen": what's heard starts with the phrase, which isn't part of the request.
		var isWake = false
		/// "Hey Zen" and a pause: waiting for the request, as long as a follow-up waits.
		var isAwaitingRequest = false
		/// Begun by "Hey Zen" found inside talk going on: what's heard may start with the end of the word before it.
		var isInTalk = false
		/// Zen's own chime is playing into the mic: the level isn't you talking until then.
		var ignoresLevelUntil = Date.distantPast
		/// Begun by talking over Zen.
		var isBargeIn = false
		/// Talking over Zen: what Zen had said by then. Its own voice in the mic comes off the front of what you said.
		var echoOf: String?
		/// Parakeet's words at the latest pause, for the speech that ended at `lastSpeech` (docs/zen/CUT-OFF-PLAN.md).
		var pauseRead: (lastSpeech: Date, text: String)?
		var isReadingPause = false
		/// Dev-only (ZenDevHooks, Scripts/route-test.sh): words to take as heard, for a listen on a real mic.
		var injected: String?
		/// Dev-only (ZenDevHooks, Scripts/hear-test.sh): heard from a file, not the mic; what it heard goes no further.
		var isTest = false
		/// When its audio stopped coming (the turn was judged over).
		var micEndedAt: Date?
		/// The mic's last seconds at `micEndedAt`, for a session that doesn't keep its audio (not Parakeet's).
		var micAudio: Data?
		/// The last thing logged about the Mac's own sound in it, so a pause read doesn't log the same again.
		var macNote: String?
		/// The card it can answer: the one up when it began.
		var answers: String?
		/// When its words were there.
		var readAt: Date?
		/// What was in front as it began (FOUNDATION-PLAN §10), read off the main thread: it goes with what was said.
		var context: ContextPack?
		/// Held with ⌥⌘ and the ring came up (SHOW-ME-PLAN §9): what the pointer was on, and the lines it makes for
		/// the request once the words are read.
		var isShowing = false
		/// Held with ⌥⌘ at all (revealed or not): it goes only when let go, never early at a pause.
		var isShowIntent = false
		var showTrail: PointerTrail?
		var shownNote: String?
		/// Show Zen crop entries captured for the thread's sent ledger.
		var shownSent: [SentItem] = []
		/// The document in front, read on the Mac when what was said is about it (SHOW-ME-PLAN §10), the island's
		/// line for it, and its sent-ledger item.
		var documentNote: (note: String, line: String, sent: SentItem?)?

		init(mode: ListenMode, session: SpeechToTextSession, startedAt: Date = Date()) {
			self.mode = mode
			self.session = session
			self.startedAt = startedAt
		}

		var rawText: String {
			(segments + [interim]).joined(separator: " ")
				.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
				.trimmingCharacters(in: .whitespacesAndNewlines)
		}

		var previewText: String {
			if case .dictation(let target) = mode {
				guard !target.isSecure else { return "" }
			}
			return rawText
		}

		/// What was heard without "Hey Zen". A listen begun by the phrase starts with it, maybe spelled a little
		/// differently. One that waits for the request after it starts after it, so only the phrase said again
		/// ("Hey Zen, open Notes") comes off: "Okay, open Safari" is the request as it is.
		func wakeText(_ text: String) -> String {
			guard isWake else { return text }
			if isAwaitingRequest { return WakePhrase.match(text: text, isRelaxed: false) ?? text }
			return isInTalk ? WakePhrase.strip(afterTalk: text) : WakePhrase.strip(text: text)
		}

		/// What was heard, without "Hey Zen" and without Zen's own voice from before you cut in.
		func heard(_ text: String) -> String {
			let own = wakeText(text)
			guard let echoOf, !own.isEmpty else { return own }
			return BargeIn.strippingEcho(from: own, zenSaid: echoOf)
		}

		/// The utterance, or "" if it has no actual words. Without "Hey Zen" when it began the listen, and without Zen's
		/// own voice when you talked over it.
		var commandText: String {
			if let injected { return injected }
			let raw = heard(rawText)
			let words = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
			return words.isEmpty ? "" : raw
		}
	}

	/// One reply being spoken. Callbacks from an older one are ignored by identity.
	private final class Speech {
		/// The request it answers, for the turn's timing (nil: not a reply to a request). One sent while the reply is
		/// still being written can be taken into it.
		var seq: Int?
		init(seq: Int?) { self.seq = seq }
	}

	var config: Config
	let audio = AudioCapture()
	let brain: BrainBridge
	let speaker = Speaker()
	let hud = HUD()
	let computer = ComputerControl()
	let ducker = AudioDucker()
	/// The glow around the screen while Zen operates it.
	let screenGlow = ScreenGlow()
	private let takeoverGuard = TakeoverGuard()
	let dictationKeys: DictationKeyMonitor
	/// Show Zen (⌥⌘, SHOW-ME-PLAN §9): the ring at the pointer and the pointer's trail. Made on the main thread in `start()`.
	private var showZen: ShowZen?
	/// The ⌥⌃ brush and the canvas it draws on (docs/zen/SKETCH-PLAN.md §2).
	private var brush: BrushSession?
	private var canvas: ScreenCanvas?
	/// Steady amber outline around the control or click point a confirm card waits on (H2).
	private var confirmRing: ConfirmRing?
	/// Active drawings on `ScreenCanvas`, for the `canvasFrames` dev hook.
	var canvasShown: [String: CGRect] { MainActor.assumeIsolated { canvas?.shown ?? [:] } }
	/// What goes with the request being sent besides the screen: what was shown with ⌥⌘ and the document in front,
	/// the island's line for the document, their sent-ledger items, and when they were made.
	private var requestNotes: (notes: [String], line: String?, sent: [SentItem], at: Date)?
	let dictations = DictationHistory()

	/// Fired on every state or activity change (menu bar icon + menu).
	var onStateChange: (() -> Void)?
	var onBrainState: ((BrainState) -> Void)?
	var onMCPStatus: ((MCPStatusReport) -> Void)?
	var onSkills: (([BrainBridge.Skill]) -> Void)?
	/// An MCP sign-in started (`isWaiting`) or ended, for Settings.
	var onMCPSignIn: ((_ name: String, _ isWaiting: Bool) -> Void)?

	private(set) var state = State.starting {
		didSet {
			if state != oldValue { Log.info(message: "state: \(oldValue) -> \(state)") }
			// Back at rest after listening or speaking: a "Hey Zen" check still running was for what came before.
			switch (oldValue, state) {
			case (.idle, .thinking), (.thinking, .idle): break
			default: if state != oldValue { wakeSpotter.reset() }
			}
			updateEscKey()
			updateEnterKeys()
			updateMic()
			updateDucking()
			onStateChange?()
			if state == .idle || state == .thinking, !deferredBackground.isEmpty || !offlineQueue.isEmpty {
				DispatchQueue.main.async { [weak self] in
					self?.sendQueued()
					self?.showDeferredBackground()
				}
			}
		}
	}

	/// Something Zen brings back once you're free: a reply or a task's result.
	private enum BackgroundEvent {
		case result(prompt: String, text: String, isError: Bool, seq: Int?)
		/// A task finished (board 07 · Task done): a card that waits until you look, read aloud too.
		/// `isPaused`: it isn't done, you took the mouse back from it, and its words say what's left.
		case taskDone(name: String, text: String, isError: Bool, job: String, isPaused: Bool = false)
		/// Something that went wrong out of sight.
		case trouble(title: String, detail: String)
		/// A failure that explains itself, with its fix (FOUNDATION-PLAN §8); `seq`: the request it stopped, if any.
		case problem(Problem, seq: Int?)
		/// Tasks the brain found cut off as it started: said once, with Continue.
		case tasksCutOff([CutOffTask])
		/// A task waits for you (FOUNDATION-PLAN §6): said once, shown again after 15, 30 and 45 minutes.
		case yourTurn(YourTurnCard)
	}
	/// A task the brain found cut off as it started, how far it had got, and the engine it ran on.
	private struct CutOffTask {
		let job: String
		let name: String
		let step: Int
		let engine: String
	}
	/// The engine each task runs on, as the brain last said: only that one can carry it on.
	private var taskEngines: [String: String] = [:]
	/// Tasks the brain has found cut off since it started, told of together once it's ready.
	private var cutOffAtStart: [CutOffTask] = []
	/// Tasks that were running when the brain stopped by itself. The new one brings back the ones it had saved, cut
	/// off; any it doesn't never began.
	private var lostInRestart: [(job: String, name: String)] = []
	/// "Show steps" on a Task done card: opens the task in the expanded island.
	var onShowTask: ((String) -> Void)?
	private(set) var lastReply = "" {
		didSet { lastReplyAt = Date() }
	}
	private var lastReplyAt = Date.distantPast
	/// The last reply as Claude wrote it (with its paragraphs and lists), for the voice bar.
	private var lastReplyText = ""
	/// Files dropped on the voice bar, sent with the next request.
	private var pendingFiles: [URL] = []
	/// The latest request to the thread, and what the reply on screen (or being said) answers.
	private var lastPrompt = ""
	private var replyPrompt = ""
	/// What the thread is on.
	var workingPrompt: String { sent[requestSeq]?.shown ?? lastPrompt }
	/// What the brain is doing right now (latest tool), for the menu.
	private(set) var activity = ""
	/// Tasks the thread started that are still running, oldest first. They never hold the mic.
	private(set) var tasks: [(job: String, name: String)] = []
	/// The ones you took the mouse back from, by id: nothing of theirs is under way until you say so.
	private var pausedTasks: [String: String] = [:]

	/// What the thread is doing with your latest request.
	private var brainTask = BrainTask.idle {
		didSet { if brainTask != .working { MainActor.assumeIsolated { IslandState.shared.rested() } } }
	}
	/// You asked Zen to stay with you on this request ("in the foreground"): its work shows in the voice
	/// bar. Otherwise Zen works out of sight and comes back when it's done or has a question.
	private var isThreadShown = false
	/// Numbers each request sent to the brain; an `idle` for an older one is stale.
	private var requestSeq = 0
	/// Background results and questions that arrived mid-conversation, shown once Zen is free.
	private var deferredBackground: [BackgroundEvent] = []
	private var listening: Listening?
	/// Said, and not acted on yet: being checked against the Mac's own sound (`withoutTheMac`), or still being read while
	/// you say the next thing.
	private var unread = UnreadSpeech<Listening>()
	/// Done, but you were still talking as you let go: the mic's last moment is on its way (`LastWord`).
	private var tailing: Listening?
	/// You're talking right now (not just being transcribed): nothing else that happens ends the listen.
	private var isHearingYou: Bool { listening.map { !$0.isFinishing } ?? false }
	/// The current listening session was started by holding the talk key (push-to-talk): letting go sends it.
	private var isPushToTalk = false {
		didSet { hud.model.isHoldingTalkKey = isPushToTalk }
	}
	private var speech: Speech?
	private var hasStarted = false
	/// Settings is playing a voice sample: other apps go quiet for it as for a reply.
	private var isPlayingSample = false
	private var confirmations: [(id: String, question: String, detail: String, target: ConfirmTarget?, job: String?)] =
		[]
	private var spokenConfirmationID: String?
	/// An open walkthrough nobody moves: paused, it leaves the resting notch, and after an hour it ends.
	private var walkthroughQuiet: DispatchWorkItem?
	private var walkthroughEnd: DispatchWorkItem?
	/// Tasks waiting for you to do something only you can (FOUNDATION-PLAN §6), by job: each one's latest card.
	private var yourTurns: [String: YourTurnCard] = [:]
	private var escKey: HotKey?
	/// Return and keypad Enter, captured only while Zen listens (they send what you said) and while they answer a card.
	private var enterKeys: [HotKey] = []
	private var areEnterKeysWanted = false
	private var returnKey = ReturnKey()
	/// While a card is up, or Zen listens by itself after a reply: what you do elsewhere gives Return back to you.
	private var handsTimer: Timer?

	// Audio fan-out, guarded by audioQueue: a short ring buffer (audio from before speech-to-text
	// connects) and the session currently receiving audio.
	/// Ahead of background work: echo cancelling runs here while Zen listens, and on the efficiency cores a hop took
	/// three times as long.
	private let audioQueue = DispatchQueue(label: "zen.audio", qos: .userInitiated)
	/// The Mac's own sound taken out of the mic while Zen listens. On `audioQueue` only.
	private lazy var liveEcho = LiveEcho(speaker: ducker.speaker)
	/// Silero on the live mic: ends hands-free turns when you stop, and hears you talk over Zen.
	private let voice = VoiceActivity()
	/// Where each request's time went (`TurnTiming`), by request number, until its first sound is logged.
	private var timings: [Int: TurnTiming] = [:]
	/// The utterance just transcribed: when you stopped, when Zen ended the turn, when the text was ready, and what was
	/// on screen as you spoke.
	private var utteranceMarks: (spoke: Date?, ended: Date?, transcribed: Date, mode: String, context: ContextPack?)?
	/// The reply being spoken while it's still written (request `seq`).
	private var streamingReply: (seq: Int, feed: SpeechFeed)?
	/// The reply streaming visually into the notch in Silent mode or on a muted Mac (T1).
	private var streamingVisualReply = VisualReplyStream()
	/// Listening while Zen speaks, so you can talk over it (headphones, Settings → Interrupt by voice).
	private var isBargeInArmed = false
	/// A Bluetooth headset's mic: it stays open from your request to Zen's reply (until then at most), so the headset
	/// doesn't switch out of call mode and back twice a turn, and you can talk over the reply.
	private var headsetMicHeldUntil: Date?
	/// A Bluetooth headset's mic open as Zen starts to speak stays open until it's done, listening for you or not.
	/// Letting go switches the headset out of call mode mid-reply: the output changes under Zen's voice, which cut the
	/// reply short, and a follow-up switched it straight back (docs/zen/CUT-OFF-PLAN.md, round 2).
	private var isHeadsetMicKept = false
	/// Zen's voice stepped back at this moment: you might be talking.
	private var dippedAt: Date?
	private var isCheckingShortSound = false
	/// Speech over Zen's voice is being read for Zen's own words, and when such a check last found them.
	private var isCheckingCutIn = false
	private var echoQuietUntil = Date.distantPast
	/// Which replies are still wanted, and which are said as they're written.
	private var replies = ReplyVoice()
	/// The reply you cut off: what you'd heard, sent with what you say next so Zen answers again with your change.
	private var interruptedReply: Speaker.Progress?
	/// It was cut off by voice (not a key): if nothing follows, the mic may have heard Zen itself.
	private var isCutOffByVoice = false
	/// What a reply stopped with "wait" had left to say, for "go on".
	private var pausedReply: String?
	/// Cut-ins that weren't you (Zen's own voice, a sound, nothing said after): a second in a minute turns listening
	/// while Zen speaks off for a while.
	private var falseCutIns: [Date] = []
	private var bargeInOffUntil = Date.distantPast
	/// A request sent early, at the first short pause after a finished-sounding sentence, while Zen keeps listening.
	/// It's kept if the final transcript has the same words, and dropped if you kept talking.
	private struct EarlyStart {
		let seq: Int
		let text: String
		let request: String
		let isShown: Bool
		/// You also said you're done ("…, that's all"): no follow-up window after the reply.
		let endsConversation: Bool
		let sentAt: Date
	}
	private var earlyStart: EarlyStart?
	/// A request as it was sent: what's shown for it, and what it takes to send it again.
	private struct SentRequest {
		let shown: String
		let text: String
		let files: [URL]
		var notes: RequestNotes?
		var walkthrough: WalkthroughEvent?
	}
	/// The recent requests, by number: what their replies answer.
	private var sent: [Int: SentRequest] = [:]
	/// You just said stop: a task's result that waited for you is shown, not read out.
	private var hushedUntil = Date.distantPast
	/// When the latest request went out: words added soon after steer it rather than queue behind it.
	private var lastSentAt = Date.distantPast
	/// You said you're done with this request ("thanks, you can go" while it ran, or "…, that's all"): its reply
	/// doesn't open a follow-up window.
	private var leaveAfterSeq: Int?
	/// Rotates what Zen says to "thanks" and "bye".
	private var closerCount = 0
	private var ring = Data()
	private let ringCapacity = Int(Constants.micRingBufferSeconds) * Constants.micBytesPerSecond
	private var audioTarget: SpeechToTextSession?

	// "Hey Zen" (docs/zen/WAKE-PLAN.md)
	private(set) var wakeStatus = WakeStatus.off
	/// Settings and the menu show what "Hey Zen" is doing.
	var onWakeStatus: ((WakeStatus) -> Void)?
	private var wakeSpotter = WakeSpotter()
	private let wakeEnvironment = WakeEnvironment()
	private var wakeMic = WakeMic.Choice.none
	/// The mic failed while waiting for "Hey Zen": left alone until then, rather than reopened every few seconds.
	private var wakeMicTroubleUntil = Date.distantPast
	/// That trouble is the chosen mic sending only silence (it says so, not that the mic stopped).
	private var isWakeMicSilent = false
	/// Mics that sent only digital silence (FOUNDATION-PLAN §9): talking and "Hey Zen" use another meanwhile.
	private var deadMics = DeadMics()
	/// Checks that didn't hear "Hey Zen", counted for the log (what was said is never logged).
	private var wakeMisses = (count: 0, milliseconds: 0)
	/// `Constants.wakeDebugDefaultsKey`: the readings of the sound going on now, while waiting for "Hey Zen".
	private let isWakeDebug = UserDefaults.standard.bool(forKey: Constants.wakeDebugDefaultsKey)
	private var wakeDebugSound = (readings: [String](), peak: Float(0))

	init(config: Config, dictationKeys: DictationKeyMonitor = DictationKeyMonitor()) {
		self.dictationKeys = dictationKeys
		self.config = config
		ZenPointer.shared.pace = config.pointerPace
		brain = BrainBridge(config: config)
		hud.model.inputLevel = { [weak self] in self?.audio.level ?? 0 }
		hud.model.outputLevel = { [weak self] in self?.speaker.level ?? 0 }
		hud.model.isSilent = config.isSilentMode
		hud.model.prefersCompact = config.islandSize == .compact
		applyDucking(config: config)
		ducker.capturingDevice = { [weak self] in self?.audio.device }
		ducker.micLiveSince = { [weak self] in
			guard let audio = self?.audio, audio.isRunning, audio.signal == .live else { return nil }
			return audio.lastStartedAt
		}
		ducker.onNeedsPermission = { [weak self] status in self?.askForSystemAudio(status: status) }
		QuickCommand.heldPlayers = { [weak self] media in
			DispatchQueue.main.sync { self?.ducker.take(media) ?? false }
		}
		audio.preferredInput = config.microphone
		audio.onFailure = { [weak self] failure in self?.microphoneFailed(failure) }
		// Esc is captured while the bar is up, so a second Esc can close a reply.
		hud.model.onVisibilityChange = { [weak self] _ in self?.updateEscKey() }
		hud.model.onClose = { [weak self] in self?.closeFromHUD() }
		hud.model.onDrop = { [weak self] urls in self?.attach(files: urls) }
		// The voice bar would cover what's under it, and invite clicks on itself.
		computer.onCapturing = { [weak self] isCapturing in
			self?.hud.setHiddenFromCapture(isHidden: isCapturing)
			self?.onCaptureChange?(isCapturing)
		}
		computer.onSendingKeys = { isSending in HotKey.setAllSuspended(isSuspended: isSending) }
		computer.onActing = { [weak self] display, owner in self?.usingScreen(display: display, owner: owner) }
		computer.pointerPace = { [weak self] in self?.config.pointerPace ?? .normal }
		syncHapticsConfig()
	}

	// MARK: Startup

	func start() {
		guard !hasStarted else { return }
		hasStarted = true
		hud.model.engineColor = config.engine.color
		audio.onPCM16k = { [weak self] data, endHost in self?.receive(pcm: data, endHost: endHost) }
		voice.onReading = { [weak self] _ in self?.voiceReading() }
		screenGlow.isWorking = { [weak self] in self?.brainTask == .working }
		wireTakeover()
		brain.onEvent = { [weak self] event in self?.handleBrain(event: event) }
		dictationKeys.onEvent = { [weak self] event in self?.handleDictation(event: event) }
		dictationKeys.onShowReveal = { [weak self] in self?.revealShow() }
		dictationKeys.onShowDiscard = { reason in Log.info(message: ShowLog.cancelled(reason)) }
		MainActor.assumeIsolated {
			// A plain ring around what you show, never flames (the user turned the flames down, 6 Dec 2026), and no
			// sounds of its own: the request's own chime says it was sent.
			let ring = ShowFlames()
			ring.isFlamesEnabled = { false }
			ring.isSoundAllowed = { false }
			showZen = ShowZen(flames: ring)
			let canvas = ScreenCanvas()
			self.canvas = canvas
			confirmRing = ConfirmRing(surface: canvas)
			brush = BrushSession(
				canvas: canvas, settings: { [weak self] in self?.config.dictation.brush ?? BrushSettings() },
				ribbon: BrushRibbon.ribbon, recognise: BrushSession.liveSnap, control: BrushSession.liveControl(at:))
			let sketches = SketchSession.shared
			sketches.canvas = canvas
			sketches.isSilent = { [weak self] in
				guard let self else { return false }
				return self.config.isSilentMode || SoundOutput.isMuted
			}
			sketches.onShowingChanged = { [weak self] in self?.updateEscKey() }
			IslandState.shared.onStopScreenWork = { [weak self] in self?.stopScreenWork() }
		}
		hud.model.onFinishDictation = { [weak self] in self?.finishLockedDictation() }
		startWalkthroughs()
		dictations.load()
		applyDictation(settings: config.dictation)
		NeverLookAt.added = Set(config.trust.neverLookAt)
		// Show me (docs/zen/SHOW-ME-PLAN.md §2): point_at says its step here and holds Esc while a ring is up (the ring and
		// Zen's flight, GuideStage, are set up with the desktop Zen in app-delegate.swift).
		MainActor.assumeIsolated {
			let points = PointSession.shared
			points.onShowingChanged = { [weak self] in
				self?.updateEscKey()
				if points.isShowing { FirstRunSession.report(.pointed) }  // the first run's "watch Zen point" step
			}
			points.onSay = { [weak self] text in self?.speak(text: text, then: nil) }
		}
		endQuietOnTime()  // "be quiet for an hour" said before a relaunch: over now, or later

		// The brain doesn't need the mic: start it now rather than after a permission prompt is answered.
		brain.start()
		// Fetch and load the on-device speech model in the background, so it's ready by the first request.
		if config.speechToText.provider != .apple {
			Task.detached(priority: .utility) { try? await ParakeetEngine.shared.prepare() }
		}
		AppIndex.prepare()  // "open Notes" finds it at once
		// Silero (a few MB): ends hands-free turns when you stop talking, and hears you talk over Zen.
		Task.detached(priority: .utility) { try? await SileroEngine.shared.prepare() }
		// LocalVQE (about 20 MB): takes the Mac's own sound (a video, a song) out of the mic while Zen listens.
		EchoModel.prepare()
		// Same for Zen's voice (Kokoro); the macOS voice speaks until it's ready. One sentence is said silently once
		// it's loaded: the first one after loading took 2 s, every later one a tenth of that.
		if TextToSpeechProviders.chosen(config: config).id == .kokoro {
			let voice = config.textToSpeech.kokoro.voice
			let speed = Float(VoiceSpeed.clamped(config.textToSpeech.speed))
			Task.detached(priority: .utility) {
				_ = try? await KokoroEngine.shared.synthesize(text: "Ready when you are.", voice: voice, speed: speed)
				await KokoroEngine.shared.prepareCommonLines(voice: voice, speed: speed)
			}
		}
		goIdle()
		Log.info(message: "zen: ready")
		updateWake()
		AVCaptureDevice.requestAccess(for: .audio) { isGranted in
			DispatchQueue.main.async {
				if isGranted {
					self.updateMic()
					self.updateWake()
				} else {
					self.hud.error(
						title: "Zen needs microphone access",
						action: HUDAction(title: "Open Settings") { MacPermission.microphone.openSettings() },
						hideAfter: 12)
				}
			}
		}
	}

	// MARK: Public actions (menu / hotkeys / settings)

	/// Asks the app to change engines (it saves the choice, which restarts the brain).
	var onSwitchEngine: ((EngineID) -> Void)?
	var onSetPet: ((Bool) -> Void)?
	/// A setting Zen changes itself ("talk slower", quiet time over): set through Settings, so the window, config.json
	/// and this controller (`reloadConfig`) all have it.
	var onChangeConfig: ((Config) -> Void)?
	var onCaptureChange: ((Bool) -> Void)?
	private var lastPetUpdate = Date.distantPast
	/// Said along with "ask ChatGPT…", or handed on by an engine that couldn't do it: sent, with its files, once the
	/// brain is back on the new engine.
	private var requestAfterRestart: SentRequest?

	/// `request` goes to the new engine with the files it was sent with; one just said takes those that wait for it.
	private func switchEngine(to engine: EngineID, then request: SentRequest?) {
		guard engine != config.engine else {
			if let request {
				sendToThread(text: request.text, isShown: true, queuedFiles: request.files, notes: request.notes)
			} else {
				goIdle()
			}
			return
		}
		requestAfterRestart = request
		goIdle()
		hud.notice(
			title: "Switching to \(engine.title)", detail: request == nil ? "" : "Then I'll ask",
			icon: "arrow.triangle.2.circlepath", hideAfter: 1.6)
		onSwitchEngine?(engine)
	}

	/// Typed in the expanded island (or anywhere text is sent to Zen): handled like something you said.
	func send(typed text: String) {
		spokenConfirmationID = nil
		let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty, !refuseIfPaused() else { return }
		stopSpeaking()
		if case .listening = state {
			// You cut Zen off, then typed instead: it's still what you say to that.
			let cut = interruptedReply
			abortListening()
			interruptedReply = cut
			if cut != nil { pausedReply = nil }
		}
		handleUtterance(text: trimmed, mode: .manual)
	}

	/// "Pause Zen for 1 hour" (board 07 · Paused): fn is ignored and the mic stays fully off until then.
	private(set) var pausedUntil: Date?
	var onPauseChange: (() -> Void)?

	var isPaused: Bool {
		if isLicenseLocked { return true }
		guard let pausedUntil else { return false }
		return pausedUntil > Date()
	}

	/// No valid license: the talk key is ignored and the mic stays off until a key is activated again.
	private(set) var isLicenseLocked = false

	/// `isQuiet`: launch on a Mac with no license, where nothing is running yet (no "Stopped" notice).
	func lockForLicense(isQuiet: Bool = false) {
		if !isQuiet { stopEverything() }
		isLicenseLocked = true
		onPauseChange?()
		updateWake()
	}

	func unlockForLicense() {
		isLicenseLocked = false
		endPressWithoutPlan()
		onPauseChange?()
		updateWake()
	}

	func pause(minutes: Double) {
		stopEverything()
		let until = Date().addingTimeInterval(minutes * 60)
		Log.info(message: "pause: \(String(format: "%g", minutes)) min")
		pausedUntil = until
		MainActor.assumeIsolated { IslandState.shared.pausedUntil = until }
		hud.notice(
			title: "PAUSED · \(Int(minutes)) MIN",
			detail: "\(config.dictation.talkLabel) is ignored and the mic is fully off",
			icon: "pause")
		updateWake()
		onPauseChange?()
		// By the clock, asleep or not. Only its own pause: an earlier, shorter one mustn't end it (and open the mic).
		DispatchQueue.main.asyncAfter(wallDeadline: .now() + minutes * 60) { [weak self] in
			guard let self, self.pausedUntil == until else { return }
			self.resume()
		}
	}

	func resume() {
		guard pausedUntil != nil else { return }
		Log.info(message: "pause: over")
		pausedUntil = nil
		MainActor.assumeIsolated { IslandState.shared.pausedUntil = nil }
		if !isLicenseLocked {
			hud.notice(title: "Zen is back", detail: "Hold \(config.dictation.talkLabel) to talk", icon: "play")
		}
		onPauseChange?()
		updateWake()
	}

	/// While paused, a talk attempt just says so (and how long is left).
	private func refuseIfPaused() -> Bool {
		if refuseIfLicenseLocked() { return true }
		guard isPaused, let pausedUntil else { return false }
		let minutes = MenuRest.minutesLeft(until: pausedUntil)
		hud.notice(title: "PAUSED · \(minutes) MIN", detail: "Resume from the menu", icon: "pause", hideAfter: 1.4)
		return true
	}

	/// Not signed in: the sign-in prompt instead. Typing to a running task isn't the mic, so a pause alone doesn't stop
	/// it; this does.
	private func refuseIfLicenseLocked() -> Bool {
		guard isLicenseLocked else { return false }
		showSignInPrompt()
		return true
	}

	/// The prompt's button: the app delegate opens the sign-in window.
	var onSignIn: (() -> Void)?
	/// Which prompt fits (signed out, or turned off here). Tests replace it.
	var signInNudge: () -> SignInNudge = { MainActor.assumeIsolated { LicenseManager.shared.nudge } }

	/// Zen signed out, asked to do something (the talk key, dictation, a shortcut, a typed request): a card out of the
	/// notch saying PixelZen is free once you sign in, with a Sign in button and Not now. Gone by itself after a while,
	/// or with Esc.
	func showSignInPrompt() {
		let nudge = signInNudge()
		Log.info(message: "license: sign-in prompt (\(nudge))")
		hud.moment(
			Self.signInMoment(
				nudge,
				signIn: { [weak self] in
					self?.hud.hide()
					self?.onSignIn?()
				},
				dismiss: { [weak self] in self?.hud.hide() }),
			hideAfter: Self.signInPromptSeconds)
	}

	/// The card itself (HUD previews render it too): sky blue with Zen awake.
	static func signInMoment(
		_ nudge: SignInNudge, signIn: @escaping () -> Void, dismiss: @escaping () -> Void
	) -> HUDMoment {
		HUDMoment(
			label: nudge.label, labelColor: ZenColor.dial, dot: ZenColor.sky, trailing: "", text: nudge.headline,
			detail: nudge.detail, primary: HUDAction(title: nudge.button, perform: signIn),
			secondary: HUDAction(title: "Not now", perform: dismiss), key: signInPromptKey)
	}

	static let signInPromptKey = "sign-in"
	/// Long enough to read both lines and reach for the button.
	static let signInPromptSeconds: TimeInterval = 10

	/// A press of the talk, dictation, show or brush keys with no plan. The prompt comes once it's a real press: held
	/// and let go, double-tapped (hands-free), or the brush held long enough to show. A quick single tap, or the key
	/// used in a chord (⌥← moves by a word, ⌥-click), shows nothing.
	private var pressWithoutPlan: Date?

	private func handleKeyWithoutPlan(event: DictationKeyRouter.Event) {
		switch event {
		case .start:
			pressWithoutPlan = Date()
			dictationKeys.onOtherInput = { [weak self] in self?.endPressWithoutPlan() }
		case .finish, .lock, .brush(.reveal):
			guard pressWithoutPlan != nil else { return }
			endPressWithoutPlan()
			dictationKeys.reset()  // a double-tap left it hands-free, the brush shown: neither is happening
			showSignInPrompt()
		case .discard, .cancelShow, .brush(.cancel), .brush(.end):
			endPressWithoutPlan()
		case .upgradeToDictate, .upgradeToShow, .upgradeToBrush, .brush(.lock):
			break  // still the same press, as another gesture
		}
	}

	private func endPressWithoutPlan() {
		pressWithoutPlan = nil
		dictationKeys.onOtherInput = nil
	}

	/// Launched with no plan on a Mac that's set up: nothing runs (no mic, no brain), but the talk and dictation keys are
	/// watched, so pressing them shows the sign-in prompt rather than nothing. `start()` takes over once a plan is
	/// active.
	/// What the key monitor would send (tests drive the key path with it).
	func keyEvent(_ event: DictationKeyRouter.Event) { handleDictation(event: event) }

	func watchKeysWhileLocked() {
		guard !hasStarted else { return }
		dictationKeys.onEvent = { [weak self] event in self?.handleDictation(event: event) }
		applyDictation(settings: config.dictation)
	}

	/// ⌘J: start talking. Interrupts speech. It never sends: Enter does (see `enterPressed`).
	func talkNow() {
		if refuseIfPaused() { return }
		switch state {
		case .listening(.dictation):
			abortListening()  // talk to Zen instead
			beginListening(mode: .manual)
		case .listening:
			break  // already listening; Enter sends, Esc cancels
		case .speaking:
			cutOff()
			beginListening(mode: .manual)
		case .starting, .idle, .thinking:
			stopSpeaking()
			beginListening(mode: .manual)
		}
	}

	/// How often Zen was stopped: what it does on its own ("louder", small talk) and gets done after a stop says nothing.
	private var stopCount = 0

	/// `keepsListening`: you said "stop", and are already saying the next thing.
	func stopEverything(keepsListening: Bool = false) {
		stopCount += 1
		for card in confirmations { brain.confirm(id: card.id, allowed: false) }
		if !confirmations.isEmpty {
			confirmations.removeAll()
			showConfirmation()
		}
		if !keepsListening {
			pendingFiles = []
			hud.model.attachments = []
		}
		interruptedReply = nil
		pausedReply = nil
		headsetMicHeldUntil = nil
		screenGlow.stop()
		endScreenWork()
		computer.cancel()
		ZenPointer.shared.end()
		stopSpeaking()
		// Nothing you said before this goes out after it: what's still being read, what waits for the internet or for
		// the other engine. A reply that came while you were talking isn't said either (it's in the conversation).
		takeBackUnread { _ in true }
		requestAfterRestart = nil
		let queued = offlineQueue.count
		offlineQueue = []
		hushedUntil = Date().addingTimeInterval(3)
		deferredBackground.removeAll { event in
			if case .result = event { return true }
			return false
		}
		if listening != nil, !keepsListening { abortListening() }
		dropEarlyStart()
		// Whatever is already on its way for any of it isn't said as the answer to what you ask next.
		replies.stopped(upTo: requestSeq)
		streamingVisualReply.clear(upTo: requestSeq)
		if brainTask == .working { brainTask = .cancelled }
		brain.interrupt()  // also a turn Claude began by itself: a command it ran in the background ended
		if keepsListening { return }  // the bar stays with what you're saying
		hud.notice(
			title: "Stopped",
			detail: queued == 0
				? "" : queued == 1 ? "The request waiting for the internet too" : "\(queued) waiting requests too",
			icon: "stop.fill", hideAfter: queued == 0 ? 1.0 : 2.2)
		goIdle(lingerSeconds: queued == 0 ? 1.0 : 2.2)
	}

	/// One line for logs and scripted tests.
	var debugDescription: String {
		"state=\(state) task=\(brainTask) shown=\(isThreadShown) tasks=\(tasks.count) deferred=\(deferredBackground.count) listening=\(listening != nil) speech=\(speech != nil) mic=\(audio.isRunning) paused=\(isPaused) bar=\(hud.model.isVisible ? "\(hud.model.phase) \"\(hud.model.status)\"" : "hidden")"
	}

	/// The request on screen can be moved out of sight.
	var canSendToBackground: Bool { brainTask == .working && isThreadShown }

	/// The thread is working on a request out of sight.
	var isWorkingInBackground: Bool { brainTask == .working && !isThreadShown }

	/// "Send it to the background": Zen keeps working on it, out of sight, and you're free right away.
	/// The Mac is going to sleep. An open mic and a playing voice don't survive it: Zen woke up still "listening"
	/// to a mic that was gone. Drop them now (a reply stays on screen); work in progress carries on after waking.
	func prepareForSleep() {
		if case .listening = state {
			Log.info(message: "sleep: stopped listening")
			abortListening()
			goIdle()
		}
		stopSpeaking()
		// The voice was stopped but the state stayed "speaking": awake again, Zen kept other apps turned down and no
		// longer heard "Hey Zen".
		if case .speaking = state {
			Log.info(message: "sleep: stopped speaking")
			let linger = readingSeconds(text: lastReply)
			hud.replied(reply: lastReplyText, prompt: replyPrompt, hideAfter: linger)
			goIdle(lingerSeconds: linger)
		}
	}

	func sendToBackground() {
		guard canSendToBackground else {
			hud.notice(title: "Nothing to send to the background", icon: "tray", hideAfter: 1.8)
			goIdle(lingerSeconds: 1.8)
			return
		}
		isThreadShown = false
		hud.notice(
			title: "Working on it in the background", detail: workingPrompt, icon: "tray.and.arrow.down", hideAfter: 2.2
		)
		goIdle(lingerSeconds: 2.2)
		onStateChange?()
	}

	/// A paused task goes on, or was stopped: what was going to be said of it ("… is paused") isn't news any more.
	private func dropPausedCard(job: String) {
		deferredBackground.removeAll { event in
			if case .taskDone(_, _, _, let paused, true) = event { return paused == job }
			return false
		}
		if hud.model.phase == .moment, hud.model.moment?.key == Self.pausedKey(job: job) { hud.hide() }
	}

	private static func pausedKey(job: String) -> String { "paused-\(job)" }

	/// Continue on a cut-off or paused task's card (in the island, the Threads window, or the card said once): it picks
	/// up its session where it stopped. Its card follows what the brain says. A task carries on only on the engine it ran
	/// on; one the app hasn't heard of yet is the brain's to judge (it says so if it can't).
	func continueTask(job: String) {
		if refuseIfLicenseLocked() { return }
		if let engine = taskEngines[job], engine != config.engine.rawValue {
			let name = CutOffNotice.title(of: engine)
			Log.info(message: "task \(job): continue needs \(name)")
			hud.notice(
				title: "This task ran on \(name)", detail: "Switch to \(name) to carry it on",
				icon: "exclamationmark.circle", hideAfter: 3)
			return
		}
		Log.info(message: "task \(job): continue")
		returnKey.wasWithZen()
		computer.startsOver(owner: job)
		brain.continueTask(job: job)
	}

	/// Discard on a cut-off task's card: it's saved as stopped, and its card goes.
	func discardTask(job: String) {
		Log.info(message: "task \(job): discard")
		brain.discardTask(job: job)
		MainActor.assumeIsolated { IslandState.shared.removeTask(id: job) }
		onStateChange?()
	}

	/// Open on a task's Your turn card: the page it named (http or https only), or the app. The card stays, for Done.
	func openYourTurn(job: String) {
		guard let destination = yourTurns[job]?.destination else { return }
		switch destination {
		case .page(let url, let site):
			Log.info(message: "your turn: task \(job): open \(site)")
			NSWorkspace.shared.open(url)
		case .app(let name):
			guard let app = AppIndex.find(name: name) else {
				Log.info(message: "your turn: task \(job): no app called \(name)")
				hud.notice(
					title: "Couldn't find \(name)", detail: "Open it yourself, then press Done",
					icon: "exclamationmark.circle", hideAfter: 3)
				return
			}
			Log.info(message: "your turn: task \(job): open \(app.lastPathComponent)")
			NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
		}
	}

	/// Done on a task's Your turn card, or "done" said to Zen: the task carries on, and checks that it worked.
	func finishYourTurn(job: String) {
		guard yourTurns[job] != nil else { return }
		Log.info(message: "your turn: task \(job): done")
		returnKey.wasWithZen()
		brain.yourTurnDone(job: job)
	}

	/// The task doesn't wait any more (the brain said so, it ended, or the brain restarted): its card goes.
	private func endYourTurn(job: String) {
		guard let card = yourTurns.removeValue(forKey: job) else { return }
		deferredBackground.removeAll { event in
			if case .yourTurn(let queued) = event { return queued.job == job }
			return false
		}
		if hud.model.phase == .moment, hud.model.moment?.key == card.key { hud.hide() }
		MainActor.assumeIsolated { IslandState.shared.taskYourTurnEnded(id: job) }
	}

	/// The Your turn card: what the task needs, Open (when it named a page or an app) and Done.
	private func yourTurnMoment(_ card: YourTurnCard) -> HUDMoment {
		let done = HUDAction(title: "Done") { [weak self] in
			self?.stopTestVoice()
			self?.hud.hide()
			self?.finishYourTurn(job: card.job)
		}
		let open = card.destination.map { destination in
			HUDAction(title: destination.title) { [weak self] in self?.openYourTurn(job: card.job) }
		}
		let later = HUDAction(title: "Later") { [weak self] in
			self?.stopTestVoice()
			self?.hud.hide()
		}
		return HUDMoment(
			label: "Your turn", labelColor: ZenColor.amber,
			dot: taskEngines[card.job].flatMap { EngineID(rawValue: $0)?.color },
			trailing: card.isReminder ? "\(card.minutes) min" : "", text: card.what, detail: card.detail,
			primary: open ?? done, secondary: open == nil ? later : done, key: card.key)
	}

	/// The brain is ready, with the tasks it found cut off: said once, together, with Continue. Ones that were running
	/// when it stopped that it never saved hadn't begun: they're said as before.
	private func tellCutOffTasks() {
		let cutOff = cutOffAtStart
		let lost = lostInRestart
		cutOffAtStart = []
		lostInRestart = []
		if !cutOff.isEmpty {
			let list = cutOff.map { "\($0.job) [\($0.name)] after step \($0.step) on \($0.engine)" }
			Log.info(message: "tasks cut off: \(list.joined(separator: ", "))")
			deliver(background: .tasksCutOff(cutOff))
		}
		if !lost.isEmpty {
			let names = lost.map(\.name).joined(separator: ", ")
			Log.info(message: "tasks lost before they began: \(names)")
			deliver(
				background: .trouble(
					title: lost.count == 1 ? "Task interrupted" : "Tasks interrupted",
					detail: "Zen's brain restarted before \(names) got going. Ask again."))
		}
	}

	/// The card for tasks the brain found cut off: Continue (for those that ran on this engine), or how to carry them on.
	/// With what's said aloud.
	private func cutOffMoment(_ cutOff: [CutOffTask]) -> (moment: HUDMoment, spoken: String) {
		let engine = config.engine.rawValue
		let words = CutOffNotice.words(
			for: cutOff.map { .init(name: $0.name, step: $0.step, engine: $0.engine) }, engine: engine)
		let jobs = cutOff.filter { $0.engine == engine }.map(\.job)
		let moment = HUDMoment(
			label: words.label, labelColor: ZenColor.warn, text: words.text, detail: words.detail,
			primary: HUDAction(title: words.primary) { [weak self] in
				self?.stopTestVoice()
				self?.hud.hide()
				for job in jobs { self?.continueTask(job: job) }
			},
			secondary: words.secondary.map { title in
				HUDAction(title: title) { [weak self] in
					self?.stopTestVoice()
					self?.hud.hide()
				}
			})
		return (moment, words.spoken)
	}

	/// Stop Tasks in the menu, or "stop": every task that's going.
	func stopTasks() { stop(tasks: tasks.map(\.job)) }

	/// Stop on a task's card in the island: nothing more of it is clicked or typed from now on, before its brain has even
	/// heard (FOUNDATION-PLAN §4). The card follows what the brain says.
	func stop(task job: String) {
		Log.info(message: "task \(job): stop")
		// Only a task that's going: a finished one's brain says nothing more of it, so a refusal could never be lifted.
		if tasks.contains(where: { $0.job == job }) { computer.cancel(owner: job) }
		if screenUsedAt[job] != nil { ZenPointer.shared.end() }
		screenUsedAt[job] = nil
		endScreenWork(owner: job)
		if !MainActor.assumeIsolated({ IslandState.shared.isActingOnScreen }) { screenGlow.stop() }
		brain.stop(task: job)
	}

	/// Stops these tasks at once, and says so.
	private func stop(tasks jobs: [String]) {
		guard !jobs.isEmpty else { return }
		for job in jobs { stop(task: job) }
		let stopped = Set(jobs)
		tasks.removeAll { stopped.contains($0.job) }
		// Theirs only: a task that had finished, or a reply, still comes.
		deferredBackground.removeAll { event in
			if case .taskDone(_, _, _, let job, _) = event { return stopped.contains(job) }
			return false
		}
		onStateChange?()
		hud.notice(
			title: jobs.count == 1 ? "Task stopped" : "\(jobs.count) tasks stopped", icon: "stop.fill", hideAfter: 1.6)
	}

	/// A follow-up typed into a task in the Threads window.
	func message(task job: String, text: String) {
		if refuseIfLicenseLocked() { return }
		returnKey.wasWithZen()
		computer.startsOver(owner: job)
		brain.message(task: job, text: text)
	}

	/// Files dropped on the voice bar: they go out with what you say next, so Zen starts listening (or
	/// keeps listening) for what to do with them. Claude runs on this Mac, so it reads them by path.
	func attach(files urls: [URL]) {
		let new = urls.filter { !pendingFiles.contains($0) }
		guard !new.isEmpty else { return }
		hud.model.isDragActive = false
		if refuseIfPaused() { return }  // listening for what to do with them would open the mic
		pendingFiles += new
		hud.model.attachments = pendingFiles
		Log.info(message: "attached: \(new.map(\.path).joined(separator: ", "))")
		switch state {
		case .listening(.manual), .listening(.followUp):
			listening?.lastChangeAt = Date()  // more time to say what to do with it
		case .listening(.dictation):
			abortListening()
			beginListening(mode: .manual)
		case .speaking:
			cutOff()
			beginListening(mode: .manual)
		case .starting, .idle, .thinking:
			stopSpeaking()
			beginListening(mode: .manual)
		}
	}

	// MARK: Offline (board 09 · No internet)

	/// Voice works offline, thinking doesn't: requests said while offline wait here and go out once the Mac is back.
	private struct QueuedRequest {
		let text: String
		let isShown: Bool
		let endsConversation: Bool
		let files: [URL]
		/// What was shown with ⌥⌘ and the document in front, taken when it was said.
		var notes: RequestNotes?
		/// A walkthrough step for the engine to point at, rather than something said.
		var walkthrough: WalkthroughEvent?
	}
	/// What goes with a request besides the screen (SHOW-ME-PLAN §9, §10), the island's line for the document, and
	/// their sent-ledger items.
	private struct RequestNotes {
		let notes: [String]
		let line: String?
		var sent: [SentItem] = []
	}
	private var offlineQueue: [QueuedRequest] = []
	private static let offlineLabel = Problem.offline(queued: 0).label
	private lazy var network: NWPathMonitor = {
		let monitor = NWPathMonitor()
		monitor.pathUpdateHandler = { [weak self] path in
			DispatchQueue.main.async { self?.networkChanged(isOnline: path.status == .satisfied) }
		}
		monitor.start(queue: DispatchQueue(label: "zen.network"))
		return monitor
	}()
	private var isOnline = true

	private func networkChanged(isOnline online: Bool) {
		isOnline = online
		sendQueued()
	}

	/// Back online: what waited goes out, once you and Zen are done talking. Sent in the middle of a listen, it closed
	/// the mic on you.
	private func sendQueued() {
		guard isOnline, !offlineQueue.isEmpty, !isPaused, listening == nil, unread.isEmpty, speech == nil,
			state == .idle || state == .thinking
		else { return }
		let queued = offlineQueue
		offlineQueue = []
		if hud.model.phase == .moment, hud.model.moment?.label == Self.offlineLabel { hud.hide() }
		for request in queued {
			sendToThread(
				text: request.text, isShown: request.isShown, endsConversation: request.endsConversation,
				queuedFiles: request.files, notes: request.notes, walkthrough: request.walkthrough)
		}
	}

	private func showOffline() {
		show(problem: .offline(queued: offlineQueue.count))
	}

	// MARK: Permissions (board 09 · Permission lost)

	private var grantedPermissions = PermissionStatus.current(of: PermissionStatus.watched)
	private var permissionTimer: Timer?

	/// macOS sometimes turns a permission off (often after an update): say so once, with the fix.
	func watchPermissions() {
		_ = network  // start watching the connection too
		permissionTimer?.invalidate()
		permissionTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
			// Busy: looked at again once Zen is free, so one lost meanwhile is still said.
			guard let self, self.state == .idle else { return }
			self.checkDisk()
			let now = PermissionStatus.current(of: PermissionStatus.watched)
			defer { self.grantedPermissions = now }
			guard
				let lost = PermissionStatus.watched.first(where: {
					self.grantedPermissions.isGranted(permission: $0) && !now.isGranted(permission: $0)
				})
			else { return }
			self.show(problem: .permission(lost, .lost))
		}
	}

	/// Accessibility or the mic can already be off when Zen starts, which the watch above never reports: macOS clears
	/// them when the app's signer changes (1.0.10, the first notarized build), and nothing asked again, so holding
	/// the talk key silently did nothing. Said at every launch while it's off: Zen is little use without them.
	func remindMissingPermissions() {
		// During setup, its permissions step asks.
		guard config.hasCompletedOnboarding else { return }
		checkDisk()
		guard let missing = PermissionStatus.current().missingAtLaunch else { return }
		Log.info(message: "permissions: \(missing.title) is off at launch")
		show(problem: .permission(missing, .atLaunch(talkKey: config.dictation.talkLabel)))
	}

	// MARK: "Hey Zen" (docs/zen/WAKE-PLAN.md)

	/// Works out whether "Hey Zen" can listen now, and opens or closes the mic to match. Called when anything it
	/// depends on changes, and every few seconds while it's on (`WakeEnvironment`).
	func updateWake() {
		let settings = config.wake
		if settings.isEnabled, !wakeEnvironment.isWatching {
			wakeEnvironment.onChange = { [weak self] in self?.updateWake() }
			wakeEnvironment.start()
		} else if !settings.isEnabled, wakeEnvironment.isWatching {
			wakeEnvironment.stop()
		}
		// Parakeet reads the phrase whichever speech-to-text is chosen.
		if settings.isEnabled, case .notLoaded = ParakeetEngine.status {
			Task.detached(priority: .utility) { try? await ParakeetEngine.shared.prepare() }
		}
		wakeMic =
			settings.isEnabled
			? WakeMic.choice(
				preferred: config.microphone, devices: MicrophoneCheck.devices(),
				defaultInput: AudioCapture.defaultInputDevice(), isLidClosed: MicrophoneCheck.isLidClosed,
				allowsHeadset: settings.allowsHeadsetMic, avoiding: wakeAvoids)
			: .none
		let conditions = WakeConditions(
			isEnabled: settings.isEnabled,
			isReady: hasStarted && state != .starting && config.hasCompletedOnboarding,
			isLicenseLocked: isLicenseLocked, isZenPaused: isPaused,
			hasMicAccess: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
			areModelsReady: VoiceActivity.isAvailable && ParakeetEngine.isReady,
			isScreenLocked: wakeEnvironment.isScreenLocked, isAsleep: wakeEnvironment.isAsleep,
			recordingApp: settings.pausesForOtherApps ? wakeEnvironment.recordingApp : nil, mic: wakeMic,
			isMicFailing: wakeMicTroubleUntil > Date(), isMicSilent: isWakeMicSilent)
		let status = conditions.status
		if status != wakeStatus {
			Log.info(message: "wake: \(status.line.prefix(1).lowercased() + status.line.dropFirst())")
			wakeSpotter.reset()
			wakeStatus = status
			onWakeStatus?(status)
		}
		updateMic()
	}

	/// A Silero reading at rest: is something being said, and is it time to read it?
	private func wakeReading() {
		guard audio.isRunning, !isPlayingSample else {
			wakeSpotter.reset()  // Zen's own voice sample isn't for Zen
			return
		}
		// A mic that sends only digital silence never hears "Hey Zen" (FOUNDATION-PLAN §9).
		let grace = audio.isBluetoothInput ? Constants.bluetoothMicGrace + 2 : 5
		if audio.signal == .digitalSilence, Date().timeIntervalSince(audio.lastStartedAt) > grace {
			wakeMicIsSilent()
			return
		}
		if isWakeDebug { noteWakeDebug() }
		switch wakeSpotter.reading(isSpeech: voice.isSpeech, at: Date()) {
		case .none: return
		case .check(let utterance, let start, let isEnded):
			checkWake(utterance: utterance, start: start, isEnded: isEnded)
		case .roll(let utterance, let start, let isEnded):
			rollWake(utterance: utterance, start: start, isEnded: isEnded)
		}
	}

	/// "Hey Zen"'s mic sends only digital silence: the next mic is used instead (`switchFromDeadMic`); with none left,
	/// "Hey Zen" pauses for a minute, as for a mic that failed, rather than wait on it for good. Never off the mic you
	/// picked in Settings: muted, it may be muted on purpose, and "Hey Zen" isn't something you just asked for.
	private func wakeMicIsSilent() {
		let isChosen = audio.device != nil && AudioCapture.resolve(choice: config.microphone) == audio.device
		if !isChosen, switchFromDeadMic() != nil {
			updateWake()  // its mic is chosen again, without the silent one
			return
		}
		guard wakeMicTroubleUntil <= Date() else { return }
		Log.info(message: "wake: \(audio.inputName ?? "the mic") sends only silence; trying again in a minute")
		wakeMicTroubleUntil = Date().addingTimeInterval(60)
		isWakeMicSilent = true
		updateWake()
	}

	/// The silent mics "Hey Zen" leaves out: never the one you picked in Settings (see `wakeMicIsSilent`), even after
	/// a talk found it silent and moved off it. You asked for that talk; "Hey Zen" listens on its own.
	private var wakeAvoids: Set<String> {
		let dead = deadMics.uids()
		guard !dead.isEmpty, let chosen = AudioCapture.resolve(choice: config.microphone),
			let uid = AudioCapture.uid(of: chosen)
		else { return dead }
		return dead.subtracting([uid])
	}

	/// A read of talk going on (`WakeSpotter.roll`) is running: the next one due meanwhile is skipped.
	private var isRollReading = false

	/// Reads the last moments of talk that goes on (a video, people talking) and wakes if "Hey Zen" begins a sentence
	/// in them. Zen then listens from now, as after "Hey Zen" and a pause: what came between was heard with the talk
	/// around it, and a video's words would go to the AI as your request.
	private func rollWake(utterance: Int, start: Date, isEnded: Bool) {
		guard !isRollReading else { return }
		isRollReading = true
		let checkedAt = Date()
		let elapsed = max(0, Int(checkedAt.timeIntervalSince(start) * Double(Constants.micBytesPerSecond))) & ~1
		let pcm = audioQueue.sync { Data(ring.suffix(min(elapsed, ringCapacity))) }
		let readFrom = checkedAt.addingTimeInterval(-Double(pcm.count) / Double(Constants.micBytesPerSecond))
		let isDebug = isWakeDebug
		Task.detached(priority: .userInitiated) { [weak self] in
			let samples = ParakeetSession.floats(from: pcm)
			let words = (try? await ParakeetEngine.shared.transcribeWords(samples: samples)) ?? []
			let found = WakePhrase.within(words: words.map(\.text))
			if isDebug {
				Log.info(
					message: String(
						format: "wake debug: read %.1f s (talk going on%@): \"%@\" -> %@",
						Double(samples.count) / 16_000,
						isEnded ? ", now ended" : "", words.map(\.text).joined(separator: " "),
						found == nil ? "not Zen" : "Zen"))
			}
			DispatchQueue.main.async {
				guard let self else { return }
				self.isRollReading = false
				let milliseconds = Int(Date().timeIntervalSince(checkedAt) * 1000)
				guard let found else {
					self.wakeMissed(milliseconds: milliseconds)
					return
				}
				guard self.wakeSpotter.utterance == utterance || isEnded, self.isWakeMicWanted,
					self.listening == nil, self.speech == nil
				else {
					Log.info(message: "wake: heard the phrase too late (Zen was busy by then)")
					return
				}
				// Still talking: the listen hears from the phrase on, so a request said in the same breath ("…today,
				// hey Zen, what time is it?") is all kept. Ended: the read holds all of it (the last 2.5 s).
				let saidAt = readFrom.addingTimeInterval(words[found.index].start)
				self.wake(
					heard: words[found.index...].map(\.text).joined(separator: " "), rest: isEnded ? found.rest : "",
					start: saidAt.addingTimeInterval(-WakeSpotter.preRoll), checkedAt: checkedAt, isEnded: isEnded,
					ms: milliseconds, isInTalk: true)
			}
		}
	}

	/// Reads the start of what was said with Parakeet (about a tenth of a second), and wakes if it's "Hey Zen".
	private func checkWake(utterance: Int, start: Date, isEnded: Bool) {
		let checkedAt = Date()
		// Never negative: the clock can step back between the two, and `suffix` would stop the app.
		let elapsed = max(0, Int(checkedAt.timeIntervalSince(start) * Double(Constants.micBytesPerSecond))) & ~1
		let pcm = audioQueue.sync { Data(ring.suffix(min(elapsed, ringCapacity))) }
		guard !pcm.isEmpty else { return }
		let isRelaxed = config.wake.isRelaxed
		let isDebug = isWakeDebug
		#if ZEN_DEV_HOOKS
			// Dev only: each check's audio as a wav, to study misses offline (defaults ZenWakeDebugDir).
			if isDebug, let dir = UserDefaults.standard.string(forKey: "ZenWakeDebugDir") {
				let name = String(format: "%.3f-%@.wav", checkedAt.timeIntervalSince1970, isEnded ? "after" : "during")
				try? PCM.wavFile(pcm16kMono: pcm).write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
			}
		#endif
		Task.detached(priority: .userInitiated) { [weak self] in
			// Only what was said, not the quiet around it: Parakeet made words of a soft call's quiet.
			let all = ParakeetSession.floats(from: pcm)
			let samples = WakeAudio.trimmed(all)
			let soundSeconds = WakeAudio.soundSeconds(all)
			let heard = (try? await ParakeetEngine.shared.transcribe(samples: samples)) ?? ""
			// Said alone, the phrase may come out as "It's in." (an accent): that wakes Zen to listen for the request.
			var rest = WakePhrase.wake(text: heard, isEnded: isEnded, isRelaxed: isRelaxed, soundSeconds: soundSeconds)
			// Said at the end of other talk, with no pause between ("Okay, I'll check that later. Hey Zen."): once
			// the sound has ended, the phrase may start a later sentence too (live, 4 Dec). During the sound, that's
			// left to the reads of talk going on, which know where the phrase began.
			var phrase = heard
			let words = heard.split(separator: " ").map(String.init)
			if rest == nil, isEnded, let found = WakePhrase.within(words: words) {
				rest = found.rest
				phrase = words[found.index...].joined(separator: " ")
			}
			// Cut to the sound, a soft word's end can go, and what's left may sound like the phrase: a "Has anything
			// else?" across the room read "Hazen." (4 Dec). Unless it read "Hey Zen" itself, all of it must read as the
			// phrase too, or, once the sound has ended, as nothing (a soft call drowned in the room's quiet).
			var whole: String?
			if rest != nil, samples.count < all.count, !WakePhrase.isPlain(text: phrase) {
				let text = (try? await ParakeetEngine.shared.transcribe(samples: all)) ?? ""
				let isNothing = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
				let wakes =
					WakePhrase.wake(
						text: text, isEnded: isEnded, isRelaxed: isRelaxed, soundSeconds: soundSeconds) != nil
					|| (isEnded && WakePhrase.within(words: text.split(separator: " ").map(String.init)) != nil)
				if !wakes, !(isEnded && isNothing) { rest = nil }
				whole = text
			}
			if isDebug {
				let seconds = Double(samples.count) / Constants.micSampleRate
				let when = isEnded ? "after" : "during"
				let check = whole.map { String(format: ", all of it \"%@\"", $0) } ?? ""
				Log.info(
					message: String(
						format: "wake debug: read %.1f s (%@ the sound): \"%@\"%@ -> %@", seconds, when, heard, check,
						rest == nil ? "not Zen" : "Zen"))
			}
			DispatchQueue.main.async {
				guard let self else { return }
				let milliseconds = Int(Date().timeIntervalSince(checkedAt) * 1000)
				guard let rest else {
					self.wakeMissed(milliseconds: milliseconds)
					return
				}
				// Still the same moment: at rest, with nothing else begun. Once "Hey Zen" has ended, you may already
				// be saying the request: that's heard by the listen it starts.
				guard self.wakeSpotter.utterance == utterance || isEnded, self.isWakeMicWanted, self.listening == nil,
					self.speech == nil
				else {
					Log.info(message: "wake: heard the phrase too late (Zen was busy by then)")
					return
				}
				// From the phrase on: talk before it wasn't for Zen and stays out of the log.
				self.wake(
					heard: phrase, rest: rest, start: start, checkedAt: checkedAt, isEnded: isEnded, ms: milliseconds)
			}
		}
	}

	/// Debug only: one line per sound, each reading as speech probability:level, e.g. "71:-31" (71%, -31 dBFS).
	private func noteWakeDebug() {
		let db = { (level: Float) in Int((20 * log10(max(level, 0.00001))).rounded()) }
		if voice.level >= VoiceActivity.quietGate || voice.probability >= 0.1 {
			wakeDebugSound.readings.append("\(Int(voice.probability * 100)):\(db(voice.level))")
			wakeDebugSound.peak = max(wakeDebugSound.peak, voice.level)
			if wakeDebugSound.readings.count < 40 { return }  // a steady noise still gets a line every 10 s
		}
		guard !wakeDebugSound.readings.isEmpty else { return }
		Log.info(
			message:
				"wake debug: sound, peak \(db(wakeDebugSound.peak)) dB, speech:dB \(wakeDebugSound.readings.joined(separator: " "))"
		)
		wakeDebugSound = ([], 0)
	}

	/// What was said wasn't "Hey Zen". Only counted: what people say near the Mac never goes in the log.
	private func wakeMissed(milliseconds: Int) {
		wakeMisses.count += 1
		wakeMisses.milliseconds += milliseconds
		guard wakeMisses.count >= 25 else { return }
		Log.info(
			message:
				"wake: \(wakeMisses.count) things said nearby, none to Zen (\(wakeMisses.milliseconds / wakeMisses.count) ms each)"
		)
		wakeMisses = (0, 0)
	}

	/// "Hey Zen": Zen listens, as if the talk key had been held.
	private func wake(
		heard: String, rest: String, start: Date, checkedAt: Date, isEnded: Bool, ms: Int, isInTalk: Bool = false
	) {
		Log.info(
			message: String(
				format: "wake: heard \"%@\" (read in %d ms, %.1f s after you began)", heard, ms,
				checkedAt.timeIntervalSince(start) - WakeSpotter.preRoll))
		wakeSpotter.reset()
		let isChiming = playChime(.awake)
		hud.popMascot()
		let request = Closer.isNoise(text: rest) ? "" : rest
		if isEnded, !request.isEmpty {
			// All of it was said already ("Hey Zen, what time is it?"), and Parakeet has read all of it. No listen began,
			// so what's in front is read now: a few milliseconds, never more than a moment.
			let transcribed = Date()
			readContext(patience: Self.contextPatience) { [weak self] context in
				guard let self else { return }
				self.utteranceMarks = (
					checkedAt.addingTimeInterval(-WakeSpotter.endSilence), checkedAt, transcribed, "wake", context
				)
				if self.config.trust.isAnswerByVoiceEnabled { self.spokenConfirmationID = self.confirmations.first?.id }
				self.handleUtterance(text: request, mode: .manual, isHandsFree: true)
			}
			return
		}
		// "Hey Zen" and a pause: listen for the request from just before now. Still talking: from the start of it,
		// so nothing said is lost (the phrase is taken off what's heard).
		let from = isEnded ? checkedAt.addingTimeInterval(-0.3) : start
		beginListening(mode: .manual, wake: WakeStart(from: from, isAwaitingRequest: isEnded, isInTalk: isInTalk))
		if isChiming { listening?.ignoresLevelUntil = Date().addingTimeInterval(0.6) }
	}

	/// Turned on in Settings, the menu or the card: say whether it can listen here.
	private func wakeTurnedOn() {
		if wakeStatus.isListening {
			hud.notice(
				title: "Say “Hey Zen” any time", detail: "The mic stays on while Zen waits; nothing leaves this Mac",
				icon: "waveform", hideAfter: 3)
		} else if case .paused(let pause) = wakeStatus {
			hud.notice(
				title: "“Hey Zen” is on, but paused", detail: "For now \(pause.reason)", icon: "pause", hideAfter: 4)
		}
	}

	/// What's new after an update (`WhatsNew`, FOUNDATION-PLAN §11): its title and first change, with See what's new
	/// (the site's changelog at that version) and OK.
	func showWhatsNew(_ news: WhatsNew) {
		Log.info(message: "whats new: shown for \(news.version)")
		hud.moment(
			HUDMoment(
				label: "New in \(news.version)", text: news.title, detail: news.detail,
				primary: HUDAction(title: "See what's new") { [weak self] in
					self?.hud.hide()
					NSWorkspace.shared.open(news.url)
				},
				secondary: HUDAction(title: "OK") { [weak self] in self?.hud.hide() }))
	}

	/// Once, a while after an update: offers "Hey Zen". `answer(true)`: turn it on.
	func offerWake(answer: @escaping (Bool) -> Void) {
		hud.moment(
			HUDMoment(
				label: "New · “Hey Zen”",
				text: "Say “Hey Zen” to talk, no key needed. The mic stays on while it's on; nothing leaves your Mac.",
				primary: HUDAction(title: "Turn on") { [weak self] in
					self?.hud.hide()
					answer(true)
				},
				secondary: HUDAction(title: "Not now") { [weak self] in
					self?.hud.hide()
					answer(false)
				}))
	}

	/// Sends what you said to the thread, with any dropped files. Unless you asked Zen to stay with you, it
	/// works out of sight and comes back when it's done or has a question.
	/// `endsConversation`: you also said you're done ("…, that's all"), so Zen doesn't listen after replying.
	/// `queuedFiles`: it waited for the internet, with these files (none: an empty list).
	/// `walkthrough`: not something you said but the next step of a walkthrough, for the engine to point at.
	private func sendToThread(
		text: String, isShown: Bool, endsConversation: Bool = false, queuedFiles: [URL]? = nil,
		notes queuedNotes: RequestNotes? = nil, walkthrough: WalkthroughEvent? = nil
	) {
		_ = network
		// A new request: the last one's ring goes (the engine points again if it needs to). A walkthrough step keeps it
		// until the engine points at the next one.
		if walkthrough == nil {
			MainActor.assumeIsolated {
				_ = PointSession.shared.receive(.newRequest)
				_ = SketchSession.shared.receive(.newRequest)
				WalkthroughSession.shared.personAsked(text)
			}
		}
		let files = walkthrough == nil ? queuedFiles ?? pendingFiles : []
		if queuedFiles == nil, walkthrough == nil {
			pendingFiles = []
			returnKey.wasWithZen()
		}
		// What was shown with ⌥⌘ and the document in front go with these words (taken now, so they wait with them).
		let extra = queuedFiles != nil || walkthrough != nil ? queuedNotes : takeRequestNotes()
		if !isOnline {
			// A walkthrough step waits too: it goes once online, without advancing the walkthrough again. Only the
			// latest step of a walkthrough is worth pointing at.
			if let walkthrough { offlineQueue.removeAll { $0.walkthrough?.id == walkthrough.id } }
			offlineQueue.append(
				QueuedRequest(
					text: text, isShown: isShown, endsConversation: endsConversation, files: files, notes: extra,
					walkthrough: walkthrough))
			hud.model.attachments = pendingFiles
			goIdle()
			showOffline()
			return
		}
		// Meanwhile you may be saying the next thing already (or Zen is talking): the bar and the mic stay with that.
		let isOutOfSight = isHearingYou || speech != nil
		if walkthrough == nil { playChime(.sent) }
		if !isHearingYou { hud.model.attachments = files }  // shown with the request while Zen works on it
		let isAddedToTask = brainTask == .working
		let shownText =
			walkthrough.map { "Step \($0.index) of \($0.total): \($0.caption)" }
			?? (text.isEmpty ? (files.count == 1 ? files[0].lastPathComponent : "\(files.count) files") : text)
		lastPrompt = shownText
		activity = ""
		// Words added soon after a request that's still running go into it; otherwise it's a request of its own.
		let isSteer =
			isAddedToTask && interruptedReply == nil && queuedFiles == nil && walkthrough == nil
			&& Date().timeIntervalSince(lastSentAt) < Constants.steerWindowSeconds
		brainTask = .working
		isThreadShown = isShown
		if let activeSeq = streamingVisualReply.seq { streamingVisualReply.clear(upTo: activeSeq) }
		requestSeq += 1
		remember(
			SentRequest(shown: shownText, text: text, files: files, notes: extra, walkthrough: walkthrough),
			seq: requestSeq)
		MainActor.assumeIsolated { IslandState.shared.asked(prompt: shownText, seq: requestSeq) }
		if endsConversation { leaveAfterSeq = requestSeq }
		computer.startsOver(owner: nil)
		// What was in front as you spoke goes with what you said: not with words added to a request already running,
		// nor with one sent again later.
		let context = isSteer || queuedFiles != nil || walkthrough != nil ? nil : spokenContext()
		noteContext(context, seq: requestSeq)
		// A steer takes them too ("…and this one").
		let shown = extra.map { $0.notes.joined(separator: "\n\n") }
		let sentItems = Self.sentItems(files: files, extra: extra?.sent ?? [])
		if let line = extra?.line { MainActor.assumeIsolated { IslandState.shared.step(label: line, seq: requestSeq) } }
		if let walkthrough {
			brain.walkthrough(event: walkthrough, seq: requestSeq)
		} else if isSteer {
			brain.steer(text: Self.message(text: text, files: files, shown: shown), seq: requestSeq, sent: sentItems)
		} else {
			brain.say(
				text: Self.message(text: text, files: files, context: context, shown: shown), seq: requestSeq,
				interrupted: interruptedReply, sent: sentItems)
		}
		if let interrupted = interruptedReply {
			Log.info(
				message:
					"sent with what you'd heard (\(interrupted.heard.count) of \(interrupted.heard.count + interrupted.unheard.count) characters)"
			)
		}
		interruptedReply = nil
		pausedReply = nil
		lastSentAt = Date()
		startTiming(seq: requestSeq)
		timings[requestSeq]?.screenNote = context?.note.count
		DispatchQueue.main.async { [weak self] in self?.updateDucking() }  // a reply is coming: other audio stays down
		if isOutOfSight {
			Log.info(message: "sent while \(speech != nil ? "Zen talks" : "you talk")")
		} else if isShown {
			hud.thinking(prompt: shownText, isAddedToTask: isAddedToTask)
			state = .thinking
		} else {
			hud.notice(title: "On it", detail: shownText, icon: "tray.and.arrow.down", hideAfter: 1.4)
			goIdle(lingerSeconds: 1.4)
		}
		onStateChange?()
	}

	private func remember(_ request: SentRequest, seq: Int) {
		sent[seq] = request
		sent = sent.filter { $0.key > seq - 20 }
	}

	/// What the brain receives: what was on screen as you spoke (`ContextPack.note`), one "[Attached file: …]" line per
	/// dropped file, then what you said.
	static func message(text: String, files: [URL], context: ContextPack? = nil, shown: String? = nil) -> String {
		guard !text.isEmpty || !files.isEmpty else { return text }
		var notes = context.map { [$0.note] } ?? []
		if let shown { notes.append(shown) }
		if !files.isEmpty { notes.append(files.map { "[Attached file: \($0.path)]" }.joined(separator: "\n")) }
		guard !notes.isEmpty else { return text }
		let request =
			text.isEmpty ? "(Dropped on Zen without a request: take a look and briefly say what it is.)" : text
		return (notes + [request]).joined(separator: "\n\n")
	}

	/// What goes out with a request for the thread's sent ledger: Show Zen crops, the document in front, and dropped files.
	static func sentItems(files: [URL], extra: [SentItem] = []) -> [SentItem] {
		extra + files.map { SentItem(kind: .file, detail: $0.lastPathComponent) }
	}

	// MARK: What's on screen (FOUNDATION-PLAN §10)

	/// How long "Hey Zen, …" said in one breath waits for what's in front to be read before going without it.
	static let contextPatience: TimeInterval = 0.15

	#if ZEN_DEV_HOOKS
		/// Dev-only (Scripts/context-test.sh --live): requests go without the note on the screen, to measure what it
		/// changes.
		var isScreenNoteOff = false
	#endif

	/// Reads what's in front off the main thread (a few milliseconds; a stuck app costs a few short timeouts) and hands
	/// it over on the main thread: nil with screen access off or the Mac locked, or when it isn't there in `patience`.
	private func readContext(patience: TimeInterval? = nil, then done: @escaping (ContextPack?) -> Void) {
		guard config.screenAccess != .off, !WakeEnvironment.isScreenLockedNow(), let app = UIElements.frontApp() else {
			return done(nil)
		}
		#if ZEN_DEV_HOOKS
			if isScreenNoteOff { return done(nil) }
		#endif
		var isDone = false
		let finish = { (context: ContextPack?) in
			guard !isDone else { return }
			isDone = true
			done(context)
		}
		DispatchQueue.global(qos: .userInitiated).async {
			let context = ContextReader.read(app: app)
			DispatchQueue.main.async {
				// Logged when a request takes it (`noteContext`): a listen nothing is said in leaves no trace.
				if isDone || context.milliseconds > 100 {
					Log.info(message: "context: slow (\(context.milliseconds) ms\(isDone ? ", too late" : ""))")
				}
				finish(context)
			}
		}
		guard let patience else { return }
		DispatchQueue.main.asyncAfter(deadline: .now() + patience) { finish(nil) }
	}

	/// A request takes what was on screen: its kinds, never its words.
	private func noteContext(_ context: ContextPack?, seq: Int) {
		guard let context else { return }
		Log.info(message: "context: \(context.logLine) (\(context.milliseconds) ms, request \(seq))")
	}

	/// What goes with the utterance being sent, once: none for a typed request.
	private func takeRequestNotes() -> RequestNotes? {
		defer { requestNotes = nil }
		guard let extra = requestNotes, Date().timeIntervalSince(extra.at) < 5 else { return nil }
		return RequestNotes(notes: extra.notes, line: extra.line, sent: extra.sent)
	}

	/// How long a question about the document in front waits for it to be read before going without it (the engine
	/// can still call read_document).
	static let documentPatience: TimeInterval = 0.8

	/// Reads the document in front off the main thread when what was said is about it ("summarize this PDF"). `done`
	/// runs on the main thread, at once when there's nothing to read.
	private func prepareDocument(_ current: Listening, question: String, then done: @escaping () -> Void) {
		guard current.mode.isForZen, config.screenAccess != .off, !WakeEnvironment.isScreenLockedNow(),
			DocumentContext.isAboutDocument(question)
		else { return done() }
		var isDone = false
		let finish = { (found: (note: String, line: String, sent: SentItem?)?) in
			guard !isDone else { return }
			isDone = true
			current.documentNote = found
			done()
		}
		let neverLookAt = NeverLookAt.added
		DispatchQueue.global(qos: .userInitiated).async {
			let started = Date()
			let result = Result { try DocumentReader.readFrontDocument(neverLookAt: neverLookAt) }
			let found: (note: String, line: String, sent: SentItem?)? = (try? result.get()).flatMap { document in
				DocumentContext.note(question: question, document: document).map {
					let item = document.notice == nil ? DocumentContext.sentItem(for: document) : nil
					return (note: $0, line: DocumentContext.islandLine(for: document), sent: item)
				}
			}
			let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
			DispatchQueue.main.async {
				switch result {
				case .success(let document):
					Log.info(
						message:
							"document: \(document.sections.count) sections, \(found?.note.count ?? 0) characters sent (\(milliseconds) ms\(isDone ? ", too late" : ""))"
					)
				case .failure(let error):
					Log.info(message: "document: none (\(error.localizedDescription))")
				}
				finish(found)
			}
		}
		DispatchQueue.main.asyncAfter(deadline: .now() + Self.documentPatience) { finish(nil) }
	}

	/// What was on screen as the utterance being sent was said: none for a typed request.
	private func spokenContext() -> ContextPack? {
		guard let utteranceMarks, Date().timeIntervalSince(utteranceMarks.transcribed) < 5 else { return nil }
		return utteranceMarks.context
	}

	/// "Talk to Zen" on a thread in the Threads window: that thread becomes the conversation, and Zen listens.
	func continueConversation(sessionId: String) {
		if refuseIfPaused() { return }
		stopEverything()
		endWalkthrough()
		brain.continueConversation(sessionId: sessionId)
		leftConversation()
		beginListening(mode: .manual)
		hud.listening(status: "Listening · continuing this thread")
	}

	func newConversation() {
		stopEverything()
		endWalkthrough()
		brain.reset()
		leftConversation()
		hud.notice(
			title: "New conversation", detail: "Zen starts fresh from here", icon: "square.and.pencil", hideAfter: 1.6)
	}

	/// You're deleting a thread. If Zen is in it, it's left as for a new conversation: its words stayed on the card, and
	/// a request still running in it was shown as working for good.
	func forgetThread(sessionId: String, isCurrent: Bool) {
		if isCurrent {
			stopEverything()
			endWalkthrough()
		}
		brain.forget(thread: sessionId)
		if isCurrent { leftConversation() }
	}

	/// Zen is in another conversation now (the card showed the one before as part of it).
	private func leftConversation() {
		brainTask = .idle
		isThreadShown = false  // the closed conversation sends no result to clear a cancelled task
		forgetLastReply()
		MainActor.assumeIsolated { IslandState.shared.clearConversation() }
	}

	/// Another conversation now: "okay" isn't an answer to what Zen last asked in the one before.
	private func forgetLastReply() {
		lastReply = ""
		lastReplyText = ""
		replyPrompt = ""
	}

	/// A change from Settings. They arrive many times a second while a slider moves, so each part is redone only when
	/// the settings it reads changed: re-reading every audio device and re-arming the keys on each step made Settings
	/// stutter.
	func reloadConfig(config newConfig: Config) {
		let old = config
		config = newConfig
		ZenPointer.shared.pace = newConfig.pointerPace
		if hud.model.isSilent != newConfig.isSilentMode { hud.model.isSilent = newConfig.isSilentMode }
		let prefersCompact = newConfig.islandSize == .compact
		if hud.model.prefersCompact != prefersCompact { hud.model.prefersCompact = prefersCompact }
		if old.engine != newConfig.engine { hud.model.engineColor = newConfig.engine.color }
		if brain.update(config: newConfig) { onBrainState?(.restarting) }
		if old.isSilentMode != newConfig.isSilentMode { silentModeChanged() }
		if old.isHapticsEnabled != newConfig.isHapticsEnabled { syncHapticsConfig() }
		if old.trust.neverLookAt != newConfig.trust.neverLookAt { NeverLookAt.added = Set(newConfig.trust.neverLookAt) }
		if old.silentModeUntil != newConfig.silentModeUntil { endQuietOnTime() }
		// Silent mode switched by hand (Settings, the menu): a time said for it earlier no longer counts.
		if old.isSilentMode != newConfig.isSilentMode, newConfig.silentModeUntil != nil,
			old.silentModeUntil == newConfig.silentModeUntil
		{
			DispatchQueue.main.async { [weak self] in
				guard let self, self.config.silentModeUntil != nil else { return }
				var config = self.config
				config.silentModeUntil = nil
				self.onChangeConfig?(config)
			}
		}
		if old.otherAudio != newConfig.otherAudio || old.otherAudioLevel != newConfig.otherAudioLevel {
			applyDucking(config: newConfig)
			updateDucking()
		}
		// Compared with the old setting, not with the mic open now: "Hey Zen" or talking over Zen may use another.
		if old.microphone != newConfig.microphone {
			audio.preferredInput = newConfig.microphone
			deadMics.forget()  // you picked one: it gets its chance, and so do the others
			audio.avoid([])
			if audio.isRunning {  // switch mics now, not on the next request
				audio.stop()
				updateMic()
			}
		}
		if hasStarted, old.dictation != newConfig.dictation {
			let before = old.dictation
			let after = newConfig.dictation
			let reroutes =
				before.key != after.key || before.dictationKey != after.dictationKey
				|| before.holdTalksToZen != after.holdTalksToZen || before.isEnabled != after.isEnabled
			if reroutes, case .listening(let mode) = state, isPushToTalk || !mode.isForZen {
				abortListening()
				endDictation()
			}
			applyDictation(settings: after, show: newConfig.show, screenAccess: newConfig.screenAccess)
		} else if hasStarted, old.show != newConfig.show || old.screenAccess != newConfig.screenAccess {
			// A hold under way under the old setting ends first.
			if listening?.isShowIntent == true, isPushToTalk {
				cancelShow(.key)
				handlePushToTalk(output: .discard)
			}
			applyDictation(settings: newConfig.dictation, show: newConfig.show, screenAccess: newConfig.screenAccess)
		}
		if old.wake != newConfig.wake || old.microphone != newConfig.microphone
			|| old.hasCompletedOnboarding != newConfig.hasCompletedOnboarding
		{
			updateWake()
		}
		if hasStarted, !old.wake.isEnabled, newConfig.wake.isEnabled { wakeTurnedOn() }
		if hasStarted,
			old.textToSpeech.speed != newConfig.textToSpeech.speed
				|| old.textToSpeech.kokoro.voice != newConfig.textToSpeech.kokoro.voice
		{
			prepareCommonLines()
		}
	}

	/// Zen's commonest short lines ("Done.", "On it.") said ahead in another voice or speed, so they still play at
	/// once: a moment after the last change, since a slider sends many.
	private func prepareCommonLines() {
		commonLinesWork?.cancel()
		let work = DispatchWorkItem { [weak self] in
			guard let self, TextToSpeechProviders.chosen(config: self.config).id == .kokoro else { return }
			let voice = self.config.textToSpeech.kokoro.voice
			let speed = Float(VoiceSpeed.clamped(self.config.textToSpeech.speed))
			Task.detached(priority: .utility) {
				await KokoroEngine.shared.prepareCommonLines(voice: voice, speed: speed)
			}
		}
		commonLinesWork = work
		DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
	}
	private var commonLinesWork: DispatchWorkItem?

	/// Settings "Play Sample": speak without touching the conversation.
	/// Returns false if Zen is busy (listening or speaking a reply).
	func testVoice(text: String, onEvent: @escaping (Speaker.Event) -> Void, completion: @escaping () -> Void) -> Bool {
		guard !isBusyTalking else { return false }
		isPlayingSample = true
		updateDucking()
		speaker.speak(text: text, config: config, onEvent: onEvent) { [weak self] in
			self?.isPlayingSample = false
			self?.updateDucking()
			completion()
			// Another task's result waits for this one to be read to the end.
			DispatchQueue.main.async { self?.showDeferredBackground() }
		}
		return true
	}

	/// Silences what Zen is reading out that isn't a reply: a task's result, a step, a voice sample.
	func stopTestVoice() {
		if !isBusyTalking { speaker.stop() }
	}

	/// Listening or speaking: the mic or speaker is in use by the conversation.
	var isBusyTalking: Bool {
		switch state {
		case .listening, .speaking: return true
		case .starting, .idle, .thinking: return false
		}
	}

	/// Dev-only (defaults ZenDevHooks): ends the listen going on now (on the real mic, begun with the "talk" action) as
	/// if `text` had been said, so the turn runs as a spoken one: the mic held for the reply, the follow-up after it.
	func finishListening(as text: String) {
		guard let current = listening else { return Log.info(message: "dev heard: not listening") }
		current.injected = text
		finishListening()
	}

	/// Dev-only (defaults ZenDevHooks): play a typed request as if it had been dictated, for demo recordings.
	/// `isFollowUp`: as if heard in a follow-up window, right after a reply (Scripts/exit-test.sh).
	func inject(text: String, isInstant: Bool = false, isFollowUp: Bool = false) {
		if isInstant {
			// Scripted tests: no typing animation, so requests can land milliseconds apart.
			stopSpeaking()
			if case .listening = state { abortListening() }
			handleUtterance(text: text, mode: isFollowUp ? .followUp : .manual, isHandsFree: isFollowUp)
			return
		}
		stopSpeaking()
		hud.listening()
		let words = text.split(separator: " ").map(String.init)
		for i in words.indices {
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.7 + Double(i) * 0.16) { [weak self] in
				self?.hud.transcript(text: words[0...i].joined(separator: " "))
			}
		}
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.7 + Double(words.count) * 0.16 + 0.6) { [weak self] in
			self?.handleUtterance(text: text, mode: isFollowUp ? .followUp : .manual, isHandsFree: isFollowUp)
		}
	}

	// MARK: State helpers

	/// The × on the voice bar: stop if Zen is busy, otherwise just dismiss.
	private func closeFromHUD() {
		if hud.isConfirming {
			hud.model.onConfirm(false)
			return
		}
		switch state {
		case .listening(.dictation):
			abortListening()  // only the dictation, as with Esc: a task Zen is working on carries on
			endDictation()
		case .listening: cancelListening()
		case .thinking, .speaking: stopEverything()
		case .starting, .idle: dismissAtRest()
		}
	}

	/// Esc or × while Zen listens: what you're saying isn't sent, and nothing else ends. "Esc to finish" under a reply
	/// used to be "Stop": it stopped the request Zen was still working on, and dropped the replies and the requests
	/// that waited.
	private func cancelListening() {
		takeBackUnread { $0.mode.isForZen }  // a dictation before it is still pasted
		pendingFiles = []
		hud.model.attachments = []
		abortListening()
		goIdle(lingerSeconds: 0)
		if state == .thinking { showBar() }
	}

	/// The bar as Zen's state has it: after a card that was in front of it, or a listen that was taken back.
	private func showBar() {
		switch state {
		case .starting, .idle: hud.hide()
		case .thinking: hud.thinking(prompt: workingPrompt, isResumed: true)
		case .speaking: hud.speaking(reply: lastReplyText, prompt: replyPrompt)
		case .listening(let mode):
			guard let current = listening, current.isRevealed, !current.isFinishing else { return hud.hide() }
			switch mode {
			case .manual: hud.listening(status: current.isHandsFreeTalk ? "Hands-free" : "Listening")
			case .dictation(let target): hud.dictating(app: target.appName, isLocked: hud.model.isDictationLocked)
			case .followUp:
				let left = config.followUpSeconds - Date().timeIntervalSince(current.startedAt)
				hud.followUp(
					previousReply: lastReply, seconds: max(1, left), isAnswer: FollowUp.asksQuestion(lastReply))
			}
			let preview = current.previewText
			if !preview.isEmpty { hud.transcript(text: preview) }
		}
	}

	/// Esc or × with nothing going on but the bar: what you just said and is still being read is taken back, and a
	/// task's result being read out stops. Nothing else could silence that: it isn't a reply.
	private func dismissAtRest() {
		stopTestVoice()
		if let activeSeq = streamingVisualReply.seq {
			replies.dropped(seq: activeSeq)
			streamingVisualReply.clear(upTo: activeSeq)
			hud.hide()
			return
		}
		guard let latest = listening ?? unread.utterances.last else { return hud.hide() }
		Log.info(message: "taken back before it was sent")
		let isDictation = !latest.mode.isForZen
		takeBackUnread { _ in true }
		abortListening()
		dropEarlyStart()
		if isDictation {
			endDictation()
		} else {
			goIdle(lingerSeconds: 0)
			hud.hide()
		}
	}

	/// Silent mode turned on or off (from the menu or Settings).
	private func silentModeChanged() {
		let isSilent = config.isSilentMode
		if isSilent {
			stopTestVoice()
			MainActor.assumeIsolated { SketchSession.shared.switchToSilent() }
		}
		if isSilent, case .speaking = state {
			stopSpeaking()
			let linger = readingSeconds(text: lastReply)
			hud.replied(reply: lastReplyText, prompt: replyPrompt, hideAfter: linger)
			goIdle(lingerSeconds: linger)
		}
		if state == .idle {
			hud.notice(
				title: isSilent ? "Silent mode on" : "Silent mode off",
				detail: isSilent ? "Replies appear here without being spoken" : "Zen will speak its replies again",
				icon: isSilent ? "speaker.slash.fill" : "speaker.wave.2.fill", hideAfter: 1.8)
		}
		onStateChange?()
	}

	/// Where Zen rests between conversations: thinking only while you watch a request it's working on.
	private var workingState: State { brainTask == .working && isThreadShown ? .thinking : .idle }

	/// Not while you or Zen are talking: what happens meanwhile (a request sent for you, a menu choice) mustn't close
	/// the mic on you. The listen or the reply comes back here when it ends.
	private func goIdle(lingerSeconds: TimeInterval = 0.6) {
		guard !isHearingYou, speech == nil else { return }
		state = workingState
		// Replies and notices manage their own auto-dismiss timers.
		if state == .idle, !hud.model.phase.isSelfDismissing { hud.hide(after: lingerSeconds) }
	}

	/// Seconds to keep a reply on screen so it can be read.
	private func readingSeconds(text: String) -> TimeInterval {
		let words = text.split(separator: " ").count
		return min(45, max(3, Double(words) * 0.3))
	}

	/// Esc is only captured while Zen is busy or its voice bar is up, so it works normally in other
	/// apps otherwise.
	/// A quick command, unless you asked to be shown ("where do I turn on dark mode?" points; "turn on dark mode" acts).
	/// The time, the date and the battery are answers either way.
	private func guidedQuickCommand(text: String, isHandsFree: Bool = false) -> QuickCommand? {
		guard let command = QuickCommand.parse(text: text, isAnswering: isAnsweringZen, isHandsFree: isHandsFree)
		else { return nil }
		switch command {
		case .time, .date, .battery: return command
		default: return GuideIntent.classify(text, trust: config.trust.level) == .show ? nil : command
		}
	}

	private func updateEscKey() {
		let isWanted: Bool
		switch state {
		case .speaking, .thinking, .listening: isWanted = true
		case .starting, .idle:
			isWanted = hud.model.isVisible || MainActor.assumeIsolated { IslandState.shared.isActingOnScreen }
		}
		// A ring Zen is pointing with goes away on Esc too, except in an open menu: Esc is the menu's (it closes, and
		// the ring ends with it).
		let points = MainActor.assumeIsolated {
			(
				hasRing: PointSession.shared.isShowing, hasMenuRing: PointSession.shared.isInMenu,
				hasSketch: SketchSession.shared.isShowing
			)
		}
		let wantsEsc = (isWanted || points.hasRing || points.hasSketch) && !points.hasMenuRing
		if wantsEsc, escKey == nil {
			escKey = HotKey(keyCode: kVK_Escape, modifiers: 0) { [weak self] in self?.escapePressed() }
		} else if !wantsEsc {
			escKey = nil
		}
	}

	/// Return / Enter are only captured while you're with Zen, so they work normally in other apps the
	/// rest of the time.
	private func updateEnterKeys() {
		let isWanted: Bool
		var isWatching = hud.isConfirming
		var isForCard = false
		switch state {
		case .listening(.dictation): isWanted = false  // Enter belongs to the app you're dictating into
		case .listening(.followUp):
			isWatching = true
			isWanted = ReturnKey.sendsFollowUp(startedAt: listening?.startedAt ?? Date(), handsOnAt: HandsOn.lastAt())
		case .listening(.manual): isWanted = true
		case .starting, .idle, .thinking, .speaking:
			isForCard =
				hud.isConfirming
				&& returnKey.answersCard(handsOnAt: HandsOn.lastAt(), movedAt: FrontWatch.shared.movedAt)
			isWanted = isForCard
		}
		if hud.model.returnAllows != isForCard {
			hud.model.returnAllows = isForCard
			if hud.isConfirming {
				Log.info(message: "card: Return \(isForCard ? "answers it" : "goes to the app in front")")
			}
		}
		if isWanted != areEnterKeysWanted {
			areEnterKeysWanted = isWanted
			enterKeys =
				isWanted
				? [kVK_Return, kVK_ANSI_KeypadEnter].compactMap { key in
					HotKey(keyCode: key, modifiers: 0) { [weak self] in self?.enterPressed() }
				} : []
		}
		if isWatching, handsTimer == nil {
			let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in self?.updateEnterKeys() }
			RunLoop.main.add(timer, forMode: .common)
			handsTimer = timer
		} else if !isWatching, handsTimer != nil {
			handsTimer?.invalidate()
			handsTimer = nil
		}
	}

	/// Enter while listening sends what was said; with nothing said, it just closes the bar.
	private func enterPressed() {
		if hud.isConfirming, listening == nil {
			returnKey.wasWithZen()
			guard returnKey.hasBeenRead() else { return }  // the second press of two: for the card before this one
			hud.model.onConfirm(true)
			return
		}
		guard case .listening = state, let current = listening, !current.isFinishing else { return }
		if isPushToTalk { dictationKeys.reset() }
		finishListening()
	}

	/// Esc while Zen talks silences it and leaves the reply on screen; Esc again closes it.
	/// While it listens or works, Esc stops everything.
	private func escapePressed() {
		// Esc clears a ring or sketch first; the rest of what Esc does (stopping a reply…) still happens.
		let clearedOverlay = MainActor.assumeIsolated {
			let hadRing = PointSession.shared.receive(.escape) != nil
			let hadSketch = SketchSession.shared.receive(.escape) != nil
			return hadRing || hadSketch
		}
		if clearedOverlay, case .idle = state, !hud.isConfirming { return }
		if hud.isConfirming {
			hud.model.onConfirm(false)
			return
		}
		switch state {
		case .speaking:
			stopSpeaking()
			hud.replied(reply: lastReplyText, prompt: replyPrompt, hideAfter: readingSeconds(text: lastReply) + 2)
			goIdle()
		case .listening(.dictation):
			abortListening()  // only the dictation: a task Zen is working on carries on
			endDictation()
		case .listening:
			cancelListening()
		case .thinking:
			stopEverything()
		case .starting, .idle:
			// Zen is using your screen out of sight: Esc stops whatever is, as the notice says, and nothing more of it is
			// done (FOUNDATION-PLAN §4).
			let whom = EscapeStop.whom(
				isWorking: brainTask == .working, isCardOpen: hud.model.isVisible && hud.model.phase != .notice,
				tasks: tasks.map(\.job), usedAt: screenUsedAt, within: GlowSchedule.thinkingSeconds)
			guard !whom.isNobody else { return dismissAtRest() }
			let who = (whom.isYours ? ["your request"] : []) + whom.jobs.map { "task \($0)" }
			Log.info(message: "esc: stops \(who.joined(separator: ", "))")
			if whom.isYours { stopEverything() }
			stop(tasks: whom.jobs)
		}
	}

	/// The mic's audio (16 kHz PCM), from any thread: kept a few seconds, sent to the listen, and to Silero. While Zen
	/// listens, without the Mac's own sound first (`LiveEcho`). `endHost`: when its last sample was captured (host
	/// clock seconds; 0 for a file standing in for the mic).
	private func receive(pcm captured: Data, endHost: Double = 0) {
		audioQueue.async { self.deliver(self.liveEcho.process(captured, endHost: endHost)) }
	}

	/// The mic's audio as Zen should hear it, to whatever listens (on the audio queue).
	private func deliver(_ data: Data) {
		guard !data.isEmpty else { return }
		ring.append(data)
		if ring.count > ringCapacity { ring.removeFirst(ring.count - ringCapacity) }
		audioTarget?.send(pcm: data)
		voice.feed(pcm: data)
	}

	// MARK: Microphone lifecycle

	private var isMicNeeded: Bool {
		guard testFeed == nil else { return false }  // a file stands in for the mic
		switch state {
		case .listening: return true
		case .speaking: return isBargeInArmed || isHeadsetMicKept
		case .idle, .thinking:
			return tailing != nil || (headsetMicHeldUntil ?? .distantPast) > Date() || isWakeMicWanted
		case .starting: return false
		}
	}

	/// At rest, the mic is open for "Hey Zen". Never while Zen speaks: it would hear itself.
	private var isWakeMicWanted: Bool {
		switch state {
		case .idle, .thinking: return wakeStatus.isListening
		case .starting, .listening, .speaking: return false
		}
	}

	/// Keeps a Bluetooth headset's mic open until the reply (see `headsetMicHeldUntil`), or lets it go.
	private func holdHeadsetMic(_ isHeld: Bool) {
		guard isHeld else {
			guard headsetMicHeldUntil != nil else { return }
			headsetMicHeldUntil = nil
			updateMic()
			return
		}
		let until = Date().addingTimeInterval(Constants.headsetMicHoldSeconds)
		headsetMicHeldUntil = until
		DispatchQueue.main.asyncAfter(deadline: .now() + Constants.headsetMicHoldSeconds + 0.1) { [weak self] in
			guard let self, self.headsetMicHeldUntil == until else { return }
			self.headsetMicHeldUntil = nil
			self.updateMic()
		}
	}

	private func applyDucking(config: Config) {
		ducker.behavior = config.otherAudio
		ducker.level = Float(config.otherAudioLevel)
	}

	/// Other apps go quiet while Zen listens or speaks, and stay down while it works on what you just said, so the
	/// music doesn't come up between your question and its answer (for a while: long work lets it back up).
	private func updateDucking() {
		let isTalking: Bool
		var isListening = false
		switch state {
		case .listening:
			isTalking = listening?.isRevealed ?? true
			isListening = true
		case .speaking: isTalking = true
		case .starting, .idle, .thinking: isTalking = false
		}
		// From a listen's first moment, before other audio is lowered (the island shows a moment later): what the
		// speakers play is recorded, and taken out of what the mic hears (docs/zen/HEARING-THE-MAC.md).
		ducker.setFollowing(isListening)
		// Without System Audio Recording there's no tap to wait for: the mic goes on as it is.
		let isEchoWanted = isListening && SystemAudioAccess.status() == .granted
		audioQueue.async { self.liveEcho.isWanted = isEchoWanted }
		let isReplyComing =
			brainTask == .working && leaveAfterSeq != requestSeq && !config.isSilentMode
			&& Date().timeIntervalSince(lastSentAt) < Constants.duckWhileWorkingSeconds
		ducker.setDucked(
			isDucked: isTalking || isPlayingSample,
			holdSeconds: isReplyComing
				? Constants.duckWhileWorkingSeconds - Date().timeIntervalSince(lastSentAt) : AudioDucker.holdSeconds)
	}

	/// Lowering other apps needs System Audio Recording. A Mac that never had it asked for it is asked now (macOS shows
	/// its prompt once); one that had it before Zen's signature changed (1.0.10), or said no, is shown where to turn it
	/// on. Once a launch.
	private func askForSystemAudio(status: SystemAudioAccess.Status) {
		guard config.hasCompletedOnboarding else { return }
		if status == .unknown {
			Log.info(message: "ducking: asking for System Audio Recording")
			SystemAudioAccess.request()
			return
		}
		hud.notice(
			title: "Zen can't turn other apps down", detail: "Allow System Audio Recording for PixelZen",
			icon: "speaker.wave.2",
			action: HUDAction(title: "Open Settings") { MacPermission.systemAudio.openSettings() },
			hideAfter: 6)
	}

	private func updateMic() {
		voice.isQuietSkipped = isWakeMicWanted && listening == nil && speech == nil
		guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
		// Open only for "Hey Zen": its own mic (never a headset's, unless allowed). Open for anything else, the mic
		// it already has carries on: a listen begun at rest keeps the audio from before it.
		let wakeInput: String?
		if isWakeMicWanted, tailing == nil, (headsetMicHeldUntil ?? .distantPast) <= Date(),
			case .use(let input) = wakeMic
		{
			wakeInput = input
		} else {
			wakeInput = nil
		}
		// The mic a turn used (headphones, say) is swapped for the wake word's own once the turn is over. The
		// same device under another name (the default input is the built-in mic) is kept open.
		if isMicNeeded, audio.isRunning, let wakeInput,
			let target = AudioCapture.target(choice: wakeInput, avoiding: wakeAvoids), target != audio.device
		{
			let name = AudioCapture.displayName(AudioCapture.name(of: target)) ?? "another mic"
			Log.info(message: "wake: switching to \(name)")
			audio.stop()
		}
		// Open for a talk now (it may be the mic "Hey Zen" had): every silent mic is left out, so one found silent
		// earlier gives way at once rather than after another 2.5 s of nothing.
		if isMicNeeded, audio.isRunning, wakeInput == nil { audio.avoid(deadMics.uids()) }
		if isMicNeeded, !audio.isRunning {
			if let wakeInput { audio.preferredInput = wakeInput }
			audio.avoid(wakeInput == nil ? deadMics.uids() : wakeAvoids)  // the half hour may be up
			audioQueue.sync { ring.removeAll() }
			do {
				try audio.start()
			} catch {
				Log.info(message: "audio: start failed: \(error)")
				// Out of this state's didSet, so the change to idle runs its own updates.
				DispatchQueue.main.async { [weak self] in
					guard let self, case .listening = self.state else { return }
					self.abortListening()
					self.goIdle()
					self.hud.error(title: "Couldn't start microphone", detail: error.localizedDescription)
				}
			}
		} else if !isMicNeeded, audio.isRunning {
			audio.stop()
			audio.preferredInput = config.microphone  // back from the built-in mic used to talk over Zen
			Log.info(message: "audio: mic released")
		}
	}

	/// Capture stopped by itself: the mic couldn't be opened, sent nothing, kept switching, or went away.
	private func microphoneFailed(_ failure: AudioCapture.Failure) {
		// A mic that couldn't be opened or sent nothing at all is as dead as one sending zeros: the next one hears you.
		var isDead = false
		switch failure {
		case .couldNotOpen, .noAudio: isDead = true
		case .unstable, .lost: break
		}
		let name = audio.inputName ?? "Your microphone"
		if listening == nil, isWakeMicWanted {
			let isChosen = AudioCapture.resolve(choice: config.microphone) == audio.lastDevice
			if isDead, !isChosen, switchFromDeadMic(device: audio.lastDevice) != nil {
				updateWake()  // opens the next one
				return
			}
			Log.info(message: "wake: the mic stopped (\(failure)); trying again in a minute")
			wakeMicTroubleUntil = Date().addingTimeInterval(60)
			// One that opened but sent nothing at all is as silent as one sending zeros; one that couldn't open stopped.
			if case .noAudio = failure { isWakeMicSilent = true } else { isWakeMicSilent = false }
			updateWake()
			return
		}
		guard case .listening = state, let current = listening else { return }
		if isDead, let next = switchFromDeadMic(device: audio.lastDevice), (try? audio.start()) != nil {
			current.micSwitchedAt = Date()
			current.lastChangeAt = Date()
			if current.mode != .followUp {
				hud.model.status = "Listening with \(next)"
				hud.model.micNote = "\(name) isn't sending audio, so I'm listening with \(next). Go ahead."
			}
			return
		}
		Log.info(message: "audio: listening stopped: \(failure)")
		let mode = current.mode
		abortListening()
		goIdle()
		guard mode != .followUp else { return }  // nobody asked to talk: stay quiet
		let label: String
		let text: String
		switch failure {
		case .couldNotOpen(let name, let reason):
			label = "Couldn't open \(name)"
			text = "macOS wouldn't start it (\(reason)). Try again, or pick another mic."
		case .noAudio(let name):
			label = "\(name) isn't sending audio"
			text = "It opened but nothing came through, even after reopening it. Try again, or pick another mic."
		case .unstable(let name):
			label = "\(name) keeps switching"
			text =
				"Bluetooth headsets can do this while they change modes. Try again, or pick the built-in microphone."
		case .lost:
			label = "No microphone"
			text = "The mic went away and there's no other one. Plug one in, connect your headphones, or open the lid."
		}
		hud.moment(
			HUDMoment(
				label: label, labelColor: ZenColor.warn, text: text,
				primary: HUDAction(title: "Try again") { [weak self] in
					self?.hud.hide()
					self?.talkNow()
				},
				secondary: HUDAction(title: "Choose mic") { [weak self] in
					self?.hud.hide()
					self?.onChooseMicrophone?()
				}))
	}

	// MARK: Listening

	/// "Choose mic" on a microphone warning: the app offers the inputs to pick from.
	var onChooseMicrophone: (() -> Void)?

	/// Before Zen listens: is there a microphone it may use? Says what's wrong, with the fix, when not.
	private enum MicBlock {
		case problem(Problem)
		case card(HUDMoment)
	}

	private func microphoneProblem() -> MicBlock? {
		switch AVCaptureDevice.authorizationStatus(for: .audio) {
		case .authorized: break
		case .notDetermined: return nil  // macOS asks as the mic opens
		case .denied, .restricted: return .problem(.permission(.microphone, .needed))
		@unknown default: break
		}
		if !AudioCapture.hasInputDevice {
			return .card(
				HUDMoment(
					label: "No microphone", labelColor: ZenColor.warn,
					text:
						"There's no mic I can listen with. Plug one in, connect your headphones, or open the laptop's lid.",
					primary: HUDAction(title: "Choose mic") { [weak self] in
						self?.hud.hide()
						self?.onChooseMicrophone?()
					},
					secondary: HUDAction(title: "OK") { [weak self] in self?.hud.hide() }))
		}
		// A mic exists but can't hear: headphones playing sound without their mic, or the lid closed.
		if let trouble = MicrophoneCheck.quick(chosen: AudioCapture.resolve(choice: config.microphone)) {
			Log.info(message: "audio: no mic can hear: \(trouble)")
			refineMicTrouble()
			return .card(moment(for: trouble))
		}
		return nil
	}

	/// Asks Bluetooth, off the main thread, whether headphones could fix it (connected for sound only, or paired
	/// and off), and swaps the card shown for one with a Connect button if so.
	private func refineMicTrouble() {
		let chosen = AudioCapture.resolve(choice: config.microphone)
		Task.detached(priority: .userInitiated) { [weak self] in
			guard let trouble = MicrophoneCheck.current(chosen: chosen) else { return }
			switch trouble {
			case .headsetSoundOnly, .headsetDisconnected: break
			case .lidClosed: return  // what's already shown
			}
			await MainActor.run {
				guard let self, self.hud.model.moment?.key == "mic-trouble" else { return }
				Log.info(message: "audio: \(trouble)")
				self.hud.moment(self.moment(for: trouble))
			}
		}
	}

	/// Tagged so the Bluetooth check can replace it while it's still up (and nothing else).
	private func moment(for trouble: MicrophoneCheck.Trouble) -> HUDMoment {
		var moment = troubleMoment(trouble)
		moment.key = "mic-trouble"
		return moment
	}

	private func troubleMoment(_ trouble: MicrophoneCheck.Trouble) -> HUDMoment {
		switch trouble {
		case .headsetSoundOnly(let headset):
			return HUDMoment(
				label: "\(headset.name) has no mic yet", labelColor: ZenColor.warn,
				text:
					"They're connected for sound only, so macOS hasn't switched their microphone on. Reconnecting them does it.",
				primary: HUDAction(title: "Reconnect") { [weak self] in self?.reconnect(headset) },
				secondary: HUDAction(title: "Choose mic") { [weak self] in
					self?.hud.hide()
					self?.onChooseMicrophone?()
				})
		case .headsetDisconnected(let headset):
			return HUDMoment(
				label: "\(headset.name) aren't connected", labelColor: ZenColor.warn,
				text:
					"The MacBook's own mic is off while its lid is closed. Connect your headphones and I'll listen through them.",
				primary: HUDAction(title: "Connect") { [weak self] in self?.reconnect(headset) },
				secondary: HUDAction(title: "Choose mic") { [weak self] in
					self?.hud.hide()
					self?.onChooseMicrophone?()
				})
		case .lidClosed:
			return HUDMoment(
				label: "No microphone", labelColor: ZenColor.warn,
				text:
					"The MacBook's own mic is off while its lid is closed. Open the lid, plug in a mic, or connect headphones with one.",
				primary: HUDAction(title: "Choose mic") { [weak self] in
					self?.hud.hide()
					self?.onChooseMicrophone?()
				},
				secondary: HUDAction(title: "OK") { [weak self] in self?.hud.hide() })
		}
	}

	/// Reconnects the headphones so macOS brings their mic up, then listens: you were about to talk. (Also the dev
	/// hook "connectHeadset", so the button's path can be checked on real headphones.)
	func reconnect(_ headset: MicrophoneCheck.SoundOnlyHeadset) {
		hud.notice(
			title: "Connecting \(headset.name)…", detail: "Sound may drop out for a few seconds", icon: "headphones",
			hideAfter: 45)
		let stops = stopCount
		Task { @MainActor [weak self] in
			let outcome = await BluetoothHeadset.reconnect(address: headset.address)
			guard let self else { return }
			// Connecting takes several seconds. Stopped meanwhile, paused, or busy with something you typed: the mic stays
			// shut, and a reply isn't cut off.
			guard self.stopCount == stops, !self.isPaused, self.state == .idle else { return }
			switch outcome {
			case .micUp:
				self.hud.notice(
					title: "\(headset.name)'s mic is on", detail: "Go ahead, I'm listening", icon: "headphones",
					hideAfter: 1.2)
				try? await Task.sleep(nanoseconds: 1_200_000_000)
				guard self.stopCount == stops, self.state == .idle else { return }
				self.talkNow()
			case .notConnected:
				self.hud.moment(
					HUDMoment(
						label: "\(headset.name) didn't connect", labelColor: ZenColor.warn,
						text:
							"They may be off, out of range, or busy with your phone. Connect them from the Bluetooth menu, or try again.",
						primary: HUDAction(title: "Try again") { [weak self] in self?.reconnect(headset) },
						secondary: HUDAction(title: "Bluetooth Settings") { [weak self] in
							self?.hud.hide()
							NSWorkspace.shared.open(
								URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
						}))
			case .soundOnly:
				self.hud.moment(
					HUDMoment(
						label: "Still no mic on \(headset.name)", labelColor: ZenColor.warn,
						text:
							"They're connected for sound only. If they're also connected to your phone, disconnect them there, then try again.",
						primary: HUDAction(title: "Try again") { [weak self] in self?.reconnect(headset) },
						secondary: HUDAction(title: "Bluetooth Settings") { [weak self] in
							self?.hud.hide()
							NSWorkspace.shared.open(
								URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
						}))
			}
		}
	}

	/// The mic you picked in Settings isn't connected: Zen uses the system's, and says so once.
	private var hasNoticedMissingMic = false

	/// The mic is open and sending exact digital silence (muted, a disabled built-in mic with the lid closed, a
	/// virtual device with nothing playing into it): stop listening and say which one, with the fix. A mic that sends
	/// nothing at all is `microphoneFailed(.noAudio)`; a quiet room is neither.
	private func microphoneIsSilent() {
		guard let current = listening else { return }
		let name = audio.inputName ?? "Your microphone"
		if let next = switchFromDeadMic() {
			// The listen goes on with the other mic: its time starts again, and it says which mic hears you.
			current.micSwitchedAt = Date()
			current.lastChangeAt = Date()
			if current.mode != .followUp {
				hud.model.status = "Listening with \(next)"
				hud.model.micNote = "\(name) sends no sound, so I'm listening with \(next). Go ahead."
			}
			return
		}
		Log.info(message: "audio: \(name) sent only silence")
		let mode = current.mode
		abortListening()
		goIdle()
		guard mode != .followUp else { return }  // nobody asked to talk: stay quiet
		if let trouble = MicrophoneCheck.quick(chosen: AudioCapture.resolve(choice: config.microphone)) {
			hud.moment(moment(for: trouble))
			refineMicTrouble()
			return
		}
		let device = MicrophoneCheck.listeningMicNow(chosen: AudioCapture.resolve(choice: config.microphone))
		show(
			problem: .silentMic(
				name: name, isTurnedDown: device.map { MicrophoneCheck.isTurnedDown(device: $0) } ?? false))
	}

	/// The open mic sends only digital silence (FOUNDATION-PLAN §9): it's left out for a while (`DeadMics`), as if
	/// unplugged, and capture moves to the next mic that could hear you. Returns that one's name; nil when there's none
	/// (then the card says what's wrong).
	private func switchFromDeadMic(device: AudioDeviceID? = nil) -> String? {
		// Turned down in Sound settings isn't dead: its card says so, with the setting (another mic would hide it).
		guard let device = device ?? audio.device, !MicrophoneCheck.isTurnedDown(device: device),
			let uid = AudioCapture.uid(of: device),
			let next = CapturePlan.fallback(
				from: uid, choice: audio.preferredInput, devices: MicrophoneCheck.devices(),
				defaultInput: AudioCapture.defaultInputDevice(), isLidClosed: MicrophoneCheck.isLidClosed,
				avoiding: deadMics.uids())
		else { return nil }
		let name = audio.inputName ?? "Your microphone"
		let nextName = AudioCapture.displayName(AudioCapture.name(of: next)) ?? "another mic"
		deadMics.mark(uid: uid)
		Log.info(message: "audio: \(name) sent only silence; listening with \(nextName) instead")
		audio.avoid(deadMics.uids())
		return nextName
	}

	/// `isBargeIn`: you started talking over Zen. The mic is already open and hearing you, so the last moment of
	/// audio (from before Zen stopped) is part of what you said.
	/// Where a listen begun by "Hey Zen" starts: `from` is how far back its audio goes (the ring keeps it).
	private struct WakeStart {
		let from: Date
		/// "Hey Zen" and a pause: the request is still to come.
		let isAwaitingRequest: Bool
		/// Found inside talk going on (`Listening.isInTalk`).
		var isInTalk = false
	}

	private func beginListening(
		mode: ListenMode, isRevealDelayed: Bool = false, isBargeIn: Bool = false, echoOf: String? = nil,
		wake: WakeStart? = nil
	) {
		spokenConfirmationID = nil
		// Paused, or no license: the mic stays off, whatever asked for it (the follow-up after a task's result…).
		guard !isPaused || testFeed != nil else {
			endListeningSession()
			goIdle()
			return
		}
		// A task's result or a step being read out would be heard as you, and talk over you.
		if isPlayingSample { speaker.stop() }
		keepWhatIsBeingRead()
		// A mic that's already open and hearing ("Hey Zen" keeps one open) needs no check that some mic can hear.
		let isHearing = (audio.isRunning && audio.signal == .live) || testFeed != nil
		if !isBargeIn, !isHearing, let block = microphoneProblem() {
			endListeningSession()
			goIdle()
			if mode != .followUp {
				switch block {
				case .problem(let problem): show(problem: problem)
				case .card(let card): hud.moment(card)
				}
			}
			return
		}
		if let chosen = config.microphone, AudioCapture.resolve(choice: chosen) == nil, !hasNoticedMissingMic {
			hasNoticedMissingMic = true
			hud.notice(
				title: "Your chosen mic isn't connected", detail: "Listening with the system's microphone instead",
				icon: "mic.slash", hideAfter: 2.5)
		}
		// Said over Zen's reply, "yes" answers that, not a card about something else.
		if case .manual = mode, !isBargeIn, config.trust.isAnswerByVoiceEnabled {
			spokenConfirmationID = confirmations.first?.id
		}
		endListeningSession()
		if let activeSeq = streamingVisualReply.seq { streamingVisualReply.clear(upTo: activeSeq) }
		let provider = SpeechToTextProviders.active(config: config)
		let session = provider.makeSession(config: config)
		let current = Listening(
			mode: mode, session: session,
			startedAt: isBargeIn ? Date().addingTimeInterval(-Constants.bargeInPreRollSeconds) : wake?.from ?? Date())
		current.isHeldTalkKey = isPushToTalk
		current.isWake = wake != nil
		current.isAwaitingRequest = wake?.isAwaitingRequest ?? false
		current.isInTalk = wake?.isInTalk ?? false
		current.isBargeIn = isBargeIn
		current.echoOf = echoOf
		current.answers = spokenConfirmationID
		// Still talking after "Hey Zen": Silero keeps what it has heard, so the pause that ends the turn is measured
		// from your real last word.
		if !isBargeIn, wake.map({ $0.isAwaitingRequest }) ?? true {
			voice.reset()
			audioQueue.async { self.voice.clearAudio() }
		}
		if case .dictation = mode { current.isRevealed = false }
		if isRevealDelayed { current.isRevealed = false }
		listening = current
		if mode.isForZen {
			let captureContext = { [weak self, weak current] in
				guard let self, let current, self.isWanted(current), current.mode.isForZen else { return }
				self.readContext { [weak current] context in
					guard let current, current.mode.isForZen else { return }
					current.context = context
				}
			}
			if isRevealDelayed, config.dictation.usesShiftChord {
				DispatchQueue.main.asyncAfter(deadline: .now() + DictationGesture.tapSeconds) { captureContext() }
			} else {
				captureContext()
			}
		}
		hud.model.attachments = pendingFiles
		state = .listening(mode)  // opens the mic

		switch mode {
		case .followUp:
			hud.followUp(
				previousReply: lastReply, seconds: config.followUpSeconds, isAnswer: FollowUp.asksQuestion(lastReply))
		case .manual where isRevealDelayed, .dictation:
			// A quick shortcut (fn-Delete, ⌥C) is dropped, so it mustn't flash the island first.
			DispatchQueue.main.asyncAfter(deadline: .now() + Constants.dictationRevealSeconds) {
				[weak self, weak current] in
				guard let self, let current, current === self.listening, !current.isFinishing, !current.isRevealed
				else {
					return
				}
				current.isRevealed = true
				if case .dictation(let target) = current.mode {
					self.hud.dictating(app: target.appName, isLocked: false)
					self.chimeForDictationStart(current)
				} else {
					self.hud.listening(status: "Listening")
					Haptics.tap(.alignment)
				}
				let preview = current.previewText
				if !preview.isEmpty { self.hud.transcript(text: preview) }
				self.updateDucking()
			}
		case .manual:
			hud.listening()
			Haptics.tap(.alignment)
		}

		session.onTranscript = { [weak self, weak current] transcript in
			guard let self, let current, self.isWanted(current) else { return }
			if transcript.isFinal {
				current.segments.append(transcript.text)
				current.interim = ""
			} else {
				current.interim = transcript.text
			}
			guard current === self.listening else { return }
			current.lastChangeAt = Date()
			if self.isPushToTalk, !current.rawText.isEmpty { self.dictationKeys.noteTalkWords() }  // ⌃ won't brush now
			let shown = current.previewText
			guard !shown.isEmpty, current.isRevealed else { return }
			if current.isFinishing {
				self.hud.heard(text: shown)  // the mic is off: the bar doesn't say it's listening
			} else {
				self.hud.transcript(text: shown)
			}
		}
		session.onError = { [weak self, weak current] problem in
			guard let self, let current, self.isWanted(current) else { return }
			Log.info(message: "stt error: \(problem.title): \(problem.detail)")
			if provider.id == .claude, problem.isOutage { SpeechToTextOutage.record(problem: problem) }
			if provider.id == .claude {
				Task { @MainActor in ServiceHealth.shared.report(item: .speechToText, problem: problem) }
			}
			guard current.rawText.isEmpty else { return }
			guard current === self.listening else {
				// You're saying the next thing: it's said once you're done.
				self.takeBackUnread { $0 === current }
				self.deliver(background: .trouble(title: problem.title, detail: problem.detail))
				return
			}
			self.abortListening()
			self.goIdle()
			let hasFallback =
				provider.id == .claude && problem.isOutage
				&& SpeechToTextProviders.active(config: self.config).id != .claude
			self.hud.error(
				title: problem.title,
				detail: hasFallback ? "Hold fn to try again: Zen will listen with OpenAI for now." : problem.detail)
		}

		Task { @MainActor [weak self] in
			let token: String?
			switch provider.credential {
			case .claudeSubscription: token = await ClaudeAuth.accessToken(isUserAction: true)
			case .none, .apiKey: token = nil
			}
			guard let self, current === self.listening else { return }
			if provider.credential == .claudeSubscription, token == nil {
				self.abortListening()
				self.goIdle()
				self.hud.error(
					title: "Not signed in to Claude Code",
					detail: "Sign in from Settings → AI, or run `claude auth login` in Terminal.")
				return
			}
			session.start(claudeToken: token)
			self.audioQueue.async {
				// Send what was captured while connecting.
				let elapsed =
					Int(Date().timeIntervalSince(current.startedAt) * Double(Constants.micBytesPerSecond)) & ~1
				let bytes = min(self.ring.count, elapsed)
				if bytes > 0 { session.send(pcm: self.ring.suffix(bytes)) }
				self.audioTarget = session
			}
		}

		current.tick = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
			self?.checkEndOfSpeech()
		}
	}

	private func checkEndOfSpeech() {
		guard let current = listening, !current.isFinishing else { return }
		// Real mics always pick up some room noise; a dead or muted one sends exact zeros (`SignalMeter`).
		// Judged from the latest (re)start of the mic, not from when you began: a restart reopens it from nothing.
		// Bluetooth headphones get longer: they switch into headset mode first, and send silence until they have.
		let grace = audio.isBluetoothInput ? Constants.bluetoothMicGrace : 2.5
		let since = max(current.startedAt, audio.lastStartedAt, current.micSwitchedAt)
		if audio.isRunning, audio.signal == .digitalSilence, current.commandText.isEmpty,
			Date().timeIntervalSince(since) > grace
		{
			microphoneIsSilent()
			return
		}
		if !current.session.isStreamingInterim, Double(audio.level) > Constants.batchSpeechLevel,
			Date() > current.ignoresLevelUntil
		{
			current.lastChangeAt = Date()
			if !current.hasHeardSpeech {
				current.hasHeardSpeech = true
				if current.isRevealed { hud.transcript(text: "…") }
			}
		}
		let silenceSeconds = Date().timeIntervalSince(current.lastChangeAt)
		// Words in the live preview, or in Parakeet's read of a pause (it covers everything said so far).
		let hasWords = !current.commandText.isEmpty || !(current.pauseRead?.text.isEmpty ?? true)
		let hasCommand = hasWords || current.hasHeardSpeech
		// Parakeet reads each pause (docs/zen/CUT-OFF-PLAN.md): its words say whether you finished the sentence, and
		// whether there were words at all.
		let reader = pauseReader(for: current)
		// Silero alone can mistake a sound for speech (headphones switching into call mode, a cough). Without Parakeet's
		// read it ends a turn only once there are live words, or (none to go by) at least half a second of speech. With
		// it, half a second of speech is enough to ask Parakeet, whose words decide.
		let hasSpoken =
			reader == nil && current.session.isStreamingInterim
			? !current.commandText.isEmpty
			: hasCommand || voice.speechSeconds >= Constants.minSpeechSeconds
		let noSpeechTimeout: Double
		switch current.mode {
		case .followUp: noSpeechTimeout = config.followUpSeconds
		case .manual where current.isBargeIn: noSpeechTimeout = Constants.cutInNoWordsSeconds
		case .manual: noSpeechTimeout = current.isWake ? config.followUpSeconds : Constants.manualNoSpeechTimeout
		case .dictation: noSpeechTimeout = Constants.maxUtteranceSeconds  // you decide when it ends
		}
		// Hands off the key (a follow-up, or talking from the menu): once you've said something, a pause sends it.
		// Holding the talk key sends on release instead, and dictation ends when you say so.
		let isHandsOff: Bool
		switch current.mode {
		case .followUp: isHandsOff = true
		case .manual: isHandsOff = !isPushToTalk
		case .dictation: isHandsOff = false
		}
		// Hands-free turns end when Silero hears you stop: a short pause after a finished sentence, longer when you
		// stopped mid-sentence or trail off. Without Silero (still loading), when the live words or the mic level have
		// been quiet a while.
		let isFinished: Bool
		if isHandsOff, VoiceActivity.isAvailable, hasSpoken, let lastSpeech = voice.lastSpeechAt {
			let silence = voice.isSpeech ? 0 : Date().timeIntervalSince(lastSpeech)
			// You just talked over Zen: it stopped mid-sentence, and people pause to find their words then ("Check
			// you…" went out on 1 Dec, for "check my emails").
			let base =
				current.isBargeIn
				? max(config.pauseBeforeSending, Constants.cutInPauseSeconds) : config.pauseBeforeSending
			if let read = current.pauseRead, read.lastSpeech == lastSpeech {
				// No words in it: a sound. The live words (if any) get the longer wait; nothing at all times out.
				isFinished =
					read.text.isEmpty
					? hasCommand && silence >= max(base, Constants.unfinishedPauseSeconds)
					: EndOfSpeech.isDone(
						hasHeardSpeech: true, silence: silence, transcript: read.text, base: base, isPunctuated: true)
			} else if reader != nil, silence < base + Constants.pauseReadWaitSeconds {
				isFinished = false  // Parakeet's read is on its way
			} else {
				// No read (Parakeet still loading, or slow): the live words, as before.
				let hasWords = !current.session.isStreamingInterim || !current.commandText.isEmpty
				isFinished =
					hasWords
					&& EndOfSpeech.isDone(
						hasHeardSpeech: true, silence: silence, transcript: current.rawText, base: base)
			}
		} else {
			isFinished =
				hasCommand && isHandsOff
				&& silenceSeconds > max(config.pauseBeforeSending, Constants.levelPauseSeconds)
		}
		// You talked on after an early start: drop it now rather than at the end.
		if let early = earlyStart, voice.isSpeech, (voice.lastSpeechAt ?? .distantPast) > early.sentAt {
			earlyStart = nil
			abandonEarly(early)
		}
		// A pause: Parakeet reads what you've said so far. A finished sentence may go out early from there.
		if !isFinished, let reader, hasSpoken, !current.isReadingPause, !voice.isSpeech,
			let lastSpeech = voice.lastSpeechAt, current.pauseRead?.lastSpeech != lastSpeech,
			Date().timeIntervalSince(lastSpeech) >= Constants.earlyStartPauseSeconds
		{
			readPause(current: current, session: reader, lastSpeech: lastSpeech)
		}
		if isFinished {
			finishListening(isAfterPause: true)
		} else if !hasCommand, silenceSeconds > noSpeechTimeout, !pendingFiles.isEmpty, current.mode.isForZen {
			finishListening(isAfterPause: true)  // nothing said, but files were dropped: they go on their own
		} else if !hasCommand, !voice.isSpeech, silenceSeconds > noSpeechTimeout,
			// After a cut-in, quiet by Silero too: you may be talking with no live words yet.
			!current.isBargeIn || Date().timeIntervalSince(voice.lastSpeechAt ?? .distantPast) > noSpeechTimeout
		{
			let mode = current.mode
			Log.info(
				message:
					"listening: no speech in \(Int(noSpeechTimeout)) s (signal \(audio.signal), live words \(current.session.isStreamingInterim))"
			)
			if current.isWake { Log.info(message: "wake: dismissed (nothing followed)") }
			// You cut Zen off and nothing followed (it may have heard itself): it carries on from where you stopped
			// hearing it, rather than drop the rest of the reply.
			if current.isBargeIn, let interrupted = interruptedReply, !interrupted.unheard.isEmpty, pendingFiles.isEmpty
			{
				abortListening()
				interruptedReply = nil
				pausedReply = nil
				Log.info(message: "barge-in: nothing said after cutting in; carrying on")
				noteFalseCutIn()
				speak(text: interrupted.unheard, then: .followUp)
				return
			}
			abortListening()
			if mode == .followUp {
				// Nobody followed up: settle back to showing the reply, then fade out.
				hud.replied(reply: lastReplyText, prompt: replyPrompt, hideAfter: 2.5)
			}
			goIdle()
		} else if Date().timeIntervalSince(current.startedAt) > Constants.maxUtteranceSeconds {
			finishListening()
		}
	}

	/// `isAfterPause`: it ends because you stopped talking, not with a key.
	private func finishListening(isAfterPause: Bool = false) {
		guard let current = listening, !current.isFinishing else { return }
		// Ended some other way than letting go of ⌥⌘ (the longest listen, a pause): the ring goes, nothing shown.
		if current.isShowing, showZen.map({ sz in MainActor.assumeIsolated { sz.isRevealed } }) == true {
			cancelShow(.key)
		}
		isPushToTalk = false
		current.isFinishing = true
		if current.isTest {
			Log.info(
				message: String(
					format: "hear test: ended after %.1f s (%@; %.1f s of speech, live words \"%@\")",
					Date().timeIntervalSince(current.startedAt), isAfterPause ? "a pause" : "the key",
					voice.speechSeconds, current.rawText))
		}
		// When you actually stopped talking (before the pause, or before letting go of the key).
		let lastSpeech = voice.isSpeech ? Date() : (voice.lastSpeechAt ?? current.lastChangeAt)
		current.spokeAt = max(lastSpeech, current.startedAt)
		current.endedAt = Date()
		current.tick?.invalidate()
		current.tick = nil
		let tail = LastWord.tailSeconds(
			isTalking: !isAfterPause && (voice.isSpeech || Double(audio.level) > Constants.batchSpeechLevel),
			isBluetooth: audio.isBluetoothInput,
			isOnMic: audio.isRunning && testFeed == nil && current.injected == nil)
		if tail > 0 { tailing = current } else { endAudio(of: current) }
		// Done capturing: release the mic while the transcript is finalized. A headset's mic stays open until the reply
		// instead: letting go switches the headset out of call mode, the switch can land mid-reply, and a follow-up
		// switches it back. You can talk over the reply too.
		if current.mode.isForZen, audio.isRunning, audio.isBluetoothInput { holdHeadsetMic(true) }
		state = workingState
		if case .dictation(let target) = current.mode {
			hud.transcribingDictation(text: current.previewText, app: target.appName)
		} else if current.session.isStreamingInterim {
			hud.thinking(prompt: current.rawText)
		} else {
			hud.transcribing(text: current.previewText)
		}
		// No live words, and Parakeet is still loading (just after launch): the wait is for the model.
		if current.session is ParakeetSession, !current.session.isStreamingInterim, !ParakeetEngine.isReady {
			hud.model.status = "Loading speech model"
		}
		current.session.onFinished = { [weak self, weak current] in
			guard let self, let current, current.readAt == nil, self.isWanted(current) else { return }
			current.readAt = Date()
			let isLatest = current === self.listening
			// "Hey Zen…" and nothing else came through (said slowly, or the live words missed it): listen on for the
			// request, from when the turn was judged over, rather than giving up.
			if isLatest, current.isWake, !current.isAwaitingRequest, current.commandText.isEmpty,
				self.pendingFiles.isEmpty
			{
				Log.info(message: "wake: only the phrase; listening for the request")
				let from = (current.endedAt ?? Date()).addingTimeInterval(-0.3)
				self.beginListening(mode: .manual, wake: WakeStart(from: from, isAwaitingRequest: true))
				return
			}
			if isLatest { self.listening = nil }
			self.unread.add(current)
			// A song or a video on the Mac isn't you: its sound comes off what was heard (docs/zen/HEARING-THE-MAC.md).
			self.withoutTheMac(text: current.commandText, current: current) { [weak self] text in
				guard let self else { return }
				// What was shown with ⌥⌘ is matched to the words ("this") before they go (SHOW-ME-PLAN §9a), and a
				// question about the document in front takes the document (§10).
				self.prepareShown(current) { [weak self] in
					self?.prepareDocument(current, question: text) { [weak self] in
						guard let self else { return }
						self.unread.read(current, as: text)  // unless it was taken back meanwhile (Esc, Stop)
						self.actOnWhatWasRead()
					}
				}
			}
		}
		guard tail > 0 else { return current.session.flush() }
		DispatchQueue.main.asyncAfter(deadline: .now() + tail) { [weak self] in
			guard let self, self.tailing === current else { return }
			self.endTail()
			self.updateMic()  // let go of, unless something else needs it
		}
	}

	/// All of what you said has come from the mic.
	private func endAudio(of current: Listening) {
		audioQueue.sync {
			// What echo cancelling still holds (its last hop; at the start of a listen, up to a second) is this listen's.
			deliver(liveEcho.stop())
			audioTarget = nil
		}
		current.micEndedAt = Date()
		if !(current.session is ParakeetSession) { current.micAudio = audioQueue.sync { ring } }
	}

	/// The mic's last moment has come, or you're already saying the next thing.
	private func endTail() {
		guard let current = tailing else { return }
		tailing = nil
		endAudio(of: current)
		current.session.flush()
	}

	/// It's being heard, or read: not taken back.
	private func isWanted(_ current: Listening) -> Bool { current === listening || unread.contains(current) }

	/// You're saying the next thing while what you said before it is still being read (a long dictation takes a second
	/// or two, a busy Mac longer): it's acted on once it has been. It used to be dropped.
	private func keepWhatIsBeingRead() {
		endTail()
		guard let current = listening, current.isFinishing, current.readAt == nil, !current.isTest else { return }
		// It went out early as a finished sentence: Zen has it already.
		if let early = earlyStart {
			earlyStart = nil
			confirmEarly(early, final: early.text)
			return
		}
		Log.info(message: "listening again; still reading what you said before")
		listening = nil
		unread.add(current)
	}

	/// Acts on what you said, in the order you said it.
	private func actOnWhatWasRead() {
		while let (current, text) = unread.next() {
			guard !current.isTest else {
				Log.info(message: "hear test: heard [\(current.mode)]: \(text)")
				goIdle()
				continue
			}
			if current.mode.isForZen {
				utteranceMarks = (
					current.spokeAt, current.endedAt, current.readAt ?? Date(), "\(current.mode)", current.context
				)
				let notes = [current.shownNote, current.documentNote?.note].compactMap { $0 }
				let sentItems = current.shownSent + [current.documentNote?.sent].compactMap { $0 }
				requestNotes =
					notes.isEmpty && sentItems.isEmpty
					? nil : (notes, current.documentNote?.line, sentItems, Date())
			}
			let next = listening
			spokenConfirmationID = current.answers
			handleUtterance(text: text, mode: current.mode, isHandsFree: current.isHandsFree)
			// Taken by the request it went with, if it went to the brain; never by a later one.
			requestNotes = nil
			// What you're saying now answers the card that was up when you began.
			if let next, next === listening { spokenConfirmationID = next.answers }
		}
		guard unread.isHeldUp else { return }
		DispatchQueue.main.asyncAfter(deadline: .now() + UnreadSpeech<Listening>.patience) { [weak self] in
			self?.actOnWhatWasRead()
		}
	}

	/// Those of what you said that match aren't acted on after all.
	private func takeBackUnread(where matches: (Listening) -> Bool) {
		for taken in unread.remove(where: matches) { taken.session.cancel() }
	}

	/// Drops the utterance in progress.
	private func abortListening() {
		guard let current = listening else { return }
		endListeningSession()
		keepRestForGoOn()
		if case .dictation = current.mode { dictationKeys.reset() }  // a held or locked key starts over
		if isPushToTalk {
			isPushToTalk = false
			dictationKeys.reset()
		}
		state = .idle
	}

	private func endListeningSession() {
		guard let current = listening else { return }
		listening = nil
		if current.isShowing { cancelShow(.key) }
		if tailing === current { tailing = nil }
		current.tick?.invalidate()
		current.session.cancel()
		audioQueue.sync { audioTarget = nil }
		dropEarlyStart()
	}

	/// What you were saying won't be sent after all: what went out early stops too. Left standing, it was taken for a
	/// later request with the same words (which then never went out), or stopped whatever ran by then.
	private func dropEarlyStart() {
		guard let early = earlyStart else { return }
		earlyStart = nil
		abandonEarly(early)
	}

	/// You cut Zen off but asked nothing: what it had left to say waits for "go on", and what you ask later isn't taken
	/// for an answer to it.
	private func keepRestForGoOn() {
		guard let interrupted = interruptedReply else { return }
		interruptedReply = nil
		if !interrupted.unheard.isEmpty { pausedReply = interrupted.unheard }
	}

	// MARK: Commands

	private func handleUtterance(text heard: String, mode: ListenMode, isHandsFree: Bool = false) {
		if case .dictation(let target) = mode {
			paste(dictation: heard, target: target)
			return
		}
		Log.info(message: "heard [\(mode)]: \(heard)")
		var text = Closer.isNoise(text: heard) ? "" : heard  // "uh", "hmm": nothing was said
		// In a follow-up, words in another alphabet from someone who speaks only English to Zen are a mishearing (2 Dec:
		// "Шарп тэнкю" for "Sure, thank you" went to the AI): end quietly, as for silence. The Cyrillic "thank you"
		// spellings still read as goodbyes.
		if case .followUp = mode, config.otherLanguages.isEmpty, Closer.isOtherAlphabet(text: text),
			Closer.read(text: text, isAnswering: false)?.isCloser != true
		{
			Log.info(message: "heard another alphabet in a follow-up; taking it for a mishearing")
			text = ""
		}
		// "Thanks", "got it": a ring or sketch goes away; "leave it up" pins a sketch until Esc.
		if !text.isEmpty {
			let sketchChange = MainActor.assumeIsolated {
				_ = PointSession.shared.receive(.utterance(text))
				FirstRunSession.report(.heardSpeech)
				return SketchSession.shared.receive(.utterance(text))
			}
			if sketchChange == .pinned {
				hud.notice(title: "Keeping it up", detail: "Press Esc to clear", icon: "pin", hideAfter: 2)
				goIdle()
				return
			}
		}
		// "Next", "back", "skip", "continue" on their own move a walkthrough on, and go no further. "Stop" stays
		// everything's stop (a task at work stops too), and ends the walkthrough with it; a card waiting for an answer
		// gets the answer.
		if !text.isEmpty, spokenConfirmationID == nil {
			if Intent.isStopCommand(text: text) {
				MainActor.assumeIsolated {
					if let plan = WalkthroughSession.shared.walkthrough, plan.phase != .finished {
						WalkthroughSession.shared.move(.stop)
					}
				}
			} else if MainActor.assumeIsolated({ WalkthroughSession.shared.handleUtterance(text) }) {
				Log.info(message: "guide: walkthrough command \"\(text)\"")
				goIdle()
				return
			}
		}
		switch mode {
		case .dictation:
			return  // handled above, before logging the transcript
		case .manual, .followUp:
			// It took a while to read, and you're already saying the next thing: that goes on, and nothing is said over it.
			let isSayingMore = isHearingYou
			if let id = spokenConfirmationID {
				spokenConfirmationID = nil
				if confirmations.first?.id != id {
					Log.info(message: "confirm: already answered")
				} else if Intent.isStopCommand(text: text) {
					stopEverything(keepsListening: isSayingMore)  // skips it, and stops what asked
					return
				} else if let isAllowed = Intent.spokenAnswer(text: text) {
					hud.model.onConfirm(isAllowed)
				} else {
					hud.confirmNotUnderstood()
				}
				goIdle()
				return
			}
			guard !text.isEmpty else {
				if let early = earlyStart {
					earlyStart = nil
					abandonEarly(early)
				}
				if isSayingMore { return }
				// You cut Zen off but said nothing (or only Zen's own words came back): a false start. It carries on
				// where it stopped.
				if let interrupted = interruptedReply, !interrupted.unheard.isEmpty, pendingFiles.isEmpty {
					interruptedReply = nil
					Log.info(message: "barge-in: nothing said after cutting in; carrying on")
					if isCutOffByVoice { noteFalseCutIn() }  // a key isn't the mic hearing Zen
					speak(text: interrupted.unheard, then: .followUp)
					return
				}
				interruptedReply = nil
				if pendingFiles.isEmpty {
					goIdle()
				} else {
					sendToThread(text: "", isShown: false)  // files dropped, nothing said
				}
				return
			}
			// Sent early at a pause: kept if these are the same words, dropped if you said more.
			if let early = earlyStart {
				earlyStart = nil
				// Files dropped since it went out belong to it too: it's sent again, with them.
				if EndOfSpeech.sameRequest(early: early.text, final: text), pendingFiles.isEmpty {
					confirmEarly(early, final: text)
					return
				}
				abandonEarly(early, final: text)
			}
			// Right after cutting Zen off (or stopping it with "wait"): stop, repeat or carry on, all without the AI.
			if !isSayingMore, interruptedReply != nil || pausedReply != nil, handleCutIn(text: text) { return }
			// "Done" while one task waits for you (FOUNDATION-PLAN §6): it carries on, without the AI ("I'm done" would
			// end the conversation). With several waiting, the AI works out which, from what the brain told it.
			if pendingFiles.isEmpty, yourTurns.count == 1, let card = yourTurns.values.first,
				YourTurnSpeech.isDone(text: text)
			{
				Log.info(message: "your turn: \"\(text)\" is done for task \(card.job)")
				goIdle()
				finishYourTurn(job: card.job)
				hud.notice(title: "Told \(card.name) you're done", icon: "checkmark", hideAfter: 2)
				return
			}
			// "Thanks", "that's all", "you can go": the conversation ends here, without the AI. Around a request
			// ("Thanks. Now open Safari", "play some jazz, that's all"), the request goes on alone.
			var endsConversation = false
			if pendingFiles.isEmpty, !Intent.isStopCommand(text: text) {
				switch Closer.read(text: text, isAnswering: isAnsweringZen) {
				case .closer(let closer):
					if isSayingMore {
						Log.info(message: "closer: you're saying more")
					} else {
						endConversation(closer: closer, said: text)
					}
					return
				case .request(let request, let ends):
					Log.info(message: "closer around a request: \"\(request)\"\(ends ? ", then done" : "")")
					text = request
					endsConversation = ends && !isSayingMore
				case nil: break
				}
			}
			if pendingFiles.isEmpty, let enabled = Intent.petEnabled(text: text) {
				goIdle()
				onSetPet?(enabled)
				hud.notice(title: enabled ? "Ta-da. I’m out." : "Back in the notch")
				return
			}
			if Intent.isBackgroundCommand(text: text) {
				sendToBackground()
				return
			}
			if Intent.isStopCommand(text: text) {
				stopEverything(keepsListening: isSayingMore)
				stopTasks()
				return
			}
			// "Talk slower", "turn on Hey Zen", "be quiet for an hour": Zen's own settings, no AI (FOUNDATION-PLAN §11).
			if pendingFiles.isEmpty, let command = SettingCommand.parse(text: text, isAnswering: isAnsweringZen) {
				runSetting(command: command, said: text)
				return
			}
			// Volume, play/pause, dark mode, open an app, the time…: done right here, no AI (docs/zen/SPEED-PLAN.md).
			if pendingFiles.isEmpty,
				let command = guidedQuickCommand(text: text, isHandsFree: isHandsFree || mode == .followUp)
			{
				runQuick(command: command, said: text)
				return
			}
			// "How are you", "what can you do": Apple's on-device model answers, where it's available.
			if pendingFiles.isEmpty, interruptedReply == nil, SmallTalk.isSmallTalk(text: text), SmallTalk.isAvailable {
				runSmallTalk(said: text, endsConversation: endsConversation)
				return
			}
			// "Ask ChatGPT what…" / "ask Claude…": switch engines, then send the rest there.
			if config.isVoiceSwitchEnabled, let (engine, rest) = Intent.engineSwitch(text: text) {
				let files = rest == nil ? [] : pendingFiles
				let extra = rest == nil ? nil : takeRequestNotes()
				if rest != nil {
					pendingFiles = []
					hud.model.attachments = []
					returnKey.wasWithZen()
				}
				switchEngine(
					to: engine, then: rest.map { SentRequest(shown: $0, text: $0, files: files, notes: extra) })
				return
			}
			// Zen works out of sight unless you ask it to stay with you.
			if let request = Intent.foregroundRequest(text: text) {
				sendToThread(text: request, isShown: true, endsConversation: endsConversation)
			} else {
				sendToThread(
					text: Intent.backgroundRequest(text: text) ?? text, isShown: false,
					endsConversation: endsConversation)
			}
		}
	}

	private func showConfirmation() {
		guard let card = confirmations.first else {
			MainActor.assumeIsolated { confirmRing?.dismiss() }
			hud.endConfirmation()
			showBar()  // it folded away, with Zen still listening, working or talking under the card
			updateEnterKeys()
			showDeferredBackground()  // a card under this one was never seen
			return
		}
		if let target = card.target {
			MainActor.assumeIsolated { confirmRing?.begin(cardID: card.id) }
			computer.confirmTargetFrame(target, owner: card.job) { [weak self] frame in
				MainActor.assumeIsolated { self?.confirmRing?.present(cardID: card.id, frame: frame) }
			}
		} else {
			MainActor.assumeIsolated { confirmRing?.dismiss() }
		}
		returnKey.cardCameUp()
		Haptics.tap(.generic)
		FirstRunSession.send(.confirmShown)
		hud.confirm(question: card.question, detail: card.detail) { [weak self] allowed in
			guard let self, self.confirmations.first?.id == card.id else { return }
			MainActor.assumeIsolated { self.confirmRing?.dismiss() }
			self.returnKey.wasWithZen()
			self.brain.confirm(id: card.id, allowed: allowed)
			self.confirmations.removeFirst()
			self.showConfirmation()
		}
		updateEnterKeys()
	}

	private func handleBrain(event: BrainBridge.Event) {
		if case .tool(let name, _, let job) = event, !ControlAction.isControl(tool: name) {
			computer.usedAnotherTool(owner: job)
		}
		switch event {
		case .ready:
			onBrainState?(.ready)
			tellCutOffTasks()
			if let request = requestAfterRestart {
				requestAfterRestart = nil
				sendToThread(text: request.text, isShown: true, queuedFiles: request.files, notes: request.notes)
			}
		case .tool(let tool, let summary, let job?):
			let label = HUD.describe(tool: tool, summary: summary).label
			guard tasks.contains(where: { $0.job == job }) else { return }
			MainActor.assumeIsolated {
				IslandState.shared.taskStep(id: job, label: label)
				IslandState.shared.updateScreenWorkLabel(
					label, owner: job, at: ControlAction.isControl(tool: tool) ? Date() : nil)
			}
			if ControlAction.isControl(tool: tool) { scheduleScreenWorkExpiryIfActive() }
			if config.pet.speakUp, hud.model.isPetBubble, state == .idle, !isPaused, !config.isSilentMode,
				!isPlayingSample, !hud.model.isVisible, Date().timeIntervalSince(lastPetUpdate) >= 60,
				QuietTime.current() == nil
			{
				lastPetUpdate = Date()
				_ = testVoice(text: label, onEvent: { _ in }, completion: {})
			}
		case .screen(_, let job?):
			usingScreen(display: nil, owner: job, intensity: .looking)
		case .started(let seq):
			timings[seq]?.mark(.started)
			if replies.isWanted(seq: seq) { MainActor.assumeIsolated { IslandState.shared.started(seq: seq) } }
			// The reply is on its way: wake the output now, not when its first sentence arrives.
			if seq == requestSeq, !config.isSilentMode, speech == nil, listening == nil { speaker.warmUp() }
		case .firstText(let seq):
			timings[seq]?.mark(.firstText)
		case .speak(let text, let seq):
			replySentence(text: text, seq: seq)
		case .result(let text, let isError, let job?, _, _, _):
			// It stays listed until the brain says it's done (a follow-up may be queued).
			guard let name = tasks.first(where: { $0.job == job })?.name ?? pausedTasks[job] else { return }  // stopped
			let isPaused = pausedTasks[job] != nil
			MainActor.assumeIsolated { IslandState.shared.taskResult(id: job, text: text) }
			if !isError, screenUsedAt[job] != nil { Haptics.tap(.generic) }
			endScreenWork(owner: job)
			Log.info(message: "task reply\(isError ? " (error)" : isPaused ? " (paused)" : "") [\(name)]: \(text)")
			deliver(background: .taskDone(name: name, text: text, isError: isError, job: job, isPaused: isPaused))
			onStateChange?()
		case .skills(let skills):
			Log.info(message: "skills: \(skills.map(\.name).joined(separator: ", "))")
			onSkills?(skills)
		case .mcpSignIn(let name, _, let error?):
			onMCPSignIn?(name, false)
			if state == .idle { hud.error(title: "Couldn't sign in to \(name)", detail: error) }
		case .mcpSignIn(let name, let url, nil):
			onMCPSignIn?(name, url != nil)
			if state == .idle, url != nil {
				hud.notice(
					title: "Sign in to \(name)", detail: "Finish in your browser; Zen connects when you're done",
					icon: "person.crop.circle.badge.checkmark", hideAfter: 4)
			}
		case .mcpSignInDone(let name, let status):
			onMCPSignIn?(name, false)
			brain.requestMCPStatus()
			if state == .idle, status == "connected" {
				hud.notice(title: "\(name) is connected", icon: "checkmark", hideAfter: 2)
			}
		case .task(let job, let name, let status, let step, let steps, let engine, let isCarriedOn):
			Log.info(
				message: "task \(job) [\(name)]: \(status.rawValue)\(step.map { " · step \($0)" } ?? "") on \(engine)")
			taskEngines[job] = engine
			if isCarriedOn { computer.resumeAfterYield(owner: job) }
			pausedTasks[job] = status == .paused ? name : nil
			if status != .paused { dropPausedCard(job: job) }
			// Stop means stop (FOUNDATION-PLAN §4): a stopped or cut-off task's clicks and typing end with it (the app
			// went on with the batch it was in), and what it asks for afterwards is refused until it's carried on. What
			// the brain says also settles a Stop pressed here.
			if status == .stopped || status == .interrupted { computer.cancel(owner: job) }
			computer.brainSays(job: job, isGoing: !status.isFinished)
			if status.isFinished || status == .paused {
				screenUsedAt[job] = nil
				endScreenWork(owner: job)
				endYourTurn(job: job)  // it ended while it waited for you: nothing to come back to
				endPointerIfIdle()
			}
			if status == .paused {
				// Not at work, but not put away: its card keeps Continue and Stop, and its words come next.
				tasks.removeAll { $0.job == job }
				MainActor.assumeIsolated {
					IslandState.shared.taskGoing(id: job, name: name, status: status, engine: engine)
				}
			} else if !status.isFinished {
				if !tasks.contains(where: { $0.job == job }) { tasks.append((job, name)) }
				MainActor.assumeIsolated {
					IslandState.shared.taskGoing(id: job, name: name, status: status, engine: engine)
				}
			} else if status == .interrupted {
				// Found cut off as the brain started: its card comes back (or stays) with Continue and Discard, and
				// it's told of once the brain is ready.
				tasks.removeAll { $0.job == job }
				let labels = steps.map { HUD.describe(tool: $0.tool, summary: $0.summary).label }
				MainActor.assumeIsolated {
					IslandState.shared.taskCutOff(id: job, name: name, step: step ?? 0, labels: labels, engine: engine)
				}
				cutOffAtStart.removeAll { $0.job == job }
				cutOffAtStart.append(CutOffTask(job: job, name: name, step: step ?? 0, engine: engine))
				lostInRestart.removeAll { $0.job == job }
			} else {
				// A finished task's result arrives (and is removed) just before this.
				tasks.removeAll { $0.job == job }
				MainActor.assumeIsolated { IslandState.shared.taskFinished(id: job, status: status) }
			}
			onStateChange?()
		case .mcpStatus(let report):
			let servers = report.servers.map { "\($0.name)=\($0.status)\($0.tools.map { "(\($0))" } ?? "")" }
			let problems = report.problems.map { "\($0.name): \($0.error)" }
			Log.info(
				message:
					"mcp: \(servers.joined(separator: ", "))\(problems.isEmpty ? "" : " | problems: \(problems.joined(separator: "; "))")"
			)
			onMCPStatus?(report)
		case .confirm(let id, let question, let detail, let target, let job):
			confirmations.append((id, question, detail, target, job))
			if confirmations.count == 1 { showConfirmation() }
		case .confirmEnded(let id):
			let wasFirst = confirmations.first?.id == id
			confirmations.removeAll { $0.id == id }
			if wasFirst { showConfirmation() }
		case .yourTurn(let card):
			Log.info(
				message:
					"your turn: task \(card.job) [\(card.name)] \(card.isReminder ? "still waits after \(card.minutes) min" : "waits"): \(card.what)\(card.destination.map { " · \($0.title)" } ?? "")"
			)
			// A reminder replaces the card it reminds of, if that one is still waiting to be shown.
			deferredBackground.removeAll { event in
				if case .yourTurn(let queued) = event { return queued.job == card.job }
				return false
			}
			yourTurns[card.job] = card
			MainActor.assumeIsolated {
				IslandState.shared.taskYourTurn(id: card.job, what: card.what, destination: card.destination)
			}
			deliver(background: .yourTurn(card))
		case .yourTurnEnded(let id, let job, let reason):
			Log.info(message: "your turn: task \(job) ended (\(reason))")
			if yourTurns[job]?.id == id { endYourTurn(job: job) }
		case .control(let id, let action, let job):
			if computer.allows(owner: job), action.name.isOnScreen {
				lastControlIntensity[job ?? ""] = ScreenGlow.intensity(for: action)
				beginScreenWork(owner: job ?? "")
			}
			computer.perform(action: action, owner: job) { [weak self] result in
				if result.isError { Log.info(message: "control \(action.name.rawValue) failed: \(result.text)") }
				if action.name.isOnScreen { self?.refreshScreenWorkIfActive(owner: job ?? "") }
				self?.brain.controlResult(id: id, result: result)
				if let permission = result.needs { self?.permissionNeeded(permission) }
			}
		case .idle(let seq):
			guard seq >= requestSeq, brainTask != .idle else { return }  // a newer request is still running
			endScreenWork(owner: "")
			if streamingVisualReply.isActive {
				let text = streamingVisualReply.text
				let prompt = streamingVisualReply.prompt
				streamingVisualReply.clear(upTo: seq)
				if hud.model.phase == .replied, hud.model.deadline == nil {
					hud.replied(reply: text, prompt: prompt, hideAfter: readingSeconds(text: text) + 2)
				}
			}
			if speech == nil { holdHeadsetMic(false) }  // no reply to talk over after all
			brainTask = .idle
			replies.quiet()
			endPointerIfIdle()
			updateDucking()  // nothing more is coming: other audio comes back
			if state == .thinking { goIdle() }
			onStateChange?()
		case .interrupted:
			// Only clears a stop still waiting for it; a newer request keeps running untouched.
			guard brainTask == .cancelled else { return }
			endScreenWork(owner: "")
			brainTask = .idle
			replies.quiet()
			if state == .thinking { goIdle() }
		case .engineMissing(let engine):
			// Install it from the card (or use the other engine), and what you asked goes again.
			let unanswered = brainTask == .working ? requestSeq : nil
			endBrainWork()
			deliver(background: .problem(.engineMissing(engine), seq: unanswered))
		case .problem(let text, let isRestarting):
			// It can't run, or stopped. What was being said of a reply is finished; the rest of it isn't coming.
			let unanswered = brainTask == .working ? workingPrompt : nil
			endBrainWork()
			// Nothing was asked, and it's on its way back: nobody needs to hear of that.
			if unanswered == nil, isRestarting { return }
			deliver(
				background: .trouble(
					title: unanswered == nil ? "Zen can't answer yet" : "Didn't work out",
					detail: unanswered.map { "\($0): \(text)" } ?? text))
		case .restarted:
			computer.cancel()  // what the old brain had begun: nobody is waiting for it, and Trust may have changed
			computer.brainRestarted()
			ZenPointer.shared.end()
			endScreenWork()
			for job in Array(yourTurns.keys) { endYourTurn(job: job) }  // the tasks that waited are cut off
			if !confirmations.isEmpty {
				confirmations.removeAll()
				showConfirmation()
			}
			// Asked, and not answered before Settings restarted it: say so, rather than nothing at all.
			let unanswered = brainTask == .working && requestAfterRestart == nil ? workingPrompt : nil
			endBrainWork()
			if let unanswered {
				deliver(
					background: .trouble(
						title: "Didn't finish that",
						detail: "\(unanswered): Zen restarted before it was done. Ask me again."))
			}
			guard !tasks.isEmpty else { return }
			for task in tasks {
				Log.info(message: "task \(task.job) [\(task.name)]: interrupted (the brain restarted)")
			}
			// The new brain brings back the ones it had saved, cut off, and they're told of (with Continue) once it's
			// ready; the others hadn't begun.
			lostInRestart.append(contentsOf: tasks)
			tasks.removeAll()
			MainActor.assumeIsolated { IslandState.shared.tasksInterrupted() }
			onStateChange?()
		case .tool(let name, let summary, nil):
			timings[requestSeq]?.noteTool(name)
			if ["Bash", "commandExecution", "exec_command", "Write", "Edit", "mac_control", "mcp__zen__mac_control"]
				.contains(name)
			{
				jobToolSeq = requestSeq  // the first run's "hand Zen a job" step counts it when the reply comes
			}
			activity = HUD.describe(tool: name, summary: summary).label
			let label = activity
			MainActor.assumeIsolated {
				IslandState.shared.step(label: label)
				IslandState.shared.updateScreenWorkLabel(
					label, owner: "", at: ControlAction.isControl(tool: name) ? Date() : nil)
			}
			if ControlAction.isControl(tool: name) { scheduleScreenWorkExpiryIfActive() }
			onStateChange?()
			if state == .thinking { hud.activity(tool: name, summary: summary) }
			sayProgress(tool: name, summary: summary)
		case .screen(let reason, nil):
			screenGlow.acted(onDisplay: nil, intensity: .looking)
			lastScreenActionAt = Date()
			screenUsedAt[""] = lastScreenActionAt
			activity = "Looking at your screen"
			beginScreenWork(owner: "", label: reason.isEmpty ? "Looking at your screen" : reason)
			onStateChange?()
			if state == .thinking { hud.looking(reason: reason) }
		case .result(let text, let isReportedError, nil, let isDelegated, let unspoken, let seq):
			guard replies.isWanted(seq: seq) else { return }  // stopped, cut off, or an early start you talked past
			endScreenWork(owner: "")
			// Claude Code now and then words its error as a reply ("API Error: 529 …"): never read out as an answer.
			let isError = isReportedError || EngineProblem.isErrorReply(text: text)
			if let seq { replies.finished(seq: seq) }
			if !isError, let seq, seq == jobToolSeq { FirstRunSession.send(.jobDone) }
			if !isError, !isDelegated, let used = screenUsedAt[""], used >= lastSentAt { Haptics.tap(.generic) }
			// A reply doesn't end the work: queued requests may follow. The brain's `idle` does.
			switch brainTask {
			case .cancelled: return  // stopped by the user; drop what was already on its way
			case .working, .idle: break
			}
			// Nobody asked for it when it has no number: a command Claude ran in the background has ended.
			let prompt = seq.map { sent[$0]?.shown ?? lastPrompt } ?? ""
			if let seq { timings[seq]?.mark(.reply) }
			// Already being spoken as it was written: say the rest, and show the whole reply.
			if let stream = streamingReply, let seq, seq >= stream.seq {
				streamingReply = nil
				if !isError, !isDelegated {
					stream.feed.add(unspoken ?? "")
					stream.feed.finish()
					speech?.seq = seq
					lastReply = SpeechText.cleaned(text: text)
					lastReplyText = text
					replyPrompt = prompt
					hud.speaking(reply: text, prompt: prompt)
					MainActor.assumeIsolated { IslandState.shared.replied(text: text, seq: seq) }
					Log.info(message: "reply (spoken as it streamed): \(text)")
					return
				}
				stopSpeaking()
			}
			// Already streaming visually in Silent mode or on a muted Mac: finalize in place without duplicating (T1).
			if streamingVisualReply.isActive {
				let finished = streamingVisualReply.finish(resultText: text, seq: seq)
				if finished.wasStreaming {
					if !isError, !isDelegated {
						logTiming(seq: seq)
						MainActor.assumeIsolated { IslandState.shared.replied(text: finished.text, seq: seq) }
						Log.info(message: "reply (streamed visually): \(finished.text)")
						if config.isSilentMode {
							showSilently(text: finished.text, prompt: finished.prompt)
						} else if SoundOutput.isMuted {
							showMuted(text: finished.text, prompt: finished.prompt, seq: seq)
						} else {
							showSilently(text: finished.text, prompt: finished.prompt)
						}
						return
					}
					hud.hide()
				}
			}
			// Not spoken (silently, or an error): the turn's timing ends with the reply.
			if config.isSilentMode || isError { logTiming(seq: seq) }
			// A failed session reports nothing further. An earlier request's failure says nothing of a later one.
			if isError, let seq, seq >= requestSeq { brainTask = .idle }
			if !isError { MainActor.assumeIsolated { IslandState.shared.replied(text: text, seq: seq) } }
			Log.info(message: "reply\(isError ? " (error)" : "")\(isDelegated ? " (handed to a task)" : ""): \(text)")
			if !isThreadShown, isDelegated, !isError {
				return  // "On it" was already shown; the task reports when it's done
			}
			let reply = BackgroundEvent.result(prompt: prompt, text: text, isError: isError, seq: seq)
			if case .listening = state {
				// You're talking or dictating: it waits until you're done (its timing ends here).
				deliver(background: reply)
				logTiming(seq: seq)
				return
			}
			// Another reply is being said: this one comes after it, not over it.
			if speech != nil {
				deliver(background: reply)
				logTiming(seq: seq)
				return
			}
			// Board 07 · Engine limit, board 09 · Engine signed out, and the other failures that explain themselves (an
			// outage, a dropped connection, a refusal): the card with the fix, never a switch made silently.
			if isError, let problem = engineProblem(text: text) {
				goIdle()
				// Under a card that waits for your OK it would never be seen: it comes after.
				if hud.isConfirming {
					deliver(background: .problem(problem, seq: seq))
				} else {
					show(problem: problem, seq: seq)
				}
				return
			}
			// You stopped it while it was being written: the whole of it is shown, not said from the start again.
			if let seq, replies.isSilenced(seq: seq), !isError {
				logTiming(seq: seq)
				deliver(background: reply)
				return
			}
			if !isThreadShown {
				deliver(background: reply)
				if !deferredBackground.isEmpty { logTiming(seq: seq) }  // waiting its turn: timed to the reply
				return
			}
			if config.isSilentMode {
				showSilently(text: text, prompt: prompt)
			} else if SoundOutput.isMuted {
				showMuted(text: text, prompt: prompt, seq: seq)
			} else {
				speak(text: text, then: .followUp, seq: seq, prompt: prompt)
			}
		}
	}

	/// The brain has stopped, or is starting over: nothing more comes of what it was doing. What's being said of a reply
	/// ends with what came of it.
	private func endBrainWork() {
		brainTask = .idle
		endScreenWork(owner: "")
		replies.stopped(upTo: requestSeq)
		endPointerIfIdle()
		streamingVisualReply.clear(upTo: requestSeq)
		if let stream = streamingReply {
			streamingReply = nil
			stream.feed.finish()
		}
		if speech == nil { holdHeadsetMic(false) }
		updateDucking()
		if state == .thinking { goIdle() }
	}

	// MARK: Background jobs

	/// One-shot timer that ends the live screen-working notch strip after `ScreenWorkStrip.idleTimeout` (~3 s).
	private var screenWorkExpireWork: DispatchWorkItem?
	/// Latest control intensity per owner ("" or task id), so `computer.onActing` distinguishes looking vs acting (N2).
	private var lastControlIntensity: [String: ScreenGlow.Intensity] = [:]

	/// When Zen last looked at or acted on the screen.
	private var lastScreenActionAt = Date.distantPast
	/// When each that uses the screen last did: your request (""), or a task by its id. Esc stops whoever just did.
	private var screenUsedAt: [String: Date] = [:]

	/// Zen is looking at or acting on the screen (`display`, or the front one) for `owner` (a task's id, or "" for your
	/// request): the glow shows there, and the notch keeps a live compact working strip with inline Stop (N1).
	private func usingScreen(display: String?, owner: String, intensity: ScreenGlow.Intensity? = nil) {
		lastScreenActionAt = Date()
		screenUsedAt[owner] = lastScreenActionAt
		screenGlow.acted(onDisplay: display, intensity: intensity ?? lastControlIntensity[owner] ?? .acting)
		beginScreenWork(owner: owner)
	}

	private func beginScreenWork(owner: String, label explicitLabel: String? = nil) {
		let label = explicitLabel ?? screenWorkStepLabel(for: owner)
		MainActor.assumeIsolated { IslandState.shared.noteScreenWork(step: label, owner: owner) }
		if !hud.model.isActingOnScreen { hud.model.isActingOnScreen = true }
		// Let the live notch strip take over right away instead of sitting behind the brief "On it" toast.
		if state == .idle, hud.model.isVisible, hud.model.phase == .notice, hud.model.status == "On it" {
			hud.hide()
		}
		updateEscKey()
		scheduleScreenWorkExpiry()
	}

	private func screenWorkStepLabel(for owner: String) -> String {
		if owner.isEmpty { return activity.isEmpty ? "Working on your screen" : activity }
		let taskLabel = MainActor.assumeIsolated { IslandState.shared.tasks.first { $0.id == owner }?.labels.last }
		if let taskLabel, !taskLabel.isEmpty { return taskLabel }
		if let name = tasks.first(where: { $0.job == owner })?.name, !name.isEmpty { return name }
		return "Working on your screen"
	}

	private func refreshScreenWorkIfActive(owner: String) {
		guard MainActor.assumeIsolated({ IslandState.shared.isActingOnScreen }) else { return }
		MainActor.assumeIsolated { IslandState.shared.touchScreenWork(owner: owner) }
		scheduleScreenWorkExpiry()
	}

	private func scheduleScreenWorkExpiryIfActive() {
		guard MainActor.assumeIsolated({ IslandState.shared.isActingOnScreen }) else { return }
		scheduleScreenWorkExpiry()
	}

	private func scheduleScreenWorkExpiry() {
		screenWorkExpireWork?.cancel()
		let work = DispatchWorkItem { [weak self] in
			guard let self else { return }
			self.screenWorkExpireWork = nil
			let expired = MainActor.assumeIsolated { IslandState.shared.expireScreenWorkIfNeeded() }
			if expired {
				if self.hud.model.isActingOnScreen { self.hud.model.isActingOnScreen = false }
				self.updateEscKey()
			}
		}
		screenWorkExpireWork = work
		DispatchQueue.main.asyncAfter(deadline: .now() + ScreenWorkStrip.idleTimeout, execute: work)
	}

	private func endScreenWork(owner: String? = nil) {
		MainActor.assumeIsolated { IslandState.shared.endScreenWork(owner: owner) }
		let isStillActing = MainActor.assumeIsolated { IslandState.shared.isActingOnScreen }
		if !isStillActing {
			screenWorkExpireWork?.cancel()
			screenWorkExpireWork = nil
			if hud.model.isActingOnScreen { hud.model.isActingOnScreen = false }
		}
		updateEscKey()
	}

	/// Inline Stop (■) on the notch working strip: does what Esc does for active screen work (N1).
	private func stopScreenWork() {
		if state == .thinking {
			stopEverything()
			return
		}
		let whom = EscapeStop.whom(
			isWorking: brainTask == .working, isCardOpen: false,
			tasks: tasks.map(\.job), usedAt: screenUsedAt, within: GlowSchedule.thinkingSeconds)
		if !whom.isNobody {
			let who = (whom.isYours ? ["your request"] : []) + whom.jobs.map { "task \($0)" }
			Log.info(message: "notch stop: stops \(who.joined(separator: ", "))")
			if whom.isYours { stopEverything() }
			stop(tasks: whom.jobs)
			return
		}
		let owner = MainActor.assumeIsolated { IslandState.shared.screenWorkOwner }
		if owner == "", brainTask == .working {
			stopEverything()
		} else if let owner, !owner.isEmpty, tasks.contains(where: { $0.job == owner }) {
			stop(tasks: [owner])
		} else {
			screenGlow.stop()
			endScreenWork()
		}
	}

	/// Shows a background result now, or once Zen isn't listening or speaking.
	private func deliver(background event: BackgroundEvent) {
		deferredBackground.append(event)
		showDeferredBackground()
	}

	/// Whether it can come now, with Zen at rest. A reply that's said comes even while Zen works on your next request in
	/// front of you, and under a card that waits for your OK; what's only shown would never be seen there.
	private func canShow(_ event: BackgroundEvent) -> Bool {
		guard listening == nil, unread.isEmpty, speech == nil else { return false }
		var isSaid = false
		switch event {
		case .result(_, _, let isError, let seq):
			isSaid =
				!isError && !config.isSilentMode && !(seq.map { replies.isSilenced(seq: $0) } ?? false)
				&& !SoundOutput.isMuted && QuietTime.current() == nil
		case .taskDone, .tasksCutOff, .yourTurn:
			// What's read out waits for the one being read out (`testVoice` comes back here); a reply doesn't.
			if isPlayingSample { return false }
		case .trouble, .problem: break
		}
		switch state {
		case .idle: return isSaid || !hud.isConfirming
		case .thinking: return isSaid
		case .starting, .listening, .speaking: return false
		}
	}

	/// A failed reply that's really one of the failures Zen can explain (a limit, a sign-out, an outage, a dropped
	/// connection, a refusal), as its card.
	private func engineProblem(text: String) -> Problem? {
		EngineProblem.read(text: text).map {
			$0.problem(engine: config.engine, canSwitch: config.isEngineFallbackEnabled)
		}
	}

	// MARK: Failures that explain themselves (FOUNDATION-PLAN §8)

	/// Shows a failure's card: its plain line and the button that fixes it. `seq`: the request it stopped, which a fix
	/// can send again. `isRehearsal` (dev hook, click test): the buttons only say what they would do.
	func show(problem: Problem, seq: Int? = nil, isRehearsal: Bool = false) {
		Log.info(message: "problem: \(problem.logLine)\(isRehearsal ? " (rehearsal)" : "")")
		let card = problem.card { [weak self] fix in
			guard let self else { return }
			if isRehearsal {
				Log.info(message: "problem: \(problem.variant) → \(fix.title) (rehearsal)")
				self.hud.hide()
				return
			}
			self.perform(fix: fix, for: problem, seq: seq)
		}
		if case .speechModel(_, nil) = problem {
			hud.moment(card, hideAfter: 8)  // the download goes on by itself
		} else {
			hud.moment(card)
		}
	}

	/// What a problem card's button does.
	private func perform(fix: Problem.Fix, for problem: Problem, seq: Int?) {
		Log.info(message: "problem: \(problem.variant) → \(fix.title)")
		hud.hide()
		switch fix {
		case .turnOn(let permission): permission.request()
		case .chooseMic: onChooseMicrophone?()
		case .soundSettings:
			NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
		case .talkAgain: talkNow()
		case .retryDownload:
			MainActor.assumeIsolated { VoiceModels.shared.startAll() }
			DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.showModelDownloads() }
		case .freeSpace:
			NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!)
		case .install(let engine):
			Terminal.run(command: Engines.installCommand(engine: engine)) { [weak self] in
				Log.info(message: "installed \(engine.cliName)")
				self?.sendAgain(seq: seq, on: engine)
			}
		case .signIn(let engine):
			Terminal.run(command: Engines.signInCommand(engine: engine)) { [weak self] in
				Log.info(message: "signed in to \(engine.title)")
				self?.sendAgain(seq: seq, on: engine)
			}
		case .use(let engine): switchEngine(to: engine, then: seq.flatMap { sent[$0] })
		case .sendAgain: sendAgain(seq: seq, on: config.engine)
		case .cancelQueued: offlineQueue = []
		case .explainInstead:
			if refuseIfPaused() { return }
			let asked = seq.flatMap { sent[$0]?.shown }.map { " (\"\($0.prefix(300))\")" } ?? ""
			sendToThread(
				text: "Instead of doing what I asked\(asked), explain the general idea behind it, in plain words.",
				isShown: isThreadShown)
		case .dismiss: break
		}
	}

	/// The request a card was about goes again: after you signed in or installed from it (as the card said), or pressed
	/// Try again. Not if you've since asked something else, or said stop, or Zen moved to another engine.
	private func sendAgain(seq: Int?, on engine: EngineID) {
		guard engine == config.engine, let seq, seq == requestSeq, replies.isWanted(seq: seq), brainTask != .working,
			let request = sent[seq]
		else {
			Log.info(message: "problem: nothing to send again")
			return
		}
		if isPaused { return }
		sendToThread(
			text: request.text, isShown: isThreadShown, queuedFiles: request.files, notes: request.notes,
			walkthrough: request.walkthrough)
	}

	/// Report a problem, on a failure Zen can't explain.
	private var reportAction: HUDAction {
		HUDAction(title: "Report") { [weak self] in
			self?.hud.hide()
			self?.onReportProblem?()
		}
	}

	/// "Report" on a failure, or the menu's Report a Problem: the app shows the report.
	var onReportProblem: (() -> Void)?

	/// A full disk, said once it's under 1 GB (`DiskWarning`): checked at launch and every 15 s while Zen is at rest.
	private var diskWarning = DiskWarning()

	private func checkDisk() {
		guard diskWarning.check(free: DiskWarning.freeBytes()) else { return }
		deliver(background: .problem(.diskFull(freeBytes: diskWarning.warnedFree ?? 0), seq: nil))
	}

	/// When each permission a step needed was last said missing: once in 2 minutes is enough.
	private var permissionNeededAt: [MacPermission: Date] = [:]

	/// A click, keys or a screenshot couldn't be done without a permission: the model is told, and you get the card
	/// with the switch.
	func permissionNeeded(_ permission: MacPermission) {
		if let last = permissionNeededAt[permission], Date().timeIntervalSince(last) < 120 {
			let name = Problem.permission(permission, .needed).name
			return Log.info(message: "problem: \(name) needed again within 2 minutes; its card isn't shown again yet")
		}
		permissionNeededAt[permission] = Date()
		deliver(background: .problem(.permission(permission, .needed), seq: nil))
	}

	/// First run (board 09 · Models downloading): the island shows the voice models arriving while Apple's
	/// voice stands in, and folds away once they're ready.
	func showModelDownloads() {
		let models = MainActor.assumeIsolated { VoiceModels.shared }
		guard state == .idle, !hud.model.isVisible,
			MainActor.assumeIsolated({ !models.isAllReady && models.state(.hearing) != .ready })
		else { return }
		let isDownloaded = ParakeetEngine.isDownloaded
		func problem(isShown: Bool) -> Problem? {
			let state = MainActor.assumeIsolated { models.state(.hearing) }
			return Problem.speechModel(state: state, isDownloaded: isDownloaded, isShown: isShown)
		}
		// Already on this Mac, it's only getting ready: no card (one said "Getting my better ears · 99%" every launch).
		guard let first = problem(isShown: false) else { return }
		show(problem: first)
		var shown = first.variant
		Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
			guard let self, self.hud.model.phase == .moment, self.hud.model.moment?.key == "downloads" else {
				timer.invalidate()
				return
			}
			let isReady = MainActor.assumeIsolated { models.state(.hearing) == .ready }
			if isReady {
				timer.invalidate()
				self.hud.notice(title: "Better ears ready", detail: "Parakeet runs on this Mac now", hideAfter: 2)
				return
			}
			guard let next = problem(isShown: true) else { return }
			// It failed meanwhile, or the download is done and it's getting ready: that's news (logged as it's shown).
			if next.variant != shown {
				shown = next.variant
				Log.info(message: "problem: \(next.logLine)")
			}
			let card = next.card { [weak self] fix in self?.perform(fix: fix, for: next, seq: nil) }
			if !self.hud.updateMoment(key: "downloads", { $0 = card }) { timer.invalidate() }
		}
	}

	private func showDeferredBackground() {
		// In order, but one that can't come yet doesn't hold up the next.
		guard let next = deferredBackground.firstIndex(where: canShow) else { return }
		switch deferredBackground.remove(at: next) {
		case .taskDone(let name, let text, _, let job, true):
			let quiet = QuietTime.current()
			let words = SpeechText.cleaned(text: text)
			hud.moment(
				HUDMoment(
					label: "Task paused", labelColor: ZenColor.amber, text: words, detail: name,
					primary: HUDAction(title: "Continue") { [weak self] in
						self?.stopTestVoice()
						self?.hud.hide()
						self?.continueTask(job: job)
					},
					secondary: HUDAction(title: "Later") { [weak self] in
						self?.stopTestVoice()
						self?.hud.hide()
					}, key: Self.pausedKey(job: job)))
			if !config.isSilentMode, Date() > hushedUntil {
				if let quiet {
					Log.info(message: "task paused: shown, not said (\(quiet.reason)) [\(name)]")
				} else {
					_ = testVoice(text: "\(name) is paused. \(words)", onEvent: { _ in }, completion: {})
				}
			}
			showNextDeferred(after: readingSeconds(text: text))
		case .taskDone(let name, let text, let isError, let job, _):
			// On a call or with the screen mirrored: shown, with no chime and not said (`QuietTime`).
			let quiet = QuietTime.current()
			if !config.isSilentMode, quiet == nil { Chime.done.play() }
			let started = MainActor.assumeIsolated { IslandState.shared.tasks.first { $0.id == job }?.startedAt }
			let seconds = Int(Date().timeIntervalSince(started ?? Date()))
			hud.moment(
				HUDMoment(
					label: isError ? "Task didn't finish" : "Task done",
					labelColor: isError ? ZenColor.warn : ZenColor.mint,
					trailing: String(format: "%d:%02d", seconds / 60, seconds % 60),
					text: SpeechText.cleaned(text: text), detail: name,
					primary: HUDAction(title: "Show steps") { [weak self] in
						self?.hud.hide()
						self?.onShowTask?(job)
					},
					secondary: HUDAction(title: "OK") { [weak self] in
						self?.stopTestVoice()
						self?.hud.hide()
					}))
			// Spoken aloud too, unless Zen is silent (or you just said stop); the card stays until you look.
			if !config.isSilentMode, !isError, Date() > hushedUntil {
				if let quiet {
					Log.info(message: "task done: shown, not said (\(quiet.reason)) [\(name)]")
				} else {
					_ = testVoice(
						text: "\(name) is done. \(SpeechText.cleaned(text: text))", onEvent: { _ in }, completion: {})
				}
			}
			showNextDeferred(after: readingSeconds(text: text))
		case .trouble(let title, let detail):
			hud.error(title: title, detail: detail, action: reportAction)
			showNextDeferred(after: readingSeconds(text: detail))
		case .problem(let problem, let seq):
			show(problem: problem, seq: seq)
			showNextDeferred(after: readingSeconds(text: problem.line))
		case .tasksCutOff(let cutOff):
			let (moment, spoken) = cutOffMoment(cutOff)
			hud.moment(moment)
			// Said once too, unless Zen is silent (or you just said stop), or keeps quiet; the card stays until you
			// answer it.
			let quiet = QuietTime.current()
			let isSaid =
				!config.isSilentMode && Date() > hushedUntil && quiet == nil
				&& testVoice(text: spoken, onEvent: { _ in }, completion: {})
			let buttons = [moment.primary?.title, moment.secondary?.title].compactMap { $0 }.joined(separator: ", ")
			let how = isSaid ? "said" : "shown, not said\(quiet.map { " (\($0.reason))" } ?? "")"
			Log.info(message: "tasks cut off: \(how) · \(moment.text) [\(buttons)]")
			showNextDeferred(after: readingSeconds(text: moment.text))
		case .yourTurn(let card):
			let moment = yourTurnMoment(card)
			hud.moment(moment)
			// Said the first time, unless Zen is silent (or you just said stop), or keeps quiet; shown again later with a
			// tick only.
			let quiet = QuietTime.current()
			let isQuiet = config.isSilentMode || Date() <= hushedUntil || quiet != nil
			let isSaid = !card.isReminder && !isQuiet && testVoice(text: card.spoken, onEvent: { _ in }, completion: {})
			if card.isReminder, !isQuiet { Chime.awake.play() }
			let buttons = [moment.primary?.title, moment.secondary?.title].compactMap { $0 }.joined(separator: ", ")
			let shown = "shown\(card.isReminder ? " again after \(card.minutes) min" : ", not said")"
			let how = isSaid ? "said" : "\(shown)\(quiet.map { " (\($0.reason))" } ?? "")"
			Log.info(message: "your turn: task \(card.job) \(how) · \(card.what) [\(buttons)]")
			showNextDeferred(after: readingSeconds(text: card.what))
		case .result(let prompt, let text, let isError, let seq):
			let isSilenced = seq.map { replies.shown(seq: $0) } ?? false
			if isError {
				// The engine's limit, a sign-out, an outage, a dropped connection or a refusal, with the fix, if that's
				// what it was. Anything else offers Report a problem.
				if let problem = engineProblem(text: text) {
					show(problem: problem, seq: seq)
				} else {
					hud.error(
						title: "Didn't work out", detail: prompt.isEmpty ? text : "\(prompt): \(text)",
						action: reportAction)
				}
			} else if !config.isSilentMode, !isSilenced, let quiet = QuietTime.current() {
				showQuiet(text: text, prompt: prompt, seq: seq, quiet: quiet)
			} else if !config.isSilentMode, !isSilenced, SoundOutput.isMuted {
				showMuted(text: text, prompt: prompt, seq: seq)
			} else if !config.isSilentMode, !isSilenced {
				// Spoken like any reply; the next one waits until Zen is free again.
				speak(text: text, then: .followUp, seq: seq, prompt: prompt)
				return
			} else {
				let reply = SpeechText.cleaned(text: text)
				lastReply = reply
				lastReplyText = text
				replyPrompt = prompt
				hud.replied(
					reply: text, prompt: prompt,
					hideAfter: readingSeconds(text: reply) + 2)
			}
			showNextDeferred(after: readingSeconds(text: text))
		}
	}

	/// Several finished at once: the next one comes after this one has been read.
	private func showNextDeferred(after seconds: TimeInterval) {
		guard !deferredBackground.isEmpty else { return }
		DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 2.5) { [weak self] in
			self?.showDeferredBackground()
		}
	}

	// MARK: Dictation

	/// Talk and dictation key gestures (see `DictationKeyRouter`).
	private func handleDictation(event: DictationKeyRouter.Event) {
		if isLicenseLocked {
			handleKeyWithoutPlan(event: event)
			return
		}
		// Watched for the prompt before a plan; the plan came, but `start()` hasn't run yet (setup to finish).
		guard hasStarted else { return }
		switch event {
		case .start(let intent):
			if refuseIfPaused() {
				dictationKeys.reset()
				return
			}
			switch intent {
			case .talk:
				startPushToTalk()
			case .show:
				// Listening starts at the press as for talk; the flames come 0.3 s later if no other key does
				// (`revealShow`), so ⌥⌘ shortcuts never flash them.
				startPushToTalk()
				wantWordTimings()
			case .brush:
				break  // the brush never listens; it shows 0.2 s later if no other key comes (`.brush(.reveal)`)
			case .dictate:
				if config.dictation.isEnabled {
					startDictating()
				} else {
					dictationKeys.reset()
				}
			}
		case .upgradeToDictate:
			upgradePushToTalkToDictation()
		case .upgradeToShow:
			wantWordTimings()  // "hold ⌥, start talking, press ⌘ to show": the flames follow via `revealShow`
		case .cancelShow(let reason):
			cancelShow(reason)
			if isPushToTalk { handlePushToTalk(output: .discard) }
		case .upgradeToBrush:
			// "Hold ⌥, then ⌃ before saying anything": the listen is dropped quietly and the brush takes over.
			if isPushToTalk { handlePushToTalk(output: .discard) }
		case .brush(let chord):
			handleBrush(chord)
		case .lock(let intent):
			if intent != .dictate {
				handlePushToTalk(output: .lock)
				return
			}
			guard case .listening(.dictation) = state, let current = listening else { return }
			if !current.isRevealed {
				current.isRevealed = true
				if case .dictation(let target) = current.mode { hud.dictating(app: target.appName, isLocked: true) }
				chimeForDictationStart(current)
				let preview = current.previewText
				if !preview.isEmpty { hud.transcript(text: preview) }
				updateDucking()
			}
			hud.lockDictation()
		case .finish(let intent):
			if intent == .show, let current = listening, current.isShowing, let showZen {
				// The trail's last reading is at the release point: it's in before the words are read.
				MainActor.assumeIsolated {
					showZen.send { [weak self, weak current] trail in
						// Only for the listen it was let go from, if it's still the one being held (not after Esc, nor
						// for the next hold).
						guard let self, let current, current === self.listening, self.isPushToTalk, !current.isFinishing
						else { return }
						current.showTrail = trail
						if trail != nil { FirstRunSession.report(.showSent) }
						self.handlePushToTalk(output: .finish)
					}
				}
				return
			}
			if intent != .dictate {
				handlePushToTalk(output: .finish)
				return
			}
			if case .listening(.dictation) = state { finishListening() }
		case .discard:
			cancelShow(.tap)
			if isPushToTalk {
				handlePushToTalk(output: .discard)
				return
			}
			guard case .listening(.dictation) = state, let current = listening else { return }
			endListeningSession()  // not abortListening: a double-tap may follow this tap
			state = .idle
			if current.isRevealed {
				endDictation()
			} else {
				goIdle(lingerSeconds: 0)  // never shown: whatever the bar shows stays
				showDeferredBackground()
			}
		}
	}

	/// User pressed ⌥ slightly before ⇧ (within 0.3 s): upgrade the active push-to-talk listen into dictation
	/// in-place without restarting the mic or losing a millisecond of audio.
	private func upgradePushToTalkToDictation() {
		guard config.dictation.isEnabled, isPushToTalk, case .listening(.manual) = state,
			let current = listening, !current.isFinishing
		else { return }
		let target = DictationTarget.capture()
		isPushToTalk = false
		current.mode = .dictation(target)
		current.context = nil
		current.answers = nil
		current.pauseRead = nil
		spokenConfirmationID = nil
		keepRestForGoOn()
		dropEarlyStart()
		state = .listening(.dictation(target))
		holdHeadsetMic(false)
		if current.isRevealed {
			hud.dictating(app: target.appName, isLocked: false)
			chimeForDictationStart(current)
			let preview = current.previewText
			if !preview.isEmpty { hud.transcript(text: preview) }
		}
	}

	/// Checkmark button on the locked hands-free dictation pill: finish & paste now.
	private func finishLockedDictation() {
		guard case .listening(.dictation) = state, hud.model.isDictationLocked else { return }
		dictationKeys.reset()
		finishListening()
	}

	private func chimeForDictationStart(_ current: Listening) {
		guard config.dictation.isSoundEnabled, playChime(.dictateStart) else { return }
		current.ignoresLevelUntil = Date().addingTimeInterval(0.6)
	}

	@discardableResult private func playChime(_ chime: Chime) -> Bool {
		guard !config.isSilentMode, !SoundOutput.isMuted, QuietTime.current() == nil else { return false }
		chime.play()
		return true
	}

	// MARK: Walkthroughs (SHOW-ME-PLAN §6)

	private func startWalkthroughs() {
		MainActor.assumeIsolated {
			let walk = WalkthroughSession.shared
			walk.onProgress = { [weak self] _ in self?.showWalkthroughCard() }
			walk.onSave = { plan in
				// A finished walkthrough has nothing to come back to: no record (the card's 3 s go on without it).
				guard plan.phase != .finished else {
					try? FileManager.default.removeItem(at: Constants.walkthroughFile)
					return
				}
				do {
					try WalkthroughJournal.append(plan, to: Constants.walkthroughFile)
				} catch {
					Log.info(message: "guide: walkthrough not saved (\(error.localizedDescription))")
				}
			}
			walk.onEvent = { [weak self] event in self?.walkthroughMoved(event) }
			IslandState.shared.walkthroughActions = WalkthroughCardActions(
				back: { walk.move(.back) }, next: { walk.move(.next) }, skip: { walk.move(.skip) },
				stop: { walk.move(.stop) }, resume: { walk.continueOn() }, retry: { walk.move(.retry) })
			// One left from before a relaunch comes back paused: "Paused at step 3 of 6 · Continue". Not yesterday's.
			guard WalkthroughJournal.isRecent(Constants.walkthroughFile) else {
				try? FileManager.default.removeItem(at: Constants.walkthroughFile)
				return
			}
			if let saved = try? WalkthroughJournal.latest(in: Constants.walkthroughFile) {
				walk.restore(saved)
				walk.syncPausedPlan()
			}
		}
	}

	/// The island's card follows the walkthrough; a finished one stays 3 s ("All 6 steps done").
	private func showWalkthroughCard() {
		watchWalkthroughIdle()
		MainActor.assumeIsolated {
			let island = IslandState.shared
			island.isWalkthroughQuiet = false
			guard let plan = WalkthroughSession.shared.walkthrough else {
				island.walkthrough = nil
				return
			}
			let card = WalkthroughCardState(walkthrough: plan)
			island.walkthrough = card
			guard plan.phase == .finished else { return }
			try? FileManager.default.removeItem(at: Constants.walkthroughFile)
			DispatchQueue.main.asyncAfter(deadline: .now() + WalkthroughCardState.finishedDisplayDuration) {
				MainActor.assumeIsolated {
					guard island.walkthrough == card else { return }
					island.walkthrough = nil
					WalkthroughSession.shared.clear()
				}
			}
		}
	}

	/// A paused walkthrough leaves the resting notch after a minute, and any ends after an hour without a step: one sat
	/// there as "Paused · 1/10" all evening (16 Dec). Each change starts the time again.
	private func watchWalkthroughIdle() {
		walkthroughQuiet?.cancel()
		walkthroughEnd?.cancel()
		walkthroughQuiet = nil
		walkthroughEnd = nil
		guard let phase = MainActor.assumeIsolated({ WalkthroughSession.shared.walkthrough?.phase }), phase != .finished
		else { return }
		if phase == .paused {
			let quiet = DispatchWorkItem {
				MainActor.assumeIsolated {
					WalkthroughSession.shared.becomeQuiet()
					IslandState.shared.isWalkthroughQuiet = WalkthroughSession.shared.isQuiet
				}
			}
			walkthroughQuiet = quiet
			DispatchQueue.main.asyncAfter(deadline: .now() + Walkthrough.quietAfter, execute: quiet)
		}
		let end = DispatchWorkItem { MainActor.assumeIsolated { WalkthroughSession.shared.expire() } }
		walkthroughEnd = end
		// By the clock, asleep or not.
		DispatchQueue.main.asyncAfter(wallDeadline: .now() + Walkthrough.endsAfter, execute: end)
	}

	/// A step was done, skipped, gone back to or resumed: the engine re-reads the screen and points at the next one.
	private func walkthroughMoved(_ event: WalkthroughEvent) {
		if event.kind == .failed, let message = event.message { speak(text: message, then: nil) }
		guard event.reread, event.job == nil else { return brain.walkthrough(event: event, seq: nil) }
		sendToThread(text: "", isShown: false, walkthrough: event)
	}

	/// Another conversation: the walkthrough belonged to the last one.
	private func endWalkthrough() {
		MainActor.assumeIsolated { WalkthroughSession.shared.clear() }
		try? FileManager.default.removeItem(at: Constants.walkthroughFile)
	}

	// MARK: Show Zen (hold ⌥⌘, SHOW-ME-PLAN §9)

	/// A walkthrough is open and this is one of its commands said alone ("next").
	private func isWalkthroughCommand(_ text: String) -> Bool {
		MainActor.assumeIsolated {
			WalkthroughSession.shared.command(in: text) != nil
		}
	}

	/// The listen being held for a show reads word timings at the end, so "this" can be matched to the pointer.
	private func wantWordTimings() {
		listening?.isShowIntent = true
		(listening?.session as? ParakeetSession)?.wantsFinalWordTimings = true
	}

	/// The chord was held 0.3 s with no other key: the flames come up at the pointer.
	private func revealShow() {
		guard isPushToTalk, case .listening(.manual) = state, let current = listening, !current.isFinishing,
			let showZen
		else { return }
		current.isShowing = true
		wantWordTimings()
		MainActor.assumeIsolated { showZen.reveal() }
	}

	private func handleBrush(_ chord: BrushChordEvent) {
		guard let brush else { return }
		let showsInSharing = config.dictation.brush.showsInSharing
		MainActor.assumeIsolated {
			if chord == .reveal || chord == .lock { canvas?.settings.brushShowsInSharing = showsInSharing }
			switch chord {
			case .reveal: brush.reveal()
			case .lock: brush.lock()
			case .end: brush.end()
			case .cancel: brush.cancel()
			}
		}
	}

	private func cancelShow(_ reason: ShowCancellation) {
		listening?.isShowing = false
		guard let showZen else { return }
		MainActor.assumeIsolated { showZen.cancel(reason) }
	}

	/// The shown items for what was heard: one line each, and a redacted picture where there was no control. `done`
	/// runs on the main thread, at once when nothing was shown.
	private func prepareShown(_ current: Listening, then done: @escaping () -> Void) {
		guard let trail = current.showTrail else { return done() }
		current.showTrail = nil
		let parakeet = current.session as? ParakeetSession
		let items = trail.items(
			words: parakeet?.finalPointerWords ?? [], audioStartedAt: parakeet?.audioStartedAt ?? current.startedAt)
		guard let note = PointerTrail.contextNote(for: items) else { return done() }
		let crops = items.compactMap { item -> CGRect? in
			if case .crop(let rect) = item.content { return rect }
			return nil
		}
		guard !crops.isEmpty else {
			current.shownNote = "[\(note)]"
			Log.info(message: ShowLog.sent(items))
			return done()
		}
		let computer = computer
		DispatchQueue.global(qos: .userInitiated).async {
			var files: [String] = []
			var sentItems: [SentItem] = []
			for rect in crops {
				do {
					let shot = try computer.captureShown(rect: rect)
					files.append("[Attached file: \(shot.path)]")
					sentItems.append(shot.sent)
				} catch {
					Log.info(message: "show: no picture (\(error.localizedDescription))")
				}
			}
			DispatchQueue.main.async {
				current.shownNote = "[" + ([note] + files).joined(separator: "\n") + "]"
				current.shownSent = sentItems
				Log.info(message: ShowLog.sent(items))
				done()
			}
		}
	}

	// MARK: Push-to-talk (hold fn)

	/// Holding the talk key: Zen listens until it's let go, then sends what you said.
	private func startPushToTalk() {
		brain.warm()  // the engine gets ready while you talk
		switch state {
		case .listening(.dictation):
			endListeningSession()  // talking to Zen takes over
		case .listening(.followUp):
			// What you said just before pressing went out early as a finished sentence: it stands, and this is more.
			if let early = earlyStart {
				earlyStart = nil
				confirmEarly(early, final: early.text)
			}
			endListeningSession()
		case .listening(.manual), .starting:
			dictationKeys.reset()
			return
		case .speaking:
			cutOff()
		case .idle, .thinking:
			break
		}
		isPushToTalk = true
		beginListening(mode: .manual, isRevealDelayed: true)
		if listening == nil {
			isPushToTalk = false
			dictationKeys.reset()
			keepRestForGoOn()
		}
	}

	/// You cut Zen off to say something: what you say next goes back with what you'd heard, and a reply still being
	/// written stops being written.
	private func cutOff() {
		interruptedReply = speaker.progress
		isCutOffByVoice = false
		dropReplyBeingWritten()
		stopSpeaking()
	}

	/// The reply being said is still being written: the rest isn't wanted, and what's on its way is ignored.
	private func dropReplyBeingWritten() {
		guard let stream = streamingReply, brainTask == .working else { return }
		replies.dropped(seq: stream.seq)
		// Only this one: what you asked after it goes on.
		if requestSeq <= stream.seq { brainTask = .cancelled }
		brain.interrupt(upTo: stream.seq)
	}

	private func handlePushToTalk(output: DictationGesture.Output) {
		guard isPushToTalk, case .listening(.manual) = state, let current = listening else { return }
		switch output {
		case .start:
			break
		case .lock:
			// Double-tapped: hands-free until the key is pressed again (or Enter).
			current.isHandsFreeTalk = true
			current.isHeldTalkKey = false
			if !current.isRevealed {
				current.isRevealed = true
				hud.listening(status: "Hands-free")
				if !current.rawText.isEmpty { hud.transcript(text: current.rawText) }
				updateDucking()
			} else {
				hud.model.status = "Hands-free"
			}
			hud.model.isHoldingTalkKey = false
		case .finish:
			hud.popMascot()
			isPushToTalk = false
			Haptics.tap(.alignment)
			finishListening()
		case .discard:
			// Too short to be a request (or part of a shortcut): drop it quietly. A double-tap may follow.
			endListeningSession()
			isPushToTalk = false  // the router remembers the first tap
			state = .idle
			if current.isRevealed {
				hud.hide()
			} else {
				goIdle(lingerSeconds: 0)
				showDeferredBackground()
			}
			DispatchQueue.main.asyncAfter(deadline: .now() + DictationGesture.tapSeconds + 0.05) { [weak self] in
				guard let self, self.listening == nil else { return }
				self.keepRestForGoOn()  // only a tap, which stopped Zen: no second one followed
			}
		}
	}

	private func startDictating() {
		switch state {
		case .listening(.manual) where isPushToTalk && listening?.isHandsFreeTalk == true:
			// A dedicated dictation key takes over after the router releases the hands-free talk lock.
			endListeningSession()
			isPushToTalk = false
		case .starting, .listening:
			// Zen is already listening to you.
			dictationKeys.reset()
			return
		case .speaking:
			stopSpeaking()
		case .idle, .thinking:
			break
		}
		keepRestForGoOn()
		beginListening(mode: .dictation(DictationTarget.capture()))
		if case .listening(.dictation) = state {
			holdHeadsetMic(false)
		} else {
			dictationKeys.reset()
		}
	}

	/// How long words that weren't pasted wait on their card.
	static let heldDictationSeconds: TimeInterval = 30
	private static let dictationCardKey = "dictation"

	/// The words go where you were when the dictation began, or wait on a card (`DictationTarget.decide`).
	private func paste(dictation rawText: String, target: DictationTarget) {
		let facts = target.facts(isLocked: WakeEnvironment.isScreenLockedNow())
		let isPassword = facts.wasSecure || facts.isSecureNow
		Log.info(
			message:
				"heard [dictation(\(target))]: \(isPassword ? "(said into a password field: not logged)" : rawText)")
		let text =
			isPassword
			? rawText
			: DictationCleanup.clean(
				rawText, isTerminal: target.isTerminal, options: config.dictation.cleanupOptions)
		guard !text.isEmpty else {
			endDictation()
			return
		}
		let decision: DictationTarget.Decision = isPassword ? .copyOnly(.password) : DictationTarget.decide(facts)
		// What's said into a password field isn't kept for ⌥⇧V to paste again.
		if !isPassword { dictations.add(text: text, app: target.appName) }
		switch decision {
		case .paste:
			if pasteDictation(text, into: target) {
				if !isPassword { FirstRunSession.send(.dictated(text)) }
				if config.dictation.isSoundEnabled { playChime(.dictateDone) }
				endDictation()
			}
		case .hold(let elsewhere):
			let inFront = NSWorkspace.shared.frontmostApplication?.localizedName
			Log.info(message: "dictation: held for \(target) (\(Self.logReason(elsewhere, inFront: inFront)))")
			goIdle(lingerSeconds: 0)
			showHeld(text, target: target, elsewhere: elsewhere, inFront: inFront)
		case .copyOnly(let refusal):
			Log.info(message: "dictation: not pasted (\(Self.logReason(refusal, target: target)))")
			goIdle(lingerSeconds: 0)
			showNotPasted(text, target: target, refusal: refusal)
		}
	}

	/// Pastes into what's in front, as one line in a terminal. False when it couldn't: without Accessibility the words
	/// are left on the clipboard, and a card says so.
	@discardableResult private func pasteDictation(
		_ text: String, into target: DictationTarget, isBroughtBack: Bool = false, isReplay: Bool = false
	) -> Bool {
		var pasted = text
		if target.isTerminal {
			pasted = DictationText.forTerminal(text)
			if pasted != text.trimmingCharacters(in: .whitespaces) {
				Log.info(message: "dictation: terminal line breaks made spaces")
			}
			guard !pasted.isEmpty else {
				endDictation()
				return false
			}
		} else if !isReplay, config.dictation.isAutoSpaceEnabled {
			pasted = DictationCleanup.withAutoSpace(pasted, precedingCharacter: target.characterBeforeCaret())
		}
		guard Paster.paste(text: pasted) else {
			goIdle()
			hud.error(
				title: "Copied, not pasted",
				detail: "Zen can't type for you until Accessibility is back on. It's on your clipboard.",
				action: HUDAction(title: "Turn on") { MacPermission.accessibility.request() })
			return false
		}
		Log.info(message: "dictation: pasted into \(target)\(isBroughtBack ? " (brought back)" : "")")
		return true
	}

	/// Another app, window or field is in front: the words wait, with a way to take them where they were meant to go.
	private func showHeld(
		_ text: String, target: DictationTarget, elsewhere: DictationTarget.Elsewhere, inFront: String?
	) {
		let app = target.appName ?? "that app"
		let why: String
		switch elsewhere {
		case .otherApp: why = "You began in \(app), and \(inFront ?? "another app") is in front now."
		case .otherWindow: why = "You began in another \(app) window."
		case .otherField: why = "The cursor moved to another field."
		}
		showDictationCard(
			HUDMoment(
				label: "Not pasted yet", text: "“\(text)”", detail: why,
				primary: HUDAction(title: "Paste into \(app)") { [weak self] in self?.pasteBack(text, target: target) },
				secondary: HUDAction(title: "Copy") { [weak self] in self?.copyDictation(text) },
				key: Self.dictationCardKey))
	}

	/// The card for words that weren't pasted, unless what's on screen matters more: a card asking to allow something,
	/// or you talking again (the words are in the dictation history then, for ⌥⇧V; a password isn't).
	private func showDictationCard(_ card: HUDMoment) {
		guard !hud.isConfirming, !isHearingYou, speech == nil else {
			return Log.info(message: "dictation: no card (another card is up, or you're talking)")
		}
		hud.moment(card, hideAfter: Self.heldDictationSeconds)
		afterDictationCard(in: Self.heldDictationSeconds + 0.3)
	}

	/// The words can't go where they were meant to: the card offers Copy. A password isn't shown.
	private func showNotPasted(_ text: String, target: DictationTarget, refusal: DictationTarget.Refusal) {
		let app = target.appName ?? "That app"
		let why: String
		switch refusal {
		case .password: why = "That's a password field, so I didn't type into it."
		case .locked: why = "Your Mac locked before I finished."
		case .appQuit: why = "\(app) quit before I finished."
		case .windowClosed: why = "That \(app) window closed before I finished."
		}
		let isPassword = refusal == .password
		showDictationCard(
			HUDMoment(
				label: "Not pasted", text: isPassword ? why : "“\(text)”", detail: isPassword ? "" : why,
				primary: HUDAction(title: "Copy") { [weak self] in
					self?.copyDictation(text, isConcealed: isPassword)
				},
				key: Self.dictationCardKey))
	}

	/// "Paste into Notes" on the card: back to the app, window and field you began in, then the paste.
	private func pasteBack(_ text: String, target: DictationTarget) {
		hud.hide()
		target.bringBack { [weak self] back in
			guard let self else { return }
			defer { self.afterDictationCard(in: 0.1) }
			if back == .ready {
				switch DictationTarget.decide(target.facts(isLocked: WakeEnvironment.isScreenLockedNow())) {
				case .paste:
					if self.pasteDictation(text, into: target, isBroughtBack: true),
						self.config.dictation.isSoundEnabled
					{
						self.playChime(.dictateDone)
					}
				case .hold(let elsewhere):
					self.showHeld(
						text, target: target, elsewhere: elsewhere,
						inFront: NSWorkspace.shared.frontmostApplication?.localizedName)
				case .copyOnly(let refusal):
					self.showNotPasted(text, target: target, refusal: refusal)
				}
				return
			}
			let app = target.appName ?? "That app"
			let why: String
			switch back {
			case .appGone: why = "\(app) quit"
			case .windowGone: why = "That \(app) window closed"
			case .notInFront: why = "\(app) didn't come to the front"
			case .fieldNotFocused, .ready: why = "The cursor couldn't go back to that field"
			}
			Log.info(message: "dictation: couldn't bring back \(target) (\(back)); copied")
			Paster.copy(text: text)
			self.hud.notice(
				title: "Copied instead", detail: "\(why). Paste it with ⌘V.", icon: "doc.on.doc", hideAfter: 3)
		}
	}

	private func copyDictation(_ text: String, isConcealed: Bool = false) {
		Paster.copy(text: text, isConcealed: isConcealed)
		Log.info(message: "dictation: copied")
		hud.notice(title: "Copied", detail: "Paste it with ⌘V", icon: "doc.on.doc", hideAfter: 1.6)
		afterDictationCard(in: 1.8)
	}

	/// Once a dictation's card is gone: Zen's bar again if it's working on something, then what waited to be shown.
	private func afterDictationCard(in seconds: TimeInterval) {
		DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
			guard let self, self.listening == nil, self.speech == nil else { return }
			let model = self.hud.model
			if model.isVisible, model.phase == .moment, model.moment?.key == Self.dictationCardKey { return }
			if self.state == .thinking, !model.isVisible || model.phase != .moment {
				self.hud.thinking(prompt: self.workingPrompt, isResumed: true)
			}
			self.showDeferredBackground()
		}
	}

	private static func logReason(_ elsewhere: DictationTarget.Elsewhere, inFront: String?) -> String {
		switch elsewhere {
		case .otherApp: "another app is in front: \(inFront ?? "unknown")"
		case .otherWindow: "another window is in front"
		case .otherField: "another field has the cursor"
		}
	}

	private static func logReason(_ refusal: DictationTarget.Refusal, target: DictationTarget) -> String {
		switch refusal {
		case .password: "password field"
		case .locked: "the screen is locked"
		case .appQuit: "\(target) quit"
		case .windowClosed: "its window closed"
		}
	}

	/// Pastes the last dictation again (its shortcut, ⌥⇧V by default, or the menu).
	func pasteLastDictation() {
		guard let last = dictations.last else {
			hud.notice(
				title: "Nothing dictated yet", detail: "Hold \(config.dictation.dictateLabel) in any app and speak",
				icon: "text.cursor", hideAfter: 2)
			return
		}
		let target = DictationTarget.capture()
		switch DictationTarget.decide(target.facts(isLocked: WakeEnvironment.isScreenLockedNow())) {
		case .paste:
			if pasteDictation(last.text, into: target, isReplay: true), config.dictation.isSoundEnabled {
				playChime(.dictateDone)
			}
		case .hold(let elsewhere):
			showHeld(
				last.text, target: target, elsewhere: elsewhere,
				inFront: NSWorkspace.shared.frontmostApplication?.localizedName)
		case .copyOnly(let refusal):
			showNotPasted(last.text, target: target, refusal: refusal)
		}
	}

	/// Back to whatever Zen was doing before the dictation.
	private func endDictation() {
		goIdle(lingerSeconds: 0)
		if state == .thinking {
			hud.thinking(prompt: workingPrompt)
		}
		showDeferredBackground()
	}

	private func applyDictation(
		settings: DictationSettings, show: ShowSettings? = nil, screenAccess: ScreenAccess? = nil
	) {
		// Showing is looking: off with screen access off.
		let isShowEnabled = (show ?? config.show).isEnabled && (screenAccess ?? config.screenAccess) != .off
		dictationKeys.update(settings: settings, isShowEnabled: isShowEnabled)
		hud.model.dictationKey = settings.dictateGlyphs.last ?? settings.key.glyph
		hud.model.dictationKeyLabel = settings.dictateLabel
		hud.model.talkKeyLabel = settings.talkLabel
	}

	// MARK: Speaking

	/// `prompt`: what it answers, shown with it (nil: the reply before it, said again or gone on with).
	private func speak(text: String, then requested: ListenMode?, seq: Int? = nil, prompt: String? = nil) {
		let feed = SpeechFeed()
		feed.add(text)
		feed.finish()
		speak(feed: feed, display: text, seq: seq, prompt: prompt, then: requested)
	}

	/// Speaks a reply that may still be arriving (`feed`); `display` is what the voice bar shows meanwhile.
	private func speak(feed: SpeechFeed, display: String, seq: Int?, prompt: String?, then requested: ListenMode?) {
		// No mic connected, or Zen is paused: listening for a follow-up would only replace the reply with an error.
		let next = requested == .followUp && (!AudioCapture.hasInputDevice || isPaused) ? nil : requested
		stopSpeaking()
		let current = Speech(seq: seq)
		speech = current
		armBargeIn()
		state = .speaking(then: next)
		lastReply = SpeechText.cleaned(text: display)
		lastReplyText = display
		if let prompt { replyPrompt = prompt }
		hud.speaking(reply: lastReplyText, prompt: replyPrompt)
		MainActor.assumeIsolated { SketchSession.shared.replySpeakingStarted(seq: seq) }
		let onEvent: (Speaker.Event) -> Void = { [weak self] event in
			switch event {
			case .started:
				if let seq {
					self?.timings[seq]?.mark(.firstSound)
					self?.logTiming(seq: seq)
				}
			case .sentenceStarted(let index):
				MainActor.assumeIsolated { SketchSession.shared.sentenceStarted(index) }
			case .fellBack:
				break
			}
		}
		speaker.speak(feed: feed, config: config, onEvent: onEvent) { [weak self, weak current] in
			guard let self, let current, current === self.speech else { return }
			MainActor.assumeIsolated { SketchSession.shared.replyEnded() }
			self.stopSpeaking()
			if let next, self.shouldListen(next, after: current) {
				self.beginListening(mode: next)
			} else {
				let linger = self.readingSeconds(text: self.lastReply)
				self.hud.replied(reply: self.lastReplyText, prompt: self.replyPrompt, hideAfter: linger)
				self.goIdle(lingerSeconds: linger)
			}
		}
	}

	/// After a reply: a follow-up window opens only when Zen asked something (Settings → Follow-up listening), and
	/// never once you've said you're done. `lastReply` is the whole reply by now, streamed or not.
	private func shouldListen(_ mode: ListenMode, after speech: Speech) -> Bool {
		guard !isPaused else { return false }  // paused while it spoke
		guard mode == .followUp else { return true }
		if let seq = speech.seq, seq == leaveAfterSeq {
			Log.info(message: "follow-up: skipped (you said you're done)")
			return false
		}
		let isListening = FollowUp.shouldListen(after: lastReply, mode: config.followUp)
		let reason = FollowUp.asksQuestion(lastReply) ? "Zen asked" : "no question"
		Log.info(
			message: "follow-up: \(isListening ? "listening" : "skipped") (\(reason), \(config.followUp.rawValue))")
		return isListening
	}

	private func stopSpeaking() {
		if let stream = streamingReply {
			// Still being written. Its next sentence used to start talking again, and once it was all written the whole
			// reply was said from the start: Esc couldn't silence it.
			replies.silenced(seq: stream.seq)
			stream.feed.finish()
			streamingReply = nil
		}
		dippedAt = nil
		guard speech != nil else {
			if isPlayingSample { speaker.stop() }  // a task's result, a step, a goodbye, a voice sample
			return
		}
		speech = nil  // first, so the speaker's completion for it is ignored
		speaker.stop()
		MainActor.assumeIsolated { SketchSession.shared.replyEnded() }
	}

	// MARK: Speed (docs/zen/SPEED-PLAN.md)

	/// Starts timing request `seq`, from the utterance it came from (typed requests start at sending).
	private func startTiming(seq: Int) {
		let marks = utteranceMarks.flatMap { Date().timeIntervalSince($0.transcribed) < 5 ? $0 : nil }
		utteranceMarks = nil
		var timing = TurnTiming(seq: seq, engine: config.engine.rawValue, mode: marks?.mode ?? "typed")
		if let marks {
			if let spoke = marks.spoke { timing.mark(.spoke, at: spoke) }
			if let ended = marks.ended { timing.mark(.ended, at: ended) }
			timing.mark(.transcribed, at: marks.transcribed)
		}
		timing.mark(.sent)
		timings[seq] = timing
		timings = timings.filter { $0.key > seq - 10 }  // a few in flight at most
	}

	private func logTiming(seq: Int?) {
		guard let seq, let timing = timings.removeValue(forKey: seq) else { return }
		Log.info(message: timing.summary)
	}

	/// A finished sentence of the reply to request `seq`: spoken now if Zen is free, or streamed visually into the
	/// notch in Silent mode / on a muted Mac (T1), so it appears while the rest is written. The result finalizes it.
	private func replySentence(text: String, seq: Int) {
		guard brainTask == .working else { return }
		if streamingReply == nil, config.isSilentMode || SoundOutput.isMuted || streamingVisualReply.isActive {
			let prompt = sent[seq]?.shown ?? lastPrompt
			let wasActive = streamingVisualReply.isActive
			guard
				let display = streamingVisualReply.receive(
					sentence: text, seq: seq, prompt: prompt, isFree: isFreeToStreamVisual, replies: &replies)
			else { return }
			if !wasActive { timings[seq]?.mark(.firstSentence) }
			lastReply = SpeechText.cleaned(text: display)
			lastReplyText = display
			replyPrompt = streamingVisualReply.prompt
			hud.streamingReply(text: display, prompt: streamingVisualReply.prompt)
			return
		}
		switch replies.sentence(of: seq, saying: streamingReply?.seq) {
		case .leave: return
		case .add:
			guard let stream = streamingReply else { return }
			// A request sent meanwhile can have been taken into it: it's that one's reply too by now.
			streamingReply?.seq = seq
			speech?.seq = seq
			stream.feed.add(text)
			hud.speaking(reply: stream.feed.texts.joined(separator: " "), prompt: replyPrompt)
		case .begin:
			timings[seq]?.mark(.firstSentence)
			// Only when nothing else has the voice or the mic: otherwise the reply comes as a whole.
			guard isFreeToSpeak else { return replies.missed(seq: seq) }
			let feed = SpeechFeed()
			feed.add(text)
			speak(feed: feed, display: text, seq: seq, prompt: sent[seq]?.shown ?? lastPrompt, then: .followUp)
			streamingReply = (seq, feed)
		}
	}

	/// Nothing else has the voice or the mic, and nothing else waits to be said.
	private var isFreeToSpeak: Bool {
		guard !config.isSilentMode, listening == nil, unread.isEmpty, speech == nil, confirmations.isEmpty,
			!SoundOutput.isMuted
		else {
			return false
		}
		switch state {
		case .thinking: return true
		case .idle: return deferredBackground.isEmpty
		case .starting, .listening, .speaking: return false
		}
	}

	/// Silent mode or a muted Mac, with nothing else holding the notch or listening: stream reply sentences visually.
	private var isFreeToStreamVisual: Bool {
		guard config.isSilentMode || SoundOutput.isMuted,
			listening == nil, unread.isEmpty, speech == nil, confirmations.isEmpty
		else {
			return false
		}
		switch state {
		case .thinking: return true
		case .idle: return deferredBackground.isEmpty
		case .starting, .listening, .speaking: return false
		}
	}

	/// Listens while Zen speaks (headphones, the Mac's own mic) so you can talk over it.
	private func armBargeIn() {
		dippedAt = nil
		isHeadsetMicKept = audio.isRunning && audio.isBluetoothInput
		let isHeadsetHeld = headsetMicHeldUntil != nil && isHeadsetMicKept
		headsetMicHeldUntil = nil  // speaking holds it now, as long as Zen talks
		// A headset's mic hears Zen's own voice: until Parakeet can read what it hears, a sound there would cut Zen off
		// (1 Dec 19:29, right after launch). The Mac's mic with headphones on doesn't hear Zen: Silero alone will do.
		isBargeInArmed =
			config.isInterruptByVoiceEnabled && VoiceActivity.isAvailable && !isPaused && Date() > bargeInOffUntil
			&& (isHeadsetHeld || BargeInMic.isUsableNow()) && (ParakeetEngine.isReady || !isHeadsetMicKept)
		guard isBargeInArmed else { return }
		if !audio.isRunning { audio.preferredInput = MicrophoneChoice.builtIn }
		voice.reset()
		audioQueue.async { self.voice.clearAudio() }
	}

	/// A Silero reading while Zen speaks: step back at a sound, stop for real speech, carry on otherwise.
	private func voiceReading() {
		let isWaiting = listening == nil && speech == nil && isWakeMicWanted
		voice.isQuietSkipped = isWaiting  // also set at once by every change of state (`updateMic`)
		if isWaiting {
			wakeReading()
			return
		}
		guard case .speaking = state, isBargeInArmed, Date() > bargeInOffUntil, speech != nil, !isCheckingShortSound,
			!isCheckingCutIn
		else { return }
		let dippedFor = dippedAt.map { Date().timeIntervalSince($0) } ?? 0
		switch BargeIn.step(speechChunks: voice.speechChunks, isDipped: dippedAt != nil, dippedFor: dippedFor) {
		case .none: break
		case .dip:
			guard Date() >= echoQuietUntil else { break }  // most likely the same echo again
			dippedAt = Date()
			speaker.setDipped(true)
		case .takeOver: checkCutIn()
		case .checkShort: checkShortSound()
		}
	}

	/// Speech over Zen's voice. A mic can hear Zen too (a headset's, with the lid closed), so Parakeet reads it first:
	/// only words that aren't Zen's own stop it (docs/zen/CUT-OFF-PLAN.md). Zen's voice stays down meanwhile.
	private func checkCutIn() {
		// Just heard itself: the same echo isn't read again, and Zen's voice stays up.
		guard Date() >= echoQuietUntil else {
			if dippedAt != nil {
				dippedAt = nil
				speaker.setDipped(false)
			}
			return
		}
		guard ParakeetEngine.isReady else {
			// Only armed this way when the mic can't hear Zen (`armBargeIn`).
			guard !isHeadsetMicKept else { return }
			return takeOver()
		}
		let said = speaker.saidSoFar ?? ""
		isCheckingCutIn = true
		if dippedAt == nil {
			dippedAt = Date()
			speaker.setDipped(true)
		}
		// From just before the speech began, as Silero's readings come a moment after the sound.
		let began = voice.speechStartedAt ?? Date()
		let seconds = min(
			Constants.cutInCheckMaxSeconds, max(Constants.cutInCheckMinSeconds, Date().timeIntervalSince(began) + 0.3))
		let bytes = Int(seconds * Double(Constants.micBytesPerSecond)) & ~1
		let pcm = audioQueue.sync { Data(ring.suffix(bytes)) }
		let end = Date()
		let played = ducker.played
		let current = speech
		Task.detached(priority: .userInitiated) { [weak self] in
			let samples = ParakeetSession.floats(from: pcm)
			let heard = (try? await ParakeetEngine.shared.transcribe(samples: samples)) ?? ""
			var verdict = BargeIn.verdict(heard: heard, zenSaid: said)
			// Not Zen's voice: maybe the Mac's other sound (music in the headphones, a video), which isn't you either.
			var macNote: String?
			if verdict == .you {
				let check = await ComputerSound.check(
					heard: heard, mic: samples, end: end, played: played, stripsShort: true, transcribe: Self.transcribe
				)
				if let note = check.note, check.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
					macNote = note
					verdict = .echo
				}
			}
			DispatchQueue.main.async {
				guard let self else { return }
				self.isCheckingCutIn = false
				guard let current, current === self.speech, case .speaking = self.state else { return }
				guard verdict != .you else {
					self.falseCutIns = []
					self.takeOver(heard: heard)
					return
				}
				let what: String
				switch verdict {
				case .echo: what = macNote.map { "the Mac's other sound, \($0)" } ?? "Zen's own voice"
				case .brief: what = "a word, not a request"
				case .nothing, .you: what = "a sound, no words"
				}
				Log.info(message: "barge-in: heard \(what) (\"\(heard.prefix(60))\"); carrying on")
				self.dippedAt = nil
				self.speaker.setDipped(false)
				self.echoQuietUntil = Date().addingTimeInterval(Constants.echoQuietSeconds)
				// "Okay" or "mm-hmm" is you listening, not a sign that the mic hears Zen.
				if verdict != .brief { self.noteFalseCutIn() }
			}
		}
	}

	/// You're talking over Zen: it stops, and what you say goes back with what you'd heard. `heard`: what the check read.
	private func takeOver(heard: String? = nil) {
		guard let progress = speaker.progress else { return }
		let words = heard.map { " (\"\($0.prefix(60))\")" } ?? ""
		Log.info(message: "barge-in: you talked over Zen\(words) after \"\(progress.heard.suffix(80))\"")
		let said = speaker.saidSoFar
		dropReplyBeingWritten()  // your change gets a new one
		stopSpeaking()
		interruptedReply = progress
		isCutOffByVoice = true
		beginListening(mode: .manual, isBargeIn: true, echoOf: said)
	}

	/// A command Zen does itself. It runs off the main thread (a first dark-mode switch asks for Automation and
	/// waits for your answer); if it can't be done, the request goes to the thread as usual.
	private func runQuick(command: QuickCommand, said: String) {
		let marks = utteranceMarks
		utteranceMarks = nil
		goIdle()
		let stops = stopCount
		switch command {
		case .openApp, .openSite: computer.youSwitched()  // what a task is typing elsewhere doesn't go there
		default: break
		}
		DispatchQueue.global(qos: .userInitiated).async { [weak self] in
			let reply = command.run()
			DispatchQueue.main.async {
				guard let self else { return }
				if let reply {
					let total = marks?.spoke.map {
						String(format: " · %.2f s from speech end", Date().timeIntervalSince($0))
					}
					Log.info(message: "quick: \(command) -> \"\(reply)\"\(total ?? "")")
					// Done is done, also when it was stopped.
					self.brain.note(text: command.note(said: said, reply: reply))
				}
				switch self.ownReply(reply, stops: stops) {
				case .askEngine:
					Log.info(message: "quick: \(command) didn't work; asking the thread")
					self.utteranceMarks = marks
					self.sendToThread(text: said, isShown: false)
				case .say(let reply): self.speak(text: reply, then: nil, prompt: said)
				case .show(let reply): self.hud.notice(title: reply, icon: "bolt.fill", hideAfter: 2)
				case .muted(let reply): self.showMuted(text: reply, prompt: said)
				case .nothing: break
				}
			}
		}
	}

	/// "Talk slower", "turn on Hey Zen", "be quiet for an hour": Zen's own settings, changed at once with no AI
	/// (FOUNDATION-PLAN §11). The reply comes at the new speed, or on screen when Zen is to be quiet.
	private func runSetting(command: SettingCommand, said: String) {
		utteranceMarks = nil
		goIdle()
		if case .pause(let minutes) = command {
			Log.info(message: "setting: \(command)")
			pause(minutes: minutes)  // says so itself
			return
		}
		let change = command.applied(to: config)
		Log.info(message: "setting: \(command) -> \"\(change.reply)\"")
		if change.config != config { onChangeConfig?(change.config) }
		brain.note(text: OwnReply.note(said: said, reply: change.reply))
		switch ownReply(change.reply, stops: stopCount) {
		case .say(let reply): speak(text: reply, then: nil, prompt: said)
		case .show(let reply):
			let detail = config.isSilentMode ? "Replies show here without being spoken" : ""
			hud.notice(title: reply, detail: detail, icon: command.icon, hideAfter: 2.4)
		case .muted(let reply): showMuted(text: reply, prompt: said)
		case .askEngine, .nothing: break
		}
	}

	/// Silent mode said for a while ends by itself then, by the clock, asleep or not (as a pause does). Kept in the
	/// config, so a relaunch meanwhile ends it on time too.
	private func endQuietOnTime() {
		guard config.isSilentMode, let until = config.silentModeUntil else { return }
		DispatchQueue.main.asyncAfter(wallDeadline: .now() + max(0, until.timeIntervalSinceNow)) { [weak self] in
			guard let self, self.config.isSilentMode, self.config.silentModeUntil == until else { return }
			Log.info(message: "setting: quiet time is over")
			var config = self.config
			config.isSilentMode = false
			config.silentModeUntil = nil
			self.onChangeConfig?(config)
		}
	}

	private func ownReply(_ reply: String?, stops: Int) -> OwnReply {
		OwnReply.after(
			reply, wasStopped: stops != stopCount, isFree: isIdleForQuickReply, isSilentMode: config.isSilentMode,
			isMuted: SoundOutput.isMuted)
	}

	/// Small talk answered on the Mac. If the model can't (busy, too slow), the thread answers as usual.
	private func runSmallTalk(said: String, endsConversation: Bool = false) {
		let marks = utteranceMarks
		utteranceMarks = nil
		goIdle()
		let stops = stopCount
		Task { [weak self] in
			let reply = await SmallTalk.reply(to: said)
			DispatchQueue.main.async {
				guard let self else { return }
				let next = self.ownReply(reply, stops: stops)
				// Stopped: what it would have said isn't part of the conversation.
				guard next != .nothing else { return }
				if let reply {
					let total = marks?.spoke.map {
						String(format: " · %.2f s from speech end", Date().timeIntervalSince($0))
					}
					Log.info(message: "small talk: \"\(reply)\"\(total ?? "")")
					self.brain.note(
						text:
							"[Zen answered small talk on its own: the user said \"\(said)\" and Zen said \"\(reply)\".]"
					)
				}
				switch next {
				case .askEngine:
					Log.info(message: "small talk: no reply on this Mac; asking the thread")
					self.utteranceMarks = marks
					self.sendToThread(text: said, isShown: false, endsConversation: endsConversation)
				case .say(let reply):
					self.speak(text: reply, then: endsConversation ? nil : .followUp, prompt: said)
				case .show(let reply): self.hud.notice(title: reply, icon: "bubble.left.fill", hideAfter: 2.5)
				case .muted(let reply): self.showMuted(text: reply, prompt: said)
				case .nothing: break
				}
			}
		}
	}

	/// Zen just asked you something, or is still on your request: "okay", "no" or "perfect" on their own answer it
	/// rather than end the conversation.
	private var isAnsweringZen: Bool {
		if brainTask == .working { return true }
		return FollowUp.asksQuestion(lastReply)
			&& Date().timeIntervalSince(lastReplyAt) < Constants.answerWindowSeconds
	}

	/// You said you're done ("thanks", "that's all", "you can go", "bye"): Zen answers in a word or two, or not at all,
	/// stops listening and rests. Nothing goes to the AI, which gets a note for next time. A request or task still
	/// running carries on out of sight and reports when it's done, without a follow-up window after it. `isQuiet`: you
	/// cut Zen off to say it, so it doesn't answer.
	private func endConversation(closer: Closer, said: String, isQuiet: Bool = false) {
		let marks = utteranceMarks
		utteranceMarks = nil
		stopSpeaking()
		interruptedReply = nil
		pausedReply = nil
		leaveAfterSeq = requestSeq
		if canSendToBackground { isThreadShown = false }  // its result comes back once you're free
		let isWorking = brainTask == .working || !tasks.isEmpty
		closerCount += 1
		let reply = isQuiet ? nil : closer.reply(variant: closerCount, isWorking: isWorking)
		let parts = closer.parts.sorted().map(\.rawValue).joined(separator: "+")
		let total = marks?.spoke.map { String(format: " · %.2f s from speech end", Date().timeIntervalSince($0)) }
		Log.info(message: "closer [\(parts)]: \(reply.map { "\"\($0)\"" } ?? "quiet")\(total ?? "")")
		brain.note(
			text:
				"[The user ended the conversation with \"\(said)\"; Zen \(reply.map { "said \"\($0)\"" } ?? "went quiet") on its own.]"
		)
		goIdle()
		// You're done: the headset's mic goes once Zen has had its word, so they're back in music mode right away
		// rather than in call mode for the rest of the hold.
		let letGoOfMic: () -> Void = { [weak self] in self?.holdHeadsetMic(false) }
		if let reply {
			hud.notice(title: reply, icon: "hand.wave.fill", hideAfter: 1.6)
			if config.isSilentMode || !testVoice(text: reply, onEvent: { _ in }, completion: letGoOfMic) {
				letGoOfMic()
			}
			return
		}
		letGoOfMic()
		if !closer.parts.isDisjoint(with: Closer.leavingParts) {
			hud.notice(
				title: "Here when you need me", detail: isWorking ? "I'll tell you when it's done" : "",
				icon: "hand.wave.fill", hideAfter: isWorking ? 2.2 : 1.4)
		} else {
			hud.hide(after: 0.3)  // "okay", "got it": nothing to add
		}
	}

	/// Long work: what Zen is doing is said once it has taken a few seconds, then at most every so often, so it never
	/// goes quiet on you. Only while nothing else talks or listens.
	private func sayProgress(tool: String, summary: String) {
		let now = Date()
		guard brainTask == .working, !config.isSilentMode, listening == nil, speech == nil, !speaker.isSpeaking,
			confirmations.isEmpty, let label = Intent.spokenStep(tool: tool, summary: summary),
			now.timeIntervalSince(lastSentAt) >= Intent.progressAfterSeconds(for: tool),
			now.timeIntervalSince(lastProgressAt) >= Constants.progressEverySeconds
		else { return }
		lastProgressAt = now
		_ = testVoice(text: label, onEvent: { _ in }, completion: {})
	}
	private var lastProgressAt = Date.distantPast
	/// The request that ran a command or changed files (the first run's last step).
	private var jobToolSeq: Int?

	/// A quick command's reply is spoken only when nothing else is going on.
	private var isIdleForQuickReply: Bool { state == .idle && listening == nil && speech == nil }

	/// A cut-in that wasn't you: Zen's own voice, a sound, or no words after it. Two in a row within a minute: the mic is
	/// probably hearing Zen, so Zen stops listening while it speaks for a while.
	private func noteFalseCutIn() {
		let now = Date()
		falseCutIns = falseCutIns.filter { now.timeIntervalSince($0) < 60 } + [now]
		guard falseCutIns.count >= 2 else { return }
		falseCutIns = []
		bargeInOffUntil = now.addingTimeInterval(Constants.bargeInOffSeconds)
		Log.info(message: "barge-in: off for \(Int(Constants.bargeInOffSeconds / 60)) min, the mic may be hearing Zen")
	}

	/// A short sound while Zen spoke: a word like "stop" or "wait" stops it; anything else (a cough, "mm-hmm") and
	/// it carries on.
	private func checkShortSound() {
		dippedAt = nil
		guard ParakeetEngine.isReady else {
			speaker.setDipped(false)
			return
		}
		isCheckingShortSound = true
		let bytes = Int(Constants.shortSoundSeconds * Double(Constants.micBytesPerSecond)) & ~1
		let pcm = audioQueue.sync { Data(ring.suffix(bytes)) }
		let current = speech
		let said = speaker.saidSoFar ?? ""
		let end = Date()
		let played = ducker.played
		Task.detached(priority: .userInitiated) { [weak self] in
			let samples = ParakeetSession.floats(from: pcm)
			var text = (try? await ParakeetEngine.shared.transcribe(samples: samples)) ?? ""
			// A "stop" in a song playing on the Mac isn't you saying it.
			if BargeIn.isStopWord(text) {
				let check = await ComputerSound.check(
					heard: text, mic: samples, end: end, played: played, stripsShort: true, transcribe: Self.transcribe)
				if let note = check.note {
					Log.info(message: "barge-in: \"\(text)\" was \(note)")
					text = check.text
				}
			}
			DispatchQueue.main.async {
				guard let self else { return }
				self.isCheckingShortSound = false
				guard let current, current === self.speech else { return }
				// Zen's own "thanks" or "no" coming back through the mic isn't you saying it.
				if BargeIn.isStopWord(text), BargeIn.verdict(heard: text, zenSaid: said) == .you {
					self.stopReplyByVoice(word: text)
				} else {
					self.speaker.setDipped(false)
				}
			}
		}
	}

	/// "Stop" or "wait" while Zen spoke: it stops, keeps the reply on screen, and "go on" picks it back up.
	private func stopReplyByVoice(word: String) {
		Log.info(message: "barge-in: \"\(word)\" stopped the reply")
		pausedReply = speaker.progress?.unheard
		dropReplyBeingWritten()
		stopSpeaking()
		let linger = readingSeconds(text: lastReply)
		hud.replied(reply: lastReplyText, prompt: replyPrompt, hideAfter: linger)
		goIdle(lingerSeconds: linger)
	}

	/// Whether a listen can start early: talking to Zen (not dictating).
	private func isHandsOffOrHeld(_ current: Listening) -> Bool { current.mode.isForZen }

	/// Where a request goes in the thread, or nil when Zen handles it itself (stop, background, switching engines, the
	/// pet, quick commands, answering a card, stop / repeat / go on after a cut-in).
	private func threadRoute(
		text said: String, isHandsFree: Bool = false
	) -> (request: String, isShown: Bool, endsConversation: Bool)? {
		// "Done" for the one task that waits for you answers it here (`handleUtterance`), not in the conversation.
		if yourTurns.count == 1, YourTurnSpeech.isDone(text: said) { return nil }
		var text = said
		var endsConversation = false
		if !Intent.isStopCommand(text: text) {
			switch Closer.read(text: text, isAnswering: isAnsweringZen) {
			case .closer: return nil  // Zen ends the conversation itself
			case .request(let request, let ends):
				text = request
				endsConversation = ends
			case nil: break
			}
		}
		if spokenConfirmationID != nil || Intent.petEnabled(text: text) != nil || Intent.isBackgroundCommand(text: text)
			|| Intent.isStopCommand(text: text) || guidedQuickCommand(text: text, isHandsFree: isHandsFree) != nil
			|| (SmallTalk.isSmallTalk(text: text) && SmallTalk.isAvailable)
		{
			return nil
		}
		if interruptedReply != nil || pausedReply != nil,
			Intent.isRepeatCommand(text: text) || Intent.isContinueCommand(text: text)
		{
			return nil
		}
		if config.isVoiceSwitchEnabled, Intent.engineSwitch(text: text) != nil { return nil }
		if let request = Intent.foregroundRequest(text: text) { return (request, true, endsConversation) }
		return (Intent.backgroundRequest(text: text) ?? text, false, endsConversation)
	}

	// MARK: The Mac's own sound (docs/zen/HEARING-THE-MAC.md)

	/// Parakeet's words for `samples` (16 kHz), "" if it can't read them.
	/// Parakeet's words for what the Mac played, or none while it loads: the sound alone decides then.
	private static func transcribe(_ samples: [Float]) async -> String {
		guard ParakeetEngine.isReady else { return "" }
		return (try? await ParakeetEngine.shared.transcribe(samples: samples)) ?? ""
	}

	/// What a listen heard, without the Mac's own sound: a song or a video that other apps played while Zen listened
	/// (`ComputerSound.check`). Right away when there's nothing to hold it against: the tap wasn't up (no System Audio
	/// Recording), or it was dictation. While Parakeet loads, only the sound is compared (no words for the Mac's).
	private func withoutTheMac(text: String, current: Listening, then: @escaping (String) -> Void) {
		let played = ducker.played
		guard current.mode.isForZen, current.injected == nil, !text.isEmpty,
			played.hasRecorded(since: current.startedAt)
		else { return then(text) }
		let end: Date
		let pcm: Data
		if let session = current.session as? ParakeetSession {
			pcm = audioQueue.sync { session.audioSoFar }
			end = current.micEndedAt ?? Date()
		} else if let audio = current.micAudio, let at = current.micEndedAt {
			pcm = audio
			end = at
		} else {
			pcm = audioQueue.sync { ring }
			end = Date()
		}
		// At most what the tap keeps.
		let limit = Int(Double(PlayedAudio.capacity) / 48_000 * Constants.micSampleRate) * 2
		let tail = pcm.count > limit ? pcm.suffix(limit) : pcm
		Task.detached(priority: .userInitiated) {
			let check = await ComputerSound.check(
				heard: text, mic: ParakeetSession.floats(from: Data(tail)), end: end, played: played,
				transcribe: Self.transcribe)
			DispatchQueue.main.async {
				if let note = check.note { Log.info(message: "heard [\(current.mode)]: \(note)") }
				then(check.text)
			}
		}
	}

	// MARK: Dev: a file in place of the mic

	/// A file being heard in place of the mic (`testListen`).
	private var testFeed: (pcm: Data, sent: Int, timer: Timer)?

	/// Dev-only (ZenDevHooks, Scripts/hear-test.sh): a listen in `mode` that hears `file` in real time instead of the mic,
	/// then silence until it ends, as with the lid closed. `mix`: a file of the Mac's own sound the mic also hears (a
	/// third as loud, a moment later), as from the speakers. A little room noise under both. The real mic stays closed,
	/// and what's heard is only logged ("hear test: heard …"): nothing goes to the AI.
	func testListen(file: URL?, mix: URL?, mode: ListenMode) {
		guard testFeed == nil, listening == nil else {
			Log.info(message: "hear test: busy")
			return
		}
		let pcm: Data
		do {
			let speech = try file.map { try ParakeetSession.floats(from: PCM.mono16k(file: $0)) } ?? []
			let other = try mix.map { try ParakeetSession.floats(from: PCM.mono16k(file: $0)) } ?? []
			let delay = Int(0.1 * Constants.micSampleRate)
			var samples = [Float](repeating: 0, count: max(speech.count, other.count + delay))
			for (i, value) in speech.enumerated() { samples[i] += value }
			for (i, value) in other.enumerated() { samples[i + delay] += value / 3 }
			var noise = SystemRandomNumberGenerator()
			for i in samples.indices { samples[i] += Float.random(in: -0.001...0.001, using: &noise) }
			pcm = Data(
				samples.flatMap { sample -> [UInt8] in
					let value = Int16(max(-1, min(1, sample)) * 32767)
					return [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
				})
		} catch {
			Log.info(message: "hear test: \(error.localizedDescription)")
			return
		}
		let startedAt = Date()
		let timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
			self?.feedTest(since: startedAt)
		}
		testFeed = (pcm, 0, timer)
		updateMic()  // the real mic closes
		Log.info(
			message: String(format: "hear test: %.1f s of audio as the mic, %@", Double(pcm.count) / 32000, "\(mode)"))
		beginListening(mode: mode)
		listening?.isTest = true
	}

	#if ZEN_DEV_HOOKS
		/// Dev-only (ZenDevHooks, Scripts/dictation-test.sh): a dictation begun where you are now and finished with
		/// `text` after `seconds`, without the mic, so a script can check where its words go.
		func devDictate(text: String, seconds: TimeInterval) {
			let target = DictationTarget.capture()
			Log.info(message: "dev dictate: began in \(target)")
			DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
				self?.handleUtterance(text: text, mode: .dictation(target))
			}
		}

		/// Dev-only (ZenDevHooks, Scripts/typing-test.sh): a confirm card as the brain shows one, as if you had just
		/// asked Zen something, so a script can see when Return answers it. The brain has no such card.
		func devConfirm(question: String, element: Int? = nil) {
			returnKey.wasWithZen()
			let id = "dev-\(Int(Date().timeIntervalSince1970 * 1000))"
			Log.info(message: "dev confirm: \(id)")
			handleBrain(
				event: .confirm(
					id: id, question: question, detail: "A test card (Scripts/typing-test.sh).",
					target: element.map { .element($0) }, job: nil))
		}

		/// Dev-only (ZenDevHooks, Scripts/problems-test.sh): a failure's card, by its variant ("limit/wait"). Its buttons
		/// only log what they'd do, unless `isReal`.
		func devForceProblem(name: String, isReal: Bool) {
			guard let problem = Problem.example(named: name, engine: config.engine) else {
				return Log.info(message: "dev forceProblem: no \(name)")
			}
			show(problem: problem, isRehearsal: !isReal)
		}

		/// Dev-only: the disk check as it runs every 15 s, as though "full" began under `lowBytes`.
		func devCheckDisk(lowBytes: Int64) {
			var warning = DiskWarning(lowBytes: lowBytes, roomBytes: lowBytes + lowBytes / 2)
			let free = DiskWarning.freeBytes()
			Log.info(
				message:
					"dev diskCheck: \(free.map(Problem.gigabytes) ?? "unknown") free, full under \(Problem.gigabytes(lowBytes))"
			)
			guard warning.check(free: free) else { return }
			deliver(background: .problem(.diskFull(freeBytes: warning.warnedFree ?? 0), seq: nil))
		}

		func devListProblems() {
			Log.info(
				message:
					"dev problems: \(Problem.examples(engine: config.engine).map(\.variant).joined(separator: " "))")
		}

		/// Dev-only (Scripts/problems-test.sh): the engine's tool counts as not installed and the brain stops, so the
		/// next request finds out as it would on a Mac without it; off again, the brain starts as usual.
		func devEngineMissing(isOn: Bool) {
			Log.info(message: "dev engineMissing: \(isOn ? "on" : "off")")
			brain.isEngineMissingForTest = isOn
			if isOn { brain.stop() } else { brain.start(isAsked: false) }
		}

		/// Dev-only: an engine's answer for nobody's request, or task `job`'s, down the path a real one takes.
		func devEngineResult(text: String, isError: Bool, job: String? = nil) {
			Log.info(message: "dev engineResult: \(isError ? "error" : "reply")\(job.map { " for \($0)" } ?? "")")
			handleBrain(
				event: .result(text: text, isError: isError, job: job, isDelegated: false, unspoken: nil, seq: nil))
		}

		/// Dev-only (ZenDevHooks): presses the card's first or second button, as a click would.
		func devPressCard(isPrimary: Bool) {
			// A reply with buttons under it (a muted Mac's Turn sound up, then Copy).
			if hud.model.isVisible, hud.model.phase == .replied, let first = hud.model.action {
				guard let action = isPrimary ? first : hud.model.secondaryAction else {
					return Log.info(message: "dev pressCard: no such button")
				}
				Log.info(message: "dev pressCard: \(action.title)")
				return action.perform()
			}
			guard hud.model.isVisible, hud.model.phase == .moment, let moment = hud.model.moment else {
				return Log.info(message: "dev pressCard: no card")
			}
			guard let action = isPrimary ? moment.primary : moment.secondary else {
				return Log.info(message: "dev pressCard: no such button")
			}
			Log.info(message: "dev pressCard: \(action.title)")
			action.perform()
		}

		/// Dev-only (ZenDevHooks, Scripts/task-test.sh): the brain says a task is in `status`, as if one were running,
		/// so the island's cards can be checked without Claude doing any work. "gone" takes the test card away. `step`
		/// and `steps` (what each did) are what a cut-off task's event carries; `engine`, the one it runs on.
		func devTask(
			job: String, name: String, status: String, step: Int? = nil, steps: [String] = [],
			engine: String = EngineID.claude.rawValue
		) {
			Log.info(message: "dev task: \(job) [\(name)] \(status) on \(engine)")
			if status == "gone" {
				tasks.removeAll { $0.job == job }
				MainActor.assumeIsolated { IslandState.shared.removeTask(id: job) }
				onStateChange?()
				return
			}
			let status = BrainBridge.TaskStatus(rawValue: status) ?? .unknown
			let steps = steps.map { BrainBridge.TaskStep(tool: "Bash", summary: $0) }
			handleBrain(event: .task(job: job, name: name, status: status, step: step, steps: steps, engine: engine))
		}

		/// Dev-only (ZenDevHooks, Scripts/task-test.sh): what the brain being ready does with the tasks it found cut off
		/// (the card, said once), without restarting it.
		func devTellCutOff() {
			Log.info(message: "dev tellCutOff: \(cutOffAtStart.count) task(s)")
			tellCutOffTasks()
		}

		/// Dev-only (ZenDevHooks, Scripts/task-test.sh): Continue, Discard or Stop on a task's card, as a click would.
		func devPressTask(job: String, button: String) {
			Log.info(message: "dev pressTask: \(job) \(button)")
			switch button {
			case "continue": continueTask(job: job)
			case "discard": discardTask(job: job)
			case "stop": stop(task: job)
			default: Log.info(message: "dev pressTask: no button \(button)")
			}
		}

		/// Dev-only (ZenDevHooks, Scripts/task-test.sh): Esc, as the key would press it.
		func devEscape() {
			Log.info(message: "dev escape: \(state)")
			escapePressed()
		}

		/// Dev-only (ZenDevHooks, Scripts/task-test.sh): the island's task cards, one line each (id, name, what the card
		/// says, its last line, its buttons, its steps, the engine it runs on), written to `out`.
		func devIslandTasks(out: String) {
			let lines = MainActor.assumeIsolated {
				IslandState.shared.tasks.map { task in
					let title = task.isDone ? task.outcomeTitle : task.progressTitle
					let buttons = task.canContinue ? "continue,discard" : "-"
					let steps = "\(task.steps):\(task.labels.suffix(8).joined(separator: "|"))"
					let line = [task.id, task.name, title, task.footnote(now: Date()), buttons, steps, task.engine]
					return line.joined(separator: "\t") + "\n"
				}
			}
			try? Data(lines.joined().utf8).write(to: URL(fileURLWithPath: out), options: .atomic)
		}

		/// Dev-only (ZenDevHooks, the "echo" action): echo cancelling on or off, to hear the difference.
		func setEchoCancelling(_ isOn: Bool) {
			audioQueue.async { self.liveEcho.isTurnedOff = !isOn }
			Log.info(message: "echo: cancelling turned \(isOn ? "on" : "off") (dev)")
		}

		/// Dev-only (ZenDevHooks, echo tests): a listen on the real mic, begun as holding the talk key begins one
		/// (`isPush`: the island shows a moment later; it ends after `seconds`, as letting go would) or as "Hey Zen"
		/// does (it ends when you stop). What's heard is only logged ("hear test: heard …"): nothing goes to the AI.
		func testListenLive(isPush: Bool, seconds: Double) {
			guard testFeed == nil, listening == nil else {
				Log.info(message: "hear test: busy")
				return
			}
			Log.info(message: "hear test: listening on the mic (\(isPush ? "as the talk key" : "hands-free"))")
			isPushToTalk = isPush
			beginListening(mode: .manual, isRevealDelayed: isPush)
			guard let current = listening else { return }
			current.isTest = true
			guard isPush else { return }
			DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
				guard let self, current === self.listening, !current.isFinishing else { return }
				self.isPushToTalk = false
				self.finishListening()
			}
		}
	#endif

	/// Sends the test file's audio due by now in 0.1 s blocks as the mic does, then silence while the listen goes on.
	private func feedTest(since startedAt: Date) {
		guard var feed = testFeed else { return }
		let elapsed = Date().timeIntervalSince(startedAt)
		let isOver = listening == nil || elapsed > Double(feed.pcm.count) / 32000 + 20
		guard !isOver else {
			feed.timer.invalidate()
			testFeed = nil
			updateMic()
			return
		}
		let block = 3200
		while feed.sent + block <= Int(elapsed * Constants.micSampleRate) * 2 {
			var data = Data(count: block)
			if feed.sent < feed.pcm.count {
				let end = min(feed.sent + block, feed.pcm.count)
				data.replaceSubrange(0..<(end - feed.sent), with: feed.pcm[feed.sent..<end])
			}
			receive(pcm: data)
			feed.sent += block
		}
		testFeed = feed
	}

	/// The session whose pauses Parakeet reads: a turn for Zen (not dictation), with Silero and Parakeet ready.
	private func pauseReader(for current: Listening) -> ParakeetSession? {
		guard current.mode.isForZen, VoiceActivity.isAvailable, ParakeetEngine.isReady else { return nil }
		return current.session as? ParakeetSession
	}

	/// A short pause: Parakeet transcribes what you've said so far (docs/zen/CUT-OFF-PLAN.md). Its words say how long
	/// the pause must last to end the turn, and a finished sentence goes out early from here.
	private func readPause(current: Listening, session: ParakeetSession, lastSpeech: Date) {
		current.isReadingPause = true
		let pcm = audioQueue.sync { session.audioSoFar }
		let end = Date()
		let played = ducker.played
		let isFollowed = played.hasRecorded(since: current.startedAt)
		Task.detached(priority: .userInitiated) { [weak self] in
			let samples = ParakeetSession.floats(from: pcm)
			var heard = (try? await ParakeetEngine.shared.transcribe(samples: samples)) ?? ""
			// The Mac's own sound comes off before anything goes out early.
			var note: String?
			if isFollowed {
				let check = await ComputerSound.check(
					heard: heard, mic: samples, end: end, played: played, transcribe: Self.transcribe)
				heard = check.text
				note = check.note
			}
			DispatchQueue.main.async {
				guard let self else { return }
				current.isReadingPause = false
				guard current.mode.isForZen else { return }
				if let note, note != current.macNote {
					current.macNote = note
					Log.info(message: "pause read: \(note)")
				}
				// Still the same listen, and nothing said since.
				guard current === self.listening, !current.isFinishing, self.voice.lastSpeechAt == lastSpeech else {
					return
				}
				let text = current.heard(heard.trimmingCharacters(in: .whitespacesAndNewlines))
				if current.isTest {
					Log.info(
						message: String(
							format: "hear test: pause read \"%@\" (%.1f s of audio, %.1f s of speech)", text,
							Double(pcm.count) / Double(Constants.micBytesPerSecond), self.voice.speechSeconds))
				}
				current.pauseRead = (lastSpeech, text)
				self.startEarly(current: current, text: text, lastSpeech: lastSpeech)
				self.checkEndOfSpeech()
			}
		}
	}

	/// Parakeet's words at a pause read as a finished sentence: the request goes out now, while Zen keeps listening.
	/// If you say nothing more, the reply was already on its way; if you talk on, it's dropped.
	private func startEarly(current: Listening, text: String, lastSpeech: Date) {
		// What you said before it goes first.
		guard !current.isTest, isHandsOffOrHeld(current), earlyStart == nil, unread.isEmpty, brainTask == .idle,
			pendingFiles.isEmpty, spokenConfirmationID == nil, isOnline, !voice.isSpeech,
			// The read so far has words in another alphabet from someone who speaks only English: misheard, and the final
			// read says something else (16 Dec).
			!(config.otherLanguages.isEmpty && Closer.hasOtherAlphabet(text: text)),
			// What's shown with ⌥⌘ is matched when you let go; "next" in a walkthrough is the walkthrough's;
			// "leave it up" pins an active sketch without sending a request.
			!current.isShowIntent, !isWalkthroughCommand(text),
			!MainActor.assumeIsolated { SketchSession.shared.isShowing && SketchLifetime.isKeepUp(text) },
			EndOfSpeech.isComplete(transcript: text),
			let route = threadRoute(text: text, isHandsFree: current.isHandsFree)
		else { return }
		requestSeq += 1
		let seq = requestSeq
		brainTask = .working
		MainActor.assumeIsolated {
			_ = PointSession.shared.receive(.newRequest)
			_ = SketchSession.shared.receive(.newRequest)
			WalkthroughSession.shared.personAsked(route.request)
		}
		// It may be answered before you're done.
		remember(SentRequest(shown: route.request, text: route.request, files: []), seq: seq)
		computer.startsOver(owner: nil)
		noteContext(current.context, seq: seq)
		brain.say(
			text: Self.message(text: route.request, files: [], context: current.context), seq: seq,
			interrupted: interruptedReply)
		earlyStart = EarlyStart(
			seq: seq, text: text, request: route.request, isShown: route.isShown,
			endsConversation: route.endsConversation, sentAt: Date())
		var timing = TurnTiming(seq: seq, engine: config.engine.rawValue, mode: "\(current.mode) · early")
		timing.mark(.spoke, at: lastSpeech)
		timing.mark(.transcribed)
		timing.mark(.sent)
		timing.screenNote = current.context?.note.count
		timings[seq] = timing
		Log.info(
			message: String(
				format: "early start: sent %.2f s after you stopped: %@", Date().timeIntervalSince(lastSpeech), text))
	}

	/// The early start was right: everything a send shows, without sending again.
	private func confirmEarly(_ early: EarlyStart, final: String) {
		if EndOfSpeech.sameWords(early.text, final) {
			Log.info(message: "early start kept (same words)")
		} else {
			Log.info(message: "early start kept (the same request, read again as: \(final))")
		}
		returnKey.wasWithZen()
		utteranceMarks = nil
		playChime(.sent)
		if !isHearingYou { hud.model.attachments = pendingFiles }  // an early start has none of its own
		lastPrompt = early.request
		activity = ""
		MainActor.assumeIsolated { IslandState.shared.asked(prompt: early.request, seq: early.seq) }
		isThreadShown = early.isShown
		if early.endsConversation { leaveAfterSeq = early.seq }
		interruptedReply = nil
		pausedReply = nil
		lastSentAt = early.sentAt
		if isHearingYou {
			// You're already saying more: the bar stays with it.
		} else if early.isShown {
			// It may be answered already (an error comes at once): then that's next, not "Thinking" for good.
			if brainTask == .working { hud.thinking(prompt: early.request) }
			goIdle()
		} else {
			hud.notice(title: "On it", detail: early.request, icon: "tray.and.arrow.down", hideAfter: 1.4)
			goIdle(lingerSeconds: 1.4)
		}
		onStateChange?()
	}

	/// You kept talking after an early start: it's stopped, and whatever comes back for it is ignored.
	private func abandonEarly(_ early: EarlyStart, final: String? = nil) {
		let saidMore =
			final.map { final in
				final.split(separator: " ").count > early.text.split(separator: " ").count
			} ?? true
		Log.info(
			message: saidMore
				? "early start dropped: you kept talking"
				: "early start dropped: read again as something else: \(final ?? "")")
		replies.dropped(seq: early.seq)
		MainActor.assumeIsolated { IslandState.shared.dropped(seq: early.seq) }
		timings[early.seq] = nil
		deferredBackground.removeAll { event in
			if case .result(_, _, _, let seq) = event { return seq == early.seq }
			if case .problem(_, let seq) = event { return seq == early.seq }
			return false
		}
		// Only itself: something newer may be what's running.
		if brainTask == .working {
			if requestSeq == early.seq { brainTask = .cancelled }
			brain.interrupt(upTo: early.seq)
		}
	}

	/// What you said right after cutting Zen off: stop, repeat or carry on are handled here, without the AI.
	/// Returns false for anything else, which goes to the thread with what you'd heard.
	private func handleCutIn(text: String) -> Bool {
		let rest = pausedReply ?? interruptedReply?.unheard ?? ""
		// "Thanks", "got it, bye": you've heard enough. "Okay" or "no" on their own go to the thread with what you'd
		// heard, as before.
		if case .closer(let closer) = Closer.read(text: text, isAnswering: true) {
			interruptedReply = nil
			pausedReply = nil
			endConversation(closer: closer, said: text, isQuiet: true)
			return true
		}
		if Intent.isStopCommand(text: text) {
			interruptedReply = nil
			pausedReply = nil
			hud.notice(title: "Okay", icon: "stop.fill", hideAfter: 1.0)
			goIdle(lingerSeconds: 1.0)
			return true
		}
		if Intent.isRepeatCommand(text: text), !lastReplyText.isEmpty {
			interruptedReply = nil
			pausedReply = nil
			speak(text: lastReplyText, then: .followUp)
			return true
		}
		if Intent.isContinueCommand(text: text), !rest.isEmpty {
			interruptedReply = nil
			pausedReply = nil
			speak(text: rest, then: .followUp)
			return true
		}
		// "Slower", "talk faster": the rest of the reply comes at the new pace (FOUNDATION-PLAN §11).
		if !rest.isEmpty, let command = SettingCommand.parse(text: text), case .pace = command {
			interruptedReply = nil
			pausedReply = nil
			let change = command.applied(to: config)
			Log.info(message: "setting: \(command) -> \"\(change.reply)\", then the rest of the reply")
			let isChanged = change.config != config
			if isChanged { onChangeConfig?(change.config) }
			brain.note(text: OwnReply.note(said: text, reply: change.reply))
			speak(text: isChanged ? rest : change.reply + " " + rest, then: .followUp)
			return true
		}
		pausedReply = nil
		return false
	}

	/// Silent mode: show the reply in the voice bar, no speech, no follow-up listening.
	private func showSilently(text: String, prompt: String) {
		MainActor.assumeIsolated {
			SketchSession.shared.switchToSilent()
			SketchSession.shared.replyEnded()
		}
		lastReply = SpeechText.cleaned(text: text)
		lastReplyText = text
		replyPrompt = prompt
		hud.replied(reply: lastReplyText, prompt: prompt, hideAfter: readingSeconds(text: lastReply) + 2)
		state = workingState
	}

	/// A reply that would be said to nobody, the Mac being muted or turned all the way down (FOUNDATION-PLAN §11): it
	/// stays on screen with Copy, and Turn sound up, which then says it.
	private func showMuted(text: String, prompt: String, seq: Int? = nil) {
		MainActor.assumeIsolated {
			SketchSession.shared.switchToSilent()
			SketchSession.shared.replyEnded()
		}
		logTiming(seq: seq)  // nothing will be heard: the turn ends with the reply
		lastReply = SpeechText.cleaned(text: text)
		lastReplyText = text
		replyPrompt = prompt
		Log.info(message: "reply shown, not said: the Mac is muted [Copy, Turn sound up]")
		let turnUp = HUDAction(title: "Turn sound up") { [weak self] in
			self?.turnSoundUp(andSay: text, prompt: prompt)
		}
		hud.replied(
			reply: text, prompt: prompt, hideAfter: readingSeconds(text: lastReply) + 8, note: "Your Mac is muted",
			action: turnUp, secondary: copyAction(text: text))
		state = workingState
	}

	/// A reply that waited, while you're on a call or the screen is mirrored (`QuietTime`): it stays on screen with Say it
	/// and Copy, and isn't said. What you ask Zen meanwhile is answered as always.
	private func showQuiet(text: String, prompt: String, seq: Int? = nil, quiet: QuietTime) {
		MainActor.assumeIsolated {
			SketchSession.shared.switchToSilent()
			SketchSession.shared.replyEnded()
		}
		logTiming(seq: seq)  // nothing will be heard: the turn ends with the reply
		lastReply = SpeechText.cleaned(text: text)
		lastReplyText = text
		replyPrompt = prompt
		Log.info(message: "reply shown, not said: \(quiet.reason) [Say it, Copy]")
		let sayIt = HUDAction(title: "Say it") { [weak self] in
			Log.info(message: "quiet: said anyway, as asked")
			self?.speak(text: text, then: nil, prompt: prompt)
		}
		hud.replied(
			reply: text, prompt: prompt, hideAfter: readingSeconds(text: lastReply) + 8, note: quiet.note,
			action: sayIt, secondary: copyAction(text: text))
		state = workingState
	}

	/// Turn sound up, on a reply shown because the Mac was muted: unmuted (and up from zero), then the reply is said.
	/// An output Zen can't change opens Sound settings instead.
	private func turnSoundUp(andSay text: String, prompt: String) {
		guard SoundOutput.turnUp() else {
			Log.info(message: "sound: couldn't turn it up; opening Sound settings")
			hud.hide()
			NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
			return
		}
		Log.info(message: "sound: turned up; saying the reply")
		speak(text: text, then: nil, prompt: prompt)
	}

	/// Copy, under a reply: the reply as plain text, and the button says so.
	private func copyAction(text: String) -> HUDAction {
		HUDAction(title: "Copy") { [weak self] in
			NSPasteboard.general.clearContents()
			NSPasteboard.general.setString(ReplyFormat.plain(text: text), forType: .string)
			self?.hud.model.secondaryAction = HUDAction(title: "Copied") {}
		}
	}
}

// MARK: Takeover

extension Controller {
	/// Keeps `Haptics`'s gate aligned with `config.isHapticsEnabled` without disk reads.
	private func syncHapticsConfig() {
		let isEnabled = config.isHapticsEnabled
		Haptics.isEnabled = { isEnabled }
	}

	/// Arms/disarms the move-watch takeover tap as Zen's pointer comes up and goes away.
	private func wireTakeover() {
		ZenPointer.shared.onActiveChange = { [weak self] isActive in
			self?.setTakeoverArmed(isActive)
		}
	}

	private func setTakeoverArmed(_ isActive: Bool) {
		takeoverGuard.isArmed = isActive
		if isActive {
			let guardBox = takeoverGuard
			HandsOnWatch.shared.onSample = { [weak self] sample in
				guard let event = guardBox.feed(sample) else { return }
				DispatchQueue.main.async { self?.handleTakeover(event) }
			}
			HandsOnWatch.shared.setWatchingMoves(true)
		} else {
			HandsOnWatch.shared.onSample = nil
			HandsOnWatch.shared.setWatchingMoves(false)
		}
	}

	private func handleTakeover(_ event: TakeoverEvent) {
		if case .took(let kind, _) = event {
			// A click on Zen itself (the notch's Stop, a card's button) is answered there, not taken as you taking over.
			if kind == .pressed, Self.isOverOwnControls(ZenPointerOverlay.mouseLocation()) {
				Log.info(message: "takeover: a click on Zen itself, not a takeover")
				setTakeoverArmed(MainActor.assumeIsolated { ZenPointer.shared.isActive })
				return
			}
			Log.info(message: "takeover: user took over (\(kind))")
		}
		setTakeoverArmed(false)
		let owners = TakeoverDetector.owners(usedAt: screenUsedAt)
		for owner in owners { computer.yield(owner: owner) }
		ZenPointer.shared.yield()
		screenGlow.yielded()
		Haptics.tap(.alignment)
		playChime(.yielded)
		// Said in the notch's working strip, not a card: a card would cover the strip's ■, which can still end
		// the whole request for a few seconds.
		beginScreenWork(owner: owners.first ?? "", label: "You've got it")
	}

	/// Whether `point` (global, top-left) is over one of Zen's own windows that takes clicks (the notch, a card).
	private static func isOverOwnControls(_ point: CGPoint) -> Bool {
		let primary = NSScreen.screens.first?.frame.height ?? 0
		let appKit = CGPoint(x: point.x, y: primary - point.y)
		return NSApp.windows.contains { window in
			window.isVisible && window.alphaValue > 0.05 && !window.ignoresMouseEvents && window.frame.contains(appKit)
		}
	}

	private func endPointerIfIdle() {
		guard brainTask != .working else { return }
		let recentTask = tasks.contains { task in
			guard let used = screenUsedAt[task.job] else { return false }
			return Date().timeIntervalSince(used) < GlowSchedule.thinkingSeconds
		}
		if !recentTask { ZenPointer.shared.end() }
	}
}

/// What a short utterance means, when it's a reply rather than a request.
enum Intent {
	/// "Come out", "Zen, come out please", "come out and play" lets Zen onto the desktop; "back to the notch",
	/// "go home" puts it back. Only short commands count, so a request that mentions coming out isn't one.
	static func petEnabled(text: String) -> Bool? {
		let words = normalized(text: text)
		let out =
			#"^(hey |ok |okay )?(zen )?((and|so|now|then|just) )*(please )?(come out|come on out|pop out|get out here)( and play)?( please| zen)*$"#
		let back =
			#"^(hey |ok |okay )?(zen )?((and|so|now|then|just) )*(please )?((go )?back (to|in|into) (the |your )?notch|go home|go back home)( please| zen)*$"#
		if words.range(of: out, options: .regularExpression) != nil { return true }
		if words.range(of: back, options: .regularExpression) != nil { return false }
		return nil
	}

	/// "Ask ChatGPT to…", "use Claude for this: …", "switch to ChatGPT": the engine, and what's left to send.
	static func engineSwitch(text: String) -> (EngineID, String?)? {
		let pattern =
			#"^\s*(?:hey zen,?\s*)?(?:ask|use|switch to|try)\s+(chat\s?gpt|claude)\b(?! code\b)[,:]?\s*(?:(?:to|for|about|and)\s+)?(.*)$"#
		guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
			let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
			let nameRange = Range(match.range(at: 1), in: text)
		else { return nil }
		let engine: EngineID = text[nameRange].lowercased().hasPrefix("chat") ? .chatgpt : .claude
		let rest = Range(match.range(at: 2), in: text).map {
			String(text[$0]).trimmingCharacters(in: .whitespacesAndNewlines)
		}
		return (engine, rest?.isEmpty == false ? rest : nil)
	}

	/// The whole utterance asks to move the running request to the background: "send it to the
	/// background", "background it", "keep going in the background".
	static func isBackgroundCommand(text: String) -> Bool {
		let words = normalized(text: text)
		let patterns = [
			"^(please )?((send|move|put|push|run|do|continue|finish|take) )?(it |this |that |the rest )?((to|in|into|on) )?(the )?background( it| this| that)?( please)?$",
			"^(keep going|keep working|carry on|continue|go on|work on it) in the background( please)?$",
		]
		return patterns.contains { words.range(of: $0, options: .regularExpression) != nil }
	}

	/// A request asked to run in the background from the start ("in the background, find…",
	/// "…and do it in the background"); returns the request without that part.
	static func backgroundRequest(text: String) -> String? {
		let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
		let patterns = [
			"^(?i)(in the background|in background|as a background task|background task)[,:.]?\\s+(?<request>.+)$",
			"^(?i)(?<request>.+?)[,.]?\\s+(and )?(do|run|handle) (it|this|that) (in the background|in background)[.!]?$",
			"^(?i)(?<request>.+?)[,.]?\\s+as a background task[.!]?$",
		]
		for pattern in patterns {
			guard let regex = try? NSRegularExpression(pattern: pattern),
				let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
				let range = Range(match.range(withName: "request"), in: trimmed)
			else { continue }
			let request = trimmed[range].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
			if !request.isEmpty { return request }
		}
		return nil
	}

	/// A request asked to stay in the foreground ("in the foreground, …", "…, keep it in the
	/// foreground", "…, stay with me"); returns the request without that part.
	static func foregroundRequest(text: String) -> String? {
		let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
		let place = "(in the foreground|in foreground|in front of me|here with me|with me)"
		let patterns = [
			"^(?i)(in the foreground|in foreground|foreground|stay with me|keep it in the foreground)[,:.]?\\s+(?<request>.+)$",
			"^(?i)(?<request>.+?)[,.]?\\s+(and )?(do|run|keep|handle|show) (it|this|that) \(place)[.!]?$",
			"^(?i)(?<request>.+?)[,.]?\\s+(and )?(stay with me|in the foreground|in foreground)[.!]?$",
		]
		for pattern in patterns {
			guard let regex = try? NSRegularExpression(pattern: pattern),
				let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
				let range = Range(match.range(withName: "request"), in: trimmed)
			else { continue }
			let request = trimmed[range].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
			if !request.isEmpty { return request }
		}
		return nil
	}

	private static func normalized(text: String) -> String {
		text.lowercased().components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted).joined()
			.split(separator: " ").joined(separator: " ")
	}

	/// How long a turn runs before its first spoken progress cue: screen-control tools speak sooner.
	static func progressAfterSeconds(for tool: String) -> TimeInterval {
		let isScreen =
			ControlAction.isControl(tool: tool) || tool == "mcp__zen__look_at_screen" || tool == "look_at_screen"
		return isScreen ? Constants.screenProgressAfterSeconds : Constants.progressAfterSeconds
	}

	/// A step of long work as Zen says it aloud: plain words, never a command line, URL, file path or typed text.
	/// Nil: not worth saying.
	static func spokenStep(tool: String, summary: String = "") -> String? {
		let name = tool.replacingOccurrences(of: "mcp__zen__", with: "")
		switch name {
		case "screenshot", "zoom", "look_at_screen", "ui_elements", "read_text", "front_window":
			return "Looking at your screen."
		case "read_document": return "Reading the document."
		case "left_click", "double_click", "triple_click", "right_click", "middle_click", "press", "computer_batch",
			"scroll", "left_click_drag", "left_mouse_down", "left_mouse_up", "mouse_move":
			return "Working on your screen."
		case "type", "type_into", "key", "hold_key": return "Typing."
		case "Bash", "commandExecution", "exec_command": return "Running a command."
		case "WebSearch", "webSearch", "web__run": return "Searching the web."
		case "WebFetch": return "Reading a page."
		case "Read", "Grep", "Glob", "LS": return "Looking through your files."
		case "Edit", "Write", "MultiEdit", "fileChange": return "Making the changes."
		case "open_application":
			if let app = safeSpokenTarget(summary) { return "Opening \(app)." }
			return "Opening the app."
		case "open_settings_pane":
			if let pane = safeSpokenTarget(summary) {
				return pane.lowercased().hasSuffix("settings") ? "Opening \(pane)." : "Opening \(pane) settings."
			}
			return "Opening Settings."
		default: return name.lowercased().contains("chrome") ? "Working in Chrome." : nil
		}
	}

	/// A short, plain app or Settings pane name safe to read aloud ("Safari", "FileVault", "Privacy & Security"), or
	/// nil for commands, URLs, file paths, bundle IDs, numbers or typed text.
	private static func safeSpokenTarget(_ raw: String) -> String? {
		let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty, trimmed.count <= 32, !trimmed.contains(where: \.isNewline),
			trimmed.contains(where: \.isLetter), !trimmed.contains("--"), !trimmed.contains("& &")
		else { return nil }
		let tokens = trimmed.split(separator: " ", omittingEmptySubsequences: false)
		guard !tokens.isEmpty, tokens.count <= 4, !tokens.contains(where: \.isEmpty),
			tokens.first != "&", tokens.last != "&"
		else { return nil }
		for token in tokens {
			if token == "&" { continue }
			guard let first = token.first, let last = token.last,
				first.isLetter || (first.isASCII && first.isNumber),
				last.isLetter || (last.isASCII && last.isNumber)
			else { return nil }
			for ch in token where !(ch.isLetter || (ch.isASCII && ch.isNumber) || ch == "-") { return nil }
		}
		return trimmed
	}

	/// "Say that again", "repeat that", "what did you say": the last reply, once more.
	static func isRepeatCommand(text: String) -> Bool {
		normalized(text: text).range(
			of:
				"^(ok |okay |sorry |zen |please |can you |could you )*(say (that|it) again|say again|repeat( that| it)?|what did you (just )?say|what was that|come again|pardon( me)?|what|sorry|huh|"
				+ Self.didntHear + ")( please| zen| again)*$",
			options: .regularExpression) != nil
	}

	/// "Go on", "continue", "carry on": the rest of a reply that was stopped. Also said twice ("continue, continue"),
	/// asked ("can you continue?") or after missing it ("I didn't hear you, can you continue?").
	static func isContinueCommand(text: String) -> Bool {
		normalized(text: text).range(
			of:
				"^(ok |okay |yes |yeah |sorry |zen |please |" + Self.didntHear
				+ " |(can|could|would) you |you can )*(go on|continue|carry on|keep going|go ahead|resume)( please| zen| go on| continue| carry on| keep going)*$",
			options: .regularExpression) != nil
	}

	/// "I didn't hear you", "I couldn't hear that" (normalized: no apostrophes).
	private static let didntHear =
		"i (didnt|did not|couldnt|could not|cant|cannot|can not) (hear|catch) (you|that|it|anything|what you said)( properly| clearly)?"

	/// What you said to a card asking for your OK: yes (true), no (false), or nil for anything else. Only a short answer
	/// and nothing more: "yes, but first…" isn't a yes.
	static func spokenAnswer(text: String) -> Bool? {
		let words = normalized(text: text)
		let polite = "( please| zen| thanks| thank you)*"
		let yes = "^(zen )?(yes|yes allow( it| that)?|allow( it| that)?|yes go ahead|yes do it)" + polite + "$"
		let no =
			"^(zen )?(no|skip( it| that)?|no skip( it| that)?|dont( do it| do that)?|no dont( do it| do that)?)"
			+ polite + "$"
		if words.range(of: yes, options: .regularExpression) != nil { return true }
		if words.range(of: no, options: .regularExpression) != nil { return false }
		return nil
	}

	/// The whole utterance is a stop phrase ("stop", "never mind that"). A request that merely starts
	/// with one ("Stop the music and open Notes", "Never mind, what's 12 plus 30?") is a request.
	static func isStopCommand(text: String) -> Bool {
		normalized(text: text).range(
			of:
				"^(ok |okay |please |zen )*(stop|cancel|never ?mind|forget it|forget that|abort|shut up|be quiet|quiet)( it| that| this| please| now| talking| everything| zen)*$",
			options: .regularExpression) != nil
	}
}
