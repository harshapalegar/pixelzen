import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

@Suite struct PetPhysicsTests {
	@Test func stageBodyFrameRoundTripsAcrossAllSizesAndDisplays() {
		for size in PetSettings.Size.allCases {
			let bodySize = size.points
			let stageSize = PetStage.panelSize(for: bodySize)
			#expect(stageSize > bodySize * 1.4)

			for bodyOrigin in [CGPoint(x: 400, y: 250), CGPoint(x: -1400, y: 120), CGPoint(x: 0, y: 0)] {
				let panelOrigin = PetStage.panelOrigin(forBodyOrigin: bodyOrigin, bodySize: bodySize)
				let panelFrame = CGRect(origin: panelOrigin, size: CGSize(width: stageSize, height: stageSize))
				let recovered = PetStage.bodyFrame(fromPanel: panelFrame, bodySize: bodySize)
				#expect(recovered.origin == bodyOrigin)
				#expect(recovered.size == CGSize(width: bodySize, height: bodySize))
			}
		}
	}

	@Test func transparentStagePaddingRejectsHitsWhileCloudTakesThem() {
		let bodySize: CGFloat = 88
		let stageSize = PetStage.panelSize(for: bodySize)
		// Corners of the padded transparent stage must pass clicks through.
		#expect(!PetGeometry.containsBodyInPanel(CGPoint(x: 2, y: 2), bodySize: bodySize))
		#expect(!PetGeometry.containsBodyInPanel(CGPoint(x: stageSize - 2, y: stageSize - 2), bodySize: bodySize))
		#expect(!PetGeometry.containsBodyInPanel(CGPoint(x: stageSize / 2, y: stageSize - 2), bodySize: bodySize))
		// Center of Zen's cloud inside the stage takes clicks.
		let insets = PetStage.bodyInsets(for: bodySize)
		let center = CGPoint(x: insets.x + bodySize / 2, y: insets.bottom + bodySize / 2)
		#expect(PetGeometry.containsBodyInPanel(center, bodySize: bodySize))
	}

	@Test func springGlideConvergesAndParabolicHopArcsThenLands() {
		var engine = PetMotionEngine()
		let start = CGPoint(x: 100, y: 200)
		let end = CGPoint(x: 420, y: 260)
		engine.glide(from: start, to: end, withArc: true, isReducedMotion: false)

		var maxElevation: CGFloat = 0
		var steps = 0
		var active = true
		while active && steps < 300 {
			active = engine.step(dt: 1.0 / 60)
			maxElevation = max(maxElevation, engine.elevation)
			steps += 1
		}
		#expect(!active, "glide must settle and stop the display link")
		#expect(engine.bodyOrigin == end)
		#expect(engine.elevation == 0)
		#expect(maxElevation > 15 && maxElevation <= 34)
		#expect(engine.landedPulseCount == 1)
	}

