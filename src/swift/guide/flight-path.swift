import CoreGraphics
import Foundation

// Zen's flight from the notch to a ring and back (docs/zen/SHOW-ME-PLAN.md §3). Pure geometry: every point is a
// global screen point with a top-left origin, as in `RingLayout`, and every position is the centre of Zen's sprite.

/// One display, as the flight sees it.
struct FlightDisplay: Equatable, Sendable {
	/// The whole display.
	var frame: CGRect
	/// The part below the menu bar and beside the Dock, where Zen may perch.
	var visibleFrame: CGRect
	/// The notch, the camera island or the virtual notch (top-centre of the menu bar).
	var notch: CGRect
	/// True for a real notch or camera island, false for the virtual notch.
	var hasNotch: Bool
	/// The display with the menu bar (NSScreen.screens.first).
	var isMain: Bool

	init(frame: CGRect, visibleFrame: CGRect? = nil, notch: CGRect? = nil, hasNotch: Bool = false, isMain: Bool = false)
	{
		self.frame = frame
		self.visibleFrame = visibleFrame ?? frame
		self.notch = notch ?? CGRect(x: frame.midX - 100, y: frame.minY, width: 200, height: 24)
		self.hasNotch = hasNotch
		self.isMain = isMain
	}

	/// The display `rect` is on: the one holding its centre, else the one it overlaps most, else the main one.
	static func holding(_ rect: CGRect, in displays: [FlightDisplay]) -> FlightDisplay? {
		let centre = CGPoint(x: rect.midX, y: rect.midY)
		if let found = displays.first(where: { $0.frame.contains(centre) }) { return found }
		let overlaps = displays.map { (display: $0, area: area($0.frame.intersection(rect))) }
		if let best = overlaps.max(by: { $0.area < $1.area }), best.area > 0 { return best.display }
		return displays.first(where: \.isMain) ?? displays.first
	}

	private static func area(_ rect: CGRect) -> CGFloat {
		rect.isNull ? 0 : rect.width * rect.height
	}
}

/// Where Zen rests beside a ring: its sprite and the little pixel arrow between it and the ring.
struct FlightPerch: Equatable, Sendable {
	/// Zen's sprite box.
	let spriteFrame: CGRect
	/// The pixel arrow, in the gap between the sprite and the ring.
	let arrowRect: CGRect
	/// Which way the arrow points (towards the ring).
	let arrowPoints: RingEdge
	/// The side of the ring Zen sits on.
	let side: RingCaptionSide

	var centre: CGPoint { CGPoint(x: spriteFrame.midX, y: spriteFrame.midY) }
}

/// What a flight is aimed at: the ring, the control inside it and the caption beside it (all must stay clear).
struct FlightTarget: Equatable, Sendable {
	var ring: CGRect
	var control: CGRect
	var caption: CGRect?
}

/// A quadratic Bézier from `start` to `end` with an eased clock.
struct FlightPath: Equatable, Sendable {
	/// How high the arc's middle rises above the straight line (points).
	static let peak: CGFloat = 60
	static let shortestDuration: TimeInterval = 0.45
	static let longestDuration: TimeInterval = 0.9
	/// Distances at or under this take the shortest time (points).
	static let shortDistance: CGFloat = 200
	/// Distances at or over this take the longest time (points).
	static let longDistance: CGFloat = 1500
	/// Gap between the ring and the arrow, and between the arrow and the sprite (points).
	static let ringGap: CGFloat = 6
	static let arrowGap: CGFloat = 2
	static let arrowSize: CGFloat = 14
	/// The sprite drawn by the guide's own panel (the desktop pet brings its own size).
	static let spriteSize: CGFloat = 48

	let start: CGPoint
	let control: CGPoint
	let end: CGPoint
	let duration: TimeInterval
	/// The eased clock's slope at the start: 0 for ease-in-out, more when a retarget carries Zen's speed over.
	let startSlope: CGFloat

	// MARK: - Sampling

	/// Zen's position `time` seconds into the flight (clamped to the ends).
	func point(at time: TimeInterval) -> CGPoint {
		bezier(eased(progress(time)))
	}

	/// Zen's velocity in points a second, `time` seconds into the flight (zero before and after).
	func velocity(at time: TimeInterval) -> CGVector {
		guard duration > 0, time >= 0, time <= duration else { return .zero }
		let u = progress(time)
		let s = eased(u)
		let ds = easedSlope(u) / CGFloat(duration)
		let tangent = CGVector(
			dx: 2 * (1 - s) * (control.x - start.x) + 2 * s * (end.x - control.x),
			dy: 2 * (1 - s) * (control.y - start.y) + 2 * s * (end.y - control.y))
		return CGVector(dx: tangent.dx * ds, dy: tangent.dy * ds)
	}

