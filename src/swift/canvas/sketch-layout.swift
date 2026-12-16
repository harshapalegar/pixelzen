import AppKit

/// Lays out Zen's explanation sketches (`SketchShape`) as pure `CanvasDrawing` values (docs/zen/SKETCH-PLAN.md,
/// package S2). Deterministic for a given `SketchPlacement.seed`; everything stays inside `placement.screen`.
enum SketchLayout: SketchLayingOut {
	private static let strokeWidth: CGFloat = 3
	private static let shapePadding: CGFloat = 10
	private static let labelMaxCharacters = 40
	private static let labelFontSize: CGFloat = 15
	private static let cardTitleFontSize: CGFloat = 15
	private static let cardBodyFontSize: CGFloat = 13
	private static let cardMaxWidth: CGFloat = 240
	private static let cardTitleBodyGap: CGFloat = 4
	private static let numberBadgeDiameter: CGFloat = 22
	private static let numberFontSize: CGFloat = 13

	static func drawing(for shape: SketchShape, at placement: SketchPlacement) -> CanvasDrawing {
		switch shape {
		case .circle: makeCircle(at: placement)
		case .box: makeBox(at: placement)
		case .underline: makeUnderline(at: placement)
		case .highlight: makeHighlight(at: placement)
		case .arrow: makeArrow(at: placement)
		case .bracket: makeBracket(at: placement)
		case .number(let n): makeNumber(n, at: placement)
		case .label(let text): makeLabel(text, at: placement)
		case .path(let points): makePath(points, at: placement)
		case .card(let title, let body): makeCard(title: title, body: body, at: placement)
		}
	}

	static func penStart(for shape: SketchShape, at placement: SketchPlacement) -> CGPoint {
		let built = drawing(for: shape, at: placement)
		if let start = built.strokes.first?.points.first { return start }
		return SketchGeometry.clampPoint(
			CGPoint(x: placement.target.midX, y: placement.target.midY), to: placement.screen)
	}

	// MARK: - Circle

	/// An ellipse around the target (never on it), starting near 10 o'clock and overlapping slightly (~380° in ink).
	private static func makeCircle(at placement: SketchPlacement) -> CanvasDrawing {
		var rng = SketchGeometry.SeededRandom(seed: placement.seed, salt: 1)
		let target = placement.target
		let centre = CGPoint(x: target.midX, y: target.midY)
		let halfW = max(target.width / 2, 4) + shapePadding
		let halfH = max(target.height / 2, 4) + shapePadding
		// √2 circumscribes the padded target rectangle so corners stay strictly inside the ellipse.
		let rx = max(18, halfW * sqrt(2))
		let ry = max(18, halfH * sqrt(2))
		let sampleCount = 32
		let isPixel = placement.style == .pixel

		var points: [CGPoint] = []
		points.reserveCapacity(sampleCount)

		if isPixel {
			let startAngle: CGFloat = 7 * .pi / 6
			for i in 0..<sampleCount {
				let angle = startAngle + (2 * .pi) * CGFloat(i) / CGFloat(sampleCount)
				points.append(CGPoint(x: centre.x + rx * cos(angle), y: centre.y + ry * sin(angle)))
			}
		} else {
			// Start near 10 o'clock (210° in top-left screen coords) and go ~380° clockwise so the end overlaps.
			let startAngle = (7 * .pi / 6) + rng.cgFloat(in: -0.12...0.12)
			let sweep = rng.cgFloat(in: 375...388) * .pi / 180
			// Limit tilt on wide strips so the ellipse never tilts into a corner.
			let maxTilt = min(0.06, atan2(3.0, max(rx, ry)))
			let tilt = rng.cgFloat(in: -maxTilt...maxTilt)
			let cosTilt = cos(tilt)
			let sinTilt = sin(tilt)
			let rPhase1 = rng.cgFloat(in: 0...(2 * .pi))
			let rPhase2 = rng.cgFloat(in: 0...(2 * .pi))
			let rAmp = rng.cgFloat(in: 0.015...0.03)

			for i in 0..<sampleCount {
				let u = CGFloat(i) / CGFloat(sampleCount - 1)
				let angle = startAngle + sweep * u
				let modulation = 1 + rAmp * (0.65 * sin(2 * angle + rPhase1) + 0.35 * cos(3 * angle + rPhase2))
				let lx = rx * modulation * cos(angle)
				let ly = ry * modulation * sin(angle)
				let x = centre.x + lx * cosTilt - ly * sinTilt
				let y = centre.y + lx * sinTilt + ly * cosTilt
				points.append(CGPoint(x: x, y: y))
			}
			points = SketchGeometry.applyInkWobble(points, rng: &rng, amplitude: 1.0...1.4)
			// Guarantee every point stays outside the target with clearance before screen clamping.
			let safeTarget = target.insetBy(dx: -6, dy: -6)
			points = points.map { pushOutside($0, of: safeTarget, from: centre) }
		}

		let finalPoints = SketchGeometry.finalisePoints(
			points, style: placement.style, screen: placement.screen, closed: isPixel)
		let stroke = CanvasStroke(
			points: finalPoints,
			closed: isPixel,
			width: strokeWidth,
			fill: .line,
			colour: placement.colour,
			style: placement.style,
			drawSeconds: duration(0.35, placement))
		return CanvasDrawing(strokes: [stroke], accessibilityLabel: "Circle")
	}

