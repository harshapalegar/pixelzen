import AppKit
import QuartzCore
import SwiftUI

/// How `ZenMascotView` drives animation for its current role and macOS Reduce Motion setting.
enum ZenMascotMotion: Equatable, Sendable {
	/// Full-rate (30 fps) SwiftUI `TimelineView` + `Canvas` (flying, speaking, listening, active UI).
	case fullRate
	/// Perched idle: SwiftUI `TimelineView` is paused; Core Animation runs breathing, bob and blink on the render
	/// server so the app does no per-frame work.
	case perchedCoreAnimation
	/// Still frame: no `TimelineView` and no Core Animation (Reduce Motion on, or `isAnimating == false`).
	case still

	static func resolve(isAnimating: Bool, isPerched: Bool, isReducedMotion: Bool) -> ZenMascotMotion {
		guard isAnimating, !isReducedMotion else { return .still }
		return isPerched ? .perchedCoreAnimation : .fullRate
	}
}

/// Core Animation idle motion (breathing, subtle bob, and discrete eye blinks) executed by the render server so
/// perched Zen stays alive at ~0% app CPU. Shared by `PerchedMascotView` and `GuideFlight`.
enum ZenIdleAnimation {
	static let scaleXKey = "zen.idle.scaleX"
	static let scaleYKey = "zen.idle.scaleY"
	static let bobYKey = "zen.idle.bobY"
	static let blinkKey = "zen.idle.blink"
	static let breathHalfPeriod: CFTimeInterval = 2.4
	static let blinkPeriod: CFTimeInterval = 4.2

	struct BlinkFrames {
		let open: CGImage
		let half: CGImage
		let closed: CGImage
	}

	static func apply(to layer: CALayer, blinkFrames: BlinkFrames?, seed: UInt64 = 1, isReducedMotion: Bool) {
		guard !isReducedMotion else {
			remove(from: layer)
			return
		}
		let timing = CAMediaTimingFunction(name: .easeInEaseOut)
		if layer.animation(forKey: scaleXKey) == nil {
			let sx = CABasicAnimation(keyPath: "transform.scale.x")
			sx.fromValue = 0.985
			sx.toValue = 1.015
			sx.duration = breathHalfPeriod
			sx.autoreverses = true
			sx.repeatCount = .infinity
			sx.timingFunction = timing
			layer.add(sx, forKey: scaleXKey)
		}
		if layer.animation(forKey: scaleYKey) == nil {
			let sy = CABasicAnimation(keyPath: "transform.scale.y")
			sy.fromValue = 1.015
			sy.toValue = 0.985
			sy.duration = breathHalfPeriod
			sy.autoreverses = true
			sy.repeatCount = .infinity
			sy.timingFunction = timing
			layer.add(sy, forKey: scaleYKey)
		}
		if layer.animation(forKey: bobYKey) == nil {
			let bob = CABasicAnimation(keyPath: "transform.translation.y")
			bob.fromValue = 1.2
			bob.toValue = 0.0
			bob.duration = breathHalfPeriod
			bob.autoreverses = true
			bob.repeatCount = .infinity
			bob.timingFunction = timing
			layer.add(bob, forKey: bobYKey)
		}
		if let frames = blinkFrames {
			if layer.animation(forKey: blinkKey) == nil {
				let blink = CAKeyframeAnimation(keyPath: "contents")
				blink.calculationMode = .discrete
				blink.values = [frames.open, frames.half, frames.closed, frames.half, frames.open]
				blink.keyTimes = [0.0, 0.72, 0.727, 0.746, 0.753, 1.0]
				blink.duration = blinkPeriod
				blink.repeatCount = .infinity
				blink.timeOffset = ZenBlink.hash01(0x517C_C1B7_2722_0A95, seed: seed) * blinkPeriod
				layer.add(blink, forKey: blinkKey)
			}
		} else {
			layer.removeAnimation(forKey: blinkKey)
		}
	}

	static func remove(from layer: CALayer) {
		layer.removeAnimation(forKey: scaleXKey)
		layer.removeAnimation(forKey: scaleYKey)
		layer.removeAnimation(forKey: bobYKey)
		layer.removeAnimation(forKey: blinkKey)
	}

	static func isActive(on layer: CALayer) -> Bool {
		layer.animation(forKey: scaleXKey) != nil
	}
}

