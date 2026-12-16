import AppKit
import ApplicationServices

struct SettingsPane: Equatable {
	let name: String
	let url: URL
	let aliases: [String]
	let windowTitles: [String]

	private init(_ name: String, _ route: String, aliases: [String] = [], titles: [String] = []) {
		self.name = name
		url = URL(string: "x-apple.systempreferences:\(route)")!
		self.aliases = aliases
		windowTitles = [name] + titles
	}

	// System Settings keeps many of its pane routes across macOS 14–26 while changing their visible names.
	static let all: [Self] = [
		.init("Wi-Fi", "com.apple.wifi-settings-extension", aliases: ["wireless", "wlan"]),
		.init("Bluetooth", "com.apple.BluetoothSettings"),
		.init("Network", "com.apple.Network-Settings.extension"),
		.init("Notifications", "com.apple.Notifications-Settings.extension", aliases: ["notification"]),
		.init("Sound", "com.apple.Sound-Settings.extension", aliases: ["audio", "volume"]),
		.init("Focus", "com.apple.Focus-Settings.extension", aliases: ["do not disturb", "dnd"]),
		.init("Screen Time", "com.apple.Screen-Time-Settings.extension"),
		.init(
			"General", "com.apple.systempreferences.GeneralSettings",
			aliases: [
				"about", "about this mac", "software update", "storage", "airdrop & handoff", "airdrop",
				"date & time", "language & region", "sharing", "time machine",
			]),
		.init("Appearance", "com.apple.Appearance-Settings.extension", aliases: ["dark mode", "theme"]),
		.init("Accessibility", "com.apple.Accessibility-Settings.extension"),
		.init("Control Centre", "com.apple.ControlCenter-Settings.extension", titles: ["Control Center", "Menu Bar"]),
		.init(
			"Siri", "com.apple.Siri-Settings.extension", aliases: ["spotlight", "apple intelligence"],
			titles: ["Siri & Spotlight", "Apple Intelligence & Siri"]),
		.init("Privacy & Security", "com.apple.settings.PrivacySecurity.extension", aliases: ["privacy", "security"]),
		.init(
			"Desktop & Dock", "com.apple.Desktop-Settings.extension",
			aliases: ["dock", "desktop", "default web browser", "default browser"]),
		.init(
			"Displays", "com.apple.Displays-Settings.extension",
			aliases: ["display", "night shift", "screen", "monitor"]),
		.init("Wallpaper", "com.apple.Wallpaper-Settings.extension", aliases: ["wallpapers"]),
		.init("Battery", "com.apple.Battery-Settings.extension", aliases: ["power", "energy"]),
		.init("Lock Screen", "com.apple.Lock-Screen-Settings.extension"),
		.init(
			"Touch ID & Password", "com.apple.Touch-ID-Settings.extension", aliases: ["touch id"],
			titles: ["Login Password"]),
		.init("Users & Groups", "com.apple.Users-Groups-Settings.extension", aliases: ["users", "groups"]),
		.init(
			"Passwords", "com.apple.Passwords-Settings.extension", aliases: ["autofill"],
			titles: ["AutoFill & Passwords"]),
		.init("Internet Accounts", "com.apple.Internet-Accounts-Settings.extension", aliases: ["accounts"]),
		.init("Keyboard", "com.apple.Keyboard-Settings.extension"),
		.init("Trackpad", "com.apple.Trackpad-Settings.extension"),
		.init("Mouse", "com.apple.Mouse-Settings.extension"),
		.init(
			"Printers", "com.apple.Print-Scan-Settings.extension", aliases: ["printer", "scanner", "scanners"],
			titles: ["Printers & Scanners"]),
		.init("FileVault", "com.apple.settings.PrivacySecurity.extension?FileVault", aliases: ["disk encryption"]),
		.init(
			"Login Items", "com.apple.LoginItems-Settings.extension", aliases: ["startup items", "extensions"],
			titles: ["Login Items & Extensions"]),
	]

	static func lookup(_ name: String) -> Self? {
		if let direct = match(name) { return direct }
		// Breadcrumb paths ("General > About", "Privacy & Security → FileVault"): try most specific segment first.
		let parts = name.components(separatedBy: CharacterSet(charactersIn: ">→/"))
			.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
			.filter { !$0.isEmpty }
		if parts.count > 1 {
			for part in parts.reversed() {
				if let found = match(part) { return found }
			}
		}
		return nil
	}

	private static func match(_ name: String) -> Self? {
		let value = normalized(name)
		guard !value.isEmpty else { return nil }
		if let exact = all.first(where: { pane in
			(pane.windowTitles + pane.aliases).contains { normalized($0) == value }
		}) {
			return exact
		}
		for suffix in ["settings", "preferences", "pane"] where value.hasSuffix(suffix) {
			let stem = String(value.dropLast(suffix.count))
			guard !stem.isEmpty else { continue }
			if let found = all.first(where: { pane in
				(pane.windowTitles + pane.aliases).contains { normalized($0) == stem }
			}) {
				return found
			}
		}
		return nil
	}

	func matches(windowTitle title: String) -> Bool {
		// Battery appends the current charge to the title.
		let name = title.components(separatedBy: " – ").first ?? title
		return windowTitles.contains { Self.normalized($0) == Self.normalized(name) }
	}

