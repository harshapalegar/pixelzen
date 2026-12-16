import CoreML
import FluidAudio
import Foundation
import SwiftUI
import os

/// NVIDIA Parakeet TDT v3 (CC-BY-4.0) through FluidAudio (Apache-2.0), on the Neural Engine. Zen's default:
/// offline and free. The model (about 0.5 GB) downloads once, in the background, on first launch.
///
/// Parakeet transcribes the whole utterance when you let go (fast: well under a second for a sentence). While you're
/// still talking it reads the audio again every 0.4 s for the island's live words (`LiveReads`). In the seconds after
/// launch while its model loads, Apple's on-device recognizer gives the live words instead.
struct ParakeetSpeechToText: SpeechToTextProvider {
	let id = SpeechToTextProviderID.parakeet
	let title = "Parakeet (on this Mac)"
	let subtitle = "NVIDIA Parakeet TDT v3 on this Mac. Offline and free."
	let icon = "waveform"
	let credential = ProviderCredential.none

	func makeSession(config: Config) -> SpeechToTextSession { ParakeetSession() }

	@MainActor func settingsSection(model: SettingsModel) -> AnyView { AnyView(ParakeetStatusRow()) }
}

/// Loads Parakeet once and transcribes with it. Thread-safe (an actor).
actor ParakeetEngine {
	static let shared = ParakeetEngine()

	enum Status: Equatable {
		case notLoaded, loading, ready
		case failed(String)
	}

	/// The model is on disk already (only loading is left).
	nonisolated static var isDownloaded: Bool {
		let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
		return FileManager.default.fileExists(
			atPath: support.appendingPathComponent("FluidAudio/Models/parakeet-tdt-0.6b-v3").path)
	}

	/// Readable from anywhere without awaiting (the main thread decides which provider to use).
	nonisolated(unsafe) static var isReady = false
	nonisolated(unsafe) static var status = Status.notLoaded {
		didSet { NotificationCenter.default.post(name: .parakeetStatusChanged, object: nil) }
	}

	private var manager: AsrManager?
	private var loading: Task<AsrManager, Error>?

	#if ZEN_DEV_HOOKS
		/// Dev aids only (`--spot`): where the model runs instead of the Neural Engine. Run from a terminal, a load found
		/// no compiled copy for the Neural Engine and macOS spent over 5 minutes making one (2.3 GB of memory, ~750 MB
		/// of disk) before it was stopped; on the GPU nothing has to be made first.
		nonisolated(unsafe) static var testComputeUnits: MLComputeUnits?
	#endif

	/// Where the model runs: nil is FluidAudio's own choice, the Neural Engine (always, outside dev aids).
	private static func configuration() -> MLModelConfiguration? {
		#if ZEN_DEV_HOOKS
			if let units = testComputeUnits {
				let configuration = AsrModels.defaultConfiguration()
				configuration.computeUnits = units
				return configuration
			}
		#endif
		return nil
	}

	/// Downloads (first time) and loads the model. Safe to call repeatedly.
	@discardableResult
	func prepare() async throws -> AsrManager {
		if let manager { return manager }
		if let loading { return try await loading.value }
		let task = Task { () throws -> AsrManager in
			#if ZEN_DEV_HOOKS
				// Dev-only (local builds with ZenDevHooks on): `ZEN_TEST_PARAKEET_DELAY=30 open build/PixelZen.app`
				// loads it that much later, to test listening in the seconds after launch (it loads in 2 s once macOS
				// has compiled it). Up to 10 minutes: a bigger number (or "inf") crashed converting to nanoseconds.
				let testDelay = ProcessInfo.processInfo.environment["ZEN_TEST_PARAKEET_DELAY"].flatMap(Double.init)
				if UserDefaults.standard.bool(forKey: Constants.devHooksDefaultsKey), let delay = testDelay, delay > 0,
					delay <= 600
				{
					Log.info(message: "parakeet: loading \(Int(delay)) s late (ZEN_TEST_PARAKEET_DELAY)")
					try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
				}
			#endif
			// A full disk failed the download with a vague error after a long wait: check first.
			if !Self.isDownloaded, let shortfall = VoiceModels.diskShortfall(for: .hearing) {
				throw NSError(domain: "Zen", code: 28, userInfo: [NSLocalizedDescriptionKey: shortfall])
			}
			let configuration = Self.configuration()
			let models = try await AsrModels.downloadAndLoad(
				configuration: configuration, version: .v3, encoderComputeUnits: configuration?.computeUnits
			) { progress in
				Task { @MainActor in VoiceModels.shared.report(model: .hearing, fraction: progress.fractionCompleted) }
			}
			let manager = AsrManager(config: .default)
			try await manager.loadModels(models)
			return manager
		}
		loading = task
		await Self.set(status: .loading)
		do {
			let manager = try await task.value
			self.manager = manager
			await Self.set(status: .ready)
			Log.info(message: "parakeet: ready")
			return manager
		} catch {
			loading = nil
			await Self.set(status: .failed(error.localizedDescription))
			Log.info(message: "parakeet: load failed: \(error)")
			throw error
		}
	}

	/// Parakeet refuses anything under 300 ms of 16 kHz audio. A quick "yes" or "no" (answering Allow / Skip by
	/// voice) can be that short, so short clips are padded with silence instead of failing.
	static let minimumSamples = 16_000 * 2 / 5

	static func padded(_ samples: [Float]) -> [Float] {
		samples.count >= minimumSamples
			? samples : samples + [Float](repeating: 0, count: minimumSamples - samples.count)
	}

	/// Waits only so long (the loading not counted): a model stuck on the Neural Engine left Zen "transcribing" for good,
	/// and every listen after it. A fresh one is loaded then.
	nonisolated func transcribe(samples: [Float]) async throws -> String {
		try await read(samples: samples).text
	}

	/// A word as Parakeet writes it (punctuation attached), timed in seconds into the input audio.
	struct Word: Sendable {
		let text: String
		let start: Double
		let end: Double
	}

	/// The words, with when each starts.
	nonisolated func transcribeWords(samples: [Float]) async throws -> [Word] {
		Self.words(in: try await read(samples: samples))
	}

	private nonisolated static func words(in result: ASRResult) -> [Word] {
		buildWordTimings(from: result.tokenTimings ?? []).map {
			Word(text: $0.word, start: $0.startTime, end: $0.endTime)
		}
	}

	private nonisolated func read(samples: [Float]) async throws -> ASRResult {
		let manager = try await prepare()
		do {
			return try await Deadline.run(within: Self.limit(samples: samples.count)) {
				// Each utterance starts from a fresh decoder state (no context carried over between requests).
				var state = try TdtDecoderState(decoderLayers: await manager.decoderLayerCount)
				return try await manager.transcribe(Self.padded(samples), decoderState: &state)
			}
		} catch let late as Deadline.Passed {
			Log.info(message: "parakeet: no answer for \(samples.count / 16_000) s of audio; loading it afresh")
			Task { await startOver(instead: manager) }
			throw late
		}
	}

	/// A read takes about a tenth of a second per 15 s of audio; a Mac that's very busy gets 200 times that.
	nonisolated static func limit(samples: Int) -> Double { 20 + Double(samples) / 16_000 / 2 }

	/// A fresh model in place of `stuck` (once per stuck one).
	private func startOver(instead stuck: AsrManager) async {
		guard manager === stuck, Date().timeIntervalSince(startedOverAt) > 600 else { return }
		startedOverAt = Date()
		manager = nil
		loading = nil
		await Self.set(status: .notLoaded)
		_ = try? await prepare()
	}
	private var startedOverAt = Date.distantPast

	/// Parakeet didn't finish loading within the wait (it carries on loading).
	struct StillLoading: LocalizedError {
		var errorDescription: String? { "Parakeet is still loading" }
	}

	/// `transcribe`, waiting at most `seconds` for the model to load first (a model that's loading can't be hurried, and
	/// awaiting it can't be cancelled).
	nonisolated static func transcribe(
		samples: [Float], loadingWithin seconds: Double, includesWordTimings: Bool
	) async throws -> (text: String, words: [Word]) {
		if !isReady {
			do {
				try await Deadline.run(within: seconds) { _ = try await shared.prepare() }
			} catch is Deadline.Passed {
				throw StillLoading()
			}
		}
		let result = try await shared.read(samples: samples)
		return (result.text, includesWordTimings ? words(in: result) : [])
	}

	@MainActor private static func set(status: Status) {
		self.status = status
		isReady = status == .ready
	}
}