/// Zen, drawn live: a soft 3D cloud (six lobes and one shared radial gradient) with a living pixel-art face,
/// audio-reactive lip-sync, squash-and-stretch mood transitions, and crisp pixel props.
/// Coordinates match `docs/zen/assets/mascot/generate.py` (a 100×100 design space).
struct ZenMascotView: View {
	var mood: ZenMood
	/// Optional live level (0…1) that opens the mouth while speaking and pulses Zen while listening.
	var level: () -> Float = { 0 }
	var isAnimating = true
	/// When true (waiting beside a ring or on a calm waiting notice), pauses the 30 fps SwiftUI `TimelineView` and
	/// runs gentle breathing, bob and blinks on Core Animation instead.
	var isPerched = false
	var gaze = CGPoint.zero
	/// Optional elevation in design units (0…100) for hops/floats so the grounded shadow shrinks realistically.
	var elevation: CGFloat = 0
	/// Temporary celebratory or reaction prop layered around Zen.
	var extra: ZenPropExtra = .none
	/// Incrementing this triggers an immediate elastic squash-and-stretch pop (boop, landing, wake).
	var squashTrigger = 0
	/// Per-instance seed so multiple Zen views blink organically instead of in unison.
	var seed: UInt64 = 0
	/// Optional frozen timestamp for deterministic PNG previews.
	var frozenAt: Double? = nil
	var frozenMoodElapsed: Double = 10
	/// Optional explicit blink stage when rendering static frames for Core Animation blink keyframes.
	var frozenBlink: ZenBlinkStage? = nil
	/// When > 1 (e.g., `PetStage.paddingRatio`), the Canvas spans the full padded stage while Zen's 100×100 body
	/// sits bottom-centered at `min(width, height) / stageScale`, so hops, tilts and props never clip.
	var stageScale: CGFloat = 1
	var stageBottomInset: CGFloat = 0
	var externalTilt: Double = 0
	var externalScaleX: CGFloat = 1
	var externalScaleY: CGFloat = 1

	/// Paused while its window is hidden or covered (`readsOnScreen`).
	@State private var isOnScreen = true
	@State private var instanceSeed = UInt64.random(in: 1...UInt64.max)
	@State private var tracker = MascotStateTracker()
	/// The perched layer has had time to paint its first frame (see the `.perchedCoreAnimation` case).
	@State private var isPerchedPainted = false

	var body: some View {
		Group {
			if let frozenAt {
				canvas(
					time: frozenAt, animated: frozenBlink == nil, frozenMoodElapsed: frozenMoodElapsed,
					blinkOverride: frozenBlink)
			} else {
				// PNG previews draw a still Zen: an offscreen render can't draw the perched Core Animation layer (it put a
				// "no entry" placeholder where Zen sits on every notice).
				switch ZenMascotMotion.resolve(
					isAnimating: isAnimating && !HUDPreview.isRendering, isPerched: isPerched,
					isReducedMotion: NotchMotion.isReduced)
				{
				case .fullRate:
					TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !isOnScreen)) { ctx in
						canvas(time: ctx.date.timeIntervalSinceReferenceDate, animated: true, frozenMoodElapsed: nil)
					}
					.readsOnScreen($isOnScreen)
				case .perchedCoreAnimation:
					// The layer only paints once AppKit lays it out, a frame or two after it's made. It's made as a
					// card opens (still → perched), so Zen was missing from the card's first frames and then popped
					// in. The still drawing stays under it until it has painted.
					ZStack {
						if !isPerchedPainted {
							canvas(time: 0, animated: false, frozenMoodElapsed: 10)
						}
						PerchedMascotView(
							spec: PerchedMascotSpec(
								mood: mood, gaze: gaze, elevation: elevation, extra: extra,
								seed: seed != 0 ? seed : instanceSeed, stageScale: stageScale,
								stageBottomInset: stageBottomInset, externalTilt: externalTilt,
								externalScaleX: externalScaleX, externalScaleY: externalScaleY))
					}
					.task {
						try? await Task.sleep(nanoseconds: 250_000_000)
						if !Task.isCancelled { isPerchedPainted = true }
					}
					.onDisappear { isPerchedPainted = false }
				case .still:
					canvas(time: 0, animated: false, frozenMoodElapsed: 10)
				}
			}
		}
		.onChange(of: mood, initial: true) { _, next in
			tracker.moodChanged(to: next)
		}
		.onChange(of: squashTrigger) { _, _ in
			tracker.triggerImpulse()
		}
		.accessibilityLabel("Zen, \(mood.rawValue)")
	}

	private func canvas(
		time t: Double, animated: Bool, frozenMoodElapsed: Double?, blinkOverride: ZenBlinkStage? = nil
	) -> some View {
		let effectiveSeed = seed != 0 ? seed : instanceSeed
		let rawLevel = level()
		let smoothLevel = animated && frozenMoodElapsed == nil ? tracker.smooth(raw: rawLevel) : rawLevel
		let moodElapsed = frozenMoodElapsed ?? tracker.elapsedSinceMood(at: t)
		let impulseElapsed = frozenMoodElapsed != nil ? 10 : tracker.elapsedSinceImpulse(at: t)
		return Canvas { gc, size in
			let minDim = min(size.width, size.height)
			let bodyDim = minDim / max(1, stageScale)
			let frame = ZenRig.evaluate(
				time: t,
				mood: mood,
				moodElapsed: moodElapsed,
				impulseElapsed: impulseElapsed,
				level: smoothLevel,
				gaze: gaze,
				elevation: elevation,
				canvasSize: bodyDim,
				seed: effectiveSeed,
				isAnimating: animated,
				blinkOverride: blinkOverride)

			let s = bodyDim / 100
			let originX = (size.width - bodyDim) / 2
			let originY = stageScale > 1 ? (size.height - bodyDim - stageBottomInset) : (size.height - bodyDim) / 2
			gc.translateBy(x: originX, y: originY)
			gc.scaleBy(x: s, y: s)

			// Grounded shadow: stays on the floor and shrinks as Zen rises.
			ZenArt.drawShadow(scaleX: frame.shadowScaleX * externalScaleX, opacity: frame.shadowOpacity, in: &gc)

			// Body + face transform around the feet (50, 92).
			gc.drawLayer { bodyGC in
				bodyGC.translateBy(x: 50, y: 92 + frame.bodyOffsetY - elevation)
				let totalRot = frame.rotationDegrees + externalTilt
				if totalRot != 0 {
					bodyGC.rotate(by: .degrees(totalRot))
				}
				bodyGC.scaleBy(x: frame.scaleX * externalScaleX, y: frame.scaleY * externalScaleY)
				bodyGC.translateBy(x: -50, y: -92)

				ZenArt.drawBody(lobeOffsets: frame.lobeOffsets, highlightOffset: frame.highlightOffset, in: &bodyGC)
				bodyGC.translateBy(x: frame.faceParallax.x, y: frame.faceParallax.y)
				ZenArt.drawFace(mood: mood, frame: frame, in: &bodyGC)
			}

			// Crisp pixel props around Zen (follows hop elevation without distorting pixels).
			gc.drawLayer { propGC in
				propGC.translateBy(x: 0, y: -elevation)
				ZenArt.drawProps(mood: mood, frame: frame, extra: extra, in: &propGC)
			}
		}
	}
}

