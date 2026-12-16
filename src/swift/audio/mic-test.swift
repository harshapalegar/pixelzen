import AVFoundation
import os

/// Dev-only (defaults ZenDevHooks, action "micTest"): opens a mic the way listening does, for a few seconds, and logs
/// what came through (format, how much audio, how loud), then what Parakeet hears in it. `Scripts/mic-test.sh` plays a
/// sentence through the speakers meanwhile, so the whole path (mic → 16 kHz → speech-to-text) is checked end to end
/// on the real hardware, with the app's own microphone permission.
@MainActor enum MicTest {
	private static var current: Run?

	private static var currentSession: SessionRun?

	/// `choice` as in Settings (a device UID, `MicrophoneChoice.builtIn`), or nil for the system default.
	static func run(choice: String?, seconds: Double) {
		guard current == nil, currentSession == nil else {
			Log.info(message: "mictest: already running")
			return
		}
		let run = Run(choice: choice, seconds: seconds)
		current = run
		run.start { current = nil }
	}

	/// The same mic, through the session a real listen uses (`SpeechToTextProviders.active`): checks which words a
	/// listen ends with, including while Parakeet loads and when Apple's live words stop (ZenTestBreakAppleSpeech).
	/// Logs "mictest: session heard …" or "mictest: session error …", then "mictest: done".
	/// With `file` (any audio file), that file is played into the session in real time instead of the mic, then
	/// silence until `seconds`: for checking the words with the lid closed, where the built-in mic sends zeros.
	static func runSession(choice: String?, seconds: Double, config: Config, file: URL? = nil) {
		guard current == nil, currentSession == nil else {
			Log.info(message: "mictest: already running")
			return
		}
		let run = SessionRun(choice: choice, seconds: seconds, config: config, file: file)
		currentSession = run
		run.start { currentSession = nil }
	}

	@MainActor private final class SessionRun {
		let capture = AudioCapture()
		let session: SpeechToTextSession
		let provider: SpeechToTextProviderID
		let file: URL?
		var seconds: Double
		var partials = 0
		var finalText = ""
		var timer: Timer?
		/// The file's audio (16 kHz PCM) and how much of it, then of silence, has been sent.
		var played: Data?
		var sent = 0

		init(choice: String?, seconds: Double, config: Config, file: URL?) {
			let provider = SpeechToTextProviders.active(config: config)
			self.provider = provider.id
			session = provider.makeSession(config: config)
			capture.preferredInput = choice
			self.seconds = seconds
			self.file = file
		}

		/// Sends the file's audio due by now, in 0.1 s blocks as the mic does, and silence after it.
		private func play(until elapsed: Double) {
			guard let played else { return }
			let block = 3200
			while sent + block <= Int(elapsed * 16000) * 2 {
				var data = Data(count: block)
				if sent < played.count {
					let end = min(sent + block, played.count)
					data.replaceSubrange(0..<(end - sent), with: played[sent..<end])
				}
				session.send(pcm: data)
				sent += block
			}
		}

		func start(done: @escaping @MainActor () -> Void) {
			let session = session
			if file == nil { capture.onPCM16k = { data, _ in session.send(pcm: data) } }
			let openedAt = Date()
			session.onTranscript = { [weak self] transcript in
				if transcript.isFinal {
					self?.finalText += transcript.text
				} else {
					self?.partials += 1
					// Every live update, to see how the words on the island grow (and whether any drop out).
					let at = String(format: "%.2f", Date().timeIntervalSince(openedAt))
					Log.info(message: "mictest: live +\(at) s: \(transcript.text)")
				}
			}
			session.onError = { problem in
				Log.info(message: "mictest: session error \(problem.title): \(problem.detail)")
			}
			session.start(claudeToken: nil)
			let name: String
			do {
				if let file {
					let audio = try PCM.mono16k(file: file)
					played = audio
					seconds = max(seconds, Double(audio.count) / 32000 + 1)
					name = file.lastPathComponent
				} else {
					try capture.start()
					name = capture.inputName ?? "the default input"
				}
			} catch {
				Log.info(message: "mictest: \(error.localizedDescription)")
				Log.info(message: "mictest: done")
				done()
				return
			}
			Log.info(
				message:
					"mictest: session (\(provider.rawValue), Parakeet ready: \(ParakeetEngine.isReady)) with \(name) for \(seconds) s"
			)
			let startedAt = Date()
			timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
				MainActor.assumeIsolated {
					guard let self else { return timer.invalidate() }
					let elapsed = Date().timeIntervalSince(startedAt)
					self.play(until: min(elapsed, self.seconds))
					let isOver = self.file == nil ? !self.capture.isRunning : false
					guard elapsed >= self.seconds || isOver else { return }
					timer.invalidate()
					self.finish(done: done)
				}
			}
		}

