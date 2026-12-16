import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

@Suite struct BrushRibbonTests {
	@Test func emptyAndExpiredSamplesLeaveNoStrokes() {
		let sample = BrushSample(point: .zero, time: 0)
		#expect(render([], now: 0).strokes.isEmpty)
		#expect(render([sample], now: BrushRibbon.fadeSeconds).strokes.isEmpty)
		#expect(render([sample], now: 1).strokes.isEmpty)
		#expect(BrushRibbon.prune([sample], now: BrushRibbon.fadeSeconds).isEmpty)
	}

	@Test func aStationaryBrushMakesOneFadingDot() throws {
		let point = CGPoint(x: 40, y: 20)
		let samples = [BrushSample(point: point, time: 0), BrushSample(point: point, time: 0.05)]
		let fresh = try #require(render(samples, now: 0.05).strokes.first)
		let old = try #require(render(samples, now: 0.4).strokes.first)
		#expect(render(samples, now: 0.05).strokes.count == 1)
		#expect(fresh.closed && fresh.fill == .solid && fresh.drawSeconds == 0)
		#expect(fresh.points.count == 12)
		#expect(fresh.points[0] == CGPoint(x: 43, y: 20))
		#expect(fresh.points == old.points)
		#expect(fresh.opacity == 1)
		#expect(abs(old.opacity - 0.25) < 0.000_001)
	}

	@Test func fadingBandsShareSeamsAndHaveOneRoundedHead() throws {
		let samples = line(count: 82, step: 3)
		let now = try #require(samples.last?.time)
		let bands = render(samples, now: now).strokes
		#expect((4...6).contains(bands.count))
		let tail = try #require(bands.first)
		#expect(tail.points.first == samples.first?.point)
		#expect(tail.points.first == tail.points.last)
		for (older, newer) in zip(bands, bands.dropFirst()) {
			let middle = older.points.count / 2
			#expect(older.points[middle - 1] == newer.points.first)
			#expect(older.points[middle] == newer.points.last)
			#expect(older.opacity < newer.opacity)
			#expect(older.closed && older.fill == .solid)
		}
		let head = try #require(bands.last)
		let pointer = try #require(samples.last?.point)
		#expect(head.points.filter { $0.x > pointer.x }.count == 5)
	}

	@Test func speedChangesWidthWithAResponseTime() {
		let slow = line(count: 55, step: 1)
		let fast = line(count: 55, step: 14)
		let now = slow[54].time
		let slowWidth = width(of: render(slow, now: now), at: slow[35].point.x)
		let fastWidth = width(of: render(fast, now: now), at: fast[35].point.x)
		#expect((12...14.5).contains(slowWidth))
		#expect((3...5).contains(fastWidth))

		let accelerating =
			slow
			+ (1...12).map { index in
				BrushSample(point: CGPoint(x: 54 + index * 14, y: 1), time: now + Double(index) / 120)
			}
		let ribbon = render(accelerating, now: accelerating[66].time)
		let justAfter = width(of: ribbon, at: 68)
		let later = width(of: ribbon, at: 208)
		#expect(justAfter > later && later > fastWidth)
	}

	@Test func aFastSweepConcentratesTheVisibleTrailNearTheHead() throws {
		let slow = line(count: 60, step: 1)
		let fast = line(count: 60, step: 14)
		let now = slow[59].time
		let slowBands = render(slow, now: now).strokes
		let fastBands = render(fast, now: now).strokes
		let slowTail = try #require(slowBands.first)
		let fastTail = try #require(fastBands.first)
		let fastHead = try #require(fastBands.last)
		#expect(fastTail.opacity < slowTail.opacity / 8)
		#expect(fastHead.opacity > 0.65)
	}

	@Test func inkIsStablePixelUsesTheGridAndNeonIsThinner() {
		let samples = line(count: 40, step: 3)
		let now = samples[39].time
		let later = now + 0.05
		let ink = render(samples, now: now)
		let older = render(samples, now: later)
		#expect(ink.strokes.map(\.points) == older.strokes.map(\.points))
		#expect(zip(ink.strokes, older.strokes).allSatisfy { $0.opacity > $1.opacity })

		let pixel = render(samples, now: now, style: .pixel)
		#expect(
			pixel.strokes.flatMap(\.points).allSatisfy {
				$0.x.truncatingRemainder(dividingBy: 2) == 0 && $0.y.truncatingRemainder(dividingBy: 2) == 0
			})
		let neon = render(samples, now: now, style: .neon)
		let ratio = width(of: neon, at: 60) / width(of: ink, at: 60)
		#expect((0.55...0.65).contains(ratio))
		#expect(neon.strokes.allSatisfy { $0.style == .neon && $0.colour == .mint })
	}

	@Test func warpsAndBadSamplesCannotConnectDisplays() {
		let samples = [
			BrushSample(point: .zero, time: 0),
			BrushSample(point: CGPoint(x: 10, y: 0), time: 0),
			BrushSample(point: CGPoint(x: CGFloat.nan, y: 0), time: 0.03),
			BrushSample(point: CGPoint(x: 80, y: 0), time: .infinity),
			BrushSample(point: CGPoint(x: 1_000, y: 0), time: 0.04),
			BrushSample(point: CGPoint(x: 1_000, y: 0), time: 0.045),
			BrushSample(point: CGPoint(x: 1_010, y: 0), time: 0.05),
			BrushSample(point: CGPoint(x: 1_020, y: 0), time: 1),
		]
		let segments = render(samples, now: 0.05).strokes
		#expect(segments.count == 2)
		#expect(
			segments.allSatisfy { segment in
				segment.points.allSatisfy { $0.x.isFinite && $0.y.isFinite }
					&& (segment.points.allSatisfy { $0.x < 20 } || segment.points.allSatisfy { $0.x >= 1_000 })
			})
		#expect(BrushRibbon.prune(samples, now: 0.05).count == 5)
		#expect(render(samples, now: .nan).strokes.isEmpty)
	}

	@Test func sampleBufferIsBounded() {
		let samples = line(count: 150, step: 3, rate: 300)
		let now = samples[149].time
		#expect(BrushRibbon.prune(samples, now: now) == Array(samples.suffix(120)))
		#expect(render(samples, now: now).strokes.first?.points.first == samples[30].point)
	}

	@Test func oneThousandFullBufferBuildsAreFast() {
		let samples = line(count: 120, step: 3, rate: 180)
		let now = samples[119].time
		let clock = ContinuousClock()
		let start = clock.now
		var emittedPoints = 0
		for _ in 0..<1_000 {
			for stroke in render(samples, now: now).strokes { emittedPoints += stroke.points.count }
		}
		let elapsed = start.duration(to: clock.now)
		print("Ribbon timing, 1,000 × 120 samples: \(elapsed)")
		#expect(emittedPoints >= 240_000)
		#expect(elapsed < .seconds(2))
	}

	private func render(_ samples: [BrushSample], now: TimeInterval, style: CanvasStyle = .ink) -> CanvasDrawing {
		BrushRibbon.ribbon(samples, now: now, style: style, colour: .mint)
	}

	private func line(count: Int, step: CGFloat, rate: Double = 120) -> [BrushSample] {
		(0..<count).map { BrushSample(point: CGPoint(x: CGFloat($0) * step, y: 1), time: Double($0) / rate) }
	}

	private func width(of drawing: CanvasDrawing, at x: CGFloat) -> CGFloat {
		let heights = drawing.strokes.flatMap(\.points).filter { $0.x == x }.map(\.y)
		return (heights.max() ?? 0) - (heights.min() ?? 0)
	}
}
