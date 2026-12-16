import Darwin
import Foundation
import os

/// The host clock (`mach_absolute_time`) in seconds: what Core Audio stamps buffers with.
enum HostClock {
	private static let secondsPerTick: Double = {
		var info = mach_timebase_info_data_t()
		mach_timebase_info(&info)
		return Double(info.numer) / Double(info.denom) / 1_000_000_000
	}()

	static func seconds(ticks: UInt64) -> Double { Double(ticks) * secondsPerTick }

	static func ticks(seconds: Double) -> UInt64 { UInt64(max(seconds, 0) / secondsPerTick) }

	static func now() -> Double { seconds(ticks: mach_absolute_time()) }

	/// `date` on the host clock.
	static func seconds(at date: Date) -> Double { now() - Date().timeIntervalSince(date) }
}

/// What other apps played lately (never Zen's own voice), as the tap that lowers them hears it (`AudioDucker`): the last
/// 30 seconds or so, in memory only, for as long as the tap runs. Zen holds what the mic heard against it, so a song or a
/// video on the Mac isn't taken for you (docs/zen/HEARING-THE-MAC.md).
///
/// The audio thread writes; anything reads. Reads skip what is being written and can, rarely, catch a few samples
/// mid-write: harmless for what they're for.
final class PlayedAudio: @unchecked Sendable {
	/// Room for 30 s at 48 kHz (less at higher rates).
	static let capacity = 30 * 48_000
	/// Kept clear of the frame being written when reading the oldest audio.
	private static let margin = 4_800

	/// Frames kept (`capacity` by default).
	let capacity: Int
	private let samples: UnsafeMutablePointer<Float>
	/// Frames written since the rate last changed.
	private var written = 0
	/// Where the current tap's frames begin. What an earlier tap kept doesn't run on into this one's time (there's a gap
	/// between taps: each listen has its own), so it isn't read as if it had played just before this one began.
	private var runStart = 0
	private var sampleRate: Double = 48_000
	/// When the last frame written played, on the host clock (seconds).
	private var endTime: Double = 0
	/// When frame 0 would have played had the current tap run from it: frame `f` plays at `zeroTime + f / rate`. One
	/// value, so a reader never pairs a frame count with the time of another block (`samples16k`).
	private var zeroTime: Double = 0

	/// `seconds`: how much to keep, at 48 kHz.
	init(seconds: Int = 30) {
		capacity = max(seconds, 1) * 48_000
		samples = .allocate(capacity: capacity)
		samples.initialize(repeating: 0, count: capacity)
	}

	deinit { samples.deallocate() }

	/// Counts taps: each begins a new signal (`LiveEcho` starts over on one).
	private(set) var run = 0

	/// When the current tap began (host clock seconds), and whether it's still up. A tap records only while something
	/// plays: one that's up and has recorded nothing for a moment means the Mac is quiet.
	private(set) var begunAt: Double = 0
	private(set) var isUp = false

	/// A tap starts at `sampleRate`. Audio at another rate is dropped, as it couldn't be read alongside.
	func begin(sampleRate: Double) {
		_ = HostClock.now()  // its clock rate is looked up here, not on the audio thread
		guard sampleRate > 0 else { return }
		if sampleRate != self.sampleRate { written = 0 }
		self.sampleRate = sampleRate
		runStart = written
		run += 1
		begunAt = HostClock.now()
		isUp = true
	}

	/// The tap was taken down.
	func end() { isUp = false }

	/// On the audio thread: no locks, no allocation. Left and right are mixed to mono. `hostTime`: when the first frame
	/// played (nil: now).
	func write(
		left: UnsafePointer<Float>, leftStride: Int, right: UnsafePointer<Float>, rightStride: Int, frames: Int,
		hostTime: UInt64?, gains: UnsafePointer<Float>? = nil
	) {
		guard frames > 0 else { return }
		var index = written % capacity
		for frame in 0..<frames {
			let sample = (left[frame * leftStride] + right[frame * rightStride]) * 0.5
			samples[index] = gains.map { sample * $0[frame] } ?? sample
			index += 1
			if index == capacity { index = 0 }
		}
		let start = hostTime.map { HostClock.seconds(ticks: $0) } ?? HostClock.now()
		zeroTime = start - Double(written) / sampleRate
		endTime = start + Double(frames) / sampleRate
		written += frames
	}

