import CoreGraphics
import Foundation

// Pure timeline and geometry for "Show Zen" flames (docs/zen/SHOW-ME-PLAN.md §9b).
// All coordinates are global screen points with a top-left origin, matching `ShowOverlay`, `RingLayout`, and
// `FlightDisplay`. Every frame at any time `t` is deterministic and testable without windows or timers.

/// Lifecycle phase of a `FlameTimeline` at a sampled instant.
enum FlamePhase: Equatable, Sendable {
	case igniting
	case held
	case snapped
	case off
	case closing
	case sparking
	case cancelling
	case finished
}

/// One pixel-art flame sprite positioned around the pointer or snapped control ring.
struct FlameSprite: Equatable, Sendable {
	let index: Int
	/// Centre of the sprite in global top-left screen points.
	let position: CGPoint
	let size: CGSize
	/// Clockwise rotation in radians (0 = upright; leans inward during `.sent` close).
	let rotation: CGFloat
	let scale: CGFloat
	let alpha: CGFloat
	/// 3-frame flicker index (0, 1, or 2), updated at 10 fps while held.
	let frameIndex: Int
	/// 0 = full fire palette, 1 = grey and still (`.off`).
	let greyAmount: CGFloat

	/// Conservative axis-aligned bounding box that encloses this sprite at any rotation.
	var bounds: CGRect {
		let halfW = (size.width * scale) / 2
		let halfH = (size.height * scale) / 2
		let reach =
			rotation == 0
			? CGSize(width: halfW, height: halfH)
			: CGSize(
				width: hypot(halfW, halfH), height: hypot(halfW, halfH))
		return CGRect(
			x: position.x - reach.width, y: position.y - reach.height,
			width: reach.width * 2, height: reach.height * 2)
	}
}

/// One single-pixel ember drifting up and out during ignite or snap.
struct FlameEmber: Equatable, Sendable {
	let position: CGPoint
	let size: CGFloat
	let alpha: CGFloat
	/// 0 = ember red, 0.5 = Zen orange, 1 = pale yellow.
	let warmth: CGFloat

	var bounds: CGRect {
		CGRect(x: position.x - size / 2, y: position.y - size / 2, width: size, height: size)
	}
}

/// A bright pixel spark (at the pointer on ignite, or flying from the ring to the notch on `.sent`).
struct FlameSpark: Equatable, Sendable {
	let position: CGPoint
	let size: CGFloat
	let alpha: CGFloat
	/// Recent points along the spark's path, newest first, for a tiny pixel trail.
	let trail: [CGPoint]

	var bounds: CGRect {
		var box = CGRect(x: position.x - size / 2, y: position.y - size / 2, width: size, height: size)
		for point in trail {
			box = box.union(CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
		}
		return box
	}
}

/// One grey smoke pixel puffing outward and fading on `.cancelled`.
struct FlameSmoke: Equatable, Sendable {
	let position: CGPoint
	let size: CGFloat
	let alpha: CGFloat

	var bounds: CGRect {
		CGRect(x: position.x - size / 2, y: position.y - size / 2, width: size, height: size)
	}
}

/// One complete rendered frame of the flames overlay at time `t`.
struct FlameFrame: Equatable, Sendable {
	let phase: FlamePhase
	let isComplete: Bool
	let isReducedMotion: Bool
	let pointer: CGPoint
	/// Current ring outline rect (44×44 circle around `pointer`, or `RingLayout.ringRect` when snapped).
	let ringRect: CGRect
	let cornerRadius: CGFloat
	/// Solid ring stroke alpha (plain ring in Reduce Motion, subtle warm trace while snapped, solid close ring on send).
	let ringStrokeAlpha: CGFloat
	let ringStrokeWidth: CGFloat
	/// Brief bright flash alpha as the flames close into a solid ring on `.sent`.
	let flashAlpha: CGFloat
	/// 0 = fiery, 1 = grey/still (`.off`).
	let greyAmount: CGFloat
	let flames: [FlameSprite]
	let embers: [FlameEmber]
	let igniteSpark: FlameSpark?
	let spark: FlameSpark?
	let smoke: [FlameSmoke]
	let caption: String?
	let captionRect: CGRect?
	let captionSide: RingCaptionSide?
	/// Tight panel frame in global top-left screen points containing every visible element.
	let panelFrame: CGRect
}

/// Pure, deterministic timeline for "Show Zen" flames (ignite, follow, snap, unsnap, grey, release, cancel).
struct FlameTimeline: Equatable, Sendable {
	// MARK: - Constants (docs/zen/SHOW-ME-PLAN.md §9b)

	static let flameCount = 12
	static let circleDiameter: CGFloat = 44
	static var circleRadius: CGFloat { circleDiameter / 2 }
	static let flameSize = CGSize(width: 12, height: 15)
	static let emberSize: CGFloat = 4
	static let smokeCount = 6
	static let smokeSize: CGFloat = 5
	static let igniteSparkSize: CGFloat = 12
	static let releaseSparkSize: CGFloat = 11

	static let igniteDuration: TimeInterval = 0.320
	static let igniteStagger: TimeInterval = 0.015
	static let flickerFPS: Double = 10
	static let snapDuration: TimeInterval = 0.140
	static let unsnapDuration: TimeInterval = 0.100
	static let greyDuration: TimeInterval = 0.100
	static let releaseCloseDuration: TimeInterval = 0.220
	static let releaseSparkDuration: TimeInterval = 0.380
	static var releaseTotalDuration: TimeInterval { releaseCloseDuration + releaseSparkDuration }
	static let cancelDuration: TimeInterval = 0.180
	static let reducedMotionFadeDuration: TimeInterval = 0.120

	static let maxCirclePanelSide: CGFloat = 160
	static let panelPadding: CGFloat = 4
	private static let timeEpsilon: TimeInterval = 1e-9

	// MARK: - Internal state

	private enum Target: Equatable, Sendable {
		case circle
		case control(controlFrame: CGRect, ringRect: CGRect, shape: RingShape, label: String, captionSize: CGSize)
		case off(reason: String, captionSize: CGSize)
	}

