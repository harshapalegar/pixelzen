import CoreGraphics
import Foundation

/// Zen's mood: which pixel face and performance it wears.
enum ZenMood: String, CaseIterable, Equatable {
	case awake, sleep, listen, think, work, speak, happy, confused, error
	case looking, curious, blush, held
}

/// How much detail Zen draws at its current size so mini notch pills stay uncluttered while larger views shine.
enum ZenDetail: Equatable {
	case mini  // < 36 pt (resting pill, chat avatars)
	case standard  // 36...70 pt (HUD bar, expanded header)
	case stage  // > 70 pt (desktop pet, onboarding, license)

	static func tier(for size: CGFloat) -> ZenDetail {
		if size < 36 { return .mini }
		if size <= 70 { return .standard }
		return .stage
	}
}

/// Extra temporary props layered around Zen (triggered by pet actions or celebrations).
enum ZenPropExtra: Equatable {
	case none
	case dizzyStars
	case confetti
	case hearts
}

enum ZenBlinkStage: Equatable {
	case open, half, closed
}

enum ZenMouthStage: Equatable {
	case none, closed, small, medium, wide, yawn
}

/// Smooths raw mic/speaker amplitude so mouth and listen-pulse motion feel fluid rather than jittery.
final class ZenLevelSmoother {
	private(set) var value: Float = 0

	func step(raw: Float) -> Float {
		let clamped = max(0, min(1, raw))
		let rate: Float = clamped > value ? 0.55 : 0.22
		value += (clamped - value) * rate
		if value < 0.005 { value = 0 }
		return value
	}

	func reset() { value = 0 }
}

/// Deterministic per-instance blink generator: organic intervals, occasional double-blinks, never synced in unison.
enum ZenBlink {
	static let blinkingMoods: Set<ZenMood> = [.awake, .listen, .speak, .work, .curious, .looking]

	static func stage(at t: Double, mood: ZenMood, seed: UInt64) -> ZenBlinkStage {
		guard blinkingMoods.contains(mood) else { return .open }
		let period = 4.2
		let phaseOffset = hash01(0x517C_C1B7_2722_0A95, seed: seed)
		let shifted = t / period + phaseOffset
		let slot = Int64(floor(shifted))
		let localSec = (shifted - Double(slot)) * period
		let start1 = 0.55 + hash01(UInt64(bitPattern: slot), seed: seed) * 2.55
		if let s = blinkFrame(elapsed: localSec - start1) { return s }
		// ~18% of blinks follow up with a quick natural double-blink.
		let doubleRoll = hash01(UInt64(bitPattern: slot) ^ 0x9E37_79B9_7F4A_7C15, seed: seed)
		if doubleRoll < 0.18, let s = blinkFrame(elapsed: localSec - (start1 + 0.26)) { return s }
		return .open
	}

	private static func blinkFrame(elapsed: Double) -> ZenBlinkStage? {
		guard elapsed >= 0, elapsed < 0.14 else { return nil }
		if elapsed < 0.03 || elapsed >= 0.11 { return .half }
		return .closed
	}

	/// Fast deterministic hash mapped to [0, 1).
	static func hash01(_ n: UInt64, seed: UInt64) -> Double {
		var x = n ^ (seed &* 0x9E37_79B9_7F4A_7C15)
		x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
		x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
		x = x ^ (x >> 31)
		return Double(x & 0x001F_FFFF_FFFF_FFFF) / Double(1 << 53)
	}
}

