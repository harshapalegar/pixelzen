import AppKit
import Foundation
import Testing

@testable import PixelZen

@Suite struct TypingTargetTests {
	private let start = Date(timeIntervalSinceReferenceDate: 2_000_000)
	private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }
	private let notes = Front(pid: 1, app: "Notes", window: 10)
	/// Where it was working, and something else came to the front.
	private var switched: Lost { Lost(was: notes, reason: .switched) }
	private let safari = Front(pid: 2, app: "Safari", window: 20)
	private func safari(since seconds: TimeInterval?) -> Front {
		Front(pid: 2, app: "Safari", window: 20, since: seconds.map(at))
	}

	@Test func whereItHasntWorkedOrStillWorksIsFine() {
		var target = TypingTarget()
		#expect(target.lost("", front: safari, handsOnAt: at(5)) == nil)
		target.was("", at: notes, isAct: true, now: at(0))
		#expect(target.lost("", front: notes, handsOnAt: at(5)) == nil)
		#expect(target.lost("", front: Front(pid: 1, app: "Notes"), handsOnAt: at(5)) == nil)  // window unknown
		#expect(target.lost("", front: nil, handsOnAt: at(5)) == nil)
		// Zen's own window was in front: it isn't known where it worked.
		target.was("", at: nil, isAct: true, now: at(0))
		#expect(target.lost("", front: safari, handsOnAt: at(5)) == nil)
	}

	@Test func youClickedOrTypedSomewhereElse() {
		var target = TypingTarget()
		target.was("", at: notes, isAct: true, now: at(0))
		#expect(target.lost("", front: safari(since: at(1).timeIntervalSince(start)), handsOnAt: at(1)) == switched)
		#expect(target.lost("", front: Front(pid: 1, app: "Notes", window: 11), handsOnAt: at(1)) == switched)
		// Before it looked: that's what it saw.
		#expect(target.lost("", front: safari(since: nil), handsOnAt: at(-1)) == nil)
	}

	@Test func anotherConversationActedThere() {
		var target = TypingTarget()
		target.was("", at: notes, isAct: false, now: at(0))
		target.was("t1", at: safari, isAct: false, now: at(1))  // only looked
		#expect(target.lost("", front: safari(since: 0.5), handsOnAt: .distantPast) == nil)
		target.was("t1", at: safari, isAct: true, now: at(2))
		#expect(target.lost("", front: safari(since: 0.5), handsOnAt: .distantPast) == switched)
		// Its own acts don't count against it.
		#expect(target.lost("t1", front: notes, handsOnAt: .distantPast) == nil)
	}

	@Test func whatComesForwardSoonAfterIsItsDoingAndLaterNot() {
		var target = TypingTarget()
		target.was("", at: notes, isAct: true, now: at(0))
		#expect(target.lost("", front: safari(since: 2), handsOnAt: .distantPast) == nil)
		#expect(
			target.lost("", front: safari(since: TypingTarget.settleSeconds + 1), handsOnAt: .distantPast) == switched)
		#expect(target.lost("", front: safari(since: nil), handsOnAt: .distantPast) == nil)  // not seen coming
		// It waited for it.
		target.waited("", now: at(10))
		#expect(target.lost("", front: safari(since: 12), handsOnAt: .distantPast) == nil)
		#expect(target.lost("", front: safari(since: 14), handsOnAt: .distantPast) == switched)
		// A command it ran can take any time.
		target.usedAnotherTool("")
		#expect(target.lost("", front: safari(since: 100), handsOnAt: .distantPast) == nil)
		#expect(target.lost("", front: safari(since: 100), handsOnAt: at(50)) == switched)
		// A look resets that.
		target.was("", at: notes, isAct: false, now: at(200))
		#expect(target.lost("", front: safari(since: 300), handsOnAt: .distantPast) == switched)
	}

	@Test func youHadZenOpenSomething() {
		var target = TypingTarget()
		target.was("t1", at: notes, isAct: true, now: at(0))
		target.youSwitched(now: at(1))
		#expect(target.lost("t1", front: safari(since: 1), handsOnAt: .distantPast) == switched)
	}

	@Test func pressedInAnAppBehindIsWhereItWorks() {
		var target = TypingTarget()
		target.was("", at: notes, isAct: true, isBehind: true, now: at(0))
		#expect(target.lost("", front: safari(since: nil), handsOnAt: .distantPast) == switched)
		#expect(target.lost("", front: notes, handsOnAt: .distantPast) == nil)  // it came forward
		// A click goes where it points, not to the app in front.
		#expect(target.lost("", front: safari(since: nil), handsOnAt: .distantPast, isClick: true) == nil)
	}

	@Test func aClickIsRefusedAsKeysAre() {
		var target = TypingTarget()
		target.was("", at: notes, isAct: true, now: at(0))
		#expect(target.lost("", front: safari(since: 1), handsOnAt: at(1), isClick: true) == switched)
		#expect(target.lost("", front: safari(since: 1), handsOnAt: .distantPast, isClick: true) == nil)
	}

	@Test func aNewRequestStartsFromWhatsInFront() {
		var target = TypingTarget()
		target.was("", at: notes, isAct: true, now: at(0))
		target.was("t1", at: notes, isAct: true, now: at(0))
		target.startsOver("")
		#expect(target.lost("", front: safari, handsOnAt: at(5)) == nil)
		#expect(target.lost("t1", front: safari, handsOnAt: at(5)) == switched)  // a task's own request goes on
	}

	@Test func aMoveToAnotherSpaceIsSomewhereElse() {
		var target = TypingTarget()
		let space = Lost(was: notes, reason: .space)
		target.was("", at: notes, isAct: false, now: at(0))  // it looked
		// You swiped to another desktop: no key, no button. Keys would go to what's in front there.
		#expect(target.lost("", front: safari, handsOnAt: .distantPast, spaceAt: at(5)) == space)
		let otherNote = Front(pid: 1, app: "Notes", window: 12)
		#expect(target.lost("", front: otherNote, handsOnAt: .distantPast, spaceAt: at(5)) == space)
		#expect(target.lost("", front: Front(pid: 1, app: "Notes"), handsOnAt: .distantPast, spaceAt: at(5)) == space)
		// Its window is off screen there too: the move is what's said.
		let isOffScreen: (CGWindowID) -> Bool = { _ in false }
		#expect(
			target.lost("", front: safari, handsOnAt: .distantPast, spaceAt: at(5), isShown: isOffScreen) == space)
		#expect(target.lost("", front: safari, handsOnAt: .distantPast, spaceAt: at(5), isClick: true) == space)
		// And back again, or a window on every desktop: the same window.
		#expect(target.lost("", front: notes, handsOnAt: .distantPast, spaceAt: at(5)) == nil)
		// Before it looked: that's what it saw.
		#expect(target.lost("", front: safari, handsOnAt: .distantPast, spaceAt: at(-1)) == nil)
		// What its own step opened came up on its own Space a moment later; long after, it didn't.
		target.was("", at: notes, isAct: true, now: at(10))
		#expect(target.lost("", front: safari(since: 11), handsOnAt: .distantPast, spaceAt: at(11)) == nil)
		let late = at(10 + TypingTarget.settleSeconds + 1)
		#expect(target.lost("", front: safari(since: 11), handsOnAt: .distantPast, spaceAt: late) == space)
		// A command it ran can move it any time.
		target.usedAnotherTool("")
		#expect(target.lost("", front: safari(since: 11), handsOnAt: .distantPast, spaceAt: late) == nil)
	}

	@Test func aWindowThatClosedUnderItIsSomewhereElse() {
		var target = TypingTarget()
		let closed = Lost(was: notes, reason: .closed)
		let isShown: (CGWindowID) -> Bool = { $0 != 10 }  // the note's window is gone
		let otherNote = Front(pid: 1, app: "Notes", window: 11)
		target.was("", at: notes, isAct: false, now: at(0))  // it looked
		#expect(target.lost("", front: otherNote, handsOnAt: .distantPast, isShown: isShown) == closed)
		#expect(
			target.lost("", front: Front(pid: 1, app: "Notes"), handsOnAt: .distantPast, isShown: isShown) == closed)
		#expect(target.lost("", front: safari, handsOnAt: .distantPast, isClick: true, isShown: isShown) == closed)
		#expect(target.lost("", front: otherNote, handsOnAt: .distantPast) == nil)  // still there
		// It closed it itself (Save closes its sheet, Send its message): what's under it takes the keys.
		target.was("", at: notes, isAct: true, now: at(10))
		#expect(target.lost("", front: otherNote, handsOnAt: .distantPast, isShown: isShown) == nil)
		#expect(target.lost("", front: notes, handsOnAt: .distantPast, isShown: isShown) == nil)
		// Unless you, or another task, did something since.
		#expect(target.lost("", front: otherNote, handsOnAt: at(11), isShown: isShown) == closed)
		target.was("t1", at: safari, isAct: true, now: at(12))
		#expect(target.lost("", front: otherNote, handsOnAt: .distantPast, isShown: isShown) == closed)
		// Pressed in an app behind: no window to lose.
		target.was("", at: Front(pid: 1, app: "Notes"), isAct: true, isBehind: true, now: at(20))
		#expect(target.lost("", front: otherNote, handsOnAt: at(21), isShown: { _ in false }) == nil)
	}
}

