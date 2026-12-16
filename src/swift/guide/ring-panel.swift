import AppKit
import CoreText
import QuartzCore

/// Visual styling and Core Graphics drawing shared by `RingPanel` (live overlay) and `RingPreview` (off-screen boards).
enum RingRenderer {
	/// Zen's sky accent (`#5CCCF9`).
	static let accentColor = srgb(0x5CCCF9)
	/// 1 pt dark outer outline so the ring reads on pure white and bright photos.
	static let outerOutlineColor = srgb(0x111110, alpha: 0.92)
	/// 1 pt light inner outline so the ring reads on pure black and dark/saturated photos.
	static let innerOutlineColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.92)
	/// Warm obsidian caption pill fill (`ZenColor.window`).
	static let pillFillColor = srgb(0x121211, alpha: 0.95)
	/// Accent pill border so the dark pill stays distinct on pure black.
	static let pillBorderColor = srgb(0x5CCCF9, alpha: 0.92)
	/// Caption text (`ZenColor.dial`).
	static let pillTextColor = srgb(0xF3F2EE)

	static let accentStrokeWidth: CGFloat = 3
	static let outlineStrokeWidth: CGFloat = 1
	static let captionFontSize: CGFloat = 18
	static let captionPaddingX: CGFloat = 10
	static let captionPaddingY: CGFloat = 5
	static let maxCaptionTextWidth: CGFloat = 236
	static let captionDotSize: CGFloat = 4
	static let captionDotGap: CGFloat = 7
	static let captionMaxCornerRadius: CGFloat = 12

	private static func srgb(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
		CGColor(
			srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
			blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
	}

	/// Measures the caption pill size for `caption` and optional walkthrough `step`. Returns `.zero` when both are empty.
	static func measureCaption(_ caption: String, step: (index: Int, total: Int)? = nil) -> CGSize {
		Pixel.registerFonts()
		guard let attributed = attributedCaption(caption, step: step) else { return .zero }
		let framesetter = CTFramesetterCreateWithAttributedString(attributed)
		let constraints = CGSize(width: maxCaptionTextWidth, height: 120)
		let textSize = CTFramesetterSuggestFrameSizeWithConstraints(
			framesetter, CFRange(location: 0, length: 0), nil, constraints, nil)
		let dotWidth: CGFloat = step == nil ? (captionDotSize + captionDotGap) : 0
		let width = ceil(textSize.width) + dotWidth + captionPaddingX * 2
		let height = max(26, ceil(textSize.height) + captionPaddingY * 2)
		return CGSize(width: width, height: height)
	}

	/// Draws the ring or off-screen arrow into `context` (bottom-left Core Graphics coordinates covering `canvasRect`,
	/// where `canvasRect` is in global top-left screen points).
	static func drawHighlight(
		layout: RingLayout, in context: CGContext, canvasRect: CGRect
	) {
		if let ring = layout.ringRect {
			let local = localBottomLeft(ring, in: canvasRect)
			drawRing(in: local, cornerRadius: layout.cornerRadius, context: context)
		}
		if let arrow = layout.arrowRect, let edge = layout.arrowEdge {
			let local = localBottomLeft(arrow, in: canvasRect)
			drawPixelArrow(in: local, edge: edge, context: context)
		}
	}

	/// Draws the caption pill into `context` (bottom-left Core Graphics coordinates covering `canvasRect`).
	static func drawCaption(
		_ caption: String, step: (index: Int, total: Int)?, layout: RingLayout, in context: CGContext,
		canvasRect: CGRect, appearance: NSAppearance.Name = .darkAqua
	) {
		guard let captionRect = layout.captionRect, let attributed = attributedCaption(caption, step: step) else {
			return
		}
		let local = localBottomLeft(captionRect, in: canvasRect)
		drawCaptionPill(attributed, hasDot: step == nil, in: local, appearance: appearance, context: context)
	}

	/// Renders a single-purpose layer image covering `panelFrame` at `scale`.
	static func renderImage(size: CGSize, scale: CGFloat, draw: (CGContext) -> Void) -> CGImage? {
		let pixelWidth = max(1, Int(ceil(size.width * scale)))
		let pixelHeight = max(1, Int(ceil(size.height * scale)))
		guard
			let context = CGContext(
				data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: 0,
				space: CGColorSpace(name: CGColorSpace.sRGB)!,
				bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
		else { return nil }
		context.scaleBy(x: scale, y: scale)
		context.setAllowsAntialiasing(true)
		context.setShouldAntialias(true)
		draw(context)
		return context.makeImage()
	}

	/// Converts a rect in global top-left coordinates to bottom-left local coordinates inside `canvasRect`.
	static func localBottomLeft(_ rect: CGRect, in canvasRect: CGRect) -> CGRect {
		CGRect(
			x: rect.minX - canvasRect.minX, y: canvasRect.maxY - rect.maxY, width: rect.width, height: rect.height)
	}

	// MARK: - Ring stroke

	private static func drawRing(in rect: CGRect, cornerRadius: CGFloat, context: CGContext) {
		context.saveGState()
		// Overlap the inner edges of the 1 pt outlines by 0.15 pt beneath the 3 pt accent stroke so anti-aliasing
		// never leaves a pale seam between the layers.
		let outerRect = rect.insetBy(dx: -2, dy: -2)
		let outerPath = roundedPath(outerRect, radius: cornerRadius + 2)
		context.addPath(outerPath)
		context.setStrokeColor(outerOutlineColor)
		context.setLineWidth(outlineStrokeWidth + 0.3)
		context.strokePath()

		let innerRect = rect.insetBy(dx: 2, dy: 2)
		if innerRect.width > 0, innerRect.height > 0 {
			let innerPath = roundedPath(innerRect, radius: max(0, cornerRadius - 2))
			context.addPath(innerPath)
			context.setStrokeColor(innerOutlineColor)
			context.setLineWidth(outlineStrokeWidth + 0.3)
			context.strokePath()
		}

		let accentPath = roundedPath(rect, radius: cornerRadius)
		context.addPath(accentPath)
		context.setStrokeColor(accentColor)
		context.setLineWidth(accentStrokeWidth)
		context.strokePath()
		context.restoreGState()
	}

	// MARK: - Caption pill

	private static func drawCaptionPill(
		_ attributed: NSAttributedString, hasDot: Bool, in rect: CGRect, appearance: NSAppearance.Name,
		context: CGContext
	) {
		context.saveGState()
		let radius = min(captionMaxCornerRadius, min(rect.width, rect.height) / 2)

		// Outer dark hairline matching the ring's dark outline keeps the accent border crisp on bright surfaces.
		let hairlineAlpha: CGFloat = appearance == .aqua ? 0.88 : 0.72
		let outerPath = roundedPath(rect.insetBy(dx: -0.6, dy: -0.6), radius: radius + 0.6)
		context.addPath(outerPath)
		context.setStrokeColor(
			CGColor(srgbRed: 0x11 / 255.0, green: 0x11 / 255.0, blue: 0x10 / 255.0, alpha: hairlineAlpha))
		context.setLineWidth(1)
		context.strokePath()

		// Solid warm obsidian pill body.
		let fillPath = roundedPath(rect, radius: radius)
		context.addPath(fillPath)
		context.setFillColor(pillFillColor)
		context.fillPath()

		// Crisp Zen accent border keeps the pill legible on pure black.
		let borderPath = roundedPath(rect.insetBy(dx: 0.6, dy: 0.6), radius: max(0, radius - 0.6))
		context.addPath(borderPath)
		context.setStrokeColor(pillBorderColor)
		context.setLineWidth(1.25)
		context.strokePath()

		// Pixel indicator dot for plain captions (step badges already start with accent text).
		var textMinX = rect.minX + captionPaddingX
		if hasDot {
			let dot = CGRect(
				x: textMinX, y: floor(rect.midY - captionDotSize / 2), width: captionDotSize, height: captionDotSize)
			context.setFillColor(accentColor)
			context.fill(dot)
			textMinX += captionDotSize + captionDotGap
		}

		let textWidth = max(1, rect.maxX - captionPaddingX - textMinX)
		let framesetter = CTFramesetterCreateWithAttributedString(attributed)
		let measured = CTFramesetterSuggestFrameSizeWithConstraints(
			framesetter, CFRange(location: 0, length: 0), nil, CGSize(width: textWidth, height: rect.height), nil)
		let drawHeight = min(rect.height - 2, ceil(measured.height))
		let textRect = CGRect(
			x: textMinX, y: rect.midY - drawHeight / 2 + 1, width: textWidth, height: drawHeight)
		let framePath = CGPath(rect: textRect, transform: nil)
		let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), framePath, nil)
		context.textMatrix = .identity
		CTFrameDraw(frame, context)
		context.restoreGState()
	}

	private static func attributedCaption(_ caption: String, step: (index: Int, total: Int)?) -> NSAttributedString? {
		let cleaned = PixelText.drawable(caption.trimmingCharacters(in: .whitespacesAndNewlines))
		guard !cleaned.isEmpty || step != nil else { return nil }
		let font = Pixel.nsFont(captionFontSize)
		let paragraph = NSMutableParagraphStyle()
		paragraph.lineBreakMode = .byTruncatingTail
		paragraph.lineSpacing = 1
		let result = NSMutableAttributedString()
		if let step {
			let prefix = cleaned.isEmpty ? "\(step.index)/\(step.total)" : "\(step.index)/\(step.total) · "
			result.append(
				NSAttributedString(
					string: prefix,
					attributes: [
						.font: font, .foregroundColor: NSColor(cgColor: accentColor) ?? .white,
						.paragraphStyle: paragraph,
					]))
		}
		if !cleaned.isEmpty {
			result.append(
				NSAttributedString(
					string: cleaned,
					attributes: [
						.font: font, .foregroundColor: NSColor(cgColor: pillTextColor) ?? .white,
						.paragraphStyle: paragraph,
					]))
		}
		return result
	}

	// MARK: - Pixel arrow

	/// 13×13 upward-pointing pixel arrow (`D` = dark outline, `A` = Zen sky accent, `L` = inner light highlight).
	private static let upArrowGrid: [String] = [
		"......D......",
		".....DAD.....",
		"....DALAD....",
		"...DALALAD...",
		"..DALAAALAD..",
		".DAAAAAAAAAD.",
		".DDDDAAADDDD.",
		"....DALAD....",
		"....DALAD....",
		"....DALAD....",
		"....DAAAD....",
		"....DAAAD....",
		"....DDDDD....",
	]

	private static func drawPixelArrow(in rect: CGRect, edge: RingEdge, context: CGContext) {
		let cells = upArrowGrid.count
		let pixel = floor(min(rect.width, rect.height) / CGFloat(cells))
		guard pixel >= 1 else { return }
		let gridSize = pixel * CGFloat(cells)
		let originX = floor(rect.midX - gridSize / 2)
		let originY = floor(rect.midY - gridSize / 2)

		context.saveGState()
		context.setShouldAntialias(false)
		for (row, line) in upArrowGrid.enumerated() {
			for (col, ch) in line.enumerated() {
				let color: CGColor
				switch ch {
				case "D": color = outerOutlineColor
				case "A": color = accentColor
				case "L": color = innerOutlineColor
				default: continue
				}
				let (rx, ry) = rotatedGridCell(col: col, row: row, size: cells, edge: edge)
				// Grid row 0 is at the visual top; Core Graphics y grows upward.
				let drawX = originX + CGFloat(rx) * pixel
				let drawY = originY + CGFloat(cells - 1 - ry) * pixel
				context.setFillColor(color)
				context.fill(CGRect(x: drawX, y: drawY, width: pixel, height: pixel))
			}
		}
		context.restoreGState()
	}

	private static func rotatedGridCell(col: Int, row: Int, size: Int, edge: RingEdge) -> (Int, Int) {
		let last = size - 1
		switch edge {
		case .top: return (col, row)
		case .bottom: return (last - col, last - row)
		case .left: return (row, last - col)
		case .right: return (last - row, col)
		}
	}

	private static func roundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
		let clamped = min(max(0, radius), min(rect.width, rect.height) / 2)
		return CGPath(roundedRect: rect, cornerWidth: clamped, cornerHeight: clamped, transform: nil)
	}
}