	private static func pushOutside(_ point: CGPoint, of rect: CGRect, from centre: CGPoint) -> CGPoint {
		guard rect.contains(point) else { return point }
		let edge = SketchGeometry.rectEdgePoint(of: rect, toward: point)
		guard let dir = SketchGeometry.normalize(SketchGeometry.sub(edge, centre)) else {
			return CGPoint(x: rect.minX - 2, y: centre.y)
		}
		return SketchGeometry.add(edge, SketchGeometry.scale(dir, by: 2))
	}

	// MARK: - Box

	/// A rounded rectangle around the target: slightly overshot corners in ink, stepped corners in pixel.
	private static func makeBox(at placement: SketchPlacement) -> CanvasDrawing {
		var rng = SketchGeometry.SeededRandom(seed: placement.seed, salt: 2)
		let target = placement.target
		let padded = target.insetBy(dx: -shapePadding, dy: -shapePadding)
		let width = max(padded.width, 24)
		let height = max(padded.height, 24)
		let rect = CGRect(x: target.midX - width / 2, y: target.midY - height / 2, width: width, height: height)

		if placement.style == .pixel {
			let step = min(4, max(0, floor(min(rect.width, rect.height) / 6 / 2) * 2))
			let snappedRect = CGRect(
				x: (rect.minX / 2).rounded() * 2,
				y: (rect.minY / 2).rounded() * 2,
				width: max(4, (rect.width / 2).rounded() * 2),
				height: max(4, (rect.height / 2).rounded() * 2))
			var corners: [CGPoint] = []
			if step >= 4 {
				// 2-step pixel chamfer on every corner (keeps 8 pt clearance from target).
				corners = [
					CGPoint(x: snappedRect.minX + 4, y: snappedRect.minY),
					CGPoint(x: snappedRect.maxX - 4, y: snappedRect.minY),
					CGPoint(x: snappedRect.maxX - 4, y: snappedRect.minY + 2),
					CGPoint(x: snappedRect.maxX - 2, y: snappedRect.minY + 2),
					CGPoint(x: snappedRect.maxX - 2, y: snappedRect.minY + 4),
					CGPoint(x: snappedRect.maxX, y: snappedRect.minY + 4),
					CGPoint(x: snappedRect.maxX, y: snappedRect.maxY - 4),
					CGPoint(x: snappedRect.maxX - 2, y: snappedRect.maxY - 4),
					CGPoint(x: snappedRect.maxX - 2, y: snappedRect.maxY - 2),
					CGPoint(x: snappedRect.maxX - 4, y: snappedRect.maxY - 2),
					CGPoint(x: snappedRect.maxX - 4, y: snappedRect.maxY),
					CGPoint(x: snappedRect.minX + 4, y: snappedRect.maxY),
					CGPoint(x: snappedRect.minX + 4, y: snappedRect.maxY - 2),
					CGPoint(x: snappedRect.minX + 2, y: snappedRect.maxY - 2),
					CGPoint(x: snappedRect.minX + 2, y: snappedRect.maxY - 4),
					CGPoint(x: snappedRect.minX, y: snappedRect.maxY - 4),
					CGPoint(x: snappedRect.minX, y: snappedRect.minY + 4),
					CGPoint(x: snappedRect.minX + 2, y: snappedRect.minY + 4),
					CGPoint(x: snappedRect.minX + 2, y: snappedRect.minY + 2),
					CGPoint(x: snappedRect.minX + 4, y: snappedRect.minY + 2),
				]
			} else if step >= 2 {
				corners = [
					CGPoint(x: snappedRect.minX + 2, y: snappedRect.minY),
					CGPoint(x: snappedRect.maxX - 2, y: snappedRect.minY),
					CGPoint(x: snappedRect.maxX - 2, y: snappedRect.minY + 2),
					CGPoint(x: snappedRect.maxX, y: snappedRect.minY + 2),
					CGPoint(x: snappedRect.maxX, y: snappedRect.maxY - 2),
					CGPoint(x: snappedRect.maxX - 2, y: snappedRect.maxY - 2),
					CGPoint(x: snappedRect.maxX - 2, y: snappedRect.maxY),
					CGPoint(x: snappedRect.minX + 2, y: snappedRect.maxY),
					CGPoint(x: snappedRect.minX + 2, y: snappedRect.maxY - 2),
					CGPoint(x: snappedRect.minX, y: snappedRect.maxY - 2),
					CGPoint(x: snappedRect.minX, y: snappedRect.minY + 2),
					CGPoint(x: snappedRect.minX + 2, y: snappedRect.minY + 2),
				]
			} else {
				corners = [
					CGPoint(x: snappedRect.minX, y: snappedRect.minY),
					CGPoint(x: snappedRect.maxX, y: snappedRect.minY),
					CGPoint(x: snappedRect.maxX, y: snappedRect.maxY),
					CGPoint(x: snappedRect.minX, y: snappedRect.maxY),
				]
			}
			let finalPoints = SketchGeometry.finalisePoints(
				corners, style: .pixel, screen: placement.screen, closed: true)
			let stroke = CanvasStroke(
				points: finalPoints,
				closed: true,
				width: strokeWidth,
				fill: .line,
				colour: placement.colour,
				style: .pixel,
				drawSeconds: duration(0.35, placement))
			return CanvasDrawing(strokes: [stroke], accessibilityLabel: "Box")
		}

		// Ink (and neon): four hand-drawn edges whose corners slightly overshoot.
		let topStart = CGPoint(x: rect.minX - rng.cgFloat(in: 2.5...4.5), y: rect.minY)
		let topEnd = CGPoint(x: rect.maxX + rng.cgFloat(in: 2.5...4.5), y: rect.minY)
		let rightStart = CGPoint(x: rect.maxX, y: rect.minY - rng.cgFloat(in: 2.5...4.5))
		let rightEnd = CGPoint(x: rect.maxX, y: rect.maxY + rng.cgFloat(in: 2.5...4.5))
		let bottomStart = CGPoint(x: rect.maxX + rng.cgFloat(in: 2.5...4.5), y: rect.maxY)
		let bottomEnd = CGPoint(x: rect.minX - rng.cgFloat(in: 2.5...4.5), y: rect.maxY)
		let leftStart = CGPoint(x: rect.minX, y: rect.maxY + rng.cgFloat(in: 2.5...4.5))
		let leftEnd = CGPoint(x: rect.minX, y: rect.minY - rng.cgFloat(in: 2.5...4.5))

		let edges: [(CGPoint, CGPoint)] = [
			(topStart, topEnd), (rightStart, rightEnd), (bottomStart, bottomEnd), (leftStart, leftEnd),
		]
		let totalLength = max(1, edges.reduce(CGFloat(0)) { $0 + SketchGeometry.distance($1.0, $1.1) })
		let totalTime = duration(0.35, placement)

		let strokes: [CanvasStroke] = edges.map { start, end in
			let raw = sampleSegment(from: start, to: end, count: 7)
			let wobbled = SketchGeometry.applyInkWobble(raw, rng: &rng, amplitude: 1.0...1.4)
			let finalPoints = SketchGeometry.finalisePoints(
				wobbled, style: placement.style, screen: placement.screen)
			let fraction = Double(SketchGeometry.distance(start, end) / totalLength)
			return CanvasStroke(
				points: finalPoints,
				closed: false,
				width: strokeWidth,
				fill: .line,
				colour: placement.colour,
				style: placement.style,
				drawSeconds: totalTime * fraction)
		}
		return CanvasDrawing(strokes: strokes, accessibilityLabel: "Box")
	}

