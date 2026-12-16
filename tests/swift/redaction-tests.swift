import AppKit
import Testing

@testable import PixelZen

/// Screenshots never show a password (docs/zen/SHOW-ME-PLAN.md §7).
@Suite struct RedactionTests {
	private func window(
		_ frame: CGRect, owner: String = "App", bundleID: String? = "com.example.app", id: CGWindowID = 1
	)
		-> Redaction.Window
	{
		Redaction.Window(frame: frame, owner: owner, bundleID: bundleID, pid: pid_t(id), id: id)
	}

	/// A white image of `size` pixels.
	private func white(_ size: CGSize) throws -> CGImage {
		let context = try #require(
			CGContext(
				data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
				space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
		context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
		context.fill(CGRect(origin: .zero, size: size))
		return try #require(context.makeImage())
	}

	/// The red channel of the pixel at (x, y), counted from the top-left.
	private func red(_ image: CGImage, x: Int, y: Int) throws -> UInt8 {
		let data = try #require(image.dataProvider?.data as Data?)
		return data[y * image.bytesPerRow + x * (image.bitsPerPixel / 8)]
	}

	// 7.1: a password field on a 2× capture of a second display lands on the right pixels.
	@Test func fieldOnSecondDisplayAtTwiceTheScale() throws {
		let captured = CGRect(x: 1440, y: 0, width: 1000, height: 600)
		let image = try white(CGSize(width: 2000, height: 1200))
		let field = CGRect(x: 1540, y: 100, width: 200, height: 30)
		let out = try #require(Redaction.apply([field], to: image, captured: captured))
		#expect(try red(out, x: 300, y: 230) == 0)  // inside: (100…300)×2, (100…130)×2
		#expect(try red(out, x: 205, y: 205) == 0)
		#expect(try red(out, x: 700, y: 230) == 255)  // right of it
		#expect(try red(out, x: 300, y: 300) == 255)  // below it
		#expect(
			Redaction.pixelRect(field, captured: captured, imageSize: CGSize(width: 2000, height: 1200))
				== CGRect(x: 199, y: 199, width: 402, height: 62))
	}