	/// `count + 1` evenly timed points from start to end.
	func samples(_ count: Int = 48) -> [CGPoint] {
		(0...count).map { point(at: duration * Double($0) / Double(count)) }
	}

	/// True when the whole curve is on the displays (never in the gap between two). It walks the curve in steps of
	/// at most 2 points; displays are rectangles, so a step inside one display, or one that crosses straight from one
	/// into the next, is on them all the way.
	func staysOn(_ displays: [FlightDisplay]) -> Bool {
		let polygon = hypot(control.x - start.x, control.y - start.y) + hypot(end.x - control.x, end.y - control.y)
		let count = max(48, Int((polygon / 2).rounded(.up)))
		var last = bezier(0)
		for index in 1...count {
			let next = bezier(CGFloat(index) / CGFloat(count))
			guard Self.stepStays(from: last, to: next, on: displays) else { return false }
			last = next
		}
		return true
	}

	private static func stepStays(from a: CGPoint, to b: CGPoint, on displays: [FlightDisplay]) -> Bool {
		let frames = displays.map(\.frame)
		if frames.contains(where: { holds($0, a) && holds($0, b) }) { return true }
		// Crossing a shared edge: where the step leaves a's display must already be on b's.
		for frame in frames where holds(frame, a) {
			let exit = exitPoint(from: a, to: b, leaving: frame)
			if frames.contains(where: { holds($0.insetBy(dx: -0.01, dy: -0.01), exit) && holds($0, b) }) { return true }
		}
		return false
	}

	/// The last point of the segment a → b still inside `frame` (a is inside it).
	private static func exitPoint(from a: CGPoint, to b: CGPoint, leaving frame: CGRect) -> CGPoint {
		var limit: CGFloat = 1
		let dx = b.x - a.x
		let dy = b.y - a.y
		if dx > 0 { limit = min(limit, (frame.maxX - a.x) / dx) }
		if dx < 0 { limit = min(limit, (frame.minX - a.x) / dx) }
		if dy > 0 { limit = min(limit, (frame.maxY - a.y) / dy) }
		if dy < 0 { limit = min(limit, (frame.minY - a.y) / dy) }
		return CGPoint(x: a.x + dx * max(0, limit), y: a.y + dy * max(0, limit))
	}

	private func progress(_ time: TimeInterval) -> CGFloat {
		guard duration > 0 else { return 1 }
		return CGFloat(min(1, max(0, time / duration)))
	}

	/// A cubic Hermite from 0 to 1, flat at the end, with `startSlope` at the start (smoothstep when it's 0).
	private func eased(_ u: CGFloat) -> CGFloat {
		let u2 = u * u
		let u3 = u2 * u
		return (-2 * u3 + 3 * u2) + startSlope * (u3 - 2 * u2 + u)
	}

	private func easedSlope(_ u: CGFloat) -> CGFloat {
		(-6 * u * u + 6 * u) + startSlope * (3 * u * u - 4 * u + 1)
	}

	private func bezier(_ s: CGFloat) -> CGPoint {
		let a = (1 - s) * (1 - s)
		let b = 2 * (1 - s) * s
		let c = s * s
		return CGPoint(
			x: a * start.x + b * control.x + c * end.x, y: a * start.y + b * control.y + c * end.y)
	}

	// MARK: - Timing

	/// 450 ms under 200 points, 900 ms over 1,500, linear between.
	static func duration(forDistance distance: CGFloat) -> TimeInterval {
		let share = min(1, max(0, (distance - shortDistance) / (longDistance - shortDistance)))
		return shortestDuration + (longestDuration - shortestDuration) * Double(share)
	}

	// MARK: - Planning