	// MARK: - Underline

	/// About 4 pt below the target's bottom edge, slightly longer than the target, with a gentle seeded curve in ink.
	private static func makeUnderline(at placement: SketchPlacement) -> CanvasDrawing {
		var rng = SketchGeometry.SeededRandom(seed: placement.seed, salt: 3)
		let target = placement.target
		let overhang = SketchGeometry.clamp(target.width * 0.06, min: 4, max: 8)
		let halfSpan = max(target.width / 2 + overhang, 12)
		let startX = target.midX - halfSpan
		let endX = target.midX + halfSpan
		let baseY = target.maxY + 4.5

		let points: [CGPoint]
		if placement.style == .pixel {
			let y = ceil((target.maxY + 4) / 2) * 2
			points = SketchGeometry.finalisePoints(
				[CGPoint(x: startX, y: y), CGPoint(x: endX, y: y)], style: .pixel, screen: placement.screen)
		} else {
			let count = 14
			let bow = rng.cgFloat(in: -1.4...1.8)
			let slope = rng.cgFloat(in: -0.9...0.9)
			var raw: [CGPoint] = []
			raw.reserveCapacity(count)
			for i in 0..<count {
				let u = CGFloat(i) / CGFloat(count - 1)
				let x = startX + (endX - startX) * u
				let y = baseY + sin(.pi * u) * bow + (u - 0.5) * slope
				raw.append(CGPoint(x: x, y: y))
			}
			let wobbled = SketchGeometry.applyInkWobble(raw, rng: &rng, amplitude: 1.0...1.35)
			// Keep every point strictly below target.maxY before screen clamping.
			let minBelowY = target.maxY + 2
			let cleared = wobbled.map { CGPoint(x: $0.x, y: max($0.y, minBelowY)) }
			points = SketchGeometry.finalisePoints(cleared, style: placement.style, screen: placement.screen)
		}

		let stroke = CanvasStroke(
			points: points,
			closed: false,
			width: strokeWidth,
			fill: .line,
			colour: placement.colour,
			style: placement.style,
			drawSeconds: duration(0.25, placement))
		return CanvasDrawing(strokes: [stroke], accessibilityLabel: "Underline")
	}

	// MARK: - Highlight

	/// A translucent `.marker` stroke across the target's vertical centre, width ~70% of target height.
	private static func makeHighlight(at placement: SketchPlacement) -> CanvasDrawing {
		var rng = SketchGeometry.SeededRandom(seed: placement.seed, salt: 4)
		let target = placement.target
		let thickness = max(8, min(target.height * 0.7, max(8, placement.screen.height)))
		let overhang = SketchGeometry.clamp(target.height * 0.15, min: 4, max: 8)
		let halfSpan = max(target.width / 2 + overhang, 12)
		let startX = target.midX - halfSpan
		let endX = target.midX + halfSpan
		let midY = target.midY

		let points: [CGPoint]
		if placement.style == .pixel {
			points = SketchGeometry.finalisePoints(
				[CGPoint(x: startX, y: midY), CGPoint(x: endX, y: midY)], style: .pixel, screen: placement.screen)
		} else {
			let slope = rng.cgFloat(in: -1.0...1.0)
			let raw = (0..<12).map { i -> CGPoint in
				let u = CGFloat(i) / 11
				return CGPoint(x: startX + (endX - startX) * u, y: midY + (u - 0.5) * slope)
			}
			let wobbled = SketchGeometry.applyInkWobble(raw, rng: &rng, amplitude: 0.9...1.3)
			let verticalMargin = min(thickness / 2, max(0, placement.screen.height / 4))
			let yBounds = placement.screen.insetBy(
				dx: min(1.5, max(0, placement.screen.width / 4)), dy: verticalMargin)
			points = wobbled.map { SketchGeometry.clampPoint($0, to: yBounds) }
		}

		let stroke = CanvasStroke(
			points: points,
			closed: false,
			width: thickness,
			fill: .marker,
			colour: placement.colour,
			style: placement.style,
			drawSeconds: duration(0.28, placement))
		return CanvasDrawing(strokes: [stroke], accessibilityLabel: "Highlight")
	}

