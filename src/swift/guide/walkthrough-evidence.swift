import AppKit
@preconcurrency import ApplicationServices

/// A comparison only. Accessibility text and addresses never leave the live reader.
struct WalkthroughEvidence {
	struct Reading: Equatable {
		var value: Int?
		var fieldHasText: Bool?
		var window: Int?
		var title: Int?
		var sheets: Set<Int>?
		var address: Int?
		var browserBusy: Bool?
	}

	static let pageWait: TimeInterval = 5
	/// What a click did gets this long to show before a control that can't be read is taken at its word.
	static let unreadableWait: TimeInterval = 1.5

	/// You clicked what the ring is around, and it has nothing to read that would say whether that worked (a wallpaper's
	/// thumbnail): the click is all there is to go by, so the step counts as done.
	static func clickIsEnough(
		_ kind: Walkthrough.EvidenceKind, before: Reading?, sinceClick: TimeInterval, isBrowser: Bool = false
	) -> Bool {
		// A link's page may take a while to begin.
		let wait = isBrowser ? pageWait : unreadableWait
		switch kind {
		case .automatic, .click: return before?.value == nil && sinceClick >= wait
		case .field, .navigation, .spoken: return false
		}
	}

	static func completes(
		_ kind: Walkthrough.EvidenceKind, before: Reading, after: Reading,
		clickInFrame: Bool, saidNext: Bool = false
	) -> Bool {
		if saidNext { return true }
		let fieldFilled = before.fieldHasText == false && after.fieldHasText == true
		let moved =
			appeared(before.window, after.window) || appeared(before.title, after.title)
			|| appeared(before.address, after.address)
		let newSheet: Bool
		if let old = before.sheets, let new = after.sheets {
			newSheet = !new.isSubset(of: old)
		} else {
			newSheet = false
		}
		let valueChanged = before.value != nil && appeared(before.value, after.value)
		let clicked = clickInFrame && (valueChanged || moved || newSheet)
		switch kind {
		case .automatic: return clicked || fieldFilled || moved
		case .click: return clicked
		case .field: return fieldFilled
		case .navigation: return moved || newSheet
		case .spoken: return false
		}
	}

	static func shouldReread(isBrowser: Bool, busy: Bool?, elapsed: TimeInterval) -> Bool {
		!isBrowser || busy == false || elapsed >= pageWait
	}

	private static func appeared(_ before: Int?, _ after: Int?) -> Bool {
		after != nil && before != after
	}
}

/// Only used on the evidence queue. The target and app are fixed for the lifetime of this reader.
final class WalkthroughEvidenceReader: @unchecked Sendable {
	private static let fixedRoles: Set<String> = [kAXStaticTextRole, kAXImageRole, "AXLink"]

	let pid: pid_t
	private let target: AXUIElement?
	let isBrowser: Bool
	let kind: Walkthrough.EvidenceKind

	init(app: NSRunningApplication, target: PointTarget.Anchor?) {
		pid = app.processIdentifier
		self.target = target?.ref
		isBrowser = UIElements.isBrowser(app)
		kind =
			["text field", "text area", "combo box", "search field"].contains(target?.kind.lowercased() ?? "")
			? .field : .automatic
	}

	func read() -> WalkthroughEvidence.Reading? {
		guard AXIsProcessTrusted(), let app = NSRunningApplication(processIdentifier: pid) else { return nil }
		let owner = app.executableURL?.lastPathComponent ?? app.localizedName ?? ""
		let probeWindow = Redaction.Window(frame: .zero, owner: owner, bundleID: app.bundleIdentifier, pid: pid)
		guard !NeverLookAt.contains(bundleID: app.bundleIdentifier),
			!Redaction.isBlocked(probeWindow, neverLookAt: NeverLookAt.added)
		else { return nil }
		let axApp = AXUIElementCreateApplication(pid)
		AXUIElementSetMessagingTimeout(axApp, 0.08)
		var result = WalkthroughEvidence.Reading()
		if let target {
			AXUIElementSetMessagingTimeout(target, 0.08)
			let role: String? = UIElements.attribute(target, kAXRoleAttribute)
			let subrole: String? = UIElements.attribute(target, kAXSubroleAttribute)
			if let role, !DictationText.isSecure(role: role, subrole: subrole) {
				let raw: AnyObject? = UIElements.attribute(target, kAXValueAttribute)
				// A label's or a picture's own words never change with a click: they aren't a value.
				if let raw, !Self.fixedRoles.contains(role) { result.value = fingerprint(raw) }
				if ContextPack.textRoles.contains(role), let value = raw as? String {
					result.fieldHasText = !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
				}
			}
		}
		guard
			let window: AXUIElement =
				UIElements.attribute(axApp, kAXFocusedWindowAttribute)
				?? UIElements.attribute(axApp, kAXMainWindowAttribute)
		else { return nil }
		AXUIElementSetMessagingTimeout(window, 0.08)
		result.window = Int(bitPattern: CFHash(window))
		let title: String? = UIElements.attribute(window, kAXTitleAttribute)
		result.title = title.flatMap(nonemptyHash)
		let sheets: [AXUIElement]? = UIElements.attribute(window, "AXSheets")
		result.sheets = sheets.map { Set($0.map { Int(bitPattern: CFHash($0)) }) }
		if result.sheets == nil, let children: [AXUIElement] = UIElements.attribute(window, kAXChildrenAttribute) {
			result.sheets = Set(
				children.prefix(12).compactMap { child in
					AXUIElementSetMessagingTimeout(child, 0.05)
					let role: String? = UIElements.attribute(child, kAXRoleAttribute)
					return role == "AXSheet" ? Int(bitPattern: CFHash(child)) : nil
				})
		}
		if isBrowser {
			let page = webArea(in: window)
			let document: String? = UIElements.attribute(window, kAXDocumentAttribute)
			let address: AnyObject? = page.flatMap { UIElements.attribute($0, kAXURLAttribute) }
			result.address = ((address as? URL)?.absoluteString ?? address as? String ?? document).flatMap(nonemptyHash)
			let busy: Bool? = page.flatMap { UIElements.attribute($0, "AXBusy") }
			let loaded: Bool? = page.flatMap { UIElements.attribute($0, "AXLoaded") }
			let windowBusy: Bool? = UIElements.attribute(window, "AXBusy")
			if busy == true || loaded == false || windowBusy == true {
				result.browserBusy = true
			} else if busy == false || loaded == true || windowBusy == false {
				result.browserBusy = false
			}
		}
		return result
	}

	private func fingerprint(_ raw: AnyObject) -> Int? {
		if let text = raw as? String { return text.hashValue }
		if let number = raw as? NSNumber { return number.hash }
		if let url = raw as? URL { return url.hashValue }
		return nil
	}

	private func nonemptyHash(_ text: String) -> Int? {
		text.isEmpty ? nil : text.hashValue
	}

	/// The first web area belongs to the active page. Bound the search for apps with large AX trees.
	private func webArea(in window: AXUIElement) -> AXUIElement? {
		var queue = [window]
		var index = 0
		let deadline = ProcessInfo.processInfo.systemUptime + 0.18
		while index < queue.count, index < 48, ProcessInfo.processInfo.systemUptime < deadline {
			let node = queue[index]
			index += 1
			AXUIElementSetMessagingTimeout(node, 0.05)
			let role: String? = UIElements.attribute(node, kAXRoleAttribute)
			if role == "AXWebArea" { return node }
			if let children: [AXUIElement] = UIElements.attribute(node, kAXChildrenAttribute), queue.count < 48 {
				queue.append(contentsOf: children.prefix(48 - queue.count))
			}
		}
		return nil
	}
}