/// Equatable snapshot of the visual properties rendered into `PerchedMascotView`'s cached Core Animation sprites.
private struct PerchedMascotSpec: Equatable {
	var mood: ZenMood
	var gaze: CGPoint
	var elevation: CGFloat
	var extra: ZenPropExtra
	var seed: UInt64
	var stageScale: CGFloat
	var stageBottomInset: CGFloat
	var externalTilt: Double
	var externalScaleX: CGFloat
	var externalScaleY: CGFloat

	/// Quantises continuous inputs (like cursor gaze) so tiny float jitter doesn't re-render sprites.
	var renderKey: RenderKey {
		RenderKey(
			mood: mood,
			gazeX: Int((gaze.x * 4).rounded()),
			gazeY: Int((gaze.y * 4).rounded()),
			elevation: Int(elevation.rounded()),
			extra: extra,
			stageScale: Int((stageScale * 100).rounded()),
			stageBottomInset: Int(stageBottomInset.rounded()),
			externalTilt: Int((externalTilt * 4).rounded()),
			externalScaleX: Int((externalScaleX * 100).rounded()),
			externalScaleY: Int((externalScaleY * 100).rounded()))
	}

	struct RenderKey: Equatable {
		var mood: ZenMood
		var gazeX: Int
		var gazeY: Int
		var elevation: Int
		var extra: ZenPropExtra
		var stageScale: Int
		var stageBottomInset: Int
		var externalTilt: Int
		var externalScaleX: Int
		var externalScaleY: Int
	}
}

/// Layer-backed `NSViewRepresentable` that rasterises Zen's static perched sprite once (plus half/closed blink frames
/// for blinking moods) and hands breathing, bob and blinking to Core Animation.
private struct PerchedMascotView: NSViewRepresentable {
	let spec: PerchedMascotSpec

	func makeNSView(context: Context) -> PerchedMascotNSView {
		let view = PerchedMascotNSView()
		view.apply(spec: spec)
		return view
	}

	func updateNSView(_ nsView: PerchedMascotNSView, context: Context) {
		nsView.apply(spec: spec)
	}

	func sizeThatFits(_ proposal: ProposedViewSize, nsView: PerchedMascotNSView, context: Context) -> CGSize? {
		proposal.replacingUnspecifiedDimensions()
	}
}

@MainActor private final class PerchedMascotNSView: NSView {
	private struct SpriteKey: Equatable {
		let render: PerchedMascotSpec.RenderKey
		let width: Int
		let height: Int
		let scale: Int
	}

	private let spriteLayer = CALayer()
	private var spec: PerchedMascotSpec?
	private var spriteKey: SpriteKey?
	private var blinkFrames: ZenIdleAnimation.BlinkFrames?
	private var isSeen = false
	private var occlusionObserver: NSObjectProtocol?
	private var motionObserver: NSObjectProtocol?
	private var alphaObservation: NSKeyValueObservation?

