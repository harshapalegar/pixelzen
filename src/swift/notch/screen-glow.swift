import AppKit
import QuartzCore

/// When the glow shows: it comes up with Zen's first action on a screen, stays through a burst of actions, and fades
/// a moment after the last one (or at once on Stop). Pure, so it's tested.
struct GlowSchedule: Equatable {
	/// How long after the last action the glow fades: actions come in bursts with thinking between them.
	static let graceSeconds: TimeInterval = 1.5
	/// While Zen thinks between steps, a few seconds pass with no action; the glow stays up through those.
	static let thinkingSeconds: TimeInterval = 6
	/// Faint standby rim after the user takes the mouse back: always fades after 1.5 s.
	static let yieldedSeconds: TimeInterval = 1.5

	private(set) var lastActionAt: Date?
	private(set) var intensity: ScreenGlow.Intensity = .acting

	mutating func acted(at date: Date, intensity: ScreenGlow.Intensity = .acting) {
		lastActionAt = date
		self.intensity = intensity
	}

	mutating func yielded(at date: Date) {
		lastActionAt = date
		intensity = .yielded
	}

	mutating func stop() { lastActionAt = nil }

	/// Whether it shows at `date`. `isWorking`: Zen's request is still running, so a pause is thinking, not the end.
	func isShown(at date: Date, isWorking: Bool) -> Bool {
		guard let lastActionAt else { return false }
		let quiet = date.timeIntervalSince(lastActionAt)
		if intensity == .yielded { return quiet < Self.yieldedSeconds }
		return quiet < (isWorking ? Self.thinkingSeconds : Self.graceSeconds)
	}
}

/// A soft glow around the edges of the screen while Zen operates it, in Zen's own colours, slowly turning: "Zen has the
/// mouse". It never gets in the way: clicks pass through it, and it's kept out of every screenshot, Zen's own and any
/// other app's, so the AI never sees it (docs/zen/SPEED-PLAN.md R9). Main thread only.
final class ScreenGlow {
	/// Visual strength of the edge glow (LIVE-SCREEN-PLAN N2): looking vs actively driving vs yielded to the user.
	enum Intensity: Equatable, Sendable {
		/// Reading the screen (screenshots, listing controls): soft border.
		case looking
		/// Moving the pointer, clicking, pressing, or typing: full conic sweep.
		case acting
		/// User took the mouse back: faint standby rim that auto-fades after 1.5 s.
		case yielded

		var alpha: CGFloat {
			switch self {
			case .looking: 0.45
			case .acting: 1.0
			case .yielded: 0.22
			}
		}
	}

	/// Maps a `ControlAction` to `.looking` (read-only screen inspection) or `.acting` (pointer/keyboard/app actions).
	static func intensity(for action: ControlAction) -> Intensity {
		if action.name == .batch {
			let hasAct = action.actions?.contains { intensity(for: $0) == .acting } ?? false
			return hasAct ? .acting : .looking
		}
		return action.name.isAct || action.name.sendsEvents ? .acting : .looking
	}

	private var panels: [String: GlowPanel] = [:]
	private var schedule = GlowSchedule()
	private var checkTimer: Timer?
	/// Whether Zen's request is still running (the glow then stays up while it thinks between steps).
	var isWorking: () -> Bool = { false }
	/// Current intensity while glowing, or nil when idle.
	var currentIntensity: Intensity? { schedule.lastActionAt == nil ? nil : schedule.intensity }

	/// Zen is looking at or acting on the display with this name (`NSScreen.localizedName`), or on the front one when nil.
	func acted(onDisplay name: String?, intensity: Intensity = .acting) {
		schedule.acted(at: Date(), intensity: intensity)
		let screen =
			NSScreen.screens.first { $0.localizedName == name } ?? NSScreen.screens.first {
				$0.frame.contains(NSEvent.mouseLocation)
			}
			?? NSScreen.main
		guard let screen else { return }
		// One screen at a time: the one Zen works on.
		for (key, panel) in panels where key != screen.localizedName { panel.fade(isIn: false) }
		let panel = panels[screen.localizedName] ?? GlowPanel(screen: screen)
		panels[screen.localizedName] = panel
		panel.place(on: screen)
		panel.fade(isIn: true, alpha: intensity.alpha)
		armCheck()
	}

