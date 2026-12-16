import AVFoundation
import FluidAudio
import Foundation
import Testing

@testable import PixelZen

/// One speed for both voices, 0.75× to 1.5× (FOUNDATION-PLAN §11): where it's kept, and what the macOS voice makes of it.
@Suite struct VoiceSpeedTests {
	@Test func aSpeedChosenForKokoroCarriesOver() throws {
		let stored = #"{"textToSpeech": {"provider": "kokoro", "kokoro": {"speed": 1.2, "voice": "af_bella"}}}"#
		let config = try Config.decoded(data: Data(stored.utf8))
		#expect(config.textToSpeech.speed == 1.2)
		#expect(config.textToSpeech.kokoro.voice == "af_bella")
	}

	@Test func theNewPlaceWinsOverTheOld() throws {
		let stored = #"{"textToSpeech": {"speed": 0.8, "kokoro": {"speed": 1.2}}}"#
		#expect(try Config.decoded(data: Data(stored.utf8)).textToSpeech.speed == 0.8)
	}

	@Test func normalWhenNoneWasChosen() throws {
		#expect(Config().textToSpeech.speed == 1)
		#expect(try Config.decoded(data: Data("{}".utf8)).textToSpeech.speed == 1)
		#expect(
			try Config.decoded(data: Data(#"{"textToSpeech": {"provider": "system"}}"#.utf8)).textToSpeech.speed == 1)
	}

	@Test func aHandEditedSpeedComesBackInRange() throws {
		for (stored, expected) in [(3.0, 1.5), (0.2, 0.75), (1.5, 1.5), (0.75, 0.75), (-1.0, 0.75), (1.0, 1.0)] {
			let data = try JSONSerialization.data(withJSONObject: ["textToSpeech": ["speed": stored]])
			#expect(try Config.decoded(data: data).textToSpeech.speed == expected)
		}
		let old = try JSONSerialization.data(withJSONObject: ["textToSpeech": ["kokoro": ["speed": 2.0]]])
		#expect(try Config.decoded(data: old).textToSpeech.speed == 1.5)
		#expect(VoiceSpeed.clamped(.nan) == 1)
		#expect(VoiceSpeed.clamped(.infinity) == 1)
	}

	@Test func aSpeedThatIsNotANumberResetsOnlyItself() throws {
		let stored = #"{"isSilentMode": true, "textToSpeech": {"speed": "fast", "provider": "system"}}"#
		let read = try Config.read(data: Data(stored.utf8))
		#expect(read.config.textToSpeech.speed == 1)
		#expect(read.config.textToSpeech.provider == .system)
		#expect(read.config.isSilentMode)
		#expect(read.reset == ["textToSpeech.speed"])
	}

	@Test func itsKeptForBothVoicesNotUnderKokoro() throws {
		var config = Config()
		config.textToSpeech.speed = 1.25
		let data = try JSONEncoder().encode(config)
		#expect(try Config.decoded(data: data) == config)
		let stored = try JSONSerialization.jsonObject(with: data) as? [String: Any]
		let voice = stored?["textToSpeech"] as? [String: Any]
		#expect(voice?["speed"] as? Double == 1.25)
		#expect((voice?["kokoro"] as? [String: Any])?["speed"] == nil)
	}

	@Test func theDevHookSetsIt() {
		let patched = DevConfigPatch.apply(json: #"{"textToSpeech": {"speed": 1.5}}"#, to: Config())
		#expect(patched?.textToSpeech.speed == 1.5)
		#expect(patched?.textToSpeech.provider == .kokoro)
	}

	@Test func labels() {
		#expect(VoiceSpeed.label(1) == "1×")
		#expect(VoiceSpeed.label(0.75) == "0.75×")
		#expect(VoiceSpeed.label(0.9) == "0.9×")
		#expect(VoiceSpeed.label(1.1500000000000001) == "1.15×")
		#expect(VoiceSpeed.label(1.5) == "1.5×")
	}

	@Test func theSliderStopsOnCleanSteps() {
		#expect(ValueSlider.stepped(1.1500000000000001, step: 0.05) == 1.15)
		#expect(ValueSlider.stepped(0.7712, step: 0.05) == 0.75)
		#expect(ValueSlider.stepped(1.4999, step: 0.05) == 1.5)
		#expect(ValueSlider.stepped(0.33, step: 0) == 0.33)
		for step in 15...30 {
			#expect(ValueSlider.stepped(Double(step) * 0.05, step: 0.05) == Double(step * 5) / 100)
		}
	}

	@Test func theMacVoiceKeepsItsPaceAtOne() {
		#expect(SystemTextToSpeech.rate(speed: 1) == 0.52)
	}

	@Test func theMacVoiceTakesTheNearestStepHeard() {
		#expect(SystemTextToSpeech.rate(speed: 0.75) == 0.34)  // heard as 0.77×
		#expect(SystemTextToSpeech.rate(speed: 1.25) == 0.56)  // 1.26×
		#expect(SystemTextToSpeech.rate(speed: 1.5) == 0.605)  // 1.48×
		#expect(SystemTextToSpeech.rate(speed: 9) == 0.605)
		#expect(SystemTextToSpeech.rate(speed: 0) == 0.34)
	}

	@Test func theMacVoiceNeverSlowsAsTheSpeedRises() {
		var previous: Float = 0
		for step in 15...30 {
			let rate = SystemTextToSpeech.rate(speed: Double(step) * 0.05)
			#expect(rate >= previous)
			previous = rate
		}
		let allowed = AVSpeechUtteranceMinimumSpeechRate...AVSpeechUtteranceMaximumSpeechRate
		#expect(SystemTextToSpeech.heardSpeeds.allSatisfy { allowed.contains($0.rate) })
		#expect(SystemTextToSpeech.heardSpeeds.map(\.speed) == SystemTextToSpeech.heardSpeeds.map(\.speed).sorted())
	}
}

/// Kokoro's sound lengths at a speed (Scripts/patches/fluidaudio-kokoro-speed.patch): rounded each on its own, most of
/// them (1 to 4 frames) ignored a speed like 1.25; with the remainder carried, the whole scales with the speed.
@Suite struct KokoroSpeedRoundingTests {
	/// Lengths in frames as PostAlbert gives them at 1×, from a sentence of Zen's.
	let lengths: [Float] = [
		2.1, 3.4, 1.8, 2.0, 4.6, 1.2, 2.9, 2.2, 6.3, 1.9, 2.4, 3.1, 1.6, 2.0, 2.0, 5.2, 1.1, 2.6, 3.8, 2.3,
	]

	@Test func atOneTheRoundingIsKokorosOwn() {
		let values: [Float] = [0.2, 0.5, 1.4, 1.5, 2.5, 3.49, 2500]
		#expect(KokoroAneDurations.frames(values, speed: 1) == [1, 1, 1, 2, 3, 3, 2000])
		#expect(KokoroAneDurations.frames(lengths, speed: 1) == lengths.map { max(1, Int32($0.rounded())) })
	}

	@Test func theWholeScalesWithTheSpeed() {
		let atOne = lengths.reduce(0, +)
		for speed: Float in [0.75, 0.8, 0.9, 1.1, 1.2, 1.25, 1.3, 1.4, 1.5] {
			let frames = KokoroAneDurations.frames(lengths.map { $0 / speed }, speed: speed)
			let total = Float(frames.reduce(0, +))
			#expect(abs(total - atOne / speed) <= 1, "at \(speed)×: \(total) frames, \(atOne / speed) wanted")
		}
	}

	@Test func roundedOnTheirOwnTheyIgnored1point25() {
		// What it fixes: twenty 2-frame sounds stayed 2 frames each at 1.25×.
		let twos = [Float](repeating: 2, count: 20).map { $0 / 1.25 }
		#expect(twos.map { Int32($0.rounded()) }.reduce(0, +) == 40)
		#expect(KokoroAneDurations.frames(twos, speed: 1.25).reduce(0, +) == 32)
	}

	@Test func eachSoundStaysWithinAFrameOfItsOwnLength() {
		for speed: Float in [0.75, 1.25, 1.5] {
			let values = lengths.map { $0 / speed }
			let frames = KokoroAneDurations.frames(values, speed: speed)
			for (value, frame) in zip(values, frames) {
				#expect(frame >= 1)
				#expect(abs(Float(frame) - max(1, value)) <= 1)
			}
		}
	}

	@Test func manyTinySoundsDontEatALongOne() {
		// Each is at least a frame; what that adds isn't taken back from the long sound after them.
		let values = [Float](repeating: 0.3, count: 10) + [4]
		let frames = KokoroAneDurations.frames(values, speed: 1.5)
		#expect(frames.prefix(10).allSatisfy { $0 == 1 })
		#expect(frames.last == 4 || frames.last == 3)
	}
}
