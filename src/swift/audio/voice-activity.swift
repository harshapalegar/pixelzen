import FluidAudio
import Foundation
import os

/// Silero VAD on the live mic, 256 ms at a time: whether you're talking right now. It ends hands-free turns once you
/// stop (instead of a fixed 5 s wait) and hears you start talking over Zen.
///
/// Fed 16 kHz PCM from the audio queue; readings arrive on the main thread, in order.
final class VoiceActivity {
	/// The latest chunk's speech probability (0...1), on main.
	var onReading: ((Float) -> Void)?
	/// The latest chunk's speech probability and loudness (RMS, 0...1), on main.
	private(set) var probability: Float = 0
	private(set) var level: Float = 0
	/// Speech in the latest chunk, with hysteresis: it starts at `onThreshold` and lasts until below `offThreshold`.
	private(set) var isSpeech = false
	/// When a chunk last held speech, and when the current stretch of speech began (main thread).
	private(set) var lastSpeechAt: Date?
	private(set) var speechStartedAt: Date?
	/// Speech was heard since the last `reset`.
	var hasHeardSpeech: Bool { lastSpeechAt != nil }
	/// Consecutive chunks with speech in them (0 in silence).
	private(set) var speechChunks = 0
	/// Seconds of speech heard since the last `reset`. A click or a cough is a chunk; words are several.
	private(set) var speechSeconds = 0.0

	static let onThreshold: Float = 0.5
	static let offThreshold: Float = 0.35
	/// Seconds of audio per reading.
	static let chunkSeconds = Double(VadManager.chunkSize) / Constants.micSampleRate

	/// While Zen only waits for "Hey Zen" (set from main): a chunk quieter than `quietGate` reads as silence without
	/// running Silero, so a quiet room costs next to nothing.
	var isQuietSkipped: Bool {
		get { skipsQuiet.withLock { $0 } }
		set { skipsQuiet.withLock { $0 = newValue } }
	}
	/// About -52 dBFS. A quiet room measured -58 dB (at most -50) on a MacBook Air's mic; speech nearby, about -30
	/// (talk across a room, -40 to -52).
	static let quietGate: Float = 0.0025
	/// Quiet chunks in a row that still go to Silero (about 0.77 s): a soft syllable or a dip mid-sentence doesn't
	/// reset it, and it hears the end of speech itself. Only longer quiet is skipped.
	static let quietGrace = 3

	private enum Input {
		case audio([Float], level: Float)
		/// A chunk too quiet to hold speech.
		case quiet(level: Float)
		case reset
	}
	private let skipsQuiet = OSAllocatedUnfairLock(initialState: false)
	private let continuation: AsyncStream<Input>.Continuation
	/// Audio queue only: samples waiting to fill a chunk, and quiet chunks in a row.
	private var pending: [Float] = []
	private var quietRun = 0
	/// Main: resets the readings haven't reached yet. A reading of what was heard before one can still be on its way
	/// (Silero takes a moment): it counted as speech in the new listen.
	private var resetsToReach = 0

	/// Silero's reading of one chunk: its speech probability, and the state for the next one.
	typealias Reading = (_ chunk: [Float], _ state: VadStreamState) async throws -> (Float, VadStreamState)

	/// `silero` and `isReady` stand in for the model (tests).
	init(
		silero: @escaping Reading = { try await SileroEngine.shared.stream(chunk: $0, state: $1) },
		isReady: @escaping () -> Bool = { SileroEngine.isReady }
	) {
		let (stream, continuation) = AsyncStream<Input>.makeStream()
		self.continuation = continuation
		Task.detached(priority: .userInitiated) { [weak self] in
			var state = VadStreamState.initial()
			for await input in stream {
				switch input {
				case .reset:
					state = VadStreamState.initial()
					DispatchQueue.main.async { self?.resetsToReach -= 1 }
				case .quiet(let level):
					// Fresh for the next sound, as at the start of a listen.
					state = VadStreamState.initial()
					guard isReady() else { continue }
					DispatchQueue.main.async { self?.read(probability: 0, level: level) }
				case .audio(let chunk, let level):
					guard isReady(), let (probability, next) = try? await silero(chunk, state) else { continue }
					state = next
					DispatchQueue.main.async { self?.read(probability: probability, level: level) }
				}
			}
		}
	}

	deinit { continuation.finish() }

