import AppKit
import ApplicationServices

/// An app's front window as a short numbered list of its controls, read through Accessibility, so the model presses a
/// button by number instead of taking a screenshot and aiming at pixels (docs/zen/SPEED-PLAN.md R2.2).
///
/// What the list holds, and in what order, is what decides whether it's useful (docs/zen/SCREEN-CONTROL-PLAN.md §4):
/// an open dialog's controls first, then the page (a browser's or an Electron app's web content), then the app's own
/// controls. Only controls in view are listed; headings give context; each control appears once (Chrome hands out
/// its tab strip and toolbar two to four times over). A browser's tabs, toolbar and bookmarks are summed up to the few
/// that matter (the address bar, back, the tabs) unless the filter or `scope` asks for them.
enum UIElements {
	struct Element {
		let ref: AXUIElement
		/// "button", "link", "text field"…
		let kind: String
		let label: String
		/// A field's current text, a checkbox's state.
		let value: String?
		/// Global screen points (top-left origin).
		let frame: CGRect?
		let place: Place
		/// Inside the visible part of the window (not scrolled out of view).
		let isVisible: Bool

		/// Its centre, for a click when it has no press action.
		var center: CGPoint? { frame.map { CGPoint(x: $0.midX, y: $0.midY) } }
	}

	/// Where a control sits; the list is in this order.
	enum Place: Int, Comparable {
		case dialog, page, app, browser, menu
		static func < (a: Place, b: Place) -> Bool { a.rawValue < b.rawValue }
	}

	/// Which controls to list: `auto` (dialog, page, app; a browser's own controls summed up), `browser` (all of a
	/// browser's own controls too), `menu` (the menu bar), `all` (everything, out of view included).
	enum Scope: String {
		case auto, browser, menu, all
	}

	/// One reading of a window.
	struct Listing {
		var elements: [Element] = []
		/// Headings, each shown before the element at `before` (an index into `elements`).
		var headings: [(before: Int, text: String)] = []
		/// Controls found out of view and left out, and whether whole parts were skipped unread.
		var outOfView = 0
		var skippedOutOfView = false
		/// A browser's own controls left out of the list (summed up instead).
		var hiddenBrowserControls = 0
		var isTruncated = false
		/// The walk ran out of time before it had seen the whole window.
		var isPartial = false
		var title: String?
		var address: String?
	}

	/// The roles worth listing, by the word the list uses for them.
	static let kinds: [String: String] = [
		"AXButton": "button", "AXLink": "link", "AXTextField": "text field", "AXTextArea": "text area",
		"AXSecureTextField": "password field", "AXSearchField": "search field", "AXCheckBox": "checkbox",
		"AXRadioButton": "option", "AXPopUpButton": "pop-up", "AXMenuButton": "menu button", "AXComboBox": "combo box",
		"AXSlider": "slider", "AXMenuItem": "menu item", "AXDisclosureTriangle": "disclosure",
		"AXIncrementor": "stepper", "AXTab": "tab", "AXSwitch": "switch", "AXRow": "row", "AXTabButton": "tab",
	]
	/// Fields get listed even without a label: they're what you type into.
	static let fieldKinds: Set<String> = ["text field", "text area", "password field", "search field", "combo box"]

	static let maxListed = 150
	/// Headings shown for context, at most.
	static let maxHeadings = 30
	/// A browser's own controls kept in the summed-up list (with its fields and tabs): back, forward, reload.
	static let keptBrowserWords: Set<String> = ["back", "forward", "reload"]
	static let maxKeptTabs = 12
	/// How long one reading may take before it settles for what it has.
	static let timeBudget: TimeInterval = 1.5
	private static let maxVisited = 40_000
	private static let maxDepth = 60

	static let browserBundleIDs: Set<String> = [
		"com.google.Chrome", "com.google.Chrome.canary", "com.google.Chrome.beta", "com.apple.Safari",
		"com.apple.SafariTechnologyPreview", "company.thebrowser.Browser", "com.microsoft.edgemac", "com.brave.Browser",
		"org.mozilla.firefox", "com.operasoftware.Opera", "com.vivaldi.Vivaldi", "org.chromium.Chromium",
	]

	// MARK: Finding the app

	/// The app by name (as the Dock shows it, any case, or a unique part of it), else the one the user is in.
	static func app(named name: String?) -> NSRunningApplication? {
		let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
		guard let name = name?.trimmingCharacters(in: .whitespaces).lowercased(), !name.isEmpty else {
			return frontApp()
		}
		if let exact = running.first(where: { $0.localizedName?.lowercased() == name }) { return exact }
		if let byID = running.first(where: { $0.bundleIdentifier?.lowercased() == name }) { return byID }
		let partial = running.filter { $0.localizedName?.lowercased().contains(name) ?? false }
		return partial.count == 1 ? partial.first : nil
	}