	// MARK: - Arrow

	/// A curved arrow from `target` to `to` bowing ~15% of its length on the side that best avoids obstacles and
	/// screen edges, with a closed `.solid` triangle head aligned to the end tangent.
	private static func makeArrow(at placement: SketchPlacement) -> CanvasDrawing {
		var rng = SketchGeometry.SeededRandom(seed: placement.seed, salt: 5)
		let target = placement.target
		let toRect = placement.to ?? fallbackArrowTarget(from: target, in: placement.screen)
		let fromCentre = CGPoint(x: target.midX, y: target.midY)
		let toCentre = CGPoint(x: toRect.midX, y: toRect.midY)

		let axis = SketchGeometry.normalize(SketchGeometry.sub(toCentre, fromCentre)) ?? CGPoint(x: 1, y: 0)
		let fromEdge = SketchGeometry.rectEdgePoint(of: target, toward: toCentre)
		let toEdge = SketchGeometry.rectEdgePoint(of: toRect, toward: fromCentre)

		var start = SketchGeometry.add(fromEdge, SketchGeometry.scale(axis, by: 2))
		var tip = SketchGeometry.sub(toEdge, SketchGeometry.scale(axis, by: 6))

		// Handle very close or overlapping rectangles cleanly so the arrow always has positive length toward `to`.
		let rawChord = SketchGeometry.sub(tip, start)
		let forwardDistance = rawChord.x * axis.x + rawChord.y * axis.y
		if forwardDistance < 16 {
			start = fromEdge
			tip = SketchGeometry.add(start, SketchGeometry.scale(axis, by: max(16, forwardDistance + 6)))
		}

		let margin: CGFloat = 6
		let safeBounds = SketchGeometry.insetScreen(placement.screen, by: margin)
		start = SketchGeometry.clampPoint(start, to: safeBounds)
		tip = SketchGeometry.clampPoint(tip, to: safeBounds)

		let chord = SketchGeometry.sub(tip, start)
		let chordLength = max(1, SketchGeometry.length(chord))
		let chordUnit = SketchGeometry.normalize(chord) ?? axis
		let headLength = min(12, max(6, chordLength * 0.35))
		let headHalfWidth = headLength * 0.42

		// For a quadratic Bézier, control offset = 2 * bow gives an actual curve deflection of `bow` at t = 0.5.
		let bowHeight = min(chordLength * 0.15, 90)
		let controlOffset = bowHeight * 2
		let midpoint = SketchGeometry.lerp(start, tip, t: 0.5)
		let perpPos = CGPoint(x: -chordUnit.y, y: chordUnit.x)
		let perpNeg = CGPoint(x: chordUnit.y, y: -chordUnit.x)

		let candidates = [
			SketchGeometry.add(midpoint, SketchGeometry.scale(perpPos, by: controlOffset)),
			SketchGeometry.add(midpoint, SketchGeometry.scale(perpNeg, by: controlOffset)),
		]
		let control = chooseArrowControl(
			start: start, tip: tip, candidates: candidates, headLength: headLength, headHalfWidth: headHalfWidth,
			target: target, toRect: toRect, placement: placement)

		// Stop the shaft inside the arrowhead (~75% of headLength back from `tip`) so there's no gap and no overhang.
		let tShaft = shaftEndParameter(start: start, control: control, tip: tip, retreat: headLength * 0.75)
		let sampleCount = placement.style == .pixel ? 16 : 22
		var shaftPoints: [CGPoint] = []
		shaftPoints.reserveCapacity(sampleCount)
		for i in 0..<sampleCount {
			let t = tShaft * CGFloat(i) / CGFloat(sampleCount - 1)
			shaftPoints.append(SketchGeometry.quadBezier(start, control, tip, t: t))
		}
		if placement.style != .pixel {
			shaftPoints = SketchGeometry.applyInkWobble(
				shaftPoints, rng: &rng, amplitude: 1.0...1.4, taperEnds: true)
		}
		let finalShaft = SketchGeometry.finalisePoints(
			shaftPoints, style: placement.style, screen: placement.screen)

		// Align the solid triangle head to the curve's end tangent.
		let endDirection: CGPoint
		if let last = finalShaft.last, let dir = SketchGeometry.normalize(SketchGeometry.sub(tip, last)) {
			endDirection = dir
		} else {
			endDirection = SketchGeometry.normalize(SketchGeometry.sub(tip, control)) ?? chordUnit
		}
		let headPoints = buildArrowHead(
			tip: tip, direction: endDirection, length: headLength, halfWidth: headHalfWidth,
			style: placement.style, screen: placement.screen)

		let shaftStroke = CanvasStroke(
			points: finalShaft,
			closed: false,
			width: strokeWidth,
			fill: .line,
			colour: placement.colour,
			style: placement.style,
			drawSeconds: duration(0.4, placement))
		let headStroke = CanvasStroke(
			points: headPoints,
			closed: true,
			width: 1,
			fill: .solid,
			colour: placement.colour,
			style: placement.style,
			drawSeconds: duration(0.08, placement))
		return CanvasDrawing(strokes: [shaftStroke, headStroke], accessibilityLabel: "Arrow")
	}

	private static func fallbackArrowTarget(from target: CGRect, in screen: CGRect) -> CGRect {
		let offset: CGFloat = 80
		let proposedX = target.maxX + offset + 16 <= screen.maxX ? target.maxX + offset : target.minX - offset - 16
		return SketchGeometry.clampRect(
			CGRect(x: proposedX, y: target.midY - 8, width: 16, height: 16), inside: screen)
	}

