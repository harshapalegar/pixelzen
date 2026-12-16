import AppKit
import CoreGraphics
import QuartzCore

/// How fast Zen's pointer moves to what it clicks (Settings → Privacy → Pointer pace). Reduce Motion counts as
/// `instant`. See docs/zen/LIVE-SCREEN-PLAN.md.
enum PointerPace: String, Codable, CaseIterable, Sendable {
	case slow
	case normal
	case instant

	init(from decoder: Decoder) throws {
		self = PointerPace(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .normal
	}

	var title: String {
		switch self {
		case .slow: "Slow"
		case .normal: "Normal"
		case .instant: "Instant"
		}
	}

	/// Points per second the pointer travels at; nil jumps straight there.
	var pointsPerSecond: CGFloat? {
		switch self {
		case .slow: 900
		case .normal: 2200
		case .instant: nil
		}
	}

	/// The shortest and longest a move takes at this pace.
	var durationRange: ClosedRange<TimeInterval> {
		switch self {
		case .slow: 0.25...0.9
		case .normal: 0.12...0.45
		case .instant: 0...0
		}
	}

	/// How long a move of `distance` points takes: 0 at `instant`, or for a move too short to see.
	func travelTime(distance: CGFloat) -> TimeInterval {
		guard let speed = pointsPerSecond, distance >= 4 else { return 0 }
		let range = durationRange
		return min(range.upperBound, max(range.lowerBound, TimeInterval(distance / speed)))
	}
}

/// Where Zen's pointer goes for an Accessibility step, whose click or typing needs no real pointer.
enum ZenPointerReach: Sendable {
	case press
	case type
}

/// Zen's own pointer, shown while Zen works on your screen: the system pointer hides, a pixel pointer in Zen's
/// colours takes its place, and a mini Zen follows it (docs/zen/LIVE-SCREEN-PLAN.md, part P0).
///
/// Any thread: every call hops to the main thread. Points are global screen points with a top-left origin (the
/// space `CGEvent` uses). Nothing here clicks, types or moves the real pointer; `ComputerControl` does that and
/// reports it here.
protocol ZenPointerShowing: AnyObject, Sendable {
	/// A step that acts is starting for `owner` (a task's id, or "" for your request): the system pointer hides and
	/// Zen's pointer shows where the real one is. Cheap to call again while it's already showing.
	func begin(owner: String)
	/// The real pointer was just posted to `point` (each step of a glide, or a jump).
	func moved(to point: CGPoint)
	/// A click landed at `point`.
	func pressed(at point: CGPoint)
	/// An Accessibility press or typing into a field at `frame`: Zen's pointer goes there on its own (the real
	/// pointer stays where it is) and the target is outlined for a moment.
	func reach(frame: CGRect, kind: ZenPointerReach)
	/// Keys are being sent to the front app.
	func typing()
	/// The step is over. If no other step begins within a short while, Zen's pointer goes back to where the real
	/// pointer is, fades, and the system pointer shows again.
	func rest()
	/// You moved the mouse or pressed something yourself: the system pointer shows at once and Zen's pointer is gone.
	func yield()
	/// Everything off now (stop, quit, turn over), with no animation.
	func end()
}

extension ZenPointerShowing {
	/// How long Zen's pointer takes to reach `frame` from where it is (0 when it isn't up): an Accessibility step
	/// waits this long after `reach`, so the press lands as the pointer arrives.
	func travelTime(toReach frame: CGRect) -> TimeInterval {
		(self as? ZenPointer)?.travelTime(toReach: frame) ?? 0
	}
}

/// Zen's pointer: forwards each call to the overlay on the main thread, in order.
final class ZenPointer: ZenPointerShowing, @unchecked Sendable {
	static let shared = ZenPointer()

	/// After a step, how long Zen's pointer stays up waiting for the next one.
	static let lingerSeconds: TimeInterval = 4