	/// The app the user is working in: the frontmost one, unless that's Zen itself (its island or window took a
	/// click), then the app with the frontmost window. Zen's own windows are never what the user means.
	static func frontApp() -> NSRunningApplication? {
		let mine = ProcessInfo.processInfo.processIdentifier
		if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != mine { return front }
		guard
			let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
				as? [[CFString: Any]]
		else { return nil }
		for window in windows where (window[kCGWindowLayer] as? Int) == 0 {
			guard let pid = window[kCGWindowOwnerPID] as? pid_t, pid != mine,
				let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular
			else { continue }
			return app
		}
		return nil
	}

	/// The front window of `app`, with web content switched on for Chrome and Electron apps (they only build their
	/// page's accessibility tree once an assistive app asks for it).
	static func frontWindow(of app: NSRunningApplication) -> AXUIElement? {
		let axApp = application(app)
		if let window: AXUIElement = attribute(axApp, kAXFocusedWindowAttribute) { return window }
		if let window: AXUIElement = attribute(axApp, kAXMainWindowAttribute) { return window }
		let windows: [AXUIElement]? = attribute(axApp, kAXWindowsAttribute)
		return windows?.first
	}

	/// The app's Accessibility element, set up to answer quickly and to expose web content.
	static func application(_ app: NSRunningApplication) -> AXUIElement {
		let axApp = AXUIElementCreateApplication(app.processIdentifier)
		AXUIElementSetMessagingTimeout(axApp, 1.0)
		enableWebAccessibility(axApp, bundleID: app.bundleIdentifier)
		return axApp
	}

	/// Some browsers and Electron apps only expose page controls after the client asks for them.
	@discardableResult
	static func enableWebAccessibility(_ app: AXUIElement, bundleID: String?) -> Bool {
		func enable(_ attribute: String) -> Bool {
			let status = AXUIElementSetAttributeValue(app, attribute as CFString, kCFBooleanTrue)
			return status == .success || status == .attributeUnsupported || status == .notImplemented
		}
		guard enable("AXManualAccessibility") else { return false }
		if bundleID?.lowercased().contains("chrome") == true { return enable("AXEnhancedUserInterface") }
		return true
	}

	static func isBrowser(_ app: NSRunningApplication) -> Bool {
		browserBundleIDs.contains(app.bundleIdentifier ?? "")
	}

	// MARK: Reading

