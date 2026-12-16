import AVFoundation
import FluidAudio
import SwiftUI

/// Kokoro-82M (Apache-2.0) through FluidAudio (Apache-2.0), on the Neural Engine: Zen's voice, on this Mac.
/// Offline and free. The model (a few hundred MB) downloads once, in the background, on first launch; until it is
/// ready the macOS voice speaks instead.
///
/// Speech is made sentence by sentence, so Zen starts talking after the first sentence rather than the whole reply.
struct KokoroTextToSpeech: TextToSpeechProvider {
	struct Settings: Codable, Equatable {
		/// A Kokoro voice pack. Others download on first use.
		var voice = KokoroTextToSpeech.defaultVoice
	}

	/// Zen's voice: the same on every Mac.
	static let defaultVoice = "af_heart"

	/// Zen's three named voices (setup and Settings → Voice): one warm, one bright, one deep.
	static let zenVoices: [(id: String, name: String)] = [
		("af_heart", "Zen"), ("af_bella", "Breeze"), ("am_fenrir", "Ember"),
	]

	/// The English voices worth offering (Kokoro's own grades), with friendly names.
	static let voices: [(id: String, name: String, detail: String)] = [
		("af_heart", "Heart", "American · warm (Zen's voice)"),
		("af_bella", "Bella", "American · bright"),
		("af_nicole", "Nicole", "American · soft"),
		("af_sarah", "Sarah", "American · calm"),
		("am_michael", "Michael", "American · male"),
		("am_fenrir", "Fenrir", "American · male, deep"),
		("am_puck", "Puck", "American · male, lively"),
		("bf_emma", "Emma", "British"),
		("bm_george", "George", "British · male"),
		("bm_fable", "Fable", "British · male"),
	]

	let id = TextToSpeechProviderID.kokoro
	let title = "Kokoro (on this Mac)"
	let subtitle = "Natural voice on this Mac. Offline and free."
	let icon = "waveform"
	let credential = ProviderCredential.none

	func synthesize(text: String, config: Config) -> AsyncThrowingStream<AVAudioPCMBuffer, Error> {
		let settings = config.textToSpeech.kokoro
		// Kokoro's own speed: its durations are divided by it, so the voice stays itself, only quicker or slower.
		let speed = Float(VoiceSpeed.clamped(config.textToSpeech.speed))
		let parts = SpeechText.split(text: text)
		return AsyncThrowingStream { continuation in
			let task = Task {
				for (index, part) in parts.enumerated() {
					do {
						try Task.checkCancellation()
						let samples = try await KokoroEngine.shared.synthesize(
							text: part, voice: settings.voice, speed: speed)
						if let buffer = Self.buffer(samples: samples) { continuation.yield(buffer) }
					} catch is CancellationError {
						break
					} catch {
						// The macOS voice says the rest.
						let unspoken = parts[index...].joined(separator: " ")
						continuation.finish(
							throwing: TextToSpeechFailure(reason: "\(error)", unspokenText: unspoken))
						return
					}
				}
				continuation.finish()
			}
			continuation.onTermination = { _ in task.cancel() }
		}
	}

	/// 24 kHz mono float samples → a PCM buffer the Speaker plays as-is.
	static func buffer(samples: [Float]) -> AVAudioPCMBuffer? {
		guard !samples.isEmpty,
			let format = AVAudioFormat(
				commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false),
			let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
		else { return nil }
		buffer.frameLength = AVAudioFrameCount(samples.count)
		samples.withUnsafeBufferPointer { source in
			buffer.floatChannelData![0].update(from: source.baseAddress!, count: samples.count)
		}
		return buffer
	}

	@MainActor func settingsSection(model: SettingsModel) -> AnyView {
		AnyView(
			SettingsGroup(
				title: "Kokoro", footer: "Kokoro-82M, Apache-2.0. Speech is made on this Mac; nothing is sent anywhere."
			) {
				SettingsRow("Voice", icon: "person.wave.2") {
					Select(
						options: Self.voices.map { SelectOption(id: $0.id, title: $0.name, subtitle: $0.detail) },
						selection: Binding(root: model, keyPath: \.config.textToSpeech.kokoro.voice))
				}
				SettingsRow("Speed", icon: "gauge.with.dots.needle.50percent") {
					ValueSlider(
						value: Binding(root: model, keyPath: \.config.textToSpeech.speed), range: VoiceSpeed.range,
						step: 0.05
					) { VoiceSpeed.label($0) }
				}
				KokoroStatusRow().padding(.horizontal, 14).padding(.vertical, 10)
			}
		)
	}
}

