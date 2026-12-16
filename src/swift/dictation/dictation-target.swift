import AppKit
import ApplicationServices

/// Where a dictation's words are meant to go: the app, window and field in front when it began.
///
/// The words are pasted with ⌘V, which goes to whatever is in front once they're ready, and a dictation can last
/// minutes. You switched apps meanwhile, and your words landed there; a password field got them like any other field;
/// a line break pasted into a terminal ran what came before it (docs/zen/FOUNDATION-PLAN.md §1). Now they're pasted
/// only where you began, or wait on a card that takes them there.
final class DictationTarget {
	/// The app as the voice bar names it ("Dictating into Notes"); nil when nothing was in front.
	let appName: String?
	let pid: pid_t?
	let bundleID: String?
	/// Its front window by number; nil when none was on screen, or it couldn't be read.
	let windowNumber: CGWindowID?
	/// Zen's own window was in front (Settings, a conversation). It isn't read through Accessibility: the answer would
	/// come from Zen's main thread, which would be the one waiting for it.
	let isZen: Bool
	/// Its focused window and field, through Accessibility, read just after the dictation began (off the main thread,
	/// so an app that's stuck can't hold Zen up). Nil until then, or when they couldn't be read.
	private(set) var window: AXUIElement?
	private(set) var field: AXUIElement?
	/// The field takes a password: what's said is never pasted into it, logged or kept.
	private(set) var isSecure = false
	/// The field calls itself a terminal (VS Code's terminal pane, an IDE's).
	private(set) var isTerminalField = false

	/// A terminal: a line break pasted into it runs what's before it.
	var isTerminal: Bool { DictationText.isTerminal(bundleID: bundleID) || isTerminalField }

	init(
		appName: String?, pid: pid_t?, bundleID: String? = nil, windowNumber: CGWindowID? = nil, isZen: Bool = false
	) {
		self.appName = appName
		self.pid = pid
		self.bundleID = bundleID
		self.windowNumber = windowNumber
		self.isZen = isZen
	}

	/// What's true when the words are ready (main thread, read by `facts`; pure in tests).
	struct Facts: Equatable {
		/// Something was in front when the dictation began.
		var hasTarget = true
		/// The field was a password field when the dictation began.
		var wasSecure = false
		var isLocked = false
		var isAppRunning = true
		var isSameApp = true
		/// The window it began in still exists; nil when that isn't known.
		var isWindowOpen: Bool?
		/// That window is the app's front window now; nil when that isn't known at either end.
		var isSameWindow: Bool?
		/// The field with the cursor now is a password field.
		var isSecureNow = false
		/// The field with the cursor now is the one it began in; nil when either couldn't be read, or that one is gone
		/// (a page that drew its field again).
		var isSameField: Bool?
	}

	enum Decision: Equatable {
		/// It's in front, as it was: paste.
		case paste
		/// Something else is in front: the words wait on a card that pastes them where they were meant to go.
		case hold(Elsewhere)
		/// They can't go where they were meant to: the card offers Copy.
		case copyOnly(Refusal)
	}

	enum Elsewhere: Equatable {
		case otherApp, otherWindow, otherField
	}

	enum Refusal: Equatable {
		case password, locked, appQuit, windowClosed
	}

	/// Where the words go (pure, tested). What couldn't be read leaves the decision to what could: the app and window,
	/// as before this check, but only while they're the same.
	static func decide(_ facts: Facts) -> Decision {
		if facts.wasSecure { return .copyOnly(.password) }
		if facts.isLocked { return .copyOnly(.locked) }
		guard facts.hasTarget else { return facts.isSecureNow ? .copyOnly(.password) : .paste }
		if !facts.isAppRunning { return .copyOnly(.appQuit) }
		if !facts.isSameApp { return .hold(.otherApp) }
		if facts.isSameWindow == true { return field(facts) }
		if facts.isWindowOpen == false { return .copyOnly(.windowClosed) }
		if facts.isSameWindow == false { return .hold(.otherWindow) }
		return field(facts)
	}

	private static func field(_ facts: Facts) -> Decision {
		if facts.isSecureNow { return .copyOnly(.password) }
		if facts.isSameField == false { return .hold(.otherField) }
		return .paste
	}
}

extension DictationTarget: Equatable, CustomStringConvertible, CustomDebugStringConvertible {
	/// One dictation's target is one capture.
	static func == (a: DictationTarget, b: DictationTarget) -> Bool { a === b }

	/// How the log names it: `heard [dictation(Notes)]: …`.
	var description: String { appName ?? "an unknown app" }
	var debugDescription: String { description }
}