	private static func chooseArrowControl(
		start: CGPoint, tip: CGPoint, candidates: [CGPoint], headLength: CGFloat, headHalfWidth: CGFloat,
		target: CGRect, toRect: CGRect, placement: SketchPlacement
	) -> CGPoint {
		let expandedAvoid = placement.avoid.map { $0.insetBy(dx: -2, dy: -2) }
		let screenSafe = SketchGeometry.insetScreen(placement.screen, by: 2)

		func score(control: CGPoint) -> (penalty: CGFloat, controlY: CGFloat) {
			let samples = (0...24).map { i in
				SketchGeometry.quadBezier(start, control, tip, t: CGFloat(i) / 24)
			}
			var penalty: CGFloat = 0

			// Screen edge overflow is weighted highest so arrows bow inward away from display edges.
			for point in samples {
				let out = SketchGeometry.outsideDistance(point, of: screenSafe)
				if out > 0 { penalty += 1000 + out * 50 }
			}
			let endDir = SketchGeometry.normalize(SketchGeometry.sub(tip, control)) ?? CGPoint(x: 1, y: 0)
			let perp = CGPoint(x: -endDir.y, y: endDir.x)
			let baseCentre = SketchGeometry.sub(tip, SketchGeometry.scale(endDir, by: headLength))
			let wings = [
				SketchGeometry.add(baseCentre, SketchGeometry.scale(perp, by: headHalfWidth)),
				SketchGeometry.sub(baseCentre, SketchGeometry.scale(perp, by: headHalfWidth)),
			]
			for wing in wings {
				let out = SketchGeometry.outsideDistance(wing, of: screenSafe)
				if out > 0 { penalty += 1000 + out * 50 }
			}

			// Avoid obstacles along every curve segment.
			for i in 0..<(samples.count - 1) {
				let a = samples[i]
				let b = samples[i + 1]
				for obstacle in expandedAvoid {
					let overlap = SketchGeometry.segmentOverlapLength(a, b, rect: obstacle)
					if overlap > 0 { penalty += 100 + overlap * 10 }
				}
				// Also discourage interior segments from sweeping back across `target` or `toRect`.
				if i >= 2 && i <= samples.count - 4 {
					let targetOverlap = SketchGeometry.segmentOverlapLength(a, b, rect: target)
					if targetOverlap > 0 { penalty += 20 + targetOverlap * 2 }
					let toOverlap = SketchGeometry.segmentOverlapLength(a, b, rect: toRect)
					if toOverlap > 0 { penalty += 20 + toOverlap * 2 }
				}
			}

			return (penalty, control.y)
		}

		let first = score(control: candidates[0])
		let second = score(control: candidates[1])
		if abs(first.penalty - second.penalty) > 0.5 {
			return first.penalty < second.penalty ? candidates[0] : candidates[1]
		}
		// Tie-breaker: prefer an upward arch (smaller y in top-left screen coordinates).
		return first.controlY <= second.controlY ? candidates[0] : candidates[1]
	}

	private static func shaftEndParameter(
		start: CGPoint, control: CGPoint, tip: CGPoint, retreat: CGFloat
	) -> CGFloat {
		var low: CGFloat = 0.2
		var high: CGFloat = 1.0
		for _ in 0..<12 {
			let mid = (low + high) / 2
			let point = SketchGeometry.quadBezier(start, control, tip, t: mid)
			if SketchGeometry.distance(point, tip) > retreat {
				low = mid
			} else {
				high = mid
			}
		}
		return low
	}

	private static func buildArrowHead(
		tip: CGPoint, direction: CGPoint, length: CGFloat, halfWidth: CGFloat, style: CanvasStyle, screen: CGRect
	) -> [CGPoint] {
		let perp = CGPoint(x: -direction.y, y: direction.x)
		let baseCentre = SketchGeometry.sub(tip, SketchGeometry.scale(direction, by: length))
		let leftWing = SketchGeometry.add(baseCentre, SketchGeometry.scale(perp, by: halfWidth))
		let rightWing = SketchGeometry.sub(baseCentre, SketchGeometry.scale(perp, by: halfWidth))

		if style == .pixel {
			return SketchGeometry.finalisePoints(
				[tip, leftWing, rightWing], style: .pixel, screen: screen, closed: true)
		}
		// Subdivide each triangle edge into 3 segments so uniform Catmull-Rom keeps the head crisp and pointed.
		let vertices = [tip, leftWing, rightWing]
		var points: [CGPoint] = []
		points.reserveCapacity(9)
		for i in 0..<3 {
			let a = vertices[i]
			let b = vertices[(i + 1) % 3]
			points.append(a)
			points.append(SketchGeometry.lerp(a, b, t: 1.0 / 3.0))
			points.append(SketchGeometry.lerp(a, b, t: 2.0 / 3.0))
		}
		return SketchGeometry.finalisePoints(points, style: style, screen: screen, closed: true)
	}

	// MARK: - Bracket