/// Parametric pixel eye generator: moves the pupil and catchlight inside the white sclera.
enum ZenEyeGrid {
	/// Builds one 6-wide pixel eye (height 8 standard, 9 tall) with pupil offset clamped to [-1, 1].
	static func eye(tall: Bool = false, lid: Bool = false, dx: Int = 0, dy: Int = 0) -> [String] {
		let clampedDX = max(-1, min(1, dx))
		let clampedDY = max(-1, min(1, dy))
		let height = tall ? 9 : 8
		var grid = Array(repeating: Array(repeating: Character("."), count: 6), count: height)
		// Rounded white sclera
		for r in 0..<height {
			for c in 0..<6 {
				let isCorner = (r == 0 || r == height - 1) && (c == 0 || c == 5)
				if !isCorner { grid[r][c] = "W" }
			}
		}
		// 4×4 (or 4×5 tall) pupil inside the sclera
		let pupilH = tall ? 5 : 4
		let pupilCol = 1 + clampedDX
		let pupilRow = max(1, min(height - pupilH - 1, (tall ? 1 : 2) + clampedDY))
		for r in 0..<pupilH {
			for c in 0..<4 {
				let isCorner = (r == 0 || r == pupilH - 1) && (c == 0 || c == 3)
				if !isCorner {
					let rr = pupilRow + r
					let cc = pupilCol + c
					if rr >= 0, rr < height, cc >= 0, cc < 6 { grid[rr][cc] = "D" }
				}
			}
		}
		// 1px catchlight glint inside upper-right of pupil
		let glintR = pupilRow + 1
		let glintC = min(4, pupilCol + 2)
		if glintR >= 0, glintR < height, glintC >= 0, glintC < 6 {
			grid[glintR][glintC] = "W"
		}
		// Focused half-lid for .work: trim the top rows so the eye looks intently concentrated.
		if lid {
			return Array(grid.dropFirst(2).prefix(5)).map { String($0) }
		}
		return grid.map { String($0) }
	}

	/// Half-closed transition frame of a blink.
	static let halfBlink: [String] = [
		"......", "......", "......", ".DDDD.", "WDDDDW", "WWDDWW", ".WWWW.", "......",
	]
}

/// Complete deterministic per-frame rig output consumed by `ZenArt` and tested directly by `ZenRigTests`.
struct ZenFrame: Equatable {
	var scaleX: CGFloat
	var scaleY: CGFloat
	var rotationDegrees: Double
	var bodyOffsetY: CGFloat
	var shadowScaleX: CGFloat
	var shadowOpacity: Double
	var lobeOffsets: [CGPoint]
	var highlightOffset: CGPoint
	var faceParallax: CGPoint
	var pupilDX: Int
	var pupilDY: Int
	var blink: ZenBlinkStage
	var mouth: ZenMouthStage
	var listenLevel: CGFloat
	var detail: ZenDetail
	var moodElapsed: Double
	var time: Double
}

/// Pure procedural animation rig for Zen. Given timestamps, mood, audio level, gaze and elevation, produces
/// a `ZenFrame` with living eyes, organic blinks, lip-sync, squash-and-stretch, secondary cloud motion and shadow.
enum ZenRig {
	static let gazeSuppressedMoods: Set<ZenMood> = [.sleep, .error, .happy, .blush]

	static func mouth(for level: Float, mood: ZenMood, moodElapsed: Double, isAnimating: Bool) -> ZenMouthStage {
		if mood == .sleep, isAnimating, moodElapsed >= 0, moodElapsed < 0.9 { return .yawn }
		guard mood == .speak else { return .none }
		let clamped = max(0, min(1, level))
		if clamped < 0.04 { return .closed }
		if clamped < 0.18 { return .small }
		if clamped < 0.42 { return .medium }
		return .wide
	}

	/// Damped elastic squash-and-stretch impulse triggered on mood change or tactile boop/landing.
	static func squashImpulse(elapsed dt: Double, amplitude: CGFloat = 0.09) -> (sx: CGFloat, sy: CGFloat) {
		guard dt >= 0, dt < 0.65 else { return (1, 1) }
		let wave = CGFloat(exp(-8.5 * dt) * sin(18.0 * dt))
		let sx = 1 + amplitude * wave
		let sy = 1 / max(0.75, sx)
		return (sx, sy)
	}

