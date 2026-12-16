import AppKit
import ApplicationServices

/// The apps Zen never looks at (Settings → Privacy, docs/zen/SHOW-ME-PLAN.md §7): password managers always, plus the
/// ones the person added. Their windows are blacked out in screenshots, they can't be listed, read or pointed into, and
/// the context pack names only the app. Read from the control worker as well as the main thread.
enum NeverLookAt {
	private static let lock = NSLock()
	nonisolated(unsafe) private static var addedIDs: Set<String> = []

	/// The bundle ids the person added, lowercased (set from the config at launch and on every change).
	static var added: Set<String> {
		get { lock.withLock { addedIDs } }
		set { lock.withLock { addedIDs = Set(newValue.map { $0.lowercased() }) } }
	}

	static func contains(bundleID: String?, owner: String? = nil, added: Set<String> = Self.added) -> Bool {
		let ids = [owner, bundleID].compactMap { $0?.lowercased() }
		if ids.contains(where: Redaction.isSystemPrompt) { return true }
		guard let id = bundleID?.lowercased() else { return false }
		return Redaction.passwordManagerName(bundleID: id) != nil || ContextPack.isPrivate(bundleID: id)
			|| added.contains(where: { $0.lowercased() == id })
	}
}

/// What a screenshot must not show (docs/zen/SHOW-ME-PLAN.md §7): password fields, password managers and the apps the
/// person told Zen never to look at. Each is filled with black before the image leaves Zen. Frames are global screen
/// points with a top-left origin, as in UIElements and CGWindowList.
enum Redaction {
	/// Password managers and the system's own password prompts, by bundle id: blacked out by default.
	static let passwordManagers: [String: String] = [
		"com.1password.1password": "1Password",
		"com.agilebits.onepassword7": "1Password",
		"com.bitwarden.desktop": "Bitwarden",
		"com.dashlane.dashlanephonefinal": "Dashlane",
		"com.dashlane.Dashlane": "Dashlane",
		"com.callpod.keepermac": "Keeper",
		"com.keepersecurity.keeper": "Keeper",
		"com.lastpass.LastPass": "LastPass",
		"in.sinew.Enpass-Desktop": "Enpass",
		"me.proton.pass.electron": "Proton Pass",
		"com.apple.Passwords": "Passwords",
		"com.apple.keychainaccess": "Keychain Access",
	]

	/// Windows of these processes are always blacked out: the system's password and Touch ID prompts.
	private static let systemPrompts: Set<String> = ["securityagent", "coreautha", "kerberos"]

	static func isSystemPrompt(_ id: String) -> Bool {
		let executable = id.split(separator: ".").last.map(String.init) ?? id
		return (id == executable || id.hasPrefix("com.apple.")) && systemPrompts.contains(executable)
	}

	static func passwordManagerName(bundleID: String) -> String? {
		passwordManagers.first { $0.key.lowercased() == bundleID.lowercased() }?.value
	}

	/// How long finding password fields may take before the screenshot is refused rather than sent unchecked.
	static let fieldBudget: TimeInterval = 0.3
	static let refusal = "Zen couldn't check this screen for passwords, so it didn't look."

	/// One on-screen window, front to back as CGWindowList gives them.
	struct Window: Equatable {
		var frame: CGRect
		var owner: String
		var bundleID: String?
		var pid: pid_t
		var id: CGWindowID = 0
	}

	/// What to black out, and what the log says about it.
	struct Plan: Equatable {
		var rects: [CGRect] = []
		var fields = 0
		/// The apps whose windows were blacked out ("1Password").
		var apps: [String] = []

		var logLine: String {
			var parts = ["\(fields) field\(fields == 1 ? "" : "s")"]
			let count = apps.count
			parts.append(
				"\(count) window\(count == 1 ? "" : "s")" + (apps.isEmpty ? "" : " (\(apps.joined(separator: ", ")))"))
			return "privacy: screenshot redacted " + parts.joined(separator: ", ")
		}
		var isEmpty: Bool { rects.isEmpty }
	}

	/// Whether a window must be blacked out: a password manager, a system password prompt, or a never-look-at app.
	static func isBlocked(_ window: Window, neverLookAt: Set<String>) -> Bool {
		NeverLookAt.contains(bundleID: window.bundleID, owner: window.owner, added: neverLookAt)
	}

	/// The name a blocked window goes by in the log and in refusals.
	static func name(of window: Window) -> String {
		if let name = window.bundleID.flatMap(passwordManagerName) { return name }
		// The system's Touch ID and password prompts (coreautha, SecurityAgent) go by what they are.
		let ids = [window.owner, window.bundleID].compactMap { $0?.lowercased() }
		return ids.contains(where: isSystemPrompt) ? "a password prompt" : window.owner
	}