/// Borderless, click-through overlay panel that never activates PixelZen and is never shifted below the menu bar.
private final class GuideOverlayPanel: NSPanel {
	override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
	override var canBecomeKey: Bool { false }
	override var canBecomeMain: Bool { false }
}

/// Layer-backed content view with a separate highlight layer (ring or pixel arrow) and static caption pill layer.
/// Drawings are rasterised once on state change; after the arrival pulse completes, nothing animates (0% idle CPU).
private final class RingContentView: NSView {
	private let highlightLayer = CALayer()
	private let captionLayer = CALayer()

	override init(frame: NSRect) {
		super.init(frame: frame)
		wantsLayer = true
		layer?.backgroundColor = .clear
		highlightLayer.contentsGravity = .resize
		captionLayer.contentsGravity = .resize
		layer?.addSublayer(highlightLayer)
		layer?.addSublayer(captionLayer)
	}

	required init?(coder: NSCoder) { nil }

	func render(
		layout: RingLayout, caption: String, step: (index: Int, total: Int)?, scale: CGFloat,
		appearance: NSAppearance.Name
	) {
		let size = layout.panelFrame.size
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		frame = NSRect(origin: .zero, size: size)
		highlightLayer.frame = CGRect(origin: .zero, size: size)
		captionLayer.frame = CGRect(origin: .zero, size: size)
		highlightLayer.contentsScale = scale
		captionLayer.contentsScale = scale
		highlightLayer.contents = RingRenderer.renderImage(size: size, scale: scale) { context in
			RingRenderer.drawHighlight(layout: layout, in: context, canvasRect: layout.panelFrame)
		}
		captionLayer.contents = RingRenderer.renderImage(size: size, scale: scale) { context in
			RingRenderer.drawCaption(
				caption, step: step, layout: layout, in: context, canvasRect: layout.panelFrame,
				appearance: appearance)
		}
		CATransaction.commit()
	}

