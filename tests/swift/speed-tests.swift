import Foundation
import Testing

@testable import PixelZen

/// The speed plan's app pieces (docs/zen/SPEED-PLAN.md): ending hands-free turns, talking over Zen, turn timing.
@Suite struct EndOfSpeechTests {
	@Test func aFinishedSentenceEndsAfterTheChosenPause() {
		#expect(EndOfSpeech.pause(transcript: "Turn the volume up.", base: 0.8) == 0.8)
		#expect(EndOfSpeech.pause(transcript: "Turn the volume up.", base: 0.8, isPunctuated: true) == 0.8)
		#expect(!EndOfSpeech.isDone(hasHeardSpeech: true, silence: 0.7, transcript: "Open Safari", base: 0.8))
		#expect(EndOfSpeech.isDone(hasHeardSpeech: true, silence: 0.8, transcript: "Open Safari", base: 0.8))
		#expect(
			EndOfSpeech.isDone(
				hasHeardSpeech: true, silence: 0.8, transcript: "Open Safari.", base: 0.8, isPunctuated: true))
	}

	@Test(arguments: ["Find flights to Bangalore and", "Can you um", "Book a table for", "Remind me to call,"])
	func trailingOffWaitsLonger(transcript: String) {
		#expect(EndOfSpeech.pause(transcript: transcript, base: 0.8) == Constants.midThoughtPauseSeconds)
		#expect(!EndOfSpeech.isDone(hasHeardSpeech: true, silence: 1.6, transcript: transcript, base: 0.8))
		#expect(EndOfSpeech.isDone(hasHeardSpeech: true, silence: 2.4, transcript: transcript, base: 0.8))
	}

	@Test func aRelaxedPauseStaysLongerThanTheMidThoughtMinimum() {
		#expect(EndOfSpeech.pause(transcript: "and", base: 1.5) == 3.0)
	}

	/// Follow-ups that went to the AI half-said (zen.log, 27–30 Nov): Parakeet gave none of them closing punctuation.
	@Test(arguments: [
		"Oh that's great. Can you open uh YouTube and play me uh the music I was playing prior to uh this",
		"Uh for me, uh chose Arsha Profile in Netflix and a starred Brooklyn 9-9 show where I left it from",
		"I can see the connection is given to for the Chrome and everything, but you are not able to access it, so what",
	])
	func wordsStoppedMidSentenceWaitLonger(transcript: String) {
		#expect(
			EndOfSpeech.pause(transcript: transcript, base: 0.8, isPunctuated: true) >= Constants.unfinishedPauseSeconds
		)
		#expect(
			!EndOfSpeech.isDone(
				hasHeardSpeech: true, silence: 0.9, transcript: transcript, base: 0.8, isPunctuated: true))
		// Apple's live preview punctuates too loosely to tell: it keeps the short pause.
		#expect(EndOfSpeech.pause(transcript: transcript, base: 0.8) == 0.8)
	}

	@Test(arguments: [
		"Uh can you uh clear my Netflix stats and can", "Hey it's going well. Can you open Netflix and start um",
	])
	func wordsLeftOpenWaitTheLongest(transcript: String) {
		#expect(
			EndOfSpeech.pause(transcript: transcript, base: 0.8, isPunctuated: true) == Constants.midThoughtPauseSeconds
		)
	}

	@Test(arguments: [
		"Yes, you can.", "Where is it?", "What time is it?", "Okay, thank you.", "Battery.",
		// A question or an exclamation ends on any word (live check, 4 Dec: the first waited 2.8 s).
		"Can you open my calendar and tell me what my next meeting is?", "What can you help me with?",
		"What's going on?", "Turn it on!",
	])
	func finishedAnswersStillGoQuickly(transcript: String) {
		#expect(EndOfSpeech.pause(transcript: transcript, base: 0.8, isPunctuated: true) == 0.8)
	}

	@Test func aWordLeftLastByAPauseStillWaitsWithAFullStop() {
		// "for", "to", "is"… end a sentence mostly as a question; with a full stop, a pause more likely left them last.
		#expect(
			EndOfSpeech.pause(transcript: "Book a table for.", base: 0.8, isPunctuated: true)
				== Constants.midThoughtPauseSeconds)
		#expect(!EndOfSpeech.isComplete(transcript: "Set a reminder to."))
		#expect(EndOfSpeech.isComplete(transcript: "Tell me what my next meeting is?"))
		// Apple's live preview puts "?" on too loosely to count.
		#expect(
			EndOfSpeech.pause(transcript: "Tell me what my next meeting is?", base: 0.8)
				== Constants.midThoughtPauseSeconds)
		// Words never last in a sentence, whatever the punctuation.
		#expect(
			EndOfSpeech.pause(transcript: "Play the?", base: 0.8, isPunctuated: true)
				== Constants.midThoughtPauseSeconds)
	}

	@Test func theEarlyStartNeedsAFinishedSentence() {
		#expect(EndOfSpeech.isComplete(transcript: "Uh can you uh clear my Netflix stats?"))
		#expect(!EndOfSpeech.isComplete(transcript: "Uh can you uh clear my Netflix stats and can"))
		#expect(!EndOfSpeech.isComplete(transcript: "Can you open YouTube and play me uh..."))
	}

	@Test func nothingSaidNeverEnds() {
		#expect(!EndOfSpeech.isDone(hasHeardSpeech: false, silence: 30, transcript: "", base: 0.8))
	}
}