extension Notification.Name {
	static let parakeetStatusChanged = Notification.Name("ParakeetStatusChanged")
}

/// Where a listen's words come from once you've finished (pure, tested).
///
/// Parakeet's, whenever it's loaded. In the 20–30 s after launch while it loads, the live preview's (Apple's, every
/// phrase of it: `LivePhrases`), but only if the preview heard you to the end; else Parakeet's, once it has loaded. Until 1.0.17 a listen in those seconds used
/// Apple's recognizer alone, so when macOS's speech service quit (every request on 1 Dec, with the disk full) all
/// that was said was lost, and the listen never ended.
enum FinalWords {
	enum Source: Equatable {
		case parakeet
		/// The live preview's final words.
		case preview
	}

	static func source(isParakeetReady: Bool, isPreviewLive: Bool) -> Source {
		isParakeetReady || !isPreviewLive ? .parakeet : .preview
	}

	/// The preview's words once it has finished, or nil when it broke while finishing (Parakeet hears it instead).
	static func previewWords(_ text: String, hasBroken: Bool) -> String? {
		hasBroken ? nil : text
	}
}

/// Parakeet's live words (the bookkeeping; pure, tested). While you talk, Parakeet reads the audio again every
/// `intervalSeconds`, so the words on the island are its own: the words that will be sent, punctuated, and kept
/// across pauses. A read takes about a tenth of a second whatever its length up to 15 s (FluidAudio pads shorter
/// audio to that), so a long listen (dictation) is read in stretches: once one passes `stretchSeconds`, the audio up
/// to a pause in it (`cut`) is read one last time and kept, and reading goes on from there.
///
/// Until 1.0.17 the live words were Apple's recognizer's: they came 1–3 s behind, started over after every pause
/// (`LivePhrases`), and weren't the words that were sent.
struct LiveReads: Equatable {
	static let intervalSeconds = 0.4
	static let stretchSeconds = 10.0

