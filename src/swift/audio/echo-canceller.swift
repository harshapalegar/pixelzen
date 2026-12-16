@preconcurrency import CoreML
import FluidAudio
import Foundation
import os

/// Taking the Mac's own sound out of the mic (docs/zen/HEARING-THE-MAC.md). A video or a song playing through the
/// speakers reaches the mic along with you, and Parakeet wrote down the video's words instead of yours. The ducker's
/// tap records exactly what went to the speakers (`AudioDucker.speaker`); LocalVQE (a small neural echo canceller,
/// Apache-2.0, run by FluidAudio) takes that sound out of the mic and leaves your voice. On this Mac only.

/// LocalVQE v1.3, one 16 ms hop per call: loaded once, on the CPU (fp32; about 20 MB, downloaded once).
enum EchoModel {
	static let variant = LocalVqeVariant.v13
	static let chunk = LocalVqeChunk.realtime16ms

	nonisolated(unsafe) private(set) static var model: MLModel?
	private static let loading = OSAllocatedUnfairLock(initialState: false)

	static var isReady: Bool { model != nil }

	/// Downloads (the first time) and loads the model, in the background. Safe to call repeatedly.
	static func prepare() {
		guard model == nil,
			loading.withLock({ isLoading in
				defer { isLoading = true }
				return !isLoading
			})
		else { return }
		Task.detached(priority: .utility) {
			do {
				let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
				let name = ModelNames.LocalVQE.modelFile(variant: variant, chunk: chunk)
				let started = Date()
				let models = try await ModelHub.loadModels(
					.localVqe, modelNames: [name],
					directory: support.appendingPathComponent("FluidAudio/Models"), computeUnits: .cpuOnly,
					variant: ModelNames.LocalVQE.variantKey(variant: variant, chunk: chunk))
				guard let loaded = models[name] else { throw LocalVqeError.modelLoadingFailed("\(name) missing") }
				// Its first runs are slow (Core ML prepares it then): done here, not in the first listen.
				let warm = try EchoCanceller(model: loaded)
				let silence = [Float](repeating: 0, count: EchoCanceller.hop * 8)
				guard warm.process(mic: silence, reference: silence) != nil else {
					throw LocalVqeError.modelLoadingFailed("it doesn't run")
				}
				model = loaded
				Log.info(
					message: String(
						format: "echo: model ready in %.1f s (%.1f ms a hop)", Date().timeIntervalSince(started),
						warm.seconds / Double(max(warm.hops, 1)) * 1000))
			} catch {
				Log.info(message: "echo: model failed to load: \(error.localizedDescription)")
				loading.withLock { $0 = false }
			}
		}
	}
}

/// One stretch of listening's echo cancelling, hop by hop and in order, on one queue. Mic and reference go in at 16
/// kHz, the same number of samples, the same moments; the mic comes out without the reference's sound, one hop (16 ms)
/// later. Mirrors FluidAudio's `LocalVqeStream`, but synchronously, so it can sit in the audio path.
final class EchoCanceller {
	static let hop = LocalVqeManager.hopSize

	private let model: MLModel
	private let micInput: MLMultiArray
	private let refInput: MLMultiArray
	private let stateNames: [String]
	private let stateShapes: [String: [NSNumber]]
	private var states: [String: MLMultiArray] = [:]
	private var pendingMic: [Float] = []
	private var pendingRef: [Float] = []
	/// The first hop out covers the time before the first hop in.
	private var leadingToDrop = EchoCanceller.hop
	/// Hops run, and the time they took (for the log).
	private(set) var hops = 0
	private(set) var seconds = 0.0