	func matches(searchLabel label: String) -> Bool {
		matches(windowTitle: label) || (name == "Mouse" && Self.normalized(label) == "mouseandtrackpad")
	}

	func matches(searchWindowTitle title: String) -> Bool {
		matches(windowTitle: title) || (name == "Mouse" && Self.normalized(title) == "pointercontrol")
	}

	private static func normalized(_ name: String) -> String {
		name.lowercased()
			.replacingOccurrences(of: "&", with: "and")
			.filter { $0.isLetter || $0.isNumber }
	}
}

enum SettingsPaneNavigation {
	static let bundleID = "com.apple.systempreferences"
	static let appURL = URL(fileURLWithPath: "/System/Applications/System Settings.app", isDirectory: true)

	static func window() -> (NSRunningApplication, AXUIElement)? {
		guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
			return nil
		}
		let ref = AXUIElementCreateApplication(app.processIdentifier)
		AXUIElementSetMessagingTimeout(ref, 0.15)
		let window: AXUIElement? =
			attribute(ref, kAXFocusedWindowAttribute)
			?? (attribute(ref, kAXWindowsAttribute) as [AXUIElement]?)?.first
		guard let window, role(of: window) == "AXWindow" else { return nil }
		return (app, window)
	}

	static func title(of window: AXUIElement) -> String { attribute(window, kAXTitleAttribute) ?? "" }

	static func matches(_ pane: SettingsPane, window: AXUIElement) -> Bool {
		let title = title(of: window)
		if pane.matches(windowTitle: title) { return true }
		// On macOS 26 the General view has its heading in the content and leaves AXTitle empty.
		guard title.isEmpty, pane.name == "General",
			let split = first(in: window, depth: 3, where: { role(of: $0) == "AXSplitGroup" }),
			let content = children(of: split).last
		else { return false }
		return first(in: content, depth: 5) {
			let label: String = attribute($0, kAXValueAttribute) ?? ""
			return role(of: $0) == "AXStaticText" && pane.matches(windowTitle: label)
		} != nil
	}

	static func open(
		_ pane: SettingsPane, check: () throws -> Void
	) throws -> (NSRunningApplication, AXUIElement)? {
		let deadline = ProcessInfo.processInfo.systemUptime + 3
		let directDeadline = deadline - 1.5
		if NSWorkspace.shared.open(pane.url) {
			while ProcessInfo.processInfo.systemUptime < directDeadline {
				try check()
				if let (app, window) = window(), matches(pane, window: window) { return (app, window) }
				Thread.sleep(forTimeInterval: 0.05)
			}
		}
		NSWorkspace.shared.open(appURL)
		return try search(pane, until: deadline, check: check)
	}

	static func search(
		_ pane: SettingsPane, until deadline: TimeInterval, check: () throws -> Void = {}
	) throws -> (NSRunningApplication, AXUIElement)? {
		var didSetQuery = false
		var didSelect = false
		while ProcessInfo.processInfo.systemUptime < deadline {
			try check()
			if let (app, window) = window() {
				if didSelect {
					if pane.matches(searchWindowTitle: title(of: window)) || matches(pane, window: window) {
						return (app, window)
					}
				} else if !didSetQuery {
					if let field = first(
						in: window, depth: 6,
						where: {
							attribute($0, kAXSubroleAttribute) as String? == "AXSearchField"
								|| (role(of: $0) == "AXTextField"
									&& attribute($0, kAXDescriptionAttribute) as String? == "Search")
						})
					{
						AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
						// Focusing switches the sidebar to the search view asynchronously.
						Thread.sleep(forTimeInterval: 0.1)
						try check()
						didSetQuery =
							AXUIElementSetAttributeValue(
								field, kAXValueAttribute as CFString, pane.name as CFString) == .success
					}
				} else if let row = result(for: pane, in: window) {
					didSelect =
						AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue)
						== .success
						|| AXUIElementPerformAction(row, kAXPressAction as CFString) == .success
				}
			}
			Thread.sleep(forTimeInterval: 0.05)
		}
		return nil
	}

	private static func result(for pane: SettingsPane, in window: AXUIElement) -> AXUIElement? {
		guard let sidebar = first(in: window, depth: 6, where: { ["AXOutline", "AXTable"].contains(role(of: $0)) })
		else { return nil }
		return children(of: sidebar).first { row in
			guard role(of: row) == "AXRow", let cell = children(of: row).first,
				let label = children(of: cell).first
			else { return false }
			let text: String = attribute(label, kAXValueAttribute) ?? attribute(label, kAXTitleAttribute) ?? ""
			return pane.matches(searchLabel: text)
		}
	}

	private static func role(of element: AXUIElement) -> String { attribute(element, kAXRoleAttribute) ?? "" }
	private static func children(of element: AXUIElement) -> [AXUIElement] {
		attribute(element, kAXChildrenAttribute) ?? []
	}

	private static func first(
		in element: AXUIElement, depth: Int, where predicate: (AXUIElement) -> Bool
	) -> AXUIElement? {
		if predicate(element) { return element }
		guard depth > 0 else { return nil }
		for child in children(of: element) {
			if let match = first(in: child, depth: depth - 1, where: predicate) { return match }
		}
		return nil
	}

	private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
		var value: CFTypeRef?
		guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
		return value as? T
	}
}
