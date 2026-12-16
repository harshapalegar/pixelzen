import AppKit
import SwiftUI

/// Debug aid: `PixelZen --render-onboarding <dir>` renders each setup step (in key states) to PNGs.
enum OnboardingPreview {
	@MainActor static func render(to directory: String) {
		let ready: [EngineID: EngineCheck] = [
			.claude: .ready(version: "2.4.1", plan: "Max"), .chatgpt: .missing,
		]
		let states:
			[(name: String, step: OnboardingStep, engines: [EngineID: EngineCheck], fn: FnKeyUsage, down: Bool)] =
				[
					("1-welcome", .welcome, ready, .doNothing, false),
					("2-engine", .engine, ready, .doNothing, false),
					(
						"2b-engine-signing-in", .engine,
						[.claude: .ready(version: "2.4.1", plan: "Max"), .chatgpt: .signingIn], .doNothing, false
					),
					("3-permissions", .permissions, ready, .doNothing, false),
					("4-fn-key", .fnKey, ready, .showEmoji, false),
					("5-voice", .voice, ready, .doNothing, false),
					("6-first-task", .firstTask, ready, .doNothing, false),
					("6b-first-task-held", .firstTask, ready, .doNothing, true),
					("7-all-set", .firstTask, ready, .doNothing, false),
				]
		try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
		for state in states {
			let settings = SettingsModel(config: Config())
			let model = OnboardingModel(settings: settings)
			model.isAgreeingToTerms = true
			model.setPreviewState(
				step: state.step, engines: state.engines, fnUsage: state.fn, isTalkKeyDown: state.down,
				isAllSet: state.name == "7-all-set")
			let host = NSHostingView(rootView: OnboardingView(model: model, settings: settings))
			host.appearance = NSAppearance(named: .darkAqua)
			host.frame = NSRect(origin: .zero, size: OnboardingView.size)
			let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
			window.appearance = NSAppearance(named: .darkAqua)
			window.contentView = host
			host.layoutSubtreeIfNeeded()
			// The welcome screen types and rises in: let it settle.
			RunLoop.current.run(until: Date().addingTimeInterval(state.step == .welcome ? 2.4 : 0.4))
			guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
			host.cacheDisplay(in: host.bounds, to: rep)
			let url = URL(fileURLWithPath: directory).appendingPathComponent("\(state.name).png")
			try? rep.representation(using: .png, properties: [:])?.write(to: url)
		}
		// The welcome stage at each beat of its loop.
		for (name, time) in [("resting", 0.5), ("listening", 3.4), ("working", 5.2), ("done", 6.6)] {
			let host = NSHostingView(
				rootView: ZenStage(talkKey: "⌥", frozenAt: time).frame(width: 416).background(ZenColor.window))
			host.appearance = NSAppearance(named: .darkAqua)
			host.frame = NSRect(x: 0, y: 0, width: 416, height: 236)
			let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
			window.contentView = host
			host.layoutSubtreeIfNeeded()
			RunLoop.current.run(until: Date().addingTimeInterval(0.3))
			guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { continue }
			host.cacheDisplay(in: host.bounds, to: rep)
			let url = URL(fileURLWithPath: directory).appendingPathComponent("0-stage-\(name).png")
			try? rep.representation(using: .png, properties: [:])?.write(to: url)
		}
		// The key window, as a new Mac first sees it.
		let license = LicenseWindowModel(manager: LicenseManager(store: .memory()))
		let host = NSHostingView(rootView: LicenseView(model: license))
		host.appearance = NSAppearance(named: .darkAqua)
		host.frame = NSRect(x: 0, y: 0, width: 460, height: 520)
		let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
		window.contentView = host
		host.layoutSubtreeIfNeeded()
		RunLoop.current.run(until: Date().addingTimeInterval(2.4))
		if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
			host.cacheDisplay(in: host.bounds, to: rep)
			try? rep.representation(using: .png, properties: [:])?.write(
				to: URL(fileURLWithPath: directory).appendingPathComponent("8-license.png"))
		}
		print("rendered \(states.count) setup steps to \(directory)")
	}
}