	init(model: MLModel) throws {
		self.model = model
		let description = model.modelDescription
		guard let mic = description.inputDescriptionsByName["mic"]?.multiArrayConstraint,
			let ref = description.inputDescriptionsByName["ref"]?.multiArrayConstraint,
			mic.shape.map(\.intValue).reduce(1, *) == Self.hop, ref.shape == mic.shape
		else { throw LocalVqeError.modelLoadingFailed("not a one-hop LocalVQE model") }
		micInput = try MLMultiArray(shape: mic.shape, dataType: .float32)
		refInput = try MLMultiArray(shape: ref.shape, dataType: .float32)
		var names: [String] = []
		var shapes: [String: [NSNumber]] = [:]
		for (name, input) in description.inputDescriptionsByName where name.hasPrefix("in_") {
			guard let constraint = input.multiArrayConstraint else { continue }
			let state = String(name.dropFirst(3))
			guard description.outputDescriptionsByName["out_" + state] != nil else {
				throw LocalVqeError.modelLoadingFailed("state \(state) has no output")
			}
			names.append(state)
			shapes[state] = constraint.shape
		}
		guard !names.isEmpty else { throw LocalVqeError.modelLoadingFailed("no state tensors") }
		stateNames = names.sorted()
		stateShapes = shapes
		states = try Self.zeroStates(names: stateNames, shapes: stateShapes)
	}

	/// The mic without the reference's sound: as many samples as whole hops have completed (the rest waits for the
	/// next call). Nil if the model failed: the caller passes the mic on as it is from then on.
	func process(mic: [Float], reference: [Float]) -> [Float]? {
		precondition(mic.count == reference.count)
		pendingMic += mic
		pendingRef += reference
		var out: [Float] = []
		var offset = 0
		while pendingMic.count - offset >= Self.hop {
			guard
				let hop = run(
					mic: pendingMic[offset..<(offset + Self.hop)], ref: pendingRef[offset..<(offset + Self.hop)])
			else { return nil }
			out += hop
			offset += Self.hop
		}
		if offset > 0 {
			pendingMic.removeFirst(offset)
			pendingRef.removeFirst(offset)
		}
		if leadingToDrop > 0 {
			let drop = min(leadingToDrop, out.count)
			out.removeFirst(drop)
			leadingToDrop -= drop
		}
		return out
	}

	/// Back to the start of the audio, keeping what the model has learned: the same moments can run again, now with the
	/// speakers' sound lined up (`LiveEcho`'s warm-up). The first hop out after it is the old stretch's, and dropped.
	func rewind() {
		pendingMic = []
		pendingRef = []
		leadingToDrop = Self.hop
	}

	/// What's still held back (the last partial hop, and the hop the model lags by), with silence after it.
	func flush() -> [Float] {
		let held = pendingMic.count + (leadingToDrop > 0 ? 0 : Self.hop)
		let zeros = [Float](repeating: 0, count: Self.hop * 2 - pendingMic.count % Self.hop)
		let out = process(mic: zeros, reference: zeros) ?? []
		return Array(out.prefix(held))
	}

	private func run(mic: ArraySlice<Float>, ref: ArraySlice<Float>) -> [Float]? {
		let started = Date()
		micInput.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in _ = buffer.initialize(from: mic) }
		refInput.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in _ = buffer.initialize(from: ref) }
		var features: [String: Any] = ["mic": micInput, "ref": refInput]
		for name in stateNames { features["in_" + name] = states[name] }
		guard let provider = try? MLDictionaryFeatureProvider(dictionary: features),
			let output = try? model.prediction(from: provider, options: MLPredictionOptions())
		else { return nil }
		for name in stateNames {
			guard let next = output.featureValue(for: "out_" + name)?.multiArrayValue else { return nil }
			states[name] = next
		}
		guard let enhanced = output.featureValue(for: "enhanced")?.multiArrayValue else { return nil }
		var result = [Float](repeating: 0, count: Self.hop)
		enhanced.withUnsafeBufferPointer(ofType: Float.self) { buffer in
			for i in 0..<min(Self.hop, buffer.count) { result[i] = buffer[i] }
		}
		hops += 1
		seconds += Date().timeIntervalSince(started)
		return result
	}

	private static func zeroStates(names: [String], shapes: [String: [NSNumber]]) throws -> [String: MLMultiArray] {
		var fresh: [String: MLMultiArray] = [:]
		for name in names {
			guard let shape = shapes[name] else { continue }
			let array = try MLMultiArray(shape: shape, dataType: .float32)
			array.withUnsafeMutableBytes { pointer, _ in pointer.initializeMemory(as: UInt8.self, repeating: 0) }
			fresh[name] = array
		}
		return fresh
	}

	/// The model's state tensors and their shapes (for the log: the delay window it can line up).
	var stateSummary: String {
		stateNames.map { "\($0)\(stateShapes[$0]?.map(\.intValue) ?? [])" }.joined(separator: " ")
	}
}