	/// The user took the mouse back: dim any active glow to a faint standby rim that auto-fades in 1.5 s.
	func yielded() {
		let active = panels.values.filter(\.isShown)
		guard !active.isEmpty else {
			stop()
			return
		}
		schedule.yielded(at: Date())
		for panel in active { panel.fade(isIn: true, alpha: Intensity.yielded.alpha) }
		armCheck()
	}

	/// Stop was pressed: gone at once.
	func stop() {
		schedule.stop()
		checkTimer?.invalidate()
		checkTimer = nil
		for panel in panels.values { panel.fade(isIn: false) }
	}

	private func armCheck() {
		guard checkTimer == nil else { return }
		checkTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
			guard let self else { return }
			guard !self.schedule.isShown(at: Date(), isWorking: self.isWorking()) else { return }
			self.stop()
		}
	}
}

/// One display's glow: a borderless, click-through panel over the whole screen, above apps (full-screen ones too) and
/// below Zen's own notch.
private final class GlowPanel {
	private var panel: NSPanel
	private let content = GlowView()

	init(screen: NSScreen) {
		panel = NSPanel(
			contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
		panel.isOpaque = false
		panel.backgroundColor = .clear
		panel.hasShadow = false
		panel.ignoresMouseEvents = true
		panel.isReleasedWhenClosed = false
		// Under the island (`.notch` is main menu + 3), over everything else, menu bar included.
		panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
		panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
		// Kept out of screenshots and screen recordings: the AI must never see it, nor anyone you share your screen with.
		panel.sharingType = .none
		panel.alphaValue = 0
		panel.contentView = content
	}

	func place(on screen: NSScreen) {
		guard panel.frame != screen.frame else { return }
		panel.setFrame(screen.frame, display: false)
		content.frame = NSRect(origin: .zero, size: screen.frame.size)
		content.layout()
	}

	private var targetAlpha: CGFloat = 0
	var isShown: Bool { targetAlpha > 0 }

	func fade(isIn shown: Bool, alpha: CGFloat = 1) {
		let target: CGFloat = shown ? max(0, min(1, alpha)) : 0
		guard target != targetAlpha else { return }
		let wasShown = targetAlpha > 0
		targetAlpha = target
		if target > 0, !wasShown {
			content.start()
			panel.orderFrontRegardless()
			OverlayPanel.keepOnActiveSpace(&panel, name: "glow") {
				NSPanel(contentRect: $0, styleMask: $1, backing: .buffered, defer: false)
			}
		}
		NSAnimationContext.runAnimationGroup { context in
			context.duration = target > 0 ? 0.3 : 0.5
			context.timingFunction = CAMediaTimingFunction(name: target > 0 ? .easeOut : .easeIn)
			panel.animator().alphaValue = target
		} completionHandler: { [weak self] in
			guard let self, self.targetAlpha == 0 else { return }
			self.panel.orderOut(nil)
			self.content.pause()
		}
	}
}

/// The glow itself, all Core Animation: a conic gradient in Zen's colours turns slowly (a GPU-composited rotation,
/// nothing redrawn per frame), seen through a soft band along the edges and a thin sharp line inside it.
private final class GlowView: NSView {
	/// Zen's live gradient, round the colour wheel and back to the start so the turn has no seam.
	private static let colors: [CGColor] = [0x5CCCF9, 0xA99BF0, 0xC99CEB, 0xFF7FC4, 0xA99BF0, 0x5CCCF9].map(color)

	private static func color(hex: Int) -> CGColor {
		let red = CGFloat((hex >> 16) & 0xFF) / 255
		let green = CGFloat((hex >> 8) & 0xFF) / 255
		let blue = CGFloat(hex & 0xFF) / 255
		return CGColor(srgbRed: red, green: green, blue: blue, alpha: 1)
	}
	/// How far the soft glow reaches in from the edge, and the sharp line's width (points).
	private static let bandWidth: CGFloat = 26
	private static let lineWidth: CGFloat = 2

