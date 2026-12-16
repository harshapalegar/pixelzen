import AppKit
import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

/// Pure timeline, geometry, overlay contract, and off-screen preview tests for §9b ("Show Zen" flames, tests 9.29–9.36).
@Suite struct ShowFlamesTests {
	private let mainDisplay = FlightDisplay(
		frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
		visibleFrame: CGRect(x: 0, y: 37, width: 1512, height: 945),
		notch: CGRect(x: 656, y: 0, width: 200, height: 37),
		hasNotch: true, isMain: true)

	private let externalNoNotchDisplay = FlightDisplay(
		frame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
		visibleFrame: CGRect(x: 1512, y: 25, width: 2560, height: 1415),
		notch: CGRect(x: 2692, y: 0, width: 200, height: 25),
		hasNotch: false, isMain: false)

	private let secondNotchedDisplay = FlightDisplay(
		frame: CGRect(x: -1440, y: 0, width: 1440, height: 900),
		visibleFrame: CGRect(x: -1440, y: 32, width: 1440, height: 868),
		notch: CGRect(x: -820, y: 0, width: 200, height: 32),
		hasNotch: true, isMain: false)

	// MARK: - 9.29 Ignite: burst from pointer to 44 pt circle, staggered 15 ms clockwise, all landed by 320 ms

	@Test func igniteBurstAndClockwiseStagger() {
		let origin = CGPoint(x: 400, y: 300)
		let timeline = FlameTimeline(origin: origin, at: 0, displays: [mainDisplay])

		// At t = 0 all 12 flames start at the pointer.
		let start = timeline.frame(at: 0)
		#expect(start.phase == .igniting)
		#expect(start.flames.count == FlameTimeline.flameCount)
		#expect(start.igniteSpark != nil)
		for flame in start.flames {
			let d = hypot(flame.position.x - origin.x, flame.position.y - origin.y)
			#expect(d < 0.001)
		}

		// Flame k lands 15 ms after flame k-1, with flame 11 landing at 320 ms.
		let targetRadius = FlameTimeline.circleRadius
		for k in 0..<FlameTimeline.flameCount {
			let land = FlameTimeline.igniteLandingTime(for: k)
			if k > 0 {
				let prevLand = FlameTimeline.igniteLandingTime(for: k - 1)
				#expect(abs((land - prevLand) - 0.015) < 0.0001)
			}
			// Just before landing, flame k is still short of the circle.
			let before = timeline.frame(at: land - 0.010).flames[k]
			let distBefore = hypot(before.position.x - origin.x, before.position.y - origin.y)
			#expect(distBefore < targetRadius - 0.01)

			// At landing time, flame k is on the 44 pt circle (radius 22 pt).
			let atLand = timeline.frame(at: land).flames[k]
			let distAtLand = hypot(atLand.position.x - origin.x, atLand.position.y - origin.y)
			#expect(abs(distAtLand - targetRadius) < 0.01)
		}

		// At 320 ms all 12 flames sit on the 44 pt circle.
		let endIgnite = timeline.frame(at: 0.320)
		#expect(endIgnite.phase == .held)
		for flame in endIgnite.flames {
			let d = hypot(flame.position.x - origin.x, flame.position.y - origin.y)
			#expect(abs(d - targetRadius) < 0.01)
		}
	}

	// MARK: - 9.30 Held: 10 fps flicker, shuffled per flame, neighbours match <= 1/3 of ticks