	/// Runs two soft arrival pulses on the highlight layer, then removes the animation cleanly so nothing runs while
	/// still. Scale stays within 1 pt outward so the stroke never clips against the 4 pt panel padding.
	func playArrivalPulse(in panelSize: CGSize) {
		stopAnimations()
		let maxSide = max(1, max(panelSize.width, panelSize.height))
		let peakScale = 1 + min(0.025, 1.0 / maxSide)

		let scale = CAKeyframeAnimation(keyPath: "transform.scale")
		scale.values = [1.0, peakScale, 1.0]
		scale.keyTimes = [0, 0.45, 1.0]
		scale.timingFunctions = [
			CAMediaTimingFunction(name: .easeOut),
			CAMediaTimingFunction(name: .easeInEaseOut),
		]

		let opacity = CAKeyframeAnimation(keyPath: "opacity")
		opacity.values = [1.0, 0.58, 1.0]
		opacity.keyTimes = [0, 0.45, 1.0]
		opacity.timingFunctions = [
			CAMediaTimingFunction(name: .easeInEaseOut),
			CAMediaTimingFunction(name: .easeInEaseOut),
		]

		let group = CAAnimationGroup()
		group.animations = [scale, opacity]
		group.duration = 0.55
		group.repeatCount = 2
		group.isRemovedOnCompletion = true
		group.fillMode = .removed
		highlightLayer.add(group, forKey: "arrivalPulse")
	}

