import CoreGraphics

/// Which side of the ring (or edge arrow) the caption pill sits on.
enum RingCaptionSide: Equatable, Sendable, CaseIterable {
	case right, left, below, above
}

/// Pure geometry for a ring, its caption pill, an off-screen edge arrow, and the tight panel frame around them.
/// All coordinates are global screen points with a top-left origin (matching `UIElements`).
struct RingLayout: Equatable, Sendable {
	/// Space between the control's edges and the ring's centreline (points).
	static let ringOutset: CGFloat = 6
	/// Minimum ring size around tiny targets (points).
	static let minTargetSize: CGFloat = 24
	/// Gap between the ring (or edge arrow) and the caption pill (points).
	static let captionGap: CGFloat = 8
	/// Tight fallback gap from the control when the screen has too little room for the standard gap.
	static let tightCaptionGap: CGFloat = 2
	/// Narrowest caption width worth showing when squeezing beside a very large control.
	static let minCaptionWidth: CGFloat = 48
	/// Padding added around the union of ring, caption, and arrow to form the panel frame (points).
	static let panelPadding: CGFloat = 4
	/// Size of the off-screen pixel arrow (points).
	static let arrowSize = CGSize(width: 28, height: 28)
	/// Inset of an off-screen arrow inside the window's visible edge (points).
	static let edgeInset: CGFloat = 12

	/// Ring outline rect in global top-left coordinates (nil when showing an off-screen arrow).
	let ringRect: CGRect?
	/// Corner radius for `ringRect` (0 when `ringRect` is nil).
	let cornerRadius: CGFloat
	/// Caption pill rect in global top-left coordinates (nil when caption is empty or cannot fit without covering).
	let captionRect: CGRect?
	/// Which side the caption was placed on.
	let captionSide: RingCaptionSide?
	/// Off-screen pixel arrow rect in global top-left coordinates (nil for an on-screen ring).
	let arrowRect: CGRect?
	/// Direction the off-screen arrow points (nil for an on-screen ring).
	let arrowEdge: RingEdge?
	/// Tight panel frame in global top-left coordinates: union of ring, caption, and arrow, outset by `panelPadding`.
	let panelFrame: CGRect

	/// Computes the ring rect before display clamping: `controlFrame` outset by 6 pt on each side, grown to at least
	/// 24×24 around the control's centre for tiny targets.
	static func ringRect(for controlFrame: CGRect) -> CGRect {
		let outset = controlFrame.insetBy(dx: -ringOutset, dy: -ringOutset)
		let width = max(outset.width, minTargetSize)
		let height = max(outset.height, minTargetSize)
		return CGRect(
			x: controlFrame.midX - width / 2, y: controlFrame.midY - height / 2, width: width, height: height)
	}

	/// Corner radius for `shape` on `ringRect`.
	static func cornerRadius(for shape: RingShape, in ringRect: CGRect) -> CGFloat {
		let limit = min(ringRect.width, ringRect.height) / 2
		switch shape {
		case .pill: return limit
		case .rounded(let radius): return min(max(0, radius), limit)
		case .row: return min(2, limit)
		}
	}

	/// Places an on-screen ring and caption around `controlFrame` inside `display` (global top-left coordinates).
	static func place(
		controlFrame: CGRect, shape: RingShape, captionSize: CGSize, in display: CGRect
	) -> RingLayout {
		let rawRing = ringRect(for: controlFrame)
		let ring = clampRing(rawRing, inside: display)
		let radius = cornerRadius(for: shape, in: ring)
		let caption = placeCaption(
			size: captionSize, ring: ring, control: controlFrame, display: display)
		let content = caption.map { ring.union($0.rect) } ?? ring
		let panel = content.insetBy(dx: -panelPadding, dy: -panelPadding)
		return RingLayout(
			ringRect: ring, cornerRadius: radius, captionRect: caption?.rect, captionSide: caption?.side,
			arrowRect: nil, arrowEdge: nil, panelFrame: panel)
	}

	/// Places an off-screen edge arrow and caption at `edge` of `windowFrame`, kept inside `display`.
	static func placeOffscreen(
		edge: RingEdge, windowFrame: CGRect, captionSize: CGSize, in display: CGRect
	) -> RingLayout {
		let visible = visiblePortion(of: windowFrame, in: display)
		let arrow = placeArrow(edge: edge, visibleWindow: visible, display: display)
		let caption = placeArrowCaption(size: captionSize, edge: edge, arrow: arrow, display: display)
		let content = caption.map { arrow.union($0.rect) } ?? arrow
		let panel = content.insetBy(dx: -panelPadding, dy: -panelPadding)
		return RingLayout(
			ringRect: nil, cornerRadius: 0, captionRect: caption?.rect, captionSide: caption?.side,
			arrowRect: arrow, arrowEdge: edge, panelFrame: panel)
	}