	@Test func heldFlickerAt10FPSAndNeighbourDesync() {
		let origin = CGPoint(x: 500, y: 400)
		let timeline = FlameTimeline(origin: origin, at: 0, displays: [mainDisplay])
		let totalTicks = 240  // 24 seconds at 10 fps

		var framesByTick: [[Int]] = []
		for tick in 0..<totalTicks {
			let t = 0.4 + Double(tick) * 0.100 + 0.005
			let f = timeline.frame(at: t)
			#expect(f.phase == .held)
			let indices = f.flames.map(\.frameIndex)
			#expect(indices.count == FlameTimeline.flameCount)
			for idx in indices {
				#expect((0...2).contains(idx))
			}
			// Same tick sampled 40 ms later stays identical (capped at 10 fps).
			let midTick = timeline.frame(at: t + 0.040).flames.map(\.frameIndex)
			#expect(midTick == indices)
			framesByTick.append(indices)
		}

		// Every flame's frame index changes on every 10 fps tick and visits all 3 frames.
		for k in 0..<FlameTimeline.flameCount {
			var seen: Set<Int> = []
			for tick in 0..<totalTicks {
				let cur = framesByTick[tick][k]
				seen.insert(cur)
				if tick > 0 {
					#expect(cur != framesByTick[tick - 1][k], "flame \(k) did not change at tick \(tick)")
				}
			}
			#expect(seen == [0, 1, 2])
		}

		// No two cyclic neighbours show the same frame on the same tick more than 1/3 of the time.
		for k in 0..<FlameTimeline.flameCount {
			let next = (k + 1) % FlameTimeline.flameCount
			var matches = 0
			for tick in 0..<totalTicks where framesByTick[tick][k] == framesByTick[tick][next] {
				matches += 1
			}
			let rate = Double(matches) / Double(totalTicks)
			#expect(rate <= 1.0 / 3.0, "neighbours \(k)-\(next) matched \(rate * 100)% of ticks")
		}
	}

	// MARK: - 9.31 Snap: equal arc-length spread (±1 pt) for pill, rounded rect, and row

	@Test func snapSpreadsFlamesEvenlyAlongPillRoundedAndRow() {
		let cases: [(kind: String, control: CGRect, expectedShape: RingShape)] = [
			("switch", CGRect(x: 200, y: 200, width: 42, height: 24), .pill),
			("button", CGRect(x: 200, y: 200, width: 120, height: 34), .rounded(radius: 6)),
			("row", CGRect(x: 200, y: 200, width: 260, height: 28), .row),
		]

		for testCase in cases {
			#expect(RingShape.forKind(testCase.kind) == testCase.expectedShape)
			let origin = CGPoint(x: testCase.control.midX, y: testCase.control.midY)
			var timeline = FlameTimeline(origin: origin, at: 0, displays: [mainDisplay])
			timeline.point(
				at: .control(frame: testCase.control, kind: testCase.kind, label: "Control"),
				at: 0.40, captionSize: CGSize(width: 96, height: 28))

			// Settled after 140 ms snap morph.
			let snapped = timeline.frame(at: 0.60)
			let expectedRing = RingLayout.ringRect(for: testCase.control)
			let expectedRadius = RingLayout.cornerRadius(for: testCase.expectedShape, in: expectedRing)

			#expect(snapped.phase == .snapped)
			#expect(snapped.ringRect == expectedRing)
			#expect(snapped.cornerRadius == expectedRadius)
			#expect(snapped.caption == "Control")
			#expect(snapped.captionRect != nil)

			// Verify every flame lies on the analytical equal-arc-length perimeter point within ±1 pt.
			let perimeter = FlameTimeline.roundedRectPerimeter(expectedRing, cornerRadius: expectedRadius)
			let stepArc = perimeter / CGFloat(FlameTimeline.flameCount)
			for k in 0..<FlameTimeline.flameCount {
				let expected = FlameTimeline.pointOnRoundedRect(
					expectedRing, cornerRadius: expectedRadius, atArcLength: stepArc * CGFloat(k)
				).point
				let actual = snapped.flames[k].position
				let error = hypot(actual.x - expected.x, actual.y - expected.y)
				#expect(error <= 1.0, "\(testCase.kind) flame \(k) off by \(error) pt")
			}

			// Verify corner embers fire right after snap begins.
			let burstFrame = timeline.frame(at: 0.45)
			#expect(burstFrame.embers.count == 3)
		}
	}