	/// The words of the audio before `anchor`, kept.
	private(set) var kept = ""
	/// Where the stretch being read begins, in bytes of 16 kHz PCM.
	private(set) var anchor = 0
	/// The latest read of the stretch.
	private(set) var latest = ""
	/// A read has finished: the live words are Parakeet's now, not Apple's.
	private(set) var hasRead = false
	private(set) var isReading = false
	/// How much audio there was when the latest read began.
	private(set) var readAt = 0
	/// Sound since the latest read began.
	private(set) var hasSoundSince = false
	/// One more read is owed once it's quiet: the latest may have caught a word half said.
	private(set) var owesRead = false

	var text: String { [kept, latest].filter { !$0.isEmpty }.joined(separator: " ") }

	struct Job: Equatable {
		/// Where the stretch begins.
		let anchor: Int
		/// All the audio so far.
		let end: Int
		/// The stretch is long: its start, up to a pause, is read and kept first.
		let keepsStart: Bool
	}

	/// More audio came: `count` bytes in all; `isSound`: it's loud enough to be someone talking. Returns a read to
	/// do now, if one is due (never two at once).
	mutating func heard(count: Int, isSound: Bool) -> Job? {
		if isSound { hasSoundSince = true }
		guard !isReading, hasSoundSince || owesRead, count - readAt >= Self.bytes(Self.intervalSeconds) else {
			return nil
		}
		owesRead = hasSoundSince
		hasSoundSince = false
		isReading = true
		readAt = count
		return Job(anchor: anchor, end: count, keepsStart: count - anchor > Self.bytes(Self.stretchSeconds))
	}

