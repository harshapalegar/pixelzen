import CoreGraphics
import Foundation

enum BrushGestures: BrushGestureRecognising {
	// A 4 pt stride evens out event rates. Cap the work for a long presentation stroke.
	private static let sampleSpacing: CGFloat = 4
	private static let maximumIntervals = 512
	// Reject tiny circles and require nearly one signed revolution with a small opening.
	private static let minimumLoopSpan: CGFloat = 18
	private static let loopClosureFraction: CGFloat = 0.20
	private static let minimumLoopTurn = 300.0 * Double.pi / 180
	// Permit hand wobble, but reject detours and bowed strokes that have a straight-looking chord.
	private static let minimumStraightness: CGFloat = 0.93
	private static let lineToleranceFraction: CGFloat = 0.08
	// An underline should span a short label and stay close to horizontal.
	private static let minimumUnderlineLength: CGFloat = 40
	private static let maximumUnderlineAngle = 12.0 * Double.pi / 180
	// A flick needs enough travel to show intent, with speed measured over its last 35% by distance.
	private static let minimumFlickLength: CGFloat = 60
	private static let minimumFlickSpeed: CGFloat = 800
	private static let flickTailFraction: CGFloat = 0.35
	// Reject enclosing panels, and use a 5×5 grid to estimate which control lies most inside the stroke.
	private static let maximumControlScale: CGFloat = 1.25
	private static let coverageGrid = 5
	private static let minimumLoopCoverage = 0.5
	// Probe a few columns at three heights inside the expected gap above an underline.
	private static let probeFractions: [CGFloat] = [0.05, 0.25, 0.5, 0.75, 0.95]
	private static let probeHeights: [CGFloat] = [1, 6, 14.5]
	private static let maximumUnderlineGap: CGFloat = 14
	private static let minimumUnderlineOverlap: CGFloat = 0.5
	// One light moving average and a bounded number of points keep freeform playback inexpensive.
	private static let maximumFreeformPoints = 64
	private static let freeformNeighborWeight: CGFloat = 0.25

	static func gesture(in stroke: [BrushSample]) -> BrushGesture? {
		let path = resample(stroke)
		guard path.count >= 2 else { return nil }
		return recognise(path) ?? afterLeadIn(path)
	}

	// The pointer often travels to the thing first and then circles or underlines it, all in one stroke (2026-12-07,
	// live: a loop and an underline that each began with the move to their start were missed). The travel may turn a
	// little, never as much as drawing does: a figure-eight or a scribble isn't a lead-in.
	private static let maximumLeadInTurn = 200.0 * Double.pi / 180
	private static let leadInCorner = 60.0 * Double.pi / 180

	private static func afterLeadIn(_ path: [BrushSample]) -> BrushGesture? {
		guard path.count >= 6 else { return nil }
		// A loop after the travel: the shortest lead-in that leaves a closed loop.
		for start in 1..<(path.count - 3) {
			if start >= 2, abs(totalTurn(Array(path[...start]))) > maximumLeadInTurn { break }
			if case .loop(let bounds)? = recognise(Array(path[start...])) { return .loop(bounds: bounds) }
		}
		// A line after the travel: what follows the last sharp corner.
		var corner = path.count - 3
		while corner >= 2 {
			let before = heading(from: path[corner - 2].point, to: path[corner].point)
			let after = heading(from: path[corner].point, to: path[corner + 2].point)
			let delta = after - before
			if abs(atan2(sin(delta), cos(delta))) >= leadInCorner { break }
			corner -= 1
		}
		guard corner >= 2, abs(totalTurn(Array(path[...corner]))) <= maximumLeadInTurn else { return nil }
		switch recognise(Array(path[corner...])) {
		case .underline(let from, let to)?: return .underline(from: from, to: to)
		case .flick(let from, let to)?: return .flick(from: from, to: to)
		default: return nil
		}
	}

	private static func recognise(_ path: [BrushSample]) -> BrushGesture? {
		guard path.count >= 2, let first = path.first, let last = path.last else { return nil }
		let chord = distance(first.point, last.point)
		let frame = bounds(of: path)
		if path.count >= 3, min(frame.width, frame.height) >= minimumLoopSpan,
			chord <= max(frame.width, frame.height) * loopClosureFraction,
			abs(totalTurn(path)) > minimumLoopTurn
		{
			return .loop(bounds: frame)
		}

		guard chord >= minimumUnderlineLength, isStraight(path, chord: chord) else { return nil }
		let dx = last.point.x - first.point.x
		let dy = last.point.y - first.point.y
		// A fast horizontal flick can meet both tests. Use its speed to disambiguate.
		if chord >= minimumFlickLength, tailSpeed(path) > minimumFlickSpeed {
			return .flick(from: first.point, to: last.point)
		}
		if atan2(abs(dy), abs(dx)) <= maximumUnderlineAngle {
			return .underline(from: first.point, to: last.point)
		}
		return nil
	}