	@Test func followHasZeroLagForAreaAndKeepsSnappedControlAnchored() {
		let start = CGPoint(x: 300, y: 300)
		var timeline = FlameTimeline(origin: start, at: 0, displays: [mainDisplay])

		// Move pointer while in .area: ring centre jumps at once with no lag.
		let moved = CGPoint(x: 620, y: 410)
		timeline.follow(pointer: moved, at: 0.50)
		let areaFrame = timeline.frame(at: 0.50)
		#expect(areaFrame.pointer == moved)
		#expect(abs(areaFrame.ringRect.midX - moved.x) < 0.001)
		#expect(abs(areaFrame.ringRect.midY - moved.y) < 0.001)

		// Snap to a control, then move pointer slightly: flames stay anchored on the control until .area.
		let control = CGRect(x: 600, y: 390, width: 100, height: 32)
		timeline.point(at: .control(frame: control, kind: "button", label: "Save"), at: 0.60)
		timeline.follow(pointer: CGPoint(x: 640, y: 405), at: 0.80)
		let stillSnapped = timeline.frame(at: 0.80)
		#expect(stillSnapped.ringRect == RingLayout.ringRect(for: control))

		// Unsnap back to .area: morphs back to circle around live pointer in 100 ms.
		let afterLeave = CGPoint(x: 780, y: 450)
		timeline.follow(pointer: afterLeave, at: 0.90)
		timeline.point(at: .area, at: 0.90)
		let unsnapped = timeline.frame(at: 1.00)
		#expect(unsnapped.phase == .held)
		#expect(abs(unsnapped.ringRect.midX - afterLeave.x) < 0.01)
		#expect(abs(unsnapped.ringRect.midY - afterLeave.y) < 0.01)
	}

	@Test func offModeTurnsGreyStillAndShowsReasonCaption() {
		let origin = CGPoint(x: 400, y: 300)
		var timeline = FlameTimeline(origin: origin, at: 0, displays: [mainDisplay])
		timeline.point(
			at: .off(reason: "Zen doesn't look at passwords"), at: 0.50, captionSize: CGSize(width: 210, height: 28))

		let settled = timeline.frame(at: 0.65)
		let later = timeline.frame(at: 1.45)
		#expect(settled.phase == .off)
		#expect(settled.greyAmount == 1)
		#expect(settled.caption == "Zen doesn't look at passwords")
		#expect(settled.captionRect != nil)
		#expect(settled.embers.isEmpty)
		// Flicker is completely frozen while grey & still.
		#expect(settled.flames.map(\.frameIndex) == later.flames.map(\.frameIndex))
		#expect(!timeline.needsAnimation(at: 0.65))
	}

	// MARK: - 9.32 Release: flames reach ring by 220 ms; spark ends at display notch or main notch

