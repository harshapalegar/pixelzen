import AVFoundation

/// A reply still being written: sentences are added as they arrive, then it's finished. `speak(feed:)` starts
/// saying the first one right away, so Zen talks while the rest is on its way.
final class SpeechFeed {
	fileprivate let parts: AsyncStream<String>
	private let continuation: AsyncStream<String>.Continuation
	/// Everything added, in order.
	private(set) var texts: [String] = []
	private(set) var isFinished = false

	init() {
		(parts, continuation) = AsyncStream.makeStream()
	}

	func add(_ text: String) {
		guard !isFinished, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
		texts.append(text)
		continuation.yield(text)
	}

	func finish() {
		guard !isFinished else { return }
		isFinished = true
		continuation.finish()
	}
}

/// Where the speaker's sound goes: AVAudioEngine and its player in the app, a stand-in in tests.
///
/// The speaker makes every call on a queue of its own, never on the main thread. With Bluetooth headphones going into
/// or out of call mode, starting the engine or stopping the player waits on the device, about 5 s at a time on the
/// WH-1000XM5: the island, Esc and the talk key froze each time a reply's sound stalled and was played again (the
/// watchdog logged it on 1 and 2 Dec, two freezes a turn). The mic and the ducking taps left the main thread for the
/// same reason.
protocol SpeakerOutput: AnyObject {
	var isRunning: Bool { get }
	func start() throws
	/// Nothing renders, and no output device stays open.
	func pause()
	func play()
	/// Stops the player: what was scheduled reports back as played.
	func stopPlaying()
	func setVolume(_ volume: Float)
	/// `played` runs, on any thread, once `buffer` has played (or was dropped by a stop or a change of output).
	func schedule(buffer: AVAudioPCMBuffer, played: @escaping () -> Void)
}

/// The app's output. The speaker keeps one for its whole life: an engine torn down while a headset changes mode can
/// hold its thread for a long while.
final class EngineOutput: SpeakerOutput {
	let engine = AVAudioEngine()
	let player = AVAudioPlayerNode()

	init(format: AVAudioFormat) {
		engine.attach(player)
		engine.connect(player, to: engine.mainMixerNode, format: format)
	}

	var isRunning: Bool { engine.isRunning }
	func start() throws { try engine.start() }
	func pause() { engine.pause() }
	func play() { player.play() }
	func stopPlaying() { player.stop() }
	func setVolume(_ volume: Float) { player.volume = volume }

	func schedule(buffer: AVAudioPCMBuffer, played: @escaping () -> Void) {
		player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in played() }
	}
}

/// The engine stopped again while it was starting.
private struct OutputStopped: Error {}

/// Plays what the active text-to-speech provider streams. Any failure falls back to the
/// macOS voice for whatever is still unspoken, so Zen never goes silent. Main thread only; its output is driven from
/// a queue of its own (`SpeakerOutput`).
final class Speaker {
	/// Progress of one utterance, for UI feedback (e.g. the Settings "Play Sample" button).
	enum Event {
		/// First audio is playing.
		case started(TextToSpeechProviderID)
		/// The chosen voice failed; the macOS voice is used instead.
		case fellBack(reason: String)
		/// Reply sentence `index` (0-based) began playing aloud (used to time sketch reveals).
		case sentenceStarted(Int)
	}

