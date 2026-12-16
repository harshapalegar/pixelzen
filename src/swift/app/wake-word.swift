import AppKit
import CoreAudio
import Foundation

// "Hey Zen" (docs/zen/WAKE-PLAN.md). While it's on, the mic stays open when Zen is at rest. Silero hears each thing
// said, Parakeet reads its first second or so, and if that starts with "Hey Zen", Zen listens as if the talk key had
// been held. Everything stays on this Mac; nothing is saved. The controller wires these pieces to the mic; they're
// kept apart from it so they can be tested.

// MARK: - The phrase

enum WakePhrase {
	/// The greeting before Zen's name.
	private static let greetings: Set<String> = ["hey", "hi", "hay", "okay", "ok", "hello", "hiya"]
	/// How Parakeet writes the name.
	private static let names: Set<String> = ["zen", "zenn", "xen"]
	/// The two run together into one word.
	private static let joined: Set<String> = ["hazen", "heyzen", "hayzen", "hizen", "okayzen", "okzen"]
	/// What can come before the phrase without stopping it from starting what you said.
	private static let fillers: Set<String> = ["um", "uh", "oh", "ah", "hmm", "erm", "mm"]
	/// Greetings that call someone. After these, the name may be heard a little off (`heardAsName`). "Okay" isn't
	/// one ("okay, so…" is said all the time), so after it only the name itself counts.
	private static let calls: Set<String> = ["hey", "hi", "hay", "hello", "hiya"]
	/// How Parakeet often writes "Zen" straight after "hey" (live checks: "Hey Zan.", "Hey San, what time is it?"; said
	/// softly in an Indian English voice, "Hey Zim, what time is it?", "Hey Z what time is it?").
	/// Not "then", "Jen" or "Ben": "hey then" and "hey Jen" are said to people.
	private static let heardAsName: Set<String> = ["zan", "san", "sen", "zin", "xan", "zim", "z"]
	/// What a later transcript of the same audio may make of the name. Only trusted after the phrase was already
	/// recognized at the start (`strip`), never to wake.
	private static let misheard: Set<String> = [
		"then", "jen", "ben", "den", "zed", "sin", "send", "zenith", "zion", "zoe", "zane", "sean", "sam",
	]
	/// Words near "Zen" that do follow a greeting ("hey, can you…", "hi, yes"): never taken for the name.
	private static let notTheName: Set<String> = [
		"can", "see", "set", "get", "yes", "when", "men", "ten", "an", "and", "are", "so", "she", "we", "he", "the",
		"is", "it", "in", "on", "one", "been", "seen", "son", "zero", "sent", "hey", "her", "keen", "zoom",
	]

	/// What you said after the phrase ("" when the phrase was all of it), or nil when what was heard doesn't start
	/// with it. "Hey Zen" (or hi, okay, hello) must come first, after nothing but "um" or "oh". `isRelaxed` also
	/// takes the name on its own, as long as a pause follows it ("Zen, open Notes"): "Zen is a word" isn't for Zen.
	static func match(text: String, isRelaxed: Bool) -> String? {
		let tokens = Self.tokens(of: text)
		guard let index = tokens.firstIndex(where: { !fillers.contains($0.word) }) else { return nil }
		let first = tokens[index]
		if joined.contains(first.word) { return rest(of: text, after: first) }
		if greetings.contains(first.word), index + 1 < tokens.count {
			let second = tokens[index + 1].word
			if names.contains(second) || (calls.contains(first.word) && heardAsName.contains(second)) {
				return rest(of: text, after: tokens[index + 1])
			}
		}
		if isRelaxed, names.contains(first.word), index + 1 == tokens.count || isPause(in: text, after: first) {
			return rest(of: text, after: first)
		}
		return nil
	}

	/// What you said after the phrase when `text` wakes Zen, or nil: the phrase first (`match`) or, once the sound has
	/// ended, said alone (`isSaidAlone`).
	static func wake(text: String, isEnded: Bool, isRelaxed: Bool, soundSeconds: Double?) -> String? {
		match(text: text, isRelaxed: isRelaxed)
			?? (isEnded && isSaidAlone(text: text, soundSeconds: soundSeconds) ? "" : nil)
	}

	/// "Hey Zen" as Parakeet writes it: a greeting, then the name. Every other form ("Hazen", "He's in", "Hey Zan") is
	/// also what a word cut short can read as.
	static func isPlain(text: String) -> Bool {
		let tokens = Self.tokens(of: text)
		guard let index = tokens.firstIndex(where: { !fillers.contains($0.word) }), index + 1 < tokens.count else {
			return false
		}
		return greetings.contains(tokens[index].word) && names.contains(tokens[index + 1].word)
	}