	/// Curly bracket (ink) or square bracket (pixel) on the left of `target`, flipping to the right when space runs out.
	private static func makeBracket(at placement: SketchPlacement) -> CanvasDrawing {
		var rng = SketchGeometry.SeededRandom(seed: placement.seed, salt: 6)
		let target = placement.target
		let screen = placement.screen
		let gap: CGFloat = 8
		let bracketWidth: CGFloat = 12
		let needed = gap + bracketWidth + 2

		let leftRoom = target.minX - screen.minX
		let rightRoom = screen.maxX - target.maxX
		let onLeft = leftRoom >= needed || leftRoom >= rightRoom
		let sign: CGFloat = onLeft ? -1 : 1
		let innerX = onLeft ? target.minX - gap : target.maxX + gap
		let midX = innerX + sign * (bracketWidth * 0.5)
		let outerX = innerX + sign * bracketWidth

		let spanHeight = max(target.height, 24)
		let topY = target.midY - spanHeight / 2
		let bottomY = target.midY + spanHeight / 2
		let midY = target.midY

		let points: [CGPoint]
		if placement.style == .pixel {
			let raw = [
				CGPoint(x: innerX, y: topY),
				CGPoint(x: outerX, y: topY),
				CGPoint(x: outerX, y: bottomY),
				CGPoint(x: innerX, y: bottomY),
			]
			points = SketchGeometry.finalisePoints(raw, style: .pixel, screen: screen)
		} else {
			let r = min(10, spanHeight * 0.22)
			var raw: [CGPoint] = []
			raw.reserveCapacity(23)

			// Top curl: inner tip -> spine -> outward cusp at midY.
			let topCurveStart = CGPoint(x: innerX, y: topY)
			let topSpineStart = CGPoint(x: midX, y: topY + r)
			let topSpineEnd = CGPoint(x: midX, y: midY - r)
			let cusp = CGPoint(x: outerX, y: midY)
			let bottomSpineStart = CGPoint(x: midX, y: midY + r)
			let bottomSpineEnd = CGPoint(x: midX, y: bottomY - r)
			let bottomCurveEnd = CGPoint(x: innerX, y: bottomY)

			raw.append(
				contentsOf: sampleCubic(
					topCurveStart, CGPoint(x: midX, y: topY), CGPoint(x: midX, y: topY + r * 0.3), topSpineStart,
					steps: 4, includeLast: false))
			raw.append(contentsOf: sampleSegment(from: topSpineStart, to: topSpineEnd, count: 4, includeLast: false))
			raw.append(
				contentsOf: sampleCubic(
					topSpineEnd, CGPoint(x: midX, y: midY - r * 0.25), CGPoint(x: outerX - sign * 2, y: midY), cusp,
					steps: 4, includeLast: true))
			raw.append(
				contentsOf: sampleCubic(
					cusp, CGPoint(x: outerX - sign * 2, y: midY), CGPoint(x: midX, y: midY + r * 0.25),
					bottomSpineStart, steps: 4, includeFirst: false, includeLast: false))
			raw.append(
				contentsOf: sampleSegment(from: bottomSpineStart, to: bottomSpineEnd, count: 4, includeLast: false))
			raw.append(
				contentsOf: sampleCubic(
					bottomSpineEnd, CGPoint(x: midX, y: bottomY - r * 0.3), CGPoint(x: midX, y: bottomY),
					bottomCurveEnd, steps: 4, includeLast: true))

			let wobbled = SketchGeometry.applyInkWobble(raw, rng: &rng, amplitude: 0.8...1.2)
			points = SketchGeometry.finalisePoints(wobbled, style: placement.style, screen: screen)
		}

		let stroke = CanvasStroke(
			points: points,
			closed: false,
			width: strokeWidth,
			fill: .line,
			colour: placement.colour,
			style: placement.style,
			drawSeconds: duration(0.30, placement))
		return CanvasDrawing(strokes: [stroke], accessibilityLabel: "Bracket")
	}

	// MARK: - Number badge

	/// Filled circular badge (~22 pt) outside the target's top-left corner, with bare bold paper text on sky.
	private static func makeNumber(_ number: Int, at placement: SketchPlacement) -> CanvasDrawing {
		var rng = SketchGeometry.SeededRandom(seed: placement.seed, salt: 7)
		let text = "\(number)"
		let measured = SketchGeometry.measureSingleLine(text, fontSize: numberFontSize, isBold: true)
		let diameter = max(numberBadgeDiameter, measured.width + 10)
		let radius = diameter / 2
		let screen = placement.screen
		let target = placement.target
		let gap: CGFloat = 4

		let minCX = screen.minX + radius + 1
		let maxCX = screen.maxX - radius - 1
		let minCY = screen.minY + radius + 1
		let maxCY = screen.maxY - radius - 1

		let candidates: [CGPoint] = [
			// Preferred: outside the target's top-left corner (to its left).
			CGPoint(
				x: target.minX - radius - gap,
				y: SketchGeometry.clamp(target.minY + radius - 6, min: minCY, max: maxCY)),
			// Above the top-left corner if left edge is against the screen.
			CGPoint(
				x: SketchGeometry.clamp(target.minX + radius, min: minCX, max: maxCX),
				y: target.minY - radius - gap),
			// Right of the top-right corner if pinned to the top-left screen corner.
			CGPoint(
				x: target.maxX + radius + gap,
				y: SketchGeometry.clamp(target.minY + radius - 6, min: minCY, max: maxCY)),
			// Below the bottom-left corner.
			CGPoint(
				x: SketchGeometry.clamp(target.minX + radius, min: minCX, max: maxCX),
				y: target.maxY + radius + gap),
		]

		let centre =
			candidates.first { c in
				let badgeBox = CGRect(x: c.x - radius, y: c.y - radius, width: diameter, height: diameter)
				return SketchGeometry.isInside(badgeBox, bounds: screen) && !badgeBox.intersects(target)
			}
			?? CGPoint(
				x: SketchGeometry.clamp(target.minX - radius - gap, min: minCX, max: maxCX),
				y: SketchGeometry.clamp(target.minY + radius - 6, min: minCY, max: maxCY))

		let sampleCount = 20
		let phase = rng.cgFloat(in: 0...(2 * .pi))
		var circlePoints: [CGPoint] = []
		circlePoints.reserveCapacity(sampleCount)
		for i in 0..<sampleCount {
			let angle = (2 * .pi) * CGFloat(i) / CGFloat(sampleCount)
			let r = placement.style == .pixel ? radius : radius + 0.35 * sin(2 * angle + phase)
			circlePoints.append(CGPoint(x: centre.x + r * cos(angle), y: centre.y + r * sin(angle)))
		}
		let finalPoints = SketchGeometry.finalisePoints(
			circlePoints, style: placement.style, screen: screen, closed: true, margin: 1)

		let badgeColour: CanvasColour = placement.colour == .paper ? .sky : placement.colour
		let badgeStroke = CanvasStroke(
			points: finalPoints,
			closed: true,
			width: 1,
			fill: .solid,
			colour: badgeColour,
			style: placement.style,
			drawSeconds: duration(0.20, placement))

		let textHeight = min(diameter, measured.height)
		let textFrame = SketchGeometry.clampRect(
			CGRect(x: centre.x - radius, y: centre.y - textHeight / 2, width: diameter, height: textHeight),
			inside: screen)
		let label = CanvasText(
			text: text,
			frame: textFrame,
			fontSize: numberFontSize,
			isBold: true,
			bare: true,
			colour: .paper,
			isCentred: true)

		return CanvasDrawing(strokes: [badgeStroke], texts: [label], accessibilityLabel: "Number \(number)")
	}