	override init(frame: NSRect) {
		super.init(frame: frame)
		wantsLayer = true
		layer?.backgroundColor = .clear
		spriteLayer.contentsGravity = .resizeAspect
		layer?.addSublayer(spriteLayer)
		motionObserver = NSWorkspace.shared.notificationCenter.addObserver(
			forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated { self?.syncAnimations() }
		}
	}

	required init?(coder: NSCoder) { nil }

	deinit {
		if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
		if let motionObserver { NSWorkspace.shared.notificationCenter.removeObserver(motionObserver) }
	}

	func apply(spec: PerchedMascotSpec) {
		let changed = self.spec?.renderKey != spec.renderKey || self.spec?.seed != spec.seed
		self.spec = spec
		if changed {
			refreshSpritesAndLayout()
		}
	}

	override func layout() {
		super.layout()
		refreshSpritesAndLayout()
	}

	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
		occlusionObserver = nil
		alphaObservation = nil
		guard let window else {
			isSeen = false
			syncAnimations()
			return
		}
		occlusionObserver = NotificationCenter.default.addObserver(
			forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated { self?.checkVisibility() }
		}
		alphaObservation = window.observe(\.alphaValue) { [weak self] _, _ in
			DispatchQueue.main.async { self?.checkVisibility() }
		}
		checkVisibility()
		refreshSpritesAndLayout()
	}

	private func checkVisibility() {
		let next =
			window.map {
				OnScreen.isSeen(
					isVisible: $0.isVisible, alpha: $0.alphaValue, isUncovered: $0.occlusionState.contains(.visible))
			} ?? false
		if next != isSeen {
			isSeen = next
			syncAnimations()
		}
	}

	private func refreshSpritesAndLayout() {
		guard let spec else { return }
		let size = bounds.size
		guard size.width > 0, size.height > 0 else { return }
		let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
		let minDim = min(size.width, size.height)
		let bodyDim = minDim / max(1, spec.stageScale)
		let feetFromBottom =
			spec.stageScale > 1
			? (spec.stageBottomInset + 0.08 * bodyDim) / size.height
			: ((size.height - bodyDim) / 2 + 0.08 * bodyDim) / size.height
		let anchorY = max(0, min(1, feetFromBottom))

		CATransaction.begin()
		CATransaction.setDisableActions(true)
		spriteLayer.anchorPoint = CGPoint(x: 0.5, y: anchorY)
		spriteLayer.bounds = CGRect(origin: .zero, size: size)
		spriteLayer.position = CGPoint(x: size.width * 0.5, y: size.height * anchorY)

		let key = SpriteKey(
			render: spec.renderKey, width: Int(ceil(size.width)), height: Int(ceil(size.height)),
			scale: Int((scale * 10).rounded()))
		if key != spriteKey {
			spriteKey = key
			let open = Self.renderSprite(spec: spec, size: size, scale: scale, blink: .open)
			spriteLayer.contents = open
			spriteLayer.contentsScale = scale
			if ZenBlink.blinkingMoods.contains(spec.mood), let open,
				let half = Self.renderSprite(spec: spec, size: size, scale: scale, blink: .half),
				let closed = Self.renderSprite(spec: spec, size: size, scale: scale, blink: .closed)
			{
				blinkFrames = ZenIdleAnimation.BlinkFrames(open: open, half: half, closed: closed)
			} else {
				blinkFrames = nil
			}
			// Re-apply blink animation when contents change.
			spriteLayer.removeAnimation(forKey: ZenIdleAnimation.blinkKey)
		}
		CATransaction.commit()
		syncAnimations()
	}

	private func syncAnimations() {
		guard isSeen, let spec else {
			ZenIdleAnimation.remove(from: spriteLayer)
			return
		}
		ZenIdleAnimation.apply(
			to: spriteLayer, blinkFrames: blinkFrames, seed: spec.seed, isReducedMotion: NotchMotion.isReduced)
	}

	private static func renderSprite(
		spec: PerchedMascotSpec, size: CGSize, scale: CGFloat, blink: ZenBlinkStage
	) -> CGImage? {
		let view = ZenMascotView(
			mood: spec.mood,
			isAnimating: false,
			gaze: spec.gaze,
			elevation: spec.elevation,
			extra: spec.extra,
			seed: spec.seed,
			frozenAt: 0,
			frozenMoodElapsed: 10,
			frozenBlink: blink,
			stageScale: spec.stageScale,
			stageBottomInset: spec.stageBottomInset,
			externalTilt: spec.externalTilt,
			externalScaleX: spec.externalScaleX,
			externalScaleY: spec.externalScaleY
		)
		.frame(width: size.width, height: size.height)
		let renderer = ImageRenderer(content: view)
		renderer.scale = scale
		return renderer.cgImage
	}
}

