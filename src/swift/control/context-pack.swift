import AppKit
import ApplicationServices

/// What was in front when you spoke, as exact text for the engine (FOUNDATION-PLAN §10): the app, its window, the file
/// or page it shows, the field the cursor was in and what it held, and the text you'd selected. It goes before your
/// words as one note, so "this", "here" and "what I selected" need no screenshot. Never a password field's text,
/// nothing from a password manager but its name, and nothing at all with screen access off or the Mac locked.
struct ContextPack: Equatable, Sendable {
	struct Field: Equatable, Sendable {
		/// "text field", "search field", "text area"…
		var kind: String
		var label: String
		/// What's in it; nil for a password field (never read) or one that doesn't say.
		var text: String?
		var isSecure: Bool
	}

	var app: String
	var window: String?
	/// The file or folder the window shows, `~` for home.
	var path: String?
	/// A browser's page.
	var address: String?
	var field: Field?
	var selection: String?
	/// How long reading it took, for the log (not part of the note).
	var milliseconds = 0

	/// The most of a field's text that goes, around the cursor.
	static let textLimit = 1_200
	static let selectionLimit = 2_000
	static let addressLimit = 300

	/// How the note begins: the Threads window knows it by this.
	static let opening = "On screen when the user spoke"

	/// The note the engine reads before what you said: one bracketed paragraph (no blank line inside), so the Threads
	/// window takes it for a note, not your words.
	var note: String {
		var lines = ["[\(Self.opening) (read by Zen as text; the user didn't say this):", "App: \(app)"]
		if let window { lines.append("Window: \(Self.quoted(window))") }
		if let path { lines.append("Path: \(path)") }
		if let address { lines.append("Address: \(address)") }
		if let field {
			let name = field.label.isEmpty ? field.kind : "\(field.kind) \(Self.quoted(field.label))"
			if field.isSecure {
				lines.append("Cursor in: a password field (not read)")
			} else if let text = field.text {
				lines.append(
					text.isEmpty ? "Cursor in: \(name), empty" : "Cursor in: \(name), holding \(Self.quoted(text))")
			} else {
				lines.append("Cursor in: \(name)")
			}
		}
		if let selection { lines.append("Selected: \(Self.quoted(selection))") }
		// A path can hold anything: still never a blank line.
		return Self.flattened(lines.joined(separator: "\n") + "]")
	}

	/// One short line for the log: what was found, never what it says.
	var logLine: String {
		var parts = [app]
		if window != nil { parts.append("window") }
		if path != nil { parts.append("path") }
		if address != nil { parts.append("address") }
		if let field {
			parts.append(
				field.isSecure ? "password field" : "\(field.kind)\(field.text.map { " \($0.count) chars" } ?? "")")
		}
		if let selection { parts.append("selection \(selection.count) chars") }
		return parts.joined(separator: " · ")
	}

	// MARK: Pieces (pure, for tests)

	/// In quotes, its line breaks kept but never a blank line (that would end the note).
	static func quoted(_ text: String) -> String { "\"\(flattened(text))\"" }