/// What's pasted where it can do harm (pure, tested).
enum DictationText {
	/// Terminals by bundle id: Terminal, iTerm2, Warp, Ghostty, kitty, Alacritty, WezTerm, Hyper, Tabby, Rio.
	static let terminalBundleIDs: Set<String> = [
		"com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "dev.warp.Warp-Preview",
		"dev.warp.Warp", "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty", "io.alacritty",
		"com.github.wez.wezterm", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio",
	]

	static func isTerminal(bundleID: String?) -> Bool { bundleID.map(terminalBundleIDs.contains) ?? false }

	/// A field that calls itself a terminal, by its Accessibility description or title ("Terminal 1, zsh").
	static func isTerminalField(label: String) -> Bool { label.range(of: "terminal", options: .caseInsensitive) != nil }

	/// A password field, by its Accessibility role or subrole.
	static func isSecure(role: String?, subrole: String?) -> Bool {
		role == "AXSecureTextField" || subrole == "AXSecureTextField"
	}

	/// The text as one line for a terminal: each line break or tab (and the spaces around it) becomes one space, other
	/// control characters (an escape) go, and so does the space at either end. A pasted line break runs what's before
	/// it as a command.
	static func forTerminal(_ text: String) -> String {
		let breaks = #"\t\n\x{0B}\f\r\x{85}\x{2028}\x{2029}"#
		return
			text
			.replacingOccurrences(of: "[ ]*[\(breaks)][ \(breaks)]*", with: " ", options: .regularExpression)
			.replacingOccurrences(of: #"\p{Cc}"#, with: "", options: .regularExpression)
			.trimmingCharacters(in: .whitespaces)
	}
}

// MARK: Reading the Mac

extension DictationTarget {
	/// The Accessibility reads that run off the main thread, in order.
	private static let queue = DispatchQueue(label: "zen.dictation-target", qos: .userInitiated)

	/// What's in front now (main thread, a few milliseconds). The field is read just after, off the main thread.
	static func capture() -> DictationTarget {
		guard let running = NSWorkspace.shared.frontmostApplication else {
			return DictationTarget(appName: nil, pid: nil)
		}
		let pid = running.processIdentifier
		let front = Front.read()
		let target = DictationTarget(
			appName: running.localizedName, pid: pid, bundleID: running.bundleIdentifier,
			windowNumber: front?.pid == pid ? front?.window : nil,
			isZen: pid == ProcessInfo.processInfo.processIdentifier)
		guard !target.isZen else { return target }
		queue.async {
			let focus = Focus.read(pid: pid)
			let field = focus?.field.map(Focus.describe)
			DispatchQueue.main.async {
				target.window = focus?.window
				target.field = focus?.field
				target.isSecure = field?.isSecure ?? false
				target.isTerminalField = field?.isTerminal ?? false
			}
		}
		return target
	}

	/// What's true now, for `decide` (main thread; a stuck app costs at most two short Accessibility timeouts).
	func facts(isLocked: Bool) -> Facts {
		var facts = Facts(wasSecure: isSecure, isLocked: isLocked)
		let own = ProcessInfo.processInfo.processIdentifier
		guard let pid else {
			facts.hasTarget = false
			if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front != own,
				let now = Focus.read(pid: front)?.field
			{
				facts.isSecureNow = Focus.describe(now).isSecure
			}
			return facts
		}
		facts.isAppRunning = NSRunningApplication(processIdentifier: pid).map { !$0.isTerminated } ?? false
		let front = Front.read()
		facts.isSameApp = front?.pid == pid
		guard facts.isAppRunning, facts.isSameApp else { return facts }
		let now = isZen ? nil : Focus.read(pid: pid)
		// The window: Accessibility knows which one has the focus (a popup of the app's own, its suggestions or a
		// tooltip, can be the first window on screen); the window number is what's left when it can't say.
		if let window, let focused = now?.window {
			facts.isSameWindow = CFEqual(window, focused)
		} else if let windowNumber, let shown = front?.window {
			facts.isSameWindow = windowNumber == shown
		}
		if facts.isSameWindow != true {
			if let window {
				facts.isWindowOpen = !Focus.isGone(window)
			} else if let windowNumber {
				facts.isWindowOpen = Self.windowExists(windowNumber)
			}
		}
		// The field.
		if let focused = now?.field {
			if let field, CFEqual(field, focused) || Focus.areRelated(field, focused) {
				facts.isSameField = true
				facts.isSecureNow = Focus.describe(focused).isSecure || isSecure
			} else {
				facts.isSecureNow = Focus.describe(focused).isSecure
				if let field, !Focus.isGone(field) { facts.isSameField = false }
			}
		}
		return facts
	}

	/// The single character immediately before the caret in the focused field, if exposed via Accessibility.
	/// Used for Wispr Flow-style auto-spacing; returns nil quickly when unavailable or in terminals/Zen.
	func characterBeforeCaret() -> Character? {
		guard !isZen, !isTerminal, let pid, AXIsProcessTrusted() else { return nil }
		let element = Focus.read(pid: pid)?.field ?? field
		guard let element else { return nil }
		return Focus.characterBeforeCaret(in: element)
	}

