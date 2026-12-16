import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

/// The sign-in prompt on a signed-out Mac: what the talk key, dictation, show, the brush, the shortcuts and typed
/// requests answer with. Keys go through the real monitor and router (no event tap).
@Suite(.serialized) @MainActor struct SignInPromptTests {
	private let leftOption: Int64 = 58
	private let leftShift: Int64 = 56
	private let rightCommand: Int64 = 54
	private let leftControl: Int64 = 59
	private let leftArrow: Int64 = 123
	private let optionDown = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20)
	private let shiftOptionDown = CGEventFlags(
		rawValue: CGEventFlags.maskShift.rawValue | 0x02 | CGEventFlags.maskAlternate.rawValue | 0x20)
	private let commandOptionDown = CGEventFlags(
		rawValue: CGEventFlags.maskCommand.rawValue | 0x10 | CGEventFlags.maskAlternate.rawValue | 0x20)
	private let controlOptionDown = CGEventFlags(
		rawValue: CGEventFlags.maskControl.rawValue | 0x01 | CGEventFlags.maskAlternate.rawValue | 0x20)

	/// A Zen launched signed out: locked, the keys watched, nothing else started.
	private func lockedZen(_ nudge: SignInNudge = .signIn) -> (Controller, Counter) {
		let controller = Controller(config: Config(), dictationKeys: DictationKeyMonitor(watchesKeyboard: false))
		controller.lockForLicense(isQuiet: true)
		controller.signInNudge = { nudge }
		let opened = Counter()
		controller.onSignIn = { opened.count += 1 }
		// What watchKeysWhileLocked() wires, without installing a real event tap in the test runner.
		controller.dictationKeys.onEvent = { [weak controller] event in controller?.keyEvent(event) }
		return (controller, opened)
	}

	/// Lets what the key monitor queued on main run (it dispatches each gesture with DispatchQueue.main.async).
	private func drain() async {
		await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
	}

	private func isPrompting(_ controller: Controller, _ nudge: SignInNudge = .signIn) -> Bool {
		let model = controller.hud.model
		guard model.phase == .moment, let card = model.moment else { return false }
		return card.label == nudge.label && card.text == nudge.headline && card.detail == nudge.detail
			&& card.primary?.title == nudge.button && card.secondary?.title == "Not now"
	}

	private func press(_ controller: Controller, flags: CGEventFlags, key: Int64, at t: Date) {
		controller.dictationKeys.receive(type: .flagsChanged, keyCode: key, flags: flags, at: t)
	}

	private func release(_ controller: Controller, key: Int64, at t: Date) {
		controller.dictationKeys.receive(type: .flagsChanged, keyCode: key, flags: [], at: t)
	}

	// MARK: The talk key (Option)

	@Test func holdingOptionAndLettingGoShowsThePrompt() async {
		let (zen, _) = lockedZen()
		let t0 = Date()
		press(zen, flags: optionDown, key: leftOption, at: t0)
		await drain()
		#expect(!isPrompting(zen), "not while it's still held: it might be ⌥← coming")
		release(zen, key: leftOption, at: t0.addingTimeInterval(0.6))
		await drain()
		#expect(isPrompting(zen))
		#expect(zen.hud.model.deadlineTotal == Controller.signInPromptSeconds, "long enough to read and click")
		#expect(zen.hud.model.moment?.key == Controller.signInPromptKey)
	}

	@Test func aQuickTapOfOptionShowsNothing() async {
		let (zen, _) = lockedZen()
		let t0 = Date()
		press(zen, flags: optionDown, key: leftOption, at: t0)
		release(zen, key: leftOption, at: t0.addingTimeInterval(0.1))
		await drain()
		#expect(!isPrompting(zen))
	}

	@Test func doubleTappingOptionForHandsFreeShowsThePromptAndLeavesNothingLocked() async {
		let (zen, _) = lockedZen()
		let t0 = Date()
		press(zen, flags: optionDown, key: leftOption, at: t0)
		release(zen, key: leftOption, at: t0.addingTimeInterval(0.1))
		press(zen, flags: optionDown, key: leftOption, at: t0.addingTimeInterval(0.2))
		release(zen, key: leftOption, at: t0.addingTimeInterval(0.3))
		await drain()
		#expect(isPrompting(zen))
		// The hands-free lock was dropped: the next press starts afresh (and prompts again), it doesn't "finish".
		zen.hud.hide()
		zen.hud.model.status = ""
		let t1 = t0.addingTimeInterval(2)
		press(zen, flags: optionDown, key: leftOption, at: t1)
		release(zen, key: leftOption, at: t1.addingTimeInterval(0.6))
		await drain()
		#expect(isPrompting(zen))
	}

	@Test func optionUsedInAChordLikeOptionArrowShowsNothing() async {
		let (zen, _) = lockedZen()
		let t0 = Date()
		press(zen, flags: optionDown, key: leftOption, at: t0)
		await drain()
		// ⌥← (moves by a word), well after the 0.3 s tap window, then a long hold before letting go.
		zen.dictationKeys.receive(type: .keyDown, keyCode: leftArrow, at: t0.addingTimeInterval(0.5))
		zen.dictationKeys.receive(type: .keyDown, keyCode: leftArrow, at: t0.addingTimeInterval(0.7))
		await drain()
		release(zen, key: leftOption, at: t0.addingTimeInterval(1.2))
		await drain()
		#expect(!isPrompting(zen))
		// A plain hold after it still prompts.
		let t1 = t0.addingTimeInterval(3)
		press(zen, flags: optionDown, key: leftOption, at: t1)
		release(zen, key: leftOption, at: t1.addingTimeInterval(0.6))
		await drain()
		#expect(isPrompting(zen))
	}

	@Test func optionClickShowsNothing() async {
		let (zen, _) = lockedZen()
		let t0 = Date()
		press(zen, flags: optionDown, key: leftOption, at: t0)
		await drain()
		zen.dictationKeys.receive(type: .leftMouseDown, keyCode: 0, at: t0.addingTimeInterval(0.5))
		release(zen, key: leftOption, at: t0.addingTimeInterval(0.9))
		await drain()
		#expect(!isPrompting(zen))
	}

	@Test func typingWithoutOptionNeverReachesTheController() async {
		let (zen, _) = lockedZen()
		var reported = 0
		zen.dictationKeys.onOtherInput = { reported += 1 }
		zen.unlockForLicense()  // clears it, as the prompt does once the press ends
		zen.lockForLicense(isQuiet: true)
		zen.dictationKeys.receive(type: .keyDown, keyCode: leftArrow)
		await drain()
		#expect(reported == 0)
		#expect(zen.dictationKeys.onOtherInput == nil)
	}

	// MARK: Dictation, show, the brush

	@Test func holdingShiftOptionToDictateShowsThePrompt() async {
		let (zen, _) = lockedZen(.deactivated)
		let t0 = Date()
		zen.dictationKeys.receive(
			type: .flagsChanged, keyCode: leftShift,
			flags: CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x02), at: t0)
		press(zen, flags: shiftOptionDown, key: leftOption, at: t0.addingTimeInterval(0.05))
		release(zen, key: leftOption, at: t0.addingTimeInterval(1))
		zen.dictationKeys.receive(type: .flagsChanged, keyCode: leftShift, flags: [], at: t0.addingTimeInterval(1.05))
		await drain()
		#expect(isPrompting(zen, .deactivated))
	}

	@Test func holdingOptionCommandToShowShowsThePrompt() async {
		let (zen, _) = lockedZen(.deactivated)
		let t0 = Date()
		press(zen, flags: optionDown, key: leftOption, at: t0)
		press(zen, flags: commandOptionDown, key: rightCommand, at: t0.addingTimeInterval(0.05))
		press(zen, flags: optionDown, key: rightCommand, at: t0.addingTimeInterval(0.9))
		release(zen, key: leftOption, at: t0.addingTimeInterval(0.95))
		await drain()
		#expect(isPrompting(zen, .deactivated))
	}

	@Test func holdingTheBrushChordShowsThePromptOnceItWouldShow() async throws {
		let (zen, _) = lockedZen(.deactivated)
		press(zen, flags: optionDown, key: leftOption, at: Date())
		press(zen, flags: controlOptionDown, key: leftControl, at: Date())
		// The brush reveals 0.2 s into the hold, on a timer.
		try await Task.sleep(nanoseconds: 450_000_000)
		await drain()
		#expect(isPrompting(zen, .deactivated))
		press(zen, flags: optionDown, key: leftControl, at: Date())
		release(zen, key: leftOption, at: Date())
		await drain()
		#expect(isPrompting(zen, .deactivated), "letting go doesn't replace it")
	}

	// MARK: Shortcuts and typed requests

	@Test func everyOtherWayInShowsThePromptToo() {
		let ways: [(String, (Controller) -> Void)] = [
			("⌘J talk", { $0.talkNow() }),
			("typed request", { $0.send(typed: "what's on my calendar") }),
			("dropped file", { $0.attach(files: [URL(fileURLWithPath: "/tmp/notes.txt")]) }),
			("continue a cut-off task", { $0.continueTask(job: "job-1") }),
			("message a task", { $0.message(task: "job-1", text: "and the tests") }),
			("talk on a thread", { $0.continueConversation(sessionId: "s-1") }),
			("the menu bar / shortcut route", { $0.showSignInPrompt() }),
		]
		for (name, way) in ways {
			let (zen, _) = lockedZen(.signIn)
			way(zen)
			#expect(isPrompting(zen, .signIn), "\(name)")
		}
	}

	@Test func theButtonOpensSignInAndPutsThePromptAway() throws {
		let (zen, opened) = lockedZen()
		zen.talkNow()
		let button = try #require(zen.hud.model.moment?.primary)
		#expect(button.title == "Sign in")
		button.perform()
		#expect(opened.count == 1)
	}

	@Test func eachKindOfSignedOutMacGetsItsOwnWords() {
		for nudge in SignInNudge.allCases {
			let (zen, _) = lockedZen(nudge)
			zen.talkNow()
			#expect(isPrompting(zen, nudge), "\(nudge)")
		}
	}

	// MARK: How the card opens

	/// It opened drawn as it is: the listening bar the HUD starts as (or the last card) was cross-fading through it as
	/// it grew out of the notch. Once open, changes animate again.
	@Test func theCardOpensWithItsOwnWordsNotACrossFadeFromTheLastOne() async throws {
		let (zen, _) = lockedZen()
		#expect(zen.hud.model.phase == .listening, "where a new HUD starts")
		zen.talkNow()
		#expect(zen.hud.model.phase == .moment)
		#expect(!zen.hud.model.animatesChanges, "drawn as it is while it opens")
		try await Task.sleep(nanoseconds: 400_000_000)
		#expect(zen.hud.model.isVisible)
		#expect(zen.hud.model.animatesChanges, "open: later changes animate")
		// Pressed again while it's up: it stays up and animates (it isn't opening).
		zen.talkNow()
		#expect(zen.hud.model.animatesChanges)
	}

	/// Signed out: a click on Zen in the notch (or the shortcut, or the desktop Zen) shows the card instead of opening the
	/// conversation.
	@Test func clickingZenInTheNotchShowsTheCardInsteadOfOpening() {
		let (zen, _) = lockedZen(.deactivated)
		let island = NotchIsland()
		island.isOpeningBlocked = { [weak zen] in zen?.isLicenseLocked ?? false }
		island.onBlockedOpen = { [weak zen] in zen?.showSignInPrompt() }
		island.expand()
		#expect(!island.isExpanded)
		#expect(isPrompting(zen, .deactivated))
		island.toggleExpanded()
		#expect(!island.isExpanded)
	}

	// MARK: Signed in, or paused

	@Test func signedInThereIsNoPrompt() async {
		let zen = Controller(config: Config(), dictationKeys: DictationKeyMonitor(watchesKeyboard: false))
		zen.signInNudge = { .signIn }
		zen.dictationKeys.onEvent = { [weak zen] event in zen?.keyEvent(event) }
		// Licensed but not started yet (setup still finishing): the keys do nothing at all.
		let t0 = Date()
		press(zen, flags: optionDown, key: leftOption, at: t0)
		release(zen, key: leftOption, at: t0.addingTimeInterval(0.6))
		await drain()
		#expect(!isPrompting(zen))
		#expect(zen.hud.model.moment == nil)
	}

	@Test func signingInMidPressDropsIt() async {
		let (zen, _) = lockedZen()
		let t0 = Date()
		press(zen, flags: optionDown, key: leftOption, at: t0)
		await drain()
		zen.unlockForLicense()
		#expect(zen.dictationKeys.onOtherInput == nil)
		release(zen, key: leftOption, at: t0.addingTimeInterval(0.6))
		await drain()
		#expect(!isPrompting(zen))
	}
}