	func stopAnimations() {
		highlightLayer.removeAllAnimations()
		captionLayer.removeAllAnimations()
	}
}

/// Draws a single guide ring (or off-screen pixel arrow) and its pixel-font caption in a tight, click-through,
/// screenshot-invisible `NSPanel`. Conforms to `RingDisplay` (`src/swift/guide/guide-contract.swift`).
@MainActor final class RingPanel: RingDisplay {
	private enum Mode {
		case ring(RingSpec)
		case offscreen(edge: RingEdge, windowFrame: CGRect, caption: String)
	}

	private var panel: NSPanel?
	private var endingTask: Task<Void, Never>?
	private let contentView = RingContentView(frame: .zero)
	private var mode: Mode?
	private var currentLayout: RingLayout?
	private var isShown = false
	private var isSuppressedForScreenshot = false
	private var workspaceObservers: [NSObjectProtocol] = []
	private var lastAnnouncedCaption: String?
	/// When "ring moved" was last logged: a followed control moves up to 15 times a second while you scroll.
	private var lastMoveLoggedAt: Date?

	/// Injectable Reduce Motion check (defaults to macOS's accessibility setting).
	var isReducedMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

	deinit {
		endingTask?.cancel()
		let center = NSWorkspace.shared.notificationCenter
		for token in workspaceObservers { center.removeObserver(token) }
	}

	var shownFrame: CGRect? {
		guard isShown, let layout = currentLayout else { return nil }
		return layout.panelFrame
	}

	/// The ring, caption and arrow as drawn right now, or nil when nothing is shown (Zen perches beside them).
	var shownLayout: RingLayout? { isShown ? currentLayout : nil }