/// Loads Kokoro once and speaks with it. Thread-safe (an actor).
actor KokoroEngine {
	static let shared = KokoroEngine()

	enum Status: Equatable {
		case notLoaded, loading, ready
		case failed(String)
	}

	/// Readable from anywhere without awaiting (the main thread decides which voice to use).
	nonisolated(unsafe) static var isReady = false
	nonisolated(unsafe) static var status = Status.notLoaded {
		didSet { NotificationCenter.default.post(name: .kokoroStatusChanged, object: nil) }
	}

	/// It gave nothing for too long (`VoiceSilence`): the macOS voice speaks at once for a while, rather than each
	/// reply waiting for Kokoro first, and a fresh one is loaded meanwhile. Main thread.
	static func rest(seconds: Double = 60, reload: Bool = true) {
		restsUntil = .now() + seconds
		if reload { Task { await shared.startOver() } }
	}
	static var isResting: Bool { DispatchTime.now() < restsUntil }
	nonisolated(unsafe) private static var restsUntil = DispatchTime(uptimeNanoseconds: 0)

	/// Said silently once loaded, after "Hi.": longer than Kokoro's biggest fixed-size models (64 tokens, 200 frames),
	/// so it takes the variable-length path a long reply takes, with a word no dictionary has (G2P). That path is
	/// compiled on first use: with Core ML's cache emptied (the disk filled up), the first long reply paid 3–4 s for
	/// it, and more when the compile couldn't be saved, past the 8 s silence limit. Measured 2026-12-08.
	static let warmUpLongLine =
		"PixelZen is ready whenever you need a hand with anything on your Mac, "
		+ "from your calendar and email to the apps you use every day."

	private func startOver() async {
		guard manager != nil, Date().timeIntervalSince(startedOverAt) > 600 else { return }
		startedOverAt = Date()
		manager = nil
		loading = nil
		await Self.set(status: .notLoaded)
		_ = try? await prepare()
	}
	private var startedOverAt = Date.distantPast

	private var manager: KokoroAneManager?
	private var loading: Task<KokoroAneManager, Error>?

	/// Downloads (first time) and loads the model. Safe to call repeatedly.
	@discardableResult
	func prepare() async throws -> KokoroAneManager {
		if let manager { return manager }
		if let loading { return try await loading.value }
		let task = Task { () throws -> KokoroAneManager in
			let version: KokoroAneVersion
			if #available(macOS 15, *) { version = .v3 } else { version = .legacy }
			let manager = KokoroAneManager(defaultVoice: KokoroTextToSpeech.defaultVoice, version: version)
			try await manager.initialize()
			// Warm up both paths (short fixed-size, long variable-length) so no real reply pays for compiling them.
			_ = try await manager.synthesizeDetailed(text: "Hi.")
			_ = try? await manager.synthesizeDetailed(text: Self.warmUpLongLine)
			return manager
		}
		loading = task
		await Self.set(status: .loading)
		do {
			let manager = try await task.value
			self.manager = manager
			await Self.set(status: .ready)
			Log.info(message: "kokoro: ready")
			return manager
		} catch {
			loading = nil
			await Self.set(status: .failed(error.localizedDescription))
			Log.info(message: "kokoro: load failed: \(error)")
			throw error
		}
	}

	/// 24 kHz mono float samples. Short lines come from memory once said: Zen's commonest ones are ready-made.
	func synthesize(text: String, voice: String, speed: Float) async throws -> [Float] {
		let key = "\(voice)|\(speed)|\(text)"
		if let ready = ready[key] { return ready }
		let manager = try await prepare()
		let samples = try await manager.synthesizeDetailed(text: text, voice: voice, speed: speed).samples
		if text.count <= Self.readyLineLength {
			if ready.count >= Self.readyLineCount, let oldest = readyOrder.first {
				readyOrder.removeFirst()
				ready[oldest] = nil
			}
			ready[key] = samples
			readyOrder.append(key)
		}
		return samples
	}

	/// Short lines kept as audio (each about a second: ~100 KB).
	private var ready: [String: [Float]] = [:]
	private var readyOrder: [String] = []
	private static let readyLineLength = 40
	private static let readyLineCount = 64

	/// Zen's commonest short lines, said once in the background so they play at once later.
	static let commonLines = [
		"Done.", "On it.", "Okay.", "You're welcome.", "Anytime.", "Muted.", "Sound's back on.", "Next one.",
		"Going back.", "Dark mode's on.", "Light mode's on.", "Got it.", "Sure.",
		"Looking at your screen.", "Working on your screen.", "Typing.", "Opening the app.", "Opening Settings.",
		"Reading the document.", "Running a command.", "Searching the web.", "Reading a page.",
		"Looking through your files.", "Making the changes.", "Working in Chrome.",
	]

	/// Says the common lines in `voice` ahead of time.
	func prepareCommonLines(voice: String, speed: Float) async {
		for line in Self.commonLines { _ = try? await synthesize(text: line, voice: voice, speed: speed) }
	}

	@MainActor static func set(status: Status) {
		self.status = status
		isReady = status == .ready
		// Once a reloaded engine is ready again, end the rest period immediately instead of holding the macOS voice.
		if status == .ready { restsUntil = DispatchTime(uptimeNanoseconds: 0) }
	}
}

extension Notification.Name {
	static let kokoroStatusChanged = Notification.Name("KokoroStatusChanged")
}

/// Settings → Voice: is Kokoro downloaded and ready?
struct KokoroStatusRow: View {
	@State private var status = KokoroEngine.status

	var body: some View {
		HStack(spacing: 8) {
			Image(systemName: icon).foregroundStyle(color)
			Text(text).font(.callout).foregroundStyle(.secondary)
			Spacer()
			if case .failed = status {
				Button("Try again") { Task { try? await KokoroEngine.shared.prepare() } }
			}
		}
		.onReceive(NotificationCenter.default.publisher(for: .kokoroStatusChanged).receive(on: RunLoop.main)) { _ in
			status = KokoroEngine.status
		}
		.task { if status == .notLoaded { try? await KokoroEngine.shared.prepare() } }
	}

	private var text: String {
		switch status {
		case .notLoaded: return "Not downloaded yet."
		case .loading: return "Downloading and preparing the voice. The macOS voice speaks meanwhile."
		case .ready: return "Ready. Runs on this Mac, offline."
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