	// MARK: - AppKit coordinate boundary

	/// Converts a rect from global top-left screen points (UIElements / Core Graphics) to AppKit bottom-left screen
	/// points using the primary display's height (`NSScreen.screens.first?.frame.height`).
	static func toAppKit(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
		CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
	}

	/// Converts a rect from AppKit bottom-left screen points to global top-left screen points.
	static func fromAppKit(_ rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
		CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
	}

	// MARK: - Caption placement

	private static func placeCaption(
		size: CGSize, ring: CGRect, control: CGRect, display: CGRect
	) -> (rect: CGRect, side: RingCaptionSide)? {
		guard size.width > 0, size.height > 0, display.width > 0, display.height > 0 else { return nil }
		let order: [RingCaptionSide] = [.right, .left, .below, .above]

		// Pass 1: standard gap outside the ring, full caption size.
		for side in order {
			if let rect = candidateCaption(
				side: side, size: size, anchor: ring, gap: captionGap, control: control, display: display)
			{
				return (rect, side)
			}
		}
		// Pass 2: tight gap outside the control itself, still never intersecting the control.
		for side in order {
			if let rect = candidateCaption(
				side: side, size: size, anchor: control, gap: tightCaptionGap, control: control, display: display)
			{
				return (rect, side)
			}
		}
		// Pass 3: shrink width to fit the first side that still leaves room without intersecting the control.
		for side in order {
			if let rect = shrunkCaption(side: side, size: size, control: control, display: display) {
				return (rect, side)
			}
		}
		return nil
	}

	private static func candidateCaption(
		side: RingCaptionSide, size: CGSize, anchor: CGRect, gap: CGFloat, control: CGRect, display: CGRect
	) -> CGRect? {
		guard size.width <= display.width, size.height <= display.height else { return nil }
		let rect: CGRect
		switch side {
		case .right:
			let x = anchor.maxX + gap
			guard x + size.width <= display.maxX else { return nil }
			let y = clampOrigin(
				anchor.midY - size.height / 2, length: size.height, min: display.minY, max: display.maxY)
			rect = CGRect(x: x, y: y, width: size.width, height: size.height)
		case .left:
			let x = anchor.minX - gap - size.width
			guard x >= display.minX else { return nil }
			let y = clampOrigin(
				anchor.midY - size.height / 2, length: size.height, min: display.minY, max: display.maxY)
			rect = CGRect(x: x, y: y, width: size.width, height: size.height)
		case .below:
			let y = anchor.maxY + gap
			guard y + size.height <= display.maxY else { return nil }
			let x = clampOrigin(anchor.midX - size.width / 2, length: size.width, min: display.minX, max: display.maxX)
			rect = CGRect(x: x, y: y, width: size.width, height: size.height)
		case .above:
			let y = anchor.minY - gap - size.height
			guard y >= display.minY else { return nil }
			let x = clampOrigin(anchor.midX - size.width / 2, length: size.width, min: display.minX, max: display.maxX)
			rect = CGRect(x: x, y: y, width: size.width, height: size.height)
		}
		guard isInside(rect, bounds: display), !rect.intersects(control) else { return nil }
		return rect
	}

	private static func shrunkCaption(
		side: RingCaptionSide, size: CGSize, control: CGRect, display: CGRect
	) -> CGRect? {
		guard size.height <= display.height else { return nil }
		let availableWidth: CGFloat
		switch side {
		case .right: availableWidth = floor(display.maxX - (control.maxX + tightCaptionGap))
		case .left: availableWidth = floor((control.minX - tightCaptionGap) - display.minX)
		case .below, .above: availableWidth = floor(display.width)
		}
		let width = min(size.width, availableWidth)
		guard width >= minCaptionWidth else { return nil }
		return candidateCaption(
			side: side, size: CGSize(width: width, height: size.height), anchor: control, gap: tightCaptionGap,
			control: control, display: display)
	}

	// MARK: - Off-screen arrow placement

	private static func visiblePortion(of windowFrame: CGRect, in display: CGRect) -> CGRect {
		let clipped = windowFrame.intersection(display)
		if !clipped.isNull, clipped.width >= arrowSize.width, clipped.height >= arrowSize.height {
			return clipped
		}
		return display
	}