	/// Where "Hey Zen" begins a sentence in a read of talk that was going on before it (people talking, you finishing a
	/// sentence to someone): the index of its first word in `words` (as Parakeet writes them, punctuation attached), and
	/// what follows it. The phrase must come first, or after a full stop, question mark or exclamation mark (and nothing
	/// but "um" or "oh"): "so I said hey Zen to it" isn't for Zen. After a comma it counts only with a pause after the
	/// name too: Parakeet often writes "…went really well today, hey Zen." (live, 4 Dec), but "so, hey Zen is a word"
	/// isn't for Zen.
	static func within(words: [String]) -> (index: Int, rest: String)? {
		let plain = words.map { Self.tokens(of: $0).map(\.word).joined() }
		for index in plain.indices {
			let word = plain[index]
			let isJoined = joined.contains(word)
			let isPhrase =
				isJoined
				|| (greetings.contains(word) && index + 1 < plain.count
					&& (names.contains(plain[index + 1])
						|| (calls.contains(word) && heardAsName.contains(plain[index + 1]))))
			guard isPhrase, let start = sentenceStart(at: index, words: words, plain: plain) else { continue }
			let last = isJoined ? index : index + 1
			if start == .afterComma, last + 1 < words.count, !(words[last].last.map { ",.?!;:".contains($0) } ?? false)
			{
				continue
			}
			return (index, rest(of: words[(last + 1)...].joined(separator: " ")))
		}
		return nil
	}

	private enum SentenceStart { case sentence, afterComma }

	/// Nothing before `index` but "um" or "oh", back to the start, a full stop, question mark or exclamation mark
	/// (`.sentence`), or a comma or the like (`.afterComma`). Nil when other words come first.
	private static func sentenceStart(at index: Int, words: [String], plain: [String]) -> SentenceStart? {
		var before = index - 1
		while before >= 0 {
			if let mark = words[before].last {
				if ".?!".contains(mark) { return .sentence }
				if ",;:—–…".contains(mark) { return .afterComma }
			}
			guard fillers.contains(plain[before]) || plain[before].isEmpty else { return nil }
			before -= 1
		}
		return .sentence
	}

