import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

@Suite struct CursorGlideTests {
	private let display = CGRect(x: 0, y: 0, width: 1440, height: 900)

	@Test func endpointsAreExactAndTimeStartsPositive() {
		let from = CGPoint(x: 120, y: 200)
		let to = CGPoint(x: 920, y: 540)
		let steps = CursorGlide.path(from: from, to: to, pace: .normal, bounds: display)

		#expect(steps.count > 10)
		if let first = steps.first, let last = steps.last {
			#expect(first.time > 0)
			#expect(hypot(first.point.x - from.x, first.point.y - from.y) < 12)
			#expect(last.point == to)
			#expect(last.time >= CursorGlide.minDuration)
			#expect(last.time <= CursorGlide.normalMaxDuration)
		}
	}

	@Test(arguments: [PointerPace.slow, PointerPace.normal])
	func progressAlongLineIsStrictlyMonotonic(pace: PointerPace) {
		let from = CGPoint(x: 150, y: 720)
		let to = CGPoint(x: 1180, y: 180)
		let steps = CursorGlide.path(from: from, to: to, pace: pace, bounds: display)

		let dx = to.x - from.x
		let dy = to.y - from.y
		let distance = hypot(dx, dy)
		let ux = dx / distance
		let uy = dy / distance

		var previousProjection: CGFloat = 0
		var previousTime: TimeInterval = 0
		for step in steps {
			let projection = (step.point.x - from.x) * ux + (step.point.y - from.y) * uy
			#expect(projection > previousProjection)
			#expect(step.time > previousTime)
			previousProjection = projection
			previousTime = step.time
		}
		#expect(abs(previousProjection - distance) < 1e-6)
	}

	@Test func durationsMatchPaceAndClampToLimits() {
		// Short glide clamps up to minDuration (0.12 s).
		let short = CursorGlide.path(
			from: CGPoint(x: 500, y: 400), to: CGPoint(x: 540, y: 400), pace: .normal, bounds: display)
		#expect(abs((short.last?.time ?? 0) - CursorGlide.minDuration) < 1e-6)

		// Mid-range glide matches distance / pointsPerSecond: 600 pt at 900 pt/s = 0.6667 s, at 2200 pt/s = 0.2727 s.
		let slowMid = CursorGlide.path(
			from: CGPoint(x: 200, y: 450), to: CGPoint(x: 800, y: 450), pace: .slow, bounds: display)
		let normalMid = CursorGlide.path(
			from: CGPoint(x: 200, y: 450), to: CGPoint(x: 800, y: 450), pace: .normal, bounds: display)
		#expect(abs((slowMid.last?.time ?? 0) - (600.0 / 900.0)) < 1e-6)
		#expect(abs((normalMid.last?.time ?? 0) - (600.0 / 2200.0)) < 1e-6)
		#expect((slowMid.last?.time ?? 0) > (normalMid.last?.time ?? 0))
		#expect(normalMid.count == Int(((600.0 / 2200.0) * CursorGlide.hertz).rounded()))

		// Long glides clamp down to 0.45 s for normal and 0.9 s for slow.
		let wideBounds = CGRect(x: 0, y: 0, width: 4000, height: 2000)
		let longNormal = CursorGlide.path(
			from: CGPoint(x: 100, y: 500), to: CGPoint(x: 3500, y: 500), pace: .normal, bounds: wideBounds)
		let longSlow = CursorGlide.path(
			from: CGPoint(x: 100, y: 500), to: CGPoint(x: 3500, y: 500), pace: .slow, bounds: wideBounds)
		#expect(abs((longNormal.last?.time ?? 0) - CursorGlide.normalMaxDuration) < 1e-6)
		#expect(abs((longSlow.last?.time ?? 0) - CursorGlide.slowMaxDuration) < 1e-6)
	}

