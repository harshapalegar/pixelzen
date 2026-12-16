import Foundation
import Testing

@testable import PixelZen

/// The Mac's own sound in the mic (docs/zen/HEARING-THE-MAC.md): songs and videos that Zen answered on 30 Nov and 2 Dec.
@Suite struct ComputerSoundTests {
	// MARK: Words

	@Test func aSongsLineComesOffWhatYouSaid() {
		// 2 Dec 09:29, a song on YouTube through the speakers, in a follow-up.
		let played = "Moving, shaking. He can save you from your hermit crab behavior, and you know it."
		let result = ComputerSound.strip(
			heard: "Okay, thank you. He came saved from the hermit crab behavior.", played: played)
		#expect(result.kept == "Okay, thank you.")
		#expect(result.removed == ["He came saved from the hermit crab behavior."])
	}

	@Test func aFilmsLinesComeOffAndYourRequestStays() {
		// 30 Nov 13:24: "make it full screen", then the film's own lines went to the AI with it.
		let played =
			"I don't know, it just seems kind of weird to be celebrating the day that you got stuck here. You're looking at this the wrong way."
		let heard =
			"Make it full screen. I don't know, it just seems kinda weird to be celebrating the day that you got stuck here. You're looking at this the wrong way."
		let result = ComputerSound.strip(heard: heard, played: played)
		#expect(result.kept == "Make it full screen.")
		#expect(result.removed.count == 2)
	}

	@Test func everythingTheMacPlayedLeavesNothing() {
		let played = "And if you're a disaster, you are such a character, hope I'll make you feel this kind of way."
		let result = ComputerSound.strip(
			heard: "And if you disaster, you are such a character, hope I'll make you feel this kind of way.",
			played: played)
		#expect(result.kept.isEmpty)
	}

	@Test func whatYouSayOverMusicStays() {
		let played = "Crazy happy, moving shaking, I can't stop dancing tonight, oh oh."
		for heard in [
			"Pause the old song which is playing and just play this one.", "Turn it down a bit.",
			"What's the name of this song?",
		] {
			#expect(ComputerSound.strip(heard: heard, played: played) == (heard, []))
		}
	}