	static func flattened(_ text: String) -> String {
		text.replacingOccurrences(of: #"\r\n?"#, with: "\n", options: .regularExpression)
			.replacingOccurrences(of: #"\n[ \t]*(\n[ \t]*)+"#, with: "\n", options: .regularExpression)
			.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	/// At most `limit` characters of `text`, around `cursor` (a character offset) when it's long: the part you're
	/// working on. "…" marks what's left out.
	static func cut(_ text: String, around cursor: Int?, limit: Int) -> String {
		guard text.count > limit else { return text }
		let characters = Array(text)
		let middle = min(max(cursor ?? characters.count / 2, 0), characters.count)
		var start = max(0, middle - limit / 2)
		let end = min(characters.count, start + limit)
		start = max(0, end - limit)
		return (start > 0 ? "…" : "") + String(characters[start..<end]) + (end < characters.count ? "…" : "")
	}

	/// A page's address, cut to `addressLimit`, with what looks like a secret in its query or fragment hidden (a
	/// sign-in link's token, a one-time code).
	static func address(_ url: String) -> String? {
		let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
		let (page, fragment) = split(trimmed, at: "#")
		let (base, query) = split(page, at: "?")
		var hidden = base + (query.map { "?" + hiddenSecrets($0) } ?? "")
		if let fragment { hidden += "#" + (fragment.contains("=") ? hiddenSecrets(fragment) : fragment) }
		return hidden.count > addressLimit ? String(hidden.prefix(addressLimit - 1)) + "…" : hidden
	}

	/// Names of query parameters (or their last part: `access_token`, `auth.code`) whose value is kept back.
	static let secretNames: Set<String> = [
		"token", "secret", "password", "passwd", "pwd", "auth", "code", "key", "apikey", "sig", "signature", "session",
		"sessionid", "sid", "otp", "ticket", "nonce", "jwt", "credential", "credentials",
	]

	private static func hiddenSecrets(_ pairs: String) -> String {
		pairs.split(separator: "&", omittingEmptySubsequences: false).map { pair in
			guard let equals = pair.firstIndex(of: "=") else { return String(pair) }
			let name = pair[..<equals]
			let lowered = name.lowercased()
			let last = lowered.split(whereSeparator: { "_-.".contains($0) }).last.map(String.init) ?? lowered
			return secretNames.contains(lowered) || secretNames.contains(last) ? name + "=…" : String(pair)
		}.joined(separator: "&")
	}

	private static func split(_ text: String, at mark: Character) -> (String, String?) {
		guard let index = text.firstIndex(of: mark) else { return (text, nil) }
		return (String(text[..<index]), String(text[text.index(after: index)...]))
	}

	/// The path of a window's document (`AXDocument`, a file URL), `~` for home; nil for anything else (a web page).
	static func path(document: String, home: String = NSHomeDirectory()) -> String? {
		guard let url = URL(string: document), url.isFileURL else { return nil }
		let path = url.standardizedFileURL.path
		guard !path.isEmpty else { return nil }
		return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
	}

	/// What a field is, in a few words.
	static func kind(role: String?, subrole: String?, description: String?) -> String {
		if subrole == "AXSearchField" { return "search field" }
		switch role {
		case "AXTextField": return "text field"
		case "AXTextArea": return "text area"
		case "AXComboBox": return "combo box"
		case "AXWebArea": return "web page"
		default: return description.flatMap { $0.isEmpty ? nil : $0 } ?? "field"
		}
	}

	/// Roles whose value is text someone types.
	static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox"]

	/// Apps whose windows name what they keep safe: only the app's name goes.
	static func isPrivate(bundleID: String?) -> Bool {
		guard let id = bundleID?.lowercased() else { return false }
		return [
			"com.1password", "com.agilebits", "com.bitwarden", "com.lastpass", "com.dashlane", "in.sinew.enpass",
			"com.apple.passwords",  // the Passwords app and its menu bar extra
		]
		.contains(where: id.hasPrefix) || id == "com.apple.keychainaccess"
	}
}

// MARK: Reading the Mac

/// Reads a `ContextPack` through Accessibility, with short timeouts and nothing switched on in the app (computer
/// control does that, when it lists controls: VS Code takes it for a screen reader). What an app doesn't expose by
/// itself is left out.
enum ContextReader {
	/// How long an app gets to answer each question.
	static let timeout: Float = 0.2
	/// A browser's window is searched this far for its page's address…
	static let maxSearched = 160
	/// …for this long at most (an app that hangs answers each question only at the timeout).
	static let searchBudget: TimeInterval = 0.4

	/// What's in front of you in `app` now (off the main thread: a stuck app costs a few short timeouts).
	static func read(app: NSRunningApplication) -> ContextPack {
		let started = Date()
		var pack = readPack(app: app)
		pack.milliseconds = Int(Date().timeIntervalSince(started) * 1000)
		return pack
	}

	private static func readPack(app: NSRunningApplication) -> ContextPack {
		var pack = ContextPack(app: app.localizedName ?? app.bundleIdentifier ?? "an app")
		guard !NeverLookAt.contains(bundleID: app.bundleIdentifier, owner: app.localizedName), AXIsProcessTrusted()
		else { return pack }
		let axApp = AXUIElementCreateApplication(app.processIdentifier)
		AXUIElementSetMessagingTimeout(axApp, timeout)
		let top = copy(axApp, [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute])
		if let window = element(top[0]) {
			AXUIElementSetMessagingTimeout(window, timeout)
			let values = copy(window, [kAXTitleAttribute, kAXDocumentAttribute])
			pack.window = (values[0] as? String).flatMap { UIElements.cleaned($0, limit: 200) }
			let document = values[1] as? String
			pack.path = document.flatMap { ContextPack.path(document: $0) }
			if UIElements.isBrowser(app) {
				pack.address =
					document.flatMap { $0.hasPrefix("http") ? ContextPack.address($0) : nil }
					?? address(in: window)
			}
		}
		if let focused = element(top[1]) { read(focused: focused, into: &pack) }
		return pack
	}

	/// The field with the cursor, and the selected text.
	private static func read(focused: AXUIElement, into pack: inout ContextPack) {
		AXUIElementSetMessagingTimeout(focused, timeout)
		let values = copy(
			focused,
			[
				kAXRoleAttribute, kAXSubroleAttribute, kAXRoleDescriptionAttribute, kAXDescriptionAttribute,
				kAXTitleAttribute, kAXPlaceholderValueAttribute,
			])
		let role = values[0] as? String
		let subrole = values[1] as? String
		let isSecure = DictationText.isSecure(role: role, subrole: subrole)
		let label =
			[values[3], values[4], values[5]].compactMap {
				($0 as? String).flatMap { UIElements.cleaned($0, limit: 80) }
			}
			.first ?? ""
		let kind = ContextPack.kind(role: role, subrole: subrole, description: values[2] as? String)
		guard !isSecure, !UIElements.isInsideSecureField(focused) else {
			pack.field = ContextPack.Field(kind: kind, label: label, text: nil, isSecure: true)
			return
		}
		let reading = copy(focused, [kAXValueAttribute, kAXSelectedTextAttribute, kAXSelectedTextRangeAttribute])
		if let selected = reading[1] as? String, !ContextPack.flattened(selected).isEmpty {
			pack.selection = ContextPack.cut(selected, around: nil, limit: ContextPack.selectionLimit)
		}
		// A page, a list or a button has the focus: its value isn't text you typed.
		guard let role, ContextPack.textRoles.contains(role) else { return }
		var cursor: Int?
		if let range = reading[2], CFGetTypeID(range) == AXValueGetTypeID() {
			var value = CFRange()
			if AXValueGetValue(range as! AXValue, .cfRange, &value) { cursor = value.location }
		}
		let text = (reading[0] as? String).map { ContextPack.cut($0, around: cursor, limit: ContextPack.textLimit) }
		pack.field = ContextPack.Field(kind: kind, label: label, text: text, isSecure: false)
	}

	/// A browser page's address: the web area's own (`AXURL`), else the address bar's text, from a short search of
	/// the window that never goes into the page.
	private static func address(in window: AXUIElement) -> String? {
		var queue = [window]
		var searched = 0
		var bar: String?
		let deadline = Date().addingTimeInterval(searchBudget)
		while !queue.isEmpty, searched < maxSearched, Date() < deadline {
			let next = queue.removeFirst()
			searched += 1
			AXUIElementSetMessagingTimeout(next, timeout)
			guard let (role, subrole) = UIElements.roles(next),
				!DictationText.isSecure(role: role, subrole: subrole)
			else { continue }
			if role == "AXWebArea" {
				let value = copy(next, [kAXURLAttribute])[0]
				if let url = (value as? URL)?.absoluteString ?? (value as? String),
					let address = ContextPack.address(url)
				{
					return address
				}
				continue  // the page's own fields aren't the address bar
			}
			if bar == nil, role == "AXTextField", let text: String = UIElements.attribute(next, kAXValueAttribute),
				!text.contains(" "),
				text.contains(".")
			{
				bar = text
			}
			queue.append(contentsOf: UIElements.attribute(next, kAXChildrenAttribute) ?? [])
		}
		return bar.flatMap(ContextPack.address)
	}

	/// Several attributes in one round trip, nil for each that couldn't be read.
	private static func copy(_ element: AXUIElement, _ names: [String]) -> [CFTypeRef?] {
		var values: CFArray?
		let status = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &values)
		if status == .success, let all = values as? [AnyObject], all.count == names.count {
			return all.map { isError($0) ? nil : $0 }
		}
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