	/// The whole plan for a new ring: the perch, and the path there (nil with Reduce Motion: Zen just appears).
	/// Zen starts at `petSpot` when the desktop pet is out, else the notch of the target's display when it has a real
	/// one, else the main display's notch.
	static func plan(
		to target: FlightTarget, captionSide: RingCaptionSide?, displays: [FlightDisplay], petSpot: CGPoint? = nil,
		spriteSize: CGFloat = spriteSize, reduceMotion: Bool = false
	) -> (perch: FlightPerch, path: FlightPath?)? {
		guard let display = FlightDisplay.holding(target.ring, in: displays) else { return nil }
		let perch = perch(for: target, captionSide: captionSide, on: display, spriteSize: spriteSize)
		guard !reduceMotion else { return (perch, nil) }
		let from = petSpot ?? start(on: display, displays: displays)
		let avoid = keepOut(target, spriteSize: spriteSize)
		var path = between(from, perch.centre, within: displays, avoiding: avoid, arrivingFrom: perch.side)
		// No arc from the main notch stays on the displays (they only touch at a corner): come out of the target
		// display's own top instead.
		if !path.staysOn(displays), petSpot == nil, !holds(display.frame, from) {
			path = between(
				CGPoint(x: display.notch.midX, y: display.notch.midY), perch.centre, within: displays, avoiding: avoid,
				arrivingFrom: perch.side)
		}
		return (perch, path)
	}

	/// What a flight should not pass over: the ring and the caption, grown by half the sprite (Zen's centre must
	/// stay that far off them).
	static func keepOut(_ target: FlightTarget, spriteSize: CGFloat = spriteSize) -> [CGRect] {
		([target.ring] + [target.caption].compactMap { $0 }).map {
			$0.insetBy(dx: -spriteSize / 2, dy: -spriteSize / 2)
		}
	}

	/// Where a flight out of the notch starts: the middle of the target display's notch when it has a real one, else
	/// the main display's notch.
	static func start(on target: FlightDisplay, displays: [FlightDisplay]) -> CGPoint {
		let source = target.hasNotch ? target : (displays.first(where: \.isMain) ?? target)
		return CGPoint(x: source.notch.midX, y: source.notch.midY)
	}

	/// An eased arc from `from` to `to` whose middle rises `peak` points above the straight line, bent the other way,
	/// flattened or turned into an elbow when that would leave the displays or cross `avoiding` (the ring and the
	/// caption: Zen comes round them, not through them, in from the `arrivingFrom` side of the ring).
	static func between(
		_ from: CGPoint, _ to: CGPoint, within displays: [FlightDisplay], avoiding: [CGRect] = [],
		arrivingFrom side: RingCaptionSide? = nil
	) -> FlightPath {
		let dx = to.x - from.x
		let dy = to.y - from.y
		let length = hypot(dx, dy)
		let duration = duration(forDistance: length)
		let middle = CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
		func path(_ control: CGPoint) -> FlightPath {
			FlightPath(start: from, control: control, end: to, duration: duration, startSlope: 0)
		}
		guard length > 0.5 else { return path(middle) }
		// The control point sits 2 × peak off the chord's middle: a quadratic's middle is half-way to it.
		var normal = CGVector(dx: dy / length, dy: -dx / length)
		if normal.dy > 0 || (normal.dy == 0 && !leansInward(normal, at: middle, displays: displays)) {
			normal = CGVector(dx: -normal.dx, dy: -normal.dy)
		}
		var candidates: [CGPoint] = []
		for share: CGFloat in [1, 0.5, 0.25] {
			let offset = 2 * peak * share
			candidates.append(CGPoint(x: middle.x + normal.dx * offset, y: middle.y + normal.dy * offset))
			candidates.append(CGPoint(x: middle.x - normal.dx * offset, y: middle.y - normal.dy * offset))
		}
		candidates += [middle, CGPoint(x: from.x, y: to.y), CGPoint(x: to.x, y: from.y)]
		// Round the ring: the elbows and the perch itself, pushed out on the perch's side, so Zen comes in from
		// beyond the perch.
		if !avoiding.isEmpty, let side {
			let out: CGVector =
				switch side {
				case .left: CGVector(dx: -1, dy: 0)
				case .right: CGVector(dx: 1, dy: 0)
				case .above: CGVector(dx: 0, dy: -1)
				case .below: CGVector(dx: 0, dy: 1)
				}
			for base in [CGPoint(x: from.x, y: to.y), CGPoint(x: to.x, y: from.y), to] {
				for push: CGFloat in [1, 2, 4] {
					candidates.append(CGPoint(x: base.x + out.dx * peak * push, y: base.y + out.dy * peak * push))
				}
			}
		}
		return best(candidates.map(path), within: displays, avoiding: avoiding) ?? path(middle)
	}

