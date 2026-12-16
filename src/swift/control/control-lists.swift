import AppKit
import ApplicationServices

/// The control lists made lately. Each control gets a number no other recent one has, so a number always stands for
/// the control it was listed with.
///
/// Every list used to count from 1, and only the newest was kept: a number from an earlier list pressed whatever had
/// it in the newest. That's the second of two presses sent together, any press after a background task had listed
/// another app, and one the confirm card held up while the window changed.
struct ControlLists {
	struct List {
		/// Its first control's number; the rest count up from it.
		let first: Int
		let listing: UIElements.Listing
		let app: NSRunningApplication
		let window: AXUIElement

		var numbers: Range<Int> { first..<(first + listing.elements.count) }
	}

	/// Numbers go up to here, then start over at 1: by then, the lists that had those numbers are long gone (`kept`).
	static let highest = 9999
	/// How many lists are kept (the brain keeps as many: listed-controls.ts). A number from an older one is refused.
	static let kept = 30

	private var lists: [List] = []
	private var next = 1

	/// No list was made yet, or none had a control in it.
	var isEmpty: Bool { lists.allSatisfy { $0.numbers.isEmpty } }

	/// Numbers a window's controls and keeps the list.
	mutating func add(_ listing: UIElements.Listing, app: NSRunningApplication, window: AXUIElement) -> List {
		if next + listing.elements.count - 1 > Self.highest { next = 1 }
		let list = List(first: next, listing: listing, app: app, window: window)
		next += listing.elements.count
		lists.append(list)
		lists.removeFirst(max(0, lists.count - Self.kept))
		return list
	}

	/// The control with this number, and the list it's in.
	func find(_ number: Int) -> (list: List, element: UIElements.Element)? {
		guard let list = lists.last(where: { $0.numbers.contains(number) }) else { return nil }
		return (list, list.listing.elements[number - list.first])
	}

	/// The newest list of an app's controls.
	func latest(of app: NSRunningApplication) -> List? {
		lists.last { $0.app.processIdentifier == app.processIdentifier }
	}

	/// Nothing of that app was listed since.
	func isLatest(_ list: List) -> Bool { latest(of: list.app)?.first == list.first }

	/// Why a listed control can't be acted on now, or nil. From an older list it must still read as it was listed: a
	/// table uses the same row for whatever is in it. A step the user allowed on a card, which may have waited while the
	/// window changed, must too, whatever its list, and its window must still be there (FOUNDATION-PLAN §6). `label`
	/// and `hasWindow` ask the app, so only when needed.
	static func problem(
		number: Int, listed: String, isLatestList: Bool, isApproved: Bool, label: () -> String?,
		hasWindow: () -> Bool
	) -> String? {
		if isApproved, !hasWindow() {
			return "The window [\(number)] was in has closed since the user allowed it, so Zen didn't do it. "
				+ "Call ui_elements again."
		}
		guard isApproved || !isLatestList else { return nil }
		let now = label()
		if isApproved, now == nil {
			return "[\(number)] can't be read now, so Zen didn't do what the user allowed. Call ui_elements again."
		}
		guard let now, now != listed else { return nil }
		if isApproved {
			return "[\(number)] was \"\(listed)\" when the user allowed it and now reads \"\(now)\", so Zen didn't do "
				+ "it. Call ui_elements again."
		}
		return "[\(number)] was \"\(listed)\" and now reads \"\(now)\": the window changed since that list. "
			+ "Call ui_elements again."
	}
}