	private struct Morph: Equatable, Sendable {
		let startedAt: TimeInterval
		let duration: TimeInterval
		let fromPositions: [CGPoint]
		let fromRect: CGRect
		let fromRadius: CGFloat
	}

	private struct EmberSeed: Equatable, Sendable {
		let startedAt: TimeInterval
		let duration: TimeInterval
		/// Anchor in world points when `followsPointer` is false, or offset from `pointer` when true.
		let origin: CGPoint
		let velocity: CGVector
		let upwardLift: CGFloat
		let warmth: CGFloat
		let followsPointer: Bool
	}

	private struct EndedState: Equatable, Sendable {
		let ending: ShowEnding
		let startedAt: TimeInterval
		let ringRect: CGRect
		let cornerRadius: CGFloat
		let flamePositions: [CGPoint]
		let flameFrames: [Int]
		let greyAmount: CGFloat
		let sparkStart: CGPoint
		let sparkControl: CGPoint
		let sparkEnd: CGPoint
		let smokeOrigins: [CGPoint]
		let smokeDirections: [CGVector]
	}

	let startTime: TimeInterval
	let displays: [FlightDisplay]
	let reduceMotion: Bool
	let flamesEnabled: Bool

	private(set) var pointer: CGPoint
	private var target: Target = .circle
	private var morph: Morph?
	private var greyFrom: CGFloat = 0
	private var greyTo: CGFloat = 0
	private var greyChangedAt: TimeInterval
	private var frozenFlickerTick: Int?
	private var emberSeeds: [EmberSeed] = []
	private var ended: EndedState?

	/// True when the plain 2 pt ring should be used instead of pixel flames (Reduce Motion or Flames setting off).
	var usesPlainRing: Bool { reduceMotion || !flamesEnabled }

	/// Whether an ending (`sent` or `cancelled`) has already been triggered.
	var isEnded: Bool { ended != nil }

	/// Current caption text, if any.
	var currentCaption: String? {
		switch target {
		case .circle: return nil
		case .control(_, _, _, let label, _): return label.isEmpty ? nil : label
		case .off(let reason, _): return reason.isEmpty ? nil : reason
		}
	}

	init(
		origin pointer: CGPoint,
		at startTime: TimeInterval = 0,
		displays: [FlightDisplay] = [],
		reduceMotion: Bool = false,
		flamesEnabled: Bool = true
	) {
		self.startTime = startTime
		self.displays = displays
		self.reduceMotion = reduceMotion
		self.flamesEnabled = flamesEnabled
		self.pointer = pointer
		self.greyChangedAt = startTime
		if !reduceMotion && flamesEnabled {
			self.emberSeeds = Self.makeIgniteEmbers(at: startTime)
		}
	}

	// MARK: - Events

	/// Moves the pointer immediately (zero lag for circle / `.area` / `.off`; snapped controls stay anchored).
	mutating func follow(pointer newPointer: CGPoint, at _: TimeInterval) {
		guard ended == nil else { return }
		pointer = newPointer
	}

	/// Updates what the pointer rests on (snapping to a control, returning to `.area`, or going `.off`).
	mutating func point(at thing: ShownThing, at t: TimeInterval, captionSize: CGSize = .zero) {
		guard ended == nil else { return }
		let now = max(startTime, t)
		let currentGrey = currentGreyAmount(at: now)
		let previousTarget = target
		let plain = usesPlainRing
		let current = plain ? nil : activeGeometry(at: now)

		switch thing {
		case .control(let frame, let kind, let label):
			let shape = RingShape.forKind(kind)
			let ring = RingLayout.ringRect(for: frame)
			let nextTarget = Target.control(
				controlFrame: frame, ringRect: ring, shape: shape, label: label, captionSize: captionSize)
			if !plain, nextTarget != previousTarget, let current {
				morph = Morph(
					startedAt: now, duration: Self.snapDuration, fromPositions: current.positions,
					fromRect: current.ringRect, fromRadius: current.cornerRadius)
				emberSeeds.removeAll { now - $0.startedAt >= $0.duration }
				emberSeeds.append(contentsOf: Self.makeCornerEmbers(around: ring, at: now))
			}
			target = nextTarget
			updateGrey(to: 0, from: currentGrey, at: now)
			frozenFlickerTick = nil

		case .area:
			if !plain, case .control = previousTarget, let current {
				morph = Morph(
					startedAt: now, duration: Self.unsnapDuration, fromPositions: current.positions,
					fromRect: current.ringRect, fromRadius: current.cornerRadius)
			}
			target = .circle
			updateGrey(to: 0, from: currentGrey, at: now)
			frozenFlickerTick = nil

		case .off(let reason):
			if !plain, case .control = previousTarget, let current {
				morph = Morph(
					startedAt: now, duration: Self.unsnapDuration, fromPositions: current.positions,
					fromRect: current.ringRect, fromRadius: current.cornerRadius)
			}
			target = .off(reason: reason, captionSize: captionSize)
			updateGrey(to: 1, from: currentGrey, at: now)
			if !plain, frozenFlickerTick == nil {
				frozenFlickerTick = Self.flickerTick(elapsed: now - startTime)
			}
			emberSeeds.removeAll()
		}
	}

	/// Begins the closing animation (`.sent` ring close + flash + spark to notch, or `.cancelled` 6 smoke pixels).
	/// Subsequent calls after the first `end` are ignored.
	mutating func end(_ ending: ShowEnding, at t: TimeInterval) {
		guard ended == nil else { return }
		let now = max(startTime, t)
		let grey = currentGreyAmount(at: now)
		if usesPlainRing {
			let plain = plainTargetGeometry()
			ended = EndedState(
				ending: ending, startedAt: now, ringRect: plain.ringRect, cornerRadius: plain.cornerRadius,
				flamePositions: [], flameFrames: [], greyAmount: grey,
				sparkStart: .zero, sparkControl: .zero, sparkEnd: .zero,
				smokeOrigins: [], smokeDirections: [])
			return
		}
		let current = activeGeometry(at: now)
		let tick = frozenFlickerTick ?? Self.flickerTick(elapsed: now - startTime)
		let frames = (0..<Self.flameCount).map { Self.flickerFrame(flame: $0, tick: tick) }

		let ringCenter = CGPoint(x: current.ringRect.midX, y: current.ringRect.midY)
		let sparkStart = CGPoint(x: current.ringRect.midX, y: current.ringRect.minY)
		let sparkEnd = Self.notchTarget(for: ringCenter, displays: displays)
		let sparkControl = Self.sparkControlPoint(from: sparkStart, to: sparkEnd)

		let smokeRing = Self.evenlySpacedPoints(
			count: Self.smokeCount, around: current.ringRect, cornerRadius: current.cornerRadius)
		let smokeOrigins = smokeRing.map(\.point)
		let smokeDirections = smokeRing.map(\.normal)

		ended = EndedState(
			ending: ending, startedAt: now, ringRect: current.ringRect, cornerRadius: current.cornerRadius,
			flamePositions: current.positions, flameFrames: frames, greyAmount: grey,
			sparkStart: sparkStart, sparkControl: sparkControl, sparkEnd: sparkEnd,
			smokeOrigins: smokeOrigins, smokeDirections: smokeDirections)
	}

