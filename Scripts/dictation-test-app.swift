// The app Scripts/dictation-test.sh dictates into. That script builds it (swiftc) into two bundles, "Zen Dictation Test"
// and "Zen Dictation Other". It takes orders by distributed notification and says what its fields hold, so the test
// needs no Accessibility or Apple Events of its own.
//   Fields: A (a text view) and A2 (a text field) in window A, B (a text view) in window B, P (a password field) in
//   window P, T (a text view that calls itself a terminal, as VS Code's terminal pane does) in window T.
//   Orders, as {do: …}: front {field} (its window in front, the cursor in it) · focus {field} (the cursor only) ·
//   close {window} · fullscreen {window} (in or out) · reset (every window again, empty) · dump {out} (writes
//   "field=text" lines, line breaks as \n) · fill {field, text} · select {field, from, length} (the cursor in it,
//   that much selected; length 0: the cursor at from) · title {window, title} · document {window, path} (the file it
//   shows; none: no path) · quit
//   Scripts/typing-test.sh uses it too, and plays a slow first launch with Info.plist keys: ZenStartDelay (seconds
//   running before it's done launching) and ZenWindowDelay (seconds in front before its windows come).
//   Scripts/context-test.sh reads what it shows; with ZenStayBehind it never comes in front by itself.
import AppKit

final class TestApp: NSObject, NSApplicationDelegate {
	private let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Zen Dictation Test"
	private var windows: [String: NSWindow] = [:]
	private var fields: [String: NSView] = [:]

	func applicationDidFinishLaunching(_ notification: Notification) {
		NSApp.mainMenu = menu()
		let windowDelay = Self.delay("ZenWindowDelay")
		if windowDelay == 0 { reset() }
		let channel = Notification.Name("com.pixelzen.dictation-test." + (Bundle.main.bundleIdentifier ?? "app"))
		DistributedNotificationCenter.default().addObserver(forName: channel, object: nil, queue: .main) {
			[weak self] note in
			self?.handle(note.userInfo as? [String: String] ?? [:])
		}
		if Self.delay("ZenStayBehind") > 0 {
			// Behind whatever you're using: its windows are there, the cursor in A, and nothing comes in front.
			if let view = fields["A"] { view.window?.makeFirstResponder(view) }
			return
		}
		NSApp.activate(ignoringOtherApps: true)
		guard windowDelay > 0 else { return front("A") }
		// In front with no window yet, as an Electron app's comes seconds later (Scripts/typing-test.sh).
		DispatchQueue.main.asyncAfter(deadline: .now() + windowDelay) {
			self.reset()
			self.front("A")
		}
	}

	/// Seconds from the bundle's Info.plist: how a slow first launch is played.
	static func delay(_ key: String) -> TimeInterval {
		(Bundle.main.object(forInfoDictionaryKey: key) as? String).flatMap(TimeInterval.init) ?? 0
	}

	private func handle(_ order: [String: String]) {
		switch order["do"] {
		case "front": front(order["field"] ?? "A")
		case "focus":
			if let view = fields[order["field"] ?? ""] { view.window?.makeFirstResponder(view) }
		case "close": close(order["window"] ?? "")
		case "fullscreen":  // into full screen, or out: its own Space, and the Mac goes there
			guard let window = windows[order["window"] ?? ""] else { return }
			window.collectionBehavior.insert(.fullScreenPrimary)
			window.toggleFullScreen(nil)
		case "reset": reset()
		case "dump": dump(to: order["out"] ?? "")
		case "fill":
			let text = order["text"] ?? ""
			if let view = fields[order["field"] ?? ""] as? NSTextView { view.string = text }
			if let view = fields[order["field"] ?? ""] as? NSTextField { view.stringValue = text }
		case "select":
			let from = Int(order["from"] ?? "") ?? 0
			select(order["field"] ?? "", from: from, length: Int(order["length"] ?? "") ?? 0)
		case "title": windows[order["window"] ?? ""]?.title = order["title"] ?? ""
		case "document":
			let path = order["path"] ?? ""
			windows[order["window"] ?? ""]?.representedURL = path.isEmpty ? nil : URL(fileURLWithPath: path)
		case "quit": NSApp.terminate(nil)
		default: break
		}
	}

