import AppKit
import QuartzCore
import SwiftUI

/// What the guide needs from the desktop pet, so the pet itself flies when it's out.
@MainActor protocol GuidePet: AnyObject {
	var isGuided: Bool { get }
	func beginGuide() -> CGRect?
	func guide(bodyOrigin: CGPoint, isFlying: Bool)
	func endGuide()
}

extension DesktopPet: GuidePet {}

/// What flies Zen to a ring and back (GuideFlight; a fake in tests).
@MainActor protocol GuideFlying: AnyObject {
	/// Out of the notch (or from wherever Zen is now) to a perch beside `target`.
	func fly(to target: FlightTarget, captionSide: RingCaptionSide?)
	/// The ring moved: to the new perch from where Zen is, with no jump.
	func retarget(to target: FlightTarget, captionSide: RingCaptionSide?)
	/// Out of sight until the next `fly` or `retarget`; nothing left running.
	func hide()
	/// Back to where Zen came from, then the panel closes and `completion` runs (dropped if a new flight starts).
	func flyHome(completion: (() -> Void)?)
}

extension FlightDisplay {
	/// The Mac's displays now, in global top-left points.
	@MainActor static func current() -> [FlightDisplay] {
		let screens = NSScreen.screens
		guard let primaryHeight = screens.first?.frame.height else { return [] }
		return screens.enumerated().map { index, screen in
			let notch = NotchGeometry.of(screen: screen)
			return FlightDisplay(
				frame: RingLayout.fromAppKit(screen.frame, primaryScreenHeight: primaryHeight),
				visibleFrame: RingLayout.fromAppKit(screen.visibleFrame, primaryScreenHeight: primaryHeight),
				notch: RingLayout.fromAppKit(notch.rect, primaryScreenHeight: primaryHeight),
				hasNotch: notch.isHardware,
				isMain: index == 0)
		}
	}
}

/// Flies Zen's sprite from the notch to a perch beside the ring and home again, in its own click-through panel kept
/// out of screenshots. The display link exists only while Zen is in the air; perched, nothing runs. When the desktop
/// pet is out, the pet itself flies and goes back to its spot.
@MainActor final class GuideFlight: GuideFlying {
	/// The desktop pet, when there is one (the integrator wires it).
	var pet: () -> GuidePet? = { nil }
	var displays: () -> [FlightDisplay] = { FlightDisplay.current() }
	var isReducedMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

	/// Size of the sprite while it comes out of (or goes into) the notch.
	static let notchScale: CGFloat = 0.4
	/// Share of a flight spent growing out of the notch, or shrinking into it.
	static let emergeShare: CGFloat = 0.3
	/// Most Zen leans into a turn (degrees).
	static let maxLean: CGFloat = 14

	private enum Leg {
		case out(FlightPerch)
		case home
	}

	private struct Flight {
		var path: FlightPath
		var startedAt: CFTimeInterval
		var leg: Leg
		var startScale: CGFloat
	}

	private var flight: Flight?
	private var perch: FlightPerch?
	/// Zen's sprite centre now (global top-left), nil while Zen is home.
	private var position: CGPoint?
	private var scale: CGFloat = 1
	/// Where Zen came from: the notch, or the pet's spot.
	private var home: CGPoint?
	private var homeCompletion: (() -> Void)?
	private var guidedPet: GuidePet?
	private var petSize: CGFloat = 0
	private var isHidden = false
	private var panel: NSPanel?
	private let content = FlightContentView()
	private var displayLink: CADisplayLink?

	init() {}

	/// True while a display link is running (the live harness checks it's gone once Zen settles).
	var isFlying: Bool { displayLink != nil }

	/// The panel's frame (global top-left) while it's up, for harnesses.
	var shownFrame: CGRect? {
		guard let panel, panel.isVisible, let primary = NSScreen.screens.first?.frame.height else { return nil }
		return RingLayout.fromAppKit(panel.frame, primaryScreenHeight: primary)
	}