	@Test func arcBowsPerpendicularWithinLimitAndStaysInsideEdgeBounds() {
		let edgeCases: [(from: CGPoint, to: CGPoint)] = [
			(CGPoint(x: 100, y: 4), CGPoint(x: 1100, y: 4)),  // top edge
			(CGPoint(x: 100, y: 896), CGPoint(x: 1100, y: 896)),  // bottom edge
			(CGPoint(x: 4, y: 100), CGPoint(x: 4, y: 800)),  // left edge
			(CGPoint(x: 1436, y: 100), CGPoint(x: 1436, y: 800)),  // right edge
		]
		for edge in edgeCases {
			let steps = CursorGlide.path(from: edge.from, to: edge.to, pace: .normal, bounds: display)
			let dx = edge.to.x - edge.from.x
			let dy = edge.to.y - edge.from.y
			let distance = hypot(dx, dy)
			let nx = -dy / distance
			let ny = dx / distance
			var maxPerpendicular: CGFloat = 0

			for step in steps {
				#expect(step.point.x >= display.minX - 1e-6)
				#expect(step.point.x <= display.maxX + 1e-6)
				#expect(step.point.y >= display.minY - 1e-6)
				#expect(step.point.y <= display.maxY + 1e-6)
				let perp = abs((step.point.x - edge.from.x) * nx + (step.point.y - edge.from.y) * ny)
				maxPerpendicular = max(maxPerpendicular, perp)
			}
			#expect(maxPerpendicular > 1)
			#expect(maxPerpendicular <= min(CursorGlide.maxArc * distance, CursorGlide.maxArcPoints) + 1e-6)
		}

		// Wide travel caps perpendicular bow at maxArcPoints (56 pt) even when bounds are infinite.
		let wideSteps = CursorGlide.path(
			from: CGPoint(x: 0, y: 500), to: CGPoint(x: 2000, y: 500), pace: .normal, bounds: .infinite)
		let maxWideBow = wideSteps.map { abs($0.point.y - 500) }.max() ?? 0
		#expect(maxWideBow > 50)
		#expect(maxWideBow <= CursorGlide.maxArcPoints + 1e-6)

		// Narrow strip where neither side has room for a full arc still stays strictly inside bounds.
		let strip = CGRect(x: 0, y: 0, width: 1000, height: 10)
		let narrowSteps = CursorGlide.path(
			from: CGPoint(x: 50, y: 5), to: CGPoint(x: 950, y: 5), pace: .normal, bounds: strip)
		for step in narrowSteps {
			#expect(step.point.y >= strip.minY - 1e-6)
			#expect(step.point.y <= strip.maxY + 1e-6)
		}
	}

	@Test func instantReduceMotionAndVeryShortMovesProduceOneStep() {
		let to = CGPoint(x: 900, y: 600)
		let instant = CursorGlide.path(from: CGPoint(x: 100, y: 100), to: to, pace: .instant, bounds: display)
		#expect(instant == [GlideStep(point: to, time: 0)])

		#expect(CursorGlide.effectivePace(.slow, reduceMotion: true) == .instant)
		#expect(CursorGlide.effectivePace(.normal, reduceMotion: true) == .instant)
		#expect(CursorGlide.effectivePace(.slow, reduceMotion: false) == .slow)

		let tinyTarget = CGPoint(x: 102, y: 102)  // ~2.83 pt < 4 pt
		let short = CursorGlide.path(from: CGPoint(x: 100, y: 100), to: tinyTarget, pace: .slow, bounds: display)
		#expect(short == [GlideStep(point: tinyTarget, time: 0)])

		let same = CursorGlide.path(from: to, to: to, pace: .normal, bounds: display)
		#expect(same == [GlideStep(point: to, time: 0)])
	}

	@Test func runPostsAllStepsAndSleepsBetweenThem() {
		let steps = [
			GlideStep(point: CGPoint(x: 10, y: 20), time: 0.01),
			GlideStep(point: CGPoint(x: 30, y: 40), time: 0.03),
			GlideStep(point: CGPoint(x: 50, y: 60), time: 0.08),
		]
		var posted: [CGPoint] = []
		var sleeps: [TimeInterval] = []
		var checks = 0

		CursorGlide.run(
			steps: steps,
			isDragging: false,
			post: { posted.append($0) },
			keepGoing: { checks += 1 },
			sleep: { sleeps.append($0) })

		#expect(checks == 3)
		#expect(posted == steps.map(\.point))
		#expect(sleeps.count == 2)
		#expect(abs(sleeps[0] - 0.02) < 1e-9)
		#expect(abs(sleeps[1] - 0.05) < 1e-9)
	}

	@Test func runStopsImmediatelyWhenKeepGoingThrows() {
		struct TakeoverStop: Error, Equatable {}

		let steps = CursorGlide.path(
			from: CGPoint(x: 100, y: 100), to: CGPoint(x: 700, y: 400), pace: .normal, bounds: display)
		var posted: [CGPoint] = []
		var sleeps: [TimeInterval] = []
		var checks = 0

		#expect(throws: TakeoverStop.self) {
			try CursorGlide.run(
				steps: steps,
				isDragging: true,
				post: { posted.append($0) },
				keepGoing: {
					checks += 1
					if checks == 4 { throw TakeoverStop() }
				},
				sleep: { sleeps.append($0) })
		}

		#expect(posted.count == 3)
		#expect(sleeps.count == 3)
		#expect(posted == Array(steps.prefix(3).map(\.point)))
	}
}