	static func snap(
		_ gesture: BrushGesture, stroke: [BrushSample], control: (CGPoint) -> BrushControl?,
		controls: (CGRect) -> [BrushControl]
	) -> BrushSnap {
		switch gesture {
		case .loop(let bounds):
			let path = resample(stroke)
			if let target = ringTarget(path: path, bounds: bounds, candidates: controls(bounds)) {
				return .ring(frame: target.frame, kind: target.kind)
			}
			return .freeform(freeform(path))
		case .underline(let from, let to):
			if let target = underlineTarget(from: from, to: to, control: control) {
				return .underline(under: target)
			}
		case .flick(let from, let to):
			if valid(from), valid(to), let target = control(to), valid(target.frame) {
				return .arrow(from: from, to: target.frame)
			}
		}
		return .freeform(freeform(resample(stroke)))
	}

	private static func resample(_ stroke: [BrushSample]) -> [BrushSample] {
		guard let first = stroke.first, valid(first.point), first.time.isFinite else { return [] }
		var length: CGFloat = 0
		var previous = first
		for sample in stroke.dropFirst() {
			guard valid(sample.point), sample.time.isFinite, sample.time >= previous.time else { return [] }
			length += distance(previous.point, sample.point)
			previous = sample
		}
		guard length.isFinite else { return [] }
		guard length > 0 else { return [first] }

		let intervals = max(1, Int(min(CGFloat(maximumIntervals), (length / sampleSpacing).rounded(.up))))
		let spacing = length / CGFloat(intervals)
		var path = [first]
		path.reserveCapacity(intervals + 1)
		var traversed: CGFloat = 0
		previous = first
		for sample in stroke.dropFirst() {
			let segment = distance(previous.point, sample.point)
			let end = traversed + segment
			while path.count < intervals, CGFloat(path.count) * spacing <= end, segment > 0 {
				let fraction = (CGFloat(path.count) * spacing - traversed) / segment
				let point = interpolate(previous.point, sample.point, fraction: fraction)
				let time = previous.time + (sample.time - previous.time) * fraction
				path.append(BrushSample(point: point, time: time))
			}
			traversed = end
			previous = sample
		}
		path.append(previous)
		return path
	}

	private static func totalTurn(_ path: [BrushSample]) -> CGFloat {
		var turn: CGFloat = 0
		var previousHeading = heading(from: path[0].point, to: path[1].point)
		// A two-step heading spans about 8 pt, muting little turns from hand jitter.
		for index in 2..<path.count {
			let angle = heading(from: path[index - 2].point, to: path[index].point)
			let delta = angle - previousHeading
			turn += atan2(sin(delta), cos(delta))
			previousHeading = angle
		}
		let last = heading(from: path[path.count - 2].point, to: path[path.count - 1].point) - previousHeading
		return turn + atan2(sin(last), cos(last))
	}

	private static func isStraight(_ path: [BrushSample], chord: CGFloat) -> Bool {
		let start = path[0].point
		let end = path[path.count - 1].point
		let dx = (end.x - start.x) / chord
		let dy = (end.y - start.y) / chord
		let tolerance = chord * lineToleranceFraction
		var length: CGFloat = 0
		var previous = start
		for sample in path.dropFirst() {
			let point = sample.point
			guard abs(dx * (point.y - start.y) - dy * (point.x - start.x)) <= tolerance else { return false }
			length += distance(previous, point)
			previous = point
		}
		return chord / length >= minimumStraightness
	}

	private static func tailSpeed(_ path: [BrushSample]) -> CGFloat {
		let start = CGFloat(path.count - 1) * (1 - flickTailFraction)
		let index = Int(start)
		let fraction = start - CGFloat(index)
		let first = path[index]
		let second = path[index + 1]
		let last = path[path.count - 1]
		let elapsed = (last.time - first.time) - (second.time - first.time) * fraction
		guard elapsed.isFinite, elapsed > 0 else { return 0 }
		return distance(interpolate(first.point, second.point, fraction: fraction), last.point) / elapsed
	}