/// Non-publishing state held per `ZenMascotView` so 30fps updates happen inside `Canvas` with zero SwiftUI churn.
private final class MascotStateTracker {
	private var lastMood: ZenMood?
	private var moodChangedAt: Double = -100
	private var impulseAt: Double = -100
	private let smoother = ZenLevelSmoother()

	func moodChanged(to mood: ZenMood) {
		if lastMood != nil, lastMood != mood {
			moodChangedAt = Date.timeIntervalSinceReferenceDate
			smoother.reset()
		}
		lastMood = mood
	}

	func triggerImpulse() {
		impulseAt = Date.timeIntervalSinceReferenceDate
	}

	func smooth(raw: Float) -> Float {
		smoother.step(raw: raw)
	}

	func elapsedSinceMood(at t: Double) -> Double {
		return max(0, t - moodChangedAt)
	}

	func elapsedSinceImpulse(at t: Double) -> Double {
		max(0, t - impulseAt)
	}
}

enum ZenArt {
	static let lobes: [(CGFloat, CGFloat, CGFloat)] = [
		(50, 34, 22), (29, 47, 19), (71, 45, 20), (33, 70, 20), (65, 71, 21), (50, 56, 26),
	]
	static let ink = Color(red: 0.08, green: 0.10, blue: 0.20)
	static let blush = Color(red: 1.0, green: 0.44, blue: 0.71)
	static let sleepDim = Color(red: 0.55, green: 0.58, blue: 0.72)
	/// Sky → lilac → blush, the body gradient (also used by the UI for live moments like the waveform).
	static let gradient = Gradient(stops: [
		.init(color: Color(red: 0.79, green: 0.95, blue: 1.0), location: 0),
		.init(color: Color(red: 0.36, green: 0.80, blue: 0.98), location: 0.22),
		.init(color: Color(red: 0.50, green: 0.68, blue: 0.97), location: 0.5),
		.init(color: Color(red: 0.79, green: 0.64, blue: 0.94), location: 0.72),
		.init(color: Color(red: 1.0, green: 0.45, blue: 0.72), location: 1),
	])

	static func drawShadow(scaleX: CGFloat = 1, opacity: Double = 0.4, in gc: inout GraphicsContext) {
		let w = 60 * scaleX
		gc.fill(
			Path(ellipseIn: CGRect(x: 50 - w / 2, y: 91, width: w, height: 6)),
			with: .radialGradient(
				Gradient(colors: [Color(red: 0.6, green: 0.48, blue: 0.91).opacity(opacity), .clear]),
				center: CGPoint(x: 50, y: 94), startRadius: 0, endRadius: max(1, w / 2)))
	}

	static func drawBody(
		lobeOffsets: [CGPoint] = [], highlightOffset: CGPoint = .zero, in gc: inout GraphicsContext
	) {
		var cloud = Path()
		for (i, (x, y, r)) in lobes.enumerated() {
			let off = i < lobeOffsets.count ? lobeOffsets[i] : .zero
			cloud.addEllipse(in: CGRect(x: x + off.x - r, y: y + off.y - r, width: 2 * r, height: 2 * r))
		}
		gc.fill(
			cloud,
			with: .radialGradient(gradient, center: CGPoint(x: 38, y: 28), startRadius: 0, endRadius: 72))
		gc.fill(
			Path(
				ellipseIn: CGRect(
					x: 30 + highlightOffset.x, y: 11 + highlightOffset.y, width: 26, height: 26)),
			with: .radialGradient(
				Gradient(colors: [.white.opacity(0.75), .white.opacity(0)]),
				center: CGPoint(x: 43 + highlightOffset.x, y: 24 + highlightOffset.y),
				startRadius: 0, endRadius: 13))
	}

	// MARK: Face sprites (W = white, D = ink, P = blush, . = empty)