	@Test func releaseClosesToRingBy220MsAndSparkEndsAtCorrectNotch() {
		let displays = [mainDisplay, externalNoNotchDisplay, secondNotchedDisplay]

		// 1. Pointer on main notched display -> spark ends at main display's notch.
		do {
			var tl = FlameTimeline(origin: CGPoint(x: 500, y: 500), at: 0, displays: displays)
			tl.end(.sent, at: 0.50)

			// Mid-close (110 ms): flames leaning inward toward ring, solid ring appearing.
			let midClose = tl.frame(at: 0.61)
			#expect(midClose.phase == .closing)
			#expect(!midClose.flames.isEmpty)
			#expect(midClose.ringStrokeAlpha > 0.4)

			// Just before 220 ms: all flames have reached the ring perimeter and flash peaks.
			let almostClosed = tl.frame(at: 0.719)
			#expect(almostClosed.flashAlpha > 0.9)
			for flame in almostClosed.flames {
				let dist = hypot(flame.position.x - 500, flame.position.y - 500)
				#expect(abs(dist - FlameTimeline.circleRadius) <= 0.5)
			}

			// At 220 ms: spark launches.
			let sparkLaunch = tl.frame(at: 0.720)
			#expect(sparkLaunch.phase == .sparking)
			#expect(sparkLaunch.flames.isEmpty)
			#expect(sparkLaunch.spark != nil)

			// At 599 ms (just before finish): spark arrives at main notch centre.
			let sparkArrive = tl.frame(at: 0.50 + FlameTimeline.releaseTotalDuration - 0.001)
			let spark = try! #require(sparkArrive.spark)
			let expectedNotch = CGPoint(x: mainDisplay.notch.midX, y: mainDisplay.notch.midY)
			#expect(hypot(spark.position.x - expectedNotch.x, spark.position.y - expectedNotch.y) < 1.0)

			// At 600 ms: finished.
			let done = tl.frame(at: 0.50 + FlameTimeline.releaseTotalDuration)
			#expect(done.phase == .finished)
			#expect(done.isComplete)
			#expect(!tl.needsAnimation(at: 0.50 + FlameTimeline.releaseTotalDuration))
		}

		// 2. Pointer on external display WITHOUT a notch -> spark ends at main display's notch.
		do {
			let externalPoint = CGPoint(x: 2400, y: 600)
			var tl = FlameTimeline(origin: externalPoint, at: 0, displays: displays)
			tl.end(.sent, at: 0.50)
			let nearEnd = tl.frame(at: 0.50 + FlameTimeline.releaseTotalDuration - 0.0005)
			let spark = try! #require(nearEnd.spark)
			let mainNotch = CGPoint(x: mainDisplay.notch.midX, y: mainDisplay.notch.midY)
			#expect(hypot(spark.position.x - mainNotch.x, spark.position.y - mainNotch.y) < 1.0)
		}

		// 3. Pointer on a second display WITH its own hardware notch -> spark ends at that display's notch.
		do {
			let secondPoint = CGPoint(x: -700, y: 450)
			var tl = FlameTimeline(origin: secondPoint, at: 0, displays: displays)
			tl.end(.sent, at: 0.50)
			let nearEnd = tl.frame(at: 0.50 + FlameTimeline.releaseTotalDuration - 0.0005)
			let spark = try! #require(nearEnd.spark)
			let secondNotch = CGPoint(x: secondNotchedDisplay.notch.midX, y: secondNotchedDisplay.notch.midY)
			#expect(hypot(spark.position.x - secondNotch.x, spark.position.y - secondNotch.y) < 1.0)
		}
	}

	// MARK: - 9.33 Cancel: 6 smoke pixels, all alpha 0 by 180 ms

	@Test func cancelProducesSixSmokePixelsAllAlphaZeroBy180Ms() {
		var tl = FlameTimeline(origin: CGPoint(x: 400, y: 300), at: 0, displays: [mainDisplay])
		tl.end(.cancelled, at: 0.50)

		let mid = tl.frame(at: 0.59)
		#expect(mid.phase == .cancelling)
		#expect(mid.flames.isEmpty)
		#expect(mid.smoke.count == 6)
		for puff in mid.smoke {
			#expect(puff.alpha > 0.2)
		}

		let done = tl.frame(at: 0.68)  // 0.50 + 0.180
		#expect(done.phase == .finished)
		#expect(done.isComplete)
		#expect(done.smoke.count == 6)
		for puff in done.smoke {
			#expect(puff.alpha == 0)
		}
		#expect(!tl.needsAnimation(at: 0.68))
	}

	// MARK: - 9.34 Reduce Motion: no flame, ember, spark or smoke at any t; plain ring only

	@Test func reduceMotionHasOnlyPlainRingAtEveryTime() {
		let control = CGRect(x: 300, y: 240, width: 100, height: 32)
		for ending in [ShowEnding.sent, ShowEnding.cancelled] {
			var tl = FlameTimeline(origin: CGPoint(x: 350, y: 256), at: 0, displays: [mainDisplay], reduceMotion: true)
			for step in 0...200 {
				let t = Double(step) * 0.005
				if step == 60 {
					tl.point(at: .control(frame: control, kind: "button", label: "Save"), at: t)
				}
				if step == 120 {
					tl.end(ending, at: t)
				}
				let frame = tl.frame(at: t)
				#expect(frame.isReducedMotion)
				#expect(frame.flames.isEmpty)
				#expect(frame.embers.isEmpty)
				#expect(frame.igniteSpark == nil)
				#expect(frame.spark == nil)
				#expect(frame.smoke.isEmpty)
				#expect(frame.ringStrokeWidth == 2)
			}
			// Fade-out completes by 120 ms after end (0.60 + 0.12 = 0.72).
			#expect(tl.frame(at: 0.72).isComplete)
			#expect(tl.frame(at: 0.72).ringStrokeAlpha == 0)
		}
	}

