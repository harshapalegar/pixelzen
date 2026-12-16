import CoreGraphics
import Foundation
import QuartzCore
import Testing

@testable import PixelZen

@Suite struct ZenRigTests {
	@Test func allMoodsEvaluateWithFiniteValues() {
		for mood in ZenMood.allCases {
			let frame = ZenRig.evaluate(
				time: 1.25, mood: mood, moodElapsed: 0.3, level: 0.5, gaze: CGPoint(x: 1, y: -1),
				elevation: 4, canvasSize: 88, seed: 42, isAnimating: true)
			#expect(frame.scaleX.isFinite && frame.scaleX > 0.5 && frame.scaleX < 1.5, "\(mood)")
			#expect(frame.scaleY.isFinite && frame.scaleY > 0.5 && frame.scaleY < 1.5, "\(mood)")
			#expect(frame.rotationDegrees.isFinite, "\(mood)")
			#expect(frame.lobeOffsets.count == 6, "\(mood)")
		}
	}

	@Test func livingEyesClampPupilAndSuppressGazeWhenAsleepOrHappy() {
		let extreme = ZenRig.evaluate(
			time: 0.5, mood: .awake, gaze: CGPoint(x: 1e20, y: -1e20), isAnimating: false)
		#expect(extreme.pupilDX == 1)
		#expect(extreme.pupilDY == -1)
		#expect(abs(extreme.faceParallax.x) <= 1.6)
		#expect(abs(extreme.faceParallax.y) <= 1.2)

		let grid = ZenEyeGrid.eye(tall: false, dx: 99, dy: -99)
		#expect(grid.count == 8)
		#expect(Set(grid.map(\.count)) == [6])
		#expect(grid.joined().contains("D"))
		#expect(grid.joined().contains("W"))

		for mood in [ZenMood.sleep, .error, .happy, .blush] {
			let frame = ZenRig.evaluate(
				time: 0.5, mood: mood, gaze: CGPoint(x: 2.5, y: 2.0), isAnimating: true)
			#expect(frame.pupilDX == 0 && frame.pupilDY == 0, "\(mood) suppresses pupil gaze")
			#expect(frame.faceParallax == .zero, "\(mood) suppresses face parallax")
		}
	}

	@Test func organicBlinkingVariesBySeedAndRespectsMoods() {
		// Distinct seeds should not blink at the exact same timestamps across a 20s scan.
		var seed1Blinks = 0
		var seed2Blinks = 0
		var differed = false
		var t = 0.0
		while t < 20.0 {
			let b1 = ZenBlink.stage(at: t, mood: .awake, seed: 11)
			let b2 = ZenBlink.stage(at: t, mood: .awake, seed: 99)
			if b1 != .open { seed1Blinks += 1 }
			if b2 != .open { seed2Blinks += 1 }
			if b1 != b2 { differed = true }
			t += 0.02
		}
		#expect(seed1Blinks > 0 && seed2Blinks > 0)
		#expect(differed, "distinct seeds must not blink in robotic unison")

		// Non-blinking moods never blink.
		for mood in [ZenMood.sleep, .happy, .blush, .error, .confused, .think] {
			var probe = 0.0
			while probe < 12.0 {
				#expect(ZenBlink.stage(at: probe, mood: mood, seed: 11) == .open, "\(mood)")
				probe += 0.05
			}
		}
	}

	@Test func lipSyncMapsSilenceToClosedAndScalesThroughFourStages() {
		#expect(ZenRig.mouth(for: 0.0, mood: .speak, moodElapsed: 1, isAnimating: true) == .closed)
		#expect(ZenRig.mouth(for: 0.02, mood: .speak, moodElapsed: 1, isAnimating: true) == .closed)
		#expect(ZenRig.mouth(for: 0.10, mood: .speak, moodElapsed: 1, isAnimating: true) == .small)
		#expect(ZenRig.mouth(for: 0.30, mood: .speak, moodElapsed: 1, isAnimating: true) == .medium)
		#expect(ZenRig.mouth(for: 0.65, mood: .speak, moodElapsed: 1, isAnimating: true) == .wide)

		let smoother = ZenLevelSmoother()
		let risen = smoother.step(raw: 0.8)
		#expect(risen > 0.3 && risen < 0.8)
		let decayed = smoother.step(raw: 0.0)
		#expect(decayed < risen && decayed > 0)
	}

