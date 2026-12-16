import AppKit
import CoreGraphics
import Foundation

/// What's in front on the Mac: where keys go.
struct Front: Equatable {
	var pid: pid_t
	/// Its app's name.
	var app: String
	/// Its front window; nil when it has none, or it couldn't be read.
	var window: CGWindowID?
	/// When the app came to the front, if Zen saw that.
	var since: Date?

	/// The same window, as far as is known.
	func isSame(as other: Front) -> Bool {
		pid == other.pid && (window == nil || other.window == nil || window == other.window)
	}
}

/// Why what a conversation types or clicks now would go somewhere it didn't mean (`TypingTarget.lost`).
struct Lost: Equatable {
	enum Reason: Equatable {
		/// Something else came to the front: you or another task brought it, or it came by itself, long after.
		case switched
		/// The Mac moved to another Space (a desktop, or an app in full screen), and what's in front isn't what it saw.
		case space
		/// The window it was working in closed (or was minimized, or hidden): keys would go to whatever is left.
		case closed
	}
	/// Where it was working.
	var was: Front
	var reason: Reason
}

/// Whether the keys a conversation sends, and its clicks, go where it was working (pure, tested).
///
/// Keys go to whatever is in front. You clicked into another app between two of Zen's steps, or a task opened one, and a
/// message meant for the one was typed into the other, Return included. A click lands on whatever is at that point now,
/// picked from a screenshot of what was there before. The same goes for a swipe to another Space, which presses no key
/// or button, and for a window that closed under it, which leaves the keys to the next one. A window it closed itself
/// (Save, Send) doesn't count, unless you or another task did something too.
struct TypingTarget {
	/// What comes to the front this soon after something a conversation did is its doing: an app takes a moment to open.
	static let settleSeconds: TimeInterval = 3

	private struct Place {
		var front: Front?
		/// When it last did something on the screen, or looked at it.
		var at: Date
		/// What comes to the front until then is its doing.
		var settlesAt: Date
		/// That app wasn't in front: a control of it was pressed in the background.
		var isBehind: Bool
		/// It did something (or ran a command), not only looked: what changes until `settlesAt` may be its own doing.
		var isAct: Bool
	}
	private var places: [String: Place] = [:]
	/// When each conversation last did something that can bring something else to the front.
	private var acted: [String: Date] = [:]
	/// When you last had Zen itself open something ("open Safari").
	private var switchedAt = Date.distantPast

	/// `owner` looked at the screen, or did something there (`isAct`). `front`: what's in front after it, or the app it
	/// did something in, behind that one (`isBehind`).
	mutating func was(_ owner: String, at front: Front?, isAct: Bool, isBehind: Bool = false, now: Date = Date()) {
		places[owner] = Place(
			front: front, at: now, settlesAt: now.addingTimeInterval(Self.settleSeconds), isBehind: isBehind,
			isAct: isAct)
		if isAct { acted[owner] = now }
	}

	/// It waited for what it did to show.
	mutating func waited(_ owner: String, now: Date = Date()) {
		guard let place = places[owner] else { return }
		places[owner]?.settlesAt = max(place.settlesAt, now.addingTimeInterval(Self.settleSeconds))
	}

	/// It used another tool (a command, a script): those open and close apps too, whenever they get to it.
	mutating func usedAnotherTool(_ owner: String) {
		places[owner]?.settlesAt = .distantFuture
		places[owner]?.isAct = true
	}

	/// You asked it for something new: what's in front is what you mean.
	mutating func startsOver(_ owner: String) { places[owner] = nil }

	/// You had Zen itself open something.
	mutating func youSwitched(now: Date = Date()) { switchedAt = now }