	func fly(to target: FlightTarget, captionSide: RingCaptionSide?) {
		let screens = displays()
		let reduced = isReducedMotion()
		if position == nil, let pet = pet(), let spot = pet.beginGuide() {
			guidedPet = pet
			petSize = spot.width
			let primary = NSScreen.screens.first?.frame.height ?? 0
			let topLeft = RingLayout.fromAppKit(spot, primaryScreenHeight: primary)
			home = CGPoint(x: topLeft.midX, y: topLeft.midY)
		}
		let size = guidedPet == nil ? FlightPath.spriteSize : petSize
		let petSpot = guidedPet == nil ? nil : home
		guard
			let plan = FlightPath.plan(
				to: target, captionSide: captionSide, displays: screens, petSpot: petSpot, spriteSize: size,
				reduceMotion: reduced)
		else {
			// Nowhere to go (no displays): give the pet back if it was only just handed over.
			if position == nil, let pet = guidedPet {
				pet.endGuide()
				guidedPet = nil
				home = nil
			}
			return
		}
		homeCompletion = nil
		var path = plan.path
		if let here = currentPosition() {
			if path != nil {
				path = FlightPath.retarget(
					from: here, velocity: currentVelocity(), to: plan.perch.centre, within: screens,
					avoiding: FlightPath.keepOut(target, spriteSize: size))
			}
		} else {
			let start = path?.start ?? plan.perch.centre
			if guidedPet == nil { home = start }
			position = start
			scale = guidedPet == nil && path != nil ? Self.notchScale : 1
		}
		isHidden = false
		guard let path else {
			stopDisplayLink()
			flight = nil
			settle(at: plan.perch)
			Log.info(message: "guide: flight to \(Self.describe(plan.perch.centre)) in 0 ms (reduced motion)")
			return
		}
		perch = nil
		flight = Flight(path: path, startedAt: CACurrentMediaTime(), leg: .out(plan.perch), startScale: scale)
		render(at: path.start, velocity: .zero)
		startDisplayLink()
		Log.info(
			message:
				"guide: flight to \(Self.describe(plan.perch.centre)) in \(Int((path.duration * 1000).rounded())) ms")
	}

	func retarget(to target: FlightTarget, captionSide: RingCaptionSide?) {
		fly(to: target, captionSide: captionSide)
	}

	func hide() {
		guard position != nil else { return }
		if let here = currentPosition() { position = here }
		flight = nil
		stopDisplayLink()
		content.stopIdleAnimations()
		isHidden = true
		panel?.orderOut(nil)
	}

	func flyHome(completion: (() -> Void)?) {
		guard let here = currentPosition() else {
			completion?()
			return
		}
		Log.info(message: "guide: flight home")
		let screens = displays()
		var target = here
		if let home {
			target = home
		} else if let display = FlightDisplay.holding(CGRect(origin: here, size: .zero), in: screens) {
			target = FlightPath.start(on: display, displays: screens)
		}
		if isHidden || isReducedMotion() {
			flight = nil
			stopDisplayLink()
			finishHome(at: target, then: completion)
			return
		}
		perch = nil
		homeCompletion = completion
		let path = FlightPath.retarget(from: here, velocity: currentVelocity(), to: target, within: screens)
		flight = Flight(path: path, startedAt: CACurrentMediaTime(), leg: .home, startScale: scale)
		startDisplayLink()
	}

	// MARK: - Flying

	private func currentPosition() -> CGPoint? {
		guard let flight else { return position }
		return flight.path.point(at: CACurrentMediaTime() - flight.startedAt)
	}

	private func currentVelocity() -> CGVector {
		guard let flight else { return .zero }
		return flight.path.velocity(at: CACurrentMediaTime() - flight.startedAt)
	}

	private func step() {
		guard let current = flight else { return stopDisplayLink() }
		if let pet = guidedPet, !pet.isGuided {
			// The pet was put away mid-flight: Zen's own sprite carries on, and goes home to the notch.
			guidedPet = nil
			home = nil
		}
		let elapsed = CACurrentMediaTime() - current.startedAt
		let path = current.path
		let progress = path.duration > 0 ? CGFloat(min(1, elapsed / path.duration)) : 1
		let here = path.point(at: elapsed)
		position = here
		switch current.leg {
		case .out:
			let grown = min(1, progress / Self.emergeShare)
			scale = current.startScale + (1 - current.startScale) * grown
		case .home:
			let shrunk = max(0, (progress - (1 - Self.emergeShare)) / Self.emergeShare)
			scale = guidedPet == nil ? 1 - (1 - Self.notchScale) * shrunk : 1
		}
		guard elapsed >= path.duration else {
			render(at: here, velocity: path.velocity(at: elapsed))
			return
		}
		flight = nil
		stopDisplayLink()
		switch current.leg {
		case .out(let perch): settle(at: perch)
		case .home: finishHome(at: path.end, then: homeCompletion)
		}
	}