	/// What follows the phrase: without the comma or full stop it began with.
	private static func rest(of text: String) -> String {
		let separators = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
		guard let start = text.unicodeScalars.firstIndex(where: { !separators.contains($0) }) else { return "" }
		return String(text[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
	}

	/// "Hey Zen" said on its own, as an accent can make it come out of Parakeet: "It's in.", "He's in.", "As in",
	/// "Hazen", "Hey, then." (live checks with an Indian English voice and speaker). One to three words that, run together, are a
	/// front vowel, an s or z, a front vowel and an n. Only for something said alone, with a pause before and after,
	/// where "It's in." is seldom said to anyone; never the start of a sentence ("he's in the kitchen"). Not "It's on."
	/// or "Hey son" (a back vowel), nor a name that sounds the same (`soundAlikeNames`).
	///
	/// Said softly, it also came out as "It is in.", "P is in.", "Please in." and "Please end." (the Rishi and Aman
	/// voices, 4 Dec): "it is" and "he is" count as "it's" and "he's", and the sound may start "p" or "pl" and end "nd".
	/// And Parakeet ran on past it: "He's in the middle of the" for a "Hey Zen" of half a second (the Tara voice).
	/// `soundSeconds`: how long the sound was. Too short for more than a word or two (`shortSound`), only the first
	/// words count.
	static func isSaidAlone(text: String, soundSeconds: Double? = nil) -> Bool {
		let words = tokens(of: text).map(\.word).filter { !fillers.contains($0) }
		if isPhraseAlone(words) { return true }
		guard let soundSeconds, soundSeconds <= shortSound, words.count > 2 else { return false }
		return isPhraseAlone(Array(words.prefix(2))) || isPhraseAlone(Array(words.prefix(3)))
	}
	/// A sound this short (seconds) holds a word or two: "Hey Zen" is about half a second, and "He's in the kitchen" is a
	/// second even said quickly.
	static let shortSound = 0.75

	private static func isPhraseAlone(_ words: [String]) -> Bool {
		var words = words
		if words.count == 3, ["it", "he"].contains(words[0]), words[1] == "is" { words = [words[0] + "s", words[2]] }
		guard (1...3).contains(words.count), let last = words.last else { return false }
		let sound = words.joined()
		guard !soundAlikeNames.contains(last), !soundAlikeNames.contains(sound) else { return false }
		if words.count == 2, calls.contains(words[0]), aloneAsName.contains(last) { return true }
		let vowel = "(e|ee|ey|ei|ea|a|ay|ai|i)"
		return sound.range(of: "^(h|p|pl)?\(vowel)(s|z|x|ts|tz)\(vowel)nd?$", options: .regularExpression) != nil
	}
	/// After "hey" in the phrase said alone ("Hey, then.", "Hey Z."; the name cut short or run into the greeting).
	private static let aloneAsName: Set<String> = heardAsName.union(["then", "z", "zee", "zed", "sin", "sand", "zand"])
	/// Names that sound like the phrase said alone: calling Hasan or Zain isn't calling Zen.
	private static let soundAlikeNames: Set<String> = ["hasan", "zain", "sean", "sian", "zayn"]

	/// What a listen begun by the phrase heard, without the phrase. The full transcript may spell it a little
	/// differently from the short one that woke Zen ("Hey then, open Notes"), so this is more lenient than `match`.
	static func strip(text: String) -> String {
		if let rest = match(text: text, isRelaxed: true) { return rest }
		let tokens = Self.tokens(of: text)
		guard let index = tokens.firstIndex(where: { !fillers.contains($0.word) }) else { return text }
		let first = tokens[index]
		if greetings.contains(first.word) {
			guard index + 1 < tokens.count else { return "" }  // "Hey." (the name got lost)
			let second = tokens[index + 1]
			if isLikeTheName(second.word) { return rest(of: text, after: second) }
		}
		if names.contains(first.word) { return rest(of: text, after: first) }
		return text
	}

	/// What a listen begun inside talk heard, without the phrase. Its audio starts a moment before "Hey Zen", so the
	/// end of the word before may come first ("Later, hey Zen, what time is it?", live, 4 Dec): the phrase is looked
	/// for in the first three words (the read that woke Zen already found it there), else as `strip`.
	static func strip(afterTalk text: String) -> String {
		let tokens = Self.tokens(of: text)
		for index in tokens.indices.prefix(3) {
			let word = tokens[index].word
			if joined.contains(word) { return rest(of: text, after: tokens[index]) }
			if greetings.contains(word), index + 1 < tokens.count, isLikeTheName(tokens[index + 1].word) {
				return rest(of: text, after: tokens[index + 1])
			}
		}
		return strip(text: text)
	}

	/// The name, a known mishearing of it, or a short word one letter off ("zun", "zem"). Not two letters off: that
	/// takes in "open" and "can", which a request can start with when the name got lost.
	private static func isLikeTheName(_ word: String) -> Bool {
		if names.contains(word) || heardAsName.contains(word) || misheard.contains(word) { return true }
		guard (2...4).contains(word.count), !notTheName.contains(word) else { return false }
		return distance(word, "zen") <= 1
	}

	/// Edits (letters added, removed or changed) from one word to another.
	private static func distance(_ a: String, _ b: String) -> Int {
		let a = Array(a)
		let b = Array(b)
		guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
		var previous = Array(0...b.count)
		for i in 1...a.count {
			var current = [i] + Array(repeating: 0, count: b.count)
			for j in 1...b.count {
				current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
			}
			previous = current
		}
		return previous[b.count]
	}

	private struct Token {
		/// Lowercased, without accents or apostrophes.
		let word: String
		let range: Range<String.Index>
	}

	private static func tokens(of text: String) -> [Token] {
		guard let regex = try? NSRegularExpression(pattern: "[\\p{L}\\p{N}']+") else { return [] }
		return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
			guard let range = Range(match.range, in: text) else { return nil }
			let word = text[range].folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
				.replacingOccurrences(of: "'", with: "")
			return Token(word: word, range: range)
		}
	}

	/// A comma, full stop or the like straight after the word.
	private static func isPause(in text: String, after token: Token) -> Bool {
		guard let next = text[token.range.upperBound...].first(where: { !$0.isWhitespace }) else { return true }
		return ",.!?;:—–…".contains(next)  // not "-": "Zen-like" is one word
	}

	private static func rest(of text: String, after token: Token) -> String {
		let separators = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
		let rest = String(text[token.range.upperBound...])
		guard let start = rest.unicodeScalars.firstIndex(where: { !separators.contains($0) }) else { return "" }
		return String(rest[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
	}
}

// MARK: - What to read

/// The part of a check's audio Parakeet reads: what was said, without the quiet around it. A check reads from a moment
/// before Silero heard speech to half a second after it stopped; on a soft "Hey Zen" that's mostly the room, and
/// Parakeet made words of it ("He's in the middle of the year.", "Please end.", 4 Dec). Cut to the sound, the same
/// calls read "He's in.", "Hey Zen." (40 soft calls in three Indian English voices, people talking in the room: 3 woke
/// as read before, 12 cut to the sound, 15 with the phrases above).
enum WakeAudio {
	/// 20 ms at 16 kHz.
	static let frame = 320
	/// Louder than the room's quiet by this much (dB) is sound: lower took in talk across the room (8 of 40 woke at 9 dB).
	static let aboveQuiet = 12.0
	/// Kept before the first sound and after the last (a soft "h", a fading "n").
	static let before = 0.2
	static let after = 0.3

	/// `samples` (16 kHz) from just before its first sound to just after its last; all of it when nothing stands out.
	static func trimmed(_ samples: [Float]) -> [Float] {
		guard let frames = soundFrames(samples) else { return samples }
		let start = max(0, frames.lowerBound * frame - Int(before * Constants.micSampleRate))
		let end = min(samples.count, (frames.upperBound + 1) * frame + Int(after * Constants.micSampleRate))
		return Array(samples[start..<end])
	}

	/// From the first sound to the last (seconds); nil when nothing stands out.
	static func soundSeconds(_ samples: [Float]) -> Double? {
		soundFrames(samples).map { Double($0.count * frame) / Constants.micSampleRate }
	}

	/// The 20 ms frames from the first sound to the last. The room's quiet is the 10th-percentile level: a check holds
	/// half a second or more from before you spoke.
	private static func soundFrames(_ samples: [Float]) -> ClosedRange<Int>? {
		let count = samples.count / frame
		guard count >= 10 else { return nil }
		let levels = (0..<count).map { index -> Double in
			let slice = samples[(index * frame)..<((index + 1) * frame)]
			return 10 * log10(slice.reduce(0) { $0 + Double($1) * Double($1) } / Double(frame) + 1e-12)
		}
		let quiet = levels.sorted()[count / 10]
		guard let first = levels.firstIndex(where: { $0 >= quiet + aboveQuiet }),
			let last = levels.lastIndex(where: { $0 >= quiet + aboveQuiet })
		else { return nil }
		return first...last
	}
}

// MARK: - When to check

/// When to read what was said, from Silero's readings (one per 256 ms of audio): once per thing said, after about
/// 1.25 s of speech (long enough for "um, hey Zen") or when it ends, whichever comes first. A quiet room is never
/// checked at all.
///
/// Talk that goes on (a video, people talking) is read again every second, its last two seconds: before 1.0.18 it
/// was read only at its start, and "Hey Zen" said over a YouTube video was never read (0 of 40 calls woke Zen, 4 Dec).
struct WakeSpotter {
	enum Action: Equatable {
		case none
		/// Transcribe from `start` to now. `isEnded`: what was said is over, so that's all of it.
		case check(utterance: Int, start: Date, isEnded: Bool)
		/// Talk going on (or just ended, `isEnded`) past its first read: transcribe from `start` to now. Other talk
		/// can come before "Hey Zen" in it, so the phrase counts where it starts a sentence (`WakePhrase.within`).
		case roll(utterance: Int, start: Date, isEnded: Bool)
	}

	/// Seconds of audio per Silero reading (`VoiceActivity.chunkSeconds`).
	static let chunk = 0.256
	/// Audio kept from before Silero's first speech reading: that reading's own chunk, and a little before it.
	static let preRoll = 0.35
	/// Speech heard before checking while it goes on.
	static let checkAfter = 1.25
	/// Less speech than this (a cough, a click, a door) isn't checked.
	static let minSpeech = 0.45
	/// Silence that ends what was said.
	static let endSilence = 0.5
	/// Something with up to this much speech is read again when it ends, though it was read while going on: that
	/// read can cut the phrase short ("Hey Z.", with talk nearby running on), and the phrase said alone ("It's in.")
	/// only counts once it's over. Longer talk isn't "Hey Zen" alone: its last moments are read (`roll`) instead.
	static let endCheckUpTo = 3.0
	/// Talk that goes on is read again after this much more speech (seconds)…
	static let rollEvery = 1.0
	/// …its last this many seconds: "Hey Zen" (half a second or so) is whole in at least one read.
	static let rollSeconds = 2.0

	/// Counts things said; a check's result only counts for the one it was made for.
	private(set) var utterance = 0
	private var start: Date?
	private var speechSeconds = 0.0
	private var silentSince: Date?
	private var isCheckedWhileSpeaking = false
	/// `speechSeconds` at the last read while it went on.
	private var readAt = 0.0

	mutating func reading(isSpeech: Bool, at now: Date) -> Action {
		if isSpeech {
			silentSince = nil
			if start == nil {
				utterance += 1
				start = now.addingTimeInterval(-(Self.chunk + Self.preRoll))
				speechSeconds = 0
				isCheckedWhileSpeaking = false
			}
			speechSeconds += Self.chunk
			guard let start else { return .none }
			if !isCheckedWhileSpeaking {
				guard speechSeconds >= Self.checkAfter else { return .none }
				isCheckedWhileSpeaking = true
				readAt = speechSeconds
				return .check(utterance: utterance, start: start, isEnded: false)
			}
			guard speechSeconds - readAt >= Self.rollEvery else { return .none }
			readAt = speechSeconds
			return .roll(
				utterance: utterance, start: max(start, now.addingTimeInterval(-Self.rollSeconds)), isEnded: false)
		}
		guard let start else { return .none }
		let silentSince = self.silentSince ?? now
		self.silentSince = silentSince
		// A silent reading means its whole chunk was quiet.
		guard now.timeIntervalSince(silentSince) + Self.chunk >= Self.endSilence else { return .none }
		self.start = nil
		self.silentSince = nil
		guard speechSeconds >= Self.minSpeech else { return .none }
		guard speechSeconds > Self.endCheckUpTo else {
			return .check(utterance: utterance, start: start, isEnded: true)
		}
		// Its last moments, whole now (the last read while it went on may have cut "Hey Zen" off), and the pause.
		let from = now.addingTimeInterval(-(Self.rollSeconds + Self.endSilence))
		return .roll(utterance: utterance, start: max(start, from), isEnded: true)
	}

	/// Starts over (Zen listened or spoke in between): a check still running is for something now gone.
	mutating func reset() {
		utterance += 1
		start = nil
		silentSince = nil
		speechSeconds = 0
		isCheckedWhileSpeaking = false
		readAt = 0
	}
}

// MARK: - Which mic

enum WakeMic {
	enum Choice: Equatable {
		/// Listen with this mic (a Core Audio UID, for `AudioCapture.preferredInput`).
		case use(String)
		/// The only mic is Bluetooth headphones, and keeping theirs open would hold them in call mode the whole time
		/// (phone-call sound). `isChosen`: it's the mic picked in Settings, so no other is used instead.
		case headsetOnly(isChosen: Bool)
		/// No microphone at all.
		case none
	}

	/// The mic "Hey Zen" listens with: the one Zen would use anyway (Settings, else the system's), unless that's a
	/// Bluetooth headset. Then another real mic (the Mac's own with the lid open, a USB or display mic) when the
	/// choice was left to Zen. Always a specific device, so the default input changing (headphones connecting)
	/// never moves it onto a headset.
	static func choice(
		preferred: String?, devices: [MicrophoneCheck.Device], defaultInput: AudioDeviceID?, isLidClosed: Bool,
		allowsHeadset: Bool, avoiding: Set<String> = []
	) -> Choice {
		let devices = avoiding.isEmpty ? devices : devices.filter { !avoiding.contains($0.uid) }
		guard
			let target = CapturePlan.target(
				choice: preferred, devices: devices, defaultInput: defaultInput, isLidClosed: isLidClosed),
			let device = devices.first(where: { $0.id == target })
		else { return .none }
		if !device.isBluetooth || allowsHeadset { return .use(device.uid) }
		let isChosen = preferred != nil && preferred != MicrophoneChoice.builtIn
		if isChosen { return .headsetOnly(isChosen: true) }
		let others = devices.filter {
			$0.isInput && !$0.isBluetooth && !$0.isVirtual && !($0.isBuiltIn && isLidClosed)
		}
		guard let other = others.first(where: \.isBuiltIn) ?? others.first else { return .headsetOnly(isChosen: false) }
		return .use(other.uid)
	}
}

// MARK: - When it listens

enum WakeStatus: Equatable {
	/// Turned off in Settings.
	case off
	case listening
	case paused(WakePause)

	var isListening: Bool { self == .listening }

	/// For the menu and Settings.
	var line: String {
		switch self {
		case .off: return "Off"
		case .listening: return "Listening for “Hey Zen”"
		case .paused(let pause): return "Paused: \(pause.reason)"
		}
	}
}

enum WakePause: Equatable {
	/// Zen hasn't started, or setup isn't finished.
	case notReady
	/// No active license: Zen doesn't listen at all.
	case noLicense
	/// "Pause Zen for 1 hour".
	case zenPaused
	case noMicAccess
	/// Silero or Parakeet is still downloading or loading.
	case preparing
	/// Locked, or another user's session is in front: a locked Mac never acts on what's said near it.
	case screenLocked
	case asleep
	/// Another app is recording (a call): Zen stays out of it.
	case recording(app: String)
	case headsetOnly(isChosen: Bool)
	case noMic
	/// The mic failed while waiting; tried again shortly.
	case micTrouble
	/// The mic picked in Settings sends only digital silence (muted on the mic, or a virtual one with nothing routed
	/// to it): "Hey Zen" doesn't move to another (`Controller.wakeMicIsSilent`); tried again in a minute.
	case micSilent

	var reason: String {
		switch self {
		case .notReady: return "Zen isn't running yet"
		case .noLicense: return "PixelZen isn't activated"
		case .zenPaused: return "Zen is paused"
		case .noMicAccess: return "Zen can't use the microphone"
		case .preparing: return "getting the speech models ready"
		case .screenLocked: return "the screen is locked"
		case .asleep: return "the Mac is asleep"
		case .recording(let app): return "\(app) is using the mic"
		case .headsetOnly(let isChosen):
			return isChosen
				? "your chosen mic is Bluetooth headphones" : "the only mic is your Bluetooth headphones"
		case .noMic: return "no microphone"
		case .micTrouble: return "the mic stopped; trying again shortly"
		case .micSilent: return "your chosen mic sends no sound"
		}
	}
}

/// Everything "Hey Zen" depends on at one moment.
struct WakeConditions: Equatable {
	var isEnabled = false
	/// Zen has started and setup is finished.
	var isReady = false
	var isLicenseLocked = false
	var isZenPaused = false
	var hasMicAccess = false
	var areModelsReady = false
	var isScreenLocked = false
	var isAsleep = false
	var recordingApp: String?
	var mic = WakeMic.Choice.none
	var isMicFailing = false
	/// What failed is that the chosen mic sends only silence.
	var isMicSilent = false

	/// The first reason it can't listen, in the order that's most useful to read.
	var status: WakeStatus {
		guard isEnabled else { return .off }
		if !isReady { return .paused(.notReady) }
		if isLicenseLocked { return .paused(.noLicense) }
		if isZenPaused { return .paused(.zenPaused) }
		if isAsleep { return .paused(.asleep) }
		if isScreenLocked { return .paused(.screenLocked) }
		if !hasMicAccess { return .paused(.noMicAccess) }
		if let recordingApp { return .paused(.recording(app: recordingApp)) }
		switch mic {
		case .none: return .paused(.noMic)
		case .headsetOnly(let isChosen): return .paused(.headsetOnly(isChosen: isChosen))
		case .use: break
		}
		if isMicFailing { return .paused(isMicSilent ? .micSilent : .micTrouble) }
		if !areModelsReady { return .paused(.preparing) }
		return .listening
	}
}

// MARK: - Other apps recording

/// Which other apps have a mic open, from Core Audio's list of its clients (macOS 14+). A call in Zoom, Teams, Meet
/// or FaceTime pauses "Hey Zen": Zen shouldn't answer what's said in a meeting.
enum RecordingApps {
	/// Apple's apps that record for you. Other Apple processes recording are macOS's own listening (Siri, dictation):
	/// they don't count, or "Hey Zen" would never run on a Mac with "Hey Siri" on.
	static let appleRecorders: Set<String> = [
		"com.apple.FaceTime", "com.apple.QuickTimePlayerX", "com.apple.VoiceMemos", "com.apple.PhotoBooth",
		"com.apple.Safari", "com.apple.WebKit.GPU", "com.apple.WebKit.WebContent", "com.apple.iChat",
		"com.apple.garageband10", "com.apple.logic10", "com.apple.ScreenSharing",
	]

	/// Whether a process with a mic open counts as another app recording.
	static func counts(bundleID: String, pid: pid_t, ownPID: pid_t, ownBundleID: String?) -> Bool {
		guard pid != ownPID, !bundleID.isEmpty, bundleID != ownBundleID else { return false }
		return !bundleID.hasPrefix("com.apple.") || appleRecorders.contains(bundleID)
	}

	/// Apps that record rather than call, by bundle ID or its start (for those with a version in it): a mic open in one
	/// of them isn't a call. Recording in GarageBand, QuickTime or OBS shouldn't keep Zen quiet (`QuietTime`).
	static let recorders: [String] = [
		"com.apple.QuickTimePlayerX", "com.apple.VoiceMemos", "com.apple.PhotoBooth", "com.apple.garageband",
		"com.apple.logic", "com.apple.mainstage", "com.apple.FinalCut", "com.obsproject.obs-studio",
		"org.audacityteam.audacity", "com.ableton.live", "com.rogueamoeba.", "com.loom.desktop",
		"net.telestream.screenflow", "com.techsmith.camtasia", "pl.maketheweb.cleanshotx", "com.cockos.reaper",
		"com.bitwig.", "com.image-line.", "com.presonus.studioone", "com.avid.ProTools", "com.descript.",
	]

	/// Whether another app recording (`counts`) is on a call: Zoom, Teams, FaceTime, Slack, a browser (Meet), anything
	/// that isn't one of the `recorders`. FaceTime only open has no mic open, so it isn't on one.
	static func isCall(bundleID: String) -> Bool {
		!recorders.contains { bundleID.hasPrefix($0) }
	}

	/// Whether another app has sound going out now (playing, or holding its output open); nil when Core Audio can't
	/// tell.
	static func isSoundGoingOut() -> Bool? {
		let ownPID = ProcessInfo.processInfo.processIdentifier
		let processes = processObjects()
		guard !processes.isEmpty else { return nil }
		for process in processes where property(process, kAudioProcessPropertyPID, pid_t(0)) != ownPID {
			guard let isRunning = property(process, kAudioProcessPropertyIsRunningOutput, UInt32(0)) else { return nil }
			if isRunning == 1 { return true }
		}
		return false
	}

	/// The name of another app recording right now ("zoom.us", "Google Chrome"), or nil.
	static func current() -> String? {
		recording { _ in true }
	}

	/// Whether any app has a mic open now, Zen included (macOS's own listening aside). On a Mac with a camera island,
	/// macOS shows that app's capsule beside the camera while it does (`CameraIsland.isAppleBusy`).
	static func isAnyAppRecording() -> Bool {
		let ownPID = ProcessInfo.processInfo.processIdentifier
		let ownBundleID = Bundle.main.bundleIdentifier
		for process in processObjects() {
			guard property(process, kAudioProcessPropertyIsRunningInput, UInt32(0)) == 1,
				let pid = property(process, kAudioProcessPropertyPID, pid_t(0))
			else { continue }
			if pid == ownPID { return true }
			if let bundleID = bundleID(of: process),
				counts(bundleID: bundleID, pid: pid, ownPID: ownPID, ownBundleID: ownBundleID)
			{
				return true
			}
		}
		return false
	}

	/// The name of an app on a call right now (`isCall`), or nil.
	static func call() -> String? {
		recording { isCall(bundleID: $0) }
	}

	/// The first other app recording (`counts`) that `matches` its bundle ID, by name.
	private static func recording(matches: (String) -> Bool) -> String? {
		let ownPID = ProcessInfo.processInfo.processIdentifier
		let ownBundleID = Bundle.main.bundleIdentifier
		for process in processObjects() {
			guard property(process, kAudioProcessPropertyIsRunningInput, UInt32(0)) == 1,
				let pid = property(process, kAudioProcessPropertyPID, pid_t(0)),
				let bundleID = bundleID(of: process),
				counts(bundleID: bundleID, pid: pid, ownPID: ownPID, ownBundleID: ownBundleID), matches(bundleID)
			else { continue }
			return displayName(pid: pid, bundleID: bundleID)
		}
		return nil
	}

	/// "Google Chrome Helper" → "Google Chrome"; WebKit's processes → Safari.
	static func displayName(pid: pid_t, bundleID: String) -> String {
		if bundleID.hasPrefix("com.apple.WebKit") { return "Safari" }
		return readable(NSRunningApplication(processIdentifier: pid)?.localizedName ?? bundleID)
	}

	/// An app's name as Zen shows it: a helper's is its app's, and invisible formatting marks go (WhatsApp's name starts
	/// with a left-to-right mark, which rode along into "You're on a call in WhatsApp").
	static func readable(_ name: String) -> String {
		let visible = String(name.unicodeScalars.filter { $0.properties.generalCategory != .format })
		if let helper = visible.range(of: " Helper") { return String(visible[..<helper.lowerBound]) }
		return visible
	}

	private static func processObjects() -> [AudioObjectID] {
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal,
			mElement: kAudioObjectPropertyElementMain)
		var size: UInt32 = 0
		let system = AudioObjectID(kAudioObjectSystemObject)
		guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
		var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
		guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
		return ids
	}

	private static func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T)
		-> T?
	{
		var address = AudioObjectPropertyAddress(
			mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
		var value = initial
		var size = UInt32(MemoryLayout<T>.size)
		return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
	}

	private static func bundleID(of process: AudioObjectID) -> String? {
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioProcessPropertyBundleID, mScope: kAudioObjectPropertyScopeGlobal,
			mElement: kAudioObjectPropertyElementMain)
		var value: Unmanaged<CFString>?
		var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
		guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr, let value else {
			return nil
		}
		return value.takeRetainedValue() as String
	}
}

// MARK: - The lock

/// Whether the screen is locked: what macOS announces, and what it says when asked. An announcement can come a moment
/// before the answer changes, so one that the screen is unlocked could leave "Hey Zen" paused until the next time. It's
/// asked again now and then, and is only unlocked once that's the answer twice in a row: it never is on a stale one.
struct ScreenLock: Equatable {
	private(set) var isLocked = false
	private var unlockedAnswers = 0