	/// The path that crosses `avoiding` least and stays on the displays (the earliest on a tie).
	private static func best(_ paths: [FlightPath], within displays: [FlightDisplay], avoiding: [CGRect])
		-> FlightPath?
	{
		guard !avoiding.isEmpty else { return paths.first { $0.staysOn(displays) } }
		let ranked = paths.enumerated().map {
			(index: $0.offset, path: $0.element, hits: $0.element.crossings(avoiding))
		}
		.sorted { ($0.hits, $0.index) < ($1.hits, $1.index) }
		return ranked.first { $0.path.staysOn(displays) }?.path
	}

	/// How many of 64 points along the curve fall in `rects`.
	func crossings(_ rects: [CGRect]) -> Int {
		(0...64).filter { index in
			let point = bezier(CGFloat(index) / 64)
			return rects.contains { $0.contains(point) }
		}.count
	}

	/// A new path from where Zen is now (`position`, moving at `velocity` points a second) to `end`, with no jump in
	/// position or speed: it leaves along the current heading and turns towards the new perch.
	static func retarget(
		from position: CGPoint, velocity: CGVector, to end: CGPoint, within displays: [FlightDisplay],
		avoiding: [CGRect] = []
	) -> FlightPath {
		let speed = hypot(velocity.dx, velocity.dy)
		guard speed > 1 else { return between(position, end, within: displays, avoiding: avoiding) }
		let chord = hypot(end.x - position.x, end.y - position.y)
		let duration = duration(forDistance: chord)
		let heading = CGVector(dx: velocity.dx / speed, dy: velocity.dy / speed)
		// Start speed = 2 · |control − start| · slope / duration; the slope stays ≤ 3 so the clock never runs back.
		let shortest = speed * CGFloat(duration) / 6
		let lengths = [max(shortest, chord / 2), max(shortest, chord / 4), shortest]
		let paths = lengths.map { length in
			FlightPath(
				start: position,
				control: CGPoint(x: position.x + heading.dx * length, y: position.y + heading.dy * length),
				end: end, duration: duration, startSlope: speed * CGFloat(duration) / (2 * length))
		}
		return best(paths, within: displays, avoiding: avoiding) ?? paths[paths.count - 1]
	}

	// MARK: - Perch

	/// Zen's spot beside the ring: on the side opposite the caption (the left when there is none), else the next side
	/// with room; never over the ring, the control or the caption, and inside the display's visible frame.
	static func perch(
		for target: FlightTarget, captionSide: RingCaptionSide?, on display: FlightDisplay,
		spriteSize: CGFloat = spriteSize
	) -> FlightPerch {
		let bounds = display.visibleFrame.isEmpty ? display.frame : display.visibleFrame
		let first = opposite(captionSide ?? .right)
		var order = [first]
		for side in [RingCaptionSide.left, .right, .below, .above] where side != first && side != captionSide {
			order.append(side)
		}
		if let captionSide, captionSide != first { order.append(captionSide) }
		let candidates = order.map { candidate(side: $0, target: target, bounds: bounds, size: spriteSize) }
		if let free = candidates.first(where: { isClear($0, of: target, inside: bounds) }) { return free }
		// No side has room (a control nearly as big as the display): the clear corner, else the first side.
		for corner in corners(of: bounds, size: spriteSize, target: target)
		where isClear(corner, of: target, inside: bounds) {
			return corner
		}
		return candidates[0]
	}

	private static func opposite(_ side: RingCaptionSide) -> RingCaptionSide {
		switch side {
		case .right: .left
		case .left: .right
		case .below: .above
		case .above: .below
		}
	}