	// MARK: - 9.35 Panel frame <= 160×160 for a circle and contains every flame & ember every 5 ms

	@Test func circlePanelNeverExceeds160x160AndContainsEveryFlameAndEmberEvery5Ms() {
		for ending in [ShowEnding.sent, ShowEnding.cancelled] {
			var tl = FlameTimeline(origin: CGPoint(x: 500, y: 400), at: 0, displays: [mainDisplay])
			let endTime: TimeInterval = 0.70
			let maxT = endTime + (ending == .sent ? FlameTimeline.releaseTotalDuration : FlameTimeline.cancelDuration)
			var t: TimeInterval = 0
			while t <= maxT + 0.001 {
				// Sweep the pointer while igniting and holding to verify embers stay inside the tight circle panel.
				if t < endTime {
					tl.follow(pointer: CGPoint(x: 500 + CGFloat(t * 220), y: 400 - CGFloat(t * 60)), at: t)
				}
				if abs(t - endTime) < 0.0026, !tl.isEnded {
					tl.end(ending, at: t)
				}
				let frame = tl.frame(at: t)
				#expect(
					frame.panelFrame.width <= FlameTimeline.maxCirclePanelSide,
					"width \(frame.panelFrame.width) > 160 at t=\(t) (\(ending))")
				#expect(
					frame.panelFrame.height <= FlameTimeline.maxCirclePanelSide,
					"height \(frame.panelFrame.height) > 160 at t=\(t) (\(ending))")
				for flame in frame.flames {
					#expect(
						frame.panelFrame.contains(flame.bounds),
						"panel \(frame.panelFrame) missed flame \(flame.index) bounds \(flame.bounds) at t=\(t)")
				}
				for ember in frame.embers {
					#expect(
						frame.panelFrame.contains(ember.bounds),
						"panel \(frame.panelFrame) missed ember \(ember.bounds) at t=\(t)")
				}
				for puff in frame.smoke {
					#expect(
						frame.panelFrame.contains(puff.bounds),
						"panel \(frame.panelFrame) missed smoke \(puff.bounds) at t=\(t)")
				}
				if let spark = frame.spark {
					#expect(frame.panelFrame.contains(spark.bounds))
				}
				t += 0.005
			}
		}
	}

	// MARK: - ShowOverlay contract lifecycle (ShowFlames)

	@MainActor @Test func showFlamesConformsToShowOverlayAndIgnoresCallsAfterEnd() {
		var clock: TimeInterval = 10.0
		var sounds: [FlameSound] = []
		let flames = ShowFlames()
		flames.createsWindow = false
		flames.displays = { [mainDisplay] }
		flames.isReducedMotion = { false }
		flames.now = { clock }
		flames.isSoundAllowed = { true }
		flames.playSound = { sounds.append($0) }

		#expect(flames.shownFrame == nil)
		#expect(!flames.isAnimating)

		flames.ignite(at: CGPoint(x: 300, y: 300))
		#expect(flames.shownFrame != nil)
		#expect(sounds == [.ignite])

		clock = 10.40
		flames.follow(pointer: CGPoint(x: 420, y: 350))
		#expect(flames.currentFrame?.pointer == CGPoint(x: 420, y: 350))

		let btn = CGRect(x: 400, y: 330, width: 100, height: 32)
		flames.point(at: .control(frame: btn, kind: "button", label: "Export"))
		clock = 10.60
		flames.step(at: clock)
		#expect(flames.currentFrame?.phase == .snapped)

		// End as sent: subsequent follow/point/end calls must be ignored.
		flames.end(.sent)
		#expect(sounds == [.ignite, .release])
		clock = 10.65
		flames.follow(pointer: CGPoint(x: 999, y: 999))
		flames.point(at: .area)
		flames.end(.cancelled)
		#expect(flames.currentFrame?.pointer == CGPoint(x: 420, y: 350))
		#expect(sounds == [.ignite, .release])

		// After the 600 ms release completes, nothing is shown and nothing animates.
		clock = 10.60 + FlameTimeline.releaseTotalDuration + 0.01
		flames.step(at: clock)
		#expect(flames.shownFrame == nil)
		#expect(!flames.isAnimating)
	}

	@MainActor @Test func plainRingStopsDisplayLinkWhenStillAndSkipsRedundantRenders() {
		var clock: TimeInterval = 5.0
		let ring = ShowFlames()
		ring.createsWindow = false
		ring.displays = { [mainDisplay] }
		ring.isReducedMotion = { false }
		ring.isFlamesEnabled = { false }
		ring.now = { clock }

		// Fade-in animates for 120 ms, then stops the display link.
		ring.ignite(at: CGPoint(x: 300, y: 300))
		#expect(ring.isAnimating)
		clock = 5.13
		ring.step(at: clock)
		#expect(!ring.isAnimating)

		// Repeating the same pointer position does no work and does not restart the display link.
		let rendersAfterSettle = ring.renderCount
		clock = 5.20
		ring.follow(pointer: CGPoint(x: 300, y: 300))
		ring.follow(pointer: CGPoint(x: 300, y: 300))
		#expect(ring.renderCount == rendersAfterSettle)
		#expect(!ring.isAnimating)

		// Moving the pointer in .area updates immediately without starting a display link.
		clock = 5.25
		ring.follow(pointer: CGPoint(x: 360, y: 320))
		#expect(ring.renderCount == rendersAfterSettle + 1)
		#expect(ring.currentFrame?.pointer == CGPoint(x: 360, y: 320))
		#expect(!ring.isAnimating)

		// Snapping in plain-ring mode does not spin a display link, and pointer motion inside the control doesn't redraw.
		let button = CGRect(x: 340, y: 305, width: 120, height: 32)
		clock = 5.40
		ring.point(at: .control(frame: button, kind: "button", label: "Save"))
		#expect(!ring.isAnimating)
		let rendersAfterSnap = ring.renderCount
		clock = 5.45
		ring.follow(pointer: CGPoint(x: 370, y: 320))
		#expect(ring.renderCount == rendersAfterSnap)
		#expect(!ring.isAnimating)

		// Off-mode fades grey for 100 ms, then stops the display link again.
		clock = 5.60
		ring.point(at: .off(reason: "Zen doesn't look at passwords"))
		#expect(ring.isAnimating)
		clock = 5.72
		ring.step(at: clock)
		#expect(!ring.isAnimating)

		// Ending fades out for 120 ms, then tears down with no display link left.
		clock = 5.90
		ring.end(.sent)
		#expect(ring.isAnimating)
		clock = 6.05
		ring.step(at: clock)
		#expect(!ring.isAnimating)
		#expect(ring.shownFrame == nil)
	}

	// MARK: - 9.36 Off-screen preview rendering and review board PNG export

	@Test func flamePreviewRendersAllKeyMomentsAndBackdrops() {
		let moments: [(TimeInterval, ShownThing, ShowEnding?)] = [
			(0.160, .area, nil),
			(0.550, .area, nil),
			(
				0.600,
				.control(frame: CGRect(x: 80, y: 94, width: 118, height: 34), kind: "button", label: "Export..."), nil
			),
			(0.910, .area, .sent),
			(0.890, .area, .cancelled),
		]
		for (t, thing, ending) in moments {
			for bg in [FlamePreview.Background.lightWallpaper, .darkWallpaper, .white, .black, .photo] {
				let image = FlamePreview.renderFrame(
					t: t, thing: thing, pointAt: 0.4, ending: ending, endAt: 0.8, background: bg)
				#expect(image != nil)
			}
		}

		if ProcessInfo.processInfo.environment["PIXELZEN_WRITE_FLAME_PREVIEWS"] == "1" {
			let dir = URL(
				fileURLWithPath:
					"/private/tmp/claude-501/-Users-harshapalegar-pixelzen/b32f9285-2130-41a7-a57d-f3fc3475aabb/scratchpad/flames"
			)
			let written = FlamePreview.renderGallery(to: dir)
			#expect(written.count == 25)
		}
	}
}