	@Test func sleepYawnPlaysBrieflyThenStops() {
		#expect(ZenRig.mouth(for: 0, mood: .sleep, moodElapsed: 0.4, isAnimating: true) == .yawn)
		#expect(ZenRig.mouth(for: 0, mood: .sleep, moodElapsed: 1.2, isAnimating: true) == .none)
		#expect(ZenRig.mouth(for: 0, mood: .sleep, moodElapsed: 0.4, isAnimating: false) == .none)
	}

	@Test func listeningReactsToMicLevel() {
		let quiet = ZenRig.evaluate(time: 0.5, mood: .listen, level: 0.0, isAnimating: true)
		let loud = ZenRig.evaluate(time: 0.5, mood: .listen, level: 0.75, isAnimating: true)
		#expect(loud.scaleX > quiet.scaleX)
		#expect(loud.listenLevel > 0.7 && quiet.listenLevel == 0)
	}

	@Test func moodTransitionSquashPopsAndSettles() {
		let peak = ZenRig.squashImpulse(elapsed: 0.08, amplitude: 0.09)
		#expect(abs(peak.sx - 1) > 0.02)
		let settled = ZenRig.squashImpulse(elapsed: 0.7, amplitude: 0.09)
		#expect(settled.sx == 1 && settled.sy == 1)

		let reduced = ZenRig.evaluate(time: 1.0, mood: .awake, moodElapsed: 0.05, isAnimating: false)
		#expect(reduced.scaleX == 1 && reduced.scaleY == 1 && reduced.rotationDegrees == 0)
	}

	@Test func groundedShadowShrinksWithElevation() {
		let grounded = ZenRig.evaluate(time: 0, mood: .awake, elevation: 0, isAnimating: false)
		let airborne = ZenRig.evaluate(time: 0, mood: .awake, elevation: 22, isAnimating: false)
		#expect(airborne.shadowScaleX < grounded.shadowScaleX)
		#expect(airborne.shadowOpacity < grounded.shadowOpacity)
	}

	@Test func detailTiersScaleWithCanvasSize() {
		#expect(ZenDetail.tier(for: 20) == .mini)
		#expect(ZenDetail.tier(for: 35) == .mini)
		#expect(ZenDetail.tier(for: 44) == .standard)
		#expect(ZenDetail.tier(for: 70) == .standard)
		#expect(ZenDetail.tier(for: 88) == .stage)
	}

	@Test func errorShiverDecaysAfterSixTenthsOfASecond() {
		let shaking = ZenRig.evaluate(time: 1.0, mood: .error, moodElapsed: 0.05, isAnimating: true)
		let calmed = ZenRig.evaluate(time: 2.0, mood: .error, moodElapsed: 1.0, isAnimating: true)
		#expect(abs(shaking.rotationDegrees) > 1.0)
		#expect(calmed.rotationDegrees == 0)
	}

