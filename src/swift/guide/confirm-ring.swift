import AppKit

/// Steady amber pixel outline marking the target control or click point while a confirm card waits (LIVE-SCREEN-PLAN H2).
/// Reuses `ScreenCanvas` on `CanvasLayer.ring` (`sharingType = .none`, click-through, never key, zero timers when idle).
/// Dismisses on Allow, Skip, Esc, a spoken yes/no, card end, or when the front app changes.
@MainActor final class ConfirmRing {
	static let drawingID = "confirm-target"

	var surface: CanvasDrawingSurface?
	/// Injectable display frames (global top-left points), for tests.
	var displays: () -> [CGRect] = { ScreenCanvas.currentDisplays().map(\.frame) }
	private let notificationCenter: NotificationCenter
	private let ownPID: pid_t

	private(set) var pendingCardID: String?
	private(set) var shownFrame: CGRect?
	private var appObserver: NSObjectProtocol?

	var isShowing: Bool { shownFrame != nil }

	init(
		surface: CanvasDrawingSurface? = nil,
		displays: (() -> [CGRect])? = nil,
		notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
		ownPID: pid_t = ProcessInfo.processInfo.processIdentifier
	) {
		self.surface = surface
		if let displays { self.displays = displays }
		self.notificationCenter = notificationCenter
		self.ownPID = ownPID
	}

	deinit {
		if let appObserver { notificationCenter.removeObserver(appObserver) }
	}

	/// Starts tracking a confirm card while its target frame resolves asynchronously.
	func begin(cardID: String) {
		dismiss()
		pendingCardID = cardID
	}

	/// Shows the amber pixel outline if `cardID` is still the active card and `frame` is valid and on screen.
	func present(cardID: String, frame: CGRect?) {
		guard pendingCardID == cardID else { return }
		guard let frame, let drawing = Self.drawing(for: frame, in: displays()) else {
			Log.info(message: "confirm ring: no target on screen for \(cardID)")
			dismiss()
			return
		}
		Log.info(
			message:
				"confirm ring: outlined \(Int(frame.width))×\(Int(frame.height)) at \(Int(frame.minX)),\(Int(frame.minY))"
		)
		shownFrame = frame
		surface?.put(drawing, id: Self.drawingID, layer: .ring)
		startObservingAppSwitch()
	}

	/// Clears the outline and stops observing app switches (Allow, Skip, Esc, spoken answer, app change, or restart).
	func dismiss() {
		pendingCardID = nil
		stopObservingAppSwitch()
		guard shownFrame != nil else { return }
		Log.info(message: "confirm ring: off")
		shownFrame = nil
		surface?.remove(id: Self.drawingID, fade: 0)
	}

	/// Pure amber pixel-stepped box drawing around `frame` inside `displays`, or nil when zero/invalid/off-screen.
	static func drawing(for frame: CGRect, in displays: [CGRect]) -> CanvasDrawing? {
		guard !frame.isNull, !frame.isEmpty, frame.width > 0, frame.height > 0,
			frame.minX.isFinite, frame.minY.isFinite, frame.width.isFinite, frame.height.isFinite
		else { return nil }
		let isOnScreen = displays.contains { display in
			let overlap = display.intersection(frame)
			return !overlap.isNull && !overlap.isEmpty
		}
		guard isOnScreen, let index = CanvasGeometry.display(for: frame, among: displays) else { return nil }
		let display = displays[index]
		let raw = RingLayout.ringRect(for: frame)
		let inset = display.insetBy(dx: 2, dy: 2)
		let clamped = clamp(raw, inside: inset.width > 4 && inset.height > 4 ? inset : display)
		guard clamped.width >= 4, clamped.height >= 4 else { return nil }
		let points = pixelBoxPoints(for: clamped)
		let stroke = CanvasStroke(
			points: points,
			closed: true,
			width: 3,
			fill: .line,
			colour: .sun,
			style: .pixel,
			drawSeconds: 0)
		return CanvasDrawing(strokes: [stroke], accessibilityLabel: "Confirm target")
	}

	private static func clamp(_ rect: CGRect, inside bounds: CGRect) -> CGRect {
		let minX = max(bounds.minX, rect.minX)
		let minY = max(bounds.minY, rect.minY)
		let maxX = min(bounds.maxX, rect.maxX)
		let maxY = min(bounds.maxY, rect.maxY)
		return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
	}

