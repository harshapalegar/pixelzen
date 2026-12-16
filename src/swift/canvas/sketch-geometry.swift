import AppKit
import CoreText

/// Pure geometry, seeded wobble, pixel grid snapping, side placement and text measurement helpers for `SketchLayout`.
/// All coordinates are global screen points with a top-left origin (`+x` right, `+y` down), matching `canvas-contract`.
enum SketchGeometry {
	/// Padding inside text pills (matches `CanvasGeometry.pillPadding` and `RingRenderer`).
	static let pillPadding = CGSize(width: 10, height: 5)
	/// Grid step for `.pixel` style strokes (points).
	static let pixelGrid: CGFloat = 2
	/// Preferred sides around a target for labels and cards, in order.
	enum Side: CaseIterable, Equatable, Sendable {
		case right, left, below, above
	}

	// MARK: - Deterministic PRNG

	/// Deterministic splitmix64 PRNG so a given `SketchPlacement.seed` always produces identical strokes.
	struct SeededRandom {
		private var state: UInt64

		init(seed: UInt64, salt: UInt64 = 0) {
			self.state = seed ^ (salt &* 0x9E37_79B9_7F4A_7C15)
		}

		mutating func nextUInt64() -> UInt64 {
			state &+= 0x9E37_79B9_7F4A_7C15
			var z = state
			z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
			z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
			return z ^ (z >> 31)
		}

		mutating func unit() -> Double {
			Double(nextUInt64() >> 11) / Double(1 << 53)
		}

		mutating func cgFloat(in range: ClosedRange<CGFloat>) -> CGFloat {
			range.lowerBound + CGFloat(unit()) * (range.upperBound - range.lowerBound)
		}
	}

	// MARK: - Vector math

	static func add(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
		CGPoint(x: a.x + b.x, y: a.y + b.y)
	}

	static func sub(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
		CGPoint(x: a.x - b.x, y: a.y - b.y)
	}

	static func scale(_ v: CGPoint, by s: CGFloat) -> CGPoint {
		CGPoint(x: v.x * s, y: v.y * s)
	}

	static func length(_ v: CGPoint) -> CGFloat {
		hypot(v.x, v.y)
	}