	static func evaluate(
		time t: Double,
		mood: ZenMood,
		moodElapsed: Double = 10,
		impulseElapsed: Double = 10,
		impulseAmplitude: CGFloat = 0.12,
		level: Float = 0,
		gaze: CGPoint = .zero,
		elevation: CGFloat = 0,
		canvasSize: CGFloat = 88,
		seed: UInt64 = 1,
		isAnimating: Bool = true,
		blinkOverride: ZenBlinkStage? = nil
	) -> ZenFrame {
		let detail = ZenDetail.tier(for: canvasSize)
		let clampedLevel = max(0, min(1, level))
		let activeMoodElapsed = isAnimating ? max(0, moodElapsed) : 10
		let mouthStage = mouth(for: clampedLevel, mood: mood, moodElapsed: activeMoodElapsed, isAnimating: isAnimating)

		// Gaze & living pupil tracking (suppressed when asleep/blushing/happy/error)
		let allowsGaze = !gazeSuppressedMoods.contains(mood)
		var effGaze = allowsGaze ? gaze : .zero
		if isAnimating, allowsGaze, abs(gaze.x) < 0.05, abs(gaze.y) < 0.05 {
			effGaze = autonomousGaze(time: t, mood: mood, seed: seed)
		}
		let pupilDX = Int(max(-1, min(1, (effGaze.x / 1.1).rounded())))
		let pupilDY = Int(max(-1, min(1, (effGaze.y / 1.1).rounded())))
		let faceParallax =
			allowsGaze
			? CGPoint(
				x: max(-1.6, min(1.6, effGaze.x * 0.42)),
				y: max(-1.2, min(1.2, effGaze.y * 0.36)))
			: .zero

		let blink: ZenBlinkStage =
			blinkOverride ?? (isAnimating ? ZenBlink.stage(at: t, mood: mood, seed: seed) : .open)

		guard isAnimating else {
			let shadow = shadowMetrics(elevation: max(0, elevation), scaleX: 1)
			return ZenFrame(
				scaleX: mood == .held ? 0.94 : 1,
				scaleY: mood == .held ? 1.07 : 1,
				rotationDegrees: mood == .curious ? 4 : 0,
				bodyOffsetY: 0,
				shadowScaleX: shadow.scaleX,
				shadowOpacity: shadow.opacity,
				lobeOffsets: Array(repeating: .zero, count: 6),
				highlightOffset: .zero,
				faceParallax: faceParallax,
				pupilDX: pupilDX,
				pupilDY: pupilDY,
				blink: blink,
				mouth: mouthStage,
				listenLevel: mood == .listen ? CGFloat(clampedLevel) : 0,
				detail: detail,
				moodElapsed: activeMoodElapsed,
				time: t)
		}

		// Breathing rate & amplitude per mood
		let breathSpeed: Double
		let breathAmp: Double
		switch mood {
		case .sleep: (breathSpeed, breathAmp) = (0.95, 0.024)
		case .work, .think, .looking: (breathSpeed, breathAmp) = (2.4, 0.017)
		case .listen: (breathSpeed, breathAmp) = (2.1, 0.016)
		case .happy, .blush: (breathSpeed, breathAmp) = (2.2, 0.018)
		case .awake, .speak, .confused, .error, .curious, .held: (breathSpeed, breathAmp) = (1.3, 0.015)
		}
		let breath = CGFloat(sin(t * breathSpeed) * breathAmp)
		var sx: CGFloat = 1 + breath
		var sy: CGFloat = 1 - breath

		// Mic-reactive swell when listening
		let listenBoost: CGFloat = mood == .listen ? CGFloat(clampedLevel) * 0.045 : 0
		sx += listenBoost
		sy += listenBoost * 0.7

		// Mood-specific body motion
		var rot: Double = 0
		var offsetY: CGFloat = 0
		switch mood {
		case .happy, .blush:
			let hop = max(0, sin(t * 4.4))
			offsetY = -CGFloat(hop * hop) * (detail == .mini ? 1.2 : 3.2)
			sx += CGFloat(1 - hop) * 0.018
			sy -= CGFloat(1 - hop) * 0.018
		case .think:
			rot = -2.4 * sin(t * 1.4)
		case .work:
			let tap = max(0, sin(t * 9.5))
			sx += CGFloat(tap) * 0.015
			sy -= CGFloat(tap) * 0.015
			rot = 1.2 * sin(t * 4.75)
		case .speak:
			let peak = CGFloat(clampedLevel)
			offsetY = -peak * 1.6
			sx += peak * 0.014
			sy += peak * 0.012
		case .confused:
			rot = 6.0 * sin(t * 2.2)
		case .curious:
			rot = 4.5 + 1.2 * sin(t * 1.8)
		case .error:
			if activeMoodElapsed < 0.65 {
				rot = 5.5 * exp(-5.0 * activeMoodElapsed) * sin(38.0 * activeMoodElapsed)
			}
		case .sleep:
			rot = 1.6 * sin(t * 0.65)
			if mouthStage == .yawn {
				let u = sin(activeMoodElapsed / 0.9 * .pi)
				sx *= 1 - CGFloat(u) * 0.035
				sy *= 1 + CGFloat(u) * 0.055
			}
		case .held:
			sx *= 0.94
			sy *= 1.07
			rot = 2.0 * sin(t * 3.0)
		case .awake, .listen, .looking:
			break
		}

		// Mood-change elastic pop + tactile impulse (boop / landing squash)
		let moodPop = squashImpulse(elapsed: activeMoodElapsed, amplitude: 0.085)
		let hitPop = squashImpulse(elapsed: impulseElapsed, amplitude: impulseAmplitude)
		sx *= moodPop.sx * hitPop.sx
		sy *= moodPop.sy * hitPop.sy

		// Secondary lobe micro-motion (slight phase lag on outer cloud puffs)
		let lobePhases: [Double] = [0.0, 0.7, 1.3, 2.0, 2.6, 0.3]
		let lobeAmp: CGFloat = detail == .mini ? 0.25 : 0.65
		let lobeOffsets = lobePhases.enumerated().map { index, phase -> CGPoint in
			let wave = CGFloat(sin(t * breathSpeed * 1.15 + phase))
			let xSign: CGFloat = index == 1 || index == 3 ? -1 : (index == 2 || index == 4 ? 1 : 0)
			return CGPoint(x: xSign * wave * lobeAmp * 0.6, y: wave * lobeAmp)
		}
		let highlightOffset = CGPoint(x: CGFloat(sin(t * 0.9)) * 0.7, y: CGFloat(cos(t * 0.9)) * 0.5)

		let totalLift = max(0, elevation) + max(0, -offsetY)
		let shadow = shadowMetrics(elevation: totalLift, scaleX: sx)

		return ZenFrame(
			scaleX: sx,
			scaleY: sy,
			rotationDegrees: rot,
			bodyOffsetY: offsetY,
			shadowScaleX: shadow.scaleX,
			shadowOpacity: shadow.opacity,
			lobeOffsets: lobeOffsets,
			highlightOffset: highlightOffset,
			faceParallax: faceParallax,
			pupilDX: pupilDX,
			pupilDY: pupilDY,
			blink: blink,
			mouth: mouthStage,
			listenLevel: mood == .listen ? CGFloat(clampedLevel) : 0,
			detail: detail,
			moodElapsed: activeMoodElapsed,
			time: t)
	}

