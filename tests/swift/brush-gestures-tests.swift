import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

@Suite struct BrushGesturesTests {
	private struct Noise {
		var seed: UInt64

		mutating func offset(_ amplitude: CGFloat) -> CGFloat {
			seed = seed &* 6_364_136_223_846_793_005 &+ 1
			return (CGFloat(seed >> 40) / 8_388_608 - 1) * amplitude
		}
	}

	@Test func openAndOverlappingLoopsOfDifferentSizesAndSpeeds() {
		for radius in [CGFloat(11), 20, 60] {
			for sweep in [CGFloat(343), -343, 360, -360, 379, -379] {
				let stroke = circle(
					center: CGPoint(x: -90, y: 80), radius: radius, sweep: sweep,
					count: sweep > 0 ? 61 : 115, duration: sweep > 0 ? 1 : 0.18,
					noise: 0.25, seed: 417)
				guard case .loop(let frame) = BrushGestures.gesture(in: stroke) else {
					Issue.record("Missed a \(sweep)° loop with radius \(radius)")
					continue
				}
				#expect(abs(frame.width - 2 * radius) < 2)
				#expect(abs(frame.height - 2 * radius) < 2)
			}
		}
	}

	@Test(arguments: [0.0, 8.0, -8.0, 20.0])
	func underlineAngle(degrees: Double) {
		let stroke = line(length: 100, angle: degrees, speed: 320, noise: 0.3, seed: 96)
		if abs(degrees) == 20 {
			#expect(BrushGestures.gesture(in: stroke) == nil)
		} else {
			#expect(
				BrushGestures.gesture(in: stroke)
					== .underline(from: stroke[0].point, to: stroke[stroke.count - 1].point))
		}
	}

	@Test func flickUsesTheSpeedAtTheEndAndWinsOverUnderline() {
		let fastHorizontal = line(length: 95, angle: 0, speed: 1_100)
		#expect(BrushGestures.gesture(in: fastHorizontal) == .flick(from: .zero, to: CGPoint(x: 95, y: 0)))
		for count in [12, 60, 150] {
			let slow = line(length: 96, angle: 44, speed: 790, count: count)
			let fast = line(length: 96, angle: 44, speed: 820, count: count)
			#expect(BrushGestures.gesture(in: slow) == nil)
			#expect(BrushGestures.gesture(in: fast) == .flick(from: fast[0].point, to: fast[count - 1].point))
		}

		let fastFinish = [
			BrushSample(point: .zero, time: 0),
			BrushSample(point: CGPoint(x: 0, y: 60), time: 0.4),
			BrushSample(point: CGPoint(x: 0, y: 100), time: 0.43),
		]
		#expect(BrushGestures.gesture(in: fastFinish) == .flick(from: .zero, to: fastFinish[2].point))
		let stopped = fastFinish + [BrushSample(point: fastFinish[2].point, time: 0.7)]
		#expect(BrushGestures.gesture(in: stopped) == nil)
	}

	/// Moving to the thing and then circling or underlining it is one stroke: the travel at the start is left out.
	@Test func aLeadInBeforeALoopOrAnUnderlineIsLeftOut() {
		// From a button's centre out to its edge, then a 387° loop around it (as the live harness drew it).
		let centre = CGPoint(x: 400, y: 300)
		let start = CGPoint(x: centre.x + 105 * cos(-0.6), y: centre.y + 73.5 * sin(-0.6))
		var stroke = line(
			from: centre, length: hypot(start.x - centre.x, start.y - centre.y),
			angle: Double(atan2(start.y - centre.y, start.x - centre.x)) * 180 / .pi, speed: 600, count: 12)
		let offset = stroke.last?.time ?? 0
		stroke += (1...108).map { index in
			let t = Double(index) / 108
			let angle = -0.6 + t * 2.15 * .pi
			return BrushSample(
				point: CGPoint(x: centre.x + 105 * cos(angle), y: centre.y + 73.5 * sin(angle)), time: offset + t * 0.9)
		}
		guard case .loop(let frame) = BrushGestures.gesture(in: stroke) else {
			Issue.record("Missed a loop after a lead-in")
			return
		}
		#expect(frame.insetBy(dx: -3, dy: -3).contains(CGRect(x: 295, y: 226.5, width: 210, height: 147)))

		// From the centre of a label back to its left end, then slowly along under it.
		let back = line(from: CGPoint(x: 500, y: 330), length: 75, angle: 180, speed: 900, count: 10)
		let along = line(from: CGPoint(x: 425, y: 330), length: 150, angle: 0, speed: 210, count: 40)
		let underline =
			back
			+ along.dropFirst().map {
				BrushSample(point: $0.point, time: $0.time + (back.last?.time ?? 0))
			}
		guard case .underline(let from, let to) = BrushGestures.gesture(in: underline) else {
			Issue.record("Missed an underline after a lead-in")
			return
		}
		#expect(abs(from.x - 425) < 6 && abs(to.x - 575) < 1)
	}

	@Test func rejectsShortCurvedAndDegenerateStrokes() {
		let shortUnderline = line(length: 39, angle: 0, speed: 300)
		let shortFlick = line(length: 59, angle: 40, speed: 1_200)
		let c = circle(center: .zero, radius: 40, sweep: 285, count: 80, duration: 0.7)
		let tiny = circle(center: .zero, radius: 4, sweep: 360, count: 20, duration: 0.2, noise: 1, seed: 5)
		let figureEight = (0...100).map { index in
			let angle = CGFloat(index) * .pi / 50
			return BrushSample(point: CGPoint(x: 45 * sin(angle), y: 25 * sin(2 * angle)), time: Double(index) / 90)
		}
		let scribble = [
			CGPoint.zero, CGPoint(x: 30, y: 39), CGPoint(x: 25, y: -30), CGPoint(x: 60, y: 32), CGPoint(x: 90, y: 4),
		].enumerated().map { BrushSample(point: $0.element, time: Double($0.offset) / 70) }
		let bow = (0...40).map { index in
			let fraction = CGFloat(index) / 40
			return BrushSample(point: CGPoint(x: 110 * fraction, y: 12 * sin(.pi * fraction)), time: Double(index) / 70)
		}
		for stroke in [[], shortUnderline, shortFlick, c, tiny, figureEight, scribble, bow] {
			#expect(BrushGestures.gesture(in: stroke) == nil)
		}
		let broken = [BrushSample(point: .zero, time: 0), BrushSample(point: CGPoint(x: CGFloat.nan, y: 100), time: 1)]
		#expect(BrushGestures.gesture(in: broken) == nil)
		let instantaneous = [BrushSample(point: .zero, time: 1), BrushSample(point: CGPoint(x: 0, y: 100), time: 1)]
		#expect(BrushGestures.gesture(in: instantaneous) == nil)
	}

	@Test func loopChoosesTheMostEnclosedControlThenTheSmallest() throws {
		let stroke = circle(center: CGPoint(x: 100, y: 100), radius: 50, sweep: 372, count: 80, duration: 0.75)
		let gesture = try #require(BrushGestures.gesture(in: stroke))
		guard case .loop(let bounds) = gesture else {
			Issue.record("Expected a loop")
			return
		}
		let window = fixture(x: 20, y: 20, width: 160, height: 160, kind: "AXWindow")
		let panel = fixture(x: 75, y: 73, width: 50, height: 54, kind: "AXGroup")
		let button = fixture(x: 78, y: 86, width: 18, height: 19, kind: "AXButton")
		let overlapsButton = fixture(x: 42, y: 87, width: 37, height: 20, kind: "AXTextField")
		let inCorner = fixture(x: 53, y: 53, width: 8, height: 8, kind: "AXImage")

		let snap = BrushGestures.snap(
			gesture, stroke: stroke, control: { _ in nil },
			controls: { queried in
				#expect(queried == bounds)
				return [inCorner, window, overlapsButton, panel, button]
			})
		#expect(snap == .ring(frame: button.frame, kind: button.kind))
		let cornerOnly = BrushGestures.snap(
			gesture, stroke: stroke, control: { _ in nil }, controls: { _ in [inCorner, window] })
		guard case .freeform = cornerOnly else {
			Issue.record("An outlying candidate snapped to the loop")
			return
		}
	}

	@Test func underlineNeedsHalfOverlapAndAnEdgeAboveWithinFourteenPoints() throws {
		let stroke = [
			BrushSample(point: CGPoint(x: 100, y: 70), time: 0),
			BrushSample(point: CGPoint(x: 0, y: 70), time: 0.3),
		]
		let gesture = try #require(BrushGestures.gesture(in: stroke))
		let exact = fixture(x: 0, y: 36, width: 50, height: 20, kind: "AXStaticText")
		#expect(snap(gesture, stroke: stroke, hit: [exact]) == .underline(under: exact.frame))

		let tooFar = fixture(x: 0, y: 35, width: 80, height: 20, kind: "AXStaticText")
		let tooNarrow = fixture(x: 0, y: 42, width: 49, height: 20, kind: "AXStaticText")
		let aboveEdge = fixture(x: 0, y: 40, width: 98, height: 40, kind: "AXGroup")
		for target in [tooFar, tooNarrow, aboveEdge] {
			guard case .freeform = snap(gesture, stroke: stroke, hit: [target]) else {
				Issue.record("Unexpected underline for \(target.frame)")
				continue
			}
		}
		let nearer = fixture(x: 22, y: 49, width: 72, height: 18, kind: "AXTextField")
		#expect(snap(gesture, stroke: stroke, hit: [nearer, exact]) == .underline(under: nearer.frame))
	}

	@Test func flickHitsOnlyTheEndpointAndUnmatchedStrokesStayFreeform() throws {
		let stroke = line(length: 500, angle: 55, speed: 1_300, count: 150, noise: 0.4, seed: 601)
		let gesture = try #require(BrushGestures.gesture(in: stroke))
		let start = stroke[0].point
		let end = stroke[149].point
		let target = fixture(x: end.x - 5, y: end.y - 5, width: 10, height: 10, kind: "AXButton")
		let arrow = BrushGestures.snap(
			gesture, stroke: stroke,
			control: { point in
				#expect(point == end)
				return target
			}, controls: { _ in [] })
		#expect(arrow == .arrow(from: start, to: target.frame))

		let missesEnd = fixture(x: start.x - 5, y: start.y - 5, width: 10, height: 10, kind: "AXButton")
		guard case .freeform(let points) = snap(gesture, stroke: stroke, hit: [missesEnd]) else {
			Issue.record("The flick snapped to the start")
			return
		}
		#expect(points.count == 64)
		#expect(points.first == start)
		#expect(points.last == end)
		let repeatSnap = snap(gesture, stroke: stroke, hit: [])
		#expect(repeatSnap == .freeform(points))
	}

	@Test func snapsAtLeastEighteenOfTwentySeededVariantsPerGesture() {
		var loops = 0
		var underlines = 0
		var flicks = 0
		for trial in 0..<20 {
			let index = CGFloat(trial)
			let seed = UInt64(trial + 100)
			let center = CGPoint(x: 160 + 3 * index, y: 100 - index)
			let radius = 18 + index * 1.45
			let sweep = (342 + index * 2) * (trial.isMultiple(of: 2) ? 1 : -1)
			let loop = circle(
				center: center, radius: radius, sweep: sweep, count: 26 + trial * 3,
				duration: 0.2 + Double(trial) * 0.04,
				noise: 1.3, seed: seed)
			let inner = fixture(x: center.x - 7, y: center.y - 6, width: 14, height: 12, kind: "AXButton")
			let outer = fixture(
				x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2, kind: "AXGroup")
			if let gesture = BrushGestures.gesture(in: loop),
				snap(gesture, stroke: loop, candidates: [outer, inner]) == .ring(frame: inner.frame, kind: inner.kind)
			{
				loops += 1
			}

			let length = 54 + 3 * index
			let lineStart = CGPoint(x: 30, y: 180)
			let angle = -8 + Double(trial) * 0.85
			let underline = line(
				from: lineStart, length: length, angle: angle, speed: 250 + index * 8, count: 22 + trial * 2,
				noise: 0.7, seed: seed)
			let lineMidY = lineStart.y + length * sin(CGFloat(angle) * .pi / 180) / 2
			let label = fixture(x: 25, y: lineMidY - 25, width: length + 12, height: 18, kind: "AXStaticText")
			if let gesture = BrushGestures.gesture(in: underline),
				snap(gesture, stroke: underline, hit: [label]) == .underline(under: label.frame)
			{
				underlines += 1
			}

			let flick = line(
				length: 65 + index * 4, angle: -70 + Double(trial) * 11, speed: 950 + index * 29, count: 16 + trial * 2,
				noise: 0.8, seed: seed)
			let end = flick[flick.count - 1].point
			let button = fixture(x: end.x - 8, y: end.y - 8, width: 16, height: 16, kind: "AXButton")
			if let gesture = BrushGestures.gesture(in: flick),
				snap(gesture, stroke: flick, hit: [button]) == .arrow(from: flick[0].point, to: button.frame)
			{
				flicks += 1
			}
		}
		print("Noisy snaps: loop \(loops)/20, underline \(underlines)/20, flick \(flicks)/20")
		#expect(loops >= 18)
		#expect(underlines >= 18)
		#expect(flicks >= 18)
	}

	private func circle(
		center: CGPoint, radius: CGFloat, sweep: CGFloat, count: Int, duration: Double, noise: CGFloat = 0,
		seed: UInt64 = 1
	) -> [BrushSample] {
		var random = Noise(seed: seed)
		return (0..<count).map { index in
			let fraction = pow(Double(index) / Double(count - 1), 1.4)
			let angle = 0.37 + sweep * .pi / 180 * CGFloat(fraction)
			let point = CGPoint(
				x: center.x + cos(angle) * radius + random.offset(noise),
				y: center.y + sin(angle) * radius + random.offset(noise))
			return BrushSample(point: point, time: fraction * duration)
		}
	}

	private func line(
		from start: CGPoint = .zero, length: CGFloat, angle: Double, speed: CGFloat, count: Int = 35,
		noise: CGFloat = 0, seed: UInt64 = 1
	) -> [BrushSample] {
		let radians = CGFloat(angle) * .pi / 180
		var random = Noise(seed: seed)
		return (0..<count).map { index in
			let fraction = pow(Double(index) / Double(count - 1), 1.3)
			let arc = CGFloat(fraction) * length
			let offset = index == 0 || index == count - 1 ? 0 : random.offset(noise)
			return BrushSample(
				point: CGPoint(
					x: start.x + cos(radians) * arc - sin(radians) * offset,
					y: start.y + sin(radians) * arc + cos(radians) * offset),
				time: Double(arc / speed))
		}
	}

	private func fixture(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, kind: String) -> BrushControl {
		BrushControl(frame: CGRect(x: x, y: y, width: width, height: height), kind: kind, label: "")
	}

	private func snap(
		_ gesture: BrushGesture, stroke: [BrushSample], hit: [BrushControl] = [], candidates: [BrushControl] = []
	) -> BrushSnap {
		BrushGestures.snap(
			gesture, stroke: stroke, control: { point in hit.first { $0.frame.contains(point) } },
			controls: { _ in candidates })
	}
}