/// Zen's own voice in the mic (docs/zen/CUT-OFF-PLAN.md): the 1 Dec cut-ins with the lid closed and a headset's mic.
@Suite struct EchoTests {
	let said =
		"Your main ultrawide screen still has Claude in Safari with your Film Studies model answers. The second screen has T3 Code building the PixelZen video."

	@Test(arguments: [
		"Your main culture.",  // 1 Dec 10:03, cut short and misheard
		// Parakeet on Kokoro's voice for this sentence, band-limited, quieter, with room noise: the first 1–1.5 s.
		"Your main ultimate.", "Your main ultraweight.", "Your main ultra lights.", "Your main ultra wide screen.",
		"Your main ultrawide screen still has",
		"still has Claude in Safari with your film",
		"The second screen has T3 code",
		"Safari.",
	])
	func zensOwnWordsAreAnEcho(heard: String) {
		#expect(BargeIn.verdict(heard: heard, zenSaid: said) == .echo)
	}

	@Test(arguments: [
		"Stop.", "Wait, wait.", "Make it shorter.", "No, I meant the second screen", "I didn't hear you.",
		"What about my email?", "Thanks, that's enough.",
	])
	func yourWordsAreYou(heard: String) {
		#expect(BargeIn.verdict(heard: heard, zenSaid: said) == .you)
	}

	@Test func aStopWordZenDidNotSayIsYouEvenAmongItsWords() {
		#expect(BargeIn.verdict(heard: "your main ultrawide stop", zenSaid: said) == .you)
		// Zen's own "thanks" coming back isn't you.
		#expect(BargeIn.verdict(heard: "Thanks for waiting.", zenSaid: "Thanks for waiting. Here it is.") == .echo)
	}

	@Test func theNextRepliesEchoIsCaughtToo() {
		let said = "On your second screen, T3 Code is making your PixelZen video called Zen test night."
		#expect(BargeIn.verdict(heard: "On your second screen.", zenSaid: said) == .echo)
	}

	/// "Okay" or "mm-hmm" while Zen talks is someone listening, and one stray word is no request: Zen carries on.
	@Test(arguments: ["Okay.", "Mm-hmm.", "Yeah, okay.", "Uh huh.", "Hmm.", "Sure.", "Hello.", "Television."])
	func listeningIsNotACutIn(heard: String) {
		#expect(BargeIn.verdict(heard: heard, zenSaid: said) == .brief)
	}

	@Test func aRealCutInStillStopsZen() {
		#expect(BargeIn.verdict(heard: "Okay, stop.", zenSaid: said) == .you)
		#expect(BargeIn.verdict(heard: "No.", zenSaid: said) == .you)
		#expect(BargeIn.verdict(heard: "Check my emails.", zenSaid: said) == .you)
		#expect(BargeIn.verdict(heard: "Check you.", zenSaid: said) == .you)
		#expect(BargeIn.verdict(heard: "Okay, but what about the second screen?", zenSaid: said) == .you)
		// Mostly Zen's words with an "okay" from you: still Zen's voice.
		#expect(BargeIn.verdict(heard: "okay the second screen has T3 code", zenSaid: said) == .echo)
	}

	@Test func aWordCutShortAtTheClipsEdgeIsZens() {
		// 1 Dec 18:25: Zen began "I can find files on your Mac…", the headset's mic gave "I can't.", and Zen stopped to
		// answer its own voice.
		let said = "I can find files on your Mac, summarize PDFs, compare products, or organize your downloads."
		#expect(BargeIn.verdict(heard: "I can't.", zenSaid: said) == .echo)
		#expect(BargeIn.verdict(heard: "Summarize PDF", zenSaid: said) == .echo)
		// Your own words still stop it: a different word, or a stop word that's a letter off one of Zen's.
		#expect(BargeIn.verdict(heard: "I want.", zenSaid: said) == .you)
		#expect(BargeIn.verdict(heard: "Wait.", zenSaid: "Thanks for waiting, here it is.") == .you)
		#expect(BargeIn.verdict(heard: "Cancel that.", zenSaid: said) == .you)
	}

