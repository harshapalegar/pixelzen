import Foundation
import Testing

@testable import PixelZen

/// FOUNDATION-PLAN §8: failures that explain themselves.
@Suite struct EngineFailureTests {
	@Test(arguments: [
		"API Error: Claude Code is unable to respond to this request, which appears to violate our Usage Policy (https://www.anthropic.com/legal/aup). Please double press esc to edit your last message or start a new session for Claude Code to assist with a different task.",
		"Invalid prompt: your prompt was flagged as potentially violating our usage policy. Please try again with a different prompt.",
		"This content may violate our usage policies.",
		"The response was filtered due to the prompt triggering content_filter.",
	]) func knowsRefusals(text: String) {
		#expect(EngineProblem.read(text: text) == .refused)
	}

	@Test(arguments: [
		"API Error: 529 Overloaded. This is a server-side issue, not your usage limit.",
		#"API Error: 529 {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#,
		"API Error: 500 Internal server error",
		#"API Error: 500 {"type":"error","error":{"type":"api_error","message":"Internal server error"}}"#,
		"unexpected status 503 Service Unavailable: upstream connect error",
		"We're currently experiencing high demand, which may cause temporary errors.",
		"502 Bad Gateway",
	]) func knowsOutages(text: String) {
		#expect(EngineProblem.read(text: text) == .outage)
	}

	@Test(arguments: [
		"Connection closed. Check your internet.",
		"API Error: Connection error.",
		"API Error: Request timed out.",
		"stream disconnected before completion: error sending request for url (https://chatgpt.com/backend-api/codex/responses)",
		"fetch failed",
		"getaddrinfo ENOTFOUND api.anthropic.com",
		"read ECONNRESET",
		"workspace routing discovery timed out",
	]) func knowsDroppedConnections(text: String) {
		#expect(EngineProblem.read(text: text) == .unreachable)
	}

	@Test(arguments: [
		("You've hit your session limit · resets 2:30pm", "2:30pm"),
		("You've hit your weekly limit · resets Mon 9am", "Mon 9am"),
		("5-hour limit reached ∙ resets 3am", "3am"),
		("Claude usage limit reached. Your limit will reset at 5pm.", "5pm"),
		("You've reached your Fable limit. Switch models or wait until 3pm.", "3pm"),
		("You're out of extra usage · resets 6pm (Europe/London)", "6pm"),
		(
			"You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at 3:45 PM.",
			"3:45 PM"
		),
		("You've hit your usage limit. Try again in 2 days 3 hours 4 minutes.", "in 2 days 3 hours 4 minutes"),
	]) func readsWhenALimitResets(text: String, resets: String) {
		#expect(EngineProblem.read(text: text) == .limit(resets: resets))
	}

	@Test(arguments: [
		"You've hit your usage limit. Upgrade to Pro or try again later.",
		"API Error: 429 rate_limit_error",
		"Credit balance is too low",
	]) func saysNothingOfAResetItWasNotTold(text: String) {
		#expect(EngineProblem.read(text: text) == .limit(resets: nil))
	}

	@Test func takesAnErrorWordedAsAReplyForAnError() {
		#expect(EngineProblem.isErrorReply(text: "API Error: 529 Overloaded"))
		#expect(EngineProblem.isErrorReply(text: "  API Error: Connection error."))
		#expect(
			EngineProblem.isErrorReply(
				text: "Claude Code is unable to respond to this request, which appears to violate our Usage Policy"))
		#expect(!EngineProblem.isErrorReply(text: "An API error 529 means the servers are busy."))
		#expect(!EngineProblem.isErrorReply(text: "Done. The file is saved."))
	}

	@Test func becomesTheCardForTheEngineInUse() {
		#expect(
			EngineProblem.limit(resets: "2pm").problem(engine: .chatgpt, canSwitch: false)
				== .limit(.chatgpt, resets: "2pm", canSwitch: false))
		#expect(EngineProblem.outage.problem(engine: .claude, canSwitch: true) == .outage(.claude))
		#expect(EngineProblem.refused.problem(engine: .claude, canSwitch: true) == .refused(.claude))
		#expect(EngineProblem.unreachable.problem(engine: .chatgpt, canSwitch: true) == .unreachable(.chatgpt))
		#expect(EngineProblem.signedOut.problem(engine: .chatgpt, canSwitch: true) == .signedOut(.chatgpt))
	}
}

