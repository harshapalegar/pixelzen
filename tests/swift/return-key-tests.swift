import Foundation
import Testing

@testable import PixelZen

/// Return answers a confirm card only while you're waiting for Zen; otherwise it's the other app's.
@Suite struct ReturnKeyTests {
	private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
	private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

	@Test func answersACardWhileYouWait() {
		var key = ReturnKey()
		key.wasWithZen(at: at(10))
		// The talk key you let go of, and nothing since.
		#expect(key.answersCard(handsOnAt: at(10), now: at(14)))
		#expect(key.answersCard(handsOnAt: at(3), now: at(14)))
	}

	@Test func leavesReturnToTheAppYouAreTypingIn() {
		var key = ReturnKey()
		key.wasWithZen(at: at(10))
		#expect(!key.answersCard(handsOnAt: at(10.5), now: at(14)))  // a key or a click since
		// Never asked anything: a task started by something else asks.
		#expect(!ReturnKey().answersCard(handsOnAt: at(1), now: at(14)))
	}

	@Test func leavesReturnToWhatCameToTheFrontSinceTheCard() {
		var key = ReturnKey()
		key.wasWithZen(at: at(10))
		key.cardCameUp(at: at(12))
		#expect(key.answersCard(handsOnAt: at(10), movedAt: at(11), now: at(14)))  // Zen's task opened it, say
		// An app came forward by itself, or you swiped to another Space: no press, but a Return is for what's there.
		#expect(!key.answersCard(handsOnAt: at(10), movedAt: at(13), now: at(14)))
		// The next card comes up where you are now.
		key.cardCameUp(at: at(15))
		#expect(key.answersCard(handsOnAt: at(10), movedAt: at(13), now: at(16)))
	}

	@Test func gaveUpWaitingAfterTwoMinutes() {
		var key = ReturnKey()
		key.wasWithZen(at: at(0))
		#expect(key.answersCard(handsOnAt: at(0), now: at(119)))
		#expect(!key.answersCard(handsOnAt: at(0), now: at(120)))
	}

	@Test func answeringOneCardKeepsReturnForTheNext() {
		var key = ReturnKey()
		key.wasWithZen(at: at(0))
		// You pressed Return on the first card: that press is newer than your request, and counted as the answer.
		key.wasWithZen(at: at(20))
		#expect(key.answersCard(handsOnAt: at(20), now: at(21)))
		key.wasWithZen(at: at(5))  // never goes back
		#expect(key.withZenAt == at(20))
	}

	@Test func aSecondPressIsNotAnAnswerToTheNextCard() {
		var key = ReturnKey()
		key.cardCameUp(at: at(20))
		#expect(!key.hasBeenRead(now: at(20.1)))
		#expect(!key.hasBeenRead(now: at(20.59)))
		#expect(key.hasBeenRead(now: at(20.6)))
	}

	@Test func typingElsewhereKeepsReturnDuringAFollowUp() {
		#expect(!ReturnKey.sendsFollowUp(startedAt: at(10), handsOnAt: at(9)))  // still at it
		#expect(!ReturnKey.sendsFollowUp(startedAt: at(10), handsOnAt: at(11)))  // began to
		#expect(ReturnKey.sendsFollowUp(startedAt: at(10), handsOnAt: at(7)))
	}
}

@Suite struct EngineProblemTests {
	@Test(arguments: [
		"You've hit your session limit · resets 2:30pm",
		"You've hit your weekly limit · resets Mon 9am",
		"You've hit your Opus limit · resets 5pm",
		"You've reached your Fable limit. Switch models or wait until 3pm.",
		"You've hit your monthly spend limit",
		"You're out of extra usage · resets 6pm",
		"Credit balance is too low",
		"Credit balance too low · Add funds: https://console.anthropic.com/settings/billing",
		"Claude usage limit reached. Your limit will reset at 5pm.",
		"5-hour limit reached ∙ resets 3am",
		"API Error: 429 rate_limit_error",
		"ChatGPT hit its plan limit",
		"You've hit your usage limit. Upgrade to Pro or try again later.",
		"Rate limit reached for gpt-x on tokens per min (TPM): Limit 30000, Used 30000",
		"You exceeded your current quota, please check your plan and billing details.",
	]) func knowsLimits(text: String) {
		guard case .limit = EngineProblem.read(text: text) else {
			Issue.record("not a limit: \(text)")
			return
		}
	}

	@Test(arguments: [
		"Not logged in · Please run /login",
		"Login expired · Please run /login",
		"OAuth token revoked · Please run /login",
		"OAuth token has expired. Please obtain a new token or refresh your existing token.",
		"Failed to authenticate. API Error: 401 authentication_error",
		"Invalid API key · Please run /login",
		"401 Unauthorized",
		"Claude is signed out.",
		"You're logged out. Log in again.",
		"ChatGPT isn't signed in. Sign in from Settings.",
	]) func knowsSignIns(text: String) {
		#expect(EngineProblem.read(text: text) == .signedOut)
	}

	@Test(arguments: [
		"Context limit reached · /compact or /clear to continue",
		"The conversation reached its context window limit.",
		"The reply reached the output token limit.",
		"Reached the maximum number of turns",
		"The model is in use elsewhere; pick one from the catalog in settings",
		"Sorry, my connection to Claude failed.",
		"The catalogue in the shop couldn't be read",
		"Blogging in public is hard",
		"",
	]) func leavesOtherErrorsAlone(text: String) {
		#expect(EngineProblem.read(text: text) == nil)
	}
}
