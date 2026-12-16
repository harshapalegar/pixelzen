import CoreGraphics
import Foundation

enum BrushRibbon: BrushRibbonBuilding {
	static let fadeSeconds = 0.7

	private static let sampleLimit = 120
	private static let bandSeconds = fadeSeconds / 6
	private static let warpDistance: CGFloat = 200
	private static let speedResponseSeconds = 0.04
	private static let minimumSampleInterval = 1.0 / 240
	private static let thinAtSpeed: CGFloat = 1_400
	private static let slowRadius: CGFloat = 7
	private static let fastRadius: CGFloat = 2
	private static let taperDistance: CGFloat = 18
	private static let cometDistance: CGFloat = 140
	private static let dotRadius: CGFloat = 3
	private static let neonScale: CGFloat = 0.6
	private static let pixelGrid: CGFloat = 2
	private static let bristleRadius: CGFloat = 0.45
	private static let capSteps = 6

	private struct Section {
		var time: TimeInterval
		var distanceFromTail: CGFloat
		var center: CGPoint
		var tangent: CGVector
		var radius: CGFloat
		var left: CGPoint
		var right: CGPoint
	}

	static func prune(_ samples: [BrushSample], now: TimeInterval) -> [BrushSample] {
		guard now.isFinite else { return [] }
		return samples.suffix(sampleLimit).filter { isVisible($0, now: now) }
	}

	static func ribbon(
		_ samples: [BrushSample], now: TimeInterval, style: CanvasStyle, colour: CanvasColour
	) -> CanvasDrawing {
		guard now.isFinite else { return CanvasDrawing() }
		var drawing = CanvasDrawing()
		var candidates = samples.suffix(sampleLimit).makeIterator()
		func nextVisible() -> BrushSample? {
			while let sample = candidates.next() {
				if isVisible(sample, now: now) { return sample }
			}
			return nil
		}
		guard var current = nextVisible() else { return drawing }

		// The fixed-size scratch buffer holds one cross-section per sample. Only the output arrays escape.
		withUnsafeTemporaryAllocation(of: Section.self, capacity: sampleLimit) { sections in
			var count = 0
			var incoming = CGVector.zero
			var distanceFromTail: CGFloat = 0
			var speed: CGFloat = 0
			let scale = style == .neon ? neonScale : 1

			while true {
				var next = nextVisible()
				while let duplicate = next, duplicate.point == current.point, duplicate.time >= current.time {
					// Once a line reaches the pointer, stationary samples must not refresh its opacity.
					if count == 0 { current = duplicate }
					next = nextVisible()
				}

				let outgoing = next.map { vector(from: current.point, to: $0.point) } ?? .zero
				let distance = hypot(outgoing.dx, outgoing.dy)
				let continues =
					next.map { $0.time >= current.time && distance > 0 && distance <= warpDistance } ?? false
				let direction = continues ? CGVector(dx: outgoing.dx / distance, dy: outgoing.dy / distance) : .zero
				if count == 0, continues, let next {
					speed = min(thinAtSpeed, distance / max(next.time - current.time, minimumSampleInterval))
				}

				let tangent = averagedDirection(incoming, direction)
				let radius = (slowRadius + (fastRadius - slowRadius) * speed / thinAtSpeed) * scale
				let taperedRadius = radius * min(1, distanceFromTail / taperDistance)
				let sectionRadius = continues ? taperedRadius : max(taperedRadius, fastRadius * scale)
				let taper = sectionRadius / radius
				let jitter = style == .ink ? bristleRadius : 0
				let leftRadius = (radius + jitter * bristle(current.time.bitPattern)) * taper
				let rightRadius = (radius + jitter * bristle(~current.time.bitPattern)) * taper
				sections.baseAddress!.advanced(by: count).initialize(
					to: Section(
						time: current.time, distanceFromTail: distanceFromTail,
						center: current.point, tangent: tangent, radius: sectionRadius,
						left: gridPoint(
							CGPoint(
								x: current.point.x - tangent.dy * leftRadius,
								y: current.point.y + tangent.dx * leftRadius),
							style: style),
						right: gridPoint(
							CGPoint(
								x: current.point.x + tangent.dy * rightRadius,
								y: current.point.y - tangent.dx * rightRadius),
							style: style)))
				count += 1

				if !continues {
					appendRun(sections, count: count, now: now, style: style, colour: colour, to: &drawing)
					sections.baseAddress!.deinitialize(count: count)
					count = 0
					distanceFromTail = 0
					speed = 0
				} else if let next {
					let interval = max(next.time - current.time, minimumSampleInterval)
					let weight = 1 - exp(-interval / speedResponseSeconds)
					speed += weight * (min(thinAtSpeed, distance / interval) - speed)
					distanceFromTail += distance
				}
				incoming = direction
				guard let next else { break }
				current = next
			}
		}
		return drawing
	}

