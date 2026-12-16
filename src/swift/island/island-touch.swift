import AppKit

/// A finger on Zen's resting pill (FOUNDATION-PLAN §12). On a screen that takes touch, macOS turns a tap or a drag into
/// clicks for the window under the finger, but the resting pill's panel lets everything through until the pointer is
/// over it, and a finger doesn't move the pointer first. So while the pill shows something on such a screen, this
/// transparent panel sits exactly over it: a tap or a touch-and-hold opens Zen, a pull down lets Zen out onto the
/// desktop, a secondary click opens the menu. It works the same with the pointer, which is how it's tested without a
/// touch screen (dev hook `cameraIsland` with touch on).
@MainActor final class IslandTouchTarget {
	var onOpen: () -> Void = {}
	var onDragOut: (CGPoint) -> Void = { _ in }
	var onMenu: () -> Void = {}

	private let panel: NotchPanel
	private let view = TouchView()

	init() {
		panel = NotchPanel(
			contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.nonactivatingPanel, .borderless],
			backing: .buffered, defer: true)
		panel.isFloatingPanel = true
		panel.level = NSWindow.Level(rawValue: NSWindow.Level.notch.rawValue + 1)
		panel.backgroundColor = .clear
		panel.isOpaque = false
		panel.hasShadow = false
		panel.ignoresMouseEvents = false
		panel.hidesOnDeactivate = false
		panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
		panel.contentView = view
		view.onOpen = { [weak self] in MainActor.assumeIsolated { self?.onOpen() } }
		view.onDragOut = { [weak self] point in MainActor.assumeIsolated { self?.onDragOut(point) } }
		view.onMenu = { [weak self] in MainActor.assumeIsolated { self?.onMenu() } }
	}

	/// Where the target is on screen while it's up.
	var frame: CGRect? { panel.isVisible ? panel.frame : nil }

	/// Over `rect` (screen coordinates), or away with nil. Only touches the window when something changed.
	func show(over rect: CGRect?) {
		guard let rect else {
			if panel.isVisible {
				panel.orderOut(nil)
				Log.info(message: "island: touch target away")
			}
			return
		}
		if panel.frame != rect { panel.setFrame(rect, display: false) }
		if !panel.isVisible {
			panel.orderFrontRegardless()
			Log.info(message: "island: touch target over the pill")
		}
	}
}

/// The target's view: gesture recognizers, which get a finger's touches directly (`allowedTouchTypes` is `.direct` by
/// default since macOS 27, empty before) and the pointer's clicks too.
private final class TouchView: NSView {
	var onOpen: () -> Void = {}
	var onDragOut: (CGPoint) -> Void = { _ in }
	var onMenu: () -> Void = {}
	/// A pull fires once.
	private var hasDraggedOut = false

	/// A pull down this far lets Zen out, as on the resting pill.
	static let dragOutDistance: CGFloat = 34
	/// A touch-and-hold opens Zen after this long.
	static let holdDuration: TimeInterval = 0.5

	init() {
		super.init(frame: .zero)
		let tap = NSClickGestureRecognizer(target: self, action: #selector(tapped(_:)))
		let hold = NSPressGestureRecognizer(target: self, action: #selector(held(_:)))
		hold.minimumPressDuration = Self.holdDuration
		let pull = NSPanGestureRecognizer(target: self, action: #selector(pulled(_:)))
		for recognizer in [tap, hold, pull] as [NSGestureRecognizer] {
			recognizer.allowedTouchTypes = [.direct]
			addGestureRecognizer(recognizer)
		}
	}

	required init?(coder: NSCoder) { nil }

	override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

	override func rightMouseUp(with event: NSEvent) { onMenu() }

	@objc private func tapped(_ recognizer: NSClickGestureRecognizer) {
		guard recognizer.state == .ended else { return }
		Log.info(message: "island: opened by a tap on the pill")
		onOpen()
	}

	@objc private func held(_ recognizer: NSPressGestureRecognizer) {
		guard recognizer.state == .began else { return }
		Log.info(message: "island: opened by a touch-and-hold on the pill")
		onOpen()
	}

	@objc private func pulled(_ recognizer: NSPanGestureRecognizer) {
		switch recognizer.state {
		case .began: hasDraggedOut = false
		case .changed:
			// AppKit's y points up: a pull down is a negative translation.
			guard !hasDraggedOut, recognizer.translation(in: self).y < -Self.dragOutDistance, let window else { return }
			hasDraggedOut = true
			let point = window.convertPoint(toScreen: convert(recognizer.location(in: self), to: nil))
			Log.info(message: "island: pulled down off the pill")
			onDragOut(point)
		default: hasDraggedOut = false
		}
	}
}

/// Dev hook `cameraIsland`: a stand-in for the capsule macOS draws around the camera island, in a window above Zen's as
/// Apple's is. It takes the clicks on it, as Apple's island does (they'd open Apple's island, not Zen).
@MainActor final class AppleIslandStandIn {
	static let shared = AppleIslandStandIn()
	private var panel: NotchPanel?
	/// Called when the stand-in takes a click (the click self-test's "camera island keeps Apple's click").
	var onClick: () -> Void = {}

	/// Where the stand-in is on screen while it's up.
	var frame: CGRect? { panel?.isVisible == true ? panel?.frame : nil }

	/// Over the camera island's capsule, or away with nil.
	func place(pill: CGRect?) {
		guard let pill else {
			panel?.orderOut(nil)
			return
		}
		let panel = self.panel ?? Self.makePanel()
		self.panel = panel
		panel.setFrame(pill, display: true)
		panel.orderFrontRegardless()
	}

	private static func makePanel() -> NotchPanel {
		let panel = NotchPanel(
			contentRect: NSRect(x: 0, y: 0, width: 58, height: 31), styleMask: [.nonactivatingPanel, .borderless],
			backing: .buffered, defer: true)
		panel.isFloatingPanel = true
		// Above Zen's pill and touch target, as Apple's island window is.
		panel.level = NSWindow.Level(rawValue: NSWindow.Level.notch.rawValue + 2)
		panel.backgroundColor = .clear
		panel.isOpaque = false
		panel.hasShadow = false
		panel.ignoresMouseEvents = false
		panel.hidesOnDeactivate = false
		panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
		panel.contentView = StandInView(frame: .zero)
		return panel
	}
}

private final class StandInView: NSView {
	override init(frame: NSRect) {
		super.init(frame: frame)
		wantsLayer = true
		layer?.backgroundColor = NSColor.black.cgColor
		layer?.cornerCurve = .continuous
		autoresizingMask = [.width, .height]
	}

	required init?(coder: NSCoder) { nil }

	override func layout() {
		super.layout()
		layer?.cornerRadius = bounds.height / 2
	}

	override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

	/// Kept here, so the release comes here too: Apple's island takes the whole click.
	override func mouseDown(with event: NSEvent) {}

	override func mouseUp(with event: NSEvent) {
		Log.info(message: "dev cameraIsland: the stand-in for Apple's island took a click")
		AppleIslandStandIn.shared.onClick()
	}
}