	/// What was announced.
	mutating func announced(isLocked: Bool) {
		self.isLocked = isLocked
		unlockedAnswers = 0
	}

	/// What macOS says when asked.
	mutating func asked(isLocked now: Bool) {
		unlockedAnswers = now ? 0 : unlockedAnswers + 1
		if now { isLocked = true } else if unlockedAnswers >= 2 { isLocked = false }
	}
}

// MARK: - What's around

/// What can pause "Hey Zen" from outside Zen: the screen locking (or another user's session in front), the Mac
/// sleeping, another app recording, mics coming and going. A display that's only asleep doesn't pause it: talking
/// from across the room is what it's for. Watches only while the wake word is on; calls `onChange` (main thread)
/// whenever any of it may have changed, and every few seconds, when it looks at the mics and other apps again.
final class WakeEnvironment {
	var onChange: (() -> Void)?
	var isScreenLocked: Bool { screenLock.isLocked }
	private var screenLock = ScreenLock()
	private(set) var isAsleep = false
	private(set) var recordingApp: String?

	private var observers: [(NotificationCenter, NSObjectProtocol)] = []
	private var timer: Timer?
	/// How often other apps' recording and the mics are looked at again.
	static let pollSeconds = 3.0

	var isWatching: Bool { timer != nil }