	static let eyes: [String: [String]] = [
		"awake": [".WWWW.", "WWWWWW", "WWDDDW", "WDDWDW", "WDDDDW", "WDDDDW", "WWDDWW", ".WWWW."],
		"listen": [".WWWW.", "WWDDWW", "WDWDDW", "WDDDDW", "WDDDDW", "WWDDWW", "WWWWWW", "WWWWWW", ".WWWW."],
		"think": [".WWWW.", "WWWDDW", "WWDWDD", "WWDDDD", "WWWDDW", "WWWWWW", "WWWWWW", ".WWWW."],
		"work": [".WWWW.", "WWWWWW", "WWDDWW", "WDDDDW", ".WDDW."],
		"sleep": ["......", "......", "......", "D....D", ".DDDD.", "......"],
		"happy": ["......", "..DD..", ".D..D.", "D....D", "......", "......"],
		"blush": ["......", "..DD..", ".D..D.", "D....D", "......", "......"],
		"error": ["D....D", ".D..D.", "..DD..", "..DD..", ".D..D.", "D....D"],
		"looking": [".WWWW.", "WWDDWW", "WDWDDW", "WDDDDW", "WDDDDW", "WWDDWW", "WWWWWW", "WWWWWW", ".WWWW."],
		"curious": [".WWWW.", "WWWWWW", "WWDDDW", "WDDWDW", "WDDDDW", "WDDDDW", "WWDDWW", ".WWWW."],
		"held": [".WWWW.", "WWDDWW", "WDWDDW", "WDDDDW", "WDDDDW", "WWDDWW", "WWWWWW", "WWWWWW", ".WWWW."],
		"small": [".WWW.", "WWDWW", "WDDDW", "WWDWW", ".WWW."],
		"closed": ["......", "......", "......", "......", "WWWWWW", ".DDDD.", "......", "......"],
	]
	static let unit: CGFloat = 3.2
	static let leftX: CGFloat = 27.6
	static let rightX: CGFloat = 53.2
	static let eyeY: CGFloat = 33

	static func isBlinking(t: Double, mood: ZenMood) -> Bool {
		ZenBlink.stage(at: t, mood: mood, seed: 1) != .open
	}

	static func drawFace(mood: ZenMood, frame: ZenFrame, in gc: inout GraphicsContext) {
		let x = (leftX, rightX)
		var y = eyeY

		// Blink frames take priority for blinking moods.
		if frame.blink != .open {
			let yy = mood == .work ? y + 3 : (mood == .speak ? y - 1 : y)
			let rows = frame.blink == .half ? ZenEyeGrid.halfBlink : (eyes["closed"] ?? [])
			sprite(rows: rows, at: CGPoint(x: x.0, y: yy), in: &gc)
			sprite(rows: rows, at: CGPoint(x: x.1, y: yy), in: &gc)
			drawMouth(frame.mouth, in: &gc)
			return
		}

		switch mood {
		case .confused:
			let leftEye = ZenEyeGrid.eye(tall: true, dx: -1, dy: 0)
			sprite(rows: leftEye, at: CGPoint(x: x.0 - 1, y: y - 2), in: &gc)
			sprite("small", at: CGPoint(x: x.1 + 2, y: y + 5), in: &gc)
			return
		case .speak:
			let eyeRows = ZenEyeGrid.eye(dx: frame.pupilDX, dy: frame.pupilDY)
			sprite(rows: eyeRows, at: CGPoint(x: x.0, y: y - 1), in: &gc)
			sprite(rows: eyeRows, at: CGPoint(x: x.1, y: y - 1), in: &gc)
			drawMouth(frame.mouth, in: &gc)
			return
		case .awake, .curious:
			let eyeRows = ZenEyeGrid.eye(dx: frame.pupilDX, dy: frame.pupilDY)
			sprite(rows: eyeRows, at: CGPoint(x: x.0, y: y), in: &gc)
			sprite(rows: eyeRows, at: CGPoint(x: x.1, y: y), in: &gc)
			return
		case .listen, .looking, .held:
			y -= 1
			let eyeRows = ZenEyeGrid.eye(tall: true, dx: frame.pupilDX, dy: frame.pupilDY)
			sprite(rows: eyeRows, at: CGPoint(x: x.0, y: y), in: &gc)
			sprite(rows: eyeRows, at: CGPoint(x: x.1, y: y), in: &gc)
			return
		case .think:
			let eyeRows = ZenEyeGrid.eye(dx: max(0, frame.pupilDX), dy: min(0, frame.pupilDY))
			sprite(rows: eyeRows, at: CGPoint(x: x.0, y: y), in: &gc)
			sprite(rows: eyeRows, at: CGPoint(x: x.1, y: y), in: &gc)
			return
		case .work:
			y += 5
			let eyeRows = ZenEyeGrid.eye(lid: true, dx: frame.pupilDX, dy: frame.pupilDY)
			sprite(rows: eyeRows, at: CGPoint(x: x.0, y: y), in: &gc)
			sprite(rows: eyeRows, at: CGPoint(x: x.1, y: y), in: &gc)
			return
		case .happy, .blush:
			sprite("happy", at: CGPoint(x: x.0, y: y), in: &gc)
			sprite("happy", at: CGPoint(x: x.1, y: y), in: &gc)
			let blushAlpha = mood == .blush ? 1.0 : (0.78 + 0.22 * sin(frame.time * 4.2))
			let rows = mood == .blush ? ["PPPP"] : ["PPP"]
			let leftBlushX: CGFloat = mood == .blush ? 20 : 22
			let rightBlushX: CGFloat = mood == .blush ? 67 : 69
			sprite(rows: rows, at: CGPoint(x: leftBlushX, y: 54), opacity: blushAlpha, in: &gc)
			sprite(rows: rows, at: CGPoint(x: rightBlushX, y: 54), opacity: blushAlpha, in: &gc)
			return
		case .sleep:
			sprite("sleep", at: CGPoint(x: x.0, y: y), in: &gc)
			sprite("sleep", at: CGPoint(x: x.1, y: y), in: &gc)
			drawMouth(frame.mouth, in: &gc)
			return
		case .error:
			sprite("error", at: CGPoint(x: x.0, y: y), in: &gc)
			sprite("error", at: CGPoint(x: x.1, y: y), in: &gc)
			return
		}
	}