	@Test func shortWordsAloneAreLeftToTheSound() {
		// "Stop", "okay", "moving, shaking": short words come up in any song. Over a whole listen they stay unless a longer
		// sentence was the Mac's too; in a short clip while Zen speaks, they come off.
		let played = "Don't stop me now, moving shaking all night, okay."
		#expect(ComputerSound.strip(heard: "Stop.", played: played).kept == "Stop.")
		#expect(ComputerSound.strip(heard: "Moving, shaking,", played: played).kept == "Moving, shaking,")
		#expect(ComputerSound.strip(heard: "Moving, shaking,", played: played, stripsShort: true).kept.isEmpty)
		#expect(
			ComputerSound.strip(heard: "Okay. Don't stop me now, moving shaking.", played: played).kept.isEmpty)
	}

	@Test func nothingPlayedChangesNothing() {
		#expect(ComputerSound.strip(heard: "Open Safari.", played: "") == ("Open Safari.", []))
		#expect(ComputerSound.strip(heard: "", played: "anything at all") == ("", []))
	}

	// MARK: Sound

	@Test func aMicThatOnlyHeardTheMacFollowsItsSound() throws {
		let mac = Self.speechLike(seconds: 6, seed: 1)
		let mic = Self.mic(hearing: mac, macGain: 0.3, you: nil)
		let follow = try #require(ComputerSound.follow(mic: mic, played: Self.played(mac)))
		#expect(follow.isOnlyTheMac)
		#expect(follow.correlation > 0.8)
		#expect(abs(follow.lagSeconds - 0.04) <= 0.04)
	}

	@Test func youTalkingOverTheMacIsNotItsSound() throws {
		let mac = Self.speechLike(seconds: 6, seed: 1)
		let you = Self.speechLike(seconds: 2, seed: 7)
		let mic = Self.mic(hearing: mac, macGain: 0.3, you: (you, at: 2.5))
		let follow = try #require(ComputerSound.follow(mic: mic, played: Self.played(mac)))
		#expect(!follow.isOnlyTheMac)
		#expect(follow.unexplainedSeconds >= 0.8)
	}

	@Test func aShortWordOverLongMusicStillCounts() throws {
		// "Stop" (0.5 s) in 6 s of the Mac's sound: what matters is how much of the mic it doesn't explain, not the share.
		let mac = Self.speechLike(seconds: 6, seed: 3)
		let you = Self.speechLike(seconds: 0.6, seed: 9)
		let mic = Self.mic(hearing: mac, macGain: 0.25, you: (you, at: 3))
		let follow = try #require(ComputerSound.follow(mic: mic, played: Self.played(mac)))
		#expect(!follow.isOnlyTheMac)
	}

	@Test func aSilentMacTellsNothing() {
		let you = Self.speechLike(seconds: 3, seed: 5)
		let mic = Self.mic(hearing: [Float](repeating: 0, count: you.count), macGain: 0, you: (you, at: 0))
		#expect(ComputerSound.follow(mic: mic, played: Self.played([Float](repeating: 0, count: you.count))) == nil)
	}

	@Test func anotherSoundOnTheMacIsNotWhatTheMicHeard() throws {
		// A video plays, but the mic hears someone else entirely (headphones on, say).
		let mac = Self.speechLike(seconds: 5, seed: 11)
		let you = Self.speechLike(seconds: 5, seed: 12)
		let mic = Self.mic(hearing: mac, macGain: 0, you: (you, at: 0))
		let follow = try #require(ComputerSound.follow(mic: mic, played: Self.played(mac)))
		#expect(!follow.isOnlyTheMac)
	}

	// MARK: What the tap kept

	@Test func playedAudioReadsBackByTime() throws {
		let played = PlayedAudio()
		played.begin(sampleRate: 48_000)
		// One second at 48 kHz that ended just now: a 440 Hz tone.
		let tone = (0..<48_000).map { Float(sin(Double($0) * 2 * .pi * 440 / 48_000)) * 0.5 }
		let start = HostClock.ticks(seconds: HostClock.now() - 1)
		tone.withUnsafeBufferPointer { buffer in
			played.write(
				left: buffer.baseAddress!, leftStride: 1, right: buffer.baseAddress!, rightStride: 1,
				frames: tone.count,
				hostTime: start)
		}
		let now = Date()
		let audio = try #require(played.audio(from: now.addingTimeInterval(-1.5), to: now))
		#expect(audio.count == 24_000)
		// Nothing was recorded for the first half second: silence there, the tone after.
		#expect(ComputerSound.peakDB(Array(audio[0..<7_000])) < -60)
		#expect(ComputerSound.peakDB(Array(audio[9_000...])) > -8)
		#expect(played.hasRecorded(since: now.addingTimeInterval(-2)))
		#expect(!played.hasRecorded(since: now.addingTimeInterval(5)))
		#expect(played.audio(from: now.addingTimeInterval(-10), to: now.addingTimeInterval(-5)) == nil)
	}

	@Test func theWholeCheckDropsWhatOnlyTheMacPlayed() async {
		let mac = Self.speechLike(seconds: 4, seed: 21)
		let played = Self.recorded(mac)
		let mic = Self.mic(hearing: mac, macGain: 0.3, you: nil)
		let check = await ComputerSound.check(
			heard: "Шар танги.", mic: mic, end: Date(), played: played, transcribe: { _ in "something else" })
		#expect(check.text.isEmpty)
		#expect(check.note?.hasPrefix("only the Mac's sound") == true)
	}

	@Test func theWholeCheckKeepsYouAndDropsTheSongsLine() async {
		let mac = Self.speechLike(seconds: 5, seed: 31)
		let you = Self.speechLike(seconds: 1.5, seed: 32)
		let played = Self.recorded(mac)
		let mic = Self.mic(hearing: mac, macGain: 0.3, you: (you, at: 0.5))
		let check = await ComputerSound.check(
			heard: "Okay, thank you. He came saved from the hermit crab behavior.", mic: mic, end: Date(),
			played: played, transcribe: { _ in "He can save you from your hermit crab behavior." })
		#expect(check.text == "Okay, thank you.")
		#expect(check.note != nil)
	}

	@Test func nothingRecordedLeavesItAlone() async {
		let check = await ComputerSound.check(
			heard: "Open Notes.", mic: Self.speechLike(seconds: 2, seed: 41), end: Date(), played: PlayedAudio(),
			transcribe: { _ in "Open Notes." })
		#expect(check == ComputerSound.Check(text: "Open Notes."))
	}

	// MARK: Helpers

	/// Something with speech's rhythm at 16 kHz: syllables of a voiced buzz, 80–250 ms, with gaps.
	static func speechLike(seconds: Double, seed: UInt64) -> [Float] {
		var random = SeededRandom(seed: seed)
		let count = Int(seconds * 16_000)
		var samples = [Float](repeating: 0, count: count)
		var at = 0
		while at < count {
			let length = Int(Double.random(in: 0.08...0.25, using: &random) * 16_000)
			let gap = Int(Double.random(in: 0.03...0.2, using: &random) * 16_000)
			let pitch = Double.random(in: 110...240, using: &random)
			let level = Float.random(in: 0.2...0.8, using: &random)
			for i in 0..<length where at + i < count {
				let envelope = Float(sin(Double(i) / Double(length) * .pi))
				let t = Double(at + i) / 16_000
				let buzz = sin(2 * .pi * pitch * t) + 0.5 * sin(4 * .pi * pitch * t) + 0.3 * sin(6 * .pi * pitch * t)
				samples[at + i] = level * envelope * Float(buzz) / 1.8
			}
			at += length + gap
		}
		return samples
	}

	/// What the mic picks up over `mac.count` samples (from `lead` seconds in): the Mac's sound `macGain` as loud, 40 ms
	/// later and blurred a little by the room, `you` at full level from `at` seconds, and a little noise.
	static func mic(hearing mac: [Float], macGain: Float, you: (samples: [Float], at: Double)?) -> [Float] {
		let lead = Int(ComputerSound.maxLagSeconds * 16_000)
		let delay = 640  // 40 ms
		var random = SeededRandom(seed: 99)
		var mic = [Float](repeating: 0, count: mac.count - lead)
		for i in mic.indices {
			let source = lead + i - delay
			if source >= 3 {
				mic[i] = macGain * (mac[source] + mac[source - 1] + mac[source - 2] + mac[source - 3]) / 4
			}
			mic[i] += Float.random(in: -0.0005...0.0005, using: &random)
		}
		if let you {
			let start = Int(you.at * 16_000)
			for (i, sample) in you.samples.enumerated() where start + i < mic.count { mic[start + i] += sample }
		}
		return mic
	}

	@Test func audioFromAnEarlierTapIsntReadAsJustPlayed() throws {
		// One tap kept a second of sound that ended 3 s ago; the next tap (the next listen) a second ending now.
		let played = PlayedAudio()
		let tone = (0..<48_000).map { Float(sin(Double($0) * 2 * .pi * 440 / 48_000)) * 0.5 }
		for secondsAgo in [3.0, 0] {
			played.begin(sampleRate: 48_000)
			let start = HostClock.ticks(seconds: HostClock.now() - secondsAgo - 1)
			tone.withUnsafeBufferPointer { buffer in
				played.write(
					left: buffer.baseAddress!, leftStride: 1, right: buffer.baseAddress!, rightStride: 1,
					frames: tone.count, hostTime: start)
			}
		}
		let now = Date()
		let audio = try #require(played.audio(from: now.addingTimeInterval(-2.5), to: now))
		#expect(audio.count == 40_000)
		// Before the second tap began nothing is known: silence, not the first tap's sound moved up to meet it.
		#expect(ComputerSound.peakDB(Array(audio[0..<23_000])) < -60)
		#expect(ComputerSound.peakDB(Array(audio[25_000...])) > -8)
	}

	/// The played sound as `follow` takes it: the same time as the mic plus `maxLagSeconds` before.
	static func played(_ mac: [Float]) -> [Float] { mac }

	/// `mac` as the tap would have kept it, ending now, at 16 kHz.
	static func recorded(_ mac: [Float]) -> PlayedAudio {
		let played = PlayedAudio()
		played.begin(sampleRate: 16_000)
		let start = HostClock.ticks(seconds: HostClock.now() - Double(mac.count) / 16_000)
		mac.withUnsafeBufferPointer { buffer in
			played.write(
				left: buffer.baseAddress!, leftStride: 1, right: buffer.baseAddress!, rightStride: 1, frames: mac.count,
				hostTime: start)
		}
		return played
	}
}

/// The same numbers every run (SplitMix64).
struct SeededRandom: RandomNumberGenerator {
	var state: UInt64
	init(seed: UInt64) { state = seed }

	mutating func next() -> UInt64 {
		state &+= 0x9E37_79B9_7F4A_7C15
		var z = state
		z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
		z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
		return z ^ (z >> 31)
	}
}