	/// Whether readings can come at all (the model is on this Mac and loaded).
	static var isAvailable: Bool { SileroEngine.isReady }

	/// 16 kHz mono signed 16-bit PCM, from the audio queue.
	func feed(pcm data: Data) {
		pending += ParakeetSession.floats(from: data)
		let skipsQuiet = isQuietSkipped
		while pending.count >= VadManager.chunkSize {
			let chunk = Array(pending.prefix(VadManager.chunkSize))
			pending.removeFirst(VadManager.chunkSize)
			let level = Self.rms(chunk)
			quietRun = level < Self.quietGate ? quietRun + 1 : 0
			let isSkipped = skipsQuiet && quietRun > Self.quietGrace
			continuation.yield(isSkipped ? .quiet(level: level) : .audio(chunk, level: level))
		}
	}

	static func rms(_ samples: [Float]) -> Float {
		guard !samples.isEmpty else { return 0 }
		return sqrt(samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count))
	}

	/// A new listen (or a new reply to listen over): forget what was heard. Main thread; `clearAudio` on the audio queue.
	func reset() {
		isSpeech = false
		lastSpeechAt = nil
		speechStartedAt = nil
		speechChunks = 0
		speechSeconds = 0
		resetsToReach += 1
		continuation.yield(.reset)
	}

	/// Audio queue: drop a part-filled chunk, so a new listen doesn't start with old sound.
	func clearAudio() {
		pending.removeAll()
	}

	private func read(probability: Float, level: Float) {
		guard resetsToReach == 0 else { return }  // from before the reset
		self.probability = probability
		self.level = level
		let wasSpeech = isSpeech
		isSpeech = wasSpeech ? probability >= Self.offThreshold : probability >= Self.onThreshold
		if isSpeech {
			let now = Date()
			if !wasSpeech { speechStartedAt = now }
			lastSpeechAt = now
			speechChunks += 1
			speechSeconds += Self.chunkSeconds
		} else {
			speechChunks = 0
		}
		onReading?(probability)
	}
}

/// When a hands-free turn (a follow-up, talking from the menu) has ended: after a short pause once the words read as a
/// finished sentence, longer when you stopped mid-sentence or trail off on "and…" or "um…" (docs/zen/CUT-OFF-PLAN.md).
enum EndOfSpeech {
	/// Words a sentence doesn't end on, whatever the punctuation.
	static let trailingWords: Set<String> = [
		"and", "but", "or", "because", "uh", "uhh", "um", "umm", "uhm", "er", "erm", "ah", "hmm", "hm", "the", "a",
		"an",
		"if", "my", "your",
	]
	/// Words a pause mid-sentence often leaves last ("Book a table for"), that a question or an exclamation can end on
	/// too ("…tell me what my next meeting is?", "What can you help me with?"). They trail off unless Parakeet's words
	/// end on "?" or "!" (live check, 4 Dec: the first waited 2.8 s, not 0.8 s).
	static let strandedWords: Set<String> = [
		"so", "to", "of", "with", "for", "like", "then", "is", "are", "in", "on", "at", "about",
	]
	/// Words a sentence rarely ends on, read only from Parakeet's words: "…stats and can" (no full stop) trails off,
	/// "Yes, you can." doesn't.
	static let openWords: Set<String> = [
		"can", "could", "would", "should", "will", "must", "i", "we", "they", "what", "which", "where", "when", "who",
		"how", "why", "that's", "it's", "i'm", "you're", "we're", "they're", "from", "into", "by", "as", "than", "also",
		"just",
	]

	/// The pause that ends the turn, given the words so far and the chosen pause. `isPunctuated`: the words are
	/// Parakeet's, which end a finished sentence with ". ? !", so words without one stopped mid-sentence. Apple's live
	/// preview punctuates too loosely for that.
	static func pause(transcript: String, base: TimeInterval, isPunctuated: Bool = false) -> TimeInterval {
		if isMidThought(transcript, isPunctuated: isPunctuated)
			|| (isPunctuated && !endsSentence(transcript) && openWords.contains(lastWord(transcript)))
		{
			return max(base * 2, Constants.midThoughtPauseSeconds)
		}
		if isPunctuated, !endsSentence(transcript) { return max(base * 1.5, Constants.unfinishedPauseSeconds) }
		return base
	}