	// MARK: - Frame evaluation

	/// Samples the complete visual state at time `t`.
	func frame(at t: TimeInterval) -> FlameFrame {
		let now = max(startTime, t)
		if usesPlainRing {
			return plainRingFrame(at: now)
		}
		if let ended {
			return endedFrame(ended, at: now)
		}
		return activeFlameFrame(at: now)
	}

	/// Returns true if continuous frame stepping is needed at time `t` (false once complete, or when a plain ring
	/// has finished fading in and is idle).
	func needsAnimation(at t: TimeInterval) -> Bool {
		let now = max(startTime, t)
		if let ended {
			let elapsed = now - ended.startedAt
			if usesPlainRing {
				return elapsed + Self.timeEpsilon < Self.reducedMotionFadeDuration
			}
			switch ended.ending {
			case .sent: return elapsed + Self.timeEpsilon < Self.releaseTotalDuration
			case .cancelled: return elapsed + Self.timeEpsilon < Self.cancelDuration
			}
		}
		if usesPlainRing {
			let fadeIn = (now - startTime) < Self.reducedMotionFadeDuration
			let greying = greyFrom != greyTo && (now - greyChangedAt) < Self.greyDuration
			return fadeIn || greying
		}
		// Flames stay still once `.off` has finished its grey transition and any unsnap morph.
		if case .off = target {
			let morphing = morph.map { (now - $0.startedAt) < $0.duration } ?? false
			let greying = greyFrom != greyTo && (now - greyChangedAt) < Self.greyDuration
			return morphing || greying
		}
		return true
	}

	/// True when moving the pointer from `previous` to `next` changes what is drawn (false when the pointer didn't
	/// move, or while snapped to a control where the ring stays anchored).
	func needsRenderForPointerMove(from previous: CGPoint, to next: CGPoint, at t: TimeInterval) -> Bool {
		guard ended == nil, previous != next else { return false }
		if case .control = target {
			if usesPlainRing { return false }
			let now = max(startTime, t)
			return emberSeeds.contains {
				$0.followsPointer && now >= $0.startedAt && (now - $0.startedAt) < $0.duration
			}
		}
		return true
	}

	/// True when the timeline is in steady `.held` / `.snapped` flicker (not igniting, morphing, or ending),
	/// so the renderer can cap updates to 10 fps for low CPU.
	func isSteadyFlicker(at t: TimeInterval) -> Bool {
		guard !usesPlainRing, ended == nil else { return false }
		let now = max(startTime, t)
		if (now - startTime) < Self.igniteDuration { return false }
		if let morph, (now - morph.startedAt) < morph.duration { return false }
		if greyFrom != greyTo, (now - greyChangedAt) < Self.greyDuration { return false }
		if emberSeeds.contains(where: { now >= $0.startedAt && (now - $0.startedAt) < $0.duration }) { return false }
		if case .off = target { return false }
		return true
	}

	// MARK: - Active flames frame

	private func activeFlameFrame(at now: TimeInterval) -> FlameFrame {
		let elapsed = now - startTime
		let geom = activeGeometry(at: now)
		let grey = currentGreyAmount(at: now)
		let tick = frozenFlickerTick ?? Self.flickerTick(elapsed: elapsed)

		let phase: FlamePhase
		if case .off = target {
			phase = .off
		} else if case .control = target {
			phase = .snapped
		} else if elapsed + Self.timeEpsilon < Self.igniteDuration {
			phase = .igniting
		} else {
			phase = .held
		}

		let flames: [FlameSprite] = (0..<Self.flameCount).map { k in
			let pos = geom.positions[k]
			let scale: CGFloat
			let alpha: CGFloat
			if elapsed + Self.timeEpsilon < Self.igniteDuration {
				let land = Self.igniteLandingTime(for: k)
				let u = CGFloat(min(1, max(0, elapsed / land)))
				scale = 0.45 + 0.55 * Self.easeOutQuad(u)
				alpha = min(1, 0.35 + 0.65 * Self.easeOutQuad(min(1, u * 1.4)))
			} else {
				scale = 1
				alpha = 1
			}
			return FlameSprite(
				index: k, position: pos, size: Self.flameSize, rotation: 0, scale: scale, alpha: alpha,
				frameIndex: Self.flickerFrame(flame: k, tick: tick), greyAmount: grey)
		}

		let embers = activeEmbers(at: now, grey: grey)

		// Brief spark at the pointer as the flames burst outward (0..120 ms).
		let igniteSpark: FlameSpark?
		if elapsed < 0.120 {
			let u = CGFloat(elapsed / 0.120)
			igniteSpark = FlameSpark(
				position: pointer, size: Self.igniteSparkSize * (1 - 0.35 * u), alpha: 1 - u, trail: [])
		} else {
			igniteSpark = nil
		}

		// Subtle warm underlay trace when snapped so large controls read as a continuous ring.
		let ringStrokeAlpha: CGFloat
		if case .control = target {
			if let morph {
				let u = CGFloat(min(1, max(0, (now - morph.startedAt) / morph.duration)))
				ringStrokeAlpha = 0.68 * Self.easeOutCubic(u)
			} else {
				ringStrokeAlpha = 0.68
			}
		} else {
			ringStrokeAlpha = 0
		}

		let captionPlacement = placeCaption(ringRect: geom.ringRect)
		let panel = computePanelFrame(
			ringRect: geom.ringRect, flames: flames, embers: embers, igniteSpark: igniteSpark,
			spark: nil, smoke: [], captionRect: captionPlacement?.rect)

		return FlameFrame(
			phase: phase, isComplete: false, isReducedMotion: false, pointer: pointer,
			ringRect: geom.ringRect, cornerRadius: geom.cornerRadius, ringStrokeAlpha: ringStrokeAlpha,
			ringStrokeWidth: 2, flashAlpha: 0, greyAmount: grey, flames: flames, embers: embers,
			igniteSpark: igniteSpark, spark: nil, smoke: [],
			caption: captionPlacement?.text, captionRect: captionPlacement?.rect,
			captionSide: captionPlacement?.side, panelFrame: panel)
	}