	@Test func perchedAnimationChoiceRespectsStateAndReduceMotion() {
		#expect(ZenMascotMotion.resolve(isAnimating: true, isPerched: false, isReducedMotion: false) == .fullRate)
		#expect(
			ZenMascotMotion.resolve(isAnimating: true, isPerched: true, isReducedMotion: false)
				== .perchedCoreAnimation)
		#expect(ZenMascotMotion.resolve(isAnimating: true, isPerched: true, isReducedMotion: true) == .still)
		#expect(ZenMascotMotion.resolve(isAnimating: true, isPerched: false, isReducedMotion: true) == .still)
		#expect(ZenMascotMotion.resolve(isAnimating: false, isPerched: true, isReducedMotion: false) == .still)
		#expect(ZenMascotMotion.resolve(isAnimating: false, isPerched: false, isReducedMotion: false) == .still)
	}

	@MainActor @Test func desktopPetPerchedRuleRestoresFullRateWhenFlyingTalkingOrEnded() {
		#expect(DesktopPet.isPerchedBesideRing(isGuided: true, isLanded: true, isHUDVisible: false))
		#expect(!DesktopPet.isPerchedBesideRing(isGuided: true, isLanded: false, isHUDVisible: false))
		#expect(!DesktopPet.isPerchedBesideRing(isGuided: true, isLanded: true, isHUDVisible: true))
		#expect(!DesktopPet.isPerchedBesideRing(isGuided: false, isLanded: true, isHUDVisible: false))
	}

	@Test func hudZenFaceUsesPerchedMotionOnlyOnCalmWaitingCards() {
		for phase in [HUDPhase.notice, .replied, .confirm, .moment] {
			#expect(ZenFace.usesPerchedMotion(phase: phase, extra: .none), "\(phase)")
		}
		#expect(!ZenFace.usesPerchedMotion(phase: .moment, extra: .confetti))
		for phase in [
			HUDPhase.listening, .followUp, .dictating, .transcribing, .thinking, .looking, .speaking, .dropZone, .error,
		] {
			#expect(!ZenFace.usesPerchedMotion(phase: phase, extra: .none), "\(phase)")
		}
	}

	@Test func coreAnimationIdleMotionAppliesAndRespectsReduceMotion() throws {
		let pixel = try #require(
			RingRenderer.renderImage(size: CGSize(width: 2, height: 2), scale: 1) { ctx in
				ctx.setFillColor(CGColor(gray: 1, alpha: 1))
				ctx.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
			})
		let frames = ZenIdleAnimation.BlinkFrames(open: pixel, half: pixel, closed: pixel)
		let layer = CALayer()

		ZenIdleAnimation.apply(to: layer, blinkFrames: frames, seed: 7, isReducedMotion: false)
		#expect(ZenIdleAnimation.isActive(on: layer))
		#expect(layer.animation(forKey: ZenIdleAnimation.scaleXKey) != nil)
		#expect(layer.animation(forKey: ZenIdleAnimation.scaleYKey) != nil)
		#expect(layer.animation(forKey: ZenIdleAnimation.bobYKey) != nil)
		#expect(layer.animation(forKey: ZenIdleAnimation.blinkKey) != nil)

		ZenIdleAnimation.apply(to: layer, blinkFrames: nil, seed: 7, isReducedMotion: false)
		#expect(ZenIdleAnimation.isActive(on: layer))
		#expect(layer.animation(forKey: ZenIdleAnimation.blinkKey) == nil)

		ZenIdleAnimation.apply(to: layer, blinkFrames: frames, seed: 7, isReducedMotion: true)
		#expect(!ZenIdleAnimation.isActive(on: layer))
		#expect(layer.animation(forKey: ZenIdleAnimation.scaleYKey) == nil)
		#expect(layer.animation(forKey: ZenIdleAnimation.bobYKey) == nil)
		#expect(layer.animation(forKey: ZenIdleAnimation.blinkKey) == nil)
	}

	@Test func rigEvaluateSupportsExplicitBlinkOverrideForStaticSprites() {
		let half = ZenRig.evaluate(time: 0, mood: .looking, isAnimating: false, blinkOverride: .half)
		let closed = ZenRig.evaluate(time: 0, mood: .looking, isAnimating: false, blinkOverride: .closed)
		#expect(half.blink == .half)
		#expect(closed.blink == .closed)
		#expect(half.scaleX == 1 && half.scaleY == 1)
	}
}