	/// A read finished. `words`: the stretch's, nil if the read failed. `keeping`: the words of the audio up to `cut`,
	/// read to be kept (the stretch then begins at `cut`).
	mutating func finished(words: String?, keeping: (words: String, cut: Int)? = nil) {
		isReading = false
		if let keeping {
			kept = [kept, keeping.words].filter { !$0.isEmpty }.joined(separator: " ")
			anchor = keeping.cut
			latest = ""  // it covered the kept audio too
		}
		if let words {
			latest = words
			hasRead = true
		}
	}

	static func bytes(_ seconds: Double) -> Int { Int(seconds * Double(Constants.micBytesPerSecond)) & ~1 }

	/// Where to cut the stretch from `start` to `end` (bytes of `pcm`): the middle of its quietest 0.3 s, a pause
	/// between words, at least 2 s in and 1.5 s before the end.
	static func cut(in pcm: Data, from start: Int, to end: Int) -> Int {
		let window = bytes(0.3)
		let hop = bytes(0.05)
		let first = start + bytes(2)
		let last = end - bytes(1.5) - window
		guard last > first else { return max(start, end - bytes(1.5)) }
		var best = first
		var quietest = Double.infinity
		pcm.withUnsafeBytes { raw in
			let samples = raw.bindMemory(to: Int16.self)
			var at = first
			while at <= last {
				var energy = 0.0
				for i in (at / 2)..<((at + window) / 2) {
					let sample = Double(samples[i])
					energy += sample * sample
				}
				if energy < quietest {
					quietest = energy
					best = at
				}
				at += hop
			}
		}
		return (best + window / 2) & ~1
	}

	/// Whether a block of 16 kHz s16le audio is loud enough to be someone talking (`VoiceActivity.quietGate`).
	static func isSound(_ pcm: Data) -> Bool {
		pcm.withUnsafeBytes { raw in
			let samples = raw.bindMemory(to: Int16.self)
			guard !samples.isEmpty else { return false }
			var energy: Float = 0
			for sample in samples {
				let value = Float(sample) / 32768
				energy += value * value
			}
			return (energy / Float(samples.count)).squareRoot() > VoiceActivity.quietGate
		}
	}
}

final class ParakeetSession: SpeechToTextSession {
	var onTranscript: ((Transcript) -> Void)?
	var onError: ((ServiceProblem) -> Void)?
	var onFinished: (() -> Void)?
	/// Main. Opt in before flush; populated before onFinished, empty if the final words came from Apple.
	var wantsFinalWordTimings = false
	private(set) var finalWordTimings: [ParakeetEngine.Word] = []
	/// Final words in `PointerTrail.WordTiming` form for matching "this" to the pointer trail.
	var finalPointerWords: [PointerTrail.WordTiming] { finalWordTimings.map { ($0.text, $0.start, $0.end) } }
	/// Wall-clock time of the first PCM chunk, aligned with t = 0 of `finalWordTimings`.
	var audioStartedAt: Date? { firstAudioAt.withLock { $0 } }
	/// Words come while you talk: Parakeet's own once it's loaded, Apple's while it loads (once that has stopped,
	/// no words come until Parakeet runs, so the mic level tells Zen you're talking instead).
	var isStreamingInterim: Bool { ParakeetEngine.isReady || isPreviewLive }

	/// Apple's live words, standing in while Parakeet loads. Nil when it was loaded already, and where on-device
	/// recognition isn't available.
	private let preview: AppleSpeechSession?
	/// What the preview has heard so far: the transcript itself if Parakeet is still loading at the end.
	private var previewText = ""
	/// Audio queue (main once the audio has stopped).
	private var pcm = Data()
	/// Main.
	private var isDone = false
	/// Parakeet's live reads: from the audio queue, the reads, and main.
	private let reads = OSAllocatedUnfairLock(initialState: LiveReads())
	/// Between `start()` and `flush()` or `cancel()`.
	private let isReadingLive = OSAllocatedUnfairLock(initialState: false)
	/// Set once when the first non-empty PCM chunk arrives, so `finalWordTimings` share the pointer trail's clock.
	private let firstAudioAt = OSAllocatedUnfairLock<Date?>(initialState: nil)
	/// Main: the live words last passed on (the same words aren't passed on twice).
	private var shown = ""