	/// What was played from `from` to `to`, as 16 kHz mono with silence where nothing was recorded (before the tap
	/// began, after it ended), so it lines up with the mic's audio over the same time. Nil when nothing was recorded
	/// in that time at all.
	func audio(from: Date, to: Date) -> [Float]? {
		let written = self.written
		let runStart = self.runStart
		let endTime = self.endTime
		let rate = sampleRate
		guard written > runStart, to > from else { return nil }
		let wanted = Int((to.timeIntervalSince(from) * rate).rounded())
		// Frame numbers (since the rate last changed) of `from` and `to`.
		let first = written - Int(((endTime - HostClock.seconds(at: from)) * rate).rounded())
		let available = max(written - capacity + Self.margin, runStart, 0)..<written
		let start = max(first, available.lowerBound)
		let end = min(first + wanted, available.upperBound)
		guard end - start > Int(rate * 0.05) else { return nil }
		var native = [Float](repeating: 0, count: wanted)
		for frame in start..<end { native[frame - first] = samples[frame % capacity] }
		return Self.resampled(native, from: rate)
	}

	/// What played over `count` samples at 16 kHz from `startHost` (host clock seconds) on, read at exactly those
	/// times, so it lines up sample by sample with mic audio stamped on the same clock (echo cancelling). Silence where
	/// nothing was recorded. Each call stands alone, so reading block after block gives one smooth signal.
	func samples16k(startHost: Double, count: Int) -> [Float] {
		var out = [Float](repeating: 0, count: max(count, 0))
		let written = self.written
		let runStart = self.runStart
		let rate = sampleRate
		let zeroTime = self.zeroTime
		guard count > 0, written > runStart, rate >= 8_000 else { return out }
		let available = max(written - capacity + Self.margin, runStart, 0)
		let kernel = Resampling.kernel(rate: rate)
		let step = rate / Constants.micSampleRate
		// Sample k is at native frame position (startHost - zeroTime) * rate + k * step.
		let origin = (startHost - zeroTime) * rate
		kernel.taps.withUnsafeBufferPointer { taps in
			for k in 0..<count {
				let position = origin + Double(k) * step
				let center = Int(position.rounded(.down))
				let first = center - kernel.half + 1
				guard first + 2 * kernel.half > available, first < written else { continue }
				let phase = min(Int((position - Double(center)) * Double(Resampling.phases)), Resampling.phases - 1)
				let row = phase * 2 * kernel.half
				var sum: Float = 0
				for tap in 0..<(2 * kernel.half) {
					let frame = first + tap
					guard frame >= available, frame < written else { continue }
					sum += samples[frame % capacity] * taps[row + tap]
				}
				out[k] = sum
			}
		}
		return out
	}

	/// The same time at 16 kHz, exactly as many samples as that time holds.
	private static func resampled(_ samples: [Float], from rate: Double) -> [Float] {
		guard rate != Constants.micSampleRate else { return samples }
		let count = Int((Double(samples.count) * Constants.micSampleRate / rate).rounded())
		guard let resampler = PCMResampler(sampleRate: rate) else { return [Float](repeating: 0, count: count) }
		let peak = samples.reduce(0) { max($0, abs($1)) }
		// 16-bit on the way through: louder than full scale would clip.
		let scale: Float = peak > 1 ? 1 / peak : 1
		var out = ParakeetSession.floats(from: resampler.convert(scale == 1 ? samples : samples.map { $0 * scale }))
		if out.count > count { out.removeLast(out.count - count) }
		if out.count < count { out += [Float](repeating: 0, count: count - out.count) }
		return out
	}

	/// Whether the tap recorded anything after `date` (it was up then).
	func hasRecorded(since date: Date) -> Bool { written > 0 && endTime > HostClock.seconds(at: date) }

	/// Until when (host clock seconds) the tap has recorded: a reader wanting the sound up to a moment waits for this.
	var recordedUntil: Double { written > runStart ? endTime : 0 }