	/// Main thread: true while Zen's pointer is up (the system pointer is hidden), false once it's gone. The
	/// controller arms the mouse-move takeover watch with it.
	var onActiveChange: ((Bool) -> Void)? {
		get { MainActor.assumeIsolated { overlay.onActiveChange } }
		set { MainActor.assumeIsolated { overlay.onActiveChange = newValue } }
	}

	/// The pace for Zen's own moves (from Settings). Any thread.
	var pace: PointerPace {
		get { lock.withLock { storedPace } }
		set { lock.withLock { storedPace = newValue } }
	}

	private let lock = NSLock()
	private var storedPace = PointerPace.normal
	/// Where Zen's pointer is drawn, for `travelTime` off the main thread (under `lock`); nil while it's down.
	private var drawnAt: CGPoint?

	@MainActor private lazy var overlay: ZenPointerOverlay = {
		let made = ZenPointerOverlay()
		made.pace = { [weak self] in self?.effectivePace ?? .normal }
		made.onDrawnAt = { [weak self] point in self?.lock.withLock { self?.drawnAt = point } }
		return made
	}()

	/// The pace, or instant under Reduce Motion.
	private var effectivePace: PointerPace {
		NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .instant : pace
	}

	func begin(owner: String) { onMain { $0.begin(owner: owner) } }
	func moved(to point: CGPoint) { onMain { $0.moved(to: point) } }
	func pressed(at point: CGPoint) { onMain { $0.pressed(at: point) } }
	func reach(frame: CGRect, kind: ZenPointerReach) { onMain { $0.reach(frame: frame, kind: kind) } }
	func typing() { onMain { $0.typing() } }
	func rest() { onMain { $0.rest() } }
	func yield() { onMain { $0.hideNow(reason: "yield") } }
	func end() { onMain { $0.hideNow(reason: "end") } }

	/// Main thread, right now (app quitting): the system pointer is back before this returns.
	@MainActor func endNow() { overlay.hideNow(reason: "quit") }

	/// Main thread: whether Zen's pointer is up, for the dev hooks.
	@MainActor var isActive: Bool { overlay.isActive }

	func travelTime(toReach frame: CGRect) -> TimeInterval {
		// Not drawn yet (its `begin` is still on its way to the main thread): it starts where the real pointer is.
		let from = lock.withLock({ drawnAt }) ?? ZenPointerOverlay.mouseLocation()
		let to = ZenPointerOverlay.reachPoint(frame: frame, kind: .press)
		return effectivePace.travelTime(distance: hypot(to.x - from.x, to.y - from.y))
	}

	private func onMain(_ work: @escaping @MainActor (ZenPointerOverlay) -> Void) {
		DispatchQueue.main.async { MainActor.assumeIsolated { work(self.overlay) } }
	}
}

/// The overlay: one click-through panel over the display Zen's pointer is on, with Core Animation layers for the
/// pointer, the mini Zen, ripples and outlines. Nothing runs while it's down (the panel is ordered out, idle
/// animations removed).
@MainActor final class ZenPointerOverlay {
	var onActiveChange: ((Bool) -> Void)?
	var pace: () -> PointerPace = { .normal }
	var onDrawnAt: ((CGPoint?) -> Void)?
	/// The system pointer (tests swap these so they never hide the real one).
	var hideSystemCursor: () -> Bool = { SystemCursor.hide() }
	var showSystemCursor: () -> Void = { SystemCursor.show() }
	var reassertSystemCursor: () -> Void = { SystemCursor.reassert() }

	private(set) var isActive = false
	/// Dev hook only: lets screenshots see the overlay, to check it by eye (`Scripts/pointer-test.sh --capture`).
	static var showsInCaptures = false
	private var owner = ""
	private var panel: NSPanel?
	private let content = ZenPointerView(frame: .zero)
	/// The display the panel covers, global top-left.
	private var displayFrame = CGRect.null
	/// Where Zen's pointer is drawn and where the real pointer is (they differ after an Accessibility reach).
	private var pointerAt = CGPoint.zero
	private var realAt = CGPoint.zero
	private var linger: DispatchWorkItem?
	/// Bumped whenever a return-and-fade starts or is cancelled, so a stale completion does nothing.
	private var generation = 0