	/// One `speak` call. Callbacks from a stopped utterance are ignored by identity.
	private final class Utterance {
		let onEvent: ((Event) -> Void)?
		let completion: () -> Void
		var task: Task<Void, Never>?
		var scheduledBufferCount = 0
		var isStreamFinished = false
		var hasStarted = false
		/// Seconds of audio scheduled so far, and when the first of it started: the watchdog's budget.
		var scheduledSeconds = 0.0
		var startedAt: Date?
		/// The parts as they were spoken (cleaned), and how many have played to the end. A part is one of the chunks
		/// Kokoro speaks at a time (a sentence or two), so a cut-off reply is known to the sentence.
		var spokenParts: [String] = []
		var finishedParts = 0
		/// How many of the feed's texts have been split into parts.
		var feedTextsTaken = 0
		/// Buffers still to play, per part, and the parts whose audio is all scheduled.
		var unplayed: [Int: Int] = [:]
		var scheduledParts: Set<Int> = []
		/// Seconds of audio per part, and when each began playing.
		var partSeconds: [Int: Double] = [:]
		var partStartedAt: [Int: Date] = [:]
		/// Reply sentence indices covered by each part, and which indices have already fired `.sentenceStarted`.
		var partSentenceIndices: [Int: [Int]] = [:]
		var announcedSentences: Set<Int> = []
		var nextSentenceIndex = 0
		var endsMidSentence = false
		/// Each part's audio, kept until the part has played: a change of output drops what was waiting to play, and
		/// the part is played again from its start.
		var buffers: [Int: [AVAudioPCMBuffer]] = [:]
		/// When everything scheduled so far will have played, at the earliest. Audio reported as played well before
		/// that never was: the output changed and dropped it.
		var playsUntil: Date?
		/// Bumped each time the audio is scheduled again: reports from before it are stale.
		var generation = 0
		var replays = 0
		/// Waiting for an output to come back before playing again.
		var isRestarting = false
		/// The stall watchdog is waiting; `watchdog` tells its latest arming from older ones.
		var isWatchdogArmed = false
		var watchdog = 0
		/// Not even the macOS voice gives anything: the rest of the reply is only shown.
		var hasNoVoice = false
		let feed: SpeechFeed
		let createdAt = Date()

		init(feed: SpeechFeed, onEvent: ((Event) -> Void)?, completion: @escaping () -> Void) {
			self.feed = feed
			self.onEvent = onEvent
			self.completion = completion
		}
	}

	/// How far a reply got: what was said aloud (the part playing counts as heard) and what wasn't.
	struct Progress: Equatable {
		let heard: String
		let unheard: String

		/// `parts` in order; `finished` have played to the end; `isNextHeard`: the one playing has (nearly) all played.
		/// A sentence cut off early is unheard, so carrying on starts it again.
		static func of(parts: [String], finished: Int, isNextHeard: Bool) -> Progress {
			let heardCount = min(parts.count, finished + (isNextHeard ? 1 : 0))
			return Progress(
				heard: parts.prefix(heardCount).joined(separator: " "),
				unheard: parts.dropFirst(heardCount).joined(separator: " "))
		}
	}

	/// Everything is converted to this before scheduling.
	private static let voiceFormat = AVAudioFormat(
		commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false)!
	private let format = Speaker.voiceFormat
	private let output: SpeakerOutput
	/// Every call to `output` is made here, in the order the main thread asked for it.
	private let queue = DispatchQueue(label: "zen.speaker", qos: .userInteractive)
	private var converters: [AVAudioFormat: AVAudioConverter] = [:]
	private var utterance: Utterance?
	/// A voice that gives nothing for this long isn't going to.
	var voiceSilenceLimit = Constants.voiceSilenceSeconds
	/// Says what the chosen voice couldn't (another one in tests).
	var fallbackVoice: TextToSpeechProvider = SystemTextToSpeech()
	/// Pauses the engine after a silence, so nothing renders (and no output device stays open) while idle.
	private var idleWork: DispatchWorkItem?
	/// Loudness of what Zen is saying right now (0...1), for the voice visualizer.
	private(set) var level: Float = 0

	var isSpeaking: Bool { utterance != nil }

	/// How many times the output has rendered (the route test).
	private(set) var renders = 0
	/// How far the player has played, in seconds since it last started (the route test).
	/// It can wait on the engine, so it's read off the main thread: the route test only.
	var playerSeconds: Double {
		guard let player = (output as? EngineOutput)?.player, let now = player.lastRenderTime,
			let time = player.playerTime(forNodeTime: now)
		else { return -1 }
		return Double(time.sampleTime) / time.sampleRate
	}

	/// The engine, its output and the player, in a few words (the route test, docs/zen/TESTING.md). Read off the main
	/// thread, like `playerSeconds`.
	var outputState: String {
		guard let output = output as? EngineOutput else { return "a test's output" }
		let format = output.engine.outputNode.outputFormat(forBus: 0)
		return
			"engine \(output.engine.isRunning ? "running" : "stopped"), "
			+ "output \(Int(format.sampleRate)) Hz x\(format.channelCount), "
			+ "player \(output.player.isPlaying ? "playing" : "stopped")"
	}
	private var configObserver: NSObjectProtocol?

	/// Plays through the app's engine, or through `output` (tests).
	init(output: SpeakerOutput? = nil) {
		if let output {
			self.output = output
			return
		}
		let engine = EngineOutput(format: Self.voiceFormat)
		self.output = engine
		watch(engine: engine)
	}

