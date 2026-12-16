#if ZEN_DEV_HOOKS
	import AVFoundation
	import Foundation

	/// Dev-only (defaults ZenDevHooks; actions "echoRecord" and "echoLab"): measuring echo cancelling on this Mac's real
	/// speakers and mic (docs/zen/HEARING-THE-MAC.md). `echoRecord` opens the mic and a tap for a while, as a listen
	/// does, and saves what the mic heard and what the tap sent to the speakers, lined up by the host clock, with the
	/// delay between them and what Parakeet reads in each. `echoLab` replays such a recording offline with a voice
	/// mixed in, with and without echo cancelling, and logs what Parakeet reads each way.
	@MainActor enum EchoLab {
		private static var recording: Recording?
		private static var nearPlayer: AVAudioPlayer?

		/// A voice standing in for yours: played by Zen itself, so it reaches the mic through the air but isn't in what
		/// the tap records (as you aren't).
		struct Near {
			let file: URL
			/// Seconds into the recording.
			let at: Double
			let volume: Float
		}

		/// Records `seconds` (at most 25) into `directory`: mic.wav (16 kHz, the mic as it came), ref.wav (what went to the
		/// speakers at the same moments), and clean.wav when the echo model is ready. `level`: other apps' level during it
		/// (1: as they are; the tap only follows).
		static func record(
			directory: URL, seconds: Double, level: Float, ducker: AudioDucker, mic: String?, near: Near?
		) {
			guard recording == nil else { return Log.info(message: "echo test: already recording") }
			EchoModel.prepare()
			let run = Recording(directory: directory, seconds: min(seconds, 25), ducker: ducker)
			recording = run
			ducker.holdForTest(level: level, seconds: run.seconds + 1)
			run.start(mic: mic) { recording = nil }
			if let near { play(near) }
		}

		/// Plays `near` through Zen's own output, `near.at` seconds from now.
		static func play(_ near: Near) {
			do {
				let player = try AVAudioPlayer(contentsOf: near.file)
				player.volume = near.volume
				player.prepareToPlay()
				nearPlayer = player
				DispatchQueue.main.asyncAfter(deadline: .now() + near.at) {
					player.play()
					Log.info(
						message: String(
							format: "echo test: your stand-in speaks from %.1f s for %.1f s", near.at, player.duration))
				}
			} catch {
				Log.info(message: "echo test: can't play \(near.file.lastPathComponent): \(error.localizedDescription)")
			}
		}

		private final class Recording: @unchecked Sendable {
			let directory: URL
			let seconds: Double
			let speaker: PlayedAudio
			let capture = AudioCapture()
			/// Capture queue only.
			private var mic: [Float] = []
			private var ref: [Float] = []
			/// Mic blocks waiting for the tap to have recorded their time: (start host seconds, samples).
			private var waiting: [(start: Double, count: Int)] = []
			private var lastEnd: Double?
			private var gaps: [Double] = []

			init(directory: URL, seconds: Double, ducker: AudioDucker) {
				self.directory = directory
				self.seconds = seconds
				speaker = ducker.speaker
			}

			@MainActor func start(mic choice: String?, done: @escaping @MainActor () -> Void) {
				capture.preferredInput = choice
				capture.onPCM16k = { [weak self] data, end in self?.received(data, end: end) }
				do { try capture.start() } catch {
					Log.info(message: "echo test: no mic: \(error.localizedDescription)")
					return done()
				}
				Log.info(message: "echo test: recording \(Int(seconds)) s into \(directory.path)")
				DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
					capture.stop()
					// What the tap recorded for the last blocks comes in a moment after the mic's.
					DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [self] in
						Task.detached(priority: .userInitiated) {
							await self.finish()
							await MainActor.run { done() }
						}
					}
				}
			}

			private func received(_ data: Data, end: Double) {
				let samples = ParakeetSession.floats(from: data)
				let start = end - Double(samples.count) / Constants.micSampleRate
				if let lastEnd { gaps.append((start - lastEnd) * 1000) }
				lastEnd = end
				mic += samples
				waiting.append((start, samples.count))
				readReference(before: HostClock.now() - 0.3)
			}

			/// The reference for the mic blocks whose time the tap has recorded by now.
			private func readReference(before limit: Double) {
				while let block = waiting.first, block.start + Double(block.count) / Constants.micSampleRate < limit {
					waiting.removeFirst()
					ref += speaker.samples16k(startHost: block.start, count: block.count)
				}
			}

			private func finish() async {
				readReference(before: .infinity)
				let mic = self.mic
				let ref = self.ref
				try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
				try? EchoLab.wav(mic).write(to: directory.appendingPathComponent("mic.wav"))
				try? EchoLab.wav(ref).write(to: directory.appendingPathComponent("ref.wav"))
				let jitter = gaps.isEmpty ? 0 : gaps.map(abs).max() ?? 0
				let (lag, r) = EchoLab.delay(mic: mic, ref: ref)
				Log.info(
					message: String(
						format:
							"echo test: %.1f s · mic %.0f dB · ref %.0f dB · echo %.0f ms after the tap's stamp (r %.2f) · block gaps up to %.2f ms",
						Double(mic.count) / 16_000, EchoLab.rmsDB(mic), EchoLab.rmsDB(ref), lag * 1000, r, jitter))
				var clean: [Float]?
				if let model = EchoModel.model, let canceller = try? EchoCanceller(model: model) {
					Log.info(message: "echo test: states \(canceller.stateSummary)")
					var out = canceller.process(mic: mic, reference: ref) ?? []
					out += canceller.flush()
					clean = out
					try? EchoLab.wav(out).write(to: directory.appendingPathComponent("clean.wav"))
					Log.info(
						message: String(
							format: "echo test: cancelled %.0f dB → %.0f dB (%.1f ms a hop)", EchoLab.rmsDB(mic),
							EchoLab.rmsDB(out), canceller.seconds / Double(max(canceller.hops, 1)) * 1000))
				} else {
					Log.info(message: "echo test: echo model not ready")
				}
				let heardMic = await EchoLab.read(mic)
				Log.info(message: "echo test: mic reads \"\(heardMic)\"")
				if let clean {
					let heardClean = await EchoLab.read(clean)
					Log.info(message: "echo test: cancelled reads \"\(heardClean)\"")
				}
				let heardRef = await EchoLab.read(ref)
				Log.info(message: "echo test: the speakers played \"\(heardRef)\"")
				Log.info(message: "echo test: done")
			}
		}

		/// Offline: `directory`'s mic.wav with `near` (any audio file, your voice) mixed in at `gain` from `offset`
		/// seconds, through echo cancelling with ref.wav, then without the reference, and as it is. Logs each read.
		static func lab(directory: URL, near: URL?, gain: Float, offset: Double, shiftsMs: [Double]) {
			EchoModel.prepare()
			Task.detached(priority: .userInitiated) {
				do {
					var mic = ParakeetSession.floats(
						from: try PCM.mono16k(file: directory.appendingPathComponent("mic.wav")))
					let ref = ParakeetSession.floats(
						from: try PCM.mono16k(file: directory.appendingPathComponent("ref.wav")))
					let count = min(mic.count, ref.count)
					mic = Array(mic.prefix(count))
					let reference = Array(ref.prefix(count))
					if let near {
						let voice = ParakeetSession.floats(from: try PCM.mono16k(file: near))
						let start = Int(offset * 16_000)
						for (i, sample) in voice.enumerated() where start + i < count {
							mic[start + i] += sample * gain
						}
						Log.info(
							message: String(
								format: "echo lab: voice %.0f dB over the Mac's %.0f dB",
								EchoLab.rmsDB(voice.map { $0 * gain }),
								EchoLab.rmsDB(Array(mic.prefix(count)))))
					}
					for _ in 0..<100 where EchoModel.model == nil { try await Task.sleep(nanoseconds: 100_000_000) }
					guard let model = EchoModel.model else { return Log.info(message: "echo lab: no echo model") }
					Log.info(message: "echo lab: as it is reads \"\(await EchoLab.read(mic))\"")
					for shift in shiftsMs {
						// The reference moved by `shift` ms (positive: later), to see how much timing matters.
						let samples = Int(shift * 16)
						var moved = [Float](repeating: 0, count: count)
						for i in 0..<count where i - samples >= 0 && i - samples < count {
							moved[i] = reference[i - samples]
						}
						let canceller = try EchoCanceller(model: model)
						var out = canceller.process(mic: mic, reference: moved) ?? []
						out += canceller.flush()
						try? EchoLab.wav(out).write(to: directory.appendingPathComponent("lab-\(Int(shift)).wav"))
						Log.info(
							message: String(
								format: "echo lab: shift %+.0f ms: %.0f dB, reads \"%@\"", shift, EchoLab.rmsDB(out),
								await EchoLab.read(out)))
					}
					let canceller = try EchoCanceller(model: model)
					var out = canceller.process(mic: mic, reference: [Float](repeating: 0, count: count)) ?? []
					out += canceller.flush()
					Log.info(message: "echo lab: no reference reads \"\(await EchoLab.read(out))\"")
					Log.info(message: "echo lab: done")
				} catch {
					Log.info(message: "echo lab: \(error.localizedDescription)")
				}
			}
		}

		// MARK: Helpers

		nonisolated static func read(_ samples: [Float]) async -> String {
			(try? await ParakeetEngine.shared.transcribe(samples: samples)) ?? "(no read)"
		}

		nonisolated static func wav(_ samples: [Float]) -> Data {
			var pcm = Data(capacity: samples.count * 2)
			for sample in samples {
				let value = Int16(max(-1, min(1, sample)) * 32767)
				withUnsafeBytes(of: value.littleEndian) { pcm.append(contentsOf: $0) }
			}
			return PCM.wavFile(pcm16kMono: pcm)
		}

		nonisolated static func rmsDB(_ samples: [Float]) -> Double {
			guard !samples.isEmpty else { return -200 }
			let mean = samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(samples.count)
			return 10 * log10(mean + 1e-12)
		}

		/// How much later the reference's sound reaches the mic (0–400 ms), from their 2 ms loudness envelopes' best match,
		/// then refined sample by sample around it.
		nonisolated static func delay(mic: [Float], ref: [Float]) -> (seconds: Double, r: Double) {
			let count = min(mic.count, ref.count)
			guard count > 16_000 else { return (0, 0) }
			// Raw samples, brute force over 0–400 ms in 1-sample steps on a decimated copy, then fine.
			func corr(_ lag: Int, step: Int) -> Double {
				var ab = 0.0
				var aa = 0.0
				var bb = 0.0
				var i = lag
				while i < count {
					let a = Double(mic[i])
					let b = Double(ref[i - lag])
					ab += a * b
					aa += a * a
					bb += b * b
					i += step
				}
				return aa > 0 && bb > 0 ? ab / (aa * bb).squareRoot() : 0
			}
			var best = (lag: 0, r: -1.0)
			for lag in stride(from: 0, through: 6_400, by: 4) {
				let r = corr(lag, step: 3)
				if r > best.r { best = (lag, r) }
			}
			for lag in max(0, best.lag - 4)...(best.lag + 4) {
				let r = corr(lag, step: 1)
				if r > best.r { best = (lag, r) }
			}
			return (Double(best.lag) / 16_000, best.r)
		}
	}
#endif