	private static func drawMouth(_ stage: ZenMouthStage, in gc: inout GraphicsContext) {
		switch stage {
		case .none:
			return
		case .closed:
			sprite(rows: ["....", "DDDD", "...."], at: CGPoint(x: 43.6, y: 64), in: &gc)
		case .small:
			sprite(rows: [".DD.", ".DD."], at: CGPoint(x: 43.6, y: 65), in: &gc)
		case .medium:
			sprite(rows: [".DD.", "DDDD", ".DD."], at: CGPoint(x: 43.6, y: 64), in: &gc)
		case .wide:
			sprite(rows: [".DD.", "DDDD", "DDDD", ".DD."], at: CGPoint(x: 43.6, y: 63), in: &gc)
		case .yawn:
			sprite(rows: [".DD.", "DDDD", "DDDD", ".DD."], at: CGPoint(x: 43.6, y: 60), in: &gc)
		}
	}

	// MARK: Crisp pixel props around Zen

	private static let heartShape = [".X.X.", "XXXXX", "XXXXX", ".XXX.", "..X.."]
	private static let zShape = ["XXXX", "..X.", ".X..", "XXXX"]
	private static let qShape = [".XXX.", "X...X", "...X.", "..X..", ".....", "..X.."]
	private static let starShape = [".X.", "XXX", ".X."]

	static func drawProps(mood: ZenMood, frame: ZenFrame, extra: ZenPropExtra, in gc: inout GraphicsContext) {
		guard frame.detail != .mini else { return }
		let t = frame.time

		switch mood {
		case .sleep:
			let count = frame.detail == .stage ? 3 : 1
			for k in 0..<count {
				let u = (t * 0.38 + Double(k) / Double(max(1, count))).truncatingRemainder(dividingBy: 1)
				let alpha = sin(u * .pi) * 0.9
				let p: CGFloat = 1.15 + CGFloat(u) * 0.9
				let ox = 76 + CGFloat(u) * 14 + CGFloat(sin(u * 6)) * 1.5
				let oy = 25 - CGFloat(u) * 21
				drawPattern(zShape, at: CGPoint(x: ox, y: oy), pixel: p, color: sleepDim.opacity(alpha), in: &gc)
			}
		case .think:
			// Cycling 1 → 2 → 3 thought dots ascending to the top-right, readable on dark and light backgrounds.
			let phase = Int((t * 2.2).truncatingRemainder(dividingBy: 4))
			let shown = phase == 0 ? 3 : phase
			let dots: [(CGFloat, CGFloat, CGFloat)] = [(78, 22, 2.6), (84, 15, 3.1), (90, 8, 3.6)]
			for j in 0..<min(shown, dots.count) {
				let (dx, dy, s) = dots[j]
				gc.fill(Path(CGRect(x: dx, y: dy, width: s, height: s)), with: .color(ZenColor.lilac.opacity(0.95)))
			}
		case .listen:
			if frame.listenLevel > 0.06 {
				let colors = [ZenColor.sky, ZenColor.lilac, ZenColor.blush]
				let bars = frame.detail == .stage ? 3 : 2
				for side in [-1.0, 1.0] {
					for k in 0..<bars {
						let wave = abs(sin(t * 9.0 + Double(k) * 1.1 + (side > 0 ? 1.0 : 0.0)))
						let h = (3.5 + CGFloat(wave) * 11.0) * min(1, frame.listenLevel * 1.6)
						let x: CGFloat = side < 0 ? (6.5 - CGFloat(k) * 3.0) : (91.5 + CGFloat(k) * 3.0)
						let rect = CGRect(x: x, y: 48 - h / 2, width: 2.0, height: h)
						gc.fill(Path(rect), with: .color(colors[k % colors.count].opacity(0.9)))
					}
				}
			}
		case .work:
			if frame.detail == .stage {
				for k in 0..<5 {
					let step = Int(t * 7.5)
					let isLit = (step + k * 2) % 5 == 0
					let color = isLit ? ZenColor.amber : Color.white.opacity(0.22)
					gc.fill(
						Path(CGRect(x: 27 + CGFloat(k) * 10, y: 94, width: 6.5, height: 2.8)),
						with: .color(color))
				}
			}
		case .confused:
			if extra != .dizzyStars {
				let pulse = 0.5 + 0.5 * (0.5 + 0.5 * sin(t * 5.0))
				drawPattern(
					qShape, at: CGPoint(x: 82, y: 7), pixel: 2.0, color: ZenColor.amber.opacity(pulse), in: &gc)
			}
		case .looking:
			let pulse = 0.35 + 0.65 * (0.5 + 0.5 * sin(t * 5.0))
			drawPattern(starShape, at: CGPoint(x: 82, y: 12), pixel: 2.2, color: ZenColor.sky.opacity(pulse), in: &gc)
		case .happy, .blush:
			if frame.detail == .stage || extra == .hearts {
				drawHearts(time: t, count: mood == .blush ? 2 : 1, in: &gc)
			}
		case .awake, .speak, .error, .curious, .held:
			break
		}

		// Extra action overlays
		switch extra {
		case .none:
			break
		case .hearts:
			if mood != .happy && mood != .blush {
				drawHearts(time: t, count: 2, in: &gc)
			}
		case .dizzyStars:
			let colors = [ZenColor.amber, ZenColor.sky, ZenColor.blush]
			for i in 0..<3 {
				let angle = t * 4.5 + Double(i) * (2 * .pi / 3)
				let sx = 50 + CGFloat(cos(angle)) * 24 - 3
				let sy = 10 + CGFloat(sin(angle)) * 4.5 - 3
				drawPattern(starShape, at: CGPoint(x: sx, y: sy), pixel: 1.9, color: colors[i], in: &gc)
			}
		case .confetti:
			let colors = [ZenColor.sky, ZenColor.lilac, ZenColor.blush, ZenColor.amber, ZenColor.mint]
			for i in 0..<14 {
				let seed = Double(i) * 17.31
				let u = (t * 0.65 + (sin(seed) * 0.5 + 0.5)).truncatingRemainder(dividingBy: 1)
				let cx = 8 + CGFloat((sin(seed * 2.1) * 0.5 + 0.5)) * 84 + CGFloat(sin(u * 9 + seed)) * 3.5
				let cy = 2 + CGFloat(u) * 86
				let alpha = sin(u * .pi)
				let sz: CGFloat = i % 3 == 0 ? 3.2 : 2.4
				gc.fill(
					Path(CGRect(x: cx, y: cy, width: sz, height: sz)),
					with: .color(colors[i % colors.count].opacity(alpha)))
			}
		}
	}