	private func settle(at perch: FlightPerch) {
		self.perch = perch
		position = perch.centre
		scale = 1
		if let pet = guidedPet {
			pet.guide(bodyOrigin: petOrigin(perch.centre), isFlying: false)
		}
		layoutPanel(sprite: perch.centre, lean: 0, arrow: (perch.arrowRect, perch.arrowPoints))
	}

	private func finishHome(at spot: CGPoint, then completion: (() -> Void)?) {
		if let pet = guidedPet {
			pet.guide(bodyOrigin: petOrigin(spot), isFlying: false)
			pet.endGuide()
		}
		guidedPet = nil
		homeCompletion = nil
		position = nil
		perch = nil
		home = nil
		isHidden = false
		closePanel()
		completion?()
	}

	private func render(at point: CGPoint, velocity: CGVector) {
		let lean = max(-Self.maxLean, min(Self.maxLean, velocity.dx / 900 * Self.maxLean))
		if let pet = guidedPet {
			pet.guide(bodyOrigin: petOrigin(point), isFlying: true)
			if panel?.isVisible == true { panel?.orderOut(nil) }
			return
		}
		layoutPanel(sprite: point, lean: lean, arrow: nil)
	}

	/// The pet's body origin (AppKit) for a sprite centre (global top-left).
	private func petOrigin(_ centre: CGPoint) -> CGPoint {
		let primary = NSScreen.screens.first?.frame.height ?? 0
		return CGPoint(x: centre.x - petSize / 2, y: primary - (centre.y + petSize / 2))
	}

	// MARK: - Panel

	/// Puts the panel around the sprite (unless the pet is the sprite) and the arrow, and orders it in.
	private func layoutPanel(sprite centre: CGPoint, lean: CGFloat, arrow: (CGRect, RingEdge)?) {
		guard !isHidden else { return }
		let ownSprite = guidedPet == nil
		let box = FlightPath.spriteSize * 1.25
		let spriteRect = CGRect(x: centre.x - box / 2, y: centre.y - box / 2, width: box, height: box)
		var frame = ownSprite ? spriteRect : .null
		if let arrow { frame = frame.union(arrow.0) }
		guard !frame.isNull else { return }
		frame = frame.insetBy(dx: -2, dy: -2).integral
		let primary = NSScreen.screens.first?.frame.height ?? 0
		let appKit = RingLayout.toAppKit(frame, primaryScreenHeight: primary)
		let panel = ensurePanel(frame: appKit)
		content.update(
			canvas: frame, sprite: ownSprite ? spriteRect : nil, scale: scale, lean: lean,
			arrow: arrow, perchedGaze: arrow?.1, backing: panel.screen?.backingScaleFactor ?? 2,
			isReducedMotion: isReducedMotion())
		if panel.frame != appKit { panel.setFrame(appKit, display: false) }
		if !panel.isVisible {
			panel.orderFrontRegardless()
			var live = panel
			OverlayPanel.keepOnActiveSpace(&live, name: "guide flight", make: Self.makePanel)
			self.panel = live
		}
	}

	private func ensurePanel(frame: NSRect) -> NSPanel {
		if let panel { return panel }
		let made = Self.makePanel(frame: frame, style: [.borderless, .nonactivatingPanel])
		made.isOpaque = false
		made.backgroundColor = .clear
		made.hasShadow = false
		made.ignoresMouseEvents = true
		made.hidesOnDeactivate = false
		made.isReleasedWhenClosed = false
		made.sharingType = .none
		made.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
		// Above the menu bar so Zen comes out of the notch, under the island itself.
		made.level = NSWindow.Level(rawValue: NSWindow.Level.notch.rawValue - 1)
		made.contentView = content
		made.setAccessibilityLabel("Zen, flying to the ring")
		panel = made
		return made
	}

	private func closePanel() {
		content.stopIdleAnimations()
		guard let existing = panel else { return }
		existing.orderOut(nil)
		existing.contentView = nil
		existing.close()
		panel = nil
	}