	func show(_ ring: RingSpec) {
		dismissEnding()
		mode = .ring(ring)
		let reduced = isReducedMotion()
		let display = displayBounds(for: ring.frame, includesMenuBar: ring.isInMenu)
		let captionSize = RingRenderer.measureCaption(ring.caption, step: ring.step)
		let layout = RingLayout.place(
			controlFrame: ring.frame, shape: ring.shape, captionSize: captionSize, in: display.bounds)
		present(
			layout: layout, caption: ring.caption, step: ring.step, isInMenu: ring.isInMenu,
			scale: display.scale, isArrival: true, reduced: reduced)
		announce(ring.caption, step: ring.step)
		Log.info(message: reduced ? "guide: ring shown (reduced motion)" : "guide: ring shown")
	}

	func move(to frame: CGRect) {
		guard case .ring(var spec) = mode else { return }
		spec.frame = frame
		mode = .ring(spec)
		let reduced = isReducedMotion()
		let display = displayBounds(for: spec.frame, includesMenuBar: spec.isInMenu)
		let captionSize = RingRenderer.measureCaption(spec.caption, step: spec.step)
		let layout = RingLayout.place(
			controlFrame: spec.frame, shape: spec.shape, captionSize: captionSize, in: display.bounds)
		let wasShown = isShown
		present(
			layout: layout, caption: spec.caption, step: spec.step, isInMenu: spec.isInMenu,
			scale: display.scale, isArrival: !wasShown, reduced: reduced)
		logMoved()
	}

	func showOffscreen(edge: RingEdge, windowFrame: CGRect, caption: String) {
		dismissEnding()
		let wasShown = isShown
		mode = .offscreen(edge: edge, windowFrame: windowFrame, caption: caption)
		let reduced = isReducedMotion()
		let display = displayBounds(for: windowFrame, includesMenuBar: false)
		let captionSize = RingRenderer.measureCaption(caption)
		let layout = RingLayout.placeOffscreen(
			edge: edge, windowFrame: windowFrame, captionSize: captionSize, in: display.bounds)
		present(
			layout: layout, caption: caption, step: nil, isInMenu: false, scale: display.scale,
			isArrival: !wasShown, reduced: reduced)
		if caption != lastAnnouncedCaption {
			announce(caption, step: nil)
		}
		if wasShown {
			logMoved()
		} else {
			Log.info(message: reduced ? "guide: ring shown (reduced motion)" : "guide: ring shown")
		}
	}

	func hide() {
		guard isShown || panel?.isVisible == true else { return }
		isShown = false
		isSuppressedForScreenshot = false
		contentView.stopAnimations()
		stopWorkspaceObservers()
		panel?.orderOut(nil)
		Log.info(message: "guide: ring hidden")
	}

	func end(_ reason: RingEnding) {
		if let caption = reason.caption, isShown, panel?.isVisible == true, !isSuppressedForScreenshot {
			presentEnding(caption)
		}
		isShown = false
		isSuppressedForScreenshot = false
		mode = nil
		currentLayout = nil
		lastAnnouncedCaption = nil
		contentView.stopAnimations()
		stopWorkspaceObservers()
		if endingTask == nil { closePanel() }
	}

	private func presentEnding(_ caption: String) {
		let display: (bounds: CGRect, scale: CGFloat)
		let layout: RingLayout
		let captionSize = RingRenderer.measureCaption(caption)
		switch mode {
		case .ring(let ring):
			display = displayBounds(for: ring.frame, includesMenuBar: ring.isInMenu)
			layout = RingLayout.place(
				controlFrame: ring.frame, shape: ring.shape, captionSize: captionSize, in: display.bounds)
		case .offscreen(let edge, let frame, _):
			display = displayBounds(for: frame, includesMenuBar: false)
			layout = RingLayout.placeOffscreen(
				edge: edge, windowFrame: frame, captionSize: captionSize, in: display.bounds)
		case nil:
			return
		}
		present(
			layout: layout, caption: caption, step: nil, isInMenu: false, scale: display.scale,
			isArrival: false, reduced: true)
		guard let panel, panel.isVisible else { return }
		announce(caption, step: nil)
		endingTask = Task { [weak self, weak panel] in
			do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
			guard let self, let panel, self.panel === panel else { return }
			NSAnimationContext.runAnimationGroup { context in
				context.duration = 0.2
				panel.animator().alphaValue = 0
			} completionHandler: { [weak self, weak panel] in
				MainActor.assumeIsolated {
					guard let self, let panel, self.panel === panel else { return }
					self.dismissEnding()
				}
			}
		}
	}