@Suite struct OpenedAppTests {
	@Test func itsKeysWaitUntilItsInFront() {
		let starting = OpenedApp.State(isInFront: false, isReady: false, comesForward: true, isRunning: true)
		#expect(OpenedApp.next(starting, waited: 0.6) == .wait)  // it used to be given 0.6 s
		#expect(OpenedApp.next(starting, waited: OpenedApp.patience) == .behind)
		let front = OpenedApp.State(isInFront: true, isReady: false, comesForward: true, isRunning: true)
		#expect(OpenedApp.next(front, waited: 1) == .wait)
		#expect(OpenedApp.next(front, waited: OpenedApp.patience) == .ready)
		let ready = OpenedApp.State(isInFront: true, isReady: true, comesForward: true, isRunning: true)
		#expect(OpenedApp.next(ready, waited: 0) == .ready)  // one that ran already has its windows
		// In the menu bar: only a moment.
		let menuBar = OpenedApp.State(isRunning: true)
		#expect(OpenedApp.next(menuBar, waited: 0.5) == .wait)
		#expect(OpenedApp.next(menuBar, waited: OpenedApp.moment) == .ready)
	}

	@Test func aFirstLaunchIsGivenLongerAndWaitsForItsWindow() {
		// Nothing by that name runs yet: a first launch, or one macOS checks first.
		let notYet = OpenedApp.State(isNew: true)
		#expect(OpenedApp.next(notYet, waited: OpenedApp.patience) == .wait)  // 8 s was the most
		#expect(OpenedApp.next(notYet, waited: OpenedApp.startPatience) == .notStarted)
		// By another name: another app of yours came to the front.
		let renamed = OpenedApp.State(isNew: true, hasFrontChanged: true)
		#expect(OpenedApp.next(renamed, waited: 0.5) == .wait)
		#expect(OpenedApp.next(renamed, waited: OpenedApp.moment) == .ready)
		// Started, not done launching, not in front yet.
		let launching = OpenedApp.State(comesForward: true, isRunning: true, isNew: true)
		#expect(OpenedApp.next(launching, waited: OpenedApp.patience) == .wait)
		#expect(OpenedApp.next(launching, waited: OpenedApp.startPatience) == .behind)
		// Done launching and still behind: as long as for one that ran already.
		let launched = OpenedApp.State(isReady: true, comesForward: true, isRunning: true, isNew: true)
		#expect(OpenedApp.next(launched, waited: OpenedApp.patience) == .behind)
		// In front and done launching, without its window yet (an Electron app's comes seconds later).
		let windowless = OpenedApp.State(
			isInFront: true, isReady: true, comesForward: true, isRunning: true, isNew: true)
		#expect(OpenedApp.next(windowless, waited: OpenedApp.patience) == .wait)
		#expect(OpenedApp.next(windowless, waited: OpenedApp.startPatience) == .noWindow)
		var shown = windowless
		shown.hasWindow = true
		#expect(OpenedApp.next(shown, waited: 0.2) == .ready)
	}