	/// The words so far trail off: "…and", "um…", a comma, "…for". `isPunctuated`: Parakeet's words, whose "?" or "!"
	/// ends a question or an exclamation on any word.
	static func isMidThought(_ transcript: String, isPunctuated: Bool = false) -> Bool {
		let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
		let last = lastWord(trimmed)
		if trimmed.hasSuffix(",") || trimmed.hasSuffix("…") || trimmed.hasSuffix("...") || trailingWords.contains(last)
		{
			return true
		}
		guard strandedWords.contains(last) else { return false }
		return !(isPunctuated && (trimmed.hasSuffix("?") || trimmed.hasSuffix("!")))
	}

	/// Ends on ". ? !" (not "...").
	static func endsSentence(_ transcript: String) -> Bool {
		let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
		guard let last = trimmed.last else { return false }
		return ".?!".contains(last) && !trimmed.hasSuffix("...")
	}

	static func lastWord(_ transcript: String) -> String {
		transcript.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" }).last
			.map { $0.replacingOccurrences(of: "’", with: "'") } ?? ""
	}

	/// Parakeet's words read as a finished sentence: they end in ". ? !" and don't trail off. Zen then starts the
	/// request at a short pause, while it keeps listening.
	static func isComplete(transcript: String) -> Bool {
		let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
		guard endsSentence(trimmed), !isMidThought(trimmed, isPunctuated: true) else { return false }
		return trimmed.split(separator: " ").count >= 2
	}

	/// The same words, whatever the punctuation and case.
	static func sameWords(_ a: String, _ b: String) -> Bool {
		func words(_ text: String) -> [String] {
			text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
		}
		return words(a) == words(b)
	}

	/// Whether the final read of what you said is the request that already went out at the pause. True for the same
	/// words, and for the slips a second read makes of the same speech: a filler dropped or added ("uh"), one letter
	/// more or less in a longer word ("Kannada" / "Kanada", "lay" / "play"), a letter changed in a long word, or the
	/// whole thing in another alphabet ("Play, play." / "Пле, пле."). False when you said more, or when a short word
	/// changed ("on" / "off", "is" / "isn't"), which can change what you meant. Dropping the early start sends the
	/// request again, and anything it had already done (a task messaged, a song started) happens twice.
	static func sameRequest(early: String, final: String) -> Bool {
		if sameWords(early, final) { return true }
		let fillers: Set<String> = ["uh", "um", "er", "erm", "ah", "hmm", "mm", "uhm"]
		func words(_ text: String) -> [String] {
			text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
				.filter { !fillers.contains($0) }
		}
		let a = words(early)
		let b = words(final)
		guard !a.isEmpty, !b.isEmpty else { return false }
		// The same sound read in another alphabet: as many words, and the final one is no longer in Latin letters.
		func isLatin(_ word: String) -> Bool { word.unicodeScalars.allSatisfy { $0.value < 0x250 } }
		if a.count == b.count, a.allSatisfy(isLatin), !b.allSatisfy(isLatin) { return true }
		guard a.count == b.count else { return false }
		var slips = 0
		for (x, y) in zip(a, b) where x != y {
			guard isSlip(x, y) else { return false }
			slips += 1
		}
		// At most one slip in every five words.
		return slips <= max(1, a.count / 5)
	}

	/// One letter added or dropped in a word of four letters or more, or one letter changed when both have six.
	private static func isSlip(_ x: String, _ y: String) -> Bool {
		let a = Array(x)
		let b = Array(y)
		if abs(a.count - b.count) == 1 {
			let (long, short) = a.count > b.count ? (a, b) : (b, a)
			guard long.count >= 4 else { return false }
			var i = 0
			while i < short.count, short[i] == long[i] { i += 1 }
			return Array(long[(i + 1)...]) == Array(short[i...])
		}
		guard a.count == b.count, a.count >= 6 else { return false }
		return zip(a, b).filter { $0 != $1 }.count == 1
	}

	/// Send now: speech was heard and the silence since has lasted the pause.
	static func isDone(
		hasHeardSpeech: Bool, silence: TimeInterval, transcript: String, base: TimeInterval, isPunctuated: Bool = false
	) -> Bool {
		hasHeardSpeech && silence >= pause(transcript: transcript, base: base, isPunctuated: isPunctuated)
	}
}