	func start() {
		guard timer == nil else { return }
		screenLock.announced(isLocked: Self.isScreenLockedNow())
		isAsleep = false
		recordingApp = RecordingApps.current()
		let distributed = DistributedNotificationCenter.default()
		watch(distributed, "com.apple.screenIsLocked") { $0.screenLock.announced(isLocked: true) }
		watch(distributed, "com.apple.screenIsUnlocked") {
			$0.screenLock.announced(isLocked: Self.isScreenLockedNow())
		}
		let workspace = NSWorkspace.shared.notificationCenter
		watch(workspace, NSWorkspace.sessionDidResignActiveNotification.rawValue) {
			$0.screenLock.announced(isLocked: true)
		}
		watch(workspace, NSWorkspace.sessionDidBecomeActiveNotification.rawValue) {
			$0.screenLock.announced(isLocked: Self.isScreenLockedNow())
		}
		watch(workspace, NSWorkspace.willSleepNotification.rawValue) { $0.isAsleep = true }
		watch(workspace, NSWorkspace.didWakeNotification.rawValue) {
			$0.isAsleep = false
			$0.screenLock.announced(isLocked: Self.isScreenLockedNow())
		}
		let timer = Timer(timeInterval: Self.pollSeconds, repeats: true) { [weak self] _ in self?.poll() }
		RunLoop.main.add(timer, forMode: .common)
		self.timer = timer
	}

	func stop() {
		timer?.invalidate()
		timer = nil
		for (center, observer) in observers { center.removeObserver(observer) }
		observers = []
		recordingApp = nil
	}

	private func poll() {
		screenLock.asked(isLocked: Self.isScreenLockedNow())
		recordingApp = RecordingApps.current()
		onChange?()
	}

	private func watch(_ center: NotificationCenter, _ name: String, update: @escaping (WakeEnvironment) -> Void) {
		let observer = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) {
			[weak self] _ in
			guard let self else { return }
			update(self)
			self.onChange?()
		}
		observers.append((center, observer))
	}

	/// Locked, or this user's session isn't the one in front (fast user switching).
	static func isScreenLockedNow() -> Bool {
		guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
		let isLocked = session["CGSSessionScreenIsLocked"] as? Bool ?? false
		let isOnConsole = session["kCGSSessionOnConsoleKey"] as? Bool ?? true
		return isLocked || !isOnConsole
	}
}