	// MARK: Calls

	func begin(owner: String) {
		self.owner = owner
		cancelLinger()
		if isActive {
			generation += 1  // a return-and-fade under way is called off
			content.cancelFade()
			reassertSystemCursor()
			return
		}
		let mouse = Self.mouseLocation()
		realAt = mouse
		pointerAt = mouse
		guard showPanel(around: mouse) else { return }
		isActive = true
		let hid = hideSystemCursor()
		content.appear(pointer: local(mouse), mini: miniPoint(for: mouse), on: self.displayFrame)
		onDrawnAt?(mouse)
		Log.info(
			message:
				"pointer: on for \(owner.isEmpty ? "your request" : "task \(owner)") (system pointer \(hid ? "hidden" : "still shown"))"
		)
		onActiveChange?(true)
	}

	func moved(to point: CGPoint) {
		if !isActive { begin(owner: owner) }
		guard isActive else { return }
		cancelLinger()
		reassertSystemCursor()
		realAt = point
		pointerAt = point
		if !displayFrame.contains(point) { _ = showPanel(around: point) }
		content.move(pointer: local(point), mini: miniPoint(for: point), duration: 0)
		onDrawnAt?(point)
	}

	func pressed(at point: CGPoint) {
		if !isActive { begin(owner: owner) }
		guard isActive else { return }
		if point != pointerAt { moved(to: point) }
		content.ripple(at: local(point))
	}

	func reach(frame: CGRect, kind: ZenPointerReach) {
		guard frame.width > 0, frame.height > 0, !frame.isNull, !frame.isInfinite else { return }
		if !isActive { begin(owner: owner) }
		guard isActive else { return }
		cancelLinger()
		reassertSystemCursor()
		let target = Self.reachPoint(frame: frame, kind: kind)
		if !displayFrame.contains(target) {
			_ = showPanel(around: target)
			content.move(pointer: local(target), mini: miniPoint(for: target), duration: 0)
		}
		let time = pace().travelTime(distance: hypot(target.x - pointerAt.x, target.y - pointerAt.y))
		pointerAt = target
		onDrawnAt?(target)
		content.move(pointer: local(target), mini: miniPoint(for: target), duration: time)
		let outline = RingRenderer.localBottomLeft(frame.insetBy(dx: -4, dy: -4), in: displayFrame)
		content.outline(outline, after: time, ripple: kind == .press ? local(target) : nil)
	}

	func typing() {
		guard isActive else { return }
		reassertSystemCursor()
		content.typing()
	}