	// MARK: - Ended frames (`.sent` and `.cancelled`)

	private func endedFrame(_ state: EndedState, at now: TimeInterval) -> FlameFrame {
		let elapsed = max(0, now - state.startedAt)
		switch state.ending {
		case .sent:
			return sentFrame(state, elapsed: elapsed)
		case .cancelled:
			return cancelledFrame(state, elapsed: elapsed)
		}
	}

	private func sentFrame(_ state: EndedState, elapsed: TimeInterval) -> FlameFrame {
		let closeDur = Self.releaseCloseDuration
		let totalDur = Self.releaseTotalDuration

		if elapsed + Self.timeEpsilon >= totalDur {
			let endRect = CGRect(x: state.sparkEnd.x - 16, y: state.sparkEnd.y - 16, width: 32, height: 32)
			return FlameFrame(
				phase: .finished, isComplete: true, isReducedMotion: false, pointer: pointer,
				ringRect: state.ringRect, cornerRadius: state.cornerRadius, ringStrokeAlpha: 0,
				ringStrokeWidth: 2.5, flashAlpha: 0, greyAmount: state.greyAmount, flames: [], embers: [],
				igniteSpark: nil, spark: nil, smoke: [], caption: nil, captionRect: nil, captionSide: nil,
				panelFrame: endRect)
		}

		// Sub-phase 1: flames lean inward and shrink onto the ring, then one bright flash (0..220 ms).
		if elapsed + Self.timeEpsilon < closeDur {
			let u = CGFloat(elapsed / closeDur)
			let eased = Self.easeInOutQuad(u)
			let ringPoints = Self.evenlySpacedPoints(
				count: Self.flameCount, around: state.ringRect, cornerRadius: state.cornerRadius)
			let ringCenter = CGPoint(x: state.ringRect.midX, y: state.ringRect.midY)

			let flames: [FlameSprite] = (0..<Self.flameCount).map { k in
				let startPos = state.flamePositions[k]
				let targetPos = ringPoints[k].point
				// Pull onto the exact ring perimeter (and slightly inward as they shrink into it).
				let pos = Self.lerp(startPos, targetPos, t: eased)
				let dx = ringCenter.x - pos.x
				let dy = ringCenter.y - pos.y
				// Sprite points straight up (0, -1); rotate toward the ring centre.
				let inwardAngle = atan2(dx, -dy)
				let lean = inwardAngle * min(1, eased * 1.15)
				let scale = max(0.15, 1 - 0.85 * eased)
				let alpha = max(0, 1 - pow(eased, 1.8))
				return FlameSprite(
					index: k, position: pos, size: Self.flameSize, rotation: lean, scale: scale,
					alpha: alpha, frameIndex: state.flameFrames[k], greyAmount: state.greyAmount)
			}

			// Solid ring fades in as flames collapse; bright flash peaks right as they arrive (~200–220 ms).
			let ringAlpha = min(1, 0.25 + 0.75 * eased)
			let flashStart: CGFloat = 0.65
			let flashAlpha: CGFloat =
				u >= flashStart ? sin(((u - flashStart) / (1 - flashStart)) * (.pi / 2)) : 0

			let panel = computePanelFrame(
				ringRect: state.ringRect, flames: flames, embers: [], igniteSpark: nil, spark: nil,
				smoke: [], captionRect: nil)

			return FlameFrame(
				phase: .closing, isComplete: false, isReducedMotion: false, pointer: pointer,
				ringRect: state.ringRect, cornerRadius: state.cornerRadius, ringStrokeAlpha: ringAlpha,
				ringStrokeWidth: 2.5 + 1.0 * flashAlpha, flashAlpha: flashAlpha, greyAmount: state.greyAmount,
				flames: flames, embers: [], igniteSpark: nil, spark: nil, smoke: [], caption: nil,
				captionRect: nil, captionSide: nil, panelFrame: panel)
		}

		// Sub-phase 2: single spark flies from the ring to the notch (220..600 ms).
		let sparkElapsed = max(0, elapsed - closeDur)
		let u = CGFloat(min(1, sparkElapsed / Self.releaseSparkDuration))
		let s = Self.easeInOutCubic(u)
		let sparkPos = Self.quadBezier(state.sparkStart, state.sparkControl, state.sparkEnd, t: s)

		var trail: [CGPoint] = []
		for step in 1...3 {
			let backU = max(0, u - CGFloat(step) * 0.045)
			let backS = Self.easeInOutCubic(backU)
			trail.append(Self.quadBezier(state.sparkStart, state.sparkControl, state.sparkEnd, t: backS))
		}
		// Keep bright until the very end when the notch catches it.
		let sparkAlpha: CGFloat = u > 0.88 ? max(0, (1 - u) / 0.12) : 1
		let spark = FlameSpark(
			position: sparkPos, size: Self.releaseSparkSize * (1 - 0.25 * u), alpha: sparkAlpha, trail: trail)
		let panel = spark.bounds.insetBy(dx: -12, dy: -12).integral

		return FlameFrame(
			phase: .sparking, isComplete: false, isReducedMotion: false, pointer: pointer,
			ringRect: state.ringRect, cornerRadius: state.cornerRadius, ringStrokeAlpha: 0,
			ringStrokeWidth: 2.5, flashAlpha: 0, greyAmount: state.greyAmount, flames: [], embers: [],
			igniteSpark: nil, spark: spark, smoke: [], caption: nil, captionRect: nil, captionSide: nil,
			panelFrame: panel)
	}