	/// From when (host clock seconds) the current tap has recorded: the mic's sound before it has nothing to be taken out
	/// by. The tap's first frames are stamped with when they will play, a little after it began.
	var recordedFrom: Double { written > runStart ? zeroTime + Double(runStart) / sampleRate : .infinity }
}

/// Reading a recording at another rate's sample times: a windowed-sinc low-pass that both interpolates between frames
/// and keeps out what 16 kHz can't hold (above 7.2 kHz).
enum Resampling {
	/// Positions between two frames the kernel is worked out for.
	static let phases = 64

	struct Kernel {
		/// Taps each side of the position.
		let half: Int
		/// `phases` rows of `2 * half` taps; row p is for a position p / phases of a frame past the frame before it.
		let taps: [Float]
	}

	private static let cache = OSAllocatedUnfairLock(initialState: [Double: Kernel]())

	/// The kernel for reading audio recorded at `rate` at 16 kHz (made once per rate).
	static func kernel(rate: Double) -> Kernel {
		if let kernel = cache.withLock({ $0[rate] }) { return kernel }
		// Cutoff as a share of the recording's own Nyquist; 8 zero crossings of the sinc each side.
		let cutoff = min(1, 7_200 / (rate / 2))
		let half = max(Int((8 / cutoff).rounded(.up)), 2)
		var taps = [Float](repeating: 0, count: phases * 2 * half)
		for phase in 0..<phases {
			let fraction = Double(phase) / Double(phases)
			var sum = 0.0
			var row = [Double](repeating: 0, count: 2 * half)
			for tap in 0..<(2 * half) {
				// Distance (frames) from the position to frame `first + tap`, where first = center - half + 1.
				let x = fraction + Double(half - 1 - tap)
				let u = cutoff * x
				let sinc = abs(u) < 1e-9 ? 1 : sin(Double.pi * u) / (Double.pi * u)
				let window = abs(x) >= Double(half) ? 0 : 0.5 + 0.5 * cos(Double.pi * x / Double(half))
				row[tap] = cutoff * sinc * window
				sum += row[tap]
			}
			// Unity gain at 0 Hz for every phase.
			for tap in 0..<(2 * half) { taps[phase * 2 * half + tap] = Float(sum > 0 ? row[tap] / sum : 0) }
		}
		let kernel = Kernel(half: half, taps: taps)
		cache.withLock { $0[rate] = kernel }
		return kernel
	}
}

/// Telling the Mac's own sound from you: what the mic heard, held against what other apps played over the same seconds
/// (`PlayedAudio`). Two ways, as either can miss: the words (Parakeet reads both), and the sound itself (whether the
/// mic's loudness rises and falls with the played sound's, a moment later).
enum ComputerSound {
	/// Played sound quieter than this (peak, dBFS) can't be what the mic heard as speech.
	static let quietPeakDB: Float = -45
	/// This share of a sentence's words, in order, being words that were playing makes it the Mac's.
	static let wordShare = 0.6
	/// The played sound reaches the mic up to this much later (the output's latency, the room).
	static let maxLagSeconds = 0.5

	/// What `check` found.
	struct Check: Equatable {
		/// What the mic heard, without the Mac's sound ("" if that's all it was).
		var text: String
		/// What came off and why, for the log; nil when nothing did.
		var note: String?
	}