	private static func ringTarget(
		path: [BrushSample], bounds: CGRect, candidates: [BrushControl]
	) -> BrushControl? {
		guard path.count >= 3, valid(bounds) else { return nil }
		var best: BrushControl?
		var bestCoverage = 0
		var bestArea = CGFloat.infinity
		for candidate in candidates {
			let frame = candidate.frame
			guard valid(frame), bounds.intersects(frame),
				frame.width <= bounds.width * maximumControlScale,
				frame.height <= bounds.height * maximumControlScale
			else { continue }
			let coverage = coveredGridPoints(of: frame, in: path)
			guard Double(coverage) / Double(coverageGrid * coverageGrid) >= minimumLoopCoverage else { continue }
			let area = frame.width * frame.height
			if coverage > bestCoverage || (coverage == bestCoverage && area < bestArea) {
				best = candidate
				bestCoverage = coverage
				bestArea = area
			}
		}
		return best
	}

	private static func coveredGridPoints(of frame: CGRect, in path: [BrushSample]) -> Int {
		var covered = 0
		for row in 0..<coverageGrid {
			let y = frame.minY + (CGFloat(row) + 0.5) * frame.height / CGFloat(coverageGrid)
			for column in 0..<coverageGrid {
				let x = frame.minX + (CGFloat(column) + 0.5) * frame.width / CGFloat(coverageGrid)
				if encloses(CGPoint(x: x, y: y), path: path) { covered += 1 }
			}
		}
		return covered
	}

	private static func encloses(_ point: CGPoint, path: [BrushSample]) -> Bool {
		// Winding number keeps the interior filled when the end slightly overshoots the start.
		var winding = 0
		var previous = path[path.count - 1].point
		for sample in path {
			let next = sample.point
			if (previous.y > point.y) != (next.y > point.y) {
				let fraction = (point.y - previous.y) / (next.y - previous.y)
				if point.x < previous.x + fraction * (next.x - previous.x) {
					winding += next.y > previous.y ? 1 : -1
				}
			}
			previous = next
		}
		return winding != 0
	}

	private static func underlineTarget(
		from: CGPoint, to: CGPoint, control: (CGPoint) -> BrushControl?
	) -> CGRect? {
		let span = abs(to.x - from.x)
		guard valid(from), valid(to), span.isFinite, span > 0 else { return nil }
		let left = min(from.x, to.x)
		let right = max(from.x, to.x)
		var best: CGRect?
		var bestGap = CGFloat.infinity
		var bestOverlap: CGFloat = 0
		for fraction in probeFractions {
			let point = interpolate(from, to, fraction: fraction)
			for height in probeHeights {
				let probe = CGPoint(x: point.x, y: point.y - height)
				guard let frame = control(probe)?.frame, valid(frame) else { continue }
				let overlapStart = max(left, frame.minX)
				let overlapEnd = min(right, frame.maxX)
				let overlap = overlapEnd - overlapStart
				guard overlap >= span * minimumUnderlineOverlap else { continue }
				let midpoint = overlapStart + overlap / 2
				let y = interpolate(from, to, fraction: (midpoint - from.x) / (to.x - from.x)).y
				let gap = y - frame.maxY
				guard (0...maximumUnderlineGap).contains(gap) else { continue }
				if gap < bestGap || (gap == bestGap && overlap > bestOverlap) {
					best = frame
					bestGap = gap
					bestOverlap = overlap
				}
			}
		}
		return best
	}

	private static func freeform(_ path: [BrushSample]) -> [CGPoint] {
		guard path.count > 2 else { return path.map(\.point) }
		let count = min(path.count, maximumFreeformPoints)
		return (0..<count).map { offset in
			let index = offset * (path.count - 1) / (count - 1)
			let point = path[index].point
			guard index > 0, index < path.count - 1 else { return point }
			let neighborMidpoint = interpolate(path[index - 1].point, path[index + 1].point, fraction: 0.5)
			return interpolate(point, neighborMidpoint, fraction: 2 * freeformNeighborWeight)
		}
	}

	private static func bounds(of path: [BrushSample]) -> CGRect {
		var rect = CGRect.null
		for sample in path { rect = rect.union(CGRect(origin: sample.point, size: .zero)) }
		return rect
	}

	private static func valid(_ point: CGPoint) -> Bool {
		point.x.isFinite && point.y.isFinite
	}

	private static func valid(_ frame: CGRect) -> Bool {
		frame.minX.isFinite && frame.minY.isFinite && frame.maxX.isFinite && frame.maxY.isFinite
			&& !frame.isEmpty
	}

	private static func distance(_ from: CGPoint, _ to: CGPoint) -> CGFloat {
		hypot(to.x - from.x, to.y - from.y)
	}

	private static func heading(from: CGPoint, to: CGPoint) -> CGFloat {
		atan2(to.y - from.y, to.x - from.x)
	}

	private static func interpolate(_ from: CGPoint, _ to: CGPoint, fraction: CGFloat) -> CGPoint {
		CGPoint(x: from.x + (to.x - from.x) * fraction, y: from.y + (to.y - from.y) * fraction)
	}
}