	private static func placeArrow(edge: RingEdge, visibleWindow: CGRect, display: CGRect) -> CGRect {
		let size = arrowSize
		let raw: CGRect
		switch edge {
		case .top:
			let x = clampOrigin(
				visibleWindow.midX - size.width / 2, length: size.width, min: display.minX, max: display.maxX)
			let y = clampOrigin(
				visibleWindow.minY + edgeInset, length: size.height, min: display.minY, max: display.maxY)
			raw = CGRect(x: x, y: y, width: size.width, height: size.height)
		case .bottom:
			let x = clampOrigin(
				visibleWindow.midX - size.width / 2, length: size.width, min: display.minX, max: display.maxX)
			let y = clampOrigin(
				visibleWindow.maxY - edgeInset - size.height, length: size.height, min: display.minY, max: display.maxY)
			raw = CGRect(x: x, y: y, width: size.width, height: size.height)
		case .left:
			let x = clampOrigin(
				visibleWindow.minX + edgeInset, length: size.width, min: display.minX, max: display.maxX)
			let y = clampOrigin(
				visibleWindow.midY - size.height / 2, length: size.height, min: display.minY, max: display.maxY)
			raw = CGRect(x: x, y: y, width: size.width, height: size.height)
		case .right:
			let x = clampOrigin(
				visibleWindow.maxX - edgeInset - size.width, length: size.width, min: display.minX, max: display.maxX)
			let y = clampOrigin(
				visibleWindow.midY - size.height / 2, length: size.height, min: display.minY, max: display.maxY)
			raw = CGRect(x: x, y: y, width: size.width, height: size.height)
		}
		return raw
	}

	private static func placeArrowCaption(
		size: CGSize, edge: RingEdge, arrow: CGRect, display: CGRect
	) -> (rect: CGRect, side: RingCaptionSide)? {
		guard size.width > 0, size.height > 0, display.width > 0, display.height > 0 else { return nil }
		// Prefer the inward side of the window so the caption sits clear of the window's edge.
		let preferred: [RingCaptionSide] =
			switch edge {
			case .top: [.below, .right, .left, .above]
			case .bottom: [.above, .right, .left, .below]
			case .left: [.right, .below, .above, .left]
			case .right: [.left, .below, .above, .right]
			}
		for side in preferred {
			if let rect = candidateCaption(
				side: side, size: size, anchor: arrow, gap: captionGap, control: arrow, display: display)
			{
				return (rect, side)
			}
		}
		for side in preferred {
			if let rect = shrunkCaption(side: side, size: size, control: arrow, display: display) {
				return (rect, side)
			}
		}
		return nil
	}

	// MARK: - Clamping helpers

	private static func clampRing(_ rect: CGRect, inside bounds: CGRect) -> CGRect {
		guard bounds.width > 0, bounds.height > 0 else { return rect }
		let left = max(bounds.minX, min(rect.minX, bounds.maxX))
		let right = min(bounds.maxX, max(rect.maxX, bounds.minX))
		let top = max(bounds.minY, min(rect.minY, bounds.maxY))
		let bottom = min(bounds.maxY, max(rect.maxY, bounds.minY))
		var clamped = CGRect(x: left, y: top, width: max(0, right - left), height: max(0, bottom - top))
		let minW = min(minTargetSize, bounds.width)
		let minH = min(minTargetSize, bounds.height)
		if clamped.width < minW {
			let x = clampOrigin(rect.midX - minW / 2, length: minW, min: bounds.minX, max: bounds.maxX)
			clamped = CGRect(x: x, y: clamped.minY, width: minW, height: clamped.height)
		}
		if clamped.height < minH {
			let y = clampOrigin(rect.midY - minH / 2, length: minH, min: bounds.minY, max: bounds.maxY)
			clamped = CGRect(x: clamped.minX, y: y, width: clamped.width, height: minH)
		}
		return clamped
	}

	private static func clampOrigin(_ proposed: CGFloat, length: CGFloat, min lower: CGFloat, max upper: CGFloat)
		-> CGFloat
	{
		min(max(proposed, lower), max(lower, upper - length))
	}

	private static func isInside(_ rect: CGRect, bounds: CGRect) -> Bool {
		rect.minX >= bounds.minX && rect.maxX <= bounds.maxX && rect.minY >= bounds.minY && rect.maxY <= bounds.maxY
	}
}