	func rest() {
		guard isActive else { return }
		cancelLinger()
		let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.returnAndFade() } }
		linger = work
		DispatchQueue.main.asyncAfter(deadline: .now() + ZenPointer.lingerSeconds, execute: work)
	}

	/// Everything off at once; the system pointer first.
	func hideNow(reason: String) {
		cancelLinger()
		generation += 1
		showSystemCursor()
		guard isActive else { return }
		isActive = false
		content.disappear()
		panel?.orderOut(nil)
		onDrawnAt?(nil)
		Log.info(message: "pointer: off (\(reason))")
		onActiveChange?(false)
	}

	// MARK: Return and fade

	/// No step came: Zen's pointer goes back to the real one, fades, and the system pointer shows again.
	private func returnAndFade() {
		linger = nil
		guard isActive else { return }
		generation += 1
		let mine = generation
		let mouse = Self.mouseLocation()
		realAt = mouse
		let back = displayFrame.contains(mouse) ? mouse : pointerAt
		let time = min(0.3, pace().travelTime(distance: hypot(back.x - pointerAt.x, back.y - pointerAt.y)))
		pointerAt = back
		content.move(pointer: local(back), mini: miniPoint(for: back), duration: time)
		content.fadeOut(after: time) { [weak self] in
			guard let self, self.generation == mine else { return }
			self.hideNow(reason: "done")
		}
	}

	private func cancelLinger() {
		linger?.cancel()
		linger = nil
	}

	// MARK: Geometry

	/// Where Zen's pointer goes for a target: a button's middle, or just inside a field's leading edge.
	nonisolated static func reachPoint(frame: CGRect, kind: ZenPointerReach) -> CGPoint {
		switch kind {
		case .press: CGPoint(x: frame.midX, y: frame.midY)
		case .type: CGPoint(x: frame.minX + min(24, frame.width / 4), y: frame.midY)
		}
	}

	/// Where the mini Zen sits for a pointer tip, in the panel's layer space.
	func miniPoint(for tip: CGPoint) -> CGPoint {
		Self.miniPoint(tip: local(tip), displaySize: displayFrame.size)
	}

	/// The mini Zen's middle for a tip at `tip` (bottom-left layer space of a display `displaySize` big): below and
	/// to the right, turned in near the right and bottom edges so it stays on screen.
	nonisolated static func miniPoint(tip: CGPoint, displaySize: CGSize) -> CGPoint {
		let size = ZenPointerView.miniSize
		let offset = ZenPointerView.miniOffset
		var x = tip.x + offset.width
		var y = tip.y - offset.height
		if x + size / 2 > displaySize.width { x = tip.x - offset.width + 4 }
		if y - size / 2 < 0 { y = tip.y + offset.height - 6 }
		return CGPoint(x: x, y: y)
	}

	/// A global top-left point in the panel's bottom-left layer space.
	private func local(_ point: CGPoint) -> CGPoint {
		CGPoint(x: point.x - displayFrame.minX, y: displayFrame.maxY - point.y)
	}

	/// The real pointer now, global top-left.
	nonisolated static func mouseLocation() -> CGPoint {
		CGEvent(source: nil)?.location ?? .zero
	}

	// MARK: Panel

	/// Covers the display `point` is on (the panel is made once and reused). False with no display.
	private func showPanel(around point: CGPoint) -> Bool {
		let primary = NSScreen.screens.first?.frame.height ?? 0
		let displays = NSScreen.screens.map { RingLayout.fromAppKit($0.frame, primaryScreenHeight: primary) }
		guard let display = displays.first(where: { $0.contains(point) }) ?? displays.first else { return false }
		let appKit = RingLayout.toAppKit(display, primaryScreenHeight: primary)
		let panel = self.panel ?? makePanel(frame: appKit)
		if panel.frame != appKit { panel.setFrame(appKit, display: false) }
		displayFrame = display
		panel.sharingType = Self.showsInCaptures ? .readOnly : .none
		content.frame = NSRect(origin: .zero, size: appKit.size)
		content.backing = panel.screen?.backingScaleFactor ?? 2
		if !panel.isVisible {
			panel.orderFrontRegardless()
			var live = panel
			OverlayPanel.keepOnActiveSpace(&live, name: "zen pointer", make: Self.makeRawPanel)
			self.panel = live
		}
		return true
	}

	private func makePanel(frame: NSRect) -> NSPanel {
		let made = Self.makeRawPanel(frame: frame, style: [.borderless, .nonactivatingPanel])
		made.isOpaque = false
		made.backgroundColor = .clear
		made.hasShadow = false
		made.ignoresMouseEvents = true
		made.hidesOnDeactivate = false
		made.isReleasedWhenClosed = false
		made.sharingType = .none
		made.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
		// Over menus, the notch and full-screen apps: it stands in for the system pointer.
		made.level = .screenSaver
		made.contentView = content
		made.setAccessibilityElement(false)
		panel = made
		return made
	}

	private static func makeRawPanel(frame: NSRect, style: NSWindow.StyleMask) -> NSPanel {
		ZenPointerPanel(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
	}
}