	private func dismissEnding() {
		guard let endingTask else { return }
		endingTask.cancel()
		self.endingTask = nil
		closePanel()
	}

	private func closePanel() {
		guard let existing = panel else { return }
		existing.orderOut(nil)
		existing.contentView = nil
		existing.close()
		panel = nil
	}

	/// "guide: ring moved", at most once a second.
	private func logMoved() {
		let now = Date()
		if let last = lastMoveLoggedAt, now.timeIntervalSince(last) < 1 { return }
		lastMoveLoggedAt = now
		Log.info(message: "guide: ring moved")
	}

	// MARK: - Panel presentation

	private func present(
		layout: RingLayout, caption: String, step: (index: Int, total: Int)?, isInMenu: Bool,
		scale: CGFloat, isArrival: Bool, reduced: Bool
	) {
		currentLayout = layout
		let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
		let appKitFrame = RingLayout.toAppKit(layout.panelFrame, primaryScreenHeight: primaryHeight)
		let activePanel = ensurePanel(initialFrame: appKitFrame)
		activePanel.level =
			isInMenu
			? NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
			: .floating
		let appearance = activePanel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) ?? .darkAqua
		contentView.render(layout: layout, caption: caption, step: step, scale: scale, appearance: appearance)

		isShown = true
		startWorkspaceObservers()
		isSuppressedForScreenshot = Self.isScreenshotUIActive()

		if isSuppressedForScreenshot {
			activePanel.setFrame(appKitFrame, display: true)
			activePanel.alphaValue = 0
			activePanel.orderOut(nil)
			return
		}

		if !isArrival, activePanel.isVisible {
			if reduced {
				activePanel.setFrame(appKitFrame, display: true)
			} else {
				NSAnimationContext.runAnimationGroup { context in
					context.duration = 0.08
					context.timingFunction = CAMediaTimingFunction(name: .easeOut)
					activePanel.animator().setFrame(appKitFrame, display: true)
				}
			}
			keepPanelOnActiveSpace()
			return
		}

		activePanel.setFrame(appKitFrame, display: true)
		activePanel.alphaValue = 0
		activePanel.orderFrontRegardless()
		keepPanelOnActiveSpace()