	@Test func reducedMotionDisablesParabolicArc() {
		var engine = PetMotionEngine()
		engine.glide(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 300, y: 0), withArc: true, isReducedMotion: true)
		var maxElevation: CGFloat = 0
		for _ in 0..<120 {
			_ = engine.step(dt: 1.0 / 60)
			maxElevation = max(maxElevation, engine.elevation)
		}
		#expect(maxElevation == 0)
	}

	@Test func shortRetargetClearsTheOldHopArc() {
		var engine = PetMotionEngine()
		engine.glide(from: .zero, to: CGPoint(x: 320, y: 0), withArc: true)
		for _ in 0..<10 { _ = engine.step(dt: 1.0 / 60) }
		#expect(engine.elevation > 0)
		let start = engine.bodyOrigin
		engine.glide(from: start, to: CGPoint(x: start.x + 20, y: 0), withArc: true)
		_ = engine.step(dt: 1.0 / 60)
		#expect(engine.elevation == 0)
	}

	@Test func doubleHopKeepsThePerchAndStopsAfterTwoLandings() {
		var engine = PetMotionEngine()
		let perch = CGPoint(x: 180, y: 90)
		engine.hop(from: perch, double: true)
		var active = true
		var peak: CGFloat = 0
		for _ in 0..<90 where active {
			active = engine.step(dt: 1.0 / 60)
			peak = max(peak, engine.elevation)
			#expect(engine.bodyOrigin == perch)
		}
		#expect(peak > 14)
		#expect(engine.landedPulseCount == 2)
		#expect(engine.elevation == 0 && !active)
	}

	@Test func dragInterruptsHopAndPendulumDanglesThenSettles() {
		var engine = PetMotionEngine()
		engine.glide(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 100), withArc: true)
		for _ in 0..<15 { _ = engine.step(dt: 1.0 / 60) }
		#expect(engine.elevation > 0)

		// Grab Zen mid-hop: arc clears and dragging takes over without snapping back.
		let grabPoint = engine.bodyOrigin
		engine.beginDrag(at: grabPoint)
		#expect(engine.target == nil && engine.elevation == 0)

		var maxTilt: Double = 0
		for i in 1...10 {
			engine.dragMoved(to: CGPoint(x: grabPoint.x + CGFloat(i * 20), y: grabPoint.y), dx: 20, dt: 1.0 / 60)
			_ = engine.step(dt: 1.0 / 60)
			maxTilt = max(maxTilt, abs(engine.tilt))
		}
		#expect(maxTilt > 2 && maxTilt <= 14.5)
		var stillDragging = engine
		for _ in 0..<120 { _ = stillDragging.step(dt: 1.0 / 60) }
		#expect(stillDragging.isDragging)
		let isAnimating = stillDragging.step(dt: 1.0 / 60)
		#expect(!isAnimating, "a still pointer must not keep the display link running")

		engine.endDrag()
		#expect(engine.landedPulseCount == 1)
		var active = true
		var settleSteps = 0
		while active && settleSteps < 240 {
			active = engine.step(dt: 1.0 / 60)
			settleSteps += 1
		}
		#expect(!active)
		#expect(abs(engine.tilt) < 0.1)
	}

	@Test func notchDockDetectorMatchesTopCenterAcrossAllNotchTypes() {
		let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
		let notch = NotchGeometry.compute(
			frame: frame, visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950),
			safeTop: 32, leftAuxWidth: 663.5, rightAuxWidth: 663.5)

		// Right over the notch: strong dock pull.
		let overNotch = NotchDockDetector.evaluate(pointer: CGPoint(x: 756, y: 970), screenFrame: frame, notch: notch)
		#expect(overNotch.isInZone && overNotch.pull > 0.7)

		// Left menu corner or lower screen: outside dock zone.
		let corner = NotchDockDetector.evaluate(pointer: CGPoint(x: 40, y: 970), screenFrame: frame, notch: notch)
		#expect(!corner.isInZone && corner.pull == 0)

		let lower = NotchDockDetector.evaluate(pointer: CGPoint(x: 756, y: 700), screenFrame: frame, notch: notch)
		#expect(!lower.isInZone)

		// Camera island Mac: still docks cleanly.
		let islandFrame = CGRect(x: 0, y: 0, width: 1736, height: 1133)
		let island = NotchGeometry.compute(
			frame: islandFrame, visibleFrame: CGRect(x: 0, y: 0, width: 1736, height: 1092),
			safeTop: 41, leftAuxWidth: 838.5, rightAuxWidth: 838.5)
		let overIsland = NotchDockDetector.evaluate(
			pointer: CGPoint(x: 868, y: 1110), screenFrame: islandFrame, notch: island)
		#expect(overIsland.isInZone && overIsland.pull > 0.5)

		let virtual = NotchGeometry.compute(
			frame: frame, visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950),
			safeTop: 0, leftAuxWidth: nil, rightAuxWidth: nil)
		let overVirtual = NotchDockDetector.evaluate(
			pointer: CGPoint(x: 756, y: 970), screenFrame: frame, notch: virtual)
		#expect(overVirtual.isInZone)
	}

	@Test func pettingTriggersOnGentleSweepsAndHasCooldown() {
		var tracker = PetInteractionTracker()
		let t0 = Date(timeIntervalSinceReferenceDate: 1000)
		// Straight pass-through: never triggers petting.
		for i in 0..<6 {
			let hit = tracker.hoverMoved(
				pointerX: CGFloat(100 + i * 10), isOnBody: true, isDragging: false,
				now: t0.addingTimeInterval(Double(i) * 0.05))
			#expect(!hit)
		}
		#expect(!tracker.isPetted(at: t0.addingTimeInterval(0.3)))

		// Gentle back-and-forth rubs over Zen trigger blush + hearts.
		let xs: [CGFloat] = [100, 112, 98, 114, 96, 112]
		var triggered = false
		for (i, x) in xs.enumerated() {
			if tracker.hoverMoved(
				pointerX: x, isOnBody: true, isDragging: false, now: t0.addingTimeInterval(0.5 + Double(i) * 0.08))
			{
				triggered = true
			}
		}
		#expect(triggered)
		#expect(tracker.isPetted(at: t0.addingTimeInterval(1.5)))
		#expect(!tracker.isPetted(at: t0.addingTimeInterval(4.0)))
		for (i, x) in xs.enumerated() {
			let hit = tracker.hoverMoved(
				pointerX: x, isOnBody: true, isDragging: false, now: t0.addingTimeInterval(4 + Double(i) * 0.08))
			#expect(!hit)
		}
	}

	@Test func fastShakeTriggersDizzyWhileSlowDragDoesNot() {
		var tracker = PetInteractionTracker()
		let t0 = Date(timeIntervalSinceReferenceDate: 2000)
		// Slow gentle drag deltas do not trigger dizzy.
		let s1 = tracker.dragDelta(4, now: t0)
		let s2 = tracker.dragDelta(-4, now: t0.addingTimeInterval(0.05))
		let s3 = tracker.dragDelta(4, now: t0.addingTimeInterval(0.10))
		#expect(!s1 && !s2 && !s3)
		#expect(!tracker.isDizzy(at: t0.addingTimeInterval(0.2)))

		// Rapid wide reversals trigger dizzy.
		let d1 = tracker.dragDelta(18, now: t0.addingTimeInterval(1.0))
		let d2 = tracker.dragDelta(-18, now: t0.addingTimeInterval(1.08))
		let d3 = tracker.dragDelta(18, now: t0.addingTimeInterval(1.16))
		#expect(!d1 && !d2 && d3)
		#expect(tracker.isDizzy(at: t0.addingTimeInterval(1.5)))
		#expect(!tracker.isDizzy(at: t0.addingTimeInterval(4.0)))
	}

	@Test func actionSchedulerCelebratesDoneTasksAndRestsWhenBusyOrSleeping() {
		let t0 = Date(timeIntervalSinceReferenceDate: 3000)
		var scheduler = PetActionScheduler(now: t0)

		// Busy or sleeping never fires idle micro-actions.
		#expect(
			scheduler.update(
				now: t0.addingTimeInterval(60), isBusy: true, isSleeping: false, latestDoneWellTaskAt: nil) == nil)
		#expect(
			scheduler.update(
				now: t0.addingTimeInterval(100), isBusy: false, isSleeping: true, latestDoneWellTaskAt: nil) == nil)

		// Idle past interval fires a micro-action.
		let idleEvent = scheduler.update(
			now: t0.addingTimeInterval(120), isBusy: false, isSleeping: false, latestDoneWellTaskAt: nil)
		#expect(idleEvent == .miniHop || idleEvent == .wiggle)

		// New task done fires celebrate once.
		let taskDoneAt = t0.addingTimeInterval(130)
		let cheer = scheduler.update(
			now: taskDoneAt, isBusy: false, isSleeping: false, latestDoneWellTaskAt: taskDoneAt)
		#expect(cheer == .celebrate)
		#expect(scheduler.isCelebrating(at: taskDoneAt.addingTimeInterval(1.0)))
		#expect(!scheduler.isCelebrating(at: taskDoneAt.addingTimeInterval(3.0)))

		// Same finished timestamp does not celebrate again.
		#expect(
			scheduler.update(
				now: taskDoneAt.addingTimeInterval(1.0), isBusy: false, isSleeping: false,
				latestDoneWellTaskAt: taskDoneAt) == nil)
	}
}
