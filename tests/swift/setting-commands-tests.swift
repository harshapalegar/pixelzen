import Foundation
import Testing

@testable import PixelZen

/// Settings by voice, with no AI (FOUNDATION-PLAN §11): what's heard as one, and what it changes.
@Suite struct SettingCommandTests {
	@Test func pace() {
		let slower = [
			"Talk slower", "can you talk a bit slower please", "Speak more slowly.", "slow down",
			"Zen, slow down a little",
			"You're talking too fast", "read slower", "slower",
		]
		for said in slower { #expect(SettingCommand.parse(text: said) == .pace(.slower), "\(said)") }
		let faster = [
			"talk faster", "Speak a little faster, please", "speed up", "speed it up a bit", "you're talking too slow",
			"faster", "go quicker",
		]
		for said in faster { #expect(SettingCommand.parse(text: said) == .pace(.faster), "\(said)") }
		let usual = [
			"talk normally", "normal speed", "back to your normal pace", "speak at your usual speed",
			"reset your speed",
		]
		for said in usual { #expect(SettingCommand.parse(text: said) == .pace(.usual), "\(said)") }
	}

	/// Said after Zen's last words: "even slower", "a bit faster", "still too fast".
	@Test func moreOfTheSame() {
		let slower = ["even slower", "A bit slower.", "slower still", "too fast", "still too fast", "way too fast"]
		for said in slower { #expect(SettingCommand.parse(text: said) == .pace(.slower), "\(said)") }
		let faster = ["a bit faster", "Even faster!", "much faster", "a little quicker", "too slow", "still too slow"]
		for said in faster { #expect(SettingCommand.parse(text: said) == .pace(.faster), "\(said)") }
	}

	@Test func aLoneFasterAnswersWhatZenAsked() {
		for said in ["faster", "slower", "a bit faster", "even slower", "too fast", "too slow"] {
			#expect(SettingCommand.parse(text: said, isAnswering: true) == nil, "\(said)")
		}
		#expect(SettingCommand.parse(text: "talk faster", isAnswering: true) == .pace(.faster))
		#expect(SettingCommand.parse(text: "you're talking too fast", isAnswering: true) == .pace(.slower))
	}

	@Test func heyZen() {
		let on = [
			"Turn on Hey Zen", "turn hey zen on", "enable the wake word", "Start listening for Hey Zen",
			"turn on hey zan",
			"Can you turn on Hey Zen?",
		]
		for said in on { #expect(SettingCommand.parse(text: said) == .wake(true), "\(said)") }
		let off = [
			"Turn off Hey Zen.", "turn hey zen off", "disable the wake word", "stop listening for hey zen",
			"don't listen for hey zen",
		]
		for said in off { #expect(SettingCommand.parse(text: said) == .wake(false), "\(said)") }
	}

	@Test func quietForAWhile() {
		let cases: [(String, Double)] = [
			("Be quiet for an hour", 60), ("stay quiet for 30 minutes", 30), ("silent mode for half an hour", 30),
			("stop talking for two hours", 120), ("don't talk for the next hour", 60), ("go silent for 45 minutes", 45),
			("be quiet for an hour and a half", 90), ("be quiet for one and a half hours", 90),
			("be quiet for a while", 60), ("quiet for 20 min", 20), ("be quiet for a couple of hours", 120),
			("mute yourself for an hour", 60), ("Be quiet for twenty-five minutes.", 25),
		]
		for (said, minutes) in cases {
			#expect(SettingCommand.parse(text: said) == .quiet(minutes: minutes), "\(said)")
		}
		#expect(SettingCommand.parse(text: "be quiet for 99 hours") == .quiet(minutes: 720))  // at most 12 hours
	}

	@Test func quietUntilTurnedOff() {
		let said = [
			"go silent", "stay quiet", "turn on silent mode", "silent mode on", "mute yourself",
			"be quiet until I say so",
		]
		for said in said { #expect(SettingCommand.parse(text: said) == .quiet(minutes: nil), "\(said)") }
	}

	@Test func talkAgain() {
		let said = [
			"You can talk again", "talk again", "speak out loud", "turn off silent mode", "silent mode off",
			"unmute yourself",
		]
		for said in said { #expect(SettingCommand.parse(text: said) == .talkAgain, "\(said)") }
	}

	@Test func pause() {
		#expect(SettingCommand.parse(text: "pause for an hour") == .pause(minutes: 60))
		#expect(SettingCommand.parse(text: "Pause Zen for 15 minutes") == .pause(minutes: 15))
		#expect(SettingCommand.parse(text: "take a break for half an hour") == .pause(minutes: 30))
		#expect(SettingCommand.parse(text: "stop listening for 10 minutes") == .pause(minutes: 10))
	}

	/// What other parts of Zen hear first, and what isn't a setting, stay theirs.
	@Test func leavesTheRestAlone() {
		let said = [
			"be quiet", "quiet", "stop talking", "stop", "pause", "pause the music", "mute", "turn off dark mode",
			"use ChatGPT", "switch to Claude", "turn on the lights", "talk to Priya about the slides", "be quiet for",
			"stop talking for hours", "slow down the video", "turn off the wifi for an hour", "speed up the video",
			"what's the speed of light", "this video is too slow", "the music is too fast", "",
		]
		for said in said { #expect(SettingCommand.parse(text: said) == nil, "\(said)") }
		// Those stop Zen now, as before.
		#expect(Intent.isStopCommand(text: "be quiet"))
		#expect(Intent.isStopCommand(text: "stop talking"))
		#expect(Intent.engineSwitch(text: "use ChatGPT")?.0 == .chatgpt)
	}

	@Test func lengthsOfTime() {
		let cases: [(String, Double?)] = [
			("an hour", 60), ("1 hour", 60), ("hour", 60), ("the next hour", 60), ("another 10 minutes", 10),
			("90 minutes", 90), ("2 hrs", 120), ("a minute", 1), ("half an hour", 30), ("a bit", 15),
			("hours", nil), ("minutes", nil), ("0 minutes", nil), ("ever", nil), ("the music", nil),
		]
		for (said, minutes) in cases { #expect(SettingCommand.minutes(in: said) == minutes, "\(said)") }
	}

	@Test func stepsThroughTheSpeeds() {
		var config = Config()
		var speeds: [Double] = []
		for _ in 0..<4 {
			config = SettingCommand.pace(.faster).applied(to: config).config
			speeds.append(config.textToSpeech.speed)
		}
		#expect(speeds == [1.15, 1.3, 1.5, 1.5])
		#expect(SettingCommand.pace(.faster).applied(to: config).reply == "This is as fast as I go.")
		speeds = []
		for _ in 0..<6 {
			config = SettingCommand.pace(.slower).applied(to: config).config
			speeds.append(config.textToSpeech.speed)
		}
		#expect(speeds == [1.3, 1.15, 1, 0.85, 0.75, 0.75])
		#expect(SettingCommand.pace(.slower).applied(to: config).reply == "This is as slow as I go.")
		let usual = SettingCommand.pace(.usual).applied(to: config)
		#expect(usual.config.textToSpeech.speed == 1)
		#expect(usual.reply == "Back to my usual pace.")
		#expect(SettingCommand.pace(.usual).applied(to: usual.config).reply == "This is my usual pace.")
		#expect(SettingCommand.pace(.slower).applied(to: Config()).reply == "Okay, slower.")
	}

	@Test func fromBetweenTwoSteps() {
		var config = Config()
		config.textToSpeech.speed = 1.2  // as set in Settings
		#expect(SettingCommand.pace(.slower).applied(to: config).config.textToSpeech.speed == 1.15)
		#expect(SettingCommand.pace(.faster).applied(to: config).config.textToSpeech.speed == 1.3)
		#expect(VoiceSpeed.steps == VoiceSpeed.steps.sorted())
		#expect(VoiceSpeed.steps.first == VoiceSpeed.range.lowerBound)
		#expect(VoiceSpeed.steps.last == VoiceSpeed.range.upperBound)
		#expect(VoiceSpeed.steps.contains(VoiceSpeed.normal))
	}

	@Test func heyZenOnAndOff() {
		let on = SettingCommand.wake(true).applied(to: Config())
		#expect(on.config.wake.isEnabled)
		#expect(on.config.wake.hasOffered)  // no "New · Hey Zen" card for it later
		#expect(on.reply == "Hey Zen's on.")
		#expect(SettingCommand.wake(true).applied(to: on.config).reply == "Hey Zen's already on.")
		let off = SettingCommand.wake(false).applied(to: on.config)
		#expect(!off.config.wake.isEnabled)
		#expect(off.reply == "Hey Zen's off.")
		#expect(SettingCommand.wake(false).applied(to: off.config).reply == "Hey Zen's already off.")
	}

	@Test func quietForAnHourThenTalkingAgain() {
		let now = Date(timeIntervalSince1970: 1_800_000_000)
		let quiet = SettingCommand.quiet(minutes: 60).applied(to: Config(), now: now)
		#expect(quiet.config.isSilentMode)
		#expect(quiet.config.silentModeUntil == now.addingTimeInterval(3600))
		#expect(quiet.reply.hasPrefix("Quiet until "))
		let again = SettingCommand.talkAgain.applied(to: quiet.config)
		#expect(!again.config.isSilentMode)
		#expect(again.config.silentModeUntil == nil)
		#expect(again.reply == "Okay, I'll talk again.")
		#expect(SettingCommand.talkAgain.applied(to: Config()).reply == "Silent mode's already off.")
	}

	@Test func quietUntilTurnedOffDropsAnEarlierTime() {
		let timed = SettingCommand.quiet(minutes: 30).applied(to: Config()).config
		let open = SettingCommand.quiet(minutes: nil).applied(to: timed)
		#expect(open.config.isSilentMode)
		#expect(open.config.silentModeUntil == nil)
		#expect(open.reply == "Silent mode's on.")
		#expect(SettingCommand.quiet(minutes: nil).applied(to: open.config).reply == "Silent mode's already on.")
	}

	@Test func theQuietTimeIsKeptInTheConfig() throws {
		var config = Config()
		config.isSilentMode = true
		config.silentModeUntil = Date(timeIntervalSince1970: 1_800_000_000)
		#expect(try Config.decoded(data: JSONEncoder().encode(config)) == config)
		#expect(try Config.decoded(data: Data("{}".utf8)).silentModeUntil == nil)
	}

	@Test func aPauseChangesNoSetting() {
		let pause = SettingCommand.pause(minutes: 60).applied(to: Config())
		#expect(pause.config == Config())
		#expect(pause.reply.isEmpty)
	}

	/// The log's "setting: …" lines, which Scripts/settings-voice-test.sh reads.
	@Test func inTheLog() {
		#expect("\(SettingCommand.pace(.slower))" == "pace slower")
		#expect("\(SettingCommand.pace(.usual))" == "pace usual")
		#expect("\(SettingCommand.wake(true))" == "wake on")
		#expect("\(SettingCommand.wake(false))" == "wake off")
		#expect("\(SettingCommand.quiet(minutes: 90))" == "quiet 90 min")
		#expect("\(SettingCommand.quiet(minutes: nil))" == "quiet until turned off")
		#expect("\(SettingCommand.talkAgain)" == "talk again")
		#expect("\(SettingCommand.pause(minutes: 1))" == "pause 1 min")
	}
}
