import CoreGraphics
import Foundation

/// One point of a pointer glide, with when to post it in seconds from the start.
struct GlideStep: Equatable, Sendable {
	var point: CGPoint
	var time: TimeInterval
}

/// Minimum-jerk pointer paths with a subtle, display-safe arc and a cancellable step runner
/// (docs/zen/LIVE-SCREEN-PLAN.md, part P1).
enum CursorGlide {
	/// Step rate for pointer glides (120 Hz matches ProMotion displays smoothly).
	static let hertz = 120.0
	/// Shortest glide duration for non-instant moves beyond `shortDistanceThreshold`.
	static let minDuration: TimeInterval = 0.12
	/// Longest glide duration at `.normal` pace.
	static let normalMaxDuration: TimeInterval = 0.45
	/// Longest glide duration at `.slow` pace.
	static let slowMaxDuration: TimeInterval = 0.9
	/// The arc bows out by at most this fraction of the travel distance.
	static let maxArc: CGFloat = 0.08
	/// Moves shorter than this jump straight to the target in a single step.
	static let shortDistanceThreshold: CGFloat = 4
	/// Maximum perpendicular bow in points, even on wide displays (still always ≤ `maxArc × distance`).
	static let maxArcPoints: CGFloat = 56

	/// Longest glide duration allowed for `pace`.
	static func maxDuration(for pace: PointerPace) -> TimeInterval {
		switch pace {
		case .slow: slowMaxDuration
		case .normal: normalMaxDuration
		case .instant: 0
		}
	}

	/// Effective pace once macOS Reduce Motion is accounted for (Reduce Motion always jumps straight there).
	static func effectivePace(_ pace: PointerPace, reduceMotion: Bool) -> PointerPace {
		reduceMotion ? .instant : pace
	}

	/// Minimum-jerk progress in `0…1` (`10t³ − 15t⁴ + 6t⁵`): zero velocity and acceleration at both ends.
	static func minimumJerk(_ t: Double) -> Double {
		let u = min(1, max(0, t))
		return u * u * u * (10 + u * (-15 + 6 * u))
	}

	/// Builds a smooth pointer path from `from` to `to` at `pace`, keeping any arc inside `bounds`.
	/// Coordinates are global screen points with a top-left origin.
	static func path(from: CGPoint, to: CGPoint, pace: PointerPace, bounds: CGRect) -> [GlideStep] {
		guard let pointsPerSecond = pace.pointsPerSecond, pointsPerSecond > 0 else {
			return [GlideStep(point: to, time: 0)]
		}
		let dx = to.x - from.x
		let dy = to.y - from.y
		let distance = hypot(dx, dy)
		guard distance >= shortDistanceThreshold else {
			return [GlideStep(point: to, time: 0)]
		}

		let rawDuration = TimeInterval(distance / pointsPerSecond)
		let duration = min(maxDuration(for: pace), max(minDuration, rawDuration))
		let count = max(1, Int((duration * hertz).rounded()))
		guard count > 1 else {
			return [GlideStep(point: to, time: duration)]
		}

		let tx = dx / distance
		let ty = dy / distance
		let leftNormal = CGPoint(x: -ty, y: tx)
		let rightNormal = CGPoint(x: ty, y: -tx)
		let desiredArc = min(maxArc * distance, maxArcPoints)
		let (normal, amplitude) = chooseArc(
			from: from, to: to, leftNormal: leftNormal, rightNormal: rightNormal,
			desiredAmplitude: desiredArc, count: count, bounds: bounds)

		var steps: [GlideStep] = []
		steps.reserveCapacity(count)
		for index in 1...count {
			let fraction = Double(index) / Double(count)
			let time = duration * fraction
			if index == count {
				steps.append(GlideStep(point: to, time: duration))
				continue
			}
			let progress = minimumJerk(fraction)
			let baseX = from.x + dx * CGFloat(progress)
			let baseY = from.y + dy * CGFloat(progress)
			let offset = amplitude * CGFloat(sin(.pi * progress))
			let point = CGPoint(x: baseX + normal.x * offset, y: baseY + normal.y * offset)
			steps.append(GlideStep(point: point, time: time))
		}
		return steps
	}

	/// Walks `steps`, checking `keepGoing` before each post and sleeping until the next step's timestamp.
	static func run(
		steps: [GlideStep],
		isDragging: Bool,
		post: (CGPoint) -> Void,
		keepGoing: () throws -> Void,
		sleep: (TimeInterval) -> Void
	) rethrows {
		_ = isDragging
		for index in steps.indices {
			try keepGoing()
			let step = steps[index]
			post(step.point)
			let nextIndex = index + 1
			if nextIndex < steps.count {
				let delay = steps[nextIndex].time - step.time
				if delay > 0 { sleep(delay) }
			}
		}
	}

	// MARK: - Arc selection

	/// Picks the perpendicular side with more room inside `bounds` (preferring inward toward the centre on ties)
	/// and caps the bow so no interior point leaves `bounds`.
	private static func chooseArc(
		from: CGPoint, to: CGPoint, leftNormal: CGPoint, rightNormal: CGPoint,
		desiredAmplitude: CGFloat, count: Int, bounds: CGRect
	) -> (normal: CGPoint, amplitude: CGFloat) {
		guard !bounds.isNull, !bounds.isEmpty, !bounds.isInfinite, bounds.width > 0, bounds.height > 0 else {
			return (leftNormal, desiredAmplitude)
		}
		let leftSafe = maxSafeAmplitude(
			from: from, to: to, normal: leftNormal, limit: desiredAmplitude, count: count, bounds: bounds)
		let rightSafe = maxSafeAmplitude(
			from: from, to: to, normal: rightNormal, limit: desiredAmplitude, count: count, bounds: bounds)

		if abs(leftSafe - rightSafe) > 1e-3 {
			return leftSafe > rightSafe ? (leftNormal, leftSafe) : (rightNormal, rightSafe)
		}
		let midX = (from.x + to.x) * 0.5
		let midY = (from.y + to.y) * 0.5
		let inwardDot = leftNormal.x * (bounds.midX - midX) + leftNormal.y * (bounds.midY - midY)
		return inwardDot >= 0 ? (leftNormal, leftSafe) : (rightNormal, rightSafe)
	}

	private static func maxSafeAmplitude(
		from: CGPoint, to: CGPoint, normal: CGPoint, limit: CGFloat, count: Int, bounds: CGRect
	) -> CGFloat {
		var allowed = limit
		let dx = to.x - from.x
		let dy = to.y - from.y
		for index in 1..<count {
			let progress = minimumJerk(Double(index) / Double(count))
			let weight = CGFloat(sin(.pi * progress))
			guard weight > 1e-6 else { continue }
			let bx = from.x + dx * CGFloat(progress)
			let by = from.y + dy * CGFloat(progress)
			if normal.x > 1e-9 {
				allowed = min(allowed, (bounds.maxX - bx) / (weight * normal.x))
			} else if normal.x < -1e-9 {
				allowed = min(allowed, (bx - bounds.minX) / (weight * -normal.x))
			}
			if normal.y > 1e-9 {
				allowed = min(allowed, (bounds.maxY - by) / (weight * normal.y))
			} else if normal.y < -1e-9 {
				allowed = min(allowed, (by - bounds.minY) / (weight * -normal.y))
			}
			if allowed <= 0 { return 0 }
		}
		return max(0, allowed)
	}
}