/// Echo cancelling on the mic's way in, block by block, on one queue (the controller's audio queue). While Zen listens
/// and the ducker's tap records what goes to the speakers, each block of the mic comes out without the Mac's own sound,
/// a hop (16 ms) later; with the model not loaded, it comes out as it went in. Before 1.0.18 a video playing through
/// the speakers drowned out what you said: Parakeet wrote down the video's words.
///
/// The start of a listen needs care (live checks, 4 Dec). The tap's first frames come 0.1–0.3 s after the mic's, and
/// the model needs a moment to line the speakers' sound up with the mic's: a word of the video slipped through there,
/// was read as "Yeah.", and a hands-free listen ended before you had said anything. So the mic waits for the tap; with
/// something playing, what came before it (the Mac's sound, with nothing to take it out by) comes out silent, and the
/// first half second runs through the model twice, once to line up and again from there, so it comes out clean as well.
/// The tap records only while something plays: up a moment with nothing recorded, the Mac is quiet, and the mic goes on
/// as it is until something plays (a sound that starts mid-listen starts the model then).
final class LiveEcho {
	private let speaker: PlayedAudio
	private var canceller: EchoCanceller?
	/// The tap run the canceller is following: a new tap is a new signal (another output, another listen).
	private var run = 0
	/// The model failed once: the mic goes on as it is, for the rest of the launch.
	private var isBroken = false
	/// The mic while the tap comes up (at the start of a listen, or after the output changed).
	private var waiting = Data()
	/// The tap didn't come up in time in this listen: the mic goes on as it is until it does.
	private var isTapLate = false
	/// A stretch's first moments with something playing, run once already (to run again from there).
	private var warmup: (mic: [Float], reference: [Float])?
	/// For the log line at the end of a stretch: the energy in and out, and samples.
	private var inEnergy = 0.0
	private var outEnergy = 0.0
	private var refEnergy = 0.0
	private var samples = 0

	/// Wanted now (Zen is listening). Set on the queue that calls `process`.
	var isWanted = false
	/// Dev-only switch (the "echo" action), to hear the difference: the mic goes on as it is.
	var isTurnedOff = false

	init(speaker: PlayedAudio) { self.speaker = speaker }

	/// The block as Zen should hear it: a little later, and at the start of a listen several blocks at once. `endHost`:
	/// when its last sample was captured (host clock seconds; 0 if unknown, as for a file standing in for the mic:
	/// that's never cancelled).
	func process(_ pcm: Data, endHost: Double) -> Data {
		let count = pcm.count / 2
		let start = endHost - Double(count) / Constants.micSampleRate
		guard isWanted, !isBroken, !isTurnedOff, endHost > 0, count > 0, let model = EchoModel.model else {
			return stop() + pcm
		}
		// What the Mac played over this block has to be known. The tap records ahead of the mic (its frames are stamped
		// with when they play), and only while something plays: up for a moment, what it hasn't recorded didn't play.
		let isRecorded = start >= speaker.recordedFrom && speaker.recordedUntil >= start
		guard isRecorded || (speaker.isUp && start - speaker.begunAt > Self.quietSeconds) else {
			let ended = finish()  // the tap went away (the output changed): that stretch is over
			if isTapLate { return ended + pcm }
			waiting += pcm
			guard Double(waiting.count / 2) / Constants.micSampleRate > Self.tapWaitSeconds else { return ended }
			isTapLate = true
			Log.info(
				message: String(format: "echo: no tap after %.1f s; the mic goes on as it is", Self.tapWaitSeconds))
			defer { waiting = Data() }
			return ended + waiting
		}
		let reference = speaker.samples16k(startHost: start, count: count)
		let isPlaying = Self.level(reference) > Self.playingLevel
		var out = released(isPlaying: isPlaying)
		// Another tap (the output changed): the canceller starts over on the new signal.
		if canceller != nil, speaker.run != run { out += finish() }
		// Nothing has played yet: the mic goes on as it is (the model would only add its delay). Once something has,
		// the model runs to the end of the listen, through pauses (it also takes out the room's echo of the last sound).
		if canceller == nil, !isPlaying { return out + pcm }
		if canceller == nil {
			guard let fresh = try? EchoCanceller(model: model) else {
				isBroken = true
				Log.info(message: "echo: the model can't run here; the mic goes on as it is")
				return out + pcm
			}
			canceller = fresh
			run = speaker.run
			warmup = ([], [])
		}
		return out + cancel(ParakeetSession.floats(from: pcm), reference: reference)
	}