/// Talking over Zen while it speaks: what each VAD reading means.
enum BargeIn {
	enum Step: Equatable {
		/// Nothing to do.
		case none
		/// Maybe you: Zen's voice steps back.
		case dip
		/// You: Zen stops and listens.
		case takeOver
		/// A short sound ended: check whether it was a word like "stop" before restoring.
		case checkShort
	}

	/// Speech in two readings in a row (about half a second) is you talking.
	static let takeOverChunks = 2
	/// A dip that hears nothing more for this long ends.
	static let dipSeconds: TimeInterval = 0.6

	static func step(speechChunks: Int, isDipped: Bool, dippedFor: TimeInterval) -> Step {
		if speechChunks >= takeOverChunks { return .takeOver }
		if speechChunks == 1 { return isDipped ? .none : .dip }
		guard isDipped else { return .none }
		return dippedFor >= dipSeconds ? .checkShort : .none
	}

	/// Short words that stop Zen however briefly they're said. "Thanks" or "bye" while Zen talks: you've heard enough
	/// (docs/zen/EXIT-PLAN.md).
	static let stopWords: Set<String> = [
		"stop", "wait", "quiet", "shh", "shush", "enough", "pause", "hold", "no", "zen", "thanks", "thank", "bye",
		"goodbye", "leave",
	]

	static func isStopWord(_ text: String) -> Bool {
		let words = text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
		guard !words.isEmpty, words.count <= 3 else { return false }
		return words.contains(where: stopWords.contains)
	}

	// MARK: Zen's own voice (docs/zen/CUT-OFF-PLAN.md)

	/// What the mic heard over Zen's voice, read from its words.
	enum Verdict: Equatable {
		/// Someone talking to Zen: it stops and listens.
		case you
		/// Zen's own voice coming back through the mic (a headset's, with the lid closed): it carries on.
		case echo
		/// No words at all: a sound, not speech.
		case nothing
		/// A word or two that don't ask Zen to stop: "okay", "mm-hmm", "yeah", or one stray word (from across the room,
		/// or a cough read as a word). It carries on; if you talk on, the next check hears more.
		case brief
	}

	/// Words that, on their own, don't ask Zen to stop: fillers, and the "mm-hmm"s of someone listening.
	static let listeningWords: Set<String> = [
		"uh", "um", "uhm", "umm", "hmm", "hm", "mm", "mhm", "mmhmm", "ah", "oh", "huh", "er", "erm", "okay", "ok",
		"yeah", "yes", "yep", "right", "sure", "cool", "nice", "wow", "alright", "great",
	]

	/// This share of what was heard, in order, being words Zen just said makes it Zen's own voice.
	static let echoShare = 0.6
	/// How far back in what Zen said an echo is looked for (the mic hears the last second or three).
	static let echoWindowWords = 40

	/// Whether `heard` (Parakeet, from the mic, while Zen spoke) is you or Zen's own voice, given what Zen has said so
	/// far. An echo is Zen's words in the same order, maybe a letter or two off and cut short at the edges ("Your main
	/// culture" for "Your main ultrawide…"). A stop word Zen didn't say is you, however short.
	static func verdict(heard: String, zenSaid: String) -> Verdict {
		let zenWords = Array(words(zenSaid).suffix(echoWindowWords))
		let heardWords = joiningSplitWords(words(heard), zen: zenWords)
		guard !heardWords.isEmpty else { return .nothing }
		var matched = matchedWords(heardWords, in: zenWords)
		// The clip starts and ends mid-word: "I can't" for Zen's "I can f…" (1 Dec). A word at either end that is one of
		// Zen's cut short or run on by a letter or two is Zen's.
		for edge in Set([heardWords.startIndex, heardWords.endIndex - 1]) where !matched.contains(edge) {
			if zenWords.contains(where: { isCutShort(heardWords[edge], $0) }) { matched.insert(edge) }
		}
		let unmatched = heardWords.indices.filter { !matched.contains($0) }.map { heardWords[$0] }
		if unmatched.contains(where: stopWords.contains) { return .you }
		if heardWords.count == 1, matched.isEmpty { return .brief }
		if unmatched.count <= 2, unmatched.allSatisfy(listeningWords.contains) {
			return matched.count > unmatched.count ? .echo : .brief
		}
		// The clip starts and ends mid-word, so the word at either end comes out wrong ("Your main ultra lights" for
		// "Your main ultrawide…"): one unmatched word at each end doesn't count against an echo.
		var counted = heardWords.indices[...]
		if counted.count >= 3, let first = counted.first, !matched.contains(first) { counted = counted.dropFirst() }
		if counted.count >= 3, let last = counted.last, !matched.contains(last) { counted = counted.dropLast() }
		return Double(matched.count) >= Double(counted.count) * echoShare ? .echo : .you
	}