	/// The window still exists (minimized or on another Space included).
	static func windowExists(_ number: CGWindowID) -> Bool {
		let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], number) as? [[CFString: Any]]
		return !(info ?? []).isEmpty
	}
}

// MARK: Taking the words back there

extension DictationTarget {
	enum Return: Equatable {
		/// In front, with the cursor in its field as far as can be told: paste.
		case ready
		case appGone, windowGone, notInFront
		/// Its field is there but the cursor couldn't be put back in it.
		case fieldNotFocused
	}

	/// How long the app gets to come to the front.
	static let returnSeconds: TimeInterval = 2

	/// Brings back its app, window and field (main thread), then calls `done` once they're in front, or it's clear they
	/// won't be.
	func bringBack(done: @escaping (Return) -> Void) {
		guard let pid, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
			return done(.appGone)
		}
		if let window, Focus.isGone(window) { return done(.windowGone) }
		if window == nil, let windowNumber, !Self.windowExists(windowNumber) { return done(.windowGone) }
		if isZen {
			NSApp.activate(ignoringOtherApps: true)
			if let windowNumber, let own = NSApp.window(withWindowNumber: Int(windowNumber)) {
				own.makeKeyAndOrderFront(nil)
			}
		} else {
			// As computer control brings an app forward: Accessibility first, then the app asked to come forward.
			let axApp = AXUIElementCreateApplication(pid)
			AXUIElementSetMessagingTimeout(axApp, Focus.timeout)
			if let window {
				AXUIElementSetMessagingTimeout(window, Focus.timeout)
				AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
				AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
				AXUIElementPerformAction(window, kAXRaiseAction as CFString)
			}
			AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
		}
		waitForFront(app: app, since: Date(), hasNudged: false, done: done)
	}

	private func waitForFront(
		app: NSRunningApplication, since: Date, hasNudged: Bool, done: @escaping (Return) -> Void
	) {
		if isInFront() {
			// A moment for it to take keys, as computer control gives it.
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.focusField(done: done) }
			return
		}
		let waited = Date().timeIntervalSince(since)
		guard waited < Self.returnSeconds else { return done(.notInFront) }
		var hasNudged = hasNudged
		if !hasNudged, waited >= 0.5 {
			hasNudged = true
			_ = app.activate()
		}
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [hasNudged] in
			self.waitForFront(app: app, since: since, hasNudged: hasNudged, done: done)
		}
	}

	/// Its app is in front, with its window in front of the app's others.
	private func isInFront() -> Bool {
		guard let pid, let front = Front.read(), front.pid == pid else { return false }
		if let windowNumber, front.window == windowNumber { return true }
		if !isZen, let window, let focused = Focus.read(pid: pid)?.window { return CFEqual(window, focused) }
		return windowNumber == nil
	}

	/// The cursor back in its field, and checked to be there.
	private func focusField(done: @escaping (Return) -> Void) {
		guard !isZen, let pid, let field, !Focus.isGone(field) else { return done(.ready) }
		guard !Focus.hasFocus(field, pid: pid) else { return done(.ready) }
		AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
			done(Focus.hasFocus(field, pid: pid) ? .ready : .fieldNotFocused)
		}
	}
}

/// An app's focused window and field, through Accessibility, with a short timeout. Nothing is switched on in the app
/// (no AXManualAccessibility, as computer control sets): VS Code takes that for a screen reader and changes how it
/// behaves. What an app doesn't expose by itself is left unknown.
private enum Focus {
	/// How long an app gets to answer: one that's stuck can't hold Zen up for longer.
	static let timeout: Float = 0.25

	struct Reading {
		var window: AXUIElement?
		var field: AXUIElement?
	}

	struct Field {
		var isSecure: Bool
		var isTerminal: Bool
	}

	static func read(pid: pid_t) -> Reading? {
		guard AXIsProcessTrusted() else { return nil }
		let app = AXUIElementCreateApplication(pid)
		AXUIElementSetMessagingTimeout(app, timeout)
		let values = copy(app, [kAXFocusedUIElementAttribute, kAXFocusedWindowAttribute])
		let reading = Reading(window: element(values[1]), field: element(values[0]))
		return reading.window == nil && reading.field == nil ? nil : reading
	}

	static func describe(_ field: AXUIElement) -> Field {
		AXUIElementSetMessagingTimeout(field, timeout)
		let values = copy(field, [kAXRoleAttribute, kAXSubroleAttribute, kAXDescriptionAttribute, kAXTitleAttribute])
		let label = [values[2], values[3]].compactMap { $0 as? String }.joined(separator: " ")
		return Field(
			isSecure: DictationText.isSecure(role: values[0] as? String, subrole: values[1] as? String),
			isTerminal: DictationText.isTerminalField(label: label))
	}