	@Test func noWordsIsNothing() {
		#expect(BargeIn.verdict(heard: "", zenSaid: said) == .nothing)
		#expect(BargeIn.verdict(heard: " . ", zenSaid: said) == .nothing)
	}

	@Test func zensWordsComeOffTheFrontOfWhatYouSaid() {
		#expect(
			BargeIn.strippingEcho(from: "Your main culture. I didn't hear you. Can you continue?", zenSaid: said)
				== "I didn't hear you. Can you continue?")
		#expect(BargeIn.strippingEcho(from: "Your main culture.", zenSaid: said).isEmpty)
		#expect(BargeIn.strippingEcho(from: "Make it shorter.", zenSaid: said) == "Make it shorter.")
		// Your "yes" isn't Zen's voice: it stays.
		#expect(BargeIn.strippingEcho(from: "Yes.", zenSaid: said) == "Yes.")
		#expect(BargeIn.strippingEcho(from: "Your main culture. Yes.", zenSaid: said) == "Yes.")
	}

	@Test func nearMissesMatchButDifferentWordsDont() {
		#expect(BargeIn.isNear("ultrawide", "ultrawides"))
		#expect(BargeIn.isNear("safari", "safary"))
		#expect(!BargeIn.isNear("culture", "ultrawide"))
		#expect(!BargeIn.isNear("can", "man"))
	}
}

@Suite struct BargeInTests {
	@Test func aSoundDipsZenAndSpeechTakesOver() {
		#expect(BargeIn.step(speechChunks: 0, isDipped: false, dippedFor: 0) == .none)
		#expect(BargeIn.step(speechChunks: 1, isDipped: false, dippedFor: 0) == .dip)
		#expect(BargeIn.step(speechChunks: 1, isDipped: true, dippedFor: 0.2) == .none)
		#expect(BargeIn.step(speechChunks: 2, isDipped: true, dippedFor: 0.5) == .takeOver)
	}

	@Test func aShortSoundIsCheckedOnceItsOver() {
		#expect(BargeIn.step(speechChunks: 0, isDipped: true, dippedFor: 0.3) == .none)
		#expect(BargeIn.step(speechChunks: 0, isDipped: true, dippedFor: BargeIn.dipSeconds) == .checkShort)
	}

	@Test(arguments: ["Stop.", "wait", "Hold on", "Zen, stop", "no no", "shh"])
	func stopWordsStopZen(text: String) {
		#expect(BargeIn.isStopWord(text))
	}

	@Test(arguments: ["Mm-hmm.", "yeah", "okay", "right", "", "Stop the music and open Notes please"])
	func backchannelsLetZenCarryOn(text: String) {
		#expect(!BargeIn.isStopWord(text))
	}

	@Test func onlyHeadphonesAndAnOpenLidListenWhileZenSpeaks() {
		#expect(BargeInMic.isUsable(output: .bluetoothHeadset, hasBuiltInMic: true, isLidClosed: false))
		#expect(BargeInMic.isUsable(output: .builtInHeadphones, hasBuiltInMic: true, isLidClosed: false))
		#expect(!BargeInMic.isUsable(output: .other, hasBuiltInMic: true, isLidClosed: false))
		#expect(!BargeInMic.isUsable(output: .bluetoothHeadset, hasBuiltInMic: true, isLidClosed: true))
		#expect(!BargeInMic.isUsable(output: .bluetoothHeadset, hasBuiltInMic: false, isLidClosed: false))
	}
}

/// The sound a request goes out with starts the Mac's sound output, which can take a while.
@Suite struct ChimeTests {
	@Test func aChimeNeverHoldsUpWhatItIsFor() async {
		let start = ContinuousClock.now
		let (chime, isMain) = await withCheckedContinuation { continuation in
			Chime.sent.play { chime in
				Thread.sleep(forTimeInterval: 0.3)  // an output that takes its time
				continuation.resume(returning: (chime, Thread.isMainThread))
			}
			#expect(ContinuousClock.now - start < .milliseconds(200))
		}
		#expect(chime == .sent)
		#expect(!isMain)
	}

	@Test(arguments: [Chime.sent, .awake, .done])
	func everyChimeIsOneOfTheMacsSounds(chime: Chime) {
		#expect(FileManager.default.fileExists(atPath: "/System/Library/Sounds/\(chime.rawValue).aiff"))
	}
}