	/// "ultra wide" heard for Zen's "ultrawide": two words that together are one of Zen's count as that one word.
	private static func joiningSplitWords(_ heard: [String], zen: [String]) -> [String] {
		var result: [String] = []
		var i = 0
		while i < heard.count {
			if i + 1 < heard.count, !zen.contains(heard[i]) {
				let joined = heard[i] + heard[i + 1]
				if zen.contains(where: { isNear(joined, $0) }) {
					result.append(joined)
					i += 2
					continue
				}
			}
			result.append(heard[i])
			i += 1
		}
		return result
	}

	/// What you said after cutting Zen off, without Zen's own voice at the front: the mic kept a moment from before you
	/// spoke, and a headset's mic hears Zen too. Leading sentences that are Zen's words come off.
	static func strippingEcho(from text: String, zenSaid: String) -> String {
		var sentences: [String] = []
		text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
			if let s = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { sentences.append(s) }
		}
		guard !sentences.isEmpty else { return text }
		var kept = sentences[...]
		while let first = kept.first, [.echo, .nothing].contains(verdict(heard: first, zenSaid: zenSaid)) {
			kept = kept.dropFirst()
		}
		return kept.count == sentences.count ? text : kept.joined(separator: " ")
	}

	static func words(_ text: String) -> [String] {
		text.lowercased().replacingOccurrences(of: "’", with: "'")
			.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" })
			.map { $0.replacingOccurrences(of: "'", with: "") }.filter { !$0.isEmpty }
	}

	/// `heard` is `zen` cut off or run on by a letter or two ("cant" for "can", "fin" for "find"): what the edge of a
	/// clip makes of a word. Never a stop word, which is always you.
	static func isCutShort(_ heard: String, _ zen: String) -> Bool {
		guard !stopWords.contains(heard), heard != zen else { return false }
		let (shorter, longer) = heard.count < zen.count ? (heard, zen) : (zen, heard)
		return shorter.count >= 3 && longer.count - shorter.count <= 2 && longer.hasPrefix(shorter)
	}

	/// Indices into `heard` of the longest run of words found in order in `zen` (a longest common subsequence, with
	/// near-misses counting).
	static func matchedWords(_ heard: [String], in zen: [String]) -> Set<Int> {
		guard !heard.isEmpty, !zen.isEmpty else { return [] }
		var table = [[Int]](repeating: [Int](repeating: 0, count: zen.count + 1), count: heard.count + 1)
		for i in 1...heard.count {
			for j in 1...zen.count {
				table[i][j] =
					isNear(heard[i - 1], zen[j - 1])
					? table[i - 1][j - 1] + 1 : max(table[i - 1][j], table[i][j - 1])
			}
		}
		var matched: Set<Int> = []
		var i = heard.count
		var j = zen.count
		while i > 0, j > 0 {
			if isNear(heard[i - 1], zen[j - 1]), table[i][j] == table[i - 1][j - 1] + 1 {
				matched.insert(i - 1)
				i -= 1
				j -= 1
			} else if table[i - 1][j] >= table[i][j - 1] {
				i -= 1
			} else {
				j -= 1
			}
		}
		return matched
	}

	/// The same word, or one a letter off (two for long words), as speech-to-text gets an echo slightly wrong.
	static func isNear(_ a: String, _ b: String) -> Bool {
		if a == b { return true }
		let shorter = min(a.count, b.count)
		guard shorter >= 4 else { return false }
		let allowed = max(a.count, b.count) >= 8 ? 2 : 1
		guard abs(a.count - b.count) <= allowed else { return false }
		return editDistance(Array(a), Array(b), limit: allowed) <= allowed
	}

	/// Levenshtein distance, giving up past `limit`. Both words are non-empty (`isNear` checks).
	private static func editDistance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
		var previous = Array(0...b.count)
		for i in 1...a.count {
			var current = [i] + [Int](repeating: 0, count: b.count)
			for j in 1...b.count {
				current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
			}
			if current.min() ?? 0 > limit { return limit + 1 }
			previous = current
		}
		return previous[b.count]
	}
}