	/// The window's controls, in list order. `screens` are the displays' frames (global points, top-left origin), so
	/// what's off every screen counts as out of view.
	static func list(
		window: AXUIElement, filter: String?, scope: Scope = .auto, isBrowser: Bool, screens: [CGRect]
	) -> Listing {
		let terms = Self.terms(filter)
		let showAll = scope == .all || !terms.isEmpty
		var listing = Listing()
		var found: [Element] = []
		var headings: [(element: Int, place: Place, text: String)] = []
		var seen = Set<Key>()
		var shapes = Set<String>()
		let deadline = Date().addingTimeInterval(timeBudget)
		var visited = 0
		// The texts read most recently, for controls labelled by the text beside them.
		var rowTexts: [(text: String, frame: CGRect)] = []

		let windowNode = read(window)
		listing.title = windowNode?.title
		// What's on a display counts as in view. Not the window's own frame: Chrome reports that as its page area
		// alone, which put its toolbar out of view. The page's viewport and scroll areas clip further down.
		let windowClip = screens.reduce(CGRect.null) { $0.union($1) }

		struct Pending {
			let ref: AXUIElement
			let depth: Int
			let place: Place
			let clip: CGRect
		}
		var stack = [Pending(ref: window, depth: 0, place: isBrowser ? .browser : .app, clip: windowClip)]
		while let next = stack.popLast() {
			guard visited < maxVisited, next.depth <= maxDepth else { continue }
			if visited % 64 == 0, Date() > deadline {
				listing.isPartial = true
				break
			}
			guard seen.insert(Key(next.ref)).inserted, let node = next.depth == 0 ? windowNode : readInTree(next.ref)
			else { continue }
			visited += 1
			if node.isHidden { continue }

			var place = next.place
			var clip = next.clip
			if node.role == "AXWebArea" {
				place = place == .dialog ? .dialog : .page
				if let frame = node.frame, frame.width > 0, frame.height > 0 { clip = clip.intersection(frame) }
			} else if node.role == "AXSheet" || (node.subrole?.contains("Dialog") ?? false) {
				place = .dialog
			} else if node.role == "AXScrollArea", let frame = node.frame, frame.width > 0, frame.height > 0 {
				clip = clip.intersection(frame)
			}
			let isVisible = node.frame.map { isOnScreen($0, clip: clip) } ?? true

			// A part of the window entirely out of view: its controls are out of view too.
			if !showAll, next.depth > 0, let frame = node.frame, frame.width > 0, frame.height > 0, !isVisible,
				!node.children.isEmpty
			{
				listing.skippedOutOfView = true
				continue
			}

			if place == .browser, listing.address == nil, node.role == "AXTextField", let text = node.value {
				listing.address = middleCut(text, limit: 100)  // the address bar: where a browser is
			}
			if node.role == "AXStaticText", let frame = node.frame,
				let text = (node.value ?? node.title).flatMap({ cleaned($0) })
			{
				rowTexts.append((text, frame))
				if rowTexts.count > 16 { rowTexts.removeFirst() }
			}
			if node.role == "AXHeading", isVisible || showAll, let text = headingText(node) {
				headings.append((found.count, place, text))
			} else if let kind = node.isSecure ? "password field" : (kinds[node.subrole ?? ""] ?? kinds[node.role]) {
				var label = Self.label(of: node)
				if label.isEmpty, let frame = node.frame { label = rowLabel(for: frame, among: rowTexts) ?? "" }
				if !label.isEmpty || fieldKinds.contains(kind) {
					let value = Self.value(of: node, kind: kind)
					let shape = "\(kind)|\(label)|\(node.frame.map { "\(Int($0.minX)),\(Int($0.minY))" } ?? "")"
					let matches = terms.isEmpty || matches(terms, label: label, value: value)
					if matches, shapes.insert(shape).inserted {
						if isVisible || showAll {
							found.append(
								Element(
									ref: node.ref, kind: kind, label: label, value: value, frame: node.frame,
									place: place, isVisible: isVisible))
						} else {
							listing.outOfView += 1
						}
					}
				}
			}
			for child in node.children.reversed() {
				stack.append(Pending(ref: child, depth: next.depth + 1, place: place, clip: clip))
			}
		}

		var ordered = found.enumerated().sorted { a, b in
			a.element.place == b.element.place ? a.offset < b.offset : a.element.place < b.element.place
		}
		if isBrowser, scope == .auto, terms.isEmpty {
			var tabs = 0
			ordered = ordered.filter { item in
				let element = item.element
				guard element.place == .browser else { return true }
				if fieldKinds.contains(element.kind) { return true }
				if element.kind == "option" || element.kind == "tab" {
					tabs += 1
					if tabs <= maxKeptTabs { return true }
				} else if !keptBrowserWords.isDisjoint(
					with: element.label.lowercased().split { !$0.isLetter }.map(String.init))
				{
					return true
				}
				listing.hiddenBrowserControls += 1
				return false
			}
		}
		if ordered.count > maxListed {
			ordered = Array(ordered.prefix(maxListed))
			listing.isTruncated = true
		}
		// A heading goes before the first listed control that followed it in its own part of the window.
		let position = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($1.offset, $0) })
		for heading in headings.prefix(maxHeadings) where heading.place != .browser {
			let next = (heading.element..<max(heading.element, found.count)).first {
				found[$0].place == heading.place && position[$0] != nil
			}
			guard let next, let before = position[next] else { continue }
			// Only the nearest heading: with a filter, a match far down the page had every heading above it.
			listing.headings.removeAll { $0.before == before }
			listing.headings.append((before, heading.text))
		}
		listing.elements = ordered.map(\.element)
		return listing
	}

	/// The menu bar's items as "File > Save As…", for `scope: "menu"`.
	static func menu(of app: NSRunningApplication, filter: String?, isFront: Bool) -> Listing {
		let terms = Self.terms(filter)
		var listing = Listing()
		/// Without a filter, a long menu (Bookmarks, History) is cut short: the filter finds the rest.
		let perMenu = terms.isEmpty ? 20 : maxListed
		var inMenu: [String: Int] = [:]
		let axApp = application(app)
		guard let bar: AXUIElement = attribute(axApp, kAXMenuBarAttribute) else { return listing }
		let deadline = Date().addingTimeInterval(timeBudget)
		func walk(_ menuItem: AXUIElement, path: [String], depth: Int) {
			guard listing.elements.count < maxListed, depth <= 3, Date() < deadline else {
				listing.isTruncated = true
				return
			}
			let children: [AXUIElement] = attribute(menuItem, kAXChildrenAttribute) ?? []
			for child in children {
				let role: String = attribute(child, kAXRoleAttribute) ?? ""
				if role == "AXMenu" {
					walk(child, path: path, depth: depth)
					continue
				}
				guard role == "AXMenuItem" || role == "AXMenuBarItem" else { continue }
				guard let title: String = attribute(child, kAXTitleAttribute), let clean = cleaned(title) else {
					continue
				}
				let full = path + [clean]
				let submenu: [AXUIElement] = attribute(child, kAXChildrenAttribute) ?? []
				if !submenu.isEmpty {
					walk(child, path: full, depth: depth + 1)
					continue
				}
				// A background app doesn't refresh which items are enabled: only the front app's are worth saying.
				let isEnabled: Bool = isFront ? (attribute(child, kAXEnabledAttribute) ?? true) : true
				let label = full.joined(separator: " > ")
				guard terms.isEmpty || matches(terms, label: label, value: nil) else { continue }
				let menuName = full.dropLast().joined(separator: " > ")
				inMenu[menuName, default: 0] += 1
				if inMenu[menuName]! > perMenu {
					if inMenu[menuName] == perMenu + 1 { listing.isTruncated = true }
					continue
				}
				guard listing.elements.count < maxListed else {
					listing.isTruncated = true
					return
				}
				listing.elements.append(
					Element(
						ref: child, kind: "menu item", label: label, value: isEnabled ? nil : "dimmed", frame: nil,
						place: .menu, isVisible: true))
			}
		}
		let items: [AXUIElement] = attribute(bar, kAXChildrenAttribute) ?? []
		for item in items.dropFirst() {  // the Apple menu is the system's, not the app's
			guard let title: String = attribute(item, kAXTitleAttribute), let clean = cleaned(title) else { continue }
			walk(item, path: [clean], depth: 1)
		}
		return listing
	}

	/// What comes before the list in a result that says something else first. The brain finds the list by these
	/// (listed-controls.ts).
	static let windowIntro = "The window now, with new numbers:"
	static let marksIntro = "The numbered boxes are these controls: press or type_into by number."

	/// The list as the model reads it: `[3] button "Play (k)"`, `[7] text field "Search" = "f1 song"`, headings as
	/// `— Continue Watching`, and what was left out. `first` is the first control's number.
	static func describe(_ listing: Listing, app: String, first: Int = 1) -> String {
		var lines: [String] = []
		var header = app
		if let title = listing.title.flatMap({ cleaned($0, limit: 90) }) { header += " — \"\(title)\"" }
		if let address = listing.address, !address.isEmpty { header += " · \(address)" }
		lines.append(header)
		guard !listing.elements.isEmpty else {
			lines.append(
				listing.isPartial
					? "No controls found before the time ran out. Take a screenshot instead."
					: "No controls Accessibility can see here. Take a screenshot instead.")
			return lines.joined(separator: "\n")
		}
		var headingsAt: [Int: [String]] = [:]
		for heading in listing.headings { headingsAt[heading.before, default: []].append(heading.text) }
		var place: Place?
		for (index, element) in listing.elements.enumerated() {
			if element.place != place {
				place = element.place
				switch element.place {
				case .dialog: lines.append("Dialog (answer it first):")
				case .page: lines.append("Page:")
				case .app: if listing.elements.contains(where: { $0.place != .app }) { lines.append("App:") }
				case .browser: lines.append("Browser:")
				case .menu: if index == 0 { lines.append("Menu bar:") }
				}
			}
			for heading in headingsAt[index] ?? [] { lines.append("— \(heading)") }
			lines.append(line(for: element, number: first + index))
		}
		if listing.outOfView > 0 || listing.skippedOutOfView {
			let count = listing.outOfView > 0 ? "\(listing.outOfView)+ more controls are" : "More is"
			lines.append("(\(count) out of view: scroll, or pass a filter to search the whole window.)")
		}
		if listing.hiddenBrowserControls > 0 {
			lines.append(
				"(\(listing.hiddenBrowserControls) more browser controls, like bookmarks and extensions: "
					+ "scope \"browser\" lists them.)")
		}
		if listing.isTruncated { lines.append("(More controls not shown: pass a filter to narrow the list.)") }
		if listing.isPartial { lines.append("(The window is large: this is what was read in time.)") }
		lines.append("Press or type into them by number.")
		return lines.joined(separator: "\n")
	}

	static func line(for element: Element, number: Int) -> String {
		var line = "[\(number)] \(element.kind)"
		if !element.label.isEmpty { line += " \"\(element.label)\"" }
		if element.kind != "password field", let value = element.value, !value.isEmpty {
			line += value == "selected" || value == "dimmed" ? " (\(value))" : " = \"\(value)\""
		}
		if !element.isVisible { line += " (out of view)" }
		return line
	}

	/// The window's text in reading order (the page's, in a browser), at most `limit` characters.
	static func text(window: AXUIElement, limit: Int = 8000) -> String {
		var parts: [String] = []
		var count = 0
		var seen = Set<Key>()
		var pageParts: [String]?
		let deadline = Date().addingTimeInterval(timeBudget)
		func walk(_ element: AXUIElement, depth: Int, inPage: Bool) {
			guard depth <= maxDepth, count < limit, Date() < deadline, seen.insert(Key(element)).inserted,
				let node = depth == 0 ? read(element) : readInTree(element), !node.isHidden, !node.isSecure
			else { return }
			let inPage = inPage || node.role == "AXWebArea"
			if node.role == "AXWebArea", pageParts == nil { pageParts = [] }
			if node.role == "AXStaticText" || node.role == "AXHeading" || node.role == "AXTextArea" {
				// A text area is a whole note or document: cut at 2000, the rest of it went unread.
				let most = node.role == "AXTextArea" ? limit : 2000
				if let text = (node.value ?? node.title).flatMap({ cleaned($0, limit: most) }) {
					let target = inPage ? (pageParts ?? []) : parts
					if target.last != text {  // a heading often repeats its own text
						if inPage { pageParts?.append(text) } else { parts.append(text) }
						count += text.count + 1
					}
				}
			}
			for child in node.children { walk(child, depth: depth + 1, inPage: inPage) }
		}
		walk(window, depth: 0, inPage: false)
		let joined = (pageParts.flatMap { $0.isEmpty ? nil : $0 } ?? parts).joined(separator: "\n")
		return joined.count > limit ? String(joined.prefix(limit)) + "…" : joined
	}

	// MARK: Acting

	/// What came of asking an app to press a control.
	enum Press: Equatable {
		case done
		/// It has no press action: click it instead.
		case unsupported
		/// The app didn't answer in time: a menu or a dialog the press opened holds up the answer, or it's busy. The
		/// press most likely went through, so it's never clicked on top: that closed the menu again (a pop-up could
		/// never be used), and pressed a slow app's button twice.
		case noAnswer
	}

	/// How long an app gets to answer a press (the system's own limit is 6 s, spent in full on every open menu).
	private static let pressTimeout: Float = 2.5

	/// Presses it the way Accessibility apps do.
	static func press(_ element: Element) -> Press {
		AXUIElementSetMessagingTimeout(element.ref, pressTimeout)
		defer { AXUIElementSetMessagingTimeout(element.ref, 0) }  // the system's again
		return outcome(of: AXUIElementPerformAction(element.ref, kAXPressAction as CFString))
	}

	static func outcome(of error: AXError) -> Press {
		switch error {
		case .success: .done
		case .cannotComplete: .noAnswer
		default: .unsupported
		}
	}

	/// Puts the keyboard focus in a field.
	static func focus(_ element: Element) -> Bool {
		AXUIElementSetAttributeValue(element.ref, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
	}

	/// Still there (an element from before the page changed is gone, or belongs to a page no longer shown).
	static func exists(_ element: Element) -> Bool { isAlive(element.ref) }

	/// An element (a control, a window) still answers: a closed window, or a control of a page no longer shown, doesn't.
	static func isAlive(_ ref: AXUIElement) -> Bool {
		var value: CFTypeRef?
		return AXUIElementCopyAttributeValue(ref, kAXRoleAttribute as CFString, &value) == .success
	}

	/// Asks the app to scroll it into view; true if it did something.
	@discardableResult static func scrollIntoView(_ element: Element) -> Bool {
		AXUIElementPerformAction(element.ref, "AXScrollToVisible" as CFString) == .success
	}

	/// The app's focused control, to notice that something (a dialog, a new page) took the focus.
	static func focused(in app: NSRunningApplication) -> AXUIElement? {
		attribute(application(app), kAXFocusedUIElementAttribute)
	}

	/// Its frame now (it may have moved since it was listed).
	static func currentFrame(_ element: Element) -> CGRect? { PointTarget.frame(of: element.ref) }

	/// What it's called now, or nil when it can't be read.
	static func currentLabel(_ element: Element) -> String? {
		if element.kind == "password field",
			let (role, subrole) = roles(element.ref), DictationText.isSecure(role: role, subrole: subrole)
		{
			let keys = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute]
			guard let values = checkedAttributes(element.ref, keys, strict: false) else { return nil }
			return values.compactMap { ($0 as? String).flatMap { cleaned($0) } }.first ?? ""
		}
		return read(element.ref).map { label(of: $0) }
	}

	/// Its value now, as the list shows it ("on", "selected", a field's text): a pressed checkbox shows it worked.
	static func shownValue(_ element: Element) -> String? {
		read(element.ref).flatMap { value(of: $0, kind: element.kind) }
	}

	/// The element's current text, for checking what was typed.
	static func currentValue(_ element: Element) -> String? {
		guard element.kind != "password field" else { return nil }
		return read(element.ref)?.value
	}

	/// The element under a screen point belongs to `element` (it, or something inside it): a click there hits it.
	static func isHit(_ element: Element, at point: CGPoint, app: NSRunningApplication) -> Bool {
		var hit: AXUIElement?
		guard AXUIElementCopyElementAtPosition(application(app), Float(point.x), Float(point.y), &hit) == .success,
			var current = hit
		else { return false }
		for _ in 0..<12 {
			if CFEqual(current, element.ref) { return true }
			guard let parent: AXUIElement = attribute(current, kAXParentAttribute) else { return false }
			current = parent
		}
		return false
	}

	// MARK: Debugging

	/// The raw tree, one line per element, for tuning this list (dev hook `axTree`).
	static func dump(_ window: AXUIElement, limit: Int) -> String {
		var lines: [String] = []
		var seen = Set<Key>()
		func walk(_ element: AXUIElement, depth: Int) {
			guard lines.count < limit, depth <= maxDepth else { return }
			guard seen.insert(Key(element)).inserted else {
				lines.append(String(repeating: "  ", count: depth) + "(again)")
				return
			}
			guard let node = depth == 0 ? read(element) : readInTree(element) else { return }
			var line = String(repeating: "  ", count: depth) + node.role
			if let subrole = node.subrole { line += "/\(subrole)" }
			let label = label(of: node)
			if !label.isEmpty { line += " \"\(label)\"" }
			if let frame = node.frame {
				line += " @\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
			}
			if node.isHidden { line += " hidden" }
			line += " [\(node.children.count)]"
			lines.append(line)
			for child in node.children { walk(child, depth: depth + 1) }
		}
		walk(window, depth: 0)
		return lines.joined(separator: "\n")
	}

	// MARK: Accessibility plumbing

	/// An element's attributes. Secure nodes have neither a value nor traversable children.
	struct Node {
		let ref: AXUIElement
		let role: String
		let subrole: String?
		let children: [AXUIElement]
		let frame: CGRect?
		let title: String?
		let description: String?
		let help: String?
		let placeholder: String?
		/// The value as text, if it is text.
		let value: String?
		let rawValue: CFTypeRef?
		let isHidden: Bool
		var isSecure: Bool { DictationText.isSecure(role: role, subrole: subrole) }
	}

	private static let roleAttributes = [kAXRoleAttribute, kAXSubroleAttribute]
	private static let nodeAttributes = [
		kAXChildrenAttribute, kAXPositionAttribute, kAXSizeAttribute,
		kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute,
		"AXHidden",
	]

	static func roles(
		_ element: AXUIElement, attributes: (AXUIElement, [String], Bool) -> [CFTypeRef?]? = checkedAttributes
	) -> (role: String, subrole: String?)? {
		guard let values = attributes(element, roleAttributes, true),
			let role = values[0] as? String, values[1] == nil || values[1] is String
		else { return nil }
		return (role, values[1] as? String)
	}

	/// Direct reads (including stale list references and AX hit tests) need to check the live parent chain.
	/// Unknown ancestry is kept private.
	static func isInsideSecureField(_ element: AXUIElement) -> Bool {
		isInsideSecureField(element, attributes: checkedAttributes)
	}

	static func isInsideSecureField(
		_ element: AXUIElement, attributes: (AXUIElement, [String], Bool) -> [CFTypeRef?]?
	) -> Bool {
		var next = element
		var seen = Set<Key>()
		for _ in 0...maxDepth {
			guard seen.insert(Key(next)).inserted, let identity = roles(next, attributes: attributes) else {
				return true
			}
			if DictationText.isSecure(role: identity.role, subrole: identity.subrole) { return true }
			if identity.role == kAXWindowRole || identity.role == kAXApplicationRole { return false }
			guard let values = attributes(next, [kAXParentAttribute], true),
				let parent = values[0], CFGetTypeID(parent) == AXUIElementGetTypeID()
			else { return true }
			next = parent as! AXUIElement
		}
		return true
	}

	static func read(_ element: AXUIElement) -> Node? {
		guard !isInsideSecureField(element) else { return nil }
		return readInTree(element)
	}

	/// Used by walks starting at a checked root. Walkers follow only the children returned here.
	static func readInTree(
		_ element: AXUIElement, attributes: (AXUIElement, [String], Bool) -> [CFTypeRef?]? = checkedAttributes
	) -> Node? {
		guard let (role, subrole) = roles(element, attributes: attributes) else { return nil }
		let secure = DictationText.isSecure(role: role, subrole: subrole)
		let keys = secure ? Array(nodeAttributes.dropFirst()) : nodeAttributes + [kAXValueAttribute]
		guard let values = attributes(element, keys, false) else { return nil }
		let list = secure ? [nil] + values + [nil] : values
		var frame: CGRect?
		if let position = list[1], CFGetTypeID(position) == AXValueGetTypeID(), let size = list[2],
			CFGetTypeID(size) == AXValueGetTypeID()
		{
			var origin = CGPoint.zero
			var extent = CGSize.zero
			if AXValueGetValue(position as! AXValue, .cgPoint, &origin),
				AXValueGetValue(size as! AXValue, .cgSize, &extent)
			{
				frame = sane(CGRect(origin: origin, size: extent))
			}
		}
		return Node(
			ref: element, role: role, subrole: subrole, children: list[0] as? [AXUIElement] ?? [],
			frame: frame, title: list[3] as? String, description: list[4] as? String, help: list[5] as? String,
			placeholder: list[6] as? String, value: list[8] as? String, rawValue: list[8],
			isHidden: (list[7] as? Bool) ?? false)
	}

	/// In a privacy check an unsupported attribute can be absent. A messaging or element error is a failed read.
	static func checkedAttributes(_ element: AXUIElement, _ keys: [String], strict: Bool) -> [CFTypeRef?]? {
		func missing(_ error: AXError) -> Bool { error == .attributeUnsupported || error == .noValue }
		var values: CFArray?
		let status = AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &values)
		if status == .success, let all = values as? [AnyObject], all.count == keys.count {
			var result: [CFTypeRef?] = []
			for item in all {
				if CFGetTypeID(item) == AXValueGetTypeID(), AXValueGetType(item as! AXValue) == .axError {
					var error = AXError.failure
					if strict, !AXValueGetValue(item as! AXValue, .axError, &error) || !missing(error) { return nil }
					result.append(nil)
				} else {
					result.append(item)
				}
			}
			return result
		}
		// Some Chrome nodes only implement individual reads.
		if status == .cannotComplete || status == .invalidUIElement { return nil }
		var result: [CFTypeRef?] = []
		for key in keys {
			var value: CFTypeRef?
			let error = AXUIElementCopyAttributeValue(element, key as CFString, &value)
			if strict, error != .success, !missing(error) { return nil }
			result.append(error == .success ? value : nil)
		}
		return result
	}

	/// A frame that can be measured with. An app can report anything (NaN, infinity), and turning that into whole
	/// numbers takes Zen down.
	static func sane(_ frame: CGRect) -> CGRect? {
		let parts = [frame.origin.x, frame.origin.y, frame.size.width, frame.size.height]
		return parts.allSatisfy { $0.isFinite && abs($0) < 1e9 } ? frame : nil
	}

	/// What a control is called: its title, description, help or placeholder, else the words inside it
	/// ("<a><span>Lose My Mind</span></a>").
	/// The label of a control with none of its own: the text just before it on its row, or just above it. A settings
	/// row ("Default web browser" … [Google Chrome ▾]) labels its pop-up and switch this way; without it, every control
	/// in System Settings → Desktop & Dock was left out of the list, and Zen had to work from screenshots (2026-12-07).
	/// `texts` are the static texts read so far, in reading order.
	static func rowLabel(for frame: CGRect, among texts: [(text: String, frame: CGRect)]) -> String? {
		// On its row (a label with a subtitle under it: the one nearer the control's middle, the label).
		let row = texts.filter {
			$0.frame.maxX <= frame.minX + 2 && abs($0.frame.midY - frame.midY) <= frame.height / 2 + 6
		}
		if let best = row.min(by: { abs($0.frame.midY - frame.midY) < abs($1.frame.midY - frame.midY) }) {
			return best.text
		}
		// Just above it (a field's caption).
		return texts.last {
			$0.frame.maxY <= frame.minY + 2 && frame.minY - $0.frame.maxY <= 24 && $0.frame.minX < frame.maxX
				&& $0.frame.maxX > frame.minX
		}?.text
	}

	static func label(of node: Node) -> String {
		for text in [node.title, node.description, node.help, node.placeholder] {
			if let text, let clean = cleaned(text) { return clean }
		}
		var found: String?
		var visited = 0
		func walk(_ element: AXUIElement, depth: Int) {
			guard found == nil, depth <= 4, visited < 40, let child = readInTree(element), !child.isSecure else {
				return
			}
			visited += 1
			if child.role == "AXStaticText" || child.role == "AXImage" {
				found = (child.value ?? child.description ?? child.title).flatMap { cleaned($0) }
			}
			for next in child.children where found == nil { walk(next, depth: depth + 1) }
		}
		for child in node.children where found == nil { walk(child, depth: 0) }
		return found ?? ""
	}

	private static func headingText(_ node: Node) -> String? {
		if let text = [node.title, node.value, node.description].compactMap({ $0.flatMap { cleaned($0) } }).first {
			return text
		}
		let label = label(of: node)
		return label.isEmpty ? nil : label
	}

	private static func value(of node: Node, kind: String) -> String? {
		if let text = node.value {
			// An address keeps its end (the page, a #fragment): the start is the same for the whole site.
			return text.contains("://") ? middleCut(text, limit: 100) : cleaned(text, limit: 60)
		}
		guard let number = node.rawValue as? NSNumber else { return nil }
		switch kind {
		case "checkbox", "switch": return number.intValue == 0 ? "off" : "on"
		case "option", "tab": return number.intValue == 0 ? nil : "selected"
		default: return nil
		}
	}

	/// Visible: some of it is inside the clip (the window, the page's viewport, the scroll area it's in).
	private static func isOnScreen(_ frame: CGRect, clip: CGRect) -> Bool {
		guard !clip.isNull else { return true }
		if frame.width <= 0 || frame.height <= 0 { return clip.contains(frame.origin) }
		let overlap = frame.intersection(clip)
		return !overlap.isNull && overlap.width >= 1 && overlap.height >= 1
	}

	/// The filter's words: "brooklyn|continue watching" or "play, pause" match either.
	static func terms(_ filter: String?) -> [String] {
		(filter ?? "").lowercased().split(whereSeparator: { "|,;".contains($0) })
			.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
	}

	static func matches(_ terms: [String], label: String, value: String?) -> Bool {
		let haystack = (label + " " + (value ?? "")).lowercased()
		return terms.contains { haystack.contains($0) }
	}

	/// Long text cut in the middle ("file:///Users/…/screen-control.html#b99"), so both ends stay readable.
	static func middleCut(_ text: String, limit: Int) -> String? {
		guard let flat = cleaned(text, limit: Int.max) else { return nil }
		guard flat.count > limit else { return flat }
		let head = limit * 45 / 100
		return String(flat.prefix(head)) + "…" + String(flat.suffix(limit - head - 1))
	}

	/// What pressing or typing changed, from the lists before and after, so the model needn't check by other means
	/// (ChatGPT spent 11 calls confirming a press that had worked; docs/zen/SCREEN-CONTROL-PLAN.md §5).
	static func changes(before: Listing?, after: Listing, acted: Element?) -> String {
		guard let before else { return "" }
		var notes: [String] = []
		if after.title != before.title, let title = after.title.flatMap({ cleaned($0, limit: 90) }) {
			notes.append("The title is now \"\(title)\".")
		}
		if after.address != before.address, let address = after.address {
			notes.append("The address is now \(address).")
		}
		let hadDialog = before.elements.contains { $0.place == .dialog }
		let hasDialog = after.elements.contains { $0.place == .dialog }
		if hasDialog, !hadDialog { notes.append("A dialog opened.") }
		if hadDialog, !hasDialog { notes.append("The dialog closed.") }
		if let acted, let now = after.elements.first(where: { CFEqual($0.ref, acted.ref) }), now.value != acted.value {
			notes.append("\"\(acted.label)\" is now \(now.value.map { "\"\($0)\"" } ?? "empty").")
		}
		if notes.isEmpty {
			let shape = { (listing: Listing) in listing.elements.map { "\($0.kind)|\($0.label)|\($0.value ?? "")" } }
			notes.append(
				shape(before) == shape(after)
					? "Nothing Zen can see changed: the same title, address and controls."
					: "The window's controls changed.")
		}
		return notes.joined(separator: " ")
	}

	/// One line of readable text, or nil when there's nothing in it.
	static func cleaned(_ text: String, limit: Int = 80) -> String? {
		let flat = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
			.trimmingCharacters(in: .whitespaces)
		guard !flat.isEmpty else { return nil }
		return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
	}

	private static func copy(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
		var value: CFTypeRef?
		return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
	}

	static func attribute<T>(_ element: AXUIElement, _ key: String) -> T? {
		copy(element, key) as? T
	}

	/// An element as a set member: the same control reached twice is one.
	struct Key: Hashable {
		let element: AXUIElement
		init(_ element: AXUIElement) { self.element = element }
		func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
		static func == (a: Key, b: Key) -> Bool { CFEqual(a.element, b.element) }
	}
}