	/// The preview is running, and so has heard everything so far.
	private var isPreviewLive: Bool { preview.map { !$0.hasStoppedEarly } ?? false }

	/// Apple's recognizer, only while Parakeet loads: once Parakeet reads the audio itself, it isn't needed.
	static func makePreview() -> AppleSpeechSession? {
		!ParakeetEngine.isReady && AppleSpeechToText.isOnDeviceAvailable ? AppleSpeechSession() : nil
	}

	init(preview: AppleSpeechSession? = ParakeetSession.makePreview()) {
		self.preview = preview
		preview?.onTranscript = { [weak self] transcript in
			guard let self, !self.isDone else { return }
			if !transcript.text.isEmpty { self.previewText = transcript.text }
			// A final one only comes as the preview stops: it's no sign that you've finished. Once Parakeet has read
			// the audio (it finished loading mid-listen), its words replace Apple's.
			if !transcript.isFinal, !self.reads.withLock({ $0.hasRead }) { self.show(transcript.text) }
		}
		// A preview problem never blocks the real transcript: Parakeet hears all the audio.
	}

	func start(claudeToken: String?) {
		isReadingLive.withLock { $0 = true }
		preview?.start(claudeToken: nil)
	}

	/// The audio heard so far (16 kHz PCM): read it on the queue that sends audio. Zen transcribes it early to start
	/// a finished-sounding request before the pause is over.
	var audioSoFar: Data { pcm }

	func send(pcm data: Data) {
		guard !isDone else { return }
		if !data.isEmpty {
			let arrived = Date()
			firstAudioAt.withLock { if $0 == nil { $0 = arrived } }
		}
		pcm.append(data)
		preview?.send(pcm: data)
		guard ParakeetEngine.isReady, isReadingLive.withLock({ $0 }) else { return }
		let isSound = LiveReads.isSound(data)
		let count = pcm.count
		guard let job = reads.withLock({ $0.heard(count: count, isSound: isSound) }) else { return }
		let audio = pcm
		Task.detached(priority: .userInitiated) { [weak self] in await self?.read(job, audio: audio) }
	}

	/// One live read (off the main thread): the stretch's words, after keeping its start when it's long.
	private func read(_ job: LiveReads.Job, audio: Data) async {
		var keeping: (words: String, cut: Int)?
		var from = job.anchor
		if job.keepsStart {
			let cut = LiveReads.cut(in: audio, from: job.anchor, to: job.end)
			if let words = try? await ParakeetEngine.shared.transcribe(
				samples: Self.floats(from: audio.subdata(in: job.anchor..<cut)))
			{
				keeping = (words.trimmingCharacters(in: .whitespacesAndNewlines), cut)
				from = cut
			}
		}
		let words = try? await ParakeetEngine.shared.transcribe(
			samples: Self.floats(from: audio.subdata(in: from..<job.end)))
		let text = reads.withLock { reads in
			reads.finished(words: words?.trimmingCharacters(in: .whitespacesAndNewlines), keeping: keeping)
			return reads.text
		}
		DispatchQueue.main.async { [weak self] in self?.show(text) }
	}

	/// Passes on new live words (main). Words can also go: a cough read as "Yeah." at first, then as nothing.
	private func show(_ text: String) {
		guard !isDone, text != shown else { return }
		shown = text
		onTranscript?(Transcript(text: text, isFinal: false))
	}

