import AVFoundation
import AppKit
import CoreML
import FluidAudio

// Zen's pixel voice (VT323) must be registered before any island view renders.
Pixel.registerFonts()

/// Keeps the main thread serving the main queue until a dev aid's task calls `exit`. Not `dispatchMain()`: a worker
/// thread then runs the main queue, and Parakeet's status, posted to VoiceModels' observer on `OperationQueue.main`,
/// waited for that same queue for good (a `--spot` run sat in `ParakeetEngine.prepare()` at 0 % CPU).
func serveMainUntilExit() -> Never {
	// A timer gives the run loop a source; without one, `run()` returns at once.
	_ = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in }
	while true { RunLoop.main.run() }
}

// Dev aid: `PixelZen --transcribe <16 kHz mono wav>…` runs Parakeet on each file and prints the text and timing.
if let i = CommandLine.arguments.firstIndex(of: "--transcribe"), i + 1 < CommandLine.arguments.count {
	let urls = CommandLine.arguments[(i + 1)...].map { URL(fileURLWithPath: $0) }
	Task.detached {
		do {
			var start = Date()
			try await ParakeetEngine.shared.prepare()
			print("model ready in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
			for url in urls {
				let file = try AVAudioFile(forReading: url)
				let buffer = AVAudioPCMBuffer(
					pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
				try file.read(into: buffer)
				let samples = Array(
					UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
				start = Date()
				let text = try await ParakeetEngine.shared.transcribe(samples: samples)
				let seconds = Double(samples.count) / 16000
				print(
					"\(url.lastPathComponent)\t\(String(format: "%.1f", seconds)) s of audio → \(String(format: "%.2f", Date().timeIntervalSince(start))) s: \(text)"
				)
			}
		} catch {
			print("transcribe failed: \(error)")
		}
		exit(0)
	}
	// Keep the main thread running: the engine publishes its status on the main actor (a semaphore here deadlocked).
	serveMainUntilExit()
}

#if ZEN_DEV_HOOKS
	// Dev aid, local builds only (FOUNDATION-PLAN §9, the keyword-spotter trial): `PixelZen --spot <16 kHz mono wav>…`
	// reads each file two ways and prints a tab-separated line for it: what Parakeet writes and whether Zen's rules
	// wake on that (the phrase first, inside talk, or said alone), and the best score FluidAudio's CTC keyword spotter
	// (Parakeet CTC 110M, downloaded on first use) gives each form of the phrase, where, and how long it took. Both
	// models run on the GPU (`ZEN_SPOT_UNITS=ane` or `cpu` to change), so nothing waits for a Neural Engine compile.
	// `ZEN_SPOT_TERMS='[{"text":"Hey Zen","ids":[285,981,966,1022,19]}]'` spots those token ids as given: FluidAudio's
	// tokenizer lowercases every phrase, but this model writes "Hey Zen" with capitals ("▁He y ▁ Z en", not "▁he y ▁ z
	// en"). `ZEN_SPOT_NO_PARAKEET=1` leaves Parakeet out ("-" in its columns); `ZEN_SPOT_DECODE=1` adds what the CTC
	// model itself writes (its likeliest token in each frame).
	if let i = CommandLine.arguments.firstIndex(of: "--spot"), i + 1 < CommandLine.arguments.count {
		let urls = CommandLine.arguments[(i + 1)...].map { URL(fileURLWithPath: $0) }
		let environment = ProcessInfo.processInfo.environment
		let units: MLComputeUnits =
			switch environment["ZEN_SPOT_UNITS"] {
			case "ane": .cpuAndNeuralEngine
			case "cpu": .cpuOnly
			default: .cpuAndGPU
			}
		let given = environment["ZEN_SPOT_TERMS"].map { json in
			((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] ?? []).compactMap {
				term -> (text: String, ids: [Int])? in
				guard let text = term["text"] as? String, let ids = term["ids"] as? [Int] else { return nil }
				return (text, ids)
			}
		}
		let isParakeetLeftOut = environment["ZEN_SPOT_NO_PARAKEET"] == "1"
		let isDecoded = environment["ZEN_SPOT_DECODE"] == "1"
		Task.detached {
			do {
				if !isParakeetLeftOut {
					ParakeetEngine.testComputeUnits = units
					try await ParakeetEngine.shared.prepare()
				}
				// CtcModels' own loaders always put the encoder on the Neural Engine: load the two models here instead
				// (the mel front end on the CPU, as FluidAudio does), downloading them the first time.
				let variant = CtcModelVariant.ctc110m
				let directory = CtcModels.defaultCacheDirectory(for: variant)
				let parent = directory.deletingLastPathComponent()
				let mel = try await ModelHub.loadModels(
					variant.repo, modelNames: [ModelNames.CTC.melSpectrogramPath], directory: parent,
					computeUnits: .cpuOnly)
				let encoder = try await ModelHub.loadModels(
					variant.repo, modelNames: [ModelNames.CTC.audioEncoderPath], directory: parent, computeUnits: units)
				let vocabularyFile = directory.appendingPathComponent(ModelNames.CTC.vocabularyPath)
				let json = try JSONSerialization.jsonObject(with: Data(contentsOf: vocabularyFile)) as? [String: String]
				var tokenNames: [Int: String] = [:]
				for (key, value) in json ?? [:] { if let id = Int(key) { tokenNames[id] = value } }
				let configuration = MLModelConfiguration()
				configuration.computeUnits = units
				let models = CtcModels(
					melSpectrogram: mel[ModelNames.CTC.melSpectrogramPath]!,
					encoder: encoder[ModelNames.CTC.audioEncoderPath]!, configuration: configuration,
					vocabulary: tokenNames, variant: variant, directory: directory)
				let tokenizer = try await CtcTokenizer.load(from: directory)
				let spotter = CtcKeywordSpotter(models: models)
				let terms =
					given?.map { CustomVocabularyTerm(text: $0.text, ctcTokenIds: $0.ids) }
					?? ["hey zen", "hi zen", "okay zen"].map {
						CustomVocabularyTerm(text: $0, ctcTokenIds: tokenizer.encode($0))
					}
				for term in terms {
					FileHandle.standardError.write(Data("spot: \(term.text) → \(term.ctcTokenIds ?? [])\n".utf8))
				}
				let vocabulary = CustomVocabularyContext(terms: terms)
				let header =
					["file", "seconds", "parakeet", "wakes"] + terms.flatMap { [$0.text, "at"] } + ["ctc ms"]
					+ (isDecoded ? ["ctc reads"] : [])
				print(header.joined(separator: "\t"))
				for url in urls {
					let file = try AVAudioFile(forReading: url)
					let buffer = AVAudioPCMBuffer(
						pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
					try file.read(into: buffer)
					let samples = Array(
						UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
					var text = "-"
					var wakes = "-"
					if !isParakeetLeftOut {
						text = try await ParakeetEngine.shared.transcribe(samples: samples)
						let words = text.split(separator: " ").map(String.init)
						let isWake =
							WakePhrase.match(text: text, isRelaxed: false) != nil
							|| WakePhrase.within(words: words) != nil
							|| WakePhrase.isSaidAlone(text: text, soundSeconds: WakeAudio.soundSeconds(samples))
						wakes = isWake ? "yes" : "no"
					}
					let start = Date()
					let spotted = try await spotter.spotKeywordsWithLogProbs(
						audioSamples: samples, customVocabulary: vocabulary, minScore: -1000)
					let milliseconds = Date().timeIntervalSince(start) * 1000
					var columns = [
						url.lastPathComponent, String(format: "%.1f", Double(samples.count) / 16000), text, wakes,
					]
					for term in terms {
						let best = spotted.detections.filter { $0.term.text == term.text }.max { $0.score < $1.score }
						columns.append(best.map { String(format: "%.2f", $0.score) } ?? "-")
						columns.append(best.map { String(format: "%.2f", $0.startTime) } ?? "-")
					}
					columns.append(String(format: "%.0f", milliseconds))
					if isDecoded {
						var pieces: [String] = []
						var previous = -1
						let blank = ContextBiasingConstants.defaultBlankId
						for frame in spotted.logProbs {
							guard let id = frame.indices.max(by: { frame[$0] < frame[$1] }) else { continue }
							if id != previous, id != blank, let piece = tokenNames[id] { pieces.append(piece) }
							previous = id
						}
						columns.append(pieces.joined().replacingOccurrences(of: "▁", with: " "))
					}
					print(columns.joined(separator: "\t"))
				}
			} catch {
				print("spot failed: \(error)")
			}
			exit(0)
		}
		serveMainUntilExit()
	}
#endif

// Dev aid: `PixelZen --say "<text>" <out.wav> [speed] [macos]` speaks into a wav, with Kokoro (24 kHz) or the macOS
// voice, at a speed (`VoiceSpeed`, 1 by default), as replies are spoken; it prints the timing and how long the speech
// itself lasts, silence before and after left out (Scripts/voice-speed-test.sh).
if let i = CommandLine.arguments.firstIndex(of: "--say"), i + 2 < CommandLine.arguments.count {
	let text = CommandLine.arguments[i + 1]
	let url = URL(fileURLWithPath: CommandLine.arguments[i + 2])
	let options = CommandLine.arguments.dropFirst(i + 3)
	let config = {
		var config = Config()
		config.textToSpeech.speed = options.first.flatMap(Double.init) ?? VoiceSpeed.normal
		return config
	}()
	let isMacVoice = options.contains("macos")
	Task.detached {
		do {
			let start = Date()
			if !isMacVoice {
				try await KokoroEngine.shared.prepare()
				print("model ready in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
			}
			let provider: TextToSpeechProvider = isMacVoice ? SystemTextToSpeech() : KokoroTextToSpeech()
			let spoken = Date()
			var file: AVAudioFile?
			var level = SpeechSpan()
			for try await buffer in provider.synthesize(text: text, config: config) {
				if file == nil { file = try AVAudioFile(forWriting: url, settings: buffer.format.settings) }
				try file?.write(from: buffer)
				level.add(buffer)
			}
			let elapsed = Date().timeIntervalSince(spoken)
			print(
				"\(String(format: "%.2f", elapsed)) s → \(String(format: "%.2f", level.seconds)) s of speech "
					+ "at \(VoiceSpeed.label(config.textToSpeech.speed)): \(url.path)")
		} catch {
			print("say failed: \(error)")
		}
		exit(0)
	}
	serveMainUntilExit()
}

/// How long speech lasts, from the first sound to the last: what a voice's speed changes.
struct SpeechSpan {
	private var frames = 0
	private var first: Int?
	private var last = 0
	private var rate = 24000.0

	var seconds: Double { first.map { Double(last - $0) / rate } ?? 0 }

	mutating func add(_ buffer: AVAudioPCMBuffer) {
		rate = buffer.format.sampleRate
		let count = Int(buffer.frameLength)
		for index in 0..<count where Self.level(buffer, index) > 0.01 {
			if first == nil { first = frames + index }
			last = frames + index
		}
		frames += count
	}

	private static func level(_ buffer: AVAudioPCMBuffer, _ index: Int) -> Float {
		if let samples = buffer.floatChannelData { return abs(samples[0][index]) }
		if let samples = buffer.int16ChannelData { return abs(Float(samples[0][index]) / 32768) }
		return 0
	}
}

// Dev aid: `PixelZen --route-test "<text>" release|hold`: does a reply play to the end when the output changes under it?
if let i = CommandLine.arguments.firstIndex(of: "--route-test"), i + 2 < CommandLine.arguments.count {
	RouteTest.run(text: CommandLine.arguments[i + 1], mode: CommandLine.arguments[i + 2])
	dispatchMain()
}

// Check from the signed app process so diagnostics see the same grants as the notch.
if CommandLine.arguments.contains("--check-mac-access") {
	print(
		"Accessibility: \(MacPermission.accessibility.isGranted), Screen Recording: \(MacPermission.screenRecording.isGranted)"
	)
	exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-hud"), i + 1 < CommandLine.arguments.count {
	_ = NSApplication.shared
	MainActor.assumeIsolated { HUDPreview.render(to: CommandLine.arguments[i + 1]) }
	exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-hud-spec"), i + 2 < CommandLine.arguments.count {
	_ = NSApplication.shared
	MainActor.assumeIsolated {
		HUDPreview.renderSpec(specPath: CommandLine.arguments[i + 1], to: CommandLine.arguments[i + 2])
	}
	exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-island"), i + 1 < CommandLine.arguments.count {
	MainActor.assumeIsolated { IslandPreview.render(to: CommandLine.arguments[i + 1]) }
	exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-onboarding"), i + 1 < CommandLine.arguments.count {
	_ = NSApplication.shared
	MainActor.assumeIsolated { OnboardingPreview.render(to: CommandLine.arguments[i + 1]) }
	exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-settings"), i + 1 < CommandLine.arguments.count {
	_ = NSApplication.shared
	MainActor.assumeIsolated { SettingsPreview.render(to: CommandLine.arguments[i + 1]) }
	exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-license"), i + 1 < CommandLine.arguments.count {
	_ = NSApplication.shared
	MainActor.assumeIsolated { LicensePreview.render(to: CommandLine.arguments[i + 1]) }
	exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-threads"), i + 1 < CommandLine.arguments.count {
	_ = NSApplication.shared
	MainActor.assumeIsolated { ThreadsPreview.render(to: CommandLine.arguments[i + 1]) }
	exit(0)
}

if let i = CommandLine.arguments.firstIndex(of: "--render-mascot") {
	guard i + 1 < CommandLine.arguments.count else {
		fputs("Usage: PixelZen --render-mascot <directory>\n", stderr)
		exit(2)
	}
	_ = NSApplication.shared
	do {
		try MainActor.assumeIsolated { try MascotPreview.render(to: CommandLine.arguments[i + 1]) }
	} catch {
		fputs("Could not render mascot sheets: \(error.localizedDescription)\n", stderr)
		exit(1)
	}
	exit(0)
}

// Writing to a child process that just died (the brain, a tool) must fail as an error, not kill PixelZen.
signal(SIGPIPE, SIG_IGN)

MainActor.assumeIsolated {
	guard SingleInstance.claim() else {
		Log.flush()
		exit(0)
	}
	MainThreadWatchdog.shared.start()  // a frozen main thread restarts Zen instead of leaving it stuck
	let app = NSApplication.shared
	let delegate = AppDelegate()
	app.delegate = delegate
	app.setActivationPolicy(.accessory)
	app.run()
}