	private func watch(engine output: EngineOutput) {
		// Measure the output so the HUD's bars move with Zen's actual voice.
		output.engine.mainMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
			if let level = PCM.level(buffer: buffer, gain: 5) { self?.level = level }
			self?.renders &+= 1
		}
		configObserver = NotificationCenter.default.addObserver(
			forName: .AVAudioEngineConfigurationChange, object: output.engine, queue: .main
		) { [weak self] _ in self?.outputChanged() }
	}

	/// The output changed under us: headphones switching in or out of call mode (a mic opened or let go), unplugged,
	/// a display's speakers. macOS stops the engine and drops the audio waiting to play; its buffers may even report
	/// as played. The reply is played again on the new output from the sentence it was in, so it's heard to the end
	/// instead of finishing at once (docs/zen/CUT-OFF-PLAN.md, round 2). Notices that leave the engine running
	/// (ducking's private device) are ignored.
	func outputChanged() {
		guard let current = utterance, !current.isRestarting else { return }
		queue.async { [weak self, output] in
			let isRunning = output.isRunning
			DispatchQueue.main.async {
				guard let self, current === self.utterance, !current.isRestarting else { return }
				guard !isRunning else {
					Log.info(message: "tts: the output changed while speaking; the engine carried on")
					return
				}
				self.replay(utterance: current, reason: "the output changed")
			}
		}
	}

	func speak(text raw: String, config: Config, onEvent: ((Event) -> Void)? = nil, completion: @escaping () -> Void) {
		let text = SpeechText.spoken(text: raw)
		guard !text.isEmpty else {
			stop()
			completion()
			return
		}
		let feed = SpeechFeed()
		feed.add(text)
		feed.finish()
		speak(feed: feed, config: config, onEvent: onEvent, completion: completion)
	}

	/// Speaks a reply as it arrives; `completion` runs once the feed is finished and everything has played. `voice`
	/// stands in for the active provider (tests).
	func speak(
		feed: SpeechFeed, config: Config, voice: TextToSpeechProvider? = nil, onEvent: ((Event) -> Void)? = nil,
		completion: @escaping () -> Void
	) {
		stop()
		let current = Utterance(feed: feed, onEvent: onEvent, completion: completion)
		utterance = current
		idleWork?.cancel()
		idleWork = nil
		// Its sound waits for the output to be up (`resume`), so the stall watchdog counts from when it can play.
		current.isRestarting = true
		queue.async { [output] in output.setVolume(1) }
		restart(utterance: current, reason: nil, attempt: 1)
		let provider = voice ?? TextToSpeechProviders.active(config: config)
		current.task = Task { @MainActor [weak self] in
			await self?.play(provider: provider, config: config, utterance: current)
		}
	}

	/// What the current reply has said aloud so far, and what's left; nil when Zen isn't speaking. The part playing
	/// counts as heard only once most of it has played.
	var progress: Progress? {
		guard let current = utterance else { return nil }
		let playing = current.finishedParts
		var isNextHeard = false
		if current.scheduledParts.contains(playing), let started = current.partStartedAt[playing],
			let seconds = current.partSeconds[playing], seconds > 0
		{
			isNextHeard = Date().timeIntervalSince(started) >= seconds * Constants.heardShare
		}
		// Texts not yet split into parts are unheard too.
		let parts = current.spokenParts + current.feed.texts.dropFirst(current.feedTextsTaken)
		return Progress.of(parts: parts, finished: playing, isNextHeard: isNextHeard)
	}

	/// What Zen has said aloud so far in this reply, up to and including the part playing: what its own voice
	/// sounds like in a mic that hears it. Nil when Zen isn't speaking.
	var saidSoFar: String? {
		guard let current = utterance else { return nil }
		let count = min(current.spokenParts.count, current.finishedParts + 1)
		return current.spokenParts.prefix(count).joined(separator: " ")
	}

	/// Zen's voice steps back while you might be talking over it, and comes back if you weren't.
	func setDipped(_ isDipped: Bool) {
		let volume = isDipped ? Constants.speakerDipVolume : 1
		queue.async { [output] in output.setVolume(volume) }
	}

	func stop() {
		guard let current = utterance else { return }
		utterance = nil
		current.task?.cancel()
		current.feed.finish()
		Log.info(
			message:
				"tts: \(current.spokenParts.count) part(s), \(String(format: "%.1f", current.scheduledSeconds)) s of audio, "
				+ "\(current.finishedParts) heard to the end, over \(String(format: "%.1f", Date().timeIntervalSince(current.createdAt))) s"
				+ (current.replays > 0 ? ", played again \(current.replays)x" : "")
		)
		level = 0
		queue.async { [output] in
			output.stopPlaying()
			output.setVolume(1)
		}
		scheduleIdlePause()
		current.completion()
	}

	/// A reply is on its way: the output starts now, so the first sentence plays the moment it's ready (an output, a
	/// Bluetooth one especially, takes a moment to wake). It pauses again if nothing comes.
	func warmUp() {
		guard utterance == nil else { return }
		queue.async { [output] in
			if !output.isRunning { try? output.start() }
		}
		scheduleIdlePause(after: Constants.speakerWarmSeconds)
	}

	private func scheduleIdlePause(after seconds: TimeInterval = Constants.speakerIdleSeconds) {
		idleWork?.cancel()
		let work = DispatchWorkItem { [weak self] in
			guard let self, self.utterance == nil else { return }
			self.idleWork = nil
			self.queue.async { [output = self.output] in
				if output.isRunning { output.pause() }
			}
		}
		idleWork = work
		DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
	}

	/// Starts the engine if it isn't running, then the player, on the output's queue. `then` runs on the main thread,
	/// with the error when there's no output to start, if `current` is still the one speaking.
	private func startOutput(utterance current: Utterance, then: @escaping (Error?) -> Void) {
		queue.async { [weak self, output] in
			var failure: Error?
			if !output.isRunning {
				do { try output.start() } catch { failure = error }
			}
			// Starting can take seconds, and a headset that switches modes meanwhile stops the engine again: a player
			// told to play on a stopped engine takes the whole app down.
			if failure == nil, !output.isRunning { failure = OutputStopped() }
			if failure == nil { output.play() }
			DispatchQueue.main.async {
				guard let self, current === self.utterance else { return }
				then(failure)
			}
		}
	}

	@MainActor
	private func play(provider initial: TextToSpeechProvider, config: Config, utterance current: Utterance) async {
		var provider = initial
		for await raw in current.feed.parts {
			guard current === utterance else { return }
			current.feedTextsTaken += 1
			let text = SpeechText.spoken(text: raw)
			guard !text.isEmpty else { continue }
			let split = SpeechText.splitWithSentences(
				text: text, startingAt: current.nextSentenceIndex, continuesPrevious: current.endsMidSentence)
			current.nextSentenceIndex = split.nextIndex
			current.endsMidSentence = SpeechText.endsMidSentence(raw)
			// The chunks Kokoro would make of it anyway, one part each: how far a reply got is known per sentence.
			for piece in split.parts {
				guard current === utterance, !current.hasNoVoice else { break }
				let part = current.spokenParts.count
				current.spokenParts.append(piece.text)
				current.partSentenceIndices[part] = piece.sentences
				await say(text: piece.text, part: part, provider: &provider, config: config, utterance: current)
				current.scheduledParts.insert(part)
				Self.advance(utterance: current)
			}
			if current.hasNoVoice { break }  // the reply stays on screen
		}
		guard current === utterance else { return }
		current.isStreamFinished = true
		finishIfDrained(utterance: current)
	}

	/// One part of the reply. A failing voice hands this part's unspoken rest, and every part after it, to the macOS voice.
	@MainActor
	private func say(
		text: String, part: Int, provider: inout TextToSpeechProvider, config: Config, utterance current: Utterance
	) async {
		var hasScheduled = false
		do {
			let audio = VoiceSilence.failing(
				provider.synthesize(text: text, config: config), afterSilenceOf: voiceSilenceLimit)
			for try await buffer in audio {
				guard current === utterance else { return }
				hasScheduled = true
				schedule(buffer: buffer, providerID: provider.id, part: part, utterance: current)
			}
		} catch {
			guard current === utterance, !Task.isCancelled else { return }
			let failure =
				error as? TextToSpeechFailure
				?? TextToSpeechFailure(reason: "\(error)", unspokenText: hasScheduled ? nil : text)
			Log.info(message: "tts: \(provider.id) failed: \(failure.reason)")
			guard provider.id != .system else {
				current.hasNoVoice = true
				return
			}
			if error is VoiceSilence.TimedOut, provider.id == .kokoro { KokoroEngine.rest() }
			provider = fallbackVoice
			current.onEvent?(.fellBack(reason: SpeechText.friendlyFailure(reason: failure.reason)))
			if let unspoken = failure.unspokenText {
				await say(text: unspoken, part: part, provider: &provider, config: config, utterance: current)
			}
		}
	}

	private func schedule(
		buffer: AVAudioPCMBuffer, providerID: TextToSpeechProviderID, part: Int, utterance current: Utterance
	) {
		guard let converted = converted(buffer: buffer) else { return }
		if !current.hasStarted {
			current.hasStarted = true
			current.onEvent?(.started(providerID))
		}
		let seconds = Double(converted.frameLength) / format.sampleRate
		current.scheduledSeconds += seconds
		current.partSeconds[part, default: 0] += seconds
		current.buffers[part, default: []].append(converted)
		// Nothing before it is left to play: it starts now.
		if current.partStartedAt[part] == nil, current.finishedParts == part { current.partStartedAt[part] = Date() }
		if current.startedAt == nil { current.startedAt = Date() }
		// Waiting for the output to come back: it's played with the rest once it does.
		guard !current.isRestarting else { return }
		enqueue(buffer: converted, part: part, utterance: current)
		if current.finishedParts == part { Self.notifyPartStarted(part, utterance: current) }
	}

	/// Hands one buffer of `part` to the player, and counts it as played once it has been.
	private func enqueue(buffer: AVAudioPCMBuffer, part: Int, utterance current: Utterance) {
		let now = Date()
		let ends = max(now, current.playsUntil ?? now).addingTimeInterval(
			Double(buffer.frameLength) / format.sampleRate)
		current.playsUntil = ends
		current.scheduledBufferCount += 1
		current.unplayed[part, default: 0] += 1
		let generation = current.generation
		queue.async { [weak self, output] in
			output.schedule(buffer: buffer) {
				DispatchQueue.main.async {
					guard let self, current === self.utterance, current.generation == generation, !current.isRestarting
					else { return }
					// Reported as played well before it could have been: the output changed and dropped it.
					if Speaker.isDropped(reportedAt: Date(), playsUntil: ends) {
						self.replay(utterance: current, reason: "the output changed")
						return
					}
					current.scheduledBufferCount -= 1
					current.unplayed[part, default: 1] -= 1
					Self.advance(utterance: current)
					self.finishIfDrained(utterance: current)
				}
			}
		}
	}

	/// A buffer reported as played this long before it could have finished never played: a real one is only ever
	/// late (the output's own delay), never early.
	static func isDropped(reportedAt: Date, playsUntil: Date) -> Bool {
		reportedAt < playsUntil.addingTimeInterval(-Constants.speakerDroppedSlack)
	}

	/// The output changed under the reply, or its audio stalled: start the engine on whatever output there is now, and
	/// play the reply again from the start of the part that was playing. The sentence you were hearing comes again
	/// whole, rather than the reply ending there. An output that can't settle gives up after a few tries.
	private func replay(utterance current: Utterance, reason: String) {
		guard current === utterance, !current.isRestarting else { return }
		current.generation += 1  // what's queued now reports back as stale
		current.replays += 1
		guard current.replays <= Constants.speakerMaxReplays else {
			Log.info(message: "tts: \(reason) again; stopping")
			return stop()
		}
		current.isRestarting = true
		queue.async { [output] in output.stopPlaying() }
		restart(utterance: current, reason: reason, attempt: 1)
	}

	/// `reason`: why it's played again; nil for a reply's first start.
	private func restart(utterance current: Utterance, reason: String?, attempt: Int) {
		guard current === utterance else { return }
		startOutput(utterance: current) { [weak self] failure in
			guard let self else { return }
			guard let failure else { return self.resume(utterance: current, reason: reason) }
			// A headset switching modes is gone for a moment: try again shortly. At a reply's first start too: it was
			// given up at once there, and the reply only ever shown. With no output at all (a Mac mini with nothing
			// plugged in) it finishes after the tries, rather than wait forever for audio that never plays.
			guard attempt < Constants.speakerRestartTries else {
				Log.info(message: "tts: no output (\(failure)), stopping")
				return self.stop()
			}
			DispatchQueue.main.asyncAfter(deadline: .now() + Constants.speakerRestartSeconds) { [weak self] in
				self?.restart(utterance: current, reason: reason, attempt: attempt + 1)
			}
		}
	}

	/// The output is up: what's waiting plays, from the start of the part that was playing. `reason` is why it was
	/// played again; nil for a reply's first start.
	private func resume(utterance current: Utterance, reason: String?) {
		current.isRestarting = false
		let first = current.finishedParts
		current.scheduledBufferCount = 0
		current.playsUntil = nil
		current.isWatchdogArmed = false
		for part in current.buffers.keys.sorted() where part >= first {
			current.unplayed[part] = 0
			current.partStartedAt[part] = nil
			for buffer in current.buffers[part] ?? [] { enqueue(buffer: buffer, part: part, utterance: current) }
		}
		if current.unplayed[first, default: 0] > 0 {
			current.partStartedAt[first] = Date()
			Self.notifyPartStarted(first, utterance: current)
		}
		if let reason {
			Log.info(
				message:
					"tts: \(reason) while speaking; playing again from part \(first + 1) of \(current.spokenParts.count)"
			)
		}
		Self.advance(utterance: current)
		finishIfDrained(utterance: current)
	}

	/// Parts play in order: one is heard to the end once all its audio is scheduled and has played. The next one, if
	/// its audio is waiting, starts playing then.
	///
	/// Nothing plays while the output is being (re)started, so nothing is counted then: `resume` counts once it's up.
	/// A part that arrived meanwhile used to count as heard (none of its audio was waiting on the player) and was
	/// dropped without ever playing.
	private static func advance(utterance current: Utterance) {
		guard !current.isRestarting else { return }
		while current.scheduledParts.contains(current.finishedParts),
			current.unplayed[current.finishedParts, default: 0] == 0
		{
			current.buffers[current.finishedParts] = nil  // heard: it won't be played again
			current.finishedParts += 1
			let next = current.finishedParts
			if current.partStartedAt[next] == nil, current.unplayed[next, default: 0] > 0 {
				current.partStartedAt[next] = Date()
				notifyPartStarted(next, utterance: current)
			}
		}
	}

	private static func notifyPartStarted(_ part: Int, utterance current: Utterance) {
		guard let indices = current.partSentenceIndices[part] else { return }
		for index in indices where current.announcedSentences.insert(index).inserted {
			current.onEvent?(.sentenceStarted(index))
		}
	}

	private func converted(buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
		if buffer.format == format { return buffer }
		let converter = converters[buffer.format] ?? AVAudioConverter(from: buffer.format, to: format)
		guard let converter else { return nil }
		converters[buffer.format] = converter
		return PCM.convert(buffer: buffer, converter: converter)
	}

	private func finishIfDrained(utterance current: Utterance) {
		guard current === utterance, current.isStreamFinished, !current.isRestarting else { return }
		guard current.scheduledBufferCount > 0 else { return stop() }
		armWatchdog(utterance: current)
	}

	/// Everything is scheduled: if it hasn't played well after it should have (the output vanished and took the audio
	/// with it, without a word from macOS), it's played again, and past a few tries the reply finishes rather than
	/// stay "speaking" forever. Measured from when the audio will have played, not from when the reply began: a reply
	/// written slowly, with pauses between its sentences, isn't cut short.
	private func armWatchdog(utterance current: Utterance) {
		guard !current.isWatchdogArmed else { return }
		current.isWatchdogArmed = true
		current.watchdog += 1
		let token = current.watchdog
		let due = (current.playsUntil ?? Date()).addingTimeInterval(Constants.speakerStallGrace)
		DispatchQueue.main.asyncAfter(deadline: .now() + max(0.1, due.timeIntervalSinceNow)) { [weak self] in
			guard let self, current === self.utterance, current.isWatchdogArmed, current.watchdog == token else {
				return
			}
			current.isWatchdogArmed = false
			guard current.scheduledBufferCount > 0, !current.isRestarting else { return }
			if let until = current.playsUntil, Date() < until.addingTimeInterval(Constants.speakerStallGrace) {
				return self.armWatchdog(utterance: current)  // more was scheduled since
			}
			Log.info(message: "tts: playback stalled (\(current.scheduledBufferCount) buffers unplayed)")
			self.replay(utterance: current, reason: "playback stalled")
		}
	}
}