	private func cancelledFrame(_ state: EndedState, elapsed: TimeInterval) -> FlameFrame {
		let isComplete = elapsed + Self.timeEpsilon >= Self.cancelDuration
		let u = CGFloat(min(1, elapsed / Self.cancelDuration))
		let eased = Self.easeOutCubic(u)

		let smoke: [FlameSmoke] = (0..<Self.smokeCount).map { i in
			let origin = state.smokeOrigins[i]
			let dir = state.smokeDirections[i]
			let radialTravel: CGFloat = 11 * eased
			let upwardTravel: CGFloat = -9 * eased
			let pos = CGPoint(
				x: origin.x + dir.dx * radialTravel,
				y: origin.y + dir.dy * radialTravel + upwardTravel)
			let alpha: CGFloat = isComplete ? 0 : max(0, 0.88 * (1 - u))
			let size = Self.smokeSize + 2.5 * eased
			return FlameSmoke(position: pos, size: size, alpha: alpha)
		}

		let panel = computePanelFrame(
			ringRect: state.ringRect, flames: [], embers: [], igniteSpark: nil, spark: nil,
			smoke: smoke, captionRect: nil)

		return FlameFrame(
			phase: isComplete ? .finished : .cancelling, isComplete: isComplete, isReducedMotion: false,
			pointer: pointer, ringRect: state.ringRect, cornerRadius: state.cornerRadius,
			ringStrokeAlpha: 0, ringStrokeWidth: 2, flashAlpha: 0, greyAmount: 1, flames: [], embers: [],
			igniteSpark: nil, spark: nil, smoke: smoke, caption: nil, captionRect: nil, captionSide: nil,
			panelFrame: panel)
	}

	// MARK: - Reduce Motion / plain ring frame

	private func plainRingFrame(at now: TimeInterval) -> FlameFrame {
		let fadeDur = Self.reducedMotionFadeDuration
		if let ended {
			let elapsed = max(0, now - ended.startedAt)
			let isComplete = elapsed + Self.timeEpsilon >= fadeDur
			let alpha: CGFloat = isComplete ? 0 : max(0, 1 - CGFloat(elapsed / fadeDur))
			let panel = ended.ringRect.insetBy(dx: -6, dy: -6).integral
			return FlameFrame(
				phase: isComplete ? .finished : (ended.ending == .sent ? .closing : .cancelling),
				isComplete: isComplete, isReducedMotion: true, pointer: pointer,
				ringRect: ended.ringRect, cornerRadius: ended.cornerRadius, ringStrokeAlpha: alpha,
				ringStrokeWidth: 2, flashAlpha: 0, greyAmount: ended.greyAmount, flames: [], embers: [],
				igniteSpark: nil, spark: nil, smoke: [], caption: nil, captionRect: nil, captionSide: nil,
				panelFrame: panel)
		}

		let elapsed = now - startTime
		let fadeIn = CGFloat(min(1, elapsed / fadeDur))
		let geom = plainTargetGeometry()
		let grey = currentGreyAmount(at: now)
		let phase: FlamePhase =
			switch target {
			case .circle: elapsed < fadeDur ? .igniting : .held
			case .control: .snapped
			case .off: .off
			}
		let captionPlacement = placeCaption(ringRect: geom.ringRect)
		let panel = computePanelFrame(
			ringRect: geom.ringRect, flames: [], embers: [], igniteSpark: nil, spark: nil, smoke: [],
			captionRect: captionPlacement?.rect)
		return FlameFrame(
			phase: phase, isComplete: false, isReducedMotion: true, pointer: pointer,
			ringRect: geom.ringRect, cornerRadius: geom.cornerRadius, ringStrokeAlpha: fadeIn,
			ringStrokeWidth: 2, flashAlpha: 0, greyAmount: grey, flames: [], embers: [],
			igniteSpark: nil, spark: nil, smoke: [],
			caption: captionPlacement?.text, captionRect: captionPlacement?.rect,
			captionSide: captionPlacement?.side, panelFrame: panel)
	}

	// MARK: - Geometry helpers

	private struct RingGeometry {
		let ringRect: CGRect
		let cornerRadius: CGFloat
		let positions: [CGPoint]
	}

	/// Target ring rect and corner radius without allocating per-flame perimeter samples (used by plain-ring mode).
	private func plainTargetGeometry() -> (ringRect: CGRect, cornerRadius: CGFloat) {
		switch target {
		case .circle, .off:
			let r = Self.circleRadius
			let rect = CGRect(x: pointer.x - r, y: pointer.y - r, width: r * 2, height: r * 2)
			return (rect, r)
		case .control(_, let ringRect, let shape, _, _):
			return (ringRect, RingLayout.cornerRadius(for: shape, in: ringRect))
		}
	}

	/// Target circle or snapped control ring at the current `pointer`.
	private func targetGeometry() -> RingGeometry {
		switch target {
		case .circle, .off:
			let r = Self.circleRadius
			let rect = CGRect(x: pointer.x - r, y: pointer.y - r, width: r * 2, height: r * 2)
			let pts = Self.circlePoints(center: pointer, radius: r, count: Self.flameCount)
			return RingGeometry(ringRect: rect, cornerRadius: r, positions: pts)

		case .control(_, let ringRect, let shape, _, _):
			let radius = RingLayout.cornerRadius(for: shape, in: ringRect)
			let pts = Self.evenlySpacedPoints(count: Self.flameCount, around: ringRect, cornerRadius: radius).map(
				\.point)
			return RingGeometry(ringRect: ringRect, cornerRadius: radius, positions: pts)
		}
	}