	static func requireCaptureOwner(bundleID: String?, name: String, alternateName: String? = nil) throws {
		if NeverLookAt.contains(bundleID: bundleID, owner: name)
			|| NeverLookAt.contains(bundleID: nil, owner: alternateName)
		{
			throw ControlError(message: "PixelZen is set never to look at \(name).")
		}
	}

	static func captureLabel(
		bundleID: String?, name: String, alternateName: String? = nil, title: () -> String
	) throws -> String {
		try requireCaptureOwner(bundleID: bundleID, name: name, alternateName: alternateName)
		let title = title()
		return title.isEmpty ? name : "\(name) · \(title)"
	}

	/// A rectangle in screen points as pixels in an image of `captured` (top-left origin), grown by a pixel so no
	/// anti-aliased edge of a password dot survives; nil when it's outside the image.
	static func pixelRect(_ rect: CGRect, captured: CGRect, imageSize: CGSize) -> CGRect? {
		guard captured.width > 0, captured.height > 0 else { return nil }
		let scaleX = imageSize.width / captured.width
		let scaleY = imageSize.height / captured.height
		let pixels = CGRect(
			x: (rect.minX - captured.minX) * scaleX, y: (rect.minY - captured.minY) * scaleY,
			width: rect.width * scaleX, height: rect.height * scaleY
		).insetBy(dx: -1, dy: -1)
		let visible = pixels.intersection(CGRect(origin: .zero, size: imageSize))
		guard !visible.isNull, !visible.isEmpty else { return nil }
		return visible.integral
	}