	private func front(_ field: String) {
		guard let view = fields[field], let window = view.window else { return }
		NSApp.activate(ignoringOtherApps: true)
		window.makeKeyAndOrderFront(nil)
		window.makeFirstResponder(view)
	}

	/// The cursor in `field`, with `length` characters from `from` selected.
	private func select(_ field: String, from: Int, length: Int) {
		guard let view = fields[field], let window = view.window else { return }
		window.makeFirstResponder(view)
		let range = NSRange(location: from, length: length)
		if let text = view as? NSTextView { return text.setSelectedRange(range) }
		(view as? NSTextField)?.currentEditor()?.selectedRange = range
	}

	/// Closed for good: nothing keeps the window, so it's gone, as a closed document window is.
	private func close(_ key: String) {
		guard let window = windows.removeValue(forKey: key) else { return }
		for (field, view) in fields where view.window === window { fields[field] = nil }
		window.close()
	}

	private func reset() {
		for key in Array(windows.keys) { close(key) }
		let terminal = textView()
		terminal.setAccessibilityLabel("Terminal 1, zsh")
		addWindow("A", at: NSPoint(x: 160, y: 420), fields: [("A", textView()), ("A2", NSTextField(string: ""))])
		addWindow("B", at: NSPoint(x: 220, y: 360), fields: [("B", textView())])
		addWindow("P", at: NSPoint(x: 280, y: 300), fields: [("P", NSSecureTextField(string: ""))])
		addWindow("T", at: NSPoint(x: 340, y: 240), fields: [("T", terminal)])
	}

	private func addWindow(_ key: String, at origin: NSPoint, fields list: [(String, NSView)]) {
		let window = NSWindow(
			contentRect: NSRect(x: origin.x, y: origin.y, width: 440, height: 220),
			styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
		window.isReleasedWhenClosed = false
		window.title = "\(name) \(key)"
		let content = NSView(frame: NSRect(x: 0, y: 0, width: 440, height: 220))
		var top: CGFloat = 200
		for (field, view) in list {
			let height: CGFloat = view is NSTextView ? 120 : 24
			view.frame = NSRect(x: 16, y: top - height, width: 408, height: height)
			top -= height + 16
			content.addSubview(view)
			fields[field] = view
		}
		window.contentView = content
		window.orderFront(nil)
		windows[key] = window
	}

	private func textView() -> NSTextView {
		let view = NSTextView(frame: .zero)
		view.isRichText = false
		view.isAutomaticQuoteSubstitutionEnabled = false
		view.isAutomaticTextReplacementEnabled = false
		view.drawsBackground = true
		return view
	}

	private func dump(to path: String) {
		guard !path.isEmpty else { return }
		let lines = fields.keys.sorted().map { field -> String in
			let view = fields[field]
			let text = (view as? NSTextView)?.string ?? (view as? NSTextField)?.stringValue ?? ""
			let escaped = text.replacingOccurrences(of: "\n", with: "\\n")
			return "\(field)=" + escaped.replacingOccurrences(of: "\r", with: "\\r")
		}
		let partial = path + ".partial"
		try? (lines.joined(separator: "\n") + "\n").write(toFile: partial, atomically: false, encoding: .utf8)
		try? FileManager.default.removeItem(atPath: path)
		try? FileManager.default.moveItem(atPath: partial, toPath: path)
	}

	private func menu() -> NSMenu {
		let main = NSMenu()
		let appItem = NSMenuItem()
		appItem.submenu = NSMenu()
		appItem.submenu?.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
		main.addItem(appItem)
		let fileItem = NSMenuItem()
		let file = NSMenu(title: "File")
		file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
		fileItem.submenu = file
		main.addItem(fileItem)
		let editItem = NSMenuItem()
		let edit = NSMenu(title: "Edit")
		edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
		edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
		edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
		edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
		editItem.submenu = edit
		main.addItem(editItem)
		return main
	}
}

let app = NSApplication.shared
let delegate = TestApp()
app.delegate = delegate
app.setActivationPolicy(.regular)
Thread.sleep(forTimeInterval: TestApp.delay("ZenStartDelay"))  // running, not yet done launching
app.run()