	/// Active ring rect, corner radius, and 12 flame positions at time `now` (accounting for ignite burst & morph).
	private func activeGeometry(at now: TimeInterval) -> RingGeometry {
		let dest = targetGeometry()

		// Morph between circle and snapped control (or between two controls).
		if let morph {
			let elapsed = now - morph.startedAt
			if elapsed < morph.duration {
				let u = CGFloat(max(0, elapsed / morph.duration))
				let eased = Self.easeOutCubic(u)
				let rect = Self.lerpRect(morph.fromRect, dest.ringRect, t: eased)
				let radius = morph.fromRadius + (dest.cornerRadius - morph.fromRadius) * eased
				let positions = (0..<Self.flameCount).map { k in
					Self.lerp(morph.fromPositions[k], dest.positions[k], t: eased)
				}
				return RingGeometry(ringRect: rect, cornerRadius: radius, positions: positions)
			}
		}

		// Ignite burst: all flames start at `pointer` at t = 0 and land clockwise on the 44 pt circle,
		// staggered by 15 ms so flame 11 lands at 320 ms.
		let elapsed = now - startTime
		if case .circle = target, elapsed + Self.timeEpsilon < Self.igniteDuration {
			let positions = (0..<Self.flameCount).map { k -> CGPoint in
				let land = Self.igniteLandingTime(for: k)
				let u = CGFloat(min(1, max(0, elapsed / land)))
				let eased = Self.easeOutQuad(u)
				return Self.lerp(pointer, dest.positions[k], t: eased)
			}
			return RingGeometry(ringRect: dest.ringRect, cornerRadius: dest.cornerRadius, positions: positions)
		}

		return dest
	}

	/// Time (in seconds from `startTime`) at which flame `index` (0..<12, clockwise) lands on the 44 pt circle.
	/// Flame 0 lands at 155 ms; each subsequent flame lands 15 ms later; flame 11 lands at 320 ms.
	static func igniteLandingTime(for index: Int) -> TimeInterval {
		let clamped = min(max(0, index), flameCount - 1)
		return igniteDuration - Double(flameCount - 1 - clamped) * igniteStagger
	}

	private func currentGreyAmount(at now: TimeInterval) -> CGFloat {
		guard greyFrom != greyTo else { return greyTo }
		let u = CGFloat(min(1, max(0, (now - greyChangedAt) / Self.greyDuration)))
		return greyFrom + (greyTo - greyFrom) * Self.easeOutCubic(u)
	}

	private mutating func updateGrey(to newValue: CGFloat, from current: CGFloat, at now: TimeInterval) {
		greyFrom = current
		greyTo = newValue
		greyChangedAt = now
	}

	private func activeEmbers(at now: TimeInterval, grey: CGFloat) -> [FlameEmber] {
		guard grey < 0.9 else { return [] }
		var result: [FlameEmber] = []
		for seed in emberSeeds {
			let elapsed = now - seed.startedAt
			guard elapsed >= 0, elapsed < seed.duration else { continue }
			let u = CGFloat(elapsed / seed.duration)
			let eased = Self.easeOutCubic(u)
			let base =
				seed.followsPointer
				? CGPoint(x: pointer.x + seed.origin.x, y: pointer.y + seed.origin.y)
				: seed.origin
			let pos = CGPoint(
				x: base.x + seed.velocity.dx * eased,
				y: base.y + seed.velocity.dy * eased - seed.upwardLift * u * u)
			let fade = (1 - u) * (1 - grey)
			result.append(FlameEmber(position: pos, size: Self.emberSize, alpha: fade, warmth: seed.warmth))
		}
		return result
	}

	private func placeCaption(ringRect: CGRect) -> (text: String, rect: CGRect?, side: RingCaptionSide?)? {
		let text: String
		let size: CGSize
		let controlFrame: CGRect
		switch target {
		case .circle:
			return nil
		case .control(let control, _, _, let label, let captionSize):
			guard !label.isEmpty else { return nil }
			text = label
			size = captionSize
			controlFrame = control
		case .off(let reason, let captionSize):
			guard !reason.isEmpty else { return nil }
			text = reason
			size = captionSize
			controlFrame = ringRect
		}
		guard size.width > 0, size.height > 0 else { return (text, nil, nil) }
		let display =
			FlightDisplay.holding(ringRect, in: displays)?.visibleFrame
			?? CGRect(x: ringRect.midX - 720, y: ringRect.midY - 450, width: 1440, height: 900)
		// Offset the caption slightly past the flames around the ring so flames never collide with the pill.
		let expandedControl = controlFrame.insetBy(dx: -8, dy: -8)
		let layout = RingLayout.place(
			controlFrame: expandedControl, shape: .rounded(radius: 6), captionSize: size, in: display)
		return (text, layout.captionRect, layout.captionSide)
	}

	private func computePanelFrame(
		ringRect: CGRect, flames: [FlameSprite], embers: [FlameEmber], igniteSpark: FlameSpark?,
		spark: FlameSpark?, smoke: [FlameSmoke], captionRect: CGRect?
	) -> CGRect {
		var box = ringRect.insetBy(dx: -4, dy: -4)
		for flame in flames { box = box.union(flame.bounds) }
		for ember in embers { box = box.union(ember.bounds) }
		if let igniteSpark { box = box.union(igniteSpark.bounds) }
		if let spark { box = box.union(spark.bounds) }
		for puff in smoke { box = box.union(puff.bounds) }
		if let captionRect { box = box.union(captionRect.insetBy(dx: -2, dy: -2)) }
		return box.insetBy(dx: -Self.panelPadding, dy: -Self.panelPadding).integral
	}

	// MARK: - Circle & rounded-rect perimeter parameterization

	/// `count` points evenly spaced clockwise around a circle starting at 12 o'clock (top).
	static func circlePoints(center: CGPoint, radius: CGFloat, count: Int) -> [CGPoint] {
		guard count > 0 else { return [] }
		return (0..<count).map { k in
			let angle = -.pi / 2 + (2 * .pi * CGFloat(k)) / CGFloat(count)
			return CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
		}
	}

	/// Total arc length of a rounded rectangle's perimeter.
	static func roundedRectPerimeter(_ rect: CGRect, cornerRadius: CGFloat) -> CGFloat {
		let r = min(max(0, cornerRadius), min(rect.width, rect.height) / 2)
		let straightH = max(0, rect.width - 2 * r)
		let straightV = max(0, rect.height - 2 * r)
		return 2 * straightH + 2 * straightV + 2 * .pi * r
	}