	/// `image` (a capture of `captured`) with each rect filled black.
	static func apply(_ rects: [CGRect], to image: CGImage, captured: CGRect) -> CGImage? {
		let size = CGSize(width: image.width, height: image.height)
		let boxes = rects.compactMap { pixelRect($0, captured: captured, imageSize: size) }
		guard !boxes.isEmpty else { return image }
		guard
			let context = CGContext(
				data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
				space: CGColorSpace(name: CGColorSpace.sRGB)!,
				bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
		else { return nil }
		context.draw(image, in: CGRect(origin: .zero, size: size))
		context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
		for box in boxes {
			// Core Graphics counts up from the bottom; the image's rects count down from the top.
			context.fill(CGRect(x: box.minX, y: size.height - box.maxY, width: box.width, height: box.height))
		}
		return context.makeImage()
	}

	// MARK: Reading the Mac

	/// The windows that can contribute pixels to the requested capture. Window capture has exactly one source.
	/// Whether a window counts for a screen capture's password check. The Dock's see-through full-screen window, the
	/// menu bar and its items sit at the dock level or above and hold no fields: walking them would blow the budget,
	/// and the Dock's window (no AX window to match) would black out the whole capture. Password managers' panels and
	/// the system's password prompts count at any level, so they're still blacked out.
	static func isStageManagerChrome(_ window: Window, neverLookAt: Set<String>) -> Bool {
		window.bundleID?.lowercased() == "com.apple.windowmanager" && !isBlocked(window, neverLookAt: neverLookAt)
	}

	static func mayHoldFields(layer: Int, window: Window, neverLookAt: Set<String>) -> Bool {
		layer < RingWindow.dockLevel || isBlocked(window, neverLookAt: neverLookAt)
	}

	static func onScreenWindows(
		in captured: CGRect, windowID: CGWindowID?, neverLookAt: Set<String> = NeverLookAt.added
	) -> [Window]? {
		let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
		guard let infos = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
		let me = ProcessInfo.processInfo.processIdentifier
		var windows: [Window] = []
		for info in infos {
			guard let id = info[kCGWindowNumber as String] as? CGWindowID else { return nil }
			if let windowID, windowID != id { continue }
			guard let pid = info[kCGWindowOwnerPID as String] as? pid_t else { return nil }
			if pid == me || (info[kCGWindowAlpha as String] as? Double ?? 1) <= 0 { continue }
			guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
				let frame = CGRect(dictionaryRepresentation: bounds)
			else { return nil }
			guard !frame.isEmpty, frame.intersects(captured) else { continue }
			let owner = info[kCGWindowOwnerName as String] as? String ?? ""
			let window = Window(
				frame: frame, owner: owner,
				bundleID: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, pid: pid, id: id)
			let layer = info[kCGWindowLayer as String] as? Int ?? 0
			if windowID == nil, !Self.mayHoldFields(layer: layer, window: window, neverLookAt: neverLookAt) { continue }
			// Stage Manager's own see-through windows over its strip (icons, gesture overlays) hold no app content: the
			// apps' own windows under them are checked (or blacked out) themselves.
			if windowID == nil, Self.isStageManagerChrome(window, neverLookAt: neverLookAt) { continue }
			windows.append(window)
		}
		if windowID != nil, windows.first?.frame != captured { return nil }
		return windows.sorted { $0.id < $1.id }
	}

	struct Inspection {
		/// A missing entry means the whole window needs masking, including its portion under other windows.
		var fields: [CGWindowID: [CGRect]] = [:]
	}

	static func inspect(
		_ windows: [Window], neverLookAt: Set<String>, budget: TimeInterval,
		previous: Inspection? = nil
	) -> Inspection? {
		var axWindows: [pid_t: [(ref: AXUIElement, frame: CGRect)]] = [:]
		return inspect(
			windows, neverLookAt: neverLookAt, budget: budget, previous: previous,
			hasAccessibility: AXIsProcessTrusted()
		) { window, deadline in
			if axWindows[window.pid] == nil {
				let root = AXUIElementCreateApplication(window.pid)
				guard limitAX(root, deadline: deadline),
					UIElements.enableWebAccessibility(root, bundleID: window.bundleID),
					limitAX(root, deadline: deadline),
					let refs: [AXUIElement] = UIElements.attribute(root, kAXWindowsAttribute)
				else {
					axWindows[window.pid] = []
					return nil
				}
				var frames: [(AXUIElement, CGRect)] = []
				for ref in refs {
					guard limitAX(ref, deadline: deadline), let frame = PointTarget.frame(of: ref) else {
						axWindows[window.pid] = []
						return nil
					}
					frames.append((ref, frame))
				}
				axWindows[window.pid] = frames
			}
			let matches = axWindows[window.pid, default: []].filter { $0.frame == window.frame }
			guard !matches.isEmpty else { return nil }
			var fields: [CGRect] = []
			for match in matches {
				guard let found = passwordFields(in: match.ref, deadline: deadline) else { return nil }
				fields.append(contentsOf: found)
			}
			return fields
		}
	}

	static func inspect(
		_ windows: [Window], neverLookAt: Set<String>, budget: TimeInterval, previous: Inspection? = nil,
		hasAccessibility: Bool, now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
		fieldsInWindow: (Window, TimeInterval) -> [CGRect]?
	) -> Inspection? {
		guard hasAccessibility, budget > 0 else { return nil }
		let deadline = now() + budget
		var result = Inspection()
		for window in windows {
			if isBlocked(window, neverLookAt: neverLookAt) { continue }
			if let previous, previous.fields[window.id] == nil { continue }
			guard now() < deadline else { return nil }
			result.fields[window.id] = fieldsInWindow(window, deadline)
		}
		return now() < deadline ? result : nil
	}

	private static func limitAX(_ element: AXUIElement, deadline: TimeInterval) -> Bool {
		let remaining = deadline - ProcessInfo.processInfo.systemUptime
		guard remaining > 0 else { return false }
		return AXUIElementSetMessagingTimeout(element, Float(min(0.03, remaining))) == .success
	}

	private static func passwordFields(in window: AXUIElement, deadline: TimeInterval) -> [CGRect]? {
		let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXChildrenAttribute]
		var found: [CGRect] = []
		var seen = Set<UIElements.Key>()
		var pending: [(ref: AXUIElement, depth: Int)] = [(window, 0)]
		while let (ref, depth) = pending.popLast() {
			guard seen.insert(UIElements.Key(ref)).inserted else { continue }
			guard depth <= 60, limitAX(ref, deadline: deadline),
				let values = UIElements.checkedAttributes(ref, attributes, strict: true),
				let role = values[0] as? String, values[1] == nil || values[1] is String
			else { return nil }
			if DictationText.isSecure(role: role, subrole: values[1] as? String) {
				guard limitAX(ref, deadline: deadline), let frame = PointTarget.frame(of: ref) else { return nil }
				found.append(frame)
			} else if let children = values[2] {
				guard let refs = children as? [AXUIElement] else { return nil }
				pending.append(contentsOf: refs.reversed().map { ($0, depth + 1) })
			} else if depth == 0 || role == "AXWebArea" {
				return nil
			}
		}
		return found
	}

	/// Inspect on both sides of capture. Any change in the contributing windows invalidates the frame.
	/// When inspection is incomplete or the field layout changed, black out the whole matching window.
	static func plan(
		windows: [Window], afterWindows: [Window], before: Inspection, after: Inspection, captured: CGRect
	) -> Plan? {
		guard windows == afterWindows else { return nil }
		var plan = Plan()
		for window in windows {
			if let fields = before.fields[window.id], fields == after.fields[window.id] {
				let visible = fields.filter { $0.intersects(captured) }
				plan.rects += visible
				plan.fields += visible.count
			} else {
				let overlap = window.frame.intersection(captured)
				guard !overlap.isEmpty else { continue }
				plan.rects.append(overlap)
				let name = name(of: window)
				if !plan.apps.contains(name) { plan.apps.append(name) }
			}
		}
		return plan
	}
}