	/// It's gone for sure (a closed window, a field a page took away); not when the app just didn't answer.
	static func isGone(_ element: AXUIElement) -> Bool {
		AXUIElementSetMessagingTimeout(element, timeout)
		var value: CFTypeRef?
		return AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) == .invalidUIElement
	}

	/// The app's cursor is in it; true when the app doesn't say where its cursor is.
	static func hasFocus(_ field: AXUIElement, pid: pid_t) -> Bool {
		guard let focused = read(pid: pid)?.field else { return true }
		return CFEqual(focused, field) || areRelated(field, focused)
	}

	/// True when two AX elements belong to the same editable control (e.g. a rich-text `AXTextArea` or
	/// contenteditable container and one of its transient child `AXGroup`/`AXStaticText` nodes). Distinct sibling
	/// fields on the same window or web page (`AXWebArea`) and clicking out onto the page itself return false.
	static func areRelated(_ a: AXUIElement, _ b: AXUIElement) -> Bool {
		if CFEqual(a, b) { return true }
		let ancestorsA = ancestors(of: a, limit: 4)
		let ancestorsB = ancestors(of: b, limit: 4)
		if ancestorsA.contains(where: { CFEqual($0, b) }) || ancestorsB.contains(where: { CFEqual($0, a) }) {
			return true
		}
		// Shared rich-text editor container (never AXWebArea/AXWindow which contain distinct sibling inputs).
		for ancA in ancestorsA {
			guard role(of: ancA) == "AXTextArea" else { continue }
			if ancestorsB.contains(where: { CFEqual($0, ancA) }) { return true }
		}
		return false
	}

	/// Reads the character immediately before the caret via Accessibility parameterized range (fast timeout).
	static func characterBeforeCaret(in field: AXUIElement) -> Character? {
		AXUIElementSetMessagingTimeout(field, 0.12)
		var rangeRef: CFTypeRef?
		guard AXUIElementCopyAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
			let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID()
		else { return nil }
		var selected = CFRange()
		guard AXValueGetValue(rangeRef as! AXValue, .cfRange, &selected), selected.location > 0 else { return nil }
		// Read up to 2 UTF-16 code units so surrogate-pair characters (e.g. emoji) aren't split in half.
		let start = max(0, selected.location - 2)
		var prev = CFRange(location: start, length: selected.location - start)
		guard let param = AXValueCreate(.cfRange, &prev) else { return nil }
		var textRef: CFTypeRef?
		guard
			AXUIElementCopyParameterizedAttributeValue(
				field, kAXStringForRangeParameterizedAttribute as CFString, param, &textRef) == .success,
			let snippet = textRef as? String
		else { return nil }
		return snippet.last
	}

	/// Document and window containers that hold multiple distinct inputs, so ancestry walks stop before them.
	private static let boundaryRoles: Set<String> = [
		"AXWebArea", "AXWindow", "AXApplication", "AXSheet", "AXDrawer",
	]

	private static func ancestors(of element: AXUIElement, limit: Int) -> [AXUIElement] {
		var result: [AXUIElement] = []
		var current = element
		for _ in 0..<limit {
			AXUIElementSetMessagingTimeout(current, 0.08)
			var parentRef: CFTypeRef?
			guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
				let parent = Self.element(parentRef)
			else { break }
			if let parentRole = role(of: parent), boundaryRoles.contains(parentRole) { break }
			result.append(parent)
			current = parent
		}
		return result
	}

	private static func role(of element: AXUIElement) -> String? {
		AXUIElementSetMessagingTimeout(element, 0.08)
		var value: CFTypeRef?
		guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) == .success else {
			return nil
		}
		return value as? String
	}

	/// Several attributes in one round trip, nil for each that couldn't be read.
	private static func copy(_ element: AXUIElement, _ names: [String]) -> [CFTypeRef?] {
		var values: CFArray?
		let status = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values)
		if status == .success, let all = values as? [AnyObject], all.count == names.count {
			return all.map { isError($0) ? nil : $0 }
		}
		// An app that doesn't answer isn't asked again; one that can't answer several at once is asked one at a time.
		guard status != .cannotComplete else { return names.map { _ in nil } }
		return names.map { name in
			var value: CFTypeRef?
			return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
		}
	}

	private static func isError(_ value: AnyObject) -> Bool {
		CFGetTypeID(value) == AXValueGetTypeID() && AXValueGetType(value as! AXValue) == .axError
	}

	private static func element(_ value: CFTypeRef?) -> AXUIElement? {
		guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
		return (value as! AXUIElement)
	}
}