	/// Point and outward unit normal at arc length `distance` clockwise from top-centre `(rect.midX, rect.minY)`.
	static func pointOnRoundedRect(
		_ rect: CGRect, cornerRadius: CGFloat, atArcLength distance: CGFloat
	) -> (point: CGPoint, normal: CGVector) {
		let r = min(max(0, cornerRadius), min(rect.width, rect.height) / 2)
		let lh = max(0, rect.width - 2 * r)
		let lv = max(0, rect.height - 2 * r)
		let lc = (.pi / 2) * r
		let perimeter = 2 * lh + 2 * lv + 2 * .pi * r
		guard perimeter > 0 else {
			return (CGPoint(x: rect.midX, y: rect.midY), CGVector(dx: 0, dy: -1))
		}
		var s = distance.truncatingRemainder(dividingBy: perimeter)
		if s < 0 { s += perimeter }

		let halfTop = lh / 2
		// 1. Top-right straight segment: (midX, minY) -> (maxX - r, minY)
		if s <= halfTop {
			return (CGPoint(x: rect.midX + s, y: rect.minY), CGVector(dx: 0, dy: -1))
		}
		s -= halfTop
		// 2. Top-right corner arc: centre (maxX - r, minY + r), angle -pi/2 -> 0
		if s <= lc, r > 0 {
			let angle = -.pi / 2 + s / r
			return (
				CGPoint(x: rect.maxX - r + cos(angle) * r, y: rect.minY + r + sin(angle) * r),
				CGVector(dx: cos(angle), dy: sin(angle))
			)
		}
		s -= lc
		// 3. Right straight segment: (maxX, minY + r) -> (maxX, maxY - r)
		if s <= lv {
			return (CGPoint(x: rect.maxX, y: rect.minY + r + s), CGVector(dx: 1, dy: 0))
		}
		s -= lv
		// 4. Bottom-right corner arc: centre (maxX - r, maxY - r), angle 0 -> pi/2
		if s <= lc, r > 0 {
			let angle = s / r
			return (
				CGPoint(x: rect.maxX - r + cos(angle) * r, y: rect.maxY - r + sin(angle) * r),
				CGVector(dx: cos(angle), dy: sin(angle))
			)
		}
		s -= lc
		// 5. Bottom straight segment: (maxX - r, maxY) -> (minX + r, maxY)
		if s <= lh {
			return (CGPoint(x: rect.maxX - r - s, y: rect.maxY), CGVector(dx: 0, dy: 1))
		}
		s -= lh
		// 6. Bottom-left corner arc: centre (minX + r, maxY - r), angle pi/2 -> pi
		if s <= lc, r > 0 {
			let angle = .pi / 2 + s / r
			return (
				CGPoint(x: rect.minX + r + cos(angle) * r, y: rect.maxY - r + sin(angle) * r),
				CGVector(dx: cos(angle), dy: sin(angle))
			)
		}
		s -= lc
		// 7. Left straight segment: (minX, maxY - r) -> (minX, minY + r)
		if s <= lv {
			return (CGPoint(x: rect.minX, y: rect.maxY - r - s), CGVector(dx: -1, dy: 0))
		}
		s -= lv
		// 8. Top-left corner arc: centre (minX + r, minY + r), angle pi -> 3pi/2
		if s <= lc, r > 0 {
			let angle = .pi + s / r
			return (
				CGPoint(x: rect.minX + r + cos(angle) * r, y: rect.minY + r + sin(angle) * r),
				CGVector(dx: cos(angle), dy: sin(angle))
			)
		}
		s -= lc
		// 9. Top-left straight segment: (minX + r, minY) -> (midX, minY)
		return (CGPoint(x: rect.minX + r + min(s, halfTop), y: rect.minY), CGVector(dx: 0, dy: -1))
	}

	/// `count` points evenly spaced by arc length clockwise around a rounded rect starting at top-centre.
	static func evenlySpacedPoints(
		count: Int, around rect: CGRect, cornerRadius: CGFloat
	) -> [(point: CGPoint, normal: CGVector)] {
		guard count > 0 else { return [] }
		let perimeter = roundedRectPerimeter(rect, cornerRadius: cornerRadius)
		return (0..<count).map { k in
			let s = perimeter * CGFloat(k) / CGFloat(count)
			return pointOnRoundedRect(rect, cornerRadius: cornerRadius, atArcLength: s)
		}
	}

	// MARK: - Release spark path & notch lookup

	/// The notch centre the release spark flies to: the pointer's display's notch when it has a hardware notch,
	/// else the main display's notch (matching `FlightPath.start(on:displays:)`).
	static func notchTarget(for point: CGPoint, displays: [FlightDisplay]) -> CGPoint {
		let probe = CGRect(origin: point, size: .zero)
		guard let current = FlightDisplay.holding(probe, in: displays) else {
			return CGPoint(x: point.x, y: 12)
		}
		let source = current.hasNotch ? current : (displays.first(where: \.isMain) ?? current)
		return CGPoint(x: source.notch.midX, y: source.notch.midY)
	}

	private static func sparkControlPoint(from start: CGPoint, to end: CGPoint) -> CGPoint {
		let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
		let dx = end.x - start.x
		let dy = end.y - start.y
		let dist = hypot(dx, dy)
		guard dist > 1 else { return mid }
		// Gentle arc: lean slightly upward/sideways so the spark feels alive rather than robotic.
		let lift = min(56, dist * 0.14)
		let normalX = -dy / dist
		let normalY = dx / dist
		// Prefer bowing upward (negative y in top-left coords) or gently outward when mostly vertical.
		let sign: CGFloat = normalY <= 0 ? 1 : -1
		return CGPoint(x: mid.x + normalX * sign * lift, y: mid.y + normalY * sign * lift)
	}

	// MARK: - 10 fps shuffled flicker schedule

	static func flickerTick(elapsed: TimeInterval) -> Int {
		max(0, Int(floor(elapsed * flickerFPS)))
	}

