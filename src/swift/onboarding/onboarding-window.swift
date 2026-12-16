import AppKit
import SwiftUI

/// The first-run setup window: small, dark and borderless-looking (traffic lights only). Closing it before the
/// end leaves setup unfinished; the menu offers to continue it.
@MainActor final class OnboardingWindowController: NSObject, NSWindowDelegate {
	let model: OnboardingModel
	private var window: NSWindow?

	init(model: OnboardingModel) {
		self.model = model
	}

	func show() {
		let isFirst = self.window == nil
		let window = self.window ?? makeWindow()
		self.window = window
		model.windowShown()
		if isFirst, !model.settings.config.hasCompletedOnboarding {
			WindowArrival.show(window: window)
		} else {
			AppPresence.show(window: window)
		}
	}

	func close() {
		window?.close()
	}

	/// After "You're all set": a beat to read it, then the window folds back up toward the notch.
	func foldAway(completion: @escaping () -> Void) {
		guard let window, window.isVisible else {
			completion()
			return
		}
		DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
			if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
				window.close()
				completion()
				return
			}
			let screen = window.screen ?? NSScreen.main
			let notch = screen.map { NotchGeometry.of(screen: $0).rect } ?? window.frame
			let target = NSRect(x: notch.midX - 60, y: notch.minY - 20, width: 120, height: 20)
			NSAnimationContext.runAnimationGroup({ context in
				context.duration = 0.45
				context.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.2, 1)
				window.animator().setFrame(target, display: true)
				window.animator().alphaValue = 0
			}) {
				window.close()
				window.alphaValue = 1
				window.setContentSize(OnboardingView.size)
				window.center()
				completion()
			}
		}
	}

	private func makeWindow() -> NSWindow {
		let window = NSWindow(
			contentRect: NSRect(origin: .zero, size: OnboardingView.size),
			styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
			backing: .buffered, defer: false)
		window.title = "Set up Zen"
		window.titlebarAppearsTransparent = true
		window.titleVisibility = .hidden
		window.isMovableByWindowBackground = true
		window.isReleasedWhenClosed = false
		window.backgroundColor = NSColor(ZenColor.window)
		window.appearance = NSAppearance(named: .darkAqua)
		window.delegate = self
		window.contentView = NSHostingView(rootView: OnboardingView(model: model, settings: model.settings))
		window.center()
		return window
	}

	func windowWillClose(_ notification: Notification) {
		model.windowClosed()  // never leave a watcher polling behind a closed window
		AppPresence.windowClosed()
	}
}

/// Board 12 · First launch: Zen flies up from the Dock into the notch, then the first window grows out of it. Plays
/// once per launch, for whichever window comes first (the key window on a new Mac, else setup). About 1.2 s; any
/// click skips it. Reduce Motion just shows the window.
@MainActor enum WindowArrival {
	private static var hasPlayed = false

	static func show(window: NSWindow) {
		guard !hasPlayed, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let screen = NSScreen.main
		else {
			AppPresence.show(window: window)
			return
		}
		hasPlayed = true
		play(window: window, screen: screen)
	}

	private static func play(window: NSWindow, screen: NSScreen) {
		let notch = NotchGeometry.of(screen: screen).rect
		let size: CGFloat = 64
		let zen = NSPanel(
			contentRect: NSRect(
				x: screen.frame.midX - size / 2, y: screen.visibleFrame.minY + 8, width: size, height: size),
			styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
		zen.level = .notch
		zen.isOpaque = false
		zen.backgroundColor = .clear
		zen.hasShadow = false
		zen.ignoresMouseEvents = true
		zen.contentView = NSHostingView(
			rootView: ZenMascotView(mood: .happy).frame(maxWidth: .infinity, maxHeight: .infinity))
		zen.orderFrontRegardless()
		let final = window.frame
		var isSkipped = false
		let skip = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
			isSkipped = true
			zen.orderOut(nil)
			return event
		}
		let finish = {
			zen.orderOut(nil)
			if let skip { NSEvent.removeMonitor(skip) }
			// The window pours out of the notch, the same way the island does.
			window.setFrame(
				NSRect(x: notch.midX - 90, y: screen.frame.maxY - 30, width: 180, height: 30), display: false)
			window.alphaValue = 0.3
			AppPresence.show(window: window)
			NSAnimationContext.runAnimationGroup { context in
				context.duration = 0.5
				context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 1.25, 0.4, 1)
				window.animator().setFrame(final, display: true)
				window.animator().alphaValue = 1
			}
		}
		// A hop up from the Dock, growing as it comes closer…
		let apex = NSRect(x: screen.frame.midX - 48, y: screen.frame.midY - 48, width: 96, height: 96)
		NSAnimationContext.runAnimationGroup(
			{ context in
				context.duration = 0.42
				context.timingFunction = CAMediaTimingFunction(controlPoints: 0.15, 0.9, 0.3, 1)
				zen.animator().setFrame(apex, display: true)
			},
			completionHandler: {
				guard !isSkipped else { return finish() }
				// …then a zip up into the notch, shrinking to fit.
				NSAnimationContext.runAnimationGroup(
					{ context in
						context.duration = 0.38
						context.timingFunction = CAMediaTimingFunction(controlPoints: 0.6, 0, 0.9, 0.6)
						zen.animator().setFrame(
							NSRect(x: notch.midX - 14, y: screen.frame.maxY - 22, width: 28, height: 28), display: true)
						zen.animator().alphaValue = 0.6
					}, completionHandler: finish)
			})
	}
}