	/// Where `owner` was working, and why, when what it types now would go somewhere else that isn't its own doing; nil
	/// when it may. `handsOnAt`: when you last pressed a key or a mouse button. `spaceAt`: when the Mac last moved to
	/// another Space. `isShown`: whether a window is on screen (not closed, minimized or hidden). `isClick`: for a click
	/// instead of keys.
	func lost(
		_ owner: String, front: Front?, handsOnAt: Date, spaceAt: Date = .distantPast, isClick: Bool = false,
		isShown: (CGWindowID) -> Bool = { _ in true }
	) -> Lost? {
		guard let place = places[owner], let was = place.front, let front else { return nil }
		let others = acted.filter { $0.key != owner }.map(\.value).max() ?? .distantPast
		// Since then you pressed a key or a button, had Zen open something, or another conversation did something.
		let isOthers = max(handsOnAt, switchedAt, others) > place.at
		// What its own step does takes a moment to show: an app it opened comes up on its own Space.
		let hasMoved = spaceAt > place.at && !(place.isAct && spaceAt <= place.settlesAt)
		let isSameWindow = front.pid == was.pid && front.window != nil && front.window == was.window
		if hasMoved, !isSameWindow { return Lost(was: was, reason: .space) }
		// Its own step can close the window it was in (Save closes its sheet, Send its message), whenever that shows.
		if let window = was.window, !isShown(window), !place.isAct || isOthers {
			return Lost(was: was, reason: .closed)
		}
		guard !front.isSame(as: was) else { return nil }
		// Keys go to the app in front, not the one behind it that it pressed a control in. A click goes where it points.
		if place.isBehind { return isClick ? nil : Lost(was: was, reason: .switched) }
		if isOthers { return Lost(was: was, reason: .switched) }
		// Nobody did anything else: an app that came to the front by itself, long after.
		guard front.pid != was.pid, let since = front.since else { return nil }
		return since > place.settlesAt ? Lost(was: was, reason: .switched) : nil
	}
}

extension TypingTarget {
	/// It did something in an app that isn't in front.
	mutating func worksBehind(_ owner: String, app: NSRunningApplication) {
		let place = Front(pid: app.processIdentifier, app: app.localizedName ?? "the app")
		was(owner, at: place, isAct: true, isBehind: true)
	}
}

/// Whether an app that was just opened is there to be used (pure, tested). It was given 0.6 s: what was meant for one that
/// takes longer (its first launch) was typed into the app you were in. Then up to 8 s, but one that hadn't started yet (a
/// first launch macOS checks first) was given only a menu-bar app's moment, and one done launching could still be without
/// its window (an Electron app's comes seconds later): keys went to the app you were in, its menus, or nowhere.
enum OpenedApp {
	struct State: Equatable {
		var isInFront = false
		/// It's done launching.
		var isReady = false
		/// A running app by that name that comes to the front, not one in the menu bar.
		var comesForward = false
		/// An app by that name runs (it may still be starting).
		var isRunning = false
		/// It wasn't running before it was opened: a first launch takes a while, and its window comes last.
		var isNew = false
		/// It shows a window.
		var hasWindow = false
		/// Another app than before came to the front since it was opened: it, by another name (or you).
		var hasFrontChanged = false
	}
	enum Next: Equatable {
		case wait, ready
		/// Given up: another app is still in front.
		case behind
		/// Given up: it's in front, but shows no window.
		case noWindow
		/// Given up: nothing by that name runs yet.
		case notStarted
	}

	/// How long one that's already running is waited for.
	static let patience: TimeInterval = 8
	/// How long one that's starting (a first launch, or one macOS checks first) is waited for.
	static let startPatience: TimeInterval = 30
	/// One that stays in the background, or goes by another name, is only given a moment.
	static let moment: TimeInterval = 1

	static func next(_ state: State, waited: TimeInterval) -> Next {
		if state.isInFront {
			// A new one's window comes last: keys sent before it would go to its menus, or nowhere.
			if state.isNew, !state.hasWindow { return waited < startPatience ? .wait : .noWindow }
			return state.isReady || waited >= patience ? .ready : .wait
		}
		if !state.isRunning {
			// What came to the front may be it, by another name; otherwise it hasn't started yet.
			if state.hasFrontChanged, waited >= moment { return .ready }
			return waited < startPatience ? .wait : .notStarted
		}
		if !state.comesForward { return waited >= moment ? .ready : .wait }  // it stays in the menu bar
		let limit = state.isNew && !state.isReady ? startPatience : patience
		return waited < limit ? .wait : .behind
	}