	/// Deterministic 3-frame flicker index for `flame` (`0..<12`) on `tick`.
	/// Every flame changes frame on every 10 fps tick (never repeating consecutively), visits all 3 frames,
	/// and no two cyclic neighbours match on the same tick more than a third of the time.
	static func flickerFrame(flame: Int, tick: Int) -> Int {
		let k = ((flame % flameCount) + flameCount) % flameCount
		let n = ((tick % flickerTable.count) + flickerTable.count) % flickerTable.count
		return flickerTable[n][k]
	}

	/// Precomputed 60-tick (6 s) shuffled flicker table:
	/// - `table[n][k] != table[n - 1][k]` for every `n` including wrap-around (`table[59][k] != table[0][k]`).
	/// - Neighbour collision rate is strictly under 1/6 (well below 1/3).
	private static let flickerTable: [[Int]] = {
		let ticks = 60
		let count = flameCount
		var table: [[Int]] = []
		table.reserveCapacity(ticks)
		// Initial tick: valid 3-colouring with no adjacent equals (including 11 and 0).
		let initial = [0, 1, 2, 0, 2, 1, 0, 1, 2, 1, 0, 2]
		table.append(initial)

		var state: UInt64 = 0x5EED_F1A3_0009_B012
		func nextRand() -> UInt64 {
			state &+= 0x9E37_79B9_7F4A_7C15
			var z = state
			z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
			z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
			return z ^ (z >> 31)
		}

		for n in 1..<ticks {
			let prev = table[n - 1]
			var row = [Int](repeating: 0, count: count)
			let isLast = (n == ticks - 1)
			for k in 0..<count {
				// Must differ from previous tick (and from tick 0 on the wrap-around tick).
				var allowed = [0, 1, 2].filter { value in
					if value == prev[k] { return false }
					if isLast && value == initial[k] { return false }
					return true
				}
				if allowed.isEmpty {
					allowed = [0, 1, 2].filter { $0 != prev[k] }
				}
				// Prefer a value that differs from the left neighbour (and right neighbour 0 on k == count - 1).
				var preferred = allowed.filter { value in
					if k > 0 && value == row[k - 1] { return false }
					if k == count - 1 && value == row[0] { return false }
					return true
				}
				if preferred.isEmpty && k == count - 1 {
					preferred = allowed.filter { $0 != row[k - 1] }
				}
				let pool = preferred.isEmpty ? allowed : preferred
				row[k] = pool[Int(nextRand() % UInt64(pool.count))]
			}
			table.append(row)
		}
		return table
	}()

	// MARK: - Ember bursts

	/// 5 single-pixel embers drifting up and out during ignite, strictly staying inside the 160×160 circle panel.
	private static func makeIgniteEmbers(at startTime: TimeInterval) -> [EmberSeed] {
		let specs:
			[(
				delay: TimeInterval, duration: TimeInterval, angleDeg: CGFloat, radial: CGFloat, lift: CGFloat,
				warmth: CGFloat
			)] = [
				(0.02, 0.34, -145, 24, 18, 1.0),
				(0.04, 0.36, -60, 26, 20, 0.7),
				(0.06, 0.32, 25, 24, 16, 0.4),
				(0.09, 0.34, 150, 22, 18, 0.85),
				(0.11, 0.30, -105, 22, 22, 0.55),
			]
		return specs.map { spec in
			let rad = spec.angleDeg * .pi / 180
			let startR: CGFloat = 14
			let origin = CGPoint(x: cos(rad) * startR, y: sin(rad) * startR)
			let velocity = CGVector(dx: cos(rad) * spec.radial, dy: sin(rad) * spec.radial)
			return EmberSeed(
				startedAt: startTime + spec.delay, duration: spec.duration, origin: origin,
				velocity: velocity, upwardLift: spec.lift, warmth: spec.warmth, followsPointer: true)
		}
	}

	/// Small burst of 3 embers from the corners of a newly snapped control ring (within +24 pt margin).
	private static func makeCornerEmbers(around ring: CGRect, at now: TimeInterval) -> [EmberSeed] {
		let corners: [(CGPoint, CGVector, CGFloat)] = [
			(CGPoint(x: ring.minX + 2, y: ring.minY + 2), CGVector(dx: -8, dy: -6), 0.9),
			(CGPoint(x: ring.maxX - 2, y: ring.minY + 2), CGVector(dx: 8, dy: -7), 0.6),
			(CGPoint(x: ring.maxX - 2, y: ring.maxY - 2), CGVector(dx: 7, dy: 5), 0.35),
		]
		return corners.enumerated().map { idx, item in
			EmberSeed(
				startedAt: now + Double(idx) * 0.015, duration: 0.24, origin: item.0,
				velocity: item.1, upwardLift: 6, warmth: item.2, followsPointer: false)
		}
	}

	// MARK: - Math

	private static func easeOutQuad(_ t: CGFloat) -> CGFloat {
		let u = 1 - min(1, max(0, t))
		return 1 - u * u
	}

	private static func easeOutCubic(_ t: CGFloat) -> CGFloat {
		let u = 1 - min(1, max(0, t))
		return 1 - u * u * u
	}

	private static func easeInOutQuad(_ t: CGFloat) -> CGFloat {
		let u = min(1, max(0, t))
		return u < 0.5 ? 2 * u * u : 1 - pow(-2 * u + 2, 2) / 2
	}

	private static func easeInOutCubic(_ t: CGFloat) -> CGFloat {
		let u = min(1, max(0, t))
		return u < 0.5 ? 4 * u * u * u : 1 - pow(-2 * u + 2, 3) / 2
	}

	private static func lerp(_ a: CGPoint, _ b: CGPoint, t: CGFloat) -> CGPoint {
		CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
	}

	private static func lerpRect(_ a: CGRect, _ b: CGRect, t: CGFloat) -> CGRect {
		CGRect(
			x: a.minX + (b.minX - a.minX) * t,
			y: a.minY + (b.minY - a.minY) * t,
			width: a.width + (b.width - a.width) * t,
			height: a.height + (b.height - a.height) * t)
	}

	private static func quadBezier(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, t: CGFloat) -> CGPoint {
		let mt = 1 - t
		return CGPoint(
			x: mt * mt * p0.x + 2 * mt * t * p1.x + t * t * p2.x,
			y: mt * mt * p0.y + 2 * mt * t * p1.y + t * t * p2.y)
	}
}