	private static func makePanel(frame: NSRect, style: NSWindow.StyleMask) -> NSPanel {
		FlightOverlayPanel(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
	}

	// MARK: - Display link (only while flying)

	private final class LinkTarget: NSObject {
		weak var flight: GuideFlight?

		@MainActor @objc func step(_ link: CADisplayLink) {
			guard let flight else { return link.invalidate() }
			flight.step()
		}
	}

	private func startDisplayLink() {
		guard displayLink == nil else { return }
		guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
		let target = LinkTarget()
		target.flight = self
		let link = screen.displayLink(target: target, selector: #selector(LinkTarget.step(_:)))
		link.add(to: .main, forMode: .common)
		displayLink = link
	}

	private func stopDisplayLink() {
		guard let link = displayLink else { return }
		link.invalidate()
		displayLink = nil
		Log.info(message: "guide: flight idle")
	}

	private static func describe(_ point: CGPoint) -> String {
		"(\(Int(point.x.rounded())), \(Int(point.y.rounded())))"
	}
}

/// Borderless, click-through, never-key panel that may sit over the menu bar.
private final class FlightOverlayPanel: NSPanel {
	override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
	override var canBecomeKey: Bool { false }
	override var canBecomeMain: Bool { false }
}

/// Two layers: Zen's sprite (an image rendered once per pose) and the perch arrow. Moving or leaning Zen only
/// changes layer geometry, so a flight frame costs no drawing; perched idle motion runs on Core Animation.
private final class FlightContentView: NSView {
	private let spriteLayer = CALayer()
	private let arrowLayer = CALayer()
	private var spriteKey: String?
	private var arrowKey: String?
	private var blinkFrames: ZenIdleAnimation.BlinkFrames?
	private var isPerched = false
	private var isReducedMotion = false
	private var motionObserver: NSObjectProtocol?

	override init(frame: NSRect) {
		super.init(frame: frame)
		wantsLayer = true
		layer?.backgroundColor = .clear
		spriteLayer.contentsGravity = .resizeAspect
		spriteLayer.magnificationFilter = .nearest
		arrowLayer.magnificationFilter = .nearest
		layer?.addSublayer(spriteLayer)
		layer?.addSublayer(arrowLayer)
		motionObserver = NSWorkspace.shared.notificationCenter.addObserver(
			forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				guard let self else { return }
				self.isReducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
				self.syncIdleAnimations()
			}
		}
	}

	convenience init() { self.init(frame: .zero) }

	required init?(coder: NSCoder) { nil }

	deinit {
		if let motionObserver { NSWorkspace.shared.notificationCenter.removeObserver(motionObserver) }
	}

	func stopIdleAnimations() {
		isPerched = false
		ZenIdleAnimation.remove(from: spriteLayer)
	}

	/// Lays the sprite and arrow out inside `canvas` (global top-left); `perchedGaze` turns Zen's eyes to the ring.
	func update(
		canvas: CGRect, sprite: CGRect?, scale: CGFloat, lean: CGFloat, arrow: (CGRect, RingEdge)?,
		perchedGaze: RingEdge?, backing: CGFloat, isReducedMotion: Bool
	) {
		self.isReducedMotion = isReducedMotion
		self.isPerched = sprite != nil && perchedGaze != nil
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		frame = NSRect(origin: .zero, size: canvas.size)
		if let sprite {
			let key = "\(perchedGaze.map { "\($0)" } ?? "flying")@\(backing)"
			if key != spriteKey {
				spriteKey = key
				let open = GuideSprite.image(perchedLooking: perchedGaze, scale: backing)
				spriteLayer.contents = open
				spriteLayer.contentsScale = backing
				if perchedGaze != nil, let open,
					let half = GuideSprite.image(perchedLooking: perchedGaze, scale: backing, blink: .half),
					let closed = GuideSprite.image(perchedLooking: perchedGaze, scale: backing, blink: .closed)
				{
					blinkFrames = ZenIdleAnimation.BlinkFrames(open: open, half: half, closed: closed)
				} else {
					blinkFrames = nil
				}
				spriteLayer.removeAnimation(forKey: ZenIdleAnimation.blinkKey)
			}
			spriteLayer.isHidden = false
			let targetFrame = RingRenderer.localBottomLeft(sprite, in: canvas)
			spriteLayer.transform = CATransform3DIdentity
			if perchedGaze != nil {
				let anchorY: CGFloat = 0.16
				spriteLayer.anchorPoint = CGPoint(x: 0.5, y: anchorY)
				spriteLayer.bounds = CGRect(origin: .zero, size: targetFrame.size)
				spriteLayer.position = CGPoint(
					x: targetFrame.minX + targetFrame.width * 0.5,
					y: targetFrame.minY + targetFrame.height * anchorY)
				spriteLayer.opacity = 1
			} else {
				ZenIdleAnimation.remove(from: spriteLayer)
				spriteLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
				spriteLayer.frame = targetFrame
				var transform = CATransform3DMakeScale(scale, scale, 1)
				transform = CATransform3DRotate(transform, -lean * .pi / 180, 0, 0, 1)
				spriteLayer.transform = transform
				spriteLayer.opacity = Float(min(1, 0.2 + scale))
			}
		} else {
			ZenIdleAnimation.remove(from: spriteLayer)
			spriteLayer.isHidden = true
		}
		if let (rect, edge) = arrow {
			let key = "\(edge)@\(backing)"
			if key != arrowKey {
				arrowKey = key
				arrowLayer.contents = GuideSprite.arrow(pointing: edge, size: FlightPath.arrowSize, scale: backing)
				arrowLayer.contentsScale = backing
			}
			arrowLayer.isHidden = false
			arrowLayer.frame = RingRenderer.localBottomLeft(rect, in: canvas)
		} else {
			arrowLayer.isHidden = true
		}
		CATransaction.commit()
		syncIdleAnimations()
	}

	private func syncIdleAnimations() {
		guard isPerched else {
			ZenIdleAnimation.remove(from: spriteLayer)
			return
		}
		ZenIdleAnimation.apply(
			to: spriteLayer, blinkFrames: blinkFrames, seed: 42, isReducedMotion: isReducedMotion)
	}
}

/// Zen's flight sprite and the perch arrow as images, shared by the panel and the preview frames.
enum GuideSprite {
	/// Zen at `FlightPath.spriteSize`, in a box 1.25 times that (room to lean): happy while flying, looking at the
	/// ring once perched.
	@MainActor static func image(
		perchedLooking towards: RingEdge?, scale: CGFloat, blink: ZenBlinkStage? = nil
	) -> CGImage? {
		let size = FlightPath.spriteSize
		let gaze: CGPoint =
			switch towards {
			case .left: CGPoint(x: -2.5, y: 0)
			case .right: CGPoint(x: 2.5, y: 0)
			case .top: CGPoint(x: 0, y: -2)
			case .bottom: CGPoint(x: 0, y: 2)
			case nil: .zero
			}
		let view = ZenMascotView(
			mood: towards == nil ? .happy : .looking, gaze: gaze, seed: 42, frozenAt: 1.35, frozenMoodElapsed: 1,
			frozenBlink: blink
		)
		.frame(width: size, height: size)
		.frame(width: size * 1.25, height: size * 1.25)
		let renderer = ImageRenderer(content: view)
		renderer.scale = scale
		return renderer.cgImage
	}