		private func finish(done: @escaping @MainActor () -> Void) {
			let signal = file == nil ? "\(capture.signal)" : "file"
			capture.stop()
			// The last block is handed on as the mic closes.
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
				let flushedAt = Date()
				Log.info(
					message:
						"mictest: flushing (signal \(signal), live words \(session.isStreamingInterim), \(partials) partial results, Parakeet ready: \(ParakeetEngine.isReady))"
				)
				session.onFinished = { [self] in
					let wait = String(format: "%.1f", Date().timeIntervalSince(flushedAt))
					Log.info(message: "mictest: session heard \"\(finalText)\" after \(wait) s")
					Log.info(message: "mictest: done")
					done()
				}
				session.flush()
			}
		}
	}

	@MainActor private final class Run {
		let capture = AudioCapture()
		let seconds: Double
		let pcm = OSAllocatedUnfairLock(initialState: Data())
		/// Apple's on-device recognizer on the same audio: Parakeet's live preview, which tells Zen you're talking.
		let preview = AppleSpeechSession()
		var previewWords: [String] = []
		var peakLevel: Float = 0
		var failure: AudioCapture.Failure?
		var timer: Timer?

		init(choice: String?, seconds: Double) {
			capture.preferredInput = choice
			self.seconds = seconds
		}

		func start(done: @escaping @MainActor () -> Void) {
			let pcm = pcm
			let preview = preview
			capture.onPCM16k = { data, _ in
				pcm.withLock { $0.append(data) }
				preview.send(pcm: data)
			}
			preview.onTranscript = { [weak self] transcript in self?.previewWords.append(transcript.text) }
			preview.onError = { problem in Log.info(message: "mictest: preview failed: \(problem.title)") }
			preview.start(claudeToken: nil)
			capture.onFailure = { [weak self] failure in self?.failure = failure }
			do {
				try capture.start()
			} catch {
				Log.info(message: "mictest: \(error.localizedDescription)")
				Log.info(message: "mictest: done")
				done()
				return
			}
			let name = capture.inputName ?? "the default input"
			Log.info(message: "mictest: listening with \(name) for \(seconds) s")
			let startedAt = Date()
			timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] timer in
				MainActor.assumeIsolated {
					guard let self else { return timer.invalidate() }
					self.peakLevel = max(self.peakLevel, self.capture.level)
					guard Date().timeIntervalSince(startedAt) >= self.seconds || !self.capture.isRunning else { return }
					timer.invalidate()
					self.finish(name: name, done: done)
				}
			}
		}

		private func finish(name: String, done: @escaping @MainActor () -> Void) {
			let signal = capture.signal
			capture.stop()
			let partials = previewWords.count
			preview.onFinished = { [weak self] in
				let heard = self?.previewWords.last ?? ""
				Log.info(message: "mictest: preview heard \"\(heard)\" (\(partials) partial results)")
			}
			// The last block is handed on as the mic closes.
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
				let data = pcm.withLock { $0 }
				let stats = Self.stats(pcm: data)
				Log.info(
					message:
						"mictest: \(name) signal=\(signal) failure=\(failure.map { "\($0)" } ?? "none") audio=\(String(format: "%.2f", stats.seconds)) s peak=\(String(format: "%.1f", stats.peakDB)) dBFS rms=\(String(format: "%.1f", stats.rmsDB)) dBFS meter=\(String(format: "%.2f", peakLevel))"
				)
				preview.flush()
				Task { @MainActor in
					try? await Task.sleep(nanoseconds: 2_600_000_000)  // the preview's final result comes first
					if stats.seconds > 0.3 {
						do {
							let text = try await ParakeetEngine.shared.transcribe(
								samples: ParakeetSession.floats(from: data))
							Log.info(message: "mictest: heard \"\(text)\"")
						} catch {
							Log.info(message: "mictest: transcription failed: \(error.localizedDescription)")
						}
					}
					Log.info(message: "mictest: done")
					done()
				}
			}
		}

		/// Length, peak and RMS of 16 kHz s16le PCM.
		nonisolated static func stats(pcm: Data) -> (seconds: Double, peakDB: Double, rmsDB: Double) {
			let samples = pcm.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
			guard !samples.isEmpty else { return (0, -.infinity, -.infinity) }
			var peak = 0
			var sum = 0.0
			for sample in samples {
				peak = max(peak, abs(Int(sample)))
				sum += Double(sample) * Double(sample)
			}
			let rms = (sum / Double(samples.count)).squareRoot()
			return (
				Double(samples.count) / Constants.micSampleRate, 20 * log10(max(Double(peak), 1e-9) / 32768),
				20 * log10(max(rms, 1e-9) / 32768)
			)
		}
	}
}