/// Silero's readings come a moment after the sound: what was heard before a listen isn't part of it.
@Suite struct VoiceActivityTests {
	/// Holds Silero's readings until it's opened.
	private actor Gate {
		private(set) var waiting = 0
		private var isOpen = false
		private var waiters: [CheckedContinuation<Void, Never>] = []

		func pass() async {
			waiting += 1
			guard !isOpen else { return }
			await withCheckedContinuation { waiters.append($0) }
		}

		func open() {
			isOpen = true
			for waiter in waiters { waiter.resume() }
			waiters = []
		}
	}

	/// One chunk of loud sound.
	private var chunk: Data {
		let samples = Int(VoiceActivity.chunkSeconds * Constants.micSampleRate)
		return Data((0..<samples).flatMap { i -> [UInt8] in [0, i % 2 == 0 ? 0x20 : 0xE0] })
	}

	@MainActor private func wait(until isDone: () async -> Bool) async throws {
		for _ in 0..<400 {
			if await isDone() { return }
			try await Task.sleep(nanoseconds: 5_000_000)
		}
		Issue.record("timed out")
	}

	@Test @MainActor func aReadingFromBeforeAResetIsntSpeechInTheNewListen() async throws {
		let gate = Gate()
		let voice = VoiceActivity(
			silero: { _, state in
				await gate.pass()
				return (0.9, state)
			}, isReady: { true })
		var readings = 0
		voice.onReading = { _ in readings += 1 }

		voice.feed(pcm: chunk)
		try await wait { await gate.waiting == 1 }  // Silero is on it
		voice.reset()  // a new listen begins
		await gate.open()  // and only now the reading comes
		// The new listen's own sound, after it: one reading, not two.
		voice.feed(pcm: chunk)
		try await wait { readings > 0 }
		#expect(readings == 1)
		#expect(voice.speechChunks == 1)
		#expect(voice.speechSeconds == VoiceActivity.chunkSeconds)
	}

	@Test @MainActor func everySoundSinceTheLastOfSeveralResetsCounts() async throws {
		let voice = VoiceActivity(silero: { _, state in (0.9, state) }, isReady: { true })
		voice.feed(pcm: chunk)
		voice.reset()
		voice.reset()
		for _ in 0..<3 { voice.feed(pcm: chunk) }
		try await wait { voice.speechChunks == 3 }
		#expect(voice.hasHeardSpeech && voice.isSpeech)
		voice.reset()
		#expect(!voice.hasHeardSpeech && voice.speechChunks == 0 && voice.speechSeconds == 0)
	}
}

@Suite struct ReplyVoiceTests {
	@Test func aReplyStoppedWhileBeingWrittenIsShownOnceWithoutBeingSaid() {
		var replies = ReplyVoice()
		#expect(!replies.isSilenced(seq: 4))
		replies.silenced(seq: 4)
		#expect(replies.isSilenced(seq: 4))  // its next sentences aren't said
		#expect(!replies.isSilenced(seq: 5))  // another reply is
		let first = replies.shown(seq: 4)
		let again = replies.shown(seq: 4)
		#expect(first && !again)
		#expect(!replies.isSilenced(seq: 4))
		let other = replies.shown(seq: 5)
		#expect(!other)
	}

	@Test func repliesThatNeverFinishAreForgotten() {
		var replies = ReplyVoice()
		for seq in 1...200 { replies.silenced(seq: seq) }
		#expect(!replies.isSilenced(seq: 1) && replies.isSilenced(seq: 200) && replies.isSilenced(seq: 151))
	}
}

/// A brain that keeps stopping is paused rather than restarted for ever.
@Suite struct BrainRestartTests {
	@Test func oneThatStopsSoonAfterStartingCountsHoweverReadyItWas() {
		var count = 0
		for _ in 0..<Constants.maxBrainRestarts { count = BrainBridge.restarts(before: count, ranFor: 2) }
		#expect(count == Constants.maxBrainRestarts)
	}

	@Test func oneThatRanAWhileStartsTheCountAgain() {
		#expect(BrainBridge.restarts(before: 4, ranFor: Constants.brainSteadySeconds) == 1)
		#expect(BrainBridge.restarts(before: 4, ranFor: Constants.brainSteadySeconds - 1) == 5)
		#expect(BrainBridge.restarts(before: 2, ranFor: -30) == 3)  // the clock stepped back
	}
}

@Suite struct SpeechProgressTests {
	let parts = ["Flights start at 300 dollars.", "The cheapest is on Friday.", "Want me to book it?"]