@Suite struct ProblemCardTests {
	@Test func everyCardHasItsOwnNameALineAndAButton() {
		for engine in EngineID.allCases {
			let examples = Problem.examples(engine: engine)
			let variants = examples.map(\.variant)
			#expect(Set(variants).count == variants.count, "two cards share a name: \(variants)")
			for problem in examples {
				#expect(!problem.label.isEmpty)
				#expect(!problem.fixes.primary.title.isEmpty)
				#expect(problem.fixes.primary != problem.fixes.secondary)
				if case .speechModel(_, nil) = problem { continue }  // the bar and its detail say it
				#expect(!problem.line.isEmpty, "\(problem.variant) says nothing")
				#expect(problem.line.hasSuffix(".") || problem.line.hasSuffix("?"), "\(problem.line)")
			}
			// Every kind the plan names has a card.
			let names = Set(examples.map(\.name))
			for name in [
				"mic-permission", "silent-mic", "speech-model", "disk-full", "engine-missing", "signed-out", "limit",
				"outage", "offline", "unreachable", "accessibility", "screen-recording", "refused",
			] {
				#expect(names.contains(name), "no \(name) card")
			}
			#expect(
				Problem.example(named: "limit/wait", engine: engine)
					== .limit(engine, resets: "in 3 hours", canSwitch: false))
			#expect(Problem.example(named: "nothing", engine: engine) == nil)
		}
	}

	@Test func eachButtonDoesItsOwnFix() {
		let problem = Problem.signedOut(.claude)
		var ran: [Problem.Fix] = []
		let card = problem.card { ran.append($0) }
		#expect(card.label == "Claude is signed out")
		#expect(card.primary?.title == "Sign in to Claude")
		#expect(card.secondary?.title == "Use ChatGPT")
		card.primary?.perform()
		card.secondary?.perform()
		#expect(ran == [.signIn(.claude), .use(.chatgpt)])
	}

	@Test func aPermissionSaysWhatItStopsAndTurnsItOn() {
		#expect(Problem.permission(.microphone, .lost).label == "Microphone was turned off")
		#expect(Problem.permission(.microphone, .lost).line == "I can't hear you until it's back on.")
		#expect(Problem.permission(.screenRecording, .lost).line == "I can't see your screen until it's back on.")
		#expect(
			Problem.permission(.accessibility, .atLaunch(talkKey: "fn")).line
				== "Holding fn does nothing until it's on, and I can't click or type for you.")
		#expect(Problem.permission(.microphone, .atLaunch(talkKey: "fn")).line == "I can't hear you until it's on.")
		#expect(Problem.permission(.screenRecording, .needed).label == "Zen can't see your screen")
		#expect(Problem.permission(.accessibility, .needed).fixes.primary == .turnOn(.accessibility))
		#expect(Problem.permission(.accessibility, .needed).fixes.secondary == nil)
		#expect(Problem.permission(.microphone, .lost).fixes.secondary == .dismiss("Later"))
		#expect(Problem.permission(.microphone, .lost).variant == "mic-permission/lost")
	}

	@Test func aLimitSaysWhenItResets() {
		let switchable = Problem.limit(.claude, resets: "2:30pm", canSwitch: true)
		#expect(switchable.trailing == "Resets 2:30pm")
		#expect(switchable.line == "Want me to finish this one with ChatGPT?")
		#expect(switchable.fixes.primary == .use(.chatgpt))
		#expect(switchable.fixes.secondary == .dismiss("Wait"))
		let waiting = Problem.limit(.chatgpt, resets: "Mon 9am", canSwitch: false)
		#expect(waiting.line == "It resets on Mon 9am. Ask me again then.")
		#expect(waiting.fixes.primary == .dismiss("OK"))
		#expect(Problem.limit(.claude, resets: "in 3 hours", canSwitch: false).line.contains("resets in 3 hours."))
		#expect(Problem.limit(.claude, resets: "5pm", canSwitch: false).line.contains("resets at 5pm."))
		#expect(Problem.limit(.claude, resets: nil, canSwitch: false).line == "Ask me again once it resets.")
		#expect(Problem.limit(.claude, resets: nil, canSwitch: false).trailing == "")
	}

	@Test func theOtherFailuresSayWhoseFaultItIsNot() {
		#expect(Problem.outage(.claude).line.hasPrefix("Anthropic's servers are busy or down"))
		#expect(Problem.outage(.chatgpt).line.hasPrefix("OpenAI's servers"))
		#expect(Problem.outage(.claude).fixes.primary == .sendAgain)
		#expect(Problem.outage(.claude).fixes.secondary == .use(.chatgpt))
		#expect(Problem.unreachable(.chatgpt).label == "Can't reach ChatGPT")
		#expect(Problem.refused(.claude).fixes.primary == .explainInstead)
		#expect(Problem.refused(.claude).line.contains("explain the idea instead"))
		#expect(Problem.engineMissing(.chatgpt).label == "Codex isn't installed")
		#expect(Problem.engineMissing(.chatgpt).fixes.primary.title == "Install Codex")
		#expect(Problem.offline(queued: 1).fixes.primary.title == "Cancel request")
		#expect(Problem.offline(queued: 3).fixes.primary.title == "Cancel 3 requests")
		#expect(Problem.offline(queued: 3).trailing == "3 queued")
	}

	@Test func theSpeechModelCardShowsTheDownloadOrWhyItStopped() {
		let downloading = Problem.speechModel(fraction: 0.62, failure: nil)
		#expect(downloading.label == "Getting my better ears · 62%")
		#expect(downloading.card { _ in }.progress == 0.62)
		#expect(downloading.card { _ in }.key == "downloads")
		let full = Problem.speechModel(fraction: 0, failure: "Needs 0.9 GB free; this Mac has 0.3 GB")
		#expect(full.variant == "speech-model/disk")
		#expect(full.fixes.primary == .freeSpace)
		#expect(full.fixes.secondary == .retryDownload)
		#expect(full.card { _ in }.progress == nil)
		let failed = Problem.speechModel(fraction: 0, failure: "The network connection was lost.")
		#expect(failed.variant == "speech-model/failed")
		#expect(failed.fixes.primary == .retryDownload)
	}

	/// At every launch Parakeet reported its files present, and the card said "Getting my better ears · 99%" while it
	/// only got ready (49 s after a new build): a model already here gets no card, and a download's end says so.
	@Test func aModelAlreadyHereOnlyGetsReady() {
		#expect(Problem.speechModel(state: .waiting, isDownloaded: true, isShown: false) == nil)
		#expect(Problem.speechModel(state: .preparing, isDownloaded: true, isShown: false) == nil)
		#expect(Problem.speechModel(state: .ready, isDownloaded: true, isShown: true) == nil)
		#expect(
			Problem.speechModel(state: .waiting, isDownloaded: false, isShown: false)
				== .speechModel(fraction: 0, failure: nil))
		#expect(
			Problem.speechModel(state: .downloading(0.4), isDownloaded: true, isShown: false)
				== .speechModel(fraction: 0.4, failure: nil))
		#expect(
			Problem.speechModel(state: .failed("x"), isDownloaded: true, isShown: false)?.variant
				== "speech-model/failed")
		let gettingReady = Problem.speechModel(state: .preparing, isDownloaded: false, isShown: true)
		#expect(gettingReady == .speechModel(fraction: nil, failure: nil))
		#expect(gettingReady?.label == "Getting my better ears ready")
		#expect(gettingReady?.variant == "speech-model/preparing")
		#expect(gettingReady?.line.contains("up to a minute after an update") == true)
		#expect(gettingReady?.card { _ in }.progress == nil)
		#expect(gettingReady?.card { _ in }.key == "downloads")
	}

	@Test func aFullDiskSaysHowMuchIsLeft() {
		#expect(Problem.diskFull(freeBytes: 300_000_000).line.hasPrefix("Only 300 MB is free"))
		#expect(Problem.gigabytes(1_900_000_000) == "1.9 GB")
		#expect(Problem.gigabytes(-5) == "0 MB")
	}

	@Test func logsItsNameItsHeadlineAndItsButtons() {
		#expect(Problem.outage(.claude).logLine == "outage · Claude is having trouble [Try again, Use ChatGPT]")
		#expect(Problem.unreachable(.claude).logLine == "unreachable · Can't reach Claude [Try again]")
		#expect(
			Problem.limit(.claude, resets: "2:30pm", canSwitch: true).logLine
				== "limit · Claude limit reached · Resets 2:30pm [Use ChatGPT, Wait]")
	}
}

