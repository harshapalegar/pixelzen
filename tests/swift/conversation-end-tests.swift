import Foundation
import Testing

@testable import PixelZen

/// docs/zen/EXIT-PLAN.md: how a conversation ends.
@Suite struct ConversationEndTests {
	private func closer(_ text: String, isAnswering: Bool = false) -> Closer? {
		if case .closer(let closer) = Closer.read(text: text, isAnswering: isAnswering) { return closer }
		return nil
	}

	// Every one of these went to ChatGPT (2 to 79 s) and then opened the mic again (zen.log, 25–28 Nov).
	@Test(arguments: [
		"That's incredible. Thank you.", "Oh, that's great. Thank you.", "Nothing else now.", "Thank you.",
		"Oh, that's great.", "Sure, I will uh um call you if I need anything. Thank you. You can take a rest.",
		"That's good, thank you.", "Sure, thank you.", "Thanks, that's all for now.", "Okay, thank you, you can go.",
		"Thank you, Zen. You can take rest.", "Shut the fuck up and leave.",
	])
	func whatYouSaidInTheLogEndsTheConversation(text: String) {
		#expect(closer(text) != nil)
	}

	@Test(arguments: [
		"Thanks", "thank you so much", "Thanks a lot, Zen!", "Cheers.", "Appreciate it.", "Much appreciated",
		"Thanks for your help", "Thank you for asking.", "That's all.", "That's it for now", "That will be all.",
		"I'm done.", "We're all set", "Nothing more, thanks", "I don't need anything else", "Not now", "Maybe later",
		"No thanks", "No, thank you.", "You can go now", "You may leave", "Go to sleep", "Take a break, Zen",
		"Get some rest", "I'll let you know if I need anything", "I'll call you later", "Bye!", "Goodbye",
		"Bye bye", "Good night, Zen", "See you tomorrow", "Talk to you later", "Have a good night", "Take care",
		"Go away", "Leave me alone", "Shut up and leave", "Shut the hell up", "Great job", "Well done",
		"You're the best", "That worked, thanks", "Perfect, that's exactly what I wanted",
	])
	func closersAreRecognized(text: String) {
		#expect(closer(text) != nil)
	}

	@Test(arguments: [
		"Thanks, now open Safari", "Can you open Terminal and run Claude?", "Open Netflix", "Play some jazz",
		"What time is it?", "How are you doing today?", "What can you do?", "Thanks for nothing, now fix it",
		"Send a message to Priya saying thank you", "Good night mode on", "Stop the music and open Notes",
		"No, I want you to open yimizo.com in Chrome.", "Leave the meeting", "See you at three is what I'll write",
		"Take a rest day off my calendar", "Text Mom thanks for dinner", "I am doing well. Thank you for asking.",
		"yes", "sure", "yeah please", "later", "Go now", "Nothing", "",
	])
	func requestsAndAnswersAreNot(text: String) {
		#expect(closer(text) == nil)
	}

	@Test(arguments: ["Okay.", "okay", "Perfect", "Got it", "Cool", "Sounds good", "No.", "Nope", "That's right"])
	func okayOrNoEndsItOnlyWhenZenDidntAsk(text: String) {
		#expect(closer(text, isAnswering: false) != nil)
		#expect(closer(text, isAnswering: true) == nil)  // an answer: it goes to the AI
	}

	@Test func thanksAndGoodbyesEndItEvenAfterAQuestion() {
		#expect(closer("No thanks", isAnswering: true) != nil)
		#expect(closer("That's all", isAnswering: true) != nil)
		#expect(closer("Thank you, bye", isAnswering: true) != nil)
		#expect(closer("Not now", isAnswering: true) != nil)
	}