	@Test func aPartMostlyPlayedCountsAsHeard() {
		let progress = Speaker.Progress.of(parts: parts, finished: 0, isNextHeard: true)
		#expect(progress.heard == "Flights start at 300 dollars.")
		#expect(progress.unheard == "The cheapest is on Friday. Want me to book it?")
	}

	/// 1 Dec: cut off a second into its first sentence, Zen told the AI it had been heard, and "go on" skipped it.
	@Test func aPartCutOffEarlyIsUnheardAndSaidAgain() {
		let progress = Speaker.Progress.of(parts: parts, finished: 1, isNextHeard: false)
		#expect(progress.heard == "Flights start at 300 dollars.")
		#expect(progress.unheard == "The cheapest is on Friday. Want me to book it?")
	}

	@Test func nothingPlayedYetIsAllUnheard() {
		let progress = Speaker.Progress.of(parts: parts, finished: 0, isNextHeard: false)
		#expect(progress.heard.isEmpty)
		#expect(progress.unheard.hasPrefix("Flights"))
		#expect(Speaker.Progress.of(parts: parts, finished: 3, isNextHeard: true).unheard.isEmpty)
	}

	@Test func aFeedKeepsWhatItWasGivenAndIgnoresLateAdditions() {
		let feed = SpeechFeed()
		feed.add("One.")
		feed.add("   ")
		feed.add("Two.")
		feed.finish()
		feed.add("Three.")
		#expect(feed.texts == ["One.", "Two."])
		#expect(feed.isFinished)
	}
}

@Suite struct CutInIntentTests {
	@Test(arguments: [
		"Say that again", "repeat that", "Sorry, what did you say?", "Come again?", "pardon", "What?", "Sorry?",
		"I didn't hear you.", "Sorry, I couldn't hear that", "What was that?",
	])
	func repeats(text: String) {
		#expect(Intent.isRepeatCommand(text: text))
	}

	@Test(arguments: [
		"Go on.", "continue", "OK, carry on", "keep going please", "Yeah go ahead", "Continue, continue.",
		"Can you continue?", "I didn't hear you. Can you continue?", "You can go on", "Please continue",
	])
	func continues(text: String) {
		#expect(Intent.isContinueCommand(text: text))
	}

	@Test(arguments: [
		"Go on to the next slide in Keynote", "repeat the reminder every day", "Continue the download",
		"What is the weather?", "I didn't hear the alarm this morning", "Can you continue the video?",
	])
	func requestsStayRequests(text: String) {
		#expect(!Intent.isRepeatCommand(text: text))
		#expect(!Intent.isContinueCommand(text: text))
	}
}

@Suite struct TurnTimingTests {
	@Test func eachStageIsTimedFromTheOneBefore() {
		let start = Date(timeIntervalSince1970: 1000)
		var timing = TurnTiming(seq: 7, engine: "chatgpt", mode: "followUp")
		timing.mark(.spoke, at: start)
		timing.mark(.ended, at: start.addingTimeInterval(0.8))
		timing.mark(.transcribed, at: start.addingTimeInterval(0.92))
		timing.mark(.sent, at: start.addingTimeInterval(0.93))
		timing.mark(.started, at: start.addingTimeInterval(0.95))
		timing.mark(.firstText, at: start.addingTimeInterval(3.35))
		timing.mark(.firstSentence, at: start.addingTimeInterval(3.5))
		timing.mark(.firstSound, at: start.addingTimeInterval(3.75))
		timing.mark(.reply, at: start.addingTimeInterval(3.9))
		timing.mark(.spoke, at: start.addingTimeInterval(9))  // only the first counts
		#expect(
			timing.summary
				== "turn 7 [chatgpt · followUp]: pause 0.80 · stt 0.12 · send 0.01 · engine 0.02 · first word 2.40 · "
				+ "first sentence 0.15 · reply 2.97 · voice 0.25 · total 3.75")
	}

	@Test func aTypedRequestWithoutSpeechReportsWhatItHas() {
		let start = Date(timeIntervalSince1970: 1000)
		var timing = TurnTiming(seq: 2, engine: "claude", mode: "typed")
		timing.mark(.sent, at: start)
		timing.mark(.reply, at: start.addingTimeInterval(1.5))
		#expect(timing.summary == "turn 2 [claude · typed]: reply 1.50")
	}
}

@Suite struct SpeedConfigTests {
	@Test func hearingYouStopIsQuickByDefaultAndAnOldPauseIsLeftBehind() throws {
		#expect(Config().pauseBeforeSending == 0.8)
		#expect(Config().isInterruptByVoiceEnabled)
		let stored = try JSONSerialization.data(withJSONObject: ["sendAfterPauseSeconds": 5.0])
		let config = try Config.decoded(data: stored)
		#expect(config.pauseBeforeSending == 0.8)
	}
}