@MainActor private final class Counter {
	var count = 0
}

/// The words themselves: short enough for the notch, and honest: PixelZen is free.
@Suite struct SignInNudgeCopyTests {
	/// The card's header holds one line beside Zen; the main line two lines at most; the buttons sit side by side at
	/// half the card's width each.
	@Test func theWordsFitTheCard() {
		for nudge in SignInNudge.allCases {
			#expect(nudge.label.count <= 18, "\(nudge): \(nudge.label)")
			#expect(nudge.headline.count <= 32, "\(nudge): \(nudge.headline)")
			#expect(!nudge.detail.isEmpty && nudge.detail.count <= 100, "\(nudge): \(nudge.detail)")
			#expect(nudge.detail.hasSuffix("."), "\(nudge): a sentence")
			#expect(nudge.button.count <= 16, "\(nudge): \(nudge.button)")
		}
	}

	@Test func nothingToPay() {
		#expect(SignInNudge.signIn.detail.contains("free"))
		#expect(SignInNudge.deactivated.detail == "Sign in to use Zen here again.")
		for nudge in SignInNudge.allCases {
			let words = (nudge.label + nudge.headline + nudge.detail + nudge.button).lowercased()
			for paid in ["$", "subscri", "plan", "trial", "free day", "/yr", "year", "key", "buy", "price"] {
				#expect(!words.contains(paid), "\(nudge) mentions \(paid)")
			}
		}
	}

	@Test func theCardIsSkyBlueWithZenAwake() {
		for nudge in SignInNudge.allCases {
			let card = Controller.signInMoment(nudge, signIn: {}, dismiss: {})
			#expect(card.labelColor == ZenColor.dial && card.dot == ZenColor.sky)
			#expect(card.labelColor != ZenColor.mint, "never mint: that's Task done")
			#expect(card.trailing.isEmpty)
			#expect(card.key == Controller.signInPromptKey)
		}
	}

	@Test func notNowPutsTheCardAway() {
		var signedIn = 0
		var dismissed = 0
		let card = Controller.signInMoment(.signIn, signIn: { signedIn += 1 }, dismiss: { dismissed += 1 })
		card.secondary?.perform()
		#expect(dismissed == 1 && signedIn == 0)
		card.primary?.perform()
		#expect(signedIn == 1)
	}
}