	/// The sprite centred on the ring along `side`, pushed in to fit the display, with the arrow in the gap.
	private static func candidate(side: RingCaptionSide, target: FlightTarget, bounds: CGRect, size: CGFloat)
		-> FlightPerch
	{
		let ring = target.ring
		let reach = ringGap + arrowSize + arrowGap
		var sprite: CGRect
		switch side {
		case .left:
			sprite = CGRect(x: ring.minX - reach - size, y: ring.midY - size / 2, width: size, height: size)
		case .right:
			sprite = CGRect(x: ring.maxX + reach, y: ring.midY - size / 2, width: size, height: size)
		case .above:
			sprite = CGRect(x: ring.midX - size / 2, y: ring.minY - reach - size, width: size, height: size)
		case .below:
			sprite = CGRect(x: ring.midX - size / 2, y: ring.maxY + reach, width: size, height: size)
		}
		// Slide along the ring's edge (never away from it) to stay on the display.
		switch side {
		case .left, .right: sprite.origin.y = clamp(sprite.minY, length: size, lower: bounds.minY, upper: bounds.maxY)
		case .above, .below: sprite.origin.x = clamp(sprite.minX, length: size, lower: bounds.minX, upper: bounds.maxX)
		}
		let arrow: CGRect
		let points: RingEdge
		switch side {
		case .left, .right:
			let y = clamp(
				overlapMiddle(sprite.minY, sprite.maxY, ring.minY, ring.maxY) - arrowSize / 2, length: arrowSize,
				lower: sprite.minY, upper: sprite.maxY)
			let x = side == .left ? ring.minX - ringGap - arrowSize : ring.maxX + ringGap
			arrow = CGRect(x: x, y: y, width: arrowSize, height: arrowSize)
			points = side == .left ? .right : .left
		case .above, .below:
			let x = clamp(
				overlapMiddle(sprite.minX, sprite.maxX, ring.minX, ring.maxX) - arrowSize / 2, length: arrowSize,
				lower: sprite.minX, upper: sprite.maxX)
			let y = side == .above ? ring.minY - ringGap - arrowSize : ring.maxY + ringGap
			arrow = CGRect(x: x, y: y, width: arrowSize, height: arrowSize)
			points = side == .above ? .bottom : .top
		}
		return FlightPerch(spriteFrame: sprite, arrowRect: arrow, arrowPoints: points, side: side)
	}

	/// The display's four corners, farthest from the ring first, each with its arrow on the side facing the ring.
	private static func corners(of bounds: CGRect, size: CGFloat, target: FlightTarget) -> [FlightPerch] {
		let inset: CGFloat = 8
		let xs = [bounds.minX + inset, bounds.maxX - inset - size]
		let ys = [bounds.minY + inset, bounds.maxY - inset - size]
		let ring = target.ring
		var result: [FlightPerch] = []
		for x in xs {
			for y in ys {
				let sprite = CGRect(x: x, y: y, width: size, height: size)
				let pointsRight = ring.midX > sprite.midX
				let arrowX = pointsRight ? sprite.maxX + arrowGap : sprite.minX - arrowGap - arrowSize
				let arrow = CGRect(x: arrowX, y: sprite.midY - arrowSize / 2, width: arrowSize, height: arrowSize)
				result.append(
					FlightPerch(
						spriteFrame: sprite, arrowRect: arrow, arrowPoints: pointsRight ? .right : .left,
						side: pointsRight ? .left : .right))
			}
		}
		let ringCentre = CGPoint(x: ring.midX, y: ring.midY)
		return result.sorted {
			hypot($0.centre.x - ringCentre.x, $0.centre.y - ringCentre.y)
				> hypot($1.centre.x - ringCentre.x, $1.centre.y - ringCentre.y)
		}
	}

	private static func isClear(_ perch: FlightPerch, of target: FlightTarget, inside bounds: CGRect) -> Bool {
		let footprint = perch.spriteFrame.union(perch.arrowRect)
		guard inside(footprint, bounds) else { return false }
		for keepOut in [target.ring, target.control] + [target.caption].compactMap({ $0 })
		where keepOut.intersects(perch.spriteFrame) || keepOut.intersects(perch.arrowRect) {
			return false
		}
		return true
	}

	// MARK: - Helpers

	/// Picks the up-ish normal for a vertical chord: the one heading towards the middle of the displays.
	private static func leansInward(_ normal: CGVector, at point: CGPoint, displays: [FlightDisplay]) -> Bool {
		let all = displays.map(\.frame).reduce(CGRect.null) { $0.union($1) }
		guard !all.isNull else { return true }
		return (all.midX - point.x) * normal.dx >= 0
	}

	private static func overlapMiddle(_ a0: CGFloat, _ a1: CGFloat, _ b0: CGFloat, _ b1: CGFloat) -> CGFloat {
		let low = max(a0, b0)
		let high = min(a1, b1)
		return low <= high ? (low + high) / 2 : (a0 + a1) / 2
	}

	private static func clamp(_ origin: CGFloat, length: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
		min(max(origin, lower), max(lower, upper - length))
	}

	private static func inside(_ rect: CGRect, _ bounds: CGRect) -> Bool {
		rect.minX >= bounds.minX && rect.maxX <= bounds.maxX && rect.minY >= bounds.minY && rect.maxY <= bounds.maxY
	}

	/// `contains` that also counts the far edges, so a point on a shared border is on a display.
	static func holds(_ frame: CGRect, _ point: CGPoint) -> Bool {
		point.x >= frame.minX && point.x <= frame.maxX && point.y >= frame.minY && point.y <= frame.maxY
	}
}