	// 7.2: a field half outside the capture: only the part in it is filled, and nothing outside the image is touched.
	@Test func fieldHalfOutsideTheCapture() {
		let captured = CGRect(x: 0, y: 0, width: 100, height: 100)
		let rect = Redaction.pixelRect(
			CGRect(x: 80, y: 10, width: 50, height: 10), captured: captured, imageSize: CGSize(width: 100, height: 100))
		#expect(rect == CGRect(x: 79, y: 9, width: 21, height: 12))
		#expect(
			Redaction.pixelRect(
				CGRect(x: 200, y: 10, width: 50, height: 10), captured: captured,
				imageSize: CGSize(width: 100, height: 100)) == nil)
	}

	@Test func theDockAndMenuBarAreLeftOutButPasswordPanelsCountAtAnyLevel() {
		let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
		let dock = window(screen, owner: "Dock", bundleID: "com.apple.dock", id: 3)
		let menuBar = window(screen, owner: "Window Server", bundleID: nil, id: 4)
		let vaultPanel = window(screen, owner: "1Password", bundleID: "com.1password.1password", id: 5)
		let bank = window(screen, owner: "Bank", bundleID: "com.example.bank", id: 6)
		let dockLevel = RingWindow.dockLevel
		#expect(!Redaction.mayHoldFields(layer: dockLevel, window: dock, neverLookAt: []))
		#expect(!Redaction.mayHoldFields(layer: 24, window: menuBar, neverLookAt: []))
		#expect(Redaction.mayHoldFields(layer: 101, window: vaultPanel, neverLookAt: []))
		#expect(Redaction.mayHoldFields(layer: 25, window: bank, neverLookAt: ["com.example.bank"]))
		#expect(Redaction.mayHoldFields(layer: 0, window: dock, neverLookAt: []))
		#expect(Redaction.mayHoldFields(layer: 3, window: bank, neverLookAt: []))
	}

	@Test func blockedWindowIsFullyMaskedEvenBehindAnotherWindow() throws {
		let front = window(CGRect(x: 0, y: 0, width: 500, height: 800))
		let vault = window(
			CGRect(x: 300, y: 100, width: 600, height: 400), owner: "1Password", bundleID: "com.1password.1password",
			id: 2)
		let windows = [front, vault]
		let inspection = try #require(
			Redaction.inspect(windows, neverLookAt: [], budget: 1, hasAccessibility: true) { window, _ in
				#expect(window.id == front.id)
				return []
			})
		let plan = Redaction.plan(
			windows: windows, afterWindows: windows, before: inspection, after: inspection,
			captured: CGRect(x: 0, y: 0, width: 1440, height: 900))
		#expect(plan?.apps == ["1Password"])
		#expect(plan?.rects == [vault.frame])
	}

	@Test func inspectsBackgroundWindowsAndKeepsTheirSecureFieldMasks() throws {
		let front = window(CGRect(x: 0, y: 0, width: 500, height: 800))
		let background = window(CGRect(x: 100, y: 100, width: 400, height: 400), id: 2)
		let field = CGRect(x: 150, y: 150, width: 100, height: 20)
		let windows = [front, background]
		var visited: [CGWindowID] = []
		let inspection = try #require(
			Redaction.inspect(windows, neverLookAt: [], budget: 1, hasAccessibility: true) { window, _ in
				visited.append(window.id)
				return window.id == background.id ? [field] : []
			})
		#expect(visited == [front.id, background.id])
		let plan = Redaction.plan(
			windows: windows, afterWindows: windows, before: inspection, after: inspection, captured: front.frame)
		#expect(plan?.rects == [field])
		#expect(plan?.fields == 1)
	}

	@Test func blockedFrontWindowRefusesBeforeReadingItsTitle() {
		let error = #expect(throws: ControlError.self) {
			try Redaction.captureLabel(bundleID: "me.proton.pass.electron", name: "Proton Pass") {
				Issue.record("A blocked window's title must never be read")
				return "Vault"
			}
		}
		#expect(error?.message == "PixelZen is set never to look at Proton Pass.")
	}

	@Test func incompleteAXMasksAnEntireIsolatedWindow() throws {
		let app = window(CGRect(x: 100, y: 100, width: 400, height: 600))
		let windows = [app]
		let inspection = try #require(
			Redaction.inspect(windows, neverLookAt: [], budget: 1, hasAccessibility: true) { _, _ in nil })
		let plan = Redaction.plan(
			windows: windows, afterWindows: windows, before: inspection, after: inspection, captured: app.frame)
		#expect(plan?.rects == [app.frame])
		#expect(plan?.apps == ["App"])
	}

	@Test func stageManagersStripIsNamedOnceAndItsOwnOverlaysAreLeftOut() throws {
		// With Stage Manager on, the strip shows other apps' real windows as thumbnails, under see-through overlays of
		// its own. The thumbnails can't be checked, so they're blacked out; the overlays hold nothing to hide.
		let overlay = window(
			CGRect(x: 16, y: 482, width: 103, height: 151), owner: "WindowManager", bundleID: "com.apple.WindowManager",
			id: 7)
		#expect(Redaction.isStageManagerChrome(overlay, neverLookAt: []))
		let vault = window(
			CGRect(x: 16, y: 356, width: 107, height: 100), owner: "Passwords", bundleID: "com.apple.Passwords", id: 8)
		#expect(!Redaction.isStageManagerChrome(vault, neverLookAt: []))
		let one = window(CGRect(x: 16, y: 482, width: 103, height: 151), owner: "Safari", id: 9)
		let two = window(CGRect(x: 16, y: 640, width: 103, height: 151), owner: "Safari", id: 10)
		let windows = [one, two, vault]
		let inspection = try #require(
			Redaction.inspect(windows, neverLookAt: [], budget: 1, hasAccessibility: true) { _, _ in nil })
		let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
		let plan = Redaction.plan(
			windows: windows, afterWindows: windows, before: inspection, after: inspection, captured: screen)
		#expect(plan?.rects.count == 3)
		#expect(plan?.apps == ["Safari", "Passwords"])
	}

	@Test func systemPasswordPromptsAreAlwaysBlocked() {
		let prompt = window(CGRect(x: 10, y: 10, width: 300, height: 200), owner: "SecurityAgent", bundleID: nil)
		#expect(Redaction.isBlocked(prompt, neverLookAt: []))
		#expect(NeverLookAt.contains(bundleID: "com.apple.SecurityAgent", added: []))
		#expect(NeverLookAt.contains(bundleID: nil, owner: "coreautha", added: []))
		#expect(!Redaction.isBlocked(window(.zero, owner: "Notes", bundleID: nil), neverLookAt: []))
	}

	// 7.6: the default list covers the nine password managers.
	@Test func defaultPasswordManagers() {
		let names = Set(Redaction.passwordManagers.values)
		for id in Redaction.passwordManagers.keys {
			#expect(NeverLookAt.contains(bundleID: id.uppercased(), added: []))
		}
		#expect(
			names
				== [
					"1Password", "Bitwarden", "Dashlane", "Keeper", "LastPass", "Enpass", "Proton Pass", "Passwords",
					"Keychain Access",
				])
	}

	@Test func missingAccessibilityAndExpiredBudgetRefuseCapture() {
		let app = window(CGRect(x: 0, y: 0, width: 400, height: 600))
		let denied = Redaction.inspect([app], neverLookAt: [], budget: 1, hasAccessibility: false) { _, _ in
			Issue.record("Accessibility should not be read without permission")
			return []
		}
		#expect(denied == nil)
		var time: TimeInterval = 0
		let overdue = Redaction.inspect(
			[app], neverLookAt: [], budget: 0.3, hasAccessibility: true, now: { time },
			fieldsInWindow: { _, _ in
				time = 0.4
				return []
			})
		#expect(overdue == nil)
	}

	@Test func rejectsChangedWindowSourceAndMasksChangedFieldLayout() {
		let frame = CGRect(x: 0, y: 0, width: 400, height: 600)
		let app = window(frame)
		let newWindow = window(frame, id: 2)
		let before = Redaction.Inspection(fields: [app.id: [CGRect(x: 50, y: 50, width: 100, height: 20)]])
		let after = Redaction.Inspection(fields: [app.id: []])
		#expect(
			Redaction.plan(windows: [app], afterWindows: [newWindow], before: before, after: after, captured: frame)
				== nil)
		#expect(
			Redaction.plan(windows: [app], afterWindows: [app], before: before, after: after, captured: frame)?.rects
				== [frame])
	}

	@Test func logLine() {
		#expect(
			Redaction.Plan(rects: [.zero, .zero, .zero], fields: 2, apps: ["1Password"]).logLine
				== "privacy: screenshot redacted 2 fields, 1 window (1Password)")
		#expect(Redaction.Plan().logLine == "privacy: screenshot redacted 0 fields, 0 windows")
	}
}