@Suite struct DiskWarningTests {
	let start = Date(timeIntervalSince1970: 1_000_000)

	/// Whether each check (free bytes, seconds from the start) showed the card.
	func said(_ checks: [(Int64?, TimeInterval)]) -> [Bool] {
		var warning = DiskWarning()
		return checks.map { free, at in warning.check(free: free, now: start.addingTimeInterval(at)) }
	}

	@Test func saysItOnceThenAgainAfterFourHoursOrWhenHalfOfWhatWasLeftHasGone() {
		let checks: [(Int64?, TimeInterval)] = [
			(5_000_000_000, 0), (800_000_000, 0), (700_000_000, 60), (500_000_000, 3600),
			(390_000_000, 3700),  // under half of 800 MB
			(390_000_000, 3 * 3600), (390_000_000, 3700 + 4 * 3600),
		]
		#expect(said(checks) == [false, true, false, false, true, false, true])
	}

	@Test func roomAgainMakesTheNextFullDiskNews() {
		// Hovering around 1 GB isn't room: no card each time it crosses.
		let checks: [(Int64?, TimeInterval)] = [
			(900_000_000, 0), (1_200_000_000, 60), (950_000_000, 120), (2_000_000_000, 180), (900_000_000, 240),
		]
		#expect(said(checks) == [true, false, false, false, true])
	}

