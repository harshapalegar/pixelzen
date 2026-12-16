import AppKit

/// Zen's panels over other apps (the voice bar, the open island, the screen glow, the desktop Zen) are meant to be on
/// every Space, full-screen apps' too (`.canJoinAllSpaces` with `.fullScreenAuxiliary`). But macOS can leave one out
/// for good. Once it has been shown over another app's full screen while Zen was a regular app (its Settings or a
/// conversation window open), it was kept off every full-screen Space after that: ordered in, but out of sight, so Zen
/// answered with nothing on screen (live check, 4 Dec, 1.0.18: Chrome's full-screen YouTube). Setting its collection
/// behavior again, `.canJoinAllApplications` or `.moveToActiveSpace` don't bring it back; a new window does. The resting
/// island never goes out, so it never needs this.
enum OverlayPanel {
	/// Call straight after ordering `panel` in. If macOS kept it off the Space in front, `panel` becomes a new copy
	/// (made by `make` from the old one's frame and style, with its settings, state and content moved over), ordered in
	/// where the old one should have been.
	static func keepOnActiveSpace<P: NSPanel>(
		_ panel: inout P, name: String, make: (_ frame: NSRect, _ style: NSWindow.StyleMask) -> P
	) {
		guard panel.isVisible, !panel.isOnActiveSpace else { return }
		let old = panel
		let fresh = make(old.frame, old.styleMask)
		fresh.isFloatingPanel = old.isFloatingPanel  // first: it sets the level too (the bar came back at .floating)
		fresh.level = old.level
		fresh.collectionBehavior = old.collectionBehavior
		fresh.isOpaque = old.isOpaque
		fresh.backgroundColor = old.backgroundColor
		fresh.hasShadow = old.hasShadow
		fresh.hidesOnDeactivate = old.hidesOnDeactivate
		fresh.becomesKeyOnlyIfNeeded = old.becomesKeyOnlyIfNeeded
		fresh.ignoresMouseEvents = old.ignoresMouseEvents
		fresh.sharingType = old.sharingType
		fresh.alphaValue = old.alphaValue
		fresh.isReleasedWhenClosed = old.isReleasedWhenClosed
		fresh.setAccessibilityLabel(old.accessibilityLabel())
		if let old = old as? NotchPanel, let fresh = fresh as? NotchPanel { fresh.allowsKey = old.allowsKey }
		let wasKey = old.isKeyWindow
		let delegate = old.delegate
		old.delegate = nil
		let content = old.contentView
		old.orderOut(nil)
		old.contentView = nil
		fresh.contentView = content
		fresh.setFrame(old.frame, display: false)
		fresh.delegate = delegate
		if wasKey { fresh.makeKeyAndOrderFront(nil) } else { fresh.orderFrontRegardless() }
		panel = fresh
		Log.info(
			message: "\(name): macOS kept its window off the Space in front (a full-screen app); "
				+ (fresh.isOnActiveSpace ? "a new one shows there" : "a new one isn't there either"))
	}
}