	@Test func aRequestAfterAClosingWordGoesOnAlone() {
		#expect(
			Closer.read(text: "Thanks. Now open Safari.", isAnswering: false)
				== .request("Now open Safari.", endsConversation: false))
		#expect(
			Closer.read(
				text: "Sure, thank you. You can leave now. Uh can you increase the volume a bit.?", isAnswering: false)
				== .request("Uh can you increase the volume a bit.?", endsConversation: true))
		#expect(
			Closer.read(text: "Thank you. Only got myself to play.", isAnswering: false)
				== .request("Only got myself to play.", endsConversation: false))
	}

	@Test func aRequestEndingInThatsAllGetsNoFollowUp() {
		#expect(
			Closer.read(text: "Play some jazz, that's all.", isAnswering: false)
				== .request("Play some jazz", endsConversation: true))
		#expect(
			Closer.read(text: "Open yimizo.com, then you can go.", isAnswering: false)
				== .request("Open yimizo.com", endsConversation: true))
		// A trailing "thanks" may be the message itself: the words stay, but nothing more after the reply.
		#expect(
			Closer.read(text: "Open Notes, thanks.", isAnswering: false)
				== .request("Open Notes, thanks.", endsConversation: true))
		#expect(
			Closer.read(text: "Reply to John, thank you.", isAnswering: false)
				== .request("Reply to John, thank you.", endsConversation: true))
		// "No," before a request is a correction, not a goodbye.
		#expect(Closer.read(text: "No, open the other one.", isAnswering: false) == nil)
	}

	// Anything followed by "thank you" ends the conversation (the user, 2 Dec 2026): Zen asked a follow-up after
	// "Sure, thank you" misheard. A word or two before it that isn't a request is that mishearing: a goodbye.
	@Test(arguments: [
		"Short thank you.", "Hello, Carlo. Ah, thank you.", "Sharp, thank you so much.", "Okay sure, short, thanks.",
		"Шарп тэнкю.", "Шар танги.", "Sure. Thank you",
	])
	func aWordOrTwoBeforeThanksIsAGoodbye(text: String) {
		#expect(closer(text)?.parts.contains(.thanks) == true)
		#expect(closer(text)?.reply(variant: 0, isWorking: false) == "Anytime.")
	}

	@Test(arguments: [
		"Open Safari, thank you.", "Mute, thank you.", "Dark mode, thanks.", "Battery, thank you.",
		"What time is it? Thank you.", "Next song, thanks.",
		"I am doing well. Thank you for asking.", "Set a timer for ten minutes, thank you.",
	])
	func aRequestThenThanksIsDoneThenQuiet(text: String) {
		#expect(Closer.read(text: text, isAnswering: false) == .request(text, endsConversation: true))
	}

	@Test func anAnswerThenThanksStillGoesToTheAI() {
		// Zen asked which day: "Tuesday, thank you" is the answer, and then nothing more.
		#expect(
			Closer.read(text: "Tuesday, thank you.", isAnswering: true)
				== .request("Tuesday, thank you.", endsConversation: true))
		#expect(closer("Tuesday, thank you.") != nil)
	}

	@Test func anotherAlphabetIsAMishearingForAnEnglishSpeaker() {
		#expect(Closer.isOtherAlphabet(text: "Шарп тэнкю."))
		#expect(Closer.isOtherAlphabet(text: "Привет, как дела?"))
		#expect(!Closer.isOtherAlphabet(text: "Open Safari."))
		#expect(!Closer.isOtherAlphabet(text: "Café, s'il vous plaît."))
		#expect(!Closer.isOtherAlphabet(text: "..."))
		// Live words may be half in one: they don't start a request early.
		#expect(Closer.hasOtherAlphabet(text: "Open the новый file"))
		#expect(!Closer.hasOtherAlphabet(text: "Café № 5, s'il vous plaît: 20 ºC, ½ ™"))
	}

	@Test func zenAnswersInAWordOrTwoOrNotAtAll() {
		#expect(closer("Thank you")?.reply(variant: 0, isWorking: false) == "Anytime.")
		#expect(closer("Thanks, that's all")?.reply(variant: 1, isWorking: false) == "You're welcome.")
		#expect(closer("Okay, thank you, you can go")?.reply(variant: 0, isWorking: false) == "Anytime.")
		#expect(closer("That's all for now")?.reply(variant: 0, isWorking: false) == "Okay.")
		#expect(closer("No thanks")?.reply(variant: 0, isWorking: false) == "Okay.")
		#expect(closer("Good night")?.reply(variant: 0, isWorking: false) == "Good night.")
		#expect(closer("Bye")?.reply(variant: 0, isWorking: false) == "Bye for now.")
		#expect(closer("Great job")?.reply(variant: 0, isWorking: false) == "Glad it helped.")
		// Told to go, or to shut up: it just goes.
		#expect(closer("You can go now")?.reply(variant: 0, isWorking: false) == nil)
		#expect(closer("Shut the fuck up and leave")?.reply(variant: 0, isWorking: false) == nil)
		#expect(closer("Okay")?.reply(variant: 0, isWorking: false) == nil)
		// Something still running reports later.
		#expect(
			closer("Thanks")?.reply(variant: 0, isWorking: true) == "Anytime. I'll tell you when it's done.")
	}

	@Test func hesitationAloneIsNothing() {
		#expect(Closer.isNoise(text: "Uh."))
		#expect(Closer.isNoise(text: "Hmm, um…"))
		#expect(!Closer.isNoise(text: "Um, open Safari"))
		#expect(!Closer.isNoise(text: "yeah"))
		#expect(!Closer.isNoise(text: ""))
	}

	@Test func followUpListensAfterEveryReplyOrOnlyAfterAQuestion() {
		#expect(FollowUp.shouldListen(after: "Netflix is open.", mode: .always))
		#expect(FollowUp.shouldListen(after: "Which day works for you?", mode: .whenAsked))
		#expect(FollowUp.shouldListen(after: "Found two. Which one do you want?\"", mode: .whenAsked))
		#expect(!FollowUp.shouldListen(after: "Netflix is open.", mode: .whenAsked))
		#expect(!FollowUp.shouldListen(after: "Want me to play it? It's queued anyway.", mode: .whenAsked))
		#expect(!FollowUp.shouldListen(after: "Which day?", mode: .never))
	}

	@Test func followUpListeningIsAfterEveryReplyUnlessTurnedOff() throws {
		#expect(try Config.decoded(data: Data("{}".utf8)).followUp == .always)
		#expect(try Config.decoded(data: Data(#"{"isFollowUpEnabled": true}"#.utf8)).followUp == .always)
		// 1.0.10's default left Zen almost never listening: it goes back to every reply.
		#expect(try Config.decoded(data: Data(#"{"followUp": "afterQuestions"}"#.utf8)).followUp == .always)
		#expect(try Config.decoded(data: Data(#"{"followUp": "whenAsked"}"#.utf8)).followUp == .whenAsked)
		#expect(try Config.decoded(data: Data(#"{"followUp": "never"}"#.utf8)).followUp == .never)
		#expect(try Config.decoded(data: Data(#"{"isFollowUpEnabled": false}"#.utf8)).followUp == .never)
		#expect(
			try Config.decoded(data: Data(#"{"isFollowUpEnabled": false, "followUp": "always"}"#.utf8)).followUp
				== .always)
		#expect(try Config.decoded(data: Data(#"{"followUp": "sometimes"}"#.utf8)).followUp == .always)
	}

	@Test(arguments: ["Thanks.", "thank you", "bye"])
	func thanksWhileZenTalksStopsIt(text: String) {
		#expect(BargeIn.isStopWord(text))
	}
}