	@Test func aDiskItCouldNotReadSaysNothing() {
		#expect(said([(nil, 0)]) == [false])
	}
}

@Suite struct ProblemReportTests {
	let home = "/Users/someone"
	let now = ProblemReport.date(of: "[2026-12-05 17:00:00.000] x")!

	var log: [String] {
		[
			"[2026-12-01 09:00:00.000] heard [manual]: an old request, long gone",
			"[2026-12-05 16:00:00.000] state: idle -> listening",
			"[2026-12-05 16:00:01.000] heard [manual]: book me a table at the Ivy",
			"[2026-12-05 16:00:02.000] early start: sent 0.53 s after you stopped: book me a table",
			"[2026-12-05 16:00:05.000] reply: Booked for eight.",
			"[2026-12-05 16:00:05.100] turn 4 [claude · manual]: send 0.01 · engine 0.02 · first word 1.10 · reply 3.00 · total 3.40",
			"[2026-12-05 16:01:00.000] turn 5 [claude · followUp]: first word 2.10 · reply 4.00 · total 4.80",
			"[2026-12-05 16:02:00.000] turn 6 [chatgpt · typed]: engine 0.02 · first word 1.13 · reply 3.95 · voice 0.18",
			"[2026-12-05 16:03:00.000] task t1a2b3 [Book the Ivy]: running on claude",
			"[2026-12-05 16:03:01.000] task reply [Book the Ivy]: The table is booked.",
			"[2026-12-05 16:03:02.000] tasks cut off: said · Book the Ivy was cut off. Carry it on? [Continue, Not now]",
			"[2026-12-05 16:03:03.000] your turn: task t1a2b3 said · Sign in to OpenTable [OK]",
			"[2026-12-05 16:03:04.000] tasks lost before they began: Book the Ivy",
			"[2026-12-05 16:04:00.000] closer [thanks]: \"You're welcome.\" · 1.20 s from speech end",
			"[2026-12-05 16:04:01.000] pause read: the Mac's sound: \"The forecast is rain\"",
			"[2026-12-05 16:04:02.000] barge-in: heard a word, not a request (\"Mm-hmm.\"); carrying on",
			"[2026-12-05 16:05:00.000] reply (error): API Error: 529 Overloaded",
			"[2026-12-05 16:05:00.100] problem: outage · Claude is having trouble [Try again, Use ChatGPT]",
			"[2026-12-05 16:06:00.000] control type failed: No keys were sent. The window you were working in (in Notes) is gone \"Secret plans\".",
			"[2026-12-05 16:07:00.000] watchdog: sample saved to /Users/someone/.pixelzen/hangs/hang.txt",
			"[2026-12-05 16:07:01.000] auth: signed in as someone@example.com",
			"[2026-12-05 16:08:00.000] config: save failed: Error Domain=NSCocoaErrorDomain Code=640 \"out of space\"",
			"UserInfo={NSFilePath=/Users/someone/.pixelzen/config.json}",
			"[2026-12-05 16:09:00.000] clicktest: start (accessibility on)",
			"[2026-12-05 16:09:01.000] dev pressCard: Try again",
			"[2026-12-05 16:09:02.000] mystery: a kind nobody has checked",
		]
	}