	static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
		hypot(b.x - a.x, b.y - a.y)
	}

	static func normalize(_ v: CGPoint) -> CGPoint? {
		let len = hypot(v.x, v.y)
		guard len > 1e-6 else { return nil }
		return CGPoint(x: v.x / len, y: v.y / len)
	}

	static func lerp(_ a: CGPoint, _ b: CGPoint, t: CGFloat) -> CGPoint {
		CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
	}

	static func area(_ rect: CGRect) -> CGFloat {
		rect.isNull ? 0 : max(0, rect.width) * max(0, rect.height)
	}

	// MARK: - Clamping and pixel grid

	static func clamp(_ value: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
		lower <= upper ? min(max(value, lower), upper) : lower
	}

	static func clampOrigin(_ proposed: CGFloat, length: CGFloat, min lower: CGFloat, max upper: CGFloat) -> CGFloat {
		min(max(proposed, lower), max(lower, upper - length))
	}

	static func isInside(_ rect: CGRect, bounds: CGRect) -> Bool {
		rect.minX >= bounds.minX && rect.maxX <= bounds.maxX && rect.minY >= bounds.minY && rect.maxY <= bounds.maxY
	}

	static func insetScreen(_ screen: CGRect, by margin: CGFloat) -> CGRect {
		let dx = min(margin, max(0, screen.width / 4))
		let dy = min(margin, max(0, screen.height / 4))
		return screen.insetBy(dx: dx, dy: dy)
	}

	static func clampPoint(_ point: CGPoint, to rect: CGRect) -> CGPoint {
		guard !rect.isNull, rect.width >= 0, rect.height >= 0 else { return point }
		return CGPoint(
			x: clamp(point.x, min: rect.minX, max: rect.maxX),
			y: clamp(point.y, min: rect.minY, max: rect.maxY))
	}

	static func clampRect(_ rect: CGRect, inside screen: CGRect) -> CGRect {
		guard screen.width > 0, screen.height > 0 else { return rect }
		let width = min(rect.width, screen.width)
		let height = min(rect.height, screen.height)
		let x = clampOrigin(rect.minX, length: width, min: screen.minX, max: screen.maxX)
		let y = clampOrigin(rect.minY, length: height, min: screen.minY, max: screen.maxY)
		return CGRect(x: x, y: y, width: width, height: height)
	}

	/// Snaps `point` to the 2 pt grid while keeping it inside `screen`.
	static func snapToPixelGrid(_ point: CGPoint, inside screen: CGRect, grid: CGFloat = pixelGrid) -> CGPoint {
		let minX = ceil(screen.minX / grid) * grid
		let maxX = floor(screen.maxX / grid) * grid
		let minY = ceil(screen.minY / grid) * grid
		let maxY = floor(screen.maxY / grid) * grid
		let sx = (point.x / grid).rounded() * grid
		let sy = (point.y / grid).rounded() * grid
		let x = minX <= maxX ? clamp(sx, min: minX, max: maxX) : clamp(point.x, min: screen.minX, max: screen.maxX)
		let y = minY <= maxY ? clamp(sy, min: minY, max: maxY) : clamp(point.y, min: screen.minY, max: screen.maxY)
		return CGPoint(x: x, y: y)
	}

	/// Drops consecutive duplicate points (and a closing duplicate when `closed` is true), never emptying a non-empty list.
	static func dropConsecutiveDuplicates(_ points: [CGPoint], closed: Bool = false) -> [CGPoint] {
		var result: [CGPoint] = []
		result.reserveCapacity(points.count)
		for point in points where result.last != point {
			result.append(point)
		}
		if closed, result.count > 1, result.last == result.first {
			result.removeLast()
		}
		return result
	}

	/// Finalises stroke points for `style`: pixel snaps to the 2 pt grid and drops duplicates; ink/neon clamps to `screen`.
	static func finalisePoints(
		_ points: [CGPoint], style: CanvasStyle, screen: CGRect, closed: Bool = false, margin: CGFloat = 1.5
	) -> [CGPoint] {
		guard !points.isEmpty else { return [] }
		if style == .pixel {
			let snapped = points.map { snapToPixelGrid($0, inside: screen) }
			return dropConsecutiveDuplicates(snapped, closed: closed)
		}
		let bounds = insetScreen(screen, by: margin)
		return points.map { clampPoint($0, to: bounds) }
	}

	// MARK: - Ink wobble

	/// Low-frequency seeded displacement along each point's normal (about 1–1.5 pt). Deterministic from `rng`.
	static func applyInkWobble(
		_ points: [CGPoint], rng: inout SeededRandom, amplitude: ClosedRange<CGFloat> = 1.0...1.5,
		closed: Bool = false, taperEnds: Bool = false
	) -> [CGPoint] {
		let count = points.count
		guard count >= 2 else { return points }

		// Cumulative chord length for uniform wave frequency along the curve.
		var cumulative: [CGFloat] = [0]
		cumulative.reserveCapacity(count)
		for i in 1..<count {
			cumulative.append(cumulative[i - 1] + distance(points[i - 1], points[i]))
		}
		let totalLength = cumulative.last ?? 0
		guard totalLength > 1e-4 else { return points }

		let amp = rng.cgFloat(in: amplitude)
		let freq1 = rng.cgFloat(in: 1.4...2.4)
		let phase1 = rng.cgFloat(in: 0...(2 * .pi))
		let freq2 = rng.cgFloat(in: 2.8...4.2)
		let phase2 = rng.cgFloat(in: 0...(2 * .pi))

		var output: [CGPoint] = []
		output.reserveCapacity(count)
		for i in 0..<count {
			let prev: CGPoint
			let next: CGPoint
			if closed {
				prev = points[(i - 1 + count) % count]
				next = points[(i + 1) % count]
			} else {
				prev = points[max(0, i - 1)]
				next = points[min(count - 1, i + 1)]
			}
			guard let tangent = normalize(sub(next, prev)) else {
				output.append(points[i])
				continue
			}
			let normal = CGPoint(x: -tangent.y, y: tangent.x)
			let u = cumulative[i] / totalLength
			let wave =
				0.65 * sin(2 * .pi * freq1 * u + phase1) + 0.35 * sin(2 * .pi * freq2 * u + phase2)
			let envelope: CGFloat = taperEnds ? sin(.pi * u) : 1
			let offset = wave * amp * envelope
			output.append(CGPoint(x: points[i].x + normal.x * offset, y: points[i].y + normal.y * offset))
		}
		return output
	}

	// MARK: - Curves and intersections

	/// Evaluates a quadratic Bézier curve at `t` in `0...1`.
	static func quadBezier(_ p0: CGPoint, _ c: CGPoint, _ p1: CGPoint, t: CGFloat) -> CGPoint {
		let mt = 1 - t
		return CGPoint(
			x: mt * mt * p0.x + 2 * mt * t * c.x + t * t * p1.x,
			y: mt * mt * p0.y + 2 * mt * t * c.y + t * t * p1.y)
	}

	/// Evaluates a cubic Bézier curve at `t` in `0...1`.
	static func cubicBezier(_ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p1: CGPoint, t: CGFloat) -> CGPoint {
		let mt = 1 - t
		let mt2 = mt * mt
		let t2 = t * t
		return CGPoint(
			x: mt2 * mt * p0.x + 3 * mt2 * t * c1.x + 3 * mt * t2 * c2.x + t2 * t * p1.x,
			y: mt2 * mt * p0.y + 3 * mt2 * t * c1.y + 3 * mt * t2 * c2.y + t2 * t * p1.y)
	}

	/// Point where the ray from `rect`'s centre in direction `direction` leaves `rect`.
	static func rectEdgePoint(of rect: CGRect, toward target: CGPoint) -> CGPoint {
		let centre = CGPoint(x: rect.midX, y: rect.midY)
		let dx = target.x - centre.x
		let dy = target.y - centre.y
		let halfW = rect.width / 2
		let halfH = rect.height / 2
		guard halfW > 0 || halfH > 0 else { return centre }
		let tx = abs(dx) > 1e-6 ? halfW / abs(dx) : .infinity
		let ty = abs(dy) > 1e-6 ? halfH / abs(dy) : .infinity
		let t = min(tx, ty)
		guard t.isFinite else { return centre }
		return CGPoint(x: centre.x + dx * t, y: centre.y + dy * t)
	}

	/// Liang-Barsky clip returning the clipped fraction of segment `(a, b)` inside `rect`, or 0 if disjoint.
	static func segmentOverlapLength(_ a: CGPoint, _ b: CGPoint, rect: CGRect) -> CGFloat {
		guard !rect.isNull, rect.width > 0, rect.height > 0 else { return 0 }
		let dx = b.x - a.x
		let dy = b.y - a.y
		let p = [-dx, dx, -dy, dy]
		let q = [a.x - rect.minX, rect.maxX - a.x, a.y - rect.minY, rect.maxY - a.y]
		var t0: CGFloat = 0
		var t1: CGFloat = 1
		for i in 0..<4 {
			if abs(p[i]) < 1e-9 {
				if q[i] < 0 { return 0 }
			} else {
				let r = q[i] / p[i]
				if p[i] < 0 {
					if r > t1 { return 0 }
					if r > t0 { t0 = r }
				} else {
					if r < t0 { return 0 }
					if r < t1 { t1 = r }
				}
			}
		}
		guard t1 >= t0 else { return 0 }
		let total = hypot(dx, dy)
		if total < 1e-6 { return rect.contains(a) ? 1 : 0 }
		return max(0.5, (t1 - t0) * total)
	}

	/// Distance from `point` outside `rect` (0 when inside).
	static func outsideDistance(_ point: CGPoint, of rect: CGRect) -> CGFloat {
		let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
		let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
		return hypot(dx, dy)
	}

	// MARK: - Side placement for labels and cards

	/// Chooses the side in `[.right, .left, .below, .above]` order that fits on `screen` (without covering `target`)
	/// and overlaps `avoid` least. Falls back to a tighter gap, then clamping onto `screen`.
	static func placeBeside(
		size: CGSize, target: CGRect, screen: CGRect, avoid: [CGRect], gap: CGFloat = 18, tightGap: CGFloat = 8
	) -> (rect: CGRect, side: Side) {
		let fittedSize = CGSize(
			width: min(size.width, max(1, screen.width)),
			height: min(size.height, max(1, screen.height)))

		for currentGap in [gap, tightGap] {
			var best: (rect: CGRect, side: Side, overlap: CGFloat)?
			for side in Side.allCases {
				guard
					let candidate = candidateRect(
						side: side, size: fittedSize, target: target, gap: currentGap, screen: screen)
				else { continue }
				let overlap = avoidOverlap(candidate, avoid: avoid)
				if let existing = best {
					if overlap + 0.5 < existing.overlap {
						best = (candidate, side, overlap)
					}
				} else {
					best = (candidate, side, overlap)
				}
				if overlap == 0 { return (candidate, side) }
			}
			if let best { return (best.rect, best.side) }
		}

		// No side fits cleanly outside `target` on `screen`: pick the clamped position with minimum combined overlap.
		var fallback: (rect: CGRect, side: Side, penalty: CGFloat)?
		for side in Side.allCases {
			let raw = rawRect(side: side, size: fittedSize, target: target, gap: tightGap, screen: screen)
			let clamped = clampRect(raw, inside: screen)
			let penalty = area(clamped.intersection(target)) * 4 + avoidOverlap(clamped, avoid: avoid)
			if let existing = fallback {
				if penalty + 0.5 < existing.penalty {
					fallback = (clamped, side, penalty)
				}
			} else {
				fallback = (clamped, side, penalty)
			}
		}
		if let fallback { return (fallback.rect, fallback.side) }
		return (clampRect(CGRect(origin: target.origin, size: fittedSize), inside: screen), .right)
	}

	private static func candidateRect(
		side: Side, size: CGSize, target: CGRect, gap: CGFloat, screen: CGRect
	) -> CGRect? {
		let rect = rawRect(side: side, size: size, target: target, gap: gap, screen: screen)
		guard isInside(rect, bounds: screen), !rect.intersects(target) else { return nil }
		return rect
	}

	private static func rawRect(
		side: Side, size: CGSize, target: CGRect, gap: CGFloat, screen: CGRect
	) -> CGRect {
		switch side {
		case .right:
			let x = target.maxX + gap
			let y = clampOrigin(target.midY - size.height / 2, length: size.height, min: screen.minY, max: screen.maxY)
			return CGRect(x: x, y: y, width: size.width, height: size.height)
		case .left:
			let x = target.minX - gap - size.width
			let y = clampOrigin(target.midY - size.height / 2, length: size.height, min: screen.minY, max: screen.maxY)
			return CGRect(x: x, y: y, width: size.width, height: size.height)
		case .below:
			let y = target.maxY + gap
			let x = clampOrigin(target.midX - size.width / 2, length: size.width, min: screen.minX, max: screen.maxX)
			return CGRect(x: x, y: y, width: size.width, height: size.height)
		case .above:
			let y = target.minY - gap - size.height
			let x = clampOrigin(target.midX - size.width / 2, length: size.width, min: screen.minX, max: screen.maxX)
			return CGRect(x: x, y: y, width: size.width, height: size.height)
		}
	}

	private static func avoidOverlap(_ rect: CGRect, avoid: [CGRect]) -> CGFloat {
		avoid.reduce(0) { $0 + area(rect.intersection($1)) }
	}

	// MARK: - Text measurement and truncation

	/// Collapses runs of whitespace/newlines into single spaces and trims both ends.
	static func cleanSingleLine(_ text: String) -> String {
		text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
	}

	/// Truncates `text` over `limit` characters with `"…"`, trimming trailing space before the ellipsis.
	static func truncate(_ text: String, maxCharacters limit: Int = 40) -> String {
		let cleaned = cleanSingleLine(text)
		guard cleaned.count > limit, limit > 1 else { return cleaned }
		let cut = String(cleaned.prefix(limit - 1)).trimmingCharacters(in: .whitespacesAndNewlines)
		return cut + "…"
	}

	/// System font matching `ScreenCanvas.textLayers`.
	static func systemFont(size: CGFloat, isBold: Bool) -> NSFont {
		isBold ? NSFont.systemFont(ofSize: size, weight: .semibold) : NSFont.systemFont(ofSize: size)
	}

	/// Measures single-line text with AppKit (`NSAttributedString.size()`).
	static func measureSingleLine(_ text: String, fontSize: CGFloat, isBold: Bool) -> CGSize {
		let font = systemFont(size: fontSize, isBold: isBold)
		let sample = text.isEmpty ? " " : text
		let size = NSAttributedString(string: sample, attributes: [.font: font]).size()
		return CGSize(width: text.isEmpty ? 0 : ceil(size.width), height: ceil(size.height))
	}

	/// Wraps `text` to `maxWidth` and caps it at `maxLines` lines (appending `"…"` if truncated), returning the fitted
	/// string and its measured size.
	static func fitWrappedText(
		_ text: String, maxWidth: CGFloat, maxLines: Int, fontSize: CGFloat, isBold: Bool
	) -> (text: String, size: CGSize) {
		let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
		let font = systemFont(size: fontSize, isBold: isBold)
		let width = max(20, maxWidth)
		guard !trimmed.isEmpty else {
			let lineHeight = ceil(NSAttributedString(string: " ", attributes: [.font: font]).size().height)
			return ("", CGSize(width: 0, height: lineHeight))
		}

		let initialLines = wrappedLines(trimmed, font: font, maxWidth: width)
		if initialLines.count <= maxLines {
			return (trimmed, measureWrapped(trimmed, font: font, maxWidth: width))
		}

		// Start from the characters covered by the first `maxLines` lines and trim until adding "…" fits.
		let lastLineRange = CTLineGetStringRange(initialLines[maxLines - 1])
		let utf16Limit = min(trimmed.utf16.count, lastLineRange.location + lastLineRange.length)
		let utf16Index = trimmed.utf16.index(trimmed.utf16.startIndex, offsetBy: utf16Limit)
		let cutIndex = utf16Index.samePosition(in: trimmed) ?? trimmed.index(before: trimmed.endIndex)
		var candidate = String(trimmed[..<cutIndex]).trimmingCharacters(in: .whitespacesAndNewlines)

		while !candidate.isEmpty {
			let withEllipsis = candidate + "…"
			if wrappedLines(withEllipsis, font: font, maxWidth: width).count <= maxLines {
				return (withEllipsis, measureWrapped(withEllipsis, font: font, maxWidth: width))
			}
			// Prefer stepping back to a word boundary when one is nearby; otherwise trim one character.
			if let space = candidate.lastIndex(of: " "),
				candidate.distance(from: space, to: candidate.endIndex) <= 14
			{
				candidate = String(candidate[..<space]).trimmingCharacters(in: .whitespacesAndNewlines)
			} else {
				candidate.removeLast()
				candidate = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
			}
		}

		return ("…", measureWrapped("…", font: font, maxWidth: width))
	}

	private static func wrappedAttributed(_ text: String, font: NSFont) -> NSAttributedString {
		let paragraph = NSMutableParagraphStyle()
		paragraph.lineBreakMode = .byWordWrapping
		return NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: paragraph])
	}

	private static func wrappedLines(_ text: String, font: NSFont, maxWidth: CGFloat) -> [CTLine] {
		let framesetter = CTFramesetterCreateWithAttributedString(wrappedAttributed(text, font: font))
		let path = CGPath(rect: CGRect(x: 0, y: 0, width: maxWidth, height: 10_000), transform: nil)
		let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
		return (CTFrameGetLines(frame) as? [CTLine]) ?? []
	}

	private static func measureWrapped(_ text: String, font: NSFont, maxWidth: CGFloat) -> CGSize {
		let framesetter = CTFramesetterCreateWithAttributedString(wrappedAttributed(text, font: font))
		let measured = CTFramesetterSuggestFrameSizeWithConstraints(
			framesetter, CFRange(location: 0, length: 0), nil, CGSize(width: maxWidth, height: 10_000), nil)
		return CGSize(width: ceil(measured.width), height: ceil(measured.height))
	}
}