/// Borderless, click-through, never-key panel that may sit over everything.
private final class ZenPointerPanel: NSPanel {
	override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
	override var canBecomeKey: Bool { false }
	override var canBecomeMain: Bool { false }
}

/// The layers: Zen's pointer (an image made once per backing scale), the mini Zen (Zen's flight sprite, with its
/// idle breathing and blinks only while up), and short-lived ripples and outlines.
@MainActor final class ZenPointerView: NSView {
	/// The mini Zen's box (the sprite inside is 0.8 of it).
	nonisolated static let miniSize: CGFloat = 34
	/// From the pointer's tip to the mini Zen's middle: right and down.
	nonisolated static let miniOffset = CGSize(width: 26, height: 30)
	/// How far the mini Zen lags behind the pointer.
	static let trail: CFTimeInterval = 0.24

	var backing: CGFloat = 2 {
		didSet { if backing != oldValue { imagesScale = nil } }
	}

	private let pointerLayer = CALayer()
	private let miniLayer = CALayer()
	private var imagesScale: CGFloat?
	private var blinkFrames: ZenIdleAnimation.BlinkFrames?
	private var typingCount = 0

	override init(frame: NSRect) {
		super.init(frame: frame)
		wantsLayer = true
		layer?.backgroundColor = .clear
		miniLayer.contentsGravity = .resizeAspect
		miniLayer.minificationFilter = .trilinear
		miniLayer.bounds = CGRect(x: 0, y: 0, width: Self.miniSize, height: Self.miniSize)
		pointerLayer.magnificationFilter = .nearest
		pointerLayer.bounds = CGRect(origin: .zero, size: ZenPointerSprite.size)
		pointerLayer.anchorPoint = ZenPointerSprite.anchor
		pointerLayer.shadowColor = CGColor(gray: 0, alpha: 1)
		pointerLayer.shadowOpacity = 0.4
		pointerLayer.shadowRadius = 1.5
		pointerLayer.shadowOffset = CGSize(width: 0, height: -1)
		layer?.addSublayer(miniLayer)
		layer?.addSublayer(pointerLayer)
		pointerLayer.isHidden = true
		miniLayer.isHidden = true
	}

	required init?(coder: NSCoder) { nil }

	override func hitTest(_ point: NSPoint) -> NSView? { nil }

	private var isReducedMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

	/// Pointer and mini Zen in place, the mini Zen popping in.
	func appear(pointer: CGPoint, mini: CGPoint, on display: CGRect) {
		makeImages()
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		layer?.removeAllAnimations()
		layer?.opacity = 1
		pointerLayer.removeAllAnimations()
		miniLayer.removeAllAnimations()
		pointerLayer.position = pointer
		miniLayer.position = mini
		pointerLayer.opacity = 1
		miniLayer.opacity = 1
		pointerLayer.isHidden = false
		miniLayer.isHidden = false
		CATransaction.commit()
		if !isReducedMotion {
			let pop = CASpringAnimation(keyPath: "transform.scale")
			pop.fromValue = 0.2
			pop.toValue = 1
			pop.damping = 11
			pop.stiffness = 260
			pop.mass = 0.7
			pop.duration = pop.settlingDuration
			miniLayer.add(pop, forKey: "pop")
		}
		ZenIdleAnimation.apply(to: miniLayer, blinkFrames: blinkFrames, seed: 7, isReducedMotion: isReducedMotion)
	}

	/// Moves the pointer (over `duration`, or at once) and the mini Zen after it.
	func move(pointer: CGPoint, mini: CGPoint, duration: CFTimeInterval) {
		slide(pointerLayer, to: pointer, duration: duration, key: "travel")
		slide(miniLayer, to: mini, duration: isReducedMotion ? duration : duration + Self.trail, key: "trail")
	}

