import Foundation
import Testing

@testable import PixelZen

@Suite struct ThreadTitleTests {
	@Test(arguments: [
		("Uh can you uh clear my Netflix stats?", "Clear my Netflix stats"),
		("Hey Zen, what's on my calendar today?", "What's on my calendar today"),
		("okay so could you please open Gmail", "Open Gmail"),
		("Um, I want you to draft a reply to Priya.", "Draft a reply to Priya"),
		("Zen, close all my tabs", "Close all my tabs"),
		("Help me find the PDF from yesterday", "Find the PDF from yesterday"),
		("what time is it", "What time is it"),
	])
	func spokenRequestsReadAsNames(said: String, name: String) {
		#expect(ThreadTitle.clean(text: said) == name)
	}

	@Test func smallTalkIsSkippedForTheFirstRealRequest() {
		#expect(
			ThreadTitle.make(requests: ["Hey Zen, how are you doing?", "Thanks.", "Can you clear my Netflix history?"])
				== "Clear my Netflix history")
		#expect(ThreadTitle.make(requests: ["Hello", "Okay"]) == "Hello")  // nothing else: still a name
		#expect(ThreadTitle.make(requests: []) == nil)
		#expect(ThreadTitle.make(requests: ["  ", "uh"]) == nil)
	}

	@Test func longRequestsAreCutAtAWord() {
		let name = ThreadTitle.make(requests: [
			"Find every screenshot I took this week and put them all in a folder on the desktop called Screens"
		])
		#expect(name == "Find every screenshot I took this week and put…")
		#expect((name?.count ?? 0) <= ThreadTitle.maxLength + 1)
	}

	@Test func listTimesAreShortAndClear() {
		let now = Date()
		#expect(Format.listTime(date: now.addingTimeInterval(-86_400 * 1.0), now: now).isEmpty == false)
		let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!
		#expect(Format.listTime(date: yesterday, now: now) == "Yesterday")
	}
}

@Suite struct ThreadTitleMishearingTests {
	@Test(arguments: [
		("Siri, what time is it in Tokyo?", "What time is it in Tokyo"),
		("San, open my calendar", "Open my calendar"),
		("Then, close the Netflix tabs", "Close the Netflix tabs"),
		("Yeah, can you mute the Mac", "Mute the Mac"),
	])
	func zenMisheardAtTheStartIsDropped(said: String, name: String) {
		#expect(ThreadTitle.clean(text: said) == name)
	}

	@Test func thenInsideARequestStays() {
		#expect(
			ThreadTitle.clean(text: "Open Safari and then search for flights")
				== "Open Safari and then search for flights")
	}

	@Test func chitChatIsNotAName() {
		#expect(
			ThreadTitle.make(requests: ["Siri, what are you up to?", "Uh can you uh clear my Netflix stats?"])
				== "Clear my Netflix stats")
	}
}