	/// Snaps `rect` to a 2 pt pixel grid with stepped corners matching Zen's pixel outline aesthetic.
	private static func pixelBoxPoints(for rect: CGRect) -> [CGPoint] {
		let snapped = CGRect(
			x: (rect.minX / 2).rounded() * 2,
			y: (rect.minY / 2).rounded() * 2,
			width: max(4, (rect.width / 2).rounded() * 2),
			height: max(4, (rect.height / 2).rounded() * 2))
		let step = min(4, max(0, floor(min(snapped.width, snapped.height) / 6 / 2) * 2))
		if step >= 4 {
			return [
				CGPoint(x: snapped.minX + 4, y: snapped.minY),
				CGPoint(x: snapped.maxX - 4, y: snapped.minY),
				CGPoint(x: snapped.maxX - 4, y: snapped.minY + 2),
				CGPoint(x: snapped.maxX - 2, y: snapped.minY + 2),
				CGPoint(x: snapped.maxX - 2, y: snapped.minY + 4),
				CGPoint(x: snapped.maxX, y: snapped.minY + 4),
				CGPoint(x: snapped.maxX, y: snapped.maxY - 4),
				CGPoint(x: snapped.maxX - 2, y: snapped.maxY - 4),
				CGPoint(x: snapped.maxX - 2, y: snapped.maxY - 2),
				CGPoint(x: snapped.maxX - 4, y: snapped.maxY - 2),
				CGPoint(x: snapped.maxX - 4, y: snapped.maxY),
				CGPoint(x: snapped.minX + 4, y: snapped.maxY),
				CGPoint(x: snapped.minX + 4, y: snapped.maxY - 2),
				CGPoint(x: snapped.minX + 2, y: snapped.maxY - 2),
				CGPoint(x: snapped.minX + 2, y: snapped.maxY - 4),
				CGPoint(x: snapped.minX, y: snapped.maxY - 4),
				CGPoint(x: snapped.minX, y: snapped.minY + 4),
				CGPoint(x: snapped.minX + 2, y: snapped.minY + 4),
				CGPoint(x: snapped.minX + 2, y: snapped.minY + 2),
				CGPoint(x: snapped.minX + 4, y: snapped.minY + 2),
			]
		}
		if step >= 2 {
			return [
				CGPoint(x: snapped.minX + 2, y: snapped.minY),
				CGPoint(x: snapped.maxX - 2, y: snapped.minY),
				CGPoint(x: snapped.maxX - 2, y: snapped.minY + 2),
				CGPoint(x: snapped.maxX, y: snapped.minY + 2),
				CGPoint(x: snapped.maxX, y: snapped.maxY - 2),
				CGPoint(x: snapped.maxX - 2, y: snapped.maxY - 2),
				CGPoint(x: snapped.maxX - 2, y: snapped.maxY),
				CGPoint(x: snapped.minX + 2, y: snapped.maxY),
				CGPoint(x: snapped.minX + 2, y: snapped.maxY - 2),
				CGPoint(x: snapped.minX, y: snapped.maxY - 2),
				CGPoint(x: snapped.minX, y: snapped.minY + 2),
				CGPoint(x: snapped.minX + 2, y: snapped.minY + 2),
			]
		}
		return [
			CGPoint(x: snapped.minX, y: snapped.minY),
			CGPoint(x: snapped.maxX, y: snapped.minY),
			CGPoint(x: snapped.maxX, y: snapped.maxY),
			CGPoint(x: snapped.minX, y: snapped.maxY),
		]
	}

	private func startObservingAppSwitch() {
		guard appObserver == nil else { return }
		appObserver = notificationCenter.addObserver(
			forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
		) { [weak self] note in
			let activated = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
			MainActor.assumeIsolated { self?.handleAppActivated(activated) }
		}
	}

	private func stopObservingAppSwitch() {
		guard let appObserver else { return }
		notificationCenter.removeObserver(appObserver)
		self.appObserver = nil
	}

	private func handleAppActivated(_ app: NSRunningApplication?) {
		guard isShowing else { return }
		if let app, app.processIdentifier == ownPID { return }
		dismiss()
	}
}