	// MARK: - Label

	/// A `CanvasText` pill beside the target with a short leader line to the target's nearest edge.
	private static func makeLabel(_ rawText: String, at placement: SketchPlacement) -> CanvasDrawing {
		var rng = SketchGeometry.SeededRandom(seed: placement.seed, salt: 8)
		let cleaned = SketchGeometry.cleanSingleLine(rawText)
		let displayText = SketchGeometry.truncate(cleaned, maxCharacters: labelMaxCharacters)
		let textSize = SketchGeometry.measureSingleLine(displayText, fontSize: labelFontSize, isBold: false)
		let padding = SketchGeometry.pillPadding
		// +2 pt width slack ensures CATextLayer's word-wrapping never unexpectedly wraps a single-line pill.
		let pillSize = CGSize(
			width: max(padding.width * 2 + 12, textSize.width + 2 + padding.width * 2),
			height: textSize.height + padding.height * 2)

		let placed = SketchGeometry.placeBeside(
			size: pillSize, target: placement.target, screen: placement.screen, avoid: placement.avoid)
		let leader = makeLeaderStroke(
			from: placement.target, to: placed.rect, side: placed.side, placement: placement, rng: &rng)

		let text = CanvasText(
			text: displayText,
			frame: placed.rect,
			fontSize: labelFontSize,
			isBold: false,
			bare: false,
			colour: .paper)
		let accessibility = cleaned.isEmpty ? "Label" : "Label: \(cleaned)"
		return CanvasDrawing(strokes: [leader], texts: [text], accessibilityLabel: accessibility)
	}

	// MARK: - Path

	/// Freehand line through the given screen points; ink gets gentle wobble, pixel snaps to the 2 pt grid.
	private static func makePath(_ points: [CGPoint], at placement: SketchPlacement) -> CanvasDrawing {
		guard !points.isEmpty else {
			return CanvasDrawing(strokes: [], accessibilityLabel: "Path")
		}
		var rng = SketchGeometry.SeededRandom(seed: placement.seed, salt: 9)

		let prepared: [CGPoint]
		if placement.style == .pixel || points.count == 1 {
			prepared = points
		} else if points.count == 2 {
			let subdivided = sampleSegment(from: points[0], to: points[1], count: 8)
			prepared = SketchGeometry.applyInkWobble(subdivided, rng: &rng, amplitude: 1.0...1.4, taperEnds: true)
		} else {
			prepared = SketchGeometry.applyInkWobble(points, rng: &rng, amplitude: 1.0...1.4, taperEnds: true)
		}

		let finalPoints = SketchGeometry.finalisePoints(
			prepared, style: placement.style, screen: placement.screen)
		let stroke = CanvasStroke(
			points: finalPoints,
			closed: false,
			width: strokeWidth,
			fill: .line,
			colour: placement.colour,
			style: placement.style,
			drawSeconds: duration(0.35, placement))
		return CanvasDrawing(strokes: [stroke], accessibilityLabel: "Path")
	}

	// MARK: - Card