	@Test func anAppGoesByItsNamesAndItsFiles() {
		let code = URL(fileURLWithPath: "/Applications/Visual Studio Code.app")
		for name in ["Visual Studio Code", "code", "com.microsoft.VSCode", "Visual Studio Code.app"] {
			#expect(OpenedApp.goes(by: name, localizedName: "Code", bundleID: "com.microsoft.VSCode", file: code))
		}
		#expect(!OpenedApp.goes(by: "Visual", localizedName: "Code", bundleID: "com.microsoft.VSCode", file: code))
		#expect(
			OpenedApp.goes(
				by: "/System/Applications/Notes.app", localizedName: "Notes", bundleID: "com.apple.Notes", file: nil))
	}
}

@Suite struct ControlToolTests {
	@Test func zensOwnToolsAreToldFromTheRest() {
		for tool in ["mcp__zen__type", "type", "mcp__zen__computer_batch", "left_click", "ui_elements"] {
			#expect(ControlAction.isControl(tool: tool))
		}
		for tool in ["Bash", "mcp__zen__start_task", "mcp__other__type", "commandExecution", "Read"] {
			#expect(!ControlAction.isControl(tool: tool))
		}
	}

	@Test func whatALockedScreenWouldGet() {
		let sent: [ControlAction.Name] = [.leftClick, .doubleClick, .leftClickDrag, .type, .key, .holdKey, .typeInto]
		for name in sent { #expect(name.sendsEvents) }
		for name in [ControlAction.Name.leftMouseUp, .press, .screenshot, .wait, .uiElements, .readClipboard] {
			#expect(!name.sendsEvents)
		}
		#expect(ControlAction.Name.scroll.sendsEvents && !ControlAction.Name.scroll.isAct)
	}

	/// macOS's own lock flag can still say unlocked while its login window is in front (seen on 26.3).
	@Test func theLoginWindowOrScreenSaverInFrontIsALockedScreen() {
		#expect(LockScreen.isInFront(bundleID: "com.apple.loginwindow"))
		#expect(LockScreen.isInFront(bundleID: "com.apple.ScreenSaver.Engine"))
		#expect(!LockScreen.isInFront(bundleID: "com.apple.Notes"))
		#expect(!LockScreen.isInFront(bundleID: nil))
	}
}

@Suite struct SignInMarkTests {
	private func report(_ statuses: [String: String]) -> MCPStatusReport {
		MCPStatusReport(
			servers: statuses.map { .init(name: $0.key, status: $0.value, error: nil, source: nil, tools: nil) },
			problems: [])
	}

	/// A server that asked for a page mid-call was connected all along: it doesn't wait for a sign-in.
	@Test func onlyThoseStillNeedingItKeepTheirMark() {
		let marked: Set = ["linear", "notion", "github", "gone"]
		let now = report(["linear": "needs-auth", "notion": "connected", "github": "pending"])
		#expect(now.stillSigningIn(marked) == ["linear", "github", "gone"])
		#expect(report(["linear": "failed"]).stillSigningIn(["linear"]).isEmpty)
	}
}