	private func slide(_ layer: CALayer, to point: CGPoint, duration: CFTimeInterval, key: String) {
		let from = layer.presentation()?.position ?? layer.position
		layer.removeAnimation(forKey: key)
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		layer.position = point
		CATransaction.commit()
		guard duration > 0, from != point else { return }
		let animation = CABasicAnimation(keyPath: "position")
		animation.fromValue = NSValue(point: from)
		animation.toValue = NSValue(point: point)
		animation.duration = duration
		animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1)
		layer.add(animation, forKey: key)
	}

	/// A click: a pixel ring spreads from the point and the mini Zen squashes.
	func ripple(at point: CGPoint, delay: CFTimeInterval = 0) {
		let ring = CALayer()
		ring.bounds = CGRect(x: 0, y: 0, width: 16, height: 16)
		ring.position = point
		ring.borderWidth = 2
		ring.borderColor = RingRenderer.accentColor
		ring.cornerRadius = 3
		ring.opacity = 0
		layer?.insertSublayer(ring, below: miniLayer)
		let start = CACurrentMediaTime() + delay
		let grow = CABasicAnimation(keyPath: "transform.scale")
		grow.fromValue = 0.6
		grow.toValue = isReducedMotion ? 1 : 2.6
		let fade = CABasicAnimation(keyPath: "opacity")
		fade.fromValue = 0.95
		fade.toValue = 0
		let group = CAAnimationGroup()
		group.animations = [grow, fade]
		group.duration = 0.36
		group.beginTime = start
		group.timingFunction = CAMediaTimingFunction(name: .easeOut)
		group.fillMode = .backwards
		CATransaction.begin()
		CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
		ring.add(group, forKey: "ripple")
		CATransaction.commit()
		squash(after: delay)
	}

	/// A target outlined for a moment once the pointer gets there (and a ripple for a press).
	func outline(_ rect: CGRect, after delay: CFTimeInterval, ripple point: CGPoint?) {
		let box = CALayer()
		box.frame = rect.integral
		box.borderWidth = 2
		box.borderColor = RingRenderer.accentColor
		box.cornerRadius = 4
		box.shadowColor = RingRenderer.outerOutlineColor
		box.shadowOpacity = 0.8
		box.shadowRadius = 1
		box.shadowOffset = .zero
		box.opacity = 0
		layer?.insertSublayer(box, below: miniLayer)
		let show = CAKeyframeAnimation(keyPath: "opacity")
		show.values = [0, 1, 1, 0]
		show.keyTimes = [0, 0.15, 0.55, 1]
		show.duration = 0.5
		show.beginTime = CACurrentMediaTime() + delay
		show.fillMode = .backwards
		CATransaction.begin()
		CATransaction.setCompletionBlock { box.removeFromSuperlayer() }
		box.add(show, forKey: "outline")
		CATransaction.commit()
		if let point { ripple(at: point, delay: delay) }
	}

	/// Keys going out: the mini Zen taps along (a short bounce, not repeated while one runs).
	func typing() {
		guard !isReducedMotion, miniLayer.animation(forKey: "typing") == nil else { return }
		let bounce = CAKeyframeAnimation(keyPath: "transform.translation.y")
		bounce.values = [0, 3, 0, 2, 0]
		bounce.duration = 0.45
		miniLayer.add(bounce, forKey: "typing")
	}

	private func squash(after delay: CFTimeInterval) {
		guard !isReducedMotion else { return }
		let squash = CAKeyframeAnimation(keyPath: "transform.scale.y")
		squash.values = [1, 0.82, 1.08, 1]
		squash.keyTimes = [0, 0.3, 0.7, 1]
		squash.duration = 0.3
		squash.beginTime = CACurrentMediaTime() + delay
		miniLayer.add(squash, forKey: "squash")
	}

	/// Fades everything out after `delay`, then `done` (not called if `cancelFade` comes first).
	func fadeOut(after delay: CFTimeInterval, done: @escaping @MainActor () -> Void) {
		guard let root = layer else { return done() }
		let fade = CABasicAnimation(keyPath: "opacity")
		fade.fromValue = 1
		fade.toValue = 0
		fade.duration = 0.18
		fade.beginTime = CACurrentMediaTime() + delay
		fade.fillMode = .forwards
		fade.isRemovedOnCompletion = false
		root.add(fade, forKey: "fade")
		DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.2) { MainActor.assumeIsolated { done() } }
	}

	func cancelFade() {
		layer?.removeAnimation(forKey: "fade")
		layer?.opacity = 1
	}

	/// Gone, with nothing left animating.
	func disappear() {
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		ZenIdleAnimation.remove(from: miniLayer)
		miniLayer.removeAllAnimations()
		pointerLayer.removeAllAnimations()
		layer?.removeAllAnimations()
		layer?.opacity = 1
		for sub in layer?.sublayers ?? [] where sub !== pointerLayer && sub !== miniLayer { sub.removeFromSuperlayer() }
		pointerLayer.isHidden = true
		miniLayer.isHidden = true
		CATransaction.commit()
	}

	private func makeImages() {
		guard imagesScale != backing else { return }
		imagesScale = backing
		pointerLayer.contents = ZenPointerSprite.image(scale: backing)
		pointerLayer.contentsScale = backing
		let open = GuideSprite.image(perchedLooking: nil, scale: backing)
		miniLayer.contents = open
		miniLayer.contentsScale = backing
		if let open, let half = GuideSprite.image(perchedLooking: nil, scale: backing, blink: .half),
			let closed = GuideSprite.image(perchedLooking: nil, scale: backing, blink: .closed)
		{
			blinkFrames = ZenIdleAnimation.BlinkFrames(open: open, half: half, closed: closed)
		}
	}
}