	/// Explanation card beside the target: bold title (`bare: false`, pill frame covering both), body of up to 2 lines
	/// (`bare: true`, inside the pill), plus a short leader line.
	private static func makeCard(title rawTitle: String, body rawBody: String, at placement: SketchPlacement)
		-> CanvasDrawing
	{
		var rng = SketchGeometry.SeededRandom(seed: placement.seed, salt: 10)
		let padding = SketchGeometry.pillPadding
		let maxPillWidth = min(cardMaxWidth, max(60, placement.screen.width))
		let maxInnerWidth = max(40, maxPillWidth - padding.width * 2)

		let cleanTitle = SketchGeometry.cleanSingleLine(rawTitle)
		let truncatedTitle = SketchGeometry.truncate(cleanTitle, maxCharacters: labelMaxCharacters)
		let fittedTitle = SketchGeometry.fitWrappedText(
			truncatedTitle, maxWidth: maxInnerWidth, maxLines: 1, fontSize: cardTitleFontSize, isBold: true)

		let cleanBody = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
		let fittedBody = SketchGeometry.fitWrappedText(
			cleanBody, maxWidth: maxInnerWidth, maxLines: 2, fontSize: cardBodyFontSize, isBold: false)

		let hasBody = !fittedBody.text.isEmpty
		let contentWidth = min(maxInnerWidth, max(fittedTitle.size.width, hasBody ? fittedBody.size.width : 0) + 2)
		let pillWidth = min(maxPillWidth, max(padding.width * 2 + 24, contentWidth + padding.width * 2))
		let pillHeight =
			padding.height * 2 + fittedTitle.size.height + (hasBody ? cardTitleBodyGap + fittedBody.size.height : 0)

		let placed = SketchGeometry.placeBeside(
			size: CGSize(width: pillWidth, height: pillHeight), target: placement.target, screen: placement.screen,
			avoid: placement.avoid)
		let leader = makeLeaderStroke(
			from: placement.target, to: placed.rect, side: placed.side, placement: placement, rng: &rng)

		let titleText = CanvasText(
			text: fittedTitle.text,
			frame: placed.rect,
			fontSize: cardTitleFontSize,
			isBold: true,
			bare: false,
			colour: .paper)

		var texts = [titleText]
		if hasBody {
			let bodyOriginY = placed.rect.minY + padding.height + fittedTitle.size.height + cardTitleBodyGap
			let bodyAvailableHeight = max(1, placed.rect.maxY - padding.height - bodyOriginY)
			let bodyFrame = CGRect(
				x: placed.rect.minX + padding.width,
				y: bodyOriginY,
				width: max(1, placed.rect.width - padding.width * 2),
				height: min(fittedBody.size.height, bodyAvailableHeight))
			texts.append(
				CanvasText(
					text: fittedBody.text,
					frame: bodyFrame,
					fontSize: cardBodyFontSize,
					isBold: false,
					bare: true,
					colour: .paper))
		}

		let accessibility: String
		if !cleanTitle.isEmpty, !cleanBody.isEmpty {
			accessibility = "Card: \(cleanTitle) — \(SketchGeometry.cleanSingleLine(cleanBody))"
		} else if !cleanTitle.isEmpty {
			accessibility = "Card: \(cleanTitle)"
		} else if !cleanBody.isEmpty {
			accessibility = "Card: \(SketchGeometry.cleanSingleLine(cleanBody))"
		} else {
			accessibility = "Card"
		}

		return CanvasDrawing(strokes: [leader], texts: texts, accessibilityLabel: accessibility)
	}

	// MARK: - Shared helpers

	private static func duration(_ normal: Double, _ placement: SketchPlacement) -> Double {
		placement.reduceMotion ? 0 : normal
	}

	/// Short leader line from `target`'s nearest edge to `pill`'s nearest edge.
	private static func makeLeaderStroke(
		from target: CGRect, to pill: CGRect, side: SketchGeometry.Side, placement: SketchPlacement,
		rng: inout SketchGeometry.SeededRandom
	) -> CanvasStroke {
		let start: CGPoint
		let end: CGPoint
		switch side {
		case .right:
			let y = SketchGeometry.clamp(pill.midY, min: target.minY, max: target.maxY)
			start = CGPoint(x: min(target.maxX + 2, pill.minX), y: y)
			end = CGPoint(x: pill.minX, y: pill.midY)
		case .left:
			let y = SketchGeometry.clamp(pill.midY, min: target.minY, max: target.maxY)
			start = CGPoint(x: max(target.minX - 2, pill.maxX), y: y)
			end = CGPoint(x: pill.maxX, y: pill.midY)
		case .below:
			let x = SketchGeometry.clamp(pill.midX, min: target.minX, max: target.maxX)
			start = CGPoint(x: x, y: min(target.maxY + 2, pill.minY))
			end = CGPoint(x: pill.midX, y: pill.minY)
		case .above:
			let x = SketchGeometry.clamp(pill.midX, min: target.minX, max: target.maxX)
			start = CGPoint(x: x, y: max(target.minY - 2, pill.maxY))
			end = CGPoint(x: pill.midX, y: pill.maxY)
		}

		let raw: [CGPoint]
		if placement.style == .pixel {
			raw = [start, end]
		} else {
			let subdivided = sampleSegment(from: start, to: end, count: 6)
			raw = SketchGeometry.applyInkWobble(subdivided, rng: &rng, amplitude: 0.6...1.0, taperEnds: true)
		}
		let finalPoints = SketchGeometry.finalisePoints(raw, style: placement.style, screen: placement.screen)
		return CanvasStroke(
			points: finalPoints,
			closed: false,
			width: strokeWidth,
			fill: .line,
			colour: placement.colour,
			style: placement.style,
			drawSeconds: duration(0.18, placement))
	}

	private static func sampleSegment(
		from a: CGPoint, to b: CGPoint, count: Int, includeLast: Bool = true
	) -> [CGPoint] {
		let steps = max(2, count)
		let limit = includeLast ? steps : steps - 1
		return (0..<limit).map { i in
			SketchGeometry.lerp(a, b, t: CGFloat(i) / CGFloat(steps - 1))
		}
	}

	private static func sampleCubic(
		_ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p1: CGPoint, steps: Int,
		includeFirst: Bool = true, includeLast: Bool = true
	) -> [CGPoint] {
		let start = includeFirst ? 0 : 1
		let end = includeLast ? steps : steps - 1
		guard start <= end else { return [] }
		return (start...end).map { i in
			SketchGeometry.cubicBezier(p0, c1, c2, p1, t: CGFloat(i) / CGFloat(steps))
		}
	}
}