	private static func shadowMetrics(elevation: CGFloat, scaleX: CGFloat) -> (scaleX: CGFloat, opacity: Double) {
		let liftFactor = max(0.38, 1 - elevation / 55)
		return (scaleX: scaleX * liftFactor, opacity: Double(0.42 * liftFactor))
	}

	/// Gentle autonomous micro-saccades when no cursor gaze is driving Zen's eyes.
	private static func autonomousGaze(time t: Double, mood: ZenMood, seed: UInt64) -> CGPoint {
		switch mood {
		case .think:
			return CGPoint(x: 1.4, y: -1.3)
		case .work:
			// Reading/coding scan: sweeps smoothly left to right, then snaps back.
			let cycle = (t * 0.75).truncatingRemainder(dividingBy: 1)
			let x: CGFloat = cycle < 0.75 ? -1.4 + CGFloat(cycle / 0.75) * 2.8 : -1.4
			return CGPoint(x: x, y: 0.4)
		case .looking:
			// Curious screen inspection: glances across all quadrants.
			return CGPoint(x: CGFloat(sin(t * 1.9)) * 1.5, y: CGFloat(cos(t * 1.3)) * 1.2)
		case .awake:
			let slot = Int64(floor(t / 3.4))
			let r = ZenBlink.hash01(UInt64(bitPattern: slot) ^ 0xA24B_AED4_963E_E407, seed: seed)
			if r < 0.16 { return CGPoint(x: -1.4, y: 0) }
			if r < 0.32 { return CGPoint(x: 1.4, y: 0) }
			if r < 0.40 { return CGPoint(x: 0, y: -1.1) }
			return .zero
		case .listen, .speak, .curious, .confused, .held, .sleep, .happy, .blush, .error:
			return .zero
		}
	}
}