	private let glow = CALayer()
	private let line = CALayer()
	private let glowGradient = CAGradientLayer()
	private let lineGradient = CAGradientLayer()
	private let lineMask = CAShapeLayer()
	private let glowMask = CALayer()
	private var maskSize: CGSize = .zero

	override init(frame: NSRect) {
		super.init(frame: frame)
		wantsLayer = true
		layer?.backgroundColor = .clear
		for gradient in [glowGradient, lineGradient] {
			gradient.type = .conic
			gradient.colors = Self.colors
			gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
			gradient.endPoint = CGPoint(x: 0.5, y: 0)
		}
		glow.addSublayer(glowGradient)
		glow.mask = glowMask
		line.addSublayer(lineGradient)
		line.mask = lineMask
		lineMask.fillColor = nil
		lineMask.strokeColor = CGColor(gray: 0, alpha: 1)
		lineMask.lineWidth = Self.lineWidth
		layer?.addSublayer(glow)
		if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency { layer?.addSublayer(line) }
	}

	required init?(coder: NSCoder) { nil }

	override func layout() {
		super.layout()
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		let bounds = self.bounds
		glow.frame = bounds
		line.frame = bounds
		// The gradient is a square wider than the screen's diagonal, so its corners never show as it turns.
		let side = hypot(bounds.width, bounds.height) * 1.05
		let square = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
		glowGradient.frame = square
		lineGradient.frame = square
		lineMask.frame = bounds
		lineMask.path = CGPath(
			rect: bounds.insetBy(dx: Self.lineWidth / 2, dy: Self.lineWidth / 2), transform: nil)
		glowMask.frame = bounds
		if maskSize != bounds.size {
			maskSize = bounds.size
			glowMask.contents = Self.bandMask(size: bounds.size)
		}
		CATransaction.commit()
	}

	/// A soft band along the edges, fading inwards: drawn once, small, and stretched (a blur looks the same scaled up).
	private static func bandMask(size: CGSize) -> CGImage? {
		let scale: CGFloat = 0.125
		let width = max(Int(size.width * scale), 16)
		let height = max(Int(size.height * scale), 16)
		// The mask is its alpha: drawn straight into an RGBA image.
		guard
			let context = CGContext(
				data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
				space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
		else { return nil }
		let band = bandWidth * scale
		// Concentric rectangles from the edge inwards, each fainter: a smooth fall-off with no blur filter.
		let steps = 12
		for step in 0..<steps {
			let inset = band * CGFloat(step) / CGFloat(steps)
			let fraction = 1 - CGFloat(step) / CGFloat(steps)
			context.setStrokeColor(red: 0, green: 0, blue: 0, alpha: fraction * fraction)
			context.setLineWidth(band / CGFloat(steps) + 0.5)
			context.stroke(CGRect(x: 0, y: 0, width: width, height: height).insetBy(dx: inset, dy: inset))
		}
		return context.makeImage()
	}

	func start() {
		guard glowGradient.animation(forKey: "turn") == nil else { return }
		guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }  // a still glow
		let turn = CABasicAnimation(keyPath: "transform.rotation.z")
		turn.fromValue = 0
		turn.toValue = -2 * Double.pi
		turn.duration = 6
		turn.repeatCount = .infinity
		glowGradient.add(turn, forKey: "turn")
		lineGradient.add(turn, forKey: "turn")
		let breathe = CABasicAnimation(keyPath: "opacity")
		breathe.fromValue = 0.65
		breathe.toValue = 1
		breathe.duration = 1.6
		breathe.autoreverses = true
		breathe.repeatCount = .infinity
		breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
		glow.add(breathe, forKey: "breathe")
	}

	func pause() {
		glowGradient.removeAllAnimations()
		lineGradient.removeAllAnimations()
		glow.removeAllAnimations()
	}
}