	/// The listen is over (or cancelling isn't wanted): everything still held, the mic that waited for a tap as it was.
	/// Call before the listen's audio is read, so none of it is left behind.
	@discardableResult func stop() -> Data {
		let held = waiting
		waiting = Data()
		isTapLate = false
		return held + finish()
	}

	/// The mic from before the tap, now that it's up: silent if something plays (the Mac's sound, with nothing to take
	/// it out by), else as it went in. Nothing when none waited.
	private func released(isPlaying: Bool) -> Data {
		guard !waiting.isEmpty else { return Data() }
		let seconds = Double(waiting.count / 2) / Constants.micSampleRate
		var out = waiting
		if isPlaying {
			var quiet = [Float](repeating: 0, count: waiting.count / 2)
			addHiss(&quiet)
			out = Self.pcm(quiet)
		}
		waiting = Data()
		Log.info(
			message: String(
				format: "echo: the mic waited %.2f s for the tap; that went on %@", seconds,
				isPlaying ? "silent (something was playing)" : "as it was (nothing playing)"))
		return out
	}

	/// Ends the canceller's stretch: what it still holds back, and its log line; nothing when none runs.
	private func finish() -> Data {
		guard let canceller else { return Data() }
		var head: [Float] = []
		if let warm = warmup {
			// Over before the warm-up was: what it had runs again now.
			warmup = nil
			canceller.rewind()
			head = canceller.process(mic: warm.mic, reference: warm.reference) ?? warm.mic
			addHiss(&head)
			account(mic: warm.mic, reference: warm.reference, out: head)
		}
		self.canceller = nil
		var tail = canceller.flush()
		addHiss(&tail)
		outEnergy += tail.reduce(0) { $0 + Double($1) * Double($1) }
		if samples >= Int(Constants.micSampleRate) / 2 {
			let decibels = { (energy: Double) in 10 * log10(energy / Double(max(self.samples, 1)) + 1e-12) }
			Log.info(
				message: String(
					format:
						"echo: %.1f s with the Mac's sound taken out (mic %.0f dB → %.0f dB, speakers %.0f dB, %.1f ms a hop)",
					Double(samples) / Constants.micSampleRate, decibels(inEnergy), decibels(outEnergy),
					decibels(refEnergy), canceller.seconds / Double(max(canceller.hops, 1)) * 1000))
		}
		inEnergy = 0
		outEnergy = 0
		refEnergy = 0
		samples = 0
		return Self.pcm(head + tail)
	}