	let facts = ProblemReport.Facts(
		app: "1.0.19 (156)", macOS: "26.3 (Build 25D125)", mac: "Mac15,6 · Apple M3 Pro · 18 GB memory",
		freeDisk: 1_900_000_000, engines: ["Engine: Claude, signed in (Max)"], voice: ["Parakeet ready"],
		permissions: ["Microphone on", "Screen Recording off"], settings: ["Hey Zen on"])

	@Test func hidesYourHomeAndEmailInWhatItSaysOfTheMacToo() {
		var facts = facts
		facts.voice = ["Parakeet failed: couldn't write /Users/someone/.cache/fluidaudio"]
		facts.engines = ["Engine: Claude, signed in as someone@example.com"]
		let text = ProblemReport.text(facts: facts, log: [], includesWords: true, now: now, home: home)
		#expect(text.contains("couldn't write ~/.cache/fluidaudio"))
		#expect(!text.contains("/Users/someone") && !text.contains("someone@example.com"))
	}

	@Test func leavesOutWhatYouSaidUnlessYouTickIt() {
		let text = ProblemReport.text(facts: facts, log: log, includesWords: false, now: now, home: home)
		for secret in [
			"book me a table", "Booked for eight", "Book the Ivy", "The table is booked", "You're welcome",
			"The forecast", "Mm-hmm", "Sign in to OpenTable", "Secret plans", "in Notes", "someone@example.com",
			"/Users/someone", "an old request",
		] {
			#expect(!text.contains(secret), "the report has \"\(secret)\"")
		}
		#expect(text.contains("task t1a2b3 […]: running on claude"))
		#expect(text.contains("tasks cut off: said · … [Continue, Not now]"))
		#expect(text.contains("your turn: task t1a2b3 said · … [OK]"))
		#expect(text.contains("tasks lost before they began: …"))
		#expect(text.contains("control type failed: No keys were sent."))
		#expect(text.contains("watchdog: sample saved to ~/.pixelzen/hangs/hang.txt"))
		#expect(text.contains("auth: signed in as …@…"))
		// Zen's own errors keep their words: they're what the report is for.
		#expect(text.contains("reply (error): API Error: 529 Overloaded"))
		#expect(text.contains("Code=640 \"out of space\" UserInfo={NSFilePath=~/.pixelzen/config.json}"))
		#expect(!text.contains("clicktest"))
		#expect(!text.contains("dev pressCard"))
		#expect(!text.contains("mystery"))
		#expect(text.contains("what you said and Zen's replies left out"))
	}