@Suite struct QuickCommandTests {
	let apps: [String: URL] = [
		"notes": URL(fileURLWithPath: "/System/Applications/Notes.app"),
		"safari": URL(fileURLWithPath: "/Applications/Safari.app"),
	]
	func parse(_ text: String, isAnswering: Bool = false, isHandsFree: Bool = false) -> QuickCommand? {
		QuickCommand.parse(text: text, isAnswering: isAnswering, isHandsFree: isHandsFree, findApp: { apps[$0] })
	}

	@Test func volume() {
		#expect(parse("Zen, can you increase the volume a bit?") == .volume(.up))
		#expect(parse("Turn the volume up please") == .volume(.up))
		#expect(parse("louder") == .volume(.up))
		#expect(parse("Turn it down. Volume down!") == nil)
		#expect(parse("lower the volume") == .volume(.down))
		#expect(parse("Set the volume to 30 percent") == .volume(.to(30)))
		#expect(parse("volume 150") == .volume(.to(100)))
		#expect(parse("Mute") == .volume(.mute))
		#expect(parse("unmute the sound") == .volume(.unmute))
	}

	@Test func media() {
		#expect(parse("Pause the music.") == .media(.pause))
		#expect(parse("Stop the music") == .media(.pause))
		#expect(parse("play") == .media(.play))
		#expect(parse("Resume the video") == .media(.play))
		#expect(parse("play pause") == .media(.playPause))
		#expect(parse("Next song") == .media(.next))
		#expect(parse("skip this track") == .media(.next))
		#expect(parse("next one") == .media(.next))
		#expect(parse("previous track") == .media(.previous))
		#expect(parse("go back a song") == .media(.previous))
		#expect(parse("last song") == .media(.previous))
	}

	@Test(arguments: [
		"Skip", "Next", "Next one", "skip this one", "Previous", "Play", "Pause", "Resume", "play pause",
		"the next one",
	])
	func anAnswerIsNotForTheMusic(text: String) {
		#expect(parse(text, isAnswering: true) == nil)
	}

	@Test func namingTheMusicIsAlwaysForTheMusic() {
		#expect(parse("Pause the music", isAnswering: true) == .media(.pause))
		#expect(parse("stop the music", isAnswering: true) == .media(.pause))
		#expect(parse("next song", isAnswering: true) == .media(.next))
		#expect(parse("play the next track", isAnswering: true) == .media(.next))
		#expect(parse("previous video", isAnswering: true) == .media(.previous))
		// And everything else is done as ever.
		#expect(parse("Volume up", isAnswering: true) == .volume(.up))
		#expect(parse("Open Notes", isAnswering: true) == .openApp(name: "Notes", url: apps["notes"]!))
	}

	@Test(arguments: [
		"Skip", "Next", "Next one", "skip this one", "Previous", "Play", "Pause", "Resume", "play pause",
		"the next one", "play the next",
	])
	func handsFreeBareMediaWordsDoNotFireMediaKeys(text: String) {
		#expect(parse(text, isHandsFree: true) == nil)
	}

	@Test func handsFreeRequiresNounWhileHeldKeepsBareMediaWords() {
		// Held ⌥ keeps bare words working.
		#expect(parse("skip", isHandsFree: false) == .media(.next))
		#expect(parse("next", isHandsFree: false) == .media(.next))
		#expect(parse("pause", isHandsFree: false) == .media(.pause))
		#expect(parse("play", isHandsFree: false) == .media(.play))
		// Hands-free (wake word / follow-up) still accepts named media commands.
		#expect(parse("skip this song", isHandsFree: true) == .media(.next))
		#expect(parse("next track", isHandsFree: true) == .media(.next))
		#expect(parse("pause the music", isHandsFree: true) == .media(.pause))
		#expect(parse("stop the music", isHandsFree: true) == .media(.pause))
		#expect(parse("play the music", isHandsFree: true) == .media(.play))
		#expect(parse("resume the video", isHandsFree: true) == .media(.play))
		#expect(parse("previous track", isHandsFree: true) == .media(.previous))
		// Other quick commands stay unaffected on hands-free turns.
		#expect(parse("Volume up", isHandsFree: true) == .volume(.up))
		#expect(parse("Open Notes", isHandsFree: true) == .openApp(name: "Notes", url: apps["notes"]!))
	}

	@Test(arguments: ["Go back", "Last", "Last one", "go back one"])
	func aPageOrAChoiceIsNotASong(text: String) {
		#expect(parse(text) == nil)
	}