	func flush() {
		guard !isDone else { return }
		isReadingLive.withLock { $0 = false }
		let samples = Self.floats(from: pcm)
		switch FinalWords.source(isParakeetReady: ParakeetEngine.isReady, isPreviewLive: isPreviewLive) {
		case .parakeet:
			preview?.cancel()
			transcribe(samples)
		case .preview:
			guard let preview else { return transcribe(samples) }
			Log.info(message: "stt: Parakeet still loading; using the live words")
			preview.onFinished = { [weak self, weak preview] in
				guard let self, !self.isDone else { return }
				if let words = FinalWords.previewWords(self.previewText, hasBroken: preview?.hasBroken ?? true) {
					self.finish(text: words)
				} else {
					self.transcribe(samples)
				}
			}
			preview.flush()
		}
	}

	/// Parakeet's transcript, waiting for the model if it's still loading (the live words stopped, so nothing else
	/// heard you), but not forever.
	private func transcribe(_ samples: [Float]) {
		if !ParakeetEngine.isReady { Log.info(message: "stt: waiting for Parakeet to load (no live words)") }
		let wait = Constants.parakeetLoadWaitSeconds
		let includesWordTimings = wantsFinalWordTimings
		Task { [weak self] in
			do {
				let result = try await ParakeetEngine.transcribe(
					samples: samples, loadingWithin: wait, includesWordTimings: includesWordTimings)
				await MainActor.run { self?.finish(text: result.text, words: result.words) }
			} catch is ParakeetEngine.StillLoading {
				Log.info(message: "stt: Parakeet still loading after \(Int(wait)) s")
				await MainActor.run {
					self?.fail(
						title: "I'm still getting ready to hear you",
						detail: "My speech model is still loading. Try again in a few seconds.")
				}
			} catch {
				await MainActor.run {
					self?.fail(
						title: "Couldn't transcribe that",
						detail: "Parakeet ran into a problem: \(error.localizedDescription)")
				}
			}
		}
	}

	func cancel() {
		isReadingLive.withLock { $0 = false }
		isDone = true
		preview?.cancel()
	}

	private func finish(text: String, words: [ParakeetEngine.Word] = []) {
		guard !isDone else { return }
		isDone = true
		finalWordTimings = words
		onTranscript?(Transcript(text: text.trimmingCharacters(in: .whitespacesAndNewlines), isFinal: true))
		onFinished?()
	}

	private func fail(title: String, detail: String) {
		guard !isDone else { return }
		isDone = true
		onError?(ServiceProblem(title: title, detail: detail))
		onFinished?()
	}

	/// 16 kHz mono signed 16-bit PCM → floats in -1…1, which Parakeet expects.
	static func floats(from pcm: Data) -> [Float] {
		pcm.withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
	}
}

/// Settings → Voice: is Parakeet downloaded and ready?
struct ParakeetStatusRow: View {
	@State private var status = ParakeetEngine.status

	var body: some View {
		HStack(spacing: 8) {
			Image(systemName: icon).foregroundStyle(color)
			Text(text).font(.callout).foregroundStyle(.secondary)
			Spacer()
			if case .failed = status {
				Button("Try again") { Task { try? await ParakeetEngine.shared.prepare() } }
			}
		}
		.onReceive(NotificationCenter.default.publisher(for: .parakeetStatusChanged).receive(on: RunLoop.main)) { _ in
			status = ParakeetEngine.status
		}
	}

	private var text: String {
		switch status {
		case .notLoaded: return "Not downloaded yet. It downloads the first time Zen listens."
		case .loading:
			return "Downloading and preparing the model (about 0.5 GB). Apple's on-device speech is used meanwhile."
		case .ready: return "Ready. Runs on this Mac's Neural Engine, offline."
		case .failed(let reason): return "Couldn't load: \(reason)"
		}
	}

	private var icon: String {
		switch status {
		case .ready: return "checkmark.circle.fill"
		case .failed: return "exclamationmark.triangle.fill"
		case .notLoaded, .loading: return "arrow.down.circle"
		}
	}

	private var color: Color {
		switch status {
		case .ready: return .green
		case .failed: return .orange
		case .notLoaded, .loading: return .secondary
		}
	}
}