	/// 7×7 pixel arrow (dark outline, Zen's sky accent) pointing towards the ring.
	private static let grid = [
		"...D...",
		"..DAD..",
		".DAAAD.",
		"DAAAAAD",
		"DDDADDD",
		"..DAD..",
		"..DDD..",
	]

	static func arrow(pointing edge: RingEdge, size: CGFloat, scale: CGFloat) -> CGImage? {
		RingRenderer.renderImage(size: CGSize(width: size, height: size), scale: scale) { context in
			drawArrow(pointing: edge, in: CGRect(x: 0, y: 0, width: size, height: size), context: context)
		}
	}

	/// Draws the arrow into `rect` (bottom-left Core Graphics coordinates).
	static func drawArrow(pointing edge: RingEdge, in rect: CGRect, context: CGContext) {
		let cells = grid.count
		let pixel = max(1, floor(min(rect.width, rect.height) / CGFloat(cells)))
		let side = pixel * CGFloat(cells)
		let originX = floor(rect.midX - side / 2)
		let originY = floor(rect.midY - side / 2)
		context.saveGState()
		context.setShouldAntialias(false)
		let last = cells - 1
		for (row, line) in grid.enumerated() {
			for (col, cell) in line.enumerated() {
				let color: CGColor
				switch cell {
				case "D": color = RingRenderer.outerOutlineColor
				case "A": color = RingRenderer.accentColor
				default: continue
				}
				// The grid points up; turn it to face `edge`.
				let (x, y): (Int, Int) =
					switch edge {
					case .top: (col, row)
					case .bottom: (last - col, last - row)
					case .left: (row, last - col)
					case .right: (last - row, col)
					}
				context.setFillColor(color)
				context.fill(
					CGRect(
						x: originX + CGFloat(x) * pixel, y: originY + CGFloat(last - y) * pixel, width: pixel,
						height: pixel))
			}
		}
		context.restoreGState()
	}
}