	@Test func appearanceTimeAndBattery() {
		#expect(parse("Turn on dark mode") == .darkMode(true))
		#expect(parse("switch to light mode") == .darkMode(false))
		#expect(parse("What time is it?") == .time)
		#expect(parse("what's the date today") == .date)
		#expect(parse("What's the day today?") == .date)  // how Parakeet sometimes hears "date"
		#expect(parse("How much battery?") == .battery)
		#expect(parse("How much battery do I have?") == .battery)
		#expect(parse("what's my battery at") == .battery)
		#expect(parse("lock my mac") == .lockScreen)
	}

	@Test func openingAppsAndSites() {
		#expect(parse("Open Notes") == .openApp(name: "Notes", url: apps["notes"]!))
		#expect(parse("launch the safari app") == .openApp(name: "Safari", url: apps["safari"]!))
		#expect(parse("Open YouTube") == .openSite(name: "YouTube", url: QuickCommand.sites["youtube"]!.url))
	}

	@Test(arguments: [
		"Play the F1 song from my YouTube history", "Open my last Downloads PDF", "Open Figma", "play some jazz",
		"turn the volume up and message Priya", "What time is my meeting?", "Next Friday find flights to Goa",
		"pause the download", "Increase the font size",
	])
	func everythingElseGoesToTheEngine(text: String) {
		#expect(parse(text) == nil)
	}
}

@Suite struct RoundTwoTests {
	@Test func theGlowStaysThroughABurstAndFadesAfter() {
		var schedule = GlowSchedule()
		let start = Date(timeIntervalSince1970: 1000)
		#expect(!schedule.isShown(at: start, isWorking: true))
		schedule.acted(at: start)
		#expect(schedule.isShown(at: start.addingTimeInterval(1), isWorking: false))
		#expect(!schedule.isShown(at: start.addingTimeInterval(GlowSchedule.graceSeconds), isWorking: false))
		// While the request still runs, a pause is Zen thinking between steps.
		#expect(schedule.isShown(at: start.addingTimeInterval(4), isWorking: true))
		#expect(!schedule.isShown(at: start.addingTimeInterval(GlowSchedule.thinkingSeconds), isWorking: true))
		schedule.stop()
		#expect(!schedule.isShown(at: start, isWorking: true))
	}

	@Test func finishedSentencesStartEarlyAndTrailingOnesDont() {
		#expect(EndOfSpeech.isComplete(transcript: "What's the capital of Australia?"))
		#expect(EndOfSpeech.isComplete(transcript: "Open my last downloads PDF."))
		#expect(!EndOfSpeech.isComplete(transcript: "Find flights to Bangalore and."))
		#expect(!EndOfSpeech.isComplete(transcript: "Find flights to Bangalore"))
		#expect(!EndOfSpeech.isComplete(transcript: "Hmm..."))
		#expect(!EndOfSpeech.isComplete(transcript: "Okay."))
		#expect(EndOfSpeech.sameWords("What's the time?", "what's the time"))
		#expect(!EndOfSpeech.sameWords("Book a table.", "Book a table for two."))
	}

