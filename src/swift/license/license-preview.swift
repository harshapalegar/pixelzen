import AppKit
import CryptoKit
import SwiftUI

/// Debug aid: `PixelZen --render-license <dir>` renders the sign-in window in each state to PNGs.
enum LicensePreview {
	private static let signer = Curve25519.Signing.PrivateKey()
	private static let device = LicenseDevice.hash(uuid: "PREVIEW")

	/// A license token signed with the preview key, as the server would issue it.
	private static func token(plan: String, exp: TimeInterval) -> String {
		let now = Date().timeIntervalSince1970
		let payload: [String: Any] = [
			"v": 1, "lic": "lic", "plan": plan, "email": "ada@example.com", "dev": device, "upd": 4_102_444_800,
			"iat": now, "exp": exp,
		]
		let b64 = { (d: Data) in
			d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
				.replacingOccurrences(of: "=", with: "")
		}
		let body = b64((try? JSONSerialization.data(withJSONObject: payload)) ?? Data())
		let sig = b64((try? signer.signature(for: Data(body.utf8))) ?? Data())
		return "\(body).\(sig)"
	}

	@MainActor static func render(to directory: String) {
		try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
		let states: [(String, (LicenseWindowModel) -> Void)] = [
			("welcome", { _ in }),
			(
				"sign-in-to-keep",
				{
					_ = $0.manager.adopt(
						key: "PZ-ABCDE-FGHJK-MNPQR-STVWX",
						token: token(plan: "solo", exp: Date().timeIntervalSince1970 + 60 * 86400))
				}
			),
			(
				"not-set-up",
				{
					$0.manager.accountEmail = "ada@example.com"
					$0.manager.store.save("session", "preview")
					$0.error = LicenseWindowModel.notSetUpMessage
				}
			),
			("signin-waiting", { $0.previewBrowserStep(signInStarted: Date().addingTimeInterval(-139)) }),
			("signin-almost-expired", { $0.previewBrowserStep(signInStarted: Date().addingTimeInterval(-555)) }),
			("signin-finishing", { $0.previewBrowserStep(finishing: true) }),
			(
				"signin-expired",
				{ $0.error = LicenseWindowModel.signInExpiredMessage }
			),
			(
				"full",
				{
					$0.error = "PixelZen is already active on another Mac. Move it to this one?"
					$0.otherMacs = [
						LicensedMac(
							id: "a", name: "Ada's MacBook Air", lastSeenAt: Date().timeIntervalSince1970 - 9 * 86400)
					]
				}
			),
			("done", { $0.justActivated = true }),
		]
		renderAccountPanes(to: directory)
		for (name, apply) in states {
			let manager = LicenseManager(
				publicKey: signer.publicKey, device: device, store: .memory(), migratesFromKeychain: false)
			let model = LicenseWindowModel(manager: manager)
			apply(model)
			let view = NSHostingView(rootView: LicenseView(model: model).environment(\.colorScheme, .dark))
			let window = NSWindow(
				contentRect: NSRect(x: 0, y: 0, width: 460, height: 560), styleMask: [.titled, .fullSizeContentView],
				backing: .buffered, defer: false)
			window.titlebarAppearsTransparent = true
			window.contentView = view
			window.setContentSize(view.fittingSize)
			window.orderFront(nil)
			RunLoop.current.run(until: Date().addingTimeInterval(1.6))
			guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
			view.cacheDisplay(in: view.bounds, to: rep)
			try? rep.representation(using: .png, properties: [:])?.write(
				to: URL(fileURLWithPath: directory).appendingPathComponent("license-\(name).png"))
			window.close()
		}
	}

	/// Settings → Account → License in each state: license-pane-<state>.png.
	@MainActor private static func renderAccountPanes(to directory: String) {
		let now = Date().timeIntervalSince1970
		let states: [(String, (LicenseStore) -> Void)] = [
			("free", { $0.save("token", token(plan: "free", exp: now + 60 * 86400)) }),
			("signed-out", { _ in }),
			("before-accounts", { $0.save("token", token(plan: "solo", exp: now + 60 * 86400)) }),
		]
		for (name, apply) in states {
			let store = LicenseStore.memory()
			store.save("key", "PZ-ABCDE-FGHJK-MNPQR-STVWX")
			if name == "free" {
				store.save("session", "preview")
				store.save("accountEmail", "ada@example.com")
			}
			apply(store)
			let manager = LicenseManager(
				publicKey: signer.publicKey, device: device, store: store, migratesFromKeychain: false)
			let pane = LicensePane(model: SettingsModel(config: Config()), license: manager)
				.padding(24).frame(width: 560).background(ZenColor.window).environment(\.colorScheme, .dark)
			let view = NSHostingView(rootView: pane)
			let window = NSWindow(
				contentRect: NSRect(x: 0, y: 0, width: 560, height: 600), styleMask: [.titled, .fullSizeContentView],
				backing: .buffered, defer: false)
			window.contentView = view
			window.setContentSize(view.fittingSize)
			window.orderFront(nil)
			RunLoop.current.run(until: Date().addingTimeInterval(0.6))
			guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
			view.cacheDisplay(in: view.bounds, to: rep)
			try? rep.representation(using: .png, properties: [:])?.write(
				to: URL(fileURLWithPath: directory).appendingPathComponent("license-pane-\(name).png"))
			window.close()
		}
	}
}