	private func cancel(_ mic: [Float], reference: [Float]) -> Data {
		guard let canceller else { return Self.pcm(mic) }
		var out: [Float]
		if var warm = warmup {
			// Warming up: the model learns the way from the speakers to the mic on these, and they come out once it
			// has, run again from there.
			guard canceller.process(mic: mic, reference: reference) != nil else { return failed(mic) }
			warm.mic += mic
			warm.reference += reference
			guard Double(warm.mic.count) >= Self.warmupSeconds * Constants.micSampleRate else {
				warmup = warm
				return Data()
			}
			warmup = nil
			canceller.rewind()
			guard let again = canceller.process(mic: warm.mic, reference: warm.reference) else {
				return failed(warm.mic)
			}
			out = again
			addHiss(&out)
			account(mic: warm.mic, reference: warm.reference, out: out)
		} else {
			guard let cleaned = canceller.process(mic: mic, reference: reference) else { return failed(mic) }
			out = cleaned
			addHiss(&out)
			account(mic: mic, reference: reference, out: out)
		}
		// A Mac too slow to keep up (it fell behind the mic) passes the mic on as it is from here.
		if canceller.hops >= 60, canceller.seconds / Double(canceller.hops) > Self.slowHopSeconds {
			Log.info(
				message: String(
					format: "echo: too slow here (%.1f ms a 16 ms hop); the mic goes on as it is",
					canceller.seconds / Double(canceller.hops) * 1000))
			isBroken = true
			return Self.pcm(out) + stop()
		}
		return Self.pcm(out)
	}

	/// The model stopped working: what it was given goes on as it is, and so does the mic from now on.
	private func failed(_ mic: [Float]) -> Data {
		canceller = nil
		warmup = nil
		isBroken = true
		Log.info(message: "echo: the model stopped working; the mic goes on as it is")
		return Self.pcm(mic)
	}

	/// Adds to the stretch's log line.
	private func account(mic: [Float], reference: [Float], out: [Float]) {
		inEnergy += mic.reduce(0) { $0 + Double($1) * Double($1) }
		refEnergy += reference.reduce(0) { $0 + Double($1) * Double($1) }
		outEnergy += out.reduce(0) { $0 + Double($1) * Double($1) }
		samples += mic.count
	}

	/// The level of `samples` in dBFS (RMS).
	static func level(_ samples: [Float]) -> Double {
		10 * log10(samples.reduce(0) { $0 + Double($1) * Double($1) } / Double(max(samples.count, 1)) + 1e-12)
	}

	/// A faint hiss under what comes out, as quiet as a mic's own (-66 dBFS). Where only the Mac's sound was, the
	/// canceller leaves near-perfect silence, and Parakeet then dropped the words of a whole read (live check, 4 Dec).
	private func addHiss(_ samples: inout [Float]) {
		let amplitude: Float = 0.00087  // uniform in ±a: RMS a/√3, 0.0005
		for index in samples.indices {
			hissState ^= hissState << 13
			hissState ^= hissState >> 17
			hissState ^= hissState << 5
			samples[index] += (Float(hissState) / Float(UInt32.max) * 2 - 1) * amplitude
		}
	}
	private var hissState: UInt32 = 0x9E37_79B9

	/// How much of a stretch with something playing runs twice: the model lines the speakers' sound up with the mic's in
	/// 0.1–0.5 s (measured), and up to 1.2 s from a cold start on a recording.
	static let warmupSeconds = 0.5
	/// How long the mic waits for the tap (it's up in 0.2–0.3 s) before going on as it is.
	static let tapWaitSeconds = 0.8
	/// A tap up this long that hasn't recorded a moment: nothing played then (with something playing, its first frames
	/// come in tens of milliseconds).
	static let quietSeconds = 0.25
	/// Speakers' sound louder than this (dBFS) is something playing.
	static let playingLevel = -60.0
	/// More than this per hop and the canceller can't keep up for long.
	static let slowHopSeconds = 0.012

	/// 16-bit little-endian PCM, as the mic's blocks are.
	static func pcm(_ samples: [Float]) -> Data {
		var data = Data(count: samples.count * 2)
		data.withUnsafeMutableBytes { raw in
			let out = raw.bindMemory(to: Int16.self)
			for (index, sample) in samples.enumerated() {
				out[index] = Int16(max(-1, min(1, sample)) * 32767).littleEndian
			}
		}
		return data
	}
}