	/// What the mic heard (`heard`, read from `mic`: 16 kHz ending at `end`), without what was other apps' sound. First
	/// the sound (cheap): a mic that only followed the Mac's sound heard nothing of yours. Then the words: sentences that
	/// were playing come off. `stripsShort`: one- and two-word sentences come off on their own too (a short clip while
	/// Zen speaks; over a whole listen, short words come up in any song). Unchanged when nothing audible played.
	static func check(
		heard: String, mic: [Float], end: Date, played: PlayedAudio, stripsShort: Bool = false,
		transcribe: ([Float]) async -> String
	) async -> Check {
		let text = heard.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !text.isEmpty, mic.count >= Int(Constants.micSampleRate * 0.2) else { return Check(text: heard) }
		let from = end.addingTimeInterval(-Double(mic.count) / Constants.micSampleRate - maxLagSeconds)
		guard let sound = played.audio(from: from, to: end), isAudible(sound) else { return Check(text: heard) }
		if let follow = follow(mic: mic, played: sound), follow.isOnlyTheMac {
			let note = String(
				format: "only the Mac's sound (follows it %.2f, %.0f ms later; %.1f s of %.1f s not explained)",
				follow.correlation, follow.lagSeconds * 1000, follow.unexplainedSeconds, follow.loudSeconds)
			return Check(text: "", note: note)
		}
		let words = await transcribe(sound)
		let (kept, removed) = strip(heard: text, played: words, stripsShort: stripsShort)
		guard !removed.isEmpty else { return Check(text: heard) }
		let list = removed.map { "\"\($0)\"" }.joined(separator: ", ")
		return Check(text: kept, note: "the Mac's sound: \(list) (it played \"\(words.prefix(80))\")")
	}

	static func peakDB(_ samples: [Float]) -> Float {
		let peak = samples.reduce(0) { max($0, abs($1)) }
		return peak > 0 ? 20 * log10(peak) : -200
	}

	/// Whether anything audible played in `samples`.
	static func isAudible(_ samples: [Float]) -> Bool { peakDB(samples) > quietPeakDB }

	// MARK: Words

	/// What the mic heard without the sentences that were the Mac's own sound. `played`: Parakeet's words for what other
	/// apps played over the same time. A sentence of one or two words ("Moving, shaking", "Okay") is taken off only
	/// when a longer one was too (or `stripsShort`), as short words come up in any song: alone, it's left for the sound
	/// to decide (`follow`). Empty: everything was the Mac's.
	static func strip(heard: String, played: String, stripsShort: Bool = false) -> (kept: String, removed: [String]) {
		let playedWords = BargeIn.words(played)
		guard !playedWords.isEmpty else { return (heard, []) }
		var sentences: [String] = []
		heard.enumerateSubstrings(in: heard.startIndex..., options: .bySentences) { sentence, _, _, _ in
			if let s = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { sentences.append(s) }
		}
		guard !sentences.isEmpty else { return (heard, []) }
		let isTheMacs = sentences.map { isPlayed($0, playedWords: playedWords) }
		let hasLongPlayed =
			stripsShort || sentences.indices.contains { isTheMacs[$0] && BargeIn.words(sentences[$0]).count >= 3 }
		var kept: [String] = []
		var removed: [String] = []
		for (index, sentence) in sentences.enumerated() {
			let isShort = BargeIn.words(sentence).count < 3
			if isTheMacs[index], !isShort || hasLongPlayed {
				removed.append(sentence)
			} else {
				kept.append(sentence)
			}
		}
		return (removed.isEmpty ? heard : kept.joined(separator: " "), removed)
	}

	/// Whether `sentence` is mostly words that were playing, in the same order (a word or two off at the edges, as the
	/// mic's version comes out a little different).
	static func isPlayed(_ sentence: String, playedWords: [String]) -> Bool {
		let heard = BargeIn.words(sentence)
		guard !heard.isEmpty, !playedWords.isEmpty else { return false }
		let matched = BargeIn.matchedWords(heard, in: playedWords)
		guard !matched.isEmpty else { return false }
		var counted = heard.indices[...]
		if counted.count >= 3, let first = counted.first, !matched.contains(first) { counted = counted.dropFirst() }
		if counted.count >= 3, let last = counted.last, !matched.contains(last) { counted = counted.dropLast() }
		return Double(matched.count) >= Double(counted.count) * wordShare
	}

	// MARK: Sound

	/// How the mic's sound relates to the played sound.
	struct Follow: Equatable {
		/// Seconds of loud mic sound that the played sound doesn't explain: someone talking.
		var unexplainedSeconds: Double
		/// Seconds of loud mic sound in all.
		var loudSeconds: Double
		/// How closely the mic's loudness follows the played sound's overall (-1...1), at the best delay.
		var correlation: Double
		/// That delay.
		var lagSeconds: Double