	@Test func takesWhatYouSaidWhenYouTickIt() {
		let text = ProblemReport.text(facts: facts, log: log, includesWords: true, now: now, home: home)
		#expect(text.contains("heard [manual]: book me a table at the Ivy"))
		#expect(text.contains("reply: Booked for eight."))
		#expect(text.contains("task t1a2b3 [Book the Ivy]: running on claude"))
		#expect(text.contains("closer [thanks]: \"You're welcome.\""))
		// Still never: two days back, your home folder, an email address, the harnesses' lines.
		#expect(!text.contains("an old request"))
		#expect(!text.contains("/Users/someone"))
		#expect(!text.contains("someone@example.com"))
		#expect(!text.contains("clicktest"))
		#expect(text.contains("what you said and Zen's replies included"))
	}

	@Test func saysWhatTheMacAndZenAreAndHowFastZenWas() {
		let text = ProblemReport.text(facts: facts, log: log, includesWords: false, now: now, home: home)
		#expect(text.hasPrefix("PixelZen problem report\nWritten 2026-12-05 17:00."))
		#expect(text.contains("PixelZen 1.0.19 (156)"))
		#expect(text.contains("macOS 26.3 (Build 25D125)"))
		#expect(text.contains("Free disk: 1.9 GB"))
		#expect(text.contains("Permissions: Microphone on · Screen Recording off"))
		#expect(text.contains("## Timings (3 turns in the last 48 hours)"))
		#expect(text.contains("claude, median/90th: first word 2.1/2.1 s · reply 4.0/4.0 s · total 4.8/4.8 s"))
		#expect(text.contains("chatgpt, median/90th: first word 1.1/1.1 s · reply 4.0/4.0 s"))
		let errors = text.components(separatedBy: "## Recent errors")[1].components(separatedBy: "## Recent log")[0]
		#expect(errors.contains("reply (error): API Error: 529 Overloaded"))
		#expect(errors.contains("problem: outage"))
		#expect(errors.contains("config: save failed"))
		#expect(!errors.contains("state: idle"))
		#expect(text.contains("No audio: Zen keeps none."))
	}

	@Test func aQuietLogSaysSo() {
		let text = ProblemReport.text(facts: facts, log: [], includesWords: false, now: now, home: home)
		#expect(text.contains("None in the last 48 hours."))
		#expect(text.contains("## Timings (0 turns"))
	}

	@Test func percentilesPickFromWhatWasMeasured() {
		#expect(ProblemReport.percentile([3, 1, 2], 0.5) == 2)
		#expect(ProblemReport.percentile([1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 0.9) == 9)
		#expect(ProblemReport.percentile([], 0.5) == 0)
	}

	@MainActor @Test func reportsEffectiveLocalVoiceProvidersEvenForLegacyCloudConfig() {
		var legacy = Config()
		legacy.speechToText.provider = .claude
		legacy.textToSpeech.provider = .openai
		#expect(ReportModel.voiceSummary(config: legacy) == "Voice: hears with parakeet, speaks with kokoro")

		var local = Config()
		local.speechToText.provider = .apple
		local.textToSpeech.provider = .system
		#expect(ReportModel.voiceSummary(config: local) == "Voice: hears with apple, speaks with system")
	}
}

@Suite struct BrainStartFailureTests {
	/// A request whose brain can't start (its engine's tool not installed) says why once the request has gone out: the
	/// app sets up what waits for the answer after sending it, so a card told inside `say` was undone at once and Zen
	/// showed "thinking" for good. Once for requests sent together.
	@MainActor @Test func saysWhyOnceTheRequestHasGoneAndOnceForRequestsSentTogether() async throws {
		let bridge = BrainBridge(config: Config())
		bridge.isEngineMissingForTest = true
		var told = 0
		bridge.onEvent = { event in
			switch event {
			case .engineMissing, .problem: told += 1
			default: break
			}
		}
		bridge.say(text: "Count to three", seq: 1)
		bridge.steer(text: "and then to four", seq: 1)
		#expect(told == 0)
		for _ in 0..<100 where told == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
		try await Task.sleep(nanoseconds: 50_000_000)
		#expect(told == 1)
		bridge.say(text: "Count to five", seq: 2)
		for _ in 0..<100 where told == 1 { try await Task.sleep(nanoseconds: 10_000_000) }
		#expect(told == 2)
	}
}
