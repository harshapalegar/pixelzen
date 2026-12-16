import Testing

@testable import PixelZen

/// The card Zen shows once, when its brain comes back with tasks it found cut off.
@Suite struct CutOffNoticeTests {
	@Test func oneTaskOffersContinue() {
		let words = CutOffNotice.words(for: [.init(name: "Numbered files", step: 4)], engine: "claude")
		#expect(words.label == "Task cut off")
		#expect(words.text == "Zen restarted in the middle of it, after step 4. Carry it on where it stopped?")
		#expect(words.detail == "Numbered files")
		#expect(words.primary == "Continue" && words.secondary == "Not now")
		#expect(words.spoken == "A task was cut off when I restarted: Numbered files. Press Continue to carry it on.")
	}

	@Test func oneThatHadNotDoneAStep() {
		let words = CutOffNotice.words(for: [.init(name: "Report", step: 0)], engine: "claude")
		#expect(words.text == "Zen restarted just as it began. Carry it on where it stopped?")
	}

	@Test func severalAreToldOfTogether() {
		let tasks: [CutOffNotice.Task] = [.init(name: "A", step: 1), .init(name: "B", step: 9)]
		let words = CutOffNotice.words(for: tasks, engine: "claude")
		#expect(words.label == "2 tasks cut off")
		#expect(words.text == "Zen restarted in the middle of them. Carry them on where they stopped?")
		#expect(words.detail == "A and B")
		#expect(words.primary == "Continue all")
		#expect(words.spoken == "2 tasks were cut off when I restarted: A and B. Press Continue all to carry them on.")
	}

	@Test func claudeTasksOnChatGPTSayHowToCarryThemOn() {
		let one = CutOffNotice.words(for: [.init(name: "Numbered files", step: 4)], engine: "chatgpt")
		#expect(
			one.text
				== "Zen restarted in the middle of it, after step 4. It ran on Claude: switch to Claude to carry it on."
		)
		#expect(one.primary == "OK" && one.secondary == nil)
		#expect(
			one.spoken
				== "A task was cut off when I restarted: Numbered files. It ran on Claude, so switch to Claude to carry it on."
		)
		let two = CutOffNotice.words(for: [.init(name: "A", step: 1), .init(name: "B", step: 2)], engine: "chatgpt")
		#expect(two.text.hasSuffix("They ran on Claude: switch to Claude to carry them on."))
		#expect(two.spoken.hasSuffix("They ran on Claude, so switch to Claude to carry them on."))
	}

	@Test func chatGPTTasksCarryOnOnChatGPT() {
		let words = CutOffNotice.words(
			for: [.init(name: "Haiku files", step: 2, engine: "chatgpt")], engine: "chatgpt")
		#expect(words.text == "Zen restarted in the middle of it, after step 2. Carry it on where it stopped?")
		#expect(words.primary == "Continue" && words.secondary == "Not now")
	}

	@Test func chatGPTTasksOnClaudeSayHowToCarryThemOn() {
		let words = CutOffNotice.words(
			for: [.init(name: "Haiku files", step: 2, engine: "chatgpt")], engine: "claude")
		#expect(
			words.text
				== "Zen restarted in the middle of it, after step 2. It ran on ChatGPT: switch to ChatGPT to carry it on."
		)
		#expect(words.primary == "OK" && words.secondary == nil)
		#expect(words.spoken.hasSuffix("It ran on ChatGPT, so switch to ChatGPT to carry it on."))
	}

	/// The engine was changed while tasks ran on each: Continue carries on the ones that ran on this one.
	@Test func someRanOnEachEngine() {
		let tasks: [CutOffNotice.Task] = [
			.init(name: "A", step: 1, engine: "chatgpt"), .init(name: "B", step: 2),
			.init(name: "C", step: 3, engine: "chatgpt"),
		]
		let words = CutOffNotice.words(for: tasks, engine: "chatgpt")
		#expect(words.label == "3 tasks cut off")
		#expect(
			words.text
				== "Zen restarted in the middle of them. Carry on the 2 that ran on ChatGPT? For B, switch to Claude.")
		#expect(words.detail == "A, B and C")
		#expect(words.primary == "Continue" && words.secondary == "Not now")
		#expect(
			words.spoken
				== "3 tasks were cut off when I restarted: A, B and C. Press Continue to carry on the 2 that ran on ChatGPT."
		)
		let one = CutOffNotice.words(for: Array(tasks.prefix(2)), engine: "claude")
		#expect(
			one.text
				== "Zen restarted in the middle of them. Carry on the one that ran on Claude? For A, switch to ChatGPT."
		)
	}

	/// A task saved by a newer PixelZen, on an engine this one doesn't know, is named as it was saved.
	@Test func anUnknownEngineIsNamedAsSaved() {
		#expect(CutOffNotice.title(of: "gemini") == "gemini")
		#expect(CutOffNotice.title(of: "chatgpt") == "ChatGPT")
	}

	@Test func namesReadAsASentence() {
		let names = ["A", "B", "C", "D", "E"].map { CutOffNotice.Task(name: $0, step: 1) }
		#expect(CutOffNotice.names(Array(names.prefix(1))) == "A")
		#expect(CutOffNotice.names(Array(names.prefix(3))) == "A, B and C")
		#expect(CutOffNotice.names(names) == "A, B and 3 more")
		#expect(CutOffNotice.names([]) == "")
	}
}