	private static func appendRun(
		_ sections: UnsafeMutableBufferPointer<Section>, count: Int, now: TimeInterval, style: CanvasStyle,
		colour: CanvasColour, to drawing: inout CanvasDrawing
	) {
		let first = sections[0]
		if count == 1 {
			let radius = style == .neon ? dotRadius * neonScale : dotRadius
			let points = (0..<(2 * capSteps)).map { index in
				let angle = CGFloat(index) * .pi / CGFloat(capSteps)
				return gridPoint(
					CGPoint(x: first.center.x + cos(angle) * radius, y: first.center.y + sin(angle) * radius),
					style: style)
			}
			drawing.strokes.append(stroke(points, age: now - first.time, style: style, colour: colour))
			return
		}

		var start = 0
		let totalDistance = sections[count - 1].distanceFromTail
		// Both bands use the same two vertices at the seam. Only the final band gets a cap.
		for end in 1..<count {
			let isHead = end == count - 1
			guard isHead || sections[end].time - sections[start].time >= bandSeconds else { continue }
			var points: [CGPoint] = []
			points.reserveCapacity(2 * (end - start + 1) + (isHead ? capSteps - 1 : 0))
			for index in start...end { points.append(sections[index].left) }
			if isHead {
				let head = sections[end]
				for step in 1..<capSteps {
					let angle = CGFloat(step) * .pi / CGFloat(capSteps)
					let forward = sin(angle) * head.radius
					let sideways = cos(angle) * head.radius
					points.append(
						gridPoint(
							CGPoint(
								x: head.center.x + head.tangent.dx * forward - head.tangent.dy * sideways,
								y: head.center.y + head.tangent.dy * forward + head.tangent.dx * sideways),
							style: style))
				}
			}
			for index in (start...end).reversed() { points.append(sections[index].right) }
			let age = ((now - sections[start].time) + (now - sections[end].time)) / 2
			let midpoint = (sections[start].distanceFromTail + sections[end].distanceFromTail) / 2
			drawing.strokes.append(
				stroke(points, age: age, behindHead: totalDistance - midpoint, style: style, colour: colour))
			start = end
		}
	}

	private static func isVisible(_ sample: BrushSample, now: TimeInterval) -> Bool {
		sample.time.isFinite && sample.time <= now && sample.time > now - fadeSeconds
			&& sample.point.x.isFinite && sample.point.y.isFinite
	}

	private static func vector(from: CGPoint, to: CGPoint) -> CGVector {
		CGVector(dx: to.x - from.x, dy: to.y - from.y)
	}

	private static func averagedDirection(_ incoming: CGVector, _ outgoing: CGVector) -> CGVector {
		let dx = incoming.dx + outgoing.dx
		let dy = incoming.dy + outgoing.dy
		let length = hypot(dx, dy)
		return length > 0.001 ? CGVector(dx: dx / length, dy: dy / length) : outgoing
	}

	private static func bristle(_ seed: UInt64) -> CGFloat {
		var hash = seed
		hash = (hash ^ (hash >> 30)) &* 0xBF58_476D_1CE4_E5B9
		hash = (hash ^ (hash >> 27)) &* 0x94D0_49BB_1331_11EB
		hash ^= hash >> 31
		return CGFloat(hash & 0xFFFF) / 32_767.5 - 1
	}

	private static func gridPoint(_ point: CGPoint, style: CanvasStyle) -> CGPoint {
		guard style == .pixel else { return point }
		return CGPoint(x: (point.x / pixelGrid).rounded() * pixelGrid, y: (point.y / pixelGrid).rounded() * pixelGrid)
	}

	private static func stroke(
		_ points: [CGPoint], age: TimeInterval, behindHead: CGFloat = 0, style: CanvasStyle, colour: CanvasColour
	) -> CanvasStroke {
		let remaining = max(0, 1 - age / fadeSeconds)
		// Distance attenuates the far part of a fast sweep while giving every point the same time to expire.
		let distanceRatio = behindHead / cometDistance
		return CanvasStroke(
			points: points, closed: true, width: 0, fill: .solid, colour: colour,
			opacity: remaining * remaining / (1 + distanceRatio * distanceRatio), style: style, drawSeconds: 0)
	}
}