		guard let livePanel = panel else { return }
		if reduced {
			contentView.stopAnimations()
			NSAnimationContext.runAnimationGroup { context in
				context.duration = 0.15
				context.timingFunction = CAMediaTimingFunction(name: .easeOut)
				livePanel.animator().alphaValue = 1
			}
		} else {
			NSAnimationContext.runAnimationGroup { context in
				context.duration = 0.12
				context.timingFunction = CAMediaTimingFunction(name: .easeOut)
				livePanel.animator().alphaValue = 1
			}
			contentView.playArrivalPulse(in: layout.panelFrame.size)
		}
	}

	private func ensurePanel(initialFrame: NSRect) -> NSPanel {
		if let existing = panel { return existing }
		let created = Self.makePanel(
			frame: initialFrame, style: [.borderless, .nonactivatingPanel])
		created.isOpaque = false
		created.backgroundColor = .clear
		created.hasShadow = false
		created.ignoresMouseEvents = true
		created.hidesOnDeactivate = false
		created.isReleasedWhenClosed = false
		created.sharingType = .none
		created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
		created.level = .floating
		created.contentView = contentView
		created.setAccessibilityLabel("Zen guide ring")
		panel = created
		return created
	}

	private func keepPanelOnActiveSpace() {
		guard var active = panel else { return }
		OverlayPanel.keepOnActiveSpace(&active, name: "ring", make: Self.makePanel)
		panel = active
	}

	private static func makePanel(frame: NSRect, style: NSWindow.StyleMask) -> NSPanel {
		GuideOverlayPanel(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
	}

	// MARK: - Display lookup

	private func displayBounds(for topLeftFrame: CGRect, includesMenuBar: Bool) -> (bounds: CGRect, scale: CGFloat) {
		let screens = NSScreen.screens
		guard let primaryHeight = screens.first?.frame.height else {
			return (CGRect(x: 0, y: 0, width: 1440, height: 900), 2)
		}
		let center = CGPoint(x: topLeftFrame.midX, y: topLeftFrame.midY)
		let screen =
			screens.first {
				RingLayout.fromAppKit($0.frame, primaryScreenHeight: primaryHeight).contains(center)
			}
			?? screens.max { a, b in
				let aRect = RingLayout.fromAppKit(a.frame, primaryScreenHeight: primaryHeight)
				let bRect = RingLayout.fromAppKit(b.frame, primaryScreenHeight: primaryHeight)
				return area(aRect.intersection(topLeftFrame)) < area(bRect.intersection(topLeftFrame))
			}
			?? NSScreen.main ?? screens[0]
		let raw = includesMenuBar ? screen.frame : screen.visibleFrame
		let bounds = RingLayout.fromAppKit(raw, primaryScreenHeight: primaryHeight)
		return (bounds, screen.backingScaleFactor)
	}

	private func area(_ rect: CGRect) -> CGFloat {
		rect.isNull ? 0 : max(0, rect.width) * max(0, rect.height)
	}

	// MARK: - VoiceOver

	private func announce(_ caption: String, step: (index: Int, total: Int)?) {
		let trimmed = caption.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return }
		lastAnnouncedCaption = trimmed
		let message: String
		if let step, !trimmed.lowercased().hasPrefix("step ") {
			message = "Step \(step.index) of \(step.total): \(trimmed)"
		} else {
			message = trimmed
		}
		guard let app = NSApp else { return }
		NSAccessibility.post(
			element: app, notification: .announcementRequested,
			userInfo: [
				.announcement: message,
				.priority: NSAccessibilityPriorityLevel.high.rawValue,
			])
	}

	// MARK: - Screenshot UI observer (active only while a ring is shown)

	private func startWorkspaceObservers() {
		guard workspaceObservers.isEmpty else { return }
		let center = NSWorkspace.shared.notificationCenter
		let onActivate = center.addObserver(
			forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
		) { [weak self] note in
			let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
			MainActor.assumeIsolated { self?.handleWorkspaceChange(activated: app, terminated: nil) }
		}
		let onTerminate = center.addObserver(
			forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
		) { [weak self] note in
			let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
			MainActor.assumeIsolated { self?.handleWorkspaceChange(activated: nil, terminated: app) }
		}
		workspaceObservers = [onActivate, onTerminate]
	}

	private func stopWorkspaceObservers() {
		guard !workspaceObservers.isEmpty else { return }
		let center = NSWorkspace.shared.notificationCenter
		for token in workspaceObservers { center.removeObserver(token) }
		workspaceObservers = []
	}

	private func handleWorkspaceChange(activated: NSRunningApplication?, terminated: NSRunningApplication?) {
		guard isShown, let activePanel = panel else { return }
		if let activated, Self.isScreenshotUI(activated) {
			guard !isSuppressedForScreenshot else { return }
			isSuppressedForScreenshot = true
			contentView.stopAnimations()
			let reduced = isReducedMotion()
			NSAnimationContext.runAnimationGroup { context in
				context.duration = reduced ? 0 : 0.1
				activePanel.animator().alphaValue = 0
			} completionHandler: { [weak self] in
				MainActor.assumeIsolated {
					guard let self, self.isSuppressedForScreenshot else { return }
					self.panel?.orderOut(nil)
				}
			}
			return
		}
		let screenshotEnded =
			(terminated.map(Self.isScreenshotUI) ?? false)
			|| (activated != nil && !Self.isScreenshotUIActive())
		if isSuppressedForScreenshot, screenshotEnded {
			isSuppressedForScreenshot = false
			activePanel.alphaValue = 0
			activePanel.orderFrontRegardless()
			keepPanelOnActiveSpace()
			guard let livePanel = panel else { return }
			let reduced = isReducedMotion()
			NSAnimationContext.runAnimationGroup { context in
				context.duration = 0.15
				livePanel.animator().alphaValue = 1
			}
		}
	}

	private static func isScreenshotUI(_ app: NSRunningApplication) -> Bool {
		app.bundleIdentifier == "com.apple.screencaptureui"
			|| app.localizedName?.lowercased() == "screencaptureui"
	}

	private static func isScreenshotUIActive() -> Bool {
		guard let front = NSWorkspace.shared.frontmostApplication else { return false }
		return isScreenshotUI(front)
	}
}