	/// Second reads from a live session (2026-12-07): each dropped the early start and sent the request again.
	@Test func aSecondReadWithASlipKeepsTheEarlyStart() {
		func same(_ a: String, _ b: String) -> Bool { EndOfSpeech.sameRequest(early: a, final: b) }
		#expect(
			same(
				"Can you make sure that you s uh play a Kannada song?",
				"Can you make sure that you s uh play a Kanada song?"))
		#expect(
			same(
				"No, uh can you just go through my history and just lay a recent Kannada song which I have played.",
				"No uh can you just go through my history and just play a recent Kannada song which I have played."))
		#expect(same("Play, play.", "Пле, пле."))
		#expect(same("Can you uh open Safari?", "Can you open Safari?"))
		#expect(same("Open the Inspector panel.", "Open the Inspektor panel."))
		// You said more, or a short word changed what you meant: sent again.
		#expect(!same("Book a table.", "Book a table for two."))
		#expect(!same("Turn the lights on.", "Turn the lights off."))
		#expect(!same("It is paused.", "It isn't paused."))
		#expect(!same("Oh, it has paused.", "Oh, it is paused."))
		#expect(!same("Turn the right one on.", "Turn the light one on."))
		#expect(!same("Play play.", "Пле."))
		// Two slips in a short sentence is a different sentence.
		#expect(!same("Open Kannada songs now.", "Open Kanada song now."))
	}

	@Test func macControlBecomesAQuickCommand() {
		#expect(ControlAction.quickCommand("set_volume", value: "35") == .volume(.to(35)))
		#expect(ControlAction.quickCommand("set_volume", value: "60%") == .volume(.to(60)))
		#expect(ControlAction.quickCommand("set_volume", value: " 60 % ") == .volume(.to(60)))
		#expect(ControlAction.quickCommand("set_volume", value: "0.6") == nil)  // sixty, or none?
		#expect(ControlAction.quickCommand("set_volume", value: "loud") == nil)
		#expect(ControlAction.quickCommand("next_track", value: nil) == .media(.next))
		#expect(
			ControlAction.quickCommand("open_url", value: "https://www.youtube.com/feed/history")
				== .openSite(name: "www.youtube.com", url: URL(string: "https://www.youtube.com/feed/history")!))
		#expect(ControlAction.quickCommand("open_url", value: "file:///etc/passwd") == nil)
		#expect(ControlAction.quickCommand("format_disk", value: nil) == nil)
	}

	@Test(arguments: ["Hi Zen", "How are you doing today?", "What can you do?", "Good morning", "What's your name?"])
	func smallTalkIsRecognized(text: String) {
		#expect(SmallTalk.isSmallTalk(text: text))
	}

	@Test(arguments: [
		"Thanks, now open Safari", "How are you going to find my flights?", "What can you do about my inbox?",
		"Hi, set a timer for ten minutes",
		// Thanks and goodbyes end the conversation instead (Closer).
		"Thanks, that's all for now.", "Good night",
	])
	func requestsAreNotSmallTalk(text: String) {
		#expect(!SmallTalk.isSmallTalk(text: text))
	}

	@Test func nothingIsSaidOrAskedAfterAStop() {
		for reply in [nil, "", "Volume's at 60."] {
			for (isFree, isSilentMode) in [(true, true), (true, false), (false, true), (false, false)] {
				#expect(
					OwnReply.after(reply, wasStopped: true, isFree: isFree, isSilentMode: isSilentMode) == .nothing)
			}
		}
	}

	@Test func whatZenDidOnItsOwnIsSaidShownOrHandedOn() {
		let said = "Volume's at 60."
		#expect(OwnReply.after(said, wasStopped: false, isFree: true, isSilentMode: false) == .say(said))
		#expect(OwnReply.after(said, wasStopped: false, isFree: true, isSilentMode: true) == .show(said))
		#expect(OwnReply.after(said, wasStopped: false, isFree: false, isSilentMode: false) == .show(said))
		// It locked the screen: there's nothing to say.
		#expect(OwnReply.after("", wasStopped: false, isFree: true, isSilentMode: false) == .nothing)
		#expect(OwnReply.after(nil, wasStopped: false, isFree: true, isSilentMode: false) == .askEngine)
		#expect(OwnReply.after(nil, wasStopped: false, isFree: false, isSilentMode: true) == .askEngine)
	}

	@Test func anAppThatIsGoneIsLeftToTheEngine() {
		let url = URL(fileURLWithPath: "/Applications/\(UUID().uuidString).app")
		#expect(QuickCommand.openApp(name: "Figma", url: url).run() == nil)
	}

	@Test func progressIsSaidInPlainWords() {
		#expect(Intent.spokenStep(tool: "Bash") == "Running a command.")
		#expect(Intent.spokenStep(tool: "mcp__zen__ui_elements") == "Looking at your screen.")
		#expect(Intent.spokenStep(tool: "mcp__claude-in-chrome__navigate") == "Working in Chrome.")
		#expect(Intent.spokenStep(tool: "TodoWrite") == nil)
	}
}

/// A reply's audio dropped by a change of output (headphones switching mode) is played again, not counted as heard
/// (docs/zen/CUT-OFF-PLAN.md, round 2).
@Suite struct SpeakerDropTests {
	let end = Date(timeIntervalSince1970: 1000)

	@Test func audioReportedFarTooSoonWasDropped() {
		#expect(Speaker.isDropped(reportedAt: end.addingTimeInterval(-9), playsUntil: end))
		#expect(Speaker.isDropped(reportedAt: end.addingTimeInterval(-1), playsUntil: end))
	}

	@Test func audioReportedOnTimeOrLatePlayed() {
		#expect(!Speaker.isDropped(reportedAt: end, playsUntil: end))
		#expect(!Speaker.isDropped(reportedAt: end.addingTimeInterval(0.3), playsUntil: end))
		// A moment early (the clock's rounding, the output's buffer): played.
		#expect(!Speaker.isDropped(reportedAt: end.addingTimeInterval(-0.2), playsUntil: end))
	}
}
