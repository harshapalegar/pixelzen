import AppKit
import SwiftUI

/// Whether a view's window is on screen: shown, not see-through, and not entirely covered. Animated views pause while it
/// isn't. A panel that hides (the voice bar, the notch card, the desktop pet's bubbles) keeps its views alive, and
/// their timelines kept redrawing about 100 times a second behind the scenes: most of Zen's CPU while it sat idle.
extension View {
	func readsOnScreen(_ isOnScreen: Binding<Bool>) -> some View {
		background(OnScreenReader(isOnScreen: isOnScreen).frame(width: 0, height: 0))
	}
}

enum OnScreen {
	/// A window macOS shows can still be one nobody sees: the resting pill steps aside by going transparent (alpha 0)
	/// while the voice bar is over it, and to macOS it stays visible and uncovered. Its Zen and its working dots kept
	/// drawing behind the bar.
	static func isSeen(isVisible: Bool, alpha: CGFloat, isUncovered: Bool) -> Bool {
		isVisible && alpha > 0 && isUncovered
	}
}

private struct OnScreenReader: NSViewRepresentable {
	@Binding var isOnScreen: Bool

	func makeNSView(context: Context) -> Probe {
		let probe = Probe()
		probe.onChange = { isOnScreen = $0 }
		return probe
	}

	func updateNSView(_ probe: Probe, context: Context) { probe.onChange = { isOnScreen = $0 } }

	final class Probe: NSView {
		var onChange: ((Bool) -> Void)?
		private var observer: NSObjectProtocol?
		private var alphaObservation: NSKeyValueObservation?
		private var last: Bool?

		override func viewDidMoveToWindow() {
			super.viewDidMoveToWindow()
			if let observer { NotificationCenter.default.removeObserver(observer) }
			observer = nil
			alphaObservation = nil
			guard let window else { return report(false) }
			// Ordering a window in or out, and covering or uncovering it, all change its occlusion state.
			observer = NotificationCenter.default.addObserver(
				forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
			) { [weak self] _ in MainActor.assumeIsolated { self?.check() } }
			// Going transparent doesn't (see `OnScreen.isSeen`). Checked on the main thread, whichever one set it.
			alphaObservation = window.observe(\.alphaValue) { [weak self] _, _ in
				DispatchQueue.main.async { self?.check() }
			}
			check()
		}

		deinit {
			if let observer { NotificationCenter.default.removeObserver(observer) }
		}

		private func check() {
			report(
				window.map {
					OnScreen.isSeen(
						isVisible: $0.isVisible, alpha: $0.alphaValue, isUncovered: $0.occlusionState.contains(.visible)
					)
				} ?? false)
		}

		private func report(_ isOnScreen: Bool) {
			guard isOnScreen != last else { return }
			last = isOnScreen
			// Not during the view update that moved the probe into its window.
			DispatchQueue.main.async { [weak self] in self?.onChange?(isOnScreen) }
		}
	}
}
