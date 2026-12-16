import Foundation
import Testing

@testable import PixelZen

/// Your turn (FOUNDATION-PLAN §6): where Open goes, the card's words, "done" said to Zen, and the island's task card.
@Suite struct YourTurnTests {
	private func page(_ url: String) -> YourTurnDestination? { .from(kind: "page", url: url, name: nil) }
	private func app(_ name: String?) -> YourTurnDestination? { .from(kind: "app", url: nil, name: name) }

	@Test func aWebPageIsNamedByItsSiteReadFromTheAddressItself() {
		#expect(
			page("https://github.com/login") == .page(url: URL(string: "https://github.com/login")!, site: "github.com")
		)
		#expect(page("https://www.Amazon.com/cart")?.title == "Open amazon.com")
		#expect(page("http://localhost:8123/sign-in")?.title == "Open localhost:8123")
	}

	@Test func onlyAnHttpOrHttpsPageWithAHostOpens() {
		for refused in [
			"file:///etc/passwd", "javascript:alert(1)", "mailto:someone@example.com", "ftp://example.com/x",
			"x-apple.systempreferences:com.apple.preference.security", "https://user:secret@example.com/", "https://",
			"/Applications/Terminal.app", "github.com", "",
		] {
			#expect(page(refused) == nil, "\(refused)")
		}
		#expect(YourTurnDestination.from(kind: "file", url: "https://github.com", name: nil) == nil)
	}

	@Test func anAppIsANameNeverAPath() {
		#expect(app("Messages") == .app(name: "Messages"))
		#expect(app("  System Settings ")?.title == "Open System Settings")
		for refused in ["", "   ", "/Applications/Terminal.app", "~/bin/thing", "..\\x", "file:x", nil] {
			#expect(app(refused) == nil, "\(refused ?? "nil")")
		}
	}

	private func card(what: String = "Sign in to GitHub", isReminder: Bool = false, minutes: Int = 0) -> YourTurnCard {
		YourTurnCard(
			id: "c1", job: "t1", name: "Release", what: what, destination: nil, isReminder: isReminder, minutes: minutes
		)
	}

	@Test func theCardSaysWhatForOnceAndHowLongItHasWaitedAfter() {
		#expect(card().spoken == "Release needs you. Sign in to GitHub.")
		#expect(card(what: "Can you approve the payment?").spoken == "Release needs you. Can you approve the payment?")
		#expect(card().detail == "Release waits until you're done")
		#expect(card(isReminder: true, minutes: 30).detail == "Release is still waiting · 30 min")
		#expect(card().key == "yourTurn:c1")
	}

	@Test func sayingYouAreDoneIsDone() {
		for said in [
			"Done", "done.", "I'm done", "I’m done!", "OK, done", "okay I'm done now", "all done", "Done it",
			"I did it", "I've done it", "finished", "I signed in", "I've logged in", "signed in", "Paid",
			"I approved it", "I've entered the code", "it's done", "That's done, thanks", "Zen, I'm done",
			"yes, I'm finished",
		] {
			#expect(YourTurnSpeech.isDone(text: said), "\(said)")
		}
	}

	@Test func moreThanDoneIsARequest() {
		for said in [
			"I'm done with the email, now book a flight", "done with GitHub, open Slack", "what's done so far",
			"is it done", "sign in to GitHub for me", "don't", "dinner", "", "stop", "thanks", "not done yet",
			"I'm not done",
		] {
			#expect(!YourTurnSpeech.isDone(text: said), "\(said)")
		}
	}

	@Test func theBrainsCardReadsAndAnOpenThatIsNeitherAPageNorAnAppIsLeftOut() throws {
		func decode(_ json: String) throws -> BrainBridge.Message {
			try JSONDecoder().decode(BrainBridge.Message.self, from: Data(json.utf8))
		}
		let message = try decode(
			#"{"type":"yourTurn","id":"c1","job":"t1","name":"Release","what":"Sign in to GitHub","open":{"kind":"page","url":"https://github.com/login","site":"github.com"},"isReminder":true,"minutes":15}"#
		)
		guard case .yourTurn(let card) = message else {
			Issue.record("not a card: \(message)")
			return
		}
		#expect(card.destination?.title == "Open github.com")
		#expect(card.isReminder && card.minutes == 15 && card.job == "t1" && card.what == "Sign in to GitHub")
		for open in [#"{"kind":"page","url":"file:///etc/passwd"}"#, #"{"kind":"shell","url":"rm"}"#, #""Safari""#] {
			let odd = try decode(
				#"{"type":"yourTurn","id":"c2","job":"t1","name":"A","what":"Pay","open":\#(open),"isReminder":false,"minutes":0}"#
			)
			guard case .yourTurn(let card) = odd else {
				Issue.record("not a card: \(open)")
				continue
			}
			#expect(card.destination == nil, "\(open)")
		}
		let ended = try decode(#"{"type":"yourTurnEnded","id":"c1","job":"t1","reason":"timedOut"}"#)
		guard case .yourTurnEnded(let id, let job, let reason) = ended else {
			Issue.record("\(ended)")
			return
		}
		#expect([id, job, reason] == ["c1", "t1", "timedOut"])
	}

	@Test func neededToolsAreLabelled() {
		#expect(HUD.describe(tool: "mcp__zen__needs_user", summary: "Sign in").label == "Waiting for you")
	}
}

/// The island's task card while a task waits for you.
@MainActor @Suite struct YourTurnIslandTests {
	@Test func aTaskThatWaitsForYouSaysYourTurnUntilTheWaitEnds() {
		let state = IslandState()
		state.taskGoing(id: "t1", name: "Release", status: .running)
		let github = YourTurnDestination.from(kind: "page", url: "https://github.com/login", name: nil)
		state.taskYourTurn(id: "t1", what: "Sign in to GitHub", destination: github)
		state.taskGoing(id: "t1", name: "Release", status: .waiting)
		#expect(state.tasks.first?.yourTurn == IslandState.YourTurnWait(what: "Sign in to GitHub", destination: github))
		#expect(state.tasks.first?.footnote(now: Date()) == "Your turn")
		state.taskYourTurnEnded(id: "t1")
		state.taskGoing(id: "t1", name: "Release", status: .running)
		#expect(state.tasks.first?.yourTurn == nil)
		#expect(state.tasks.first?.footnote(now: Date()) == "Working on it")
	}

	@Test func aTaskThatEndsOrIsCutOffNoLongerWaits() {
		let state = IslandState()
		state.taskGoing(id: "t1", name: "A", status: .running)
		state.taskGoing(id: "t2", name: "B", status: .running)
		state.taskYourTurn(id: "t1", what: "Pay", destination: nil)
		state.taskYourTurn(id: "t2", what: "Approve it", destination: nil)
		state.taskFinished(id: "t1", status: .stopped)
		state.taskCutOff(id: "t2", name: "B", step: 2, labels: [])
		#expect(state.tasks.allSatisfy { $0.yourTurn == nil })
		// A finished one isn't made to wait by a late card.
		state.taskYourTurn(id: "t1", what: "Pay", destination: nil)
		#expect(state.tasks.first?.yourTurn == nil)
	}
}
