import AppKit
import ApplicationServices
import Testing

@testable import PixelZen

/// A number stands for the control it was listed with. Every list counted from 1 and only the newest was kept: "press
/// 2", chosen from the list before, pressed the newest list's second control.
@Suite struct ControlListsTests {
	private func listing(_ labels: [String]) -> UIElements.Listing {
		var listing = UIElements.Listing()
		listing.elements = labels.map { label in
			UIElements.Element(
				ref: AXUIElementCreateSystemWide(), kind: "button", label: label, value: nil, frame: nil, place: .app,
				isVisible: true)
		}
		return listing
	}

	private let window = AXUIElementCreateSystemWide()
	private let zen = NSRunningApplication.current

	private func otherApp() throws -> NSRunningApplication {
		try #require(
			NSWorkspace.shared.runningApplications.first { $0.processIdentifier != zen.processIdentifier })
	}

	@Test func everyListHasNumbersOfItsOwn() throws {
		var lists = ControlLists()
		#expect(lists.isEmpty)
		#expect(lists.find(1) == nil)
		let mail = lists.add(listing(["Send", "Delete"]), app: zen, window: window)
		// A task lists another app, or a press answers with the window's new list.
		let music = lists.add(listing(["Play", "Shuffle", "Next"]), app: try otherApp(), window: window)
		#expect(mail.numbers == 1..<3)
		#expect(music.numbers == 3..<6)
		#expect(lists.find(2)?.element.label == "Delete")
		#expect(lists.find(2)?.list.app == zen)
		#expect(lists.find(3)?.element.label == "Play")
		#expect(lists.find(5)?.element.label == "Next")
		#expect(lists.find(6) == nil)
		#expect(lists.find(0) == nil)
		#expect(lists.find(-1) == nil)
		#expect(lists.find(.max) == nil)
		#expect(!lists.isEmpty)
	}

	@Test func theNewestListOfAnAppIsKnown() throws {
		var lists = ControlLists()
		let first = lists.add(listing(["Send"]), app: zen, window: window)
		let other = lists.add(listing(["Play"]), app: try otherApp(), window: window)
		#expect(lists.isLatest(first))  // only another app was listed since
		#expect(lists.isLatest(other))
		let second = lists.add(listing(["Send", "Cancel"]), app: zen, window: window)
		#expect(!lists.isLatest(first))
		#expect(lists.isLatest(second))
		#expect(lists.latest(of: zen)?.first == second.first)
		// A window with no controls is the app's newest list too, with no number of its own.
		_ = lists.add(listing([]), app: zen, window: window)
		#expect(!lists.isLatest(second))
		#expect(lists.find(second.first)?.element.label == "Send")
		#expect(lists.add(listing(["OK"]), app: zen, window: window).first == second.first + 2)
	}

	@Test func onlyTheLatestAreKept() {
		var lists = ControlLists()
		for index in 0...ControlLists.kept {
			_ = lists.add(listing(["Button \(index)"]), app: zen, window: window)
		}
		#expect(lists.find(1) == nil)
		#expect(lists.find(2)?.element.label == "Button 1")
		#expect(lists.find(ControlLists.kept + 1)?.element.label == "Button \(ControlLists.kept)")
	}

	@Test func numbersStartOverWithoutEverMeaningTwoControls() {
		var lists = ControlLists()
		let many = (0..<UIElements.maxListed).map { "Row \($0)" }
		var kept: [ControlLists.List] = []
		var startedOver = 0
		// Enough of the longest lists to count to the end twice.
		for _ in 0..<(2 * ControlLists.highest / UIElements.maxListed) {
			let list = lists.add(listing(many), app: zen, window: window)
			#expect(list.first >= 1)
			#expect(list.numbers.upperBound - 1 <= ControlLists.highest)
			let isShared = kept.contains { $0.numbers.overlaps(list.numbers) }
			#expect(!isShared)
			if let before = kept.last, list.first < before.first { startedOver += 1 }
			kept = (kept + [list]).suffix(ControlLists.kept)
			// Every list still kept is found by its own numbers.
			#expect(kept.allSatisfy { lists.find($0.first)?.list.first == $0.first })
		}
		#expect(startedOver == 2)
	}

	/// A step the user allowed on a card is checked again, whatever its list: the card may have waited while the window
	/// changed (FOUNDATION-PLAN §6). Otherwise only a number from an older list is.
	@Test func anAllowedStepGoesAheadOnlyOnWhatWasAllowed() {
		var asked: [String] = []
		func problem(
			isLatest: Bool, isApproved: Bool, now: String?, hasWindow: Bool = true
		) -> String? {
			ControlLists.problem(
				number: 7, listed: "Send", isLatestList: isLatest, isApproved: isApproved,
				label: {
					asked.append("label")
					return now
				},
				hasWindow: {
					asked.append("window")
					return hasWindow
				})
		}
		// Nobody was asked about it, from the latest list: nothing to read again.
		#expect(problem(isLatest: true, isApproved: false, now: "Delete") == nil)
		#expect(asked.isEmpty)
		// From an older list: it must still read as listed.
		#expect(problem(isLatest: false, isApproved: false, now: "Send") == nil)
		#expect(problem(isLatest: false, isApproved: false, now: "Delete")?.contains("since that list") == true)
		#expect(problem(isLatest: false, isApproved: false, now: nil) == nil)
		// Allowed: also from the latest list, and in a window still there.
		#expect(problem(isLatest: true, isApproved: true, now: "Send") == nil)
		#expect(
			problem(isLatest: true, isApproved: true, now: "Delete")
				== "[7] was \"Send\" when the user allowed it and now reads \"Delete\", so Zen didn't do it. "
				+ "Call ui_elements again.")
		#expect(problem(isLatest: true, isApproved: true, now: nil)?.contains("can't be read now") == true)
		asked = []
		#expect(
			problem(isLatest: true, isApproved: true, now: "Send", hasWindow: false)?.contains("has closed") == true)
		#expect(asked == ["window"])
	}

	@Test func theListShowsItsOwnNumbers() {
		let text = UIElements.describe(listing(["Save", "Cancel"]), app: "Notes", first: 41)
		#expect(text == "Notes\n[41] button \"Save\"\n[42] button \"Cancel\"\nPress or type into them by number.")
	}

	/// The brain reads the list back to know what a number is (listed-controls.test.ts reads the same file).
	@Test func theListIsWhatTheBrainReads() throws {
		func element(
			_ kind: String, _ label: String, _ value: String? = nil, place: UIElements.Place = .page,
			isVisible: Bool = true
		) -> UIElements.Element {
			UIElements.Element(
				ref: window, kind: kind, label: label, value: value, frame: nil, place: place, isVisible: isVisible)
		}
		var listing = UIElements.Listing()
		listing.title = "Inbox (3) · Gmail"
		listing.address = "mail.google.com/mail/u/0/#inbox"
		listing.elements = [
			element("button", #"Discard "Trip" draft"#, place: .dialog),
			element("button", "Send"),
			element("text field", "Search", #"from "Ada" = "late""#),
			element("checkbox", "Autoplay", "off"),
			element("text area", ""),
			element("link", "Episode 150", isVisible: false),
			element("tab", "Inbox", "selected", place: .browser),
			element("text field", "Address and search bar", "mail.google.com/mail/u/0/#inbox", place: .browser),
		]
		listing.headings = [(1, "Compose")]
		let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
			.appendingPathComponent("fixtures/control-list.txt")
		let expected = try String(contentsOf: file, encoding: .utf8)
		#expect(UIElements.describe(listing, app: "Google Chrome", first: 41) + "\n" == expected)
	}
}

/// Asking an app to press a control.
@Suite struct ControlPressTests {
	@Test func aPressTheAppHasNotAnsweredIsNotDoneAgain() {
		// An open menu or dialog holds up the answer: clicking on top closed it, or pressed a slow app's button twice.
		#expect(UIElements.outcome(of: .cannotComplete) == .noAnswer)
		#expect(UIElements.outcome(of: .success) == .done)
		// No press action, or it refused: then it's clicked.
		for error in [AXError.actionUnsupported, .attributeUnsupported, .failure, .invalidUIElement, .notImplemented] {
			#expect(UIElements.outcome(of: error) == .unsupported)
		}
	}

	@Test func framesNoOneCanMeasureAreNotUsed() {
		#expect(UIElements.sane(CGRect(x: -1920, y: 0, width: 300, height: 40)) != nil)
		#expect(UIElements.sane(.zero) != nil)
		// Made whole numbers, these take the app down.
		#expect(UIElements.sane(CGRect(x: CGFloat.nan, y: 0, width: 1, height: 1)) == nil)
		#expect(UIElements.sane(CGRect(x: CGFloat.infinity, y: 0, width: 1, height: 1)) == nil)
		#expect(UIElements.sane(CGRect(x: 0, y: 0, width: 1e300, height: 1)) == nil)
	}
}

/// Stop, and who an action is for. Events go nowhere here: `post` only notes them.
@Suite struct ComputerControlTests {
	/// What was "sent" to the Mac.
	private final class Sent: @unchecked Sendable {
		private let lock = NSLock()
		private var events: [CGEvent] = []
		func add(_ event: CGEvent) { lock.withLock { events.append(event) } }
		var all: [CGEvent] { lock.withLock { events } }
		func count(_ type: CGEventType) -> Int { all.filter { $0.type == type }.count }
	}

	/// Runs an action given as the brain sends it.
	private func perform(_ json: String, on control: ComputerControl, owner: String? = nil) async -> ControlResult {
		guard let action = try? JSONDecoder().decode(ControlAction.self, from: Data(json.utf8)) else {
			Issue.record("not an action: \(json.prefix(80))")
			return ControlResult(text: "", isError: true)
		}
		return await withCheckedContinuation { done in
			control.perform(action: action, owner: owner) { done.resume(returning: $0) }
		}
	}

	private func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }

	/// Waits until `isDone`, for up to `seconds`: in a busy test run, an action can start well after it was asked for.
	private func until(seconds: Double = 5, _ isDone: () -> Bool) async throws {
		let end = Date().addingTimeInterval(seconds)
		while !isDone(), Date() < end { try await pause(0.01) }
	}

	@Test func stopEndsTypingPartway() async throws {
		let sent = Sent()
		let control = ComputerControl(post: sent.add, isTrusted: { true }, front: { nil }, isLocked: { false })
		let text = String(repeating: "All work and no play. ", count: 400)  // over 4 s of typing
		async let result = perform(#"{"name":"type","text":"\#(text)"}"#, on: control)
		try await until { sent.count(.keyDown) > 0 }
		control.cancel()
		let stopped = await result
		#expect(stopped.isError && stopped.text == "Stopped by the user.")
		let typed = sent.count(.keyDown)
		#expect(typed > 0 && typed < text.utf16.count / 16 / 2)
		try await pause(0.2)
		#expect(sent.count(.keyDown) == typed)  // nothing more came
	}

	@Test func typedLineEndsArePressedAndOtherControlCharactersAreNot() async throws {
		let sent = Sent()
		let control = ComputerControl(post: sent.add, isTrusted: { true }, front: { nil }, isLocked: { false })
		// A lone carriage return was typed as a character: apps take it for Return.
		_ = await perform(#"{"name":"type","text":"a\rb\nc\r\nd"}"#, on: control)
		let downs = sent.all.filter { $0.type == .keyDown }
		#expect(downs.map { $0.getIntegerValueField(.keyboardEventKeycode) } == [0, 36, 0, 36, 0, 36, 0])
		// Esc, Delete and the keypad's Enter act as keys when typed.
		let other = Sent()
		let second = ComputerControl(post: other.add, isTrusted: { true }, front: { nil }, isLocked: { false })
		_ = await perform(#"{"name":"type","text":"x\u001b\u007f\u0003\u0008y"}"#, on: second)
		let typed = other.all.filter { $0.type == .keyDown }.map { event in
			var length = 0
			var units = [UniChar](repeating: 0, count: 16)
			event.keyboardGetUnicodeString(maxStringLength: 16, actualStringLength: &length, unicodeString: &units)
			return String(utf16CodeUnits: units, count: length)
		}
		#expect(typed == ["xy"])
	}

	@Test func stopLetsGoOfAHeldKey() async throws {
		let sent = Sent()
		let control = ComputerControl(post: sent.add, isTrusted: { true }, front: { nil }, isLocked: { false })
		var suspended: [Bool] = []
		control.onSendingKeys = { suspended.append($0) }
		let start = Date()
		async let result = perform(#"{"name":"hold_key","text":"cmd+delete","duration":20}"#, on: control)
		try await until { sent.count(.keyDown) == 1 }
		try await pause(0.4)
		#expect(sent.count(.keyDown) == 1)
		#expect(suspended == [true, false])  // Esc works while it's held
		#expect(sent.count(.keyUp) == 0)
		control.cancel()
		let stopped = await result
		#expect(stopped.isError && stopped.text == "Stopped by the user.")
		#expect(Date().timeIntervalSince(start) < 5)
		#expect(sent.count(.keyUp) == 1)
		// The modifier went down and came up again too.
		#expect(sent.all.last?.flags.contains(.maskCommand) == false)
		#expect(sent.all.count == 4)
	}

	@Test func stopEndsARepeatedKeyAndAScroll() async throws {
		let sent = Sent()
		let control = ComputerControl(post: sent.add, isTrusted: { true }, front: { nil }, isLocked: { false })
		async let keys = perform(#"{"name":"key","text":"shift+delete","repeat":100}"#, on: control)
		try await pause(0.3)
		control.cancel()
		let stopped = await keys
		#expect(stopped.isError)
		#expect(sent.count(.keyDown) < 60)
		#expect(sent.all.last?.flags.contains(.maskShift) == false)  // shift isn't left down
		control.startsOver(owner: nil)  // you asked again
		async let scroll = perform(
			#"{"name":"scroll","coordinate":[5,5],"scrollDirection":"down","scrollAmount":100}"#, on: control)
		try await until { sent.count(.scrollWheel) > 0 }
		control.cancel()
		#expect(await scroll.text == "Stopped by the user.")
		#expect(sent.count(.scrollWheel) < 60)
	}

	@Test func stoppingOneTaskLeavesTheRestAlone() async throws {
		let control = ComputerControl(post: { _ in }, front: { nil }, isLocked: { false })
		async let task = perform(#"{"name":"wait","duration":20}"#, on: control, owner: "t1")
		try await pause(0.15)
		async let thread = perform(#"{"name":"wait","duration":0.2}"#, on: control)
		try await pause(0.15)
		control.cancel(owner: "t2")  // not this one
		try await pause(0.15)
		control.cancel(owner: "t1")
		#expect(await task.text == "Stopped by the user.")
		#expect(await thread.text == "Waited 0.2 seconds.")
		// What it asks for after that is done again once it's messaged.
		control.startsOver(owner: "t1")
		let later = await perform(#"{"name":"wait","duration":0.1}"#, on: control, owner: "t1")
		#expect(!later.isError)
	}

	// MARK: Stop means stop (FOUNDATION-PLAN §4)

	@Test func whatAStoppedTaskAsksForAfterwardsIsRefusedNotDone() async throws {
		let sent = Sent()
		let control = ComputerControl(post: sent.add, isTrusted: { true }, front: { nil }, isLocked: { false })
		let key = #"{"name":"key","text":"a"}"#
		control.cancel(owner: "t1")
		let refused = await perform(key, on: control, owner: "t1")
		#expect(refused.isError && refused.text == ControlGate.refusal)
		#expect(sent.all.isEmpty)
		#expect(!control.allows(owner: "t1"))
		// The others go on.
		#expect(await perform(key, on: control, owner: "t2").isError == false)
		#expect(await perform(key, on: control).isError == false)
		let others = sent.all.count
		#expect(others > 0)
		// Carried on (Continue, or a message), it acts again.
		control.startsOver(owner: "t1")
		#expect(await perform(key, on: control, owner: "t1").isError == false)
		#expect(sent.all.count > others)
	}

	@Test func aRunningSentBeforeTheBrainHeardOfTheStopDoesntLetItAct() async throws {
		let control = ComputerControl(post: { _ in }, front: { nil }, isLocked: { false })
		let wait = #"{"name":"wait","duration":0}"#
		control.cancel(owner: "t1")
		control.brainSays(job: "t1", isGoing: true)  // on its way when you pressed Stop
		#expect(await perform(wait, on: control, owner: "t1").text == ControlGate.refusal)
		control.brainSays(job: "t1", isGoing: false)  // the brain stopped it
		#expect(await perform(wait, on: control, owner: "t1").text == ControlGate.refusal)
		control.brainSays(job: "t1", isGoing: true)  // then the conversation messaged it
		#expect(await perform(wait, on: control, owner: "t1").isError == false)
	}

	@Test func yourStoppedRequestIsRefusedUntilYouAskAgain() async throws {
		let control = ComputerControl(post: { _ in }, front: { nil }, isLocked: { false })
		let wait = #"{"name":"wait","duration":0}"#
		control.cancel()
		#expect(await perform(wait, on: control).text == ControlGate.refusal)
		// A task carries on: Stop on your request ended only what it was doing then.
		#expect(await perform(wait, on: control, owner: "t1").isError == false)
		control.startsOver(owner: nil)
		#expect(await perform(wait, on: control).isError == false)
	}

	@Test func stopLetsGoOfTheButtonOfWhoeverIsStopped() async throws {
		let sent = Sent()
		let control = ComputerControl(post: sent.add, isTrusted: { true }, front: { nil }, isLocked: { false })
		_ = await perform(#"{"name":"left_mouse_down"}"#, on: control, owner: "t1")
		#expect(sent.count(.leftMouseDown) == 1)
		control.cancel(owner: "t2")
		_ = await perform(#"{"name":"wait","duration":0}"#, on: control)
		#expect(sent.count(.leftMouseUp) == 0)
		control.cancel(owner: "t1")
		_ = await perform(#"{"name":"wait","duration":0}"#, on: control)
		#expect(sent.count(.leftMouseUp) == 1)
		// Quitting lets go of it as well.
		_ = await perform(#"{"name":"left_mouse_down"}"#, on: control)
		control.shutDown()
		#expect(sent.count(.leftMouseUp) == 2)
	}

	@Test func whatTheBrainHasGivenUpOnIsDropped() async throws {
		let control = ComputerControl(patience: 0.5, post: { _ in }, front: { nil }, isLocked: { false })
		let wait = #"{"name":"wait","duration":0.2}"#
		async let batch = perform(
			#"{"name":"computer_batch","actions":[\#(wait),\#(wait),\#(wait),\#(wait),\#(wait)]}"#, on: control)
		try await pause(0.05)
		// Its turn comes too late. Alone it would finish in time (0.45 s of 0.5), so only the time it spent waiting
		// for the batch can make it miss; and it does unless it was asked for 0.45 s after the batch, which even a
		// busy test run doesn't take (with 0.2 s it missed whenever asking took over 0.2 s, and once it did).
		async let queued = perform(#"{"name":"wait","duration":0.45}"#, on: control, owner: "t1")
		let dropped = await batch
		#expect(dropped.isError)
		#expect(dropped.text.contains("wait failed: This took too long, so it was stopped here."))
		#expect(dropped.text.contains("action(s) were not run."))
		#expect(await queued.isError == true)
		#expect(await perform(wait, on: control).isError == false)
	}

	@Test func eachConversationPointsByItsOwnScreenshot() async throws {
		let display = ScreenMapping(
			frame: CGRect(x: 0, y: 0, width: 100_000, height: 100_000), scale: 1, displayName: "A")
		let window = ScreenMapping(
			frame: CGRect(x: -50_000, y: -50_000, width: 100_000, height: 100_000), scale: 1, displayName: "B")
		let sent = Sent()
		let control = ComputerControl(
			post: sent.add, isTrusted: { true }, mappings: ["": display, "t1": window], front: { nil },
			isLocked: { false })
		let click = #"{"name":"mouse_move","coordinate":[60000,60000]}"#
		_ = await perform(click, on: control, owner: "t1")
		_ = await perform(click, on: control)
		_ = await perform(click, on: control, owner: "t1")
		#expect(sent.all.map(\.location.x) == [10_000, 60_000, 10_000])
		#expect(sent.all.map(\.location.y) == [10_000, 60_000, 10_000])
	}

	/// What's in front on the test's Mac, when you last pressed something, when it last moved to another Space, and
	/// which windows have gone: set by the test.
	private final class Desk: @unchecked Sendable {
		private let lock = NSLock()
		private var shown: Front?
		private var pressedAt = Date.distantPast
		private var movedAt = Date.distantPast
		private var gone: Set<CGWindowID> = []
		private var locked = false
		var front: Front? {
			get { lock.withLock { shown } }
			set { lock.withLock { shown = newValue } }
		}
		var handsOnAt: Date { lock.withLock { pressedAt } }
		var spaceAt: Date { lock.withLock { movedAt } }
		var isLocked: Bool {
			get { lock.withLock { locked } }
			set { lock.withLock { locked = newValue } }
		}
		func press() { lock.withLock { pressedAt = Date() } }
		/// A swipe to another desktop, with what's in front there.
		func moveSpace(to front: Front) {
			lock.withLock {
				shown = front
				movedAt = Date()
			}
		}
		/// A window closes, and what was under it comes to the front.
		func close(_ window: CGWindowID, leaving front: Front) {
			lock.withLock {
				gone.insert(window)
				shown = front
			}
		}
		func isShown(_ window: CGWindowID) -> Bool { lock.withLock { !gone.contains(window) } }

		func control(sent: Sent) -> ComputerControl {
			ComputerControl(
				post: sent.add, isTrusted: { true }, front: { self.front }, spaceAt: { self.spaceAt },
				handsOnAt: { self.handsOnAt }, isShown: { self.isShown($0) }, isLocked: { self.isLocked })
		}
	}

	private static let notes = Front(pid: 90_001, app: "Notes", window: 11)
	private static let safari = Front(pid: 90_002, app: "Safari", window: 21)
	private static let click = #"{"name":"left_click","coordinate":[5,5]}"#
	private static let hello = #"{"name":"type","text":"Hi Priya, running late\n"}"#

	@Test func whatsTypedDoesntGoToAnAppYouSwitchedTo() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		let control = desk.control(sent: sent)
		_ = await perform(Self.click, on: control)  // into a note
		desk.front = Self.safari
		desk.press()  // you clicked into Safari
		let clicks = sent.all.count
		for keys in [
			Self.hello, #"{"name":"key","text":"return"}"#, #"{"name":"hold_key","text":"shift","duration":0}"#,
		] {
			let refused = await perform(keys, on: control)
			#expect(refused.isError)
			#expect(refused.text.hasPrefix("No keys were sent."))
			#expect(refused.text.contains("in front now is Safari, and you were working in Notes"))
		}
		#expect(sent.all.count == clicks)
		// In a batch, the rest isn't done either.
		let batch = await perform(
			#"{"name":"computer_batch","actions":[\#(Self.hello),{"name":"key","text":"return"}]}"#, on: control)
		#expect(batch.isError && batch.text.contains("1 action(s) were not run"))
		#expect(sent.all.count == clicks)
		// Back in Notes, it clicks and types there.
		desk.front = Self.notes
		_ = await perform(Self.click, on: control)
		#expect(await perform(Self.hello, on: control).isError == false)
		#expect(sent.count(.keyDown) > 0)
	}

	@Test func aClickWhereItSawSomethingIsntMadeOnAnAppYouSwitchedTo() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		let control = desk.control(sent: sent)
		_ = await perform(Self.click, on: control)
		desk.front = Self.safari
		desk.press()  // you clicked into Safari
		let before = sent.all.count
		for click in [
			Self.click, #"{"name":"double_click","coordinate":[5,5]}"#, #"{"name":"right_click","coordinate":[5,5]}"#,
			#"{"name":"left_click_drag","startCoordinate":[1,1],"coordinate":[5,5]}"#, #"{"name":"left_mouse_down"}"#,
		] {
			let refused = await perform(click, on: control)
			#expect(refused.isError && refused.text.hasPrefix("Nothing was clicked."))
			#expect(refused.text.contains("in front now is Safari, and you were working in Notes"))
		}
		#expect(sent.all.count == before)
		// Pointing changes nothing there.
		#expect(await perform(#"{"name":"mouse_move","coordinate":[5,5]}"#, on: control).isError == false)
		// A task working in Safari clicks there, and a new request starts from what's in front.
		#expect(await perform(Self.click, on: control, owner: "t1").isError == false)
		control.startsOver(owner: nil)
		#expect(await perform(Self.click, on: control).isError == false)
	}

	@Test func aClickIntoWhatItsOwnStepBroughtForwardIsMade() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		let control = desk.control(sent: sent)
		_ = await perform(Self.click, on: control)  // a link that opens Safari, a moment later
		desk.front = Front(pid: Self.safari.pid, app: "Safari", window: 21, since: Date())
		#expect(await perform(Self.click, on: control).isError == false)
		#expect(sent.count(.leftMouseDown) == 2)
	}

	@Test func anotherWindowOfTheSameAppIsSomewhereElseToo() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.safari
		let control = desk.control(sent: sent)
		_ = await perform(Self.click, on: control)
		desk.front = Front(pid: Self.safari.pid, app: "Safari", window: 22)
		desk.press()
		let refused = await perform(Self.hello, on: control)
		#expect(refused.isError && refused.text.contains("another window of Safari"))
		// A window that can't be read is taken for the same one.
		desk.front = Front(pid: Self.safari.pid, app: "Safari")
		#expect(await perform(Self.hello, on: control).isError == false)
	}

	@Test func whatATaskOpensIsntWhereTheConversationTypes() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		let control = desk.control(sent: sent)
		_ = await perform(Self.click, on: control)
		desk.front = Self.safari
		_ = await perform(Self.click, on: control, owner: "t1")  // a task works in Safari
		#expect(await perform(Self.hello, on: control).isError)
		// The task itself types on.
		#expect(await perform(Self.hello, on: control, owner: "t1").isError == false)
	}

	@Test func whatItsOwnStepBroughtToTheFrontTakesTheKeys() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		let control = desk.control(sent: sent)
		_ = await perform(Self.click, on: control)  // a link that opens Safari, a moment later
		desk.front = Front(pid: Self.safari.pid, app: "Safari", window: 21, since: Date())
		#expect(await perform(Self.hello, on: control).isError == false)
	}

	@Test func whatYouHadZenOpenTakesNoKeysOfATask() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		let control = desk.control(sent: sent)
		_ = await perform(Self.click, on: control, owner: "t1")
		control.youSwitched()  // "open Safari"
		desk.front = Front(pid: Self.safari.pid, app: "Safari", window: 21, since: Date())
		#expect(await perform(Self.hello, on: control, owner: "t1").isError)
	}

	@Test func aNewRequestOrACommandItRanStartsFromWhatsInFront() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		let control = desk.control(sent: sent)
		_ = await perform(Self.click, on: control)
		desk.front = Self.safari
		desk.press()
		#expect(await perform(Self.hello, on: control).isError)
		control.startsOver(owner: nil)  // "type it here"
		#expect(await perform(Self.hello, on: control).isError == false)
		// A command of its own (open -a, a script) brought an app to the front long after: its doing.
		_ = await perform(Self.click, on: control)
		control.usedAnotherTool(owner: nil)
		desk.front = Front(pid: Self.notes.pid, app: "Notes", window: 11, since: Date().addingTimeInterval(10))
		#expect(await perform(Self.hello, on: control).isError == false)
	}

	@Test func waitingForItGivesWhatItDidLongerToShow() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		let control = desk.control(sent: sent)
		let clicked = Date()
		_ = await perform(Self.click, on: control)
		_ = await perform(#"{"name":"wait","duration":1.5}"#, on: control)
		// Later than a click's own moment, within the wait's.
		let late = clicked.addingTimeInterval(TypingTarget.settleSeconds + 1)
		desk.front = Front(pid: Self.safari.pid, app: "Safari", window: 21, since: late)
		#expect(await perform(Self.hello, on: control).isError == false)
	}

	@Test func zensOwnWindowInFrontSaysNothingOfWhereItWorks() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Front(pid: ProcessInfo.processInfo.processIdentifier, app: "PixelZen", window: 1)
		let control = desk.control(sent: sent)
		_ = await perform(Self.click, on: control)
		desk.front = Self.safari
		desk.press()
		#expect(await perform(Self.hello, on: control).isError == false)
	}

	@Test func keysSentAsYouSwitchedStayWhereTheyWereGoing() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		let control = desk.control(sent: sent)
		async let held = perform(#"{"name":"hold_key","text":"shift","duration":1}"#, on: control)
		try await until { !sent.all.isEmpty }
		desk.front = Self.safari
		desk.press()
		#expect(await held.isError == false)
		#expect(await perform(#"{"name":"key","text":"return"}"#, on: control).isError)
	}

	@Test func typingStopsWhenAnotherAppComesToTheFront() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		let control = desk.control(sent: sent)
		let text = String(repeating: "All work and no play. ", count: 400)  // over 4 s of typing
		async let result = perform(#"{"name":"type","text":"\#(text)"}"#, on: control)
		try await until { sent.count(.keyDown) > 0 }
		desk.front = Self.safari
		let stopped = await result
		#expect(stopped.isError)
		#expect(stopped.text.hasPrefix("Stopped after typing "))
		#expect(stopped.text.contains("of \(text.count) characters: Safari came to the front"))
		let typed = sent.count(.keyDown)
		#expect(typed > 0 && typed < text.utf16.count / 16 / 2)
		try await pause(0.2)
		#expect(sent.count(.keyDown) == typed)
		// What it was working in is still Notes: Safari doesn't get the next keys either.
		desk.press()
		#expect(await perform(#"{"name":"key","text":"return"}"#, on: control).isError)
	}

	@Test func nothingGoesToWhatsInFrontOnAnotherSpace() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		let control = desk.control(sent: sent)
		_ = await perform(Self.click, on: control)  // a link that opens a window on another Space, a moment later
		desk.moveSpace(to: Self.safari)
		#expect(await perform(Self.click, on: control).isError == false)
		// Long after its last step, you swiped to another desktop: no key, no button.
		desk.front = Self.notes
		_ = await perform(Self.click, on: control)
		try await pause(TypingTarget.settleSeconds + 0.3)
		desk.moveSpace(to: Front(pid: Self.notes.pid, app: "Notes", window: 12))
		let before = sent.all.count
		let refused = await perform(Self.hello, on: control)
		#expect(refused.isError && refused.text.hasPrefix("No keys were sent. The Mac moved to another Space"))
		#expect(refused.text.contains("in front now is another window of Notes than the one you were working in"))
		let click = await perform(Self.click, on: control)
		#expect(click.isError && click.text.hasPrefix("Nothing was clicked. The Mac moved to another Space"))
		#expect(sent.all.count == before)
		// Back on its desktop, with its window, it goes on.
		desk.moveSpace(to: Self.notes)
		#expect(await perform(Self.hello, on: control).isError == false)
	}

	@Test func typingStopsWhenTheMacMovesToAnotherSpace() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		let control = desk.control(sent: sent)
		let text = String(repeating: "All work and no play. ", count: 400)  // over 4 s of typing
		async let result = perform(#"{"name":"type","text":"\#(text)"}"#, on: control)
		try await until { sent.count(.keyDown) > 0 }
		desk.moveSpace(to: Front(pid: Self.notes.pid, app: "Notes", window: 12))
		let stopped = await result
		#expect(
			stopped.isError && stopped.text.contains("the Mac moved to another Space, where the rest would have gone"))
		let typed = sent.count(.keyDown)
		#expect(typed > 0 && typed < text.utf16.count / 16 / 2)
		// Until it looks again, nothing more goes there.
		let refused = await perform(#"{"name":"key","text":"return"}"#, on: control)
		#expect(refused.isError && refused.text.contains("The Mac moved to another Space"))
		#expect(sent.count(.keyDown) == typed)
	}

	@Test func aWindowThatClosedUnderItGetsNothing() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		let control = desk.control(sent: sent)
		let other = Front(pid: Self.notes.pid, app: "Notes", window: 12)
		// Its own step closed it (Save closes its sheet): the window under it takes the keys.
		_ = await perform(Self.click, on: control)
		desk.close(11, leaving: other)
		#expect(await perform(Self.hello, on: control).isError == false)
		// You closed this one: keys would go to whatever is left.
		desk.front = Front(pid: Self.notes.pid, app: "Notes", window: 13)
		_ = await perform(Self.click, on: control)
		desk.close(13, leaving: other)
		desk.press()
		let before = sent.all.count
		let refused = await perform(Self.hello, on: control)
		#expect(
			refused.isError && refused.text.hasPrefix("No keys were sent. The window you were working in (in Notes)"))
		#expect(refused.text.contains("is gone from the screen: closed, minimized or hidden, so keys would go"))
		let click = await perform(Self.click, on: control)
		#expect(click.isError && click.text.hasPrefix("Nothing was clicked. The window you were working in"))
		#expect(sent.all.count == before)
	}

	@Test func typingStopsWhenItsWindowCloses() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		let control = desk.control(sent: sent)
		let text = String(repeating: "All work and no play. ", count: 400)
		async let result = perform(#"{"name":"type","text":"\#(text)"}"#, on: control)
		try await until { sent.count(.keyDown) > 0 }
		desk.close(11, leaving: Front(pid: Self.notes.pid, app: "Notes", window: 12))
		let stopped = await result
		#expect(stopped.isError && stopped.text.contains("the window it went to is gone from the screen"))
		let typed = sent.count(.keyDown)
		#expect(typed > 0 && typed < text.utf16.count / 16 / 2)
		#expect(await perform(#"{"name":"key","text":"return"}"#, on: control).isError)
		#expect(sent.count(.keyDown) == typed)
	}

	@Test func nothingIsTypedOrClickedOnALockedScreen() async throws {
		let (sent, desk) = (Sent(), Desk())
		desk.front = Self.notes
		desk.isLocked = true
		let control = desk.control(sent: sent)
		for action in [
			Self.click, Self.hello, #"{"name":"key","text":"return"}"#,
			#"{"name":"scroll","coordinate":[5,5],"scrollDirection":"down"}"#,
		] {
			let refused = await perform(action, on: control)
			#expect(refused.isError && refused.text.hasPrefix("The Mac's screen is locked"))
		}
		#expect(sent.all.isEmpty)
		// A button held is still let go, and waiting is fine.
		_ = await perform(#"{"name":"left_mouse_up"}"#, on: control)
		#expect(sent.count(.leftMouseUp) == 1)
		#expect(await perform(#"{"name":"wait","duration":0}"#, on: control).isError == false)
		// Locked partway through: the rest isn't typed into the password field.
		desk.isLocked = false
		let text = String(repeating: "All work and no play. ", count: 400)
		async let result = perform(#"{"name":"type","text":"\#(text)"}"#, on: control)
		try await until { sent.count(.keyDown) > 0 }
		desk.isLocked = true
		let stopped = await result
		#expect(stopped.isError && stopped.text.hasSuffix("the screen was locked."))
	}

	@Test func anAbsurdCoordinateIsOnlyAnOddClick() async throws {
		let sent = Sent()
		let mapping = ScreenMapping(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), scale: 1, displayName: "A")
		let control = ComputerControl(
			post: sent.add, isTrusted: { true }, mappings: ["": mapping], front: { nil }, isLocked: { false })
		// As whole numbers these don't exist: saying where the click was took the app down.
		let result = await perform(#"{"name":"left_click","coordinate":[1e300,-1e300]}"#, on: control)
		#expect(!result.isError)
		#expect(sent.all.first?.location == CGPoint(x: 1511, y: 0))
	}
}