	/// Whether an app goes by `name`: its own, its bundle's, or its file's ("Visual Studio Code" is "Code" when it runs).
	static func goes(by name: String, localizedName: String?, bundleID: String?, file: URL?) -> Bool {
		var name = name.trimmingCharacters(in: .whitespaces).lowercased()
		if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
		name = name.components(separatedBy: "/").last ?? name  // given as a path
		let names = [localizedName, bundleID, file?.deletingPathExtension().lastPathComponent]
		return names.contains { $0?.lowercased() == name }
	}
}

extension NSRunningApplication {
	func goes(by name: String) -> Bool {
		OpenedApp.goes(by: name, localizedName: localizedName, bundleID: bundleIdentifier, file: bundleURL)
	}
}

/// macOS's login window or its screen saver is in front: the screen is locked, or about to be, and keys would go to its
/// password field. Its own lock flag can still say unlocked then (seen on 26.3), so this is asked as well.
enum LockScreen {
	static let apps: Set<String> = ["com.apple.loginwindow", "com.apple.ScreenSaver.Engine"]

	static func isInFront(bundleID: String?) -> Bool { bundleID.map(apps.contains) ?? false }

	static func isInFront() -> Bool { isInFront(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) }
}

/// What's in front on this Mac, and since when, and when the focus last moved without your hands (main thread).
final class FrontWatch {
	static let shared = FrontWatch()

	private var last: (pid: pid_t, at: Date)?
	/// When the Mac last moved to another Space: a swipe presses no key or button.
	private(set) var spaceAt = Date.distantPast
	/// When an app other than Zen last came to the front.
	private var otherAppAt = Date.distantPast
	private var observers: [NSObjectProtocol] = []

	/// When the focus last moved to something else without Zen: another app came to the front, or another Space.
	var movedAt: Date { max(spaceAt, otherAppAt) }

	init() {
		let center = NSWorkspace.shared.notificationCenter
		let mine = ProcessInfo.processInfo.processIdentifier
		observers.append(
			center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
				[weak self] note in
				let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
				guard let self, let pid = app?.processIdentifier else { return }
				self.last = (pid, Date())
				if pid != mine { self.otherAppAt = Date() }
			})
		observers.append(
			center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) {
				[weak self] _ in self?.spaceAt = Date()
			})
	}

	deinit {
		for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
	}

	func now() -> Front? {
		Front.read { [last] pid in last.flatMap { $0.pid == pid ? $0.at : nil } }
	}
}

extension Front {
	/// What's in front now (main thread). `since`: when that app came to the front, if known.
	static func read(since: (pid_t) -> Date? = { _ in nil }) -> Front? {
		guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
		let pid = app.processIdentifier
		let window = shownWindows().first { isUsable($0, pid: pid, layers: 0..<1) }
		return Front(
			pid: pid, app: app.localizedName ?? "Another app", window: window?[kCGWindowNumber] as? CGWindowID,
			since: since(pid))
	}

	/// Whether a window is on screen: not closed, minimized, hidden with its app, or on another Space.
	static func isShown(window: CGWindowID) -> Bool {
		let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], window) as? [[CFString: Any]]
		return info?.first?[kCGWindowIsOnscreen] as? Bool ?? false
	}

	/// Whether an app shows a window on screen: a document, a dialog or an Open panel, not only its menu bar.
	static func hasWindow(pid: pid_t) -> Bool {
		shownWindows().contains { isUsable($0, pid: pid, layers: 0..<Int(CGWindowLevelForKey(.dockWindow))) }
	}

	/// The windows on screen, front to back.
	private static func shownWindows() -> [[CFString: Any]] {
		let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
		return windows as? [[CFString: Any]] ?? []
	}

	/// One of `pid`'s windows at `layers` that keys can go to: not a sliver, and not see-through.
	private static func isUsable(_ window: [CFString: Any], pid: pid_t, layers: Range<Int>) -> Bool {
		guard (window[kCGWindowOwnerPID] as? pid_t) == pid, let layer = window[kCGWindowLayer] as? Int,
			layers.contains(layer), (window[kCGWindowAlpha] as? Double ?? 1) > 0
		else { return false }
		let bounds = (window[kCGWindowBounds] as? NSDictionary).flatMap {
			CGRect(dictionaryRepresentation: $0 as CFDictionary)
		}
		return (bounds?.width ?? 0) > 40 && (bounds?.height ?? 0) > 40
	}
}