	private static func drawHearts(time t: Double, count: Int, in gc: inout GraphicsContext) {
		let specs: [(CGFloat, Color, Double)] = [(10, blush, 0.0), (80, ZenColor.amber, 0.5)]
		for idx in 0..<min(count, specs.count) {
			let (baseX, color, offset) = specs[idx]
			let u = (t * 0.55 + offset).truncatingRemainder(dividingBy: 1)
			guard u < 0.88 else { continue }
			let alpha = sin((u / 0.88) * .pi)
			let hx = baseX + CGFloat(sin(u * 6.5)) * 2.5
			let hy = 34 - CGFloat(u) * 28
			drawPattern(heartShape, at: CGPoint(x: hx, y: hy), pixel: 1.8, color: color.opacity(alpha), in: &gc)
		}
	}

	private static func drawPattern(
		_ rows: [String], at origin: CGPoint, pixel: CGFloat, color: Color, in gc: inout GraphicsContext
	) {
		var path = Path()
		for (r, row) in rows.enumerated() {
			for (c, ch) in row.enumerated() where ch != "." {
				path.addRect(
					CGRect(
						x: origin.x + CGFloat(c) * pixel,
						y: origin.y + CGFloat(r) * pixel,
						width: pixel + 0.05,
						height: pixel + 0.05))
			}
		}
		gc.fill(path, with: .color(color))
	}

	private static func sprite(_ name: String, at origin: CGPoint, in gc: inout GraphicsContext) {
		sprite(rows: eyes[name] ?? [], at: origin, in: &gc)
	}

	private static func sprite(
		rows: [String], at origin: CGPoint, opacity: Double = 1, in gc: inout GraphicsContext
	) {
		var white = Path()
		var dark = Path()
		var pink = Path()
		for (r, row) in rows.enumerated() {
			for (c, ch) in row.enumerated() {
				let rect = CGRect(
					x: origin.x + CGFloat(c) * unit, y: origin.y + CGFloat(r) * unit, width: unit + 0.05,
					height: unit + 0.05)
				switch ch {
				case "W": white.addRect(rect)
				case "D": dark.addRect(rect)
				case "P": pink.addRect(rect)
				default: break
				}
			}
		}
		gc.fill(white, with: .color(.white.opacity(opacity)))
		gc.fill(dark, with: .color(ink.opacity(opacity)))
		gc.fill(pink, with: .color(blush.opacity(opacity)))
	}
}
