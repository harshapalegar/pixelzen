import AppKit
import SwiftUI

/// Debug aid: `Zen --render-settings <dir>` renders each Settings pane to a PNG and logs the width
/// it asks for, which must fit the window's content column.
enum SettingsPreview {
	@MainActor static func render(to directory: String) {
		try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
		renderWindow(to: directory)
	}

	/// The real Zen window, on Settings, at each pane.
	@MainActor private static func renderWindow(to directory: String) {
		UpdateChecker.shared.showPreview(
			release: Release(
				version: "1.2.0", build: 999, url: Constants.updateFeedURL, minimumSystemVersion: nil, notes: nil))
		render(model: SettingsModel(config: Config()), panes: Pane.allCases, suffix: "", to: directory)
		// The options that only appear once their switch is on ("Hey Zen", the pet).
		var on = Config()
		on.wake.isEnabled = true
		on.pet.enabled = true
		on.islandSize = .compact
		render(model: SettingsModel(config: on), panes: [.general], suffix: "-on", to: directory)
		// Dedicated single-key Wispr Flow dictation mode with custom vocabulary.
		var singleKey = Config()
		singleKey.dictation.dictationKey = .rightOption
		singleKey.dictation.customWords = ["PixelZen", "Parakeet", "Kokoro"]
		render(model: SettingsModel(config: singleKey), panes: [.dictation], suffix: "-single", to: directory)
	}

	/// Tall enough to show a whole pane: `ZEN_PREVIEW_HEIGHT` (740 by default, the window's own size).
	@MainActor private static func render(model: SettingsModel, panes: [Pane], suffix: String, to directory: String) {
		let height = Double(ProcessInfo.processInfo.environment["ZEN_PREVIEW_HEIGHT"] ?? "") ?? 740
		for pane in panes {
			UserDefaults.standard.set(pane.rawValue, forKey: "settingsPane")
			UserDefaults.standard.set(ZenSection.settings.rawValue, forKey: ZenSection.defaultsKey)
			let controller = NSHostingController(
				rootView: ZenWindowView(store: ThreadStore(), settings: model).environment(\.colorScheme, .dark))
			let window = NSWindow(contentViewController: controller)
			window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
			window.setContentSize(NSSize(width: 1080, height: height))
			window.titlebarAppearsTransparent = true
			window.appearance = NSAppearance(named: .darkAqua)
			RunLoop.current.run(until: Date().addingTimeInterval(0.5))
			let view = controller.view
			print("window on \(pane.rawValue): \(Int(window.frame.width)) × \(Int(window.frame.height))")
			guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
			view.cacheDisplay(in: view.bounds, to: rep)
			try? rep.representation(using: .png, properties: [:])?.write(
				to: URL(fileURLWithPath: directory).appendingPathComponent("window-\(pane.rawValue)\(suffix).png"))
		}
	}
}