/// Zen's pointer as pixels: an arrow with an obsidian outline and Zen's sky → lilac → blush fill, tip at top left.
enum ZenPointerSprite {
	/// O outline, W highlight, A sky, L lilac, B blush.
	static let grid = [
		"O...........",
		"OO..........",
		"OWO.........",
		"OWAO........",
		"OWAAO.......",
		"OWAAAO......",
		"OWAAAAO.....",
		"OWALLLLO....",
		"OWLLLLLLO...",
		"OWLLLLLLLO..",
		"OWLLLLLLLLO.",
		"OWLLLLOOOOOO",
		"OWLOBBO.....",
		"OWO.OBBO....",
		"OO..OBBO....",
		"O....OBBO...",
		".....OBBO...",
		"......OO....",
	]

	/// Points per grid cell.
	static let cell: CGFloat = 1.5
	static var size: CGSize {
		CGSize(width: CGFloat(grid[0].count) * cell, height: CGFloat(grid.count) * cell)
	}
	/// The tip (middle of the top-left cell) as a layer anchor (bottom-left unit space).
	static var anchor: CGPoint {
		CGPoint(x: 0.5 * cell / size.width, y: 1 - 0.5 * cell / size.height)
	}

	static func image(scale: CGFloat) -> CGImage? {
		RingRenderer.renderImage(size: size, scale: scale) { context in
			context.setShouldAntialias(false)
			let rows = grid.count
			for (row, line) in grid.enumerated() {
				for (column, mark) in line.enumerated() {
					let color: CGColor
					switch mark {
					case "O": color = RingRenderer.outerOutlineColor
					case "W": color = CGColor(srgbRed: 0.86, green: 0.96, blue: 1, alpha: 1)
					case "A": color = RingRenderer.accentColor
					case "L": color = CGColor(srgbRed: 0xA9 / 255, green: 0x9B / 255, blue: 0xF0 / 255, alpha: 1)
					case "B": color = CGColor(srgbRed: 1, green: 0x7F / 255, blue: 0xC4 / 255, alpha: 1)
					default: continue
					}
					context.setFillColor(color)
					context.fill(
						CGRect(
							x: CGFloat(column) * cell, y: CGFloat(rows - 1 - row) * cell, width: cell, height: cell))
				}
			}
		}
	}
}