		/// The mic heard the Mac and nobody else: hardly anything loud that the played sound doesn't explain.
		var isOnlyTheMac: Bool { loudSeconds >= 0.3 && unexplainedSeconds < 0.4 && correlation >= 0.5 }
	}

	private static let frame = 320  // 20 ms at 16 kHz
	private static let window = 30  // frames: 0.6 s
	private static let hop = 5
	/// A stretch whose loudness follows the played sound at least this closely is the played sound.
	static let followCorrelation = 0.6

	/// Compares the mic's sound (16 kHz, ending now) with the played sound over the same time plus `maxLagSeconds`
	/// before it (`played.count == mic.count + maxLagSeconds` at 16 kHz). Nil when there's too little to tell: the played
	/// sound was silent, or the mic heard nothing loud.
	static func follow(mic: [Float], played: [Float]) -> Follow? {
		let lagFrames = Int(maxLagSeconds * Constants.micSampleRate) / frame
		let micEnergy = energies(mic)
		let playedEnergy = energies(played)
		let count = micEnergy.count
		guard count >= 10, playedEnergy.count >= count + lagFrames, isAudible(played) else { return nil }
		// Quiet room vs loud: well above the mic's own floor.
		let floor = micEnergy.sorted()[count / 10]
		let isLoud = micEnergy.map { $0 > floor + 10 && $0 > -60 }
		let loud = isLoud.filter { $0 }.count
		guard loud >= 10 else { return nil }
		// The played sound reaches the mic a moment later: the delay that lines them up best.
		func aligned(lag: Int) -> ArraySlice<Double> { playedEnergy[(lagFrames - lag)..<(lagFrames - lag + count)] }
		var best = (lag: 0, r: -2.0)
		for lag in 0...lagFrames {
			let r = correlation(micEnergy[...], aligned(lag: lag))
			if r > best.r { best = (lag, r) }
		}
		let playedLine = aligned(lag: best.lag)
		// Stretch by stretch: a moment of the mic is the played sound when every stretch over it follows the played sound.
		var follows = [Bool](repeating: true, count: count)
		var isCovered = [Bool](repeating: false, count: count)
		let size = min(window, count)
		for start in stride(from: 0, through: count - size, by: hop) {
			let range = start..<(start + size)
			let r = correlation(
				micEnergy[range], playedLine[(playedLine.startIndex + start)..<(playedLine.startIndex + start + size)])
			for i in range {
				isCovered[i] = true
				if r < followCorrelation { follows[i] = false }
			}
		}
		let unexplained = (0..<count).filter { isLoud[$0] && !(isCovered[$0] && follows[$0]) }.count
		let seconds = Double(frame) / Constants.micSampleRate
		return Follow(
			unexplainedSeconds: Double(unexplained) * seconds, loudSeconds: Double(loud) * seconds, correlation: best.r,
			lagSeconds: Double(best.lag) * seconds)
	}

	/// Loudness (dB) of each 20 ms.
	static func energies(_ samples: [Float]) -> [Double] {
		stride(from: 0, through: samples.count - frame, by: frame).map { start in
			var sum: Float = 0
			for i in start..<(start + frame) { sum += samples[i] * samples[i] }
			return 10 * log10(Double(sum) / Double(frame) + 1e-10)
		}
	}

	/// Pearson's correlation; 0 when either side doesn't change.
	static func correlation(_ a: ArraySlice<Double>, _ b: ArraySlice<Double>) -> Double {
		let n = min(a.count, b.count)
		guard n > 1 else { return 0 }
		let a = Array(a.prefix(n))
		let b = Array(b.prefix(n))
		let meanA = a.reduce(0, +) / Double(n)
		let meanB = b.reduce(0, +) / Double(n)
		var ab = 0.0
		var aa = 0.0
		var bb = 0.0
		for i in 0..<n {
			let x = a[i] - meanA
			let y = b[i] - meanB
			ab += x * y
			aa += x * x
			bb += y * y
		}
		guard aa > 1e-9, bb > 1e-9 else { return 0 }
		return ab / (aa * bb).squareRoot()
	}
}
