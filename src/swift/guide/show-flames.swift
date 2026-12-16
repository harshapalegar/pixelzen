import AppKit
import CoreText
import ImageIO
import QuartzCore
import UniformTypeIdentifiers

// "Show Zen" flames overlay (docs/zen/SHOW-ME-PLAN.md §9b).
// Pre-renders pixel-art sprites once into a texture atlas, composites them with Core Animation layers (no per-frame
// CPU drawing), and keeps the display link alive only while animating so idle CPU stays at 0%.

/// Short audio cues for the flames overlay, routed through the existing sound system when enabled.
enum FlameSound: Equatable, Sendable {
	case ignite
	case release
}

/// Colour palette shared by `FlameSpriteAtlas`, `FlameRenderer`, `ShowFlames`, and `FlamePreview`.
enum FlamePalette {
	static let outline = srgb(0x111110, alpha: 0.94)
	static let emberRed = srgb(0xE63E26)
	static let zenOrange = srgb(0xFF7D24)
	static let warmGold = srgb(0xFFD24D)
	static let paleTip = srgb(0xFFF8C8)
	static let flashCore = CGColor(srgbRed: 1, green: 0.98, blue: 0.88, alpha: 1)

	static let greyDark = srgb(0x646461)
	static let greyMid = srgb(0x90908C)
	static let greyLight = srgb(0xB8B8B3)
	static let greyPale = srgb(0xD8D8D4)

	static let smokeOuter = srgb(0x30302E, alpha: 0.72)
	static let smokeMid = srgb(0x888884, alpha: 0.92)
	static let smokeLight = srgb(0xBEBEB9, alpha: 0.95)

	static let pillFill = srgb(0x121211, alpha: 0.95)
	static let pillText = srgb(0xF3F2EE)

	static func srgb(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
		CGColor(
			srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
			green: CGFloat((hex >> 8) & 0xFF) / 255,
			blue: CGFloat(hex & 0xFF) / 255,
			alpha: alpha)
	}
}

/// Pre-rendered pixel-art sprite atlas cached once per display backing scale.
/// Live frames only swap `CALayer.contents` and transforms — zero per-frame CPU rasterisation.
final class FlameSpriteAtlas: @unchecked Sendable {
	let scale: CGFloat
	let fireFrames: [CGImage]
	let greyFrame: CGImage
	let embers: [CGImage]
	let spark: CGImage
	let smoke: CGImage

	private static let lock = NSLock()
	private static var cache: [Int: FlameSpriteAtlas] = [:]

	static func shared(scale: CGFloat) -> FlameSpriteAtlas {
		let key = max(1, Int((scale * 10).rounded()))
		lock.lock()
		defer { lock.unlock() }
		if let existing = cache[key] { return existing }
		let created = FlameSpriteAtlas(scale: CGFloat(key) / 10)
		cache[key] = created
		return created
	}

	private init(scale: CGFloat) {
		self.scale = scale
		self.fireFrames = Self.flameGrids.map { Self.renderGrid($0, palette: Self.firePalette, scale: scale) }
		self.greyFrame = Self.renderGrid(Self.flameGrids[0], palette: Self.greyPalette, scale: scale)
		self.embers = Self.emberPalettes.map { Self.renderGrid(Self.emberGrid, palette: $0, scale: scale) }
		self.spark = Self.renderGrid(Self.sparkGrid, palette: Self.sparkPalette, scale: scale)
		self.smoke = Self.renderGrid(Self.smokeGrid, palette: Self.smokePalette, scale: scale)
	}

	func emberImage(warmth: CGFloat) -> CGImage {
		if warmth >= 0.72 { return embers[2] }
		if warmth >= 0.38 { return embers[1] }
		return embers[0]
	}

	// MARK: - Pixel art grids (12×15 flames, 4×4 embers, 11×11 spark, 5×5 smoke)

	private static let flameGrids: [[String]] = [
		// Frame 0: tall right-leaning tongue
		[
			".......D....",
			"......DWD...",
			".....DWYOD..",
			"....DOYWOD..",
			"....DOYYOD..",
			"...DOYWWOD..",
			"..DOOYWYOD..",
			"..DOYWWYOD..",
			".DROYWWYORD.",
			".DROYYYYORD.",
			".DRROYYORRD.",
			".DRRROORRRD.",
			"..DRROORRD..",
			"...DDRRDD...",
			"....DDDD....",
		],
		// Frame 1: left-leaning flicker with tiny side lick
		[
			"............",
			"...D........",
			"..DWD...D...",
			"..DWOD.DWD..",
			"...DOYOYOD..",
			"...DOYWYOD..",
			"..DOYWWYOD..",
			"..DOYWWYOD..",
			".DROYWWYORD.",
			".DROYYYYORD.",
			".DRROYYORRD.",
			".DRRROORRRD.",
			"..DRROORRD..",
			"...DDRRDD...",
			"....DDDD....",
		],
		// Frame 2: hot centred peak with detached tip pixel
		[
			".....D......",
			"....DWD.....",
			".....D......",
			"....DWD.....",
			"...DWYWOD...",
			"...DOYWOD...",
			"..DOYWWYOD..",
			"..DOYWWYOD..",
			".DROYWWYORD.",
			".DROYYYYORD.",
			".DRROYYORRD.",
			".DRRROORRRD.",
			"..DRROORRD..",
			"...DDRRDD...",
			"....DDDD....",
		],
	]

	private static let emberGrid: [String] = [
		".DD.",
		"DYYD",
		"DOOD",
		".DD.",
	]

	private static let sparkGrid: [String] = [
		".....D.....",
		"....DOD....",
		"...DOYOD...",
		"..DOYWYOD..",
		".DOYWWWYOD.",
		"DOYWWWWWYOD",
		".DOYWWWYOD.",
		"..DOYWYOD..",
		"...DOYOD...",
		"....DOD....",
		".....D.....",
	]

	private static let smokeGrid: [String] = [
		".DDD.",
		"DLLLD",
		"DLMLD",
		"DMMMD",
		".DDD.",
	]

	private static let firePalette: [Character: CGColor] = [
		"D": FlamePalette.outline,
		"R": FlamePalette.emberRed,
		"O": FlamePalette.zenOrange,
		"Y": FlamePalette.warmGold,
		"W": FlamePalette.paleTip,
	]

	private static let greyPalette: [Character: CGColor] = [
		"D": FlamePalette.outline,
		"R": FlamePalette.greyDark,
		"O": FlamePalette.greyMid,
		"Y": FlamePalette.greyLight,
		"W": FlamePalette.greyPale,
	]

	private static let emberPalettes: [[Character: CGColor]] = [
		["D": FlamePalette.outline, "O": FlamePalette.emberRed, "Y": FlamePalette.zenOrange],
		["D": FlamePalette.outline, "O": FlamePalette.zenOrange, "Y": FlamePalette.warmGold],
		["D": FlamePalette.outline, "O": FlamePalette.warmGold, "Y": FlamePalette.paleTip],
	]

	private static let sparkPalette: [Character: CGColor] = [
		"D": FlamePalette.outline,
		"O": FlamePalette.zenOrange,
		"Y": FlamePalette.warmGold,
		"W": FlamePalette.flashCore,
	]

	private static let smokePalette: [Character: CGColor] = [
		"D": FlamePalette.smokeOuter,
		"M": FlamePalette.smokeMid,
		"L": FlamePalette.smokeLight,
	]

	private static func renderGrid(_ grid: [String], palette: [Character: CGColor], scale: CGFloat) -> CGImage {
		let rows = grid.count
		let cols = grid.first?.count ?? 1
		let size = CGSize(width: CGFloat(cols), height: CGFloat(rows))
		let image = RingRenderer.renderImage(size: size, scale: scale) { context in
			context.setShouldAntialias(false)
			for (row, line) in grid.enumerated() {
				for (col, ch) in line.enumerated() {
					guard let color = palette[ch] else { continue }
					context.setFillColor(color)
					context.fill(CGRect(x: CGFloat(col), y: CGFloat(rows - 1 - row), width: 1, height: 1))
				}
			}
		}
		return image!
	}
}

/// Core Graphics drawing helpers shared between `ShowFlames` (ring & caption layers) and `FlamePreview` (PNG boards).
enum FlameRenderer {
	/// Draws the solid or subtle ring stroke (plain ring for Reduce Motion, warm trace while snapped, bright flash on
	/// release) into `context` (bottom-left local coordinates covering `canvasRect`).
	static func drawRing(for frame: FlameFrame, in context: CGContext, canvasRect: CGRect) {
		guard frame.ringStrokeAlpha > 0.001 || frame.flashAlpha > 0.001 else { return }
		let local = RingRenderer.localBottomLeft(frame.ringRect, in: canvasRect)
		let radius = min(frame.cornerRadius, min(local.width, local.height) / 2)

		context.saveGState()
		if frame.isReducedMotion {
			// Plain 2 pt ring in Zen's accent (or grey for `.off`) with crisp dark outer / light inner contrast edges.
			let accent =
				frame.greyAmount > 0.5
				? FlamePalette.greyMid.copy(alpha: frame.ringStrokeAlpha) ?? FlamePalette.greyMid
				: RingRenderer.accentColor.copy(alpha: frame.ringStrokeAlpha) ?? RingRenderer.accentColor
			let outer = FlamePalette.outline.copy(alpha: 0.85 * frame.ringStrokeAlpha) ?? FlamePalette.outline
			let outerRect = local.insetBy(dx: -1.5, dy: -1.5)
			context.addPath(roundedPath(outerRect, radius: radius + 1.5))
			context.setStrokeColor(outer)
			context.setLineWidth(1)
			context.strokePath()

			context.addPath(roundedPath(local, radius: radius))
			context.setStrokeColor(accent)
			context.setLineWidth(frame.ringStrokeWidth)
			context.strokePath()
			context.restoreGState()
			return
		}

		// Fiery / closing solid ring with dark outer outline so it reads on pure white.
		let strokeColor: CGColor
		if frame.greyAmount > 0.5 {
			strokeColor = FlamePalette.greyMid.copy(alpha: frame.ringStrokeAlpha) ?? FlamePalette.greyMid
		} else if frame.flashAlpha > 0.05 {
			strokeColor = blendedColor(
				from: FlamePalette.zenOrange, to: FlamePalette.flashCore, t: frame.flashAlpha,
				alpha: max(frame.ringStrokeAlpha, frame.flashAlpha))
		} else {
			strokeColor = FlamePalette.zenOrange.copy(alpha: frame.ringStrokeAlpha) ?? FlamePalette.zenOrange
		}

		let outlineAlpha = min(0.9, max(frame.ringStrokeAlpha, frame.flashAlpha) * 0.9)
		if let outerColor = FlamePalette.outline.copy(alpha: outlineAlpha) {
			let outerRect = local.insetBy(dx: -1.8, dy: -1.8)
			context.addPath(roundedPath(outerRect, radius: radius + 1.8))
			context.setStrokeColor(outerColor)
			context.setLineWidth(1.2)
			context.strokePath()
		}

		context.addPath(roundedPath(local, radius: radius))
		context.setStrokeColor(strokeColor)
		context.setLineWidth(frame.ringStrokeWidth)
		context.strokePath()

		// Bright inner flash halo peaking on `.sent` release.
		if frame.flashAlpha > 0.01, let glow = FlamePalette.flashCore.copy(alpha: frame.flashAlpha * 0.85) {
			let innerRect = local.insetBy(dx: -2.5 * frame.flashAlpha, dy: -2.5 * frame.flashAlpha)
			context.addPath(roundedPath(innerRect, radius: radius + 2.5 * frame.flashAlpha))
			context.setStrokeColor(glow)
			context.setLineWidth(2.5)
			context.strokePath()
		}
		context.restoreGState()
	}

	/// Draws the caption pill beside a snapped control or `.off(reason:)` ring, matching `RingRenderer`'s style.
	static func drawCaption(
		for frame: FlameFrame, in context: CGContext, canvasRect: CGRect, appearance: NSAppearance.Name = .darkAqua
	) {
		guard let text = frame.caption, let captionRect = frame.captionRect, !text.isEmpty else { return }
		let local = RingRenderer.localBottomLeft(captionRect, in: canvasRect)
		let accentColor: CGColor
		if frame.greyAmount > 0.5 {
			accentColor = FlamePalette.greyMid
		} else if frame.isReducedMotion {
			accentColor = RingRenderer.accentColor
		} else {
			accentColor = FlamePalette.zenOrange
		}
		drawCaptionPill(text, accent: accentColor, in: local, appearance: appearance, context: context)
	}

	/// Draws an entire `FlameFrame` into `context` (used by `FlamePreview` off-screen renders).
	static func drawFrame(
		_ frame: FlameFrame, in context: CGContext, canvasRect: CGRect, scale: CGFloat,
		appearance: NSAppearance.Name = .darkAqua
	) {
		let atlas = FlameSpriteAtlas.shared(scale: scale)
		drawRing(for: frame, in: context, canvasRect: canvasRect)

		context.saveGState()
		context.interpolationQuality = .none

		// Ignite spark at the pointer.
		if let igniteSpark = frame.igniteSpark, igniteSpark.alpha > 0.01 {
			drawSprite(
				atlas.spark, center: igniteSpark.position,
				size: CGSize(width: igniteSpark.size, height: igniteSpark.size),
				rotation: 0, alpha: igniteSpark.alpha, in: context, canvasRect: canvasRect)
		}

		// Drifting embers.
		for ember in frame.embers where ember.alpha > 0.01 {
			drawSprite(
				atlas.emberImage(warmth: ember.warmth), center: ember.position,
				size: CGSize(width: ember.size, height: ember.size), rotation: 0, alpha: ember.alpha,
				in: context, canvasRect: canvasRect)
		}

		// 12 pixel flames.
		for flame in frame.flames where flame.alpha > 0.01 {
			let image =
				flame.greyAmount > 0.5 ? atlas.greyFrame : atlas.fireFrames[flame.frameIndex % atlas.fireFrames.count]
			let scaled = CGSize(width: flame.size.width * flame.scale, height: flame.size.height * flame.scale)
			drawSprite(
				image, center: flame.position, size: scaled, rotation: flame.rotation, alpha: flame.alpha,
				in: context, canvasRect: canvasRect)
		}

		// Cancel smoke puffs.
		for puff in frame.smoke where puff.alpha > 0.01 {
			drawSprite(
				atlas.smoke, center: puff.position, size: CGSize(width: puff.size, height: puff.size),
				rotation: 0, alpha: puff.alpha, in: context, canvasRect: canvasRect)
		}

		// Release spark and pixel trail flying to the notch.
		if let spark = frame.spark, spark.alpha > 0.01 {
			for (idx, pt) in spark.trail.enumerated() {
				let factor = CGFloat(spark.trail.count - idx) / CGFloat(spark.trail.count + 1)
				let trailSize = max(3, spark.size * 0.45 * factor)
				drawSprite(
					atlas.emberImage(warmth: factor), center: pt,
					size: CGSize(width: trailSize, height: trailSize), rotation: 0,
					alpha: spark.alpha * 0.65 * factor, in: context, canvasRect: canvasRect)
			}
			drawSprite(
				atlas.spark, center: spark.position, size: CGSize(width: spark.size, height: spark.size),
				rotation: 0, alpha: spark.alpha, in: context, canvasRect: canvasRect)
		}

		context.restoreGState()
		drawCaption(for: frame, in: context, canvasRect: canvasRect, appearance: appearance)
	}

	private static func drawSprite(
		_ image: CGImage, center: CGPoint, size: CGSize, rotation: CGFloat, alpha: CGFloat,
		in context: CGContext, canvasRect: CGRect
	) {
		let localX = center.x - canvasRect.minX
		let localY = canvasRect.maxY - center.y
		context.saveGState()
		context.setAlpha(alpha)
		context.translateBy(x: localX, y: localY)
		if rotation != 0 {
			// Top-left clockwise rotation maps to negative angle in bottom-left CG coordinates.
			context.rotate(by: -rotation)
		}
		context.draw(image, in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
		context.restoreGState()
	}

	private static func drawCaptionPill(
		_ caption: String, accent: CGColor, in rect: CGRect, appearance: NSAppearance.Name, context: CGContext
	) {
		Pixel.registerFonts()
		let cleaned = PixelText.drawable(caption.trimmingCharacters(in: .whitespacesAndNewlines))
		guard !cleaned.isEmpty else { return }
		let font = Pixel.nsFont(RingRenderer.captionFontSize)
		let paragraph = NSMutableParagraphStyle()
		paragraph.lineBreakMode = .byTruncatingTail
		paragraph.lineSpacing = 1
		let attributed = NSAttributedString(
			string: cleaned,
			attributes: [
				.font: font,
				.foregroundColor: NSColor(cgColor: FlamePalette.pillText) ?? .white,
				.paragraphStyle: paragraph,
			])

		context.saveGState()
		let radius = min(RingRenderer.captionMaxCornerRadius, min(rect.width, rect.height) / 2)

		let hairlineAlpha: CGFloat = appearance == .aqua ? 0.90 : 0.72
		let outerPath = roundedPath(rect.insetBy(dx: -0.6, dy: -0.6), radius: radius + 0.6)
		context.addPath(outerPath)
		context.setStrokeColor(FlamePalette.srgb(0x111110, alpha: hairlineAlpha))
		context.setLineWidth(1)
		context.strokePath()

		context.addPath(roundedPath(rect, radius: radius))
		context.setFillColor(FlamePalette.pillFill)
		context.fillPath()

		let borderPath = roundedPath(rect.insetBy(dx: 0.6, dy: 0.6), radius: max(0, radius - 0.6))
		context.addPath(borderPath)
		context.setStrokeColor(accent.copy(alpha: 0.92) ?? accent)
		context.setLineWidth(1.25)
		context.strokePath()

		var textMinX = rect.minX + RingRenderer.captionPaddingX
		let dot = CGRect(
			x: textMinX, y: floor(rect.midY - RingRenderer.captionDotSize / 2),
			width: RingRenderer.captionDotSize, height: RingRenderer.captionDotSize)
		context.setFillColor(accent)
		context.fill(dot)
		textMinX += RingRenderer.captionDotSize + RingRenderer.captionDotGap

		let textWidth = max(1, rect.maxX - RingRenderer.captionPaddingX - textMinX)
		let framesetter = CTFramesetterCreateWithAttributedString(attributed)
		let measured = CTFramesetterSuggestFrameSizeWithConstraints(
			framesetter, CFRange(location: 0, length: 0), nil, CGSize(width: textWidth, height: rect.height), nil)
		let drawHeight = min(rect.height - 2, ceil(measured.height))
		let textRect = CGRect(
			x: textMinX, y: rect.midY - drawHeight / 2 + 1, width: textWidth, height: drawHeight)
		let framePath = CGPath(rect: textRect, transform: nil)
		let ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), framePath, nil)
		context.textMatrix = .identity
		CTFrameDraw(ctFrame, context)
		context.restoreGState()
	}

	private static func roundedPath(_ rect: CGRect, radius: CGFloat) -> CGPath {
		let clamped = min(max(0, radius), min(rect.width, rect.height) / 2)
		return CGPath(roundedRect: rect, cornerWidth: clamped, cornerHeight: clamped, transform: nil)
	}

	private static func blendedColor(from a: CGColor, to b: CGColor, t: CGFloat, alpha: CGFloat) -> CGColor {
		let u = min(1, max(0, t))
		let ac = a.components ?? [1, 0.5, 0.15, 1]
		let bc = b.components ?? [1, 0.98, 0.88, 1]
		let r = ac[0] + (bc[0] - ac[0]) * u
		let g = (ac.count > 1 ? ac[1] : ac[0]) + ((bc.count > 1 ? bc[1] : bc[0]) - (ac.count > 1 ? ac[1] : ac[0])) * u
		let bl = (ac.count > 2 ? ac[2] : ac[0]) + ((bc.count > 2 ? bc[2] : bc[0]) - (ac.count > 2 ? ac[2] : ac[0])) * u
		return CGColor(srgbRed: r, green: g, blue: bl, alpha: alpha)
	}
}

/// Borderless, click-through, non-activating panel that may sit over the menu bar (so the release spark reaches the
/// notch) and is never captured in screenshots.
private final class FlameOverlayPanel: NSPanel {
	override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
	override var canBecomeKey: Bool { false }
	override var canBecomeMain: Bool { false }
}

/// Core Animation layer host for `ShowFlames`. Flame, ember, spark, and smoke sprites come directly from
/// `FlameSpriteAtlas` (`CGImage`s drawn once), so live frames only update layer positions, transforms, and contents.
private final class ShowFlamesContentView: NSView {
	private static let ringPadding: CGFloat = 5
	private static let captionPadding: CGFloat = 2

	private struct RingCacheKey: Equatable {
		let ringWidth: Int
		let ringHeight: Int
		let cornerRadius: Int
		let strokeAlphaBucket: Int
		let flashBucket: Int
		let grey: Bool
		let reduced: Bool
		let scale: CGFloat
	}

	private struct CaptionCacheKey: Equatable {
		let width: Int
		let height: Int
		let text: String
		let grey: Bool
		let reduced: Bool
		let appearance: NSAppearance.Name
		let scale: CGFloat
	}

	private let ringLayer = CALayer()
	private let captionLayer = CALayer()
	private let igniteSparkLayer = CALayer()
	private let sparkLayer = CALayer()
	private var sparkTrailLayers: [CALayer] = []
	private var flameLayers: [CALayer] = []
	private var emberLayers: [CALayer] = []
	private var smokeLayers: [CALayer] = []

	private var ringKey: RingCacheKey?
	private var captionKey: CaptionCacheKey?
	private var appliedSize: CGSize = .zero
	private var ringLayerFrame: CGRect = .zero
	private var captionLayerFrame: CGRect = .zero
	private var isRingHidden = true
	private var isCaptionHidden = true
	private var hasVisibleSprites = false

	override init(frame: NSRect) {
		super.init(frame: frame)
		wantsLayer = true
		layer?.backgroundColor = .clear

		ringLayer.contentsGravity = .resize
		ringLayer.isHidden = true
		captionLayer.contentsGravity = .resize
		captionLayer.isHidden = true
		igniteSparkLayer.magnificationFilter = .nearest
		sparkLayer.magnificationFilter = .nearest
		igniteSparkLayer.isHidden = true
		sparkLayer.isHidden = true

		layer?.addSublayer(ringLayer)
		layer?.addSublayer(igniteSparkLayer)

		for _ in 0..<8 {
			let ember = CALayer()
			ember.magnificationFilter = .nearest
			ember.isHidden = true
			emberLayers.append(ember)
			layer?.addSublayer(ember)
		}

		for _ in 0..<FlameTimeline.flameCount {
			let flame = CALayer()
			flame.magnificationFilter = .nearest
			flame.isHidden = true
			flameLayers.append(flame)
			layer?.addSublayer(flame)
		}

		for _ in 0..<FlameTimeline.smokeCount {
			let smoke = CALayer()
			smoke.magnificationFilter = .nearest
			smoke.isHidden = true
			smokeLayers.append(smoke)
			layer?.addSublayer(smoke)
		}

		for _ in 0..<3 {
			let trail = CALayer()
			trail.magnificationFilter = .nearest
			trail.isHidden = true
			sparkTrailLayers.append(trail)
			layer?.addSublayer(trail)
		}

		layer?.addSublayer(sparkLayer)
		layer?.addSublayer(captionLayer)
	}

	required init?(coder: NSCoder) { nil }

	func apply(_ flameFrame: FlameFrame, scale: CGFloat, appearance: NSAppearance.Name) {
		let canvas = flameFrame.panelFrame
		let size = canvas.size
		let hasSprites =
			!flameFrame.flames.isEmpty || !flameFrame.embers.isEmpty || flameFrame.igniteSpark != nil
			|| flameFrame.spark != nil || !flameFrame.smoke.isEmpty

		CATransaction.begin()
		CATransaction.setDisableActions(true)
		if appliedSize != size {
			appliedSize = size
			self.frame = NSRect(origin: .zero, size: size)
		}

		updateRingLayer(flameFrame, canvas: canvas, scale: scale)
		updateCaptionLayer(flameFrame, canvas: canvas, scale: scale, appearance: appearance)

		if hasSprites {
			hasVisibleSprites = true
			let atlas = FlameSpriteAtlas.shared(scale: scale)

			// Ignite spark
			if let spark = flameFrame.igniteSpark, spark.alpha > 0.01 {
				positionSpriteLayer(
					igniteSparkLayer, image: atlas.spark, center: spark.position,
					size: CGSize(width: spark.size, height: spark.size), rotation: 0, alpha: spark.alpha,
					canvas: canvas, scale: scale)
			} else if !igniteSparkLayer.isHidden {
				igniteSparkLayer.isHidden = true
			}

			// Embers
			for (index, layer) in emberLayers.enumerated() {
				if index < flameFrame.embers.count, flameFrame.embers[index].alpha > 0.01 {
					let ember = flameFrame.embers[index]
					positionSpriteLayer(
						layer, image: atlas.emberImage(warmth: ember.warmth), center: ember.position,
						size: CGSize(width: ember.size, height: ember.size), rotation: 0, alpha: ember.alpha,
						canvas: canvas, scale: scale)
				} else if !layer.isHidden {
					layer.isHidden = true
				}
			}

			// 12 flames
			for (index, layer) in flameLayers.enumerated() {
				if index < flameFrame.flames.count, flameFrame.flames[index].alpha > 0.01 {
					let sprite = flameFrame.flames[index]
					let img =
						sprite.greyAmount > 0.5
						? atlas.greyFrame
						: atlas.fireFrames[sprite.frameIndex % atlas.fireFrames.count]
					let spriteSize = CGSize(
						width: sprite.size.width * sprite.scale, height: sprite.size.height * sprite.scale)
					positionSpriteLayer(
						layer, image: img, center: sprite.position, size: spriteSize, rotation: sprite.rotation,
						alpha: sprite.alpha, canvas: canvas, scale: scale)
				} else if !layer.isHidden {
					layer.isHidden = true
				}
			}

			// Cancel smoke
			for (index, layer) in smokeLayers.enumerated() {
				if index < flameFrame.smoke.count, flameFrame.smoke[index].alpha > 0.01 {
					let puff = flameFrame.smoke[index]
					positionSpriteLayer(
						layer, image: atlas.smoke, center: puff.position,
						size: CGSize(width: puff.size, height: puff.size), rotation: 0, alpha: puff.alpha,
						canvas: canvas, scale: scale)
				} else if !layer.isHidden {
					layer.isHidden = true
				}
			}

			// Release spark & trail
			if let spark = flameFrame.spark, spark.alpha > 0.01 {
				positionSpriteLayer(
					sparkLayer, image: atlas.spark, center: spark.position,
					size: CGSize(width: spark.size, height: spark.size), rotation: 0, alpha: spark.alpha,
					canvas: canvas, scale: scale)
				for (idx, trailLayer) in sparkTrailLayers.enumerated() {
					if idx < spark.trail.count {
						let factor = CGFloat(spark.trail.count - idx) / CGFloat(spark.trail.count + 1)
						let trailSize = max(3, spark.size * 0.45 * factor)
						positionSpriteLayer(
							trailLayer, image: atlas.emberImage(warmth: factor), center: spark.trail[idx],
							size: CGSize(width: trailSize, height: trailSize), rotation: 0,
							alpha: spark.alpha * 0.65 * factor, canvas: canvas, scale: scale)
					} else if !trailLayer.isHidden {
						trailLayer.isHidden = true
					}
				}
			} else {
				if !sparkLayer.isHidden { sparkLayer.isHidden = true }
				for trailLayer in sparkTrailLayers where !trailLayer.isHidden { trailLayer.isHidden = true }
			}
		} else if hasVisibleSprites {
			hideAllSprites()
		}

		CATransaction.commit()
	}

	func clear() {
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		ringLayer.contents = nil
		captionLayer.contents = nil
		ringLayer.isHidden = true
		captionLayer.isHidden = true
		ringKey = nil
		captionKey = nil
		appliedSize = .zero
		ringLayerFrame = .zero
		captionLayerFrame = .zero
		isRingHidden = true
		isCaptionHidden = true
		if hasVisibleSprites { hideAllSprites() }
		CATransaction.commit()
	}

	private func hideAllSprites() {
		hasVisibleSprites = false
		if !igniteSparkLayer.isHidden { igniteSparkLayer.isHidden = true }
		if !sparkLayer.isHidden { sparkLayer.isHidden = true }
		for layer in flameLayers where !layer.isHidden { layer.isHidden = true }
		for layer in emberLayers where !layer.isHidden { layer.isHidden = true }
		for layer in smokeLayers where !layer.isHidden { layer.isHidden = true }
		for layer in sparkTrailLayers where !layer.isHidden { layer.isHidden = true }
	}

	private func positionSpriteLayer(
		_ layer: CALayer, image: CGImage, center: CGPoint, size: CGSize, rotation: CGFloat, alpha: CGFloat,
		canvas: CGRect, scale: CGFloat
	) {
		if layer.isHidden { layer.isHidden = false }
		layer.contents = image
		layer.contentsScale = scale
		layer.transform = CATransform3DIdentity
		layer.bounds = CGRect(origin: .zero, size: size)
		layer.position = CGPoint(x: center.x - canvas.minX, y: canvas.maxY - center.y)
		if rotation != 0 {
			layer.transform = CATransform3DMakeRotation(-rotation, 0, 0, 1)
		}
		layer.opacity = Float(alpha)
	}

	private func updateRingLayer(_ frame: FlameFrame, canvas: CGRect, scale: CGFloat) {
		guard frame.ringStrokeAlpha > 0.001 || frame.flashAlpha > 0.001 else {
			if !isRingHidden {
				isRingHidden = true
				ringLayer.isHidden = true
			}
			return
		}
		if isRingHidden {
			isRingHidden = false
			ringLayer.isHidden = false
		}
		let tightCanvas = frame.ringRect.insetBy(dx: -Self.ringPadding, dy: -Self.ringPadding)
		let key = RingCacheKey(
			ringWidth: Int((frame.ringRect.width * 2).rounded()),
			ringHeight: Int((frame.ringRect.height * 2).rounded()),
			cornerRadius: Int((frame.cornerRadius * 2).rounded()),
			strokeAlphaBucket: Int((frame.ringStrokeAlpha * 24).rounded()),
			flashBucket: Int((frame.flashAlpha * 24).rounded()),
			grey: frame.greyAmount > 0.5, reduced: frame.isReducedMotion, scale: scale)
		let targetFrame = RingRenderer.localBottomLeft(tightCanvas, in: canvas)
		if ringLayerFrame != targetFrame {
			ringLayerFrame = targetFrame
			ringLayer.frame = targetFrame
		}
		if key != ringKey {
			ringKey = key
			ringLayer.contentsScale = scale
			ringLayer.contents = RingRenderer.renderImage(size: tightCanvas.size, scale: scale) { context in
				FlameRenderer.drawRing(for: frame, in: context, canvasRect: tightCanvas)
			}
		}
	}

	private func updateCaptionLayer(
		_ frame: FlameFrame, canvas: CGRect, scale: CGFloat, appearance: NSAppearance.Name
	) {
		guard let text = frame.caption, let rect = frame.captionRect, !text.isEmpty else {
			if !isCaptionHidden {
				isCaptionHidden = true
				captionLayer.isHidden = true
			}
			return
		}
		if isCaptionHidden {
			isCaptionHidden = false
			captionLayer.isHidden = false
		}
		let tightCanvas = rect.insetBy(dx: -Self.captionPadding, dy: -Self.captionPadding)
		let key = CaptionCacheKey(
			width: Int((rect.width * 2).rounded()), height: Int((rect.height * 2).rounded()), text: text,
			grey: frame.greyAmount > 0.5, reduced: frame.isReducedMotion, appearance: appearance, scale: scale)
		let targetFrame = RingRenderer.localBottomLeft(tightCanvas, in: canvas)
		if captionLayerFrame != targetFrame {
			captionLayerFrame = targetFrame
			captionLayer.frame = targetFrame
		}
		if key != captionKey {
			captionKey = key
			captionLayer.contentsScale = scale
			captionLayer.contents = RingRenderer.renderImage(size: tightCanvas.size, scale: scale) { context in
				FlameRenderer.drawCaption(for: frame, in: context, canvasRect: tightCanvas, appearance: appearance)
			}
		}
	}
}

/// Live overlay panel for "Show Zen" (hold ⌥⌘ and point). Conforms to `ShowOverlay`
/// (`src/swift/guide/show-contract.swift`).
@MainActor final class ShowFlames: ShowOverlay {
	/// Injectable display lookup (defaults to the Mac's live screens).
	var displays: () -> [FlightDisplay] = { FlightDisplay.current() }
	/// Injectable Reduce Motion check (defaults to macOS's accessibility setting).
	var isReducedMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
	/// Injectable Settings → Keyboard → "Flames" toggle (plain ring when false).
	var isFlamesEnabled: () -> Bool = { true }
	/// Injectable clock for deterministic tests.
	var now: () -> TimeInterval = { CACurrentMediaTime() }
	/// Optional audio cue handler (integrator wires silent mode / call / dictation-sound checks).
	var playSound: ((FlameSound) -> Void)? = { sound in
		switch sound {
		case .ignite: Chime.dictateStart.play()
		case .release: Chime.dictateDone.play()
		}
	}
	/// When false, `playSound` is skipped (defaults to false until the integrator wires sound settings).
	var isSoundAllowed: () -> Bool = { false }
	/// When false, no AppKit `NSPanel` or `CADisplayLink` is created (useful in pure unit tests).
	var createsWindow = true

	private var timeline: FlameTimeline?
	private var lastFrame: FlameFrame?
	private var panel: NSPanel?
	private let contentView = ShowFlamesContentView(frame: .zero)
	private var displayLink: CADisplayLink?
	private var wantsDisplayLink = false
	private var isDisplayLinkSteady = false
	private var workspaceObservers: [NSObjectProtocol] = []
	private var isSuppressedForScreenshot = false
	private var lastRenderedTick: Int?
	private var lastAnnouncedThing: ShownThing?
	/// Count of rendered frames (for tests checking that unchanged pointer samples do no redundant work).
	private(set) var renderCount = 0

	init() {}

	deinit {
		let center = NSWorkspace.shared.notificationCenter
		for token in workspaceObservers { center.removeObserver(token) }
	}

	/// True while a display link is active (or scheduled in headless tests). Guaranteed false once idle, still in
	/// plain-ring mode, or after `end`'s animation finishes.
	var isAnimating: Bool { createsWindow ? displayLink != nil : wantsDisplayLink }

	/// The overlay panel's current global top-left frame, or nil when nothing is shown.
	var shownFrame: CGRect? {
		guard let frame = lastFrame, !frame.isComplete else { return nil }
		return frame.panelFrame
	}

	/// Current sampled timeline frame (for harnesses and tests).
	var currentFrame: FlameFrame? { lastFrame }

	// MARK: - ShowOverlay

	func ignite(at pointer: CGPoint) {
		let t = now()
		let reduced = isReducedMotion()
		let flamesOn = isFlamesEnabled()
		let screens = displays()

		lastAnnouncedThing = nil
		lastRenderedTick = nil
		timeline = FlameTimeline(
			origin: pointer, at: t, displays: screens, reduceMotion: reduced, flamesEnabled: flamesOn)
		if createsWindow {
			startWorkspaceObservers()
			isSuppressedForScreenshot = Self.isScreenshotUIActive()
		}
		renderNow(at: t)
		if let timeline, timeline.needsAnimation(at: t) {
			startDisplayLink(steady: timeline.isSteadyFlicker(at: t))
		} else {
			stopDisplayLink()
		}
		if isSoundAllowed() { playSound?(.ignite) }
		if reduced {
			Log.info(message: "show: started (reduced motion)")
		}
	}

	func follow(pointer: CGPoint) {
		guard var active = timeline, !active.isEnded else { return }
		let t = now()
		let shouldRender = active.needsRenderForPointerMove(from: active.pointer, to: pointer, at: t)
		active.follow(pointer: pointer, at: t)
		timeline = active
		if shouldRender {
			renderNow(at: t)
		}
		if !active.needsAnimation(at: t) {
			stopDisplayLink()
		}
	}

	func point(at thing: ShownThing) {
		guard var active = timeline, !active.isEnded else { return }
		let t = now()
		let captionSize: CGSize
		switch thing {
		case .control(_, _, let label):
			captionSize = label.isEmpty ? .zero : RingRenderer.measureCaption(label)
		case .area:
			captionSize = .zero
		case .off(let reason):
			captionSize = reason.isEmpty ? .zero : RingRenderer.measureCaption(reason)
		}
		active.point(at: thing, at: t, captionSize: captionSize)
		timeline = active
		announceIfNeeded(thing)
		renderNow(at: t)
		if active.needsAnimation(at: t) {
			startDisplayLink(steady: active.isSteadyFlicker(at: t))
		} else {
			stopDisplayLink()
		}
	}

	func end(_ ending: ShowEnding) {
		guard var active = timeline, !active.isEnded else { return }
		let t = now()
		active.end(ending, at: t)
		timeline = active
		if ending == .sent, isSoundAllowed() { playSound?(.release) }
		renderNow(at: t)
		if active.needsAnimation(at: t) {
			startDisplayLink(steady: false)
		} else {
			teardown()
		}
	}

	/// Advances the overlay to time `t` (used by the display link and by tests).
	func step(at t: TimeInterval? = nil) {
		let current = t ?? now()
		guard let active = timeline else {
			teardown()
			return
		}
		// While steady in `.held`/`.snapped`, cap both the display link rate and layer updates to 10 fps.
		let steady = active.isSteadyFlicker(at: current)
		syncDisplayLinkRate(steady: steady)
		if steady {
			let tick = FlameTimeline.flickerTick(elapsed: current - active.startTime)
			if tick == lastRenderedTick { return }
		}
		renderNow(at: current)
		if let latest = lastFrame, latest.isComplete {
			teardown()
		} else if !active.needsAnimation(at: current) {
			stopDisplayLink()
		}
	}

	// MARK: - Rendering & panel management

	private func renderNow(at t: TimeInterval) {
		guard let active = timeline else { return }
		let frame = active.frame(at: t)
		lastFrame = frame
		lastRenderedTick = FlameTimeline.flickerTick(elapsed: t - active.startTime)
		renderCount += 1

		if frame.isComplete {
			teardown()
			return
		}
		guard createsWindow else { return }

		let (primaryHeight, scale) = screenMetrics(for: frame.panelFrame)
		let appKitFrame = RingLayout.toAppKit(frame.panelFrame, primaryScreenHeight: primaryHeight)
		let activePanel = ensurePanel(initialFrame: appKitFrame)

		if isSuppressedForScreenshot {
			if activePanel.isVisible { activePanel.orderOut(nil) }
			return
		}

		let appearance: NSAppearance.Name =
			frame.caption != nil
			? (activePanel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) ?? .darkAqua)
			: .darkAqua
		contentView.apply(frame, scale: scale, appearance: appearance)

		if activePanel.frame != appKitFrame {
			if activePanel.frame.size == appKitFrame.size {
				activePanel.setFrameOrigin(appKitFrame.origin)
			} else {
				activePanel.setFrame(appKitFrame, display: false)
			}
		}
		if !activePanel.isVisible {
			activePanel.alphaValue = 1
			activePanel.orderFrontRegardless()
			keepPanelOnActiveSpace()
		}
	}

	private func teardown() {
		stopDisplayLink()
		stopWorkspaceObservers()
		timeline = nil
		lastFrame = nil
		lastRenderedTick = nil
		lastAnnouncedThing = nil
		isSuppressedForScreenshot = false
		contentView.clear()
		if let existing = panel {
			existing.orderOut(nil)
			existing.contentView = nil
			existing.close()
			panel = nil
		}
	}

	private func ensurePanel(initialFrame: NSRect) -> NSPanel {
		if let existing = panel { return existing }
		let created = Self.makePanel(frame: initialFrame, style: [.borderless, .nonactivatingPanel])
		created.isOpaque = false
		created.backgroundColor = .clear
		created.hasShadow = false
		created.ignoresMouseEvents = true
		created.hidesOnDeactivate = false
		created.isReleasedWhenClosed = false
		created.sharingType = .none
		created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
		created.level = NSWindow.Level(rawValue: NSWindow.Level.notch.rawValue - 1)
		created.contentView = contentView
		created.setAccessibilityLabel("Show Zen flames")
		panel = created
		return created
	}

	private func keepPanelOnActiveSpace() {
		guard var active = panel else { return }
		OverlayPanel.keepOnActiveSpace(&active, name: "show flames", make: Self.makePanel)
		panel = active
	}

	private static func makePanel(frame: NSRect, style: NSWindow.StyleMask) -> NSPanel {
		FlameOverlayPanel(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
	}

	private func screenMetrics(for topLeftFrame: CGRect) -> (primaryHeight: CGFloat, scale: CGFloat) {
		let screens = NSScreen.screens
		guard let primaryHeight = screens.first?.frame.height else { return (0, 2) }
		let center = CGPoint(x: topLeftFrame.midX, y: topLeftFrame.midY)
		let match = screens.first {
			RingLayout.fromAppKit($0.frame, primaryScreenHeight: primaryHeight).contains(center)
		}
		return (primaryHeight, (match ?? NSScreen.main ?? screens.first)?.backingScaleFactor ?? 2)
	}

	// MARK: - Display link (only while animating)

	private final class LinkTarget: NSObject {
		weak var owner: ShowFlames?

		@MainActor @objc func step(_ link: CADisplayLink) {
			guard let owner else {
				link.invalidate()
				return
			}
			owner.step()
		}
	}

	private func startDisplayLink(steady: Bool) {
		wantsDisplayLink = true
		guard createsWindow else { return }
		if displayLink != nil {
			syncDisplayLinkRate(steady: steady)
			return
		}
		guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
		let target = LinkTarget()
		target.owner = self
		let link = screen.displayLink(target: target, selector: #selector(LinkTarget.step(_:)))
		isDisplayLinkSteady = steady
		link.preferredFrameRateRange = Self.frameRateRange(steady: steady)
		link.add(to: .main, forMode: .common)
		displayLink = link
	}

	private func syncDisplayLinkRate(steady: Bool) {
		guard let link = displayLink, steady != isDisplayLinkSteady else { return }
		isDisplayLinkSteady = steady
		link.preferredFrameRateRange = Self.frameRateRange(steady: steady)
	}

	private static func frameRateRange(steady: Bool) -> CAFrameRateRange {
		steady
			? CAFrameRateRange(minimum: 10, maximum: 10, preferred: 10)
			: CAFrameRateRange(minimum: 10, maximum: 60, preferred: 60)
	}

	private func stopDisplayLink() {
		wantsDisplayLink = false
		isDisplayLinkSteady = false
		guard let link = displayLink else { return }
		link.invalidate()
		displayLink = nil
	}

	// MARK: - VoiceOver

	private func announceIfNeeded(_ thing: ShownThing) {
		guard thing != lastAnnouncedThing else { return }
		lastAnnouncedThing = thing
		let message: String
		switch thing {
		case .control(_, let kind, let label):
			let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
			let cleanKind = kind.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !cleanLabel.isEmpty else { return }
			if !cleanKind.isEmpty && !cleanLabel.lowercased().contains(cleanKind.lowercased()) {
				message = "Showing Zen: \(cleanLabel) \(cleanKind)"
			} else {
				message = "Showing Zen: \(cleanLabel)"
			}
		case .off(let reason):
			let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !trimmed.isEmpty else { return }
			message = trimmed
		case .area:
			return
		}
		guard let app = NSApp else { return }
		NSAccessibility.post(
			element: app, notification: .announcementRequested,
			userInfo: [
				.announcement: message,
				.priority: NSAccessibilityPriorityLevel.high.rawValue,
			])
	}

	// MARK: - Screenshot UI observer (active only while flames are shown)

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
		guard timeline != nil, let activePanel = panel else { return }
		if let activated, Self.isScreenshotUI(activated) {
			isSuppressedForScreenshot = true
			activePanel.orderOut(nil)
			return
		}
		let screenshotEnded =
			(terminated.map(Self.isScreenshotUI) ?? false)
			|| (activated != nil && !Self.isScreenshotUIActive())
		if isSuppressedForScreenshot, screenshotEnded {
			isSuppressedForScreenshot = false
			activePanel.alphaValue = 1
			activePanel.orderFrontRegardless()
			keepPanelOnActiveSpace()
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

/// Off-screen renderer for "Show Zen" flames review boards (test 9.36) and dev-hook helper.
enum FlamePreview {
	/// Backdrop for a flame preview frame.
	enum Background: Sendable {
		case white
		case black
		case lightWallpaper
		case darkWallpaper
		case photo
	}

	/// Renders any frame of `timeline` at time `t` into a `CGImage` without creating a window.
	static func renderFrame(
		timeline: FlameTimeline,
		at t: TimeInterval,
		appearance: NSAppearance.Name = .darkAqua,
		background: Background = .darkWallpaper,
		canvasSize: CGSize = CGSize(width: 460, height: 220),
		scale: CGFloat = 2,
		sampleControl: (frame: CGRect, shape: RingShape)? = nil,
		showsPointer: Bool = true
	) -> CGImage? {
		let frame = timeline.frame(at: t)
		let canvasRect = CGRect(origin: .zero, size: canvasSize)
		return RingRenderer.renderImage(size: canvasSize, scale: scale) { context in
			drawBackground(background, size: canvasSize, context: context)
			if frame.phase == .sparking, let notch = timeline.displays.first?.notch {
				drawNotchBar(notch, canvasRect: canvasRect, context: context)
			}
			if let control = sampleControl {
				drawSampleControl(
					control.frame, shape: control.shape, appearance: appearance, canvasRect: canvasRect,
					context: context)
			}
			FlameRenderer.drawFrame(frame, in: context, canvasRect: canvasRect, scale: scale, appearance: appearance)
			if showsPointer {
				drawPointerCursor(at: frame.pointer, canvasRect: canvasRect, context: context)
			}
		}
	}

	/// Convenience overload matching `FlamePreview.renderFrame(t:)` from §9b.
	static func renderFrame(
		t: TimeInterval,
		origin: CGPoint = CGPoint(x: 160, y: 110),
		thing: ShownThing = .area,
		pointAt: TimeInterval = 0.4,
		ending: ShowEnding? = nil,
		endAt: TimeInterval = 0.8,
		reduceMotion: Bool = false,
		appearance: NSAppearance.Name = .darkAqua,
		background: Background = .darkWallpaper,
		canvasSize: CGSize = CGSize(width: 460, height: 220),
		scale: CGFloat = 2
	) -> CGImage? {
		let display = FlightDisplay(
			frame: CGRect(origin: .zero, size: canvasSize),
			visibleFrame: CGRect(origin: .zero, size: canvasSize),
			notch: CGRect(x: canvasSize.width / 2 - 50, y: 0, width: 100, height: 22),
			hasNotch: true, isMain: true)
		var timeline = FlameTimeline(
			origin: origin, at: 0, displays: [display], reduceMotion: reduceMotion)
		var sampleControl: (frame: CGRect, shape: RingShape)?
		if t >= pointAt {
			switch thing {
			case .control(let rect, let kind, let label):
				let capSize = label.isEmpty ? .zero : RingRenderer.measureCaption(label)
				timeline.point(at: thing, at: pointAt, captionSize: capSize)
				sampleControl = (rect, RingShape.forKind(kind))
			case .off(let reason):
				let capSize = reason.isEmpty ? .zero : RingRenderer.measureCaption(reason)
				timeline.point(at: thing, at: pointAt, captionSize: capSize)
			case .area:
				break
			}
		}
		if let ending, t >= endAt {
			timeline.end(ending, at: endAt)
		}
		return renderFrame(
			timeline: timeline, at: t, appearance: appearance, background: background, canvasSize: canvasSize,
			scale: scale, sampleControl: sampleControl)
	}

	/// Writes `image` to `url` as a PNG file.
	@discardableResult
	static func writePNG(_ image: CGImage, to url: URL) -> Bool {
		RingPreview.writePNG(image, to: url)
	}

	/// Generates the full review board gallery (ignite, held/following, snapped pill/rounded/row, area, off, sent close,
	/// sent spark, cancelled, reduced motion) in light and dark backdrops (plus white, black, photo) to `directory`.
	@discardableResult
	static func renderGallery(to directory: URL) -> [URL] {
		var written: [URL] = []
		let canvas = CGSize(width: 460, height: 220)
		let display = FlightDisplay(
			frame: CGRect(origin: .zero, size: canvas),
			visibleFrame: CGRect(origin: .zero, size: canvas),
			notch: CGRect(x: canvas.width / 2 - 50, y: 0, width: 100, height: 20),
			hasNotch: true, isMain: true)

		let themes: [(suffix: String, appearance: NSAppearance.Name, bg: Background)] = [
			("light", .aqua, .lightWallpaper),
			("dark", .darkAqua, .darkWallpaper),
		]

		func save(_ name: String, _ image: CGImage?) {
			guard let image else { return }
			let url = directory.appendingPathComponent("\(name).png")
			if writePNG(image, to: url) { written.append(url) }
		}

		for theme in themes {
			// 1. Ignite at 160 ms
			do {
				let tl = FlameTimeline(origin: CGPoint(x: 160, y: 112), at: 0, displays: [display])
				save(
					"01-ignite-160ms-\(theme.suffix)",
					renderFrame(
						timeline: tl, at: 0.160, appearance: theme.appearance, background: theme.bg, canvasSize: canvas)
				)
			}
			// 2. Following / held (area circle)
			do {
				var tl = FlameTimeline(origin: CGPoint(x: 120, y: 112), at: 0, displays: [display])
				tl.follow(pointer: CGPoint(x: 210, y: 112), at: 0.55)
				save(
					"02-following-\(theme.suffix)",
					renderFrame(
						timeline: tl, at: 0.55, appearance: theme.appearance, background: theme.bg, canvasSize: canvas))
			}
			// 3. Snapped — pill (switch)
			do {
				let control = CGRect(x: 96, y: 99, width: 42, height: 24)
				let cap = RingRenderer.measureCaption("FileVault")
				var tl = FlameTimeline(origin: CGPoint(x: control.midX, y: control.midY), at: 0, displays: [display])
				tl.point(at: .control(frame: control, kind: "switch", label: "FileVault"), at: 0.4, captionSize: cap)
				save(
					"03-snapped-pill-\(theme.suffix)",
					renderFrame(
						timeline: tl, at: 0.60, appearance: theme.appearance, background: theme.bg, canvasSize: canvas,
						sampleControl: (control, .pill)))
			}
			// 4. Snapped — rounded (button)
			do {
				let control = CGRect(x: 78, y: 94, width: 118, height: 34)
				let cap = RingRenderer.measureCaption("Export...")
				var tl = FlameTimeline(origin: CGPoint(x: control.midX, y: control.midY), at: 0, displays: [display])
				tl.point(at: .control(frame: control, kind: "button", label: "Export..."), at: 0.4, captionSize: cap)
				save(
					"04-snapped-rounded-\(theme.suffix)",
					renderFrame(
						timeline: tl, at: 0.60, appearance: theme.appearance, background: theme.bg, canvasSize: canvas,
						sampleControl: (control, .rounded(radius: 6))))
			}
			// 5. Snapped — row
			do {
				let control = CGRect(x: 34, y: 96, width: 204, height: 28)
				let cap = RingRenderer.measureCaption("Privacy & Security")
				var tl = FlameTimeline(origin: CGPoint(x: control.midX, y: control.midY), at: 0, displays: [display])
				tl.point(
					at: .control(frame: control, kind: "row", label: "Privacy & Security"), at: 0.4, captionSize: cap)
				save(
					"05-snapped-row-\(theme.suffix)",
					renderFrame(
						timeline: tl, at: 0.60, appearance: theme.appearance, background: theme.bg, canvasSize: canvas,
						sampleControl: (control, .row)))
			}
			// 6. Area (photo / canvas circle after unsnap)
			do {
				let tl = FlameTimeline(origin: CGPoint(x: 230, y: 112), at: 0, displays: [display])
				save(
					"06-area-\(theme.suffix)",
					renderFrame(
						timeline: tl, at: 0.72, appearance: theme.appearance, background: theme.bg, canvasSize: canvas))
			}
			// 7. Off (grey & still with reason caption)
			do {
				let reason = "Zen doesn't look at passwords"
				let cap = RingRenderer.measureCaption(reason)
				var tl = FlameTimeline(origin: CGPoint(x: 92, y: 112), at: 0, displays: [display])
				tl.point(at: .off(reason: reason), at: 0.4, captionSize: cap)
				save(
					"07-off-grey-\(theme.suffix)",
					renderFrame(
						timeline: tl, at: 0.56, appearance: theme.appearance, background: theme.bg, canvasSize: canvas))
			}
			// 8. Release close at 110 ms (flames leaning inward + ring closing)
			do {
				var tl = FlameTimeline(origin: CGPoint(x: 230, y: 132), at: 0, displays: [display])
				tl.end(.sent, at: 0.60)
				save(
					"08-sent-close-110ms-\(theme.suffix)",
					renderFrame(
						timeline: tl, at: 0.71, appearance: theme.appearance, background: theme.bg, canvasSize: canvas))
			}
			// 9. Release spark mid-flight to notch (at 380 ms into release = 160 ms into spark)
			do {
				var tl = FlameTimeline(origin: CGPoint(x: 230, y: 156), at: 0, displays: [display])
				tl.end(.sent, at: 0.60)
				save(
					"09-sent-spark-\(theme.suffix)",
					renderFrame(
						timeline: tl, at: 0.98, appearance: theme.appearance, background: theme.bg, canvasSize: canvas))
			}
			// 10. Cancel at 90 ms (6 grey smoke pixels fading)
			do {
				var tl = FlameTimeline(origin: CGPoint(x: 230, y: 112), at: 0, displays: [display])
				tl.end(.cancelled, at: 0.60)
				save(
					"10-cancelled-90ms-\(theme.suffix)",
					renderFrame(
						timeline: tl, at: 0.69, appearance: theme.appearance, background: theme.bg, canvasSize: canvas))
			}
			// 11. Reduce Motion (plain ring + caption)
			do {
				let control = CGRect(x: 78, y: 94, width: 118, height: 34)
				let cap = RingRenderer.measureCaption("Export...")
				var tl = FlameTimeline(
					origin: CGPoint(x: control.midX, y: control.midY), at: 0, displays: [display], reduceMotion: true)
				tl.point(at: .control(frame: control, kind: "button", label: "Export..."), at: 0.2, captionSize: cap)
				save(
					"11-reduced-motion-\(theme.suffix)",
					renderFrame(
						timeline: tl, at: 0.40, appearance: theme.appearance, background: theme.bg, canvasSize: canvas,
						sampleControl: (control, .rounded(radius: 6))))
			}
		}

		// Additional stress-test backdrops from test 9.36 (white page, black page, busy photo).
		for (name, appearance, bg) in [
			("12-backdrop-white", NSAppearance.Name.aqua, Background.white),
			("13-backdrop-black", NSAppearance.Name.darkAqua, Background.black),
			("14-backdrop-photo", NSAppearance.Name.darkAqua, Background.photo),
		] {
			let control = CGRect(x: 84, y: 94, width: 118, height: 34)
			let cap = RingRenderer.measureCaption("Export...")
			var tl = FlameTimeline(origin: CGPoint(x: control.midX, y: control.midY), at: 0, displays: [display])
			tl.point(at: .control(frame: control, kind: "button", label: "Export..."), at: 0.4, captionSize: cap)
			save(
				name,
				renderFrame(
					timeline: tl, at: 0.60, appearance: appearance, background: bg, canvasSize: canvas,
					sampleControl: (control, .rounded(radius: 6))))
		}

		return written
	}

	// MARK: - Dev hook helper

	#if ZEN_DEV_HOOKS
		@MainActor private static var devFlames: ShowFlames?

		/// Drives a live `ShowFlames` instance for the `flames x y [snap x y w h] [release|cancel]` dev hook.
		@MainActor static func driveForDevHook(
			pointer: CGPoint, snap: CGRect? = nil, kind: String = "button", label: String = "Target",
			ending: ShowEnding? = nil
		) {
			let flames =
				devFlames
				?? {
					let ring = ShowFlames()
					ring.isFlamesEnabled = { false }  // as the app shows it: a plain ring
					return ring
				}()
			devFlames = flames
			flames.ignite(at: pointer)
			if let snap {
				flames.point(at: .control(frame: snap, kind: kind, label: label))
			}
			if let ending {
				flames.end(ending)
			}
		}

		@MainActor static var devShownFrame: CGRect? { devFlames?.shownFrame }
	#endif

	// MARK: - Backdrop & sample UI drawing

	private static func drawBackground(_ background: Background, size: CGSize, context: CGContext) {
		let bounds = CGRect(origin: .zero, size: size)
		switch background {
		case .white:
			context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
			context.fill(bounds)
		case .black:
			context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
			context.fill(bounds)
		case .lightWallpaper:
			drawGradient(
				colors: [
					CGColor(srgbRed: 0.92, green: 0.94, blue: 0.97, alpha: 1),
					CGColor(srgbRed: 0.84, green: 0.88, blue: 0.93, alpha: 1),
				], in: bounds, context: context)
		case .darkWallpaper:
			drawGradient(
				colors: [
					CGColor(srgbRed: 0.09, green: 0.11, blue: 0.15, alpha: 1),
					CGColor(srgbRed: 0.15, green: 0.14, blue: 0.21, alpha: 1),
				], in: bounds, context: context)
		case .photo:
			drawGradient(
				colors: [
					CGColor(srgbRed: 0.10, green: 0.22, blue: 0.36, alpha: 1),
					CGColor(srgbRed: 0.95, green: 0.66, blue: 0.36, alpha: 1),
					CGColor(srgbRed: 0.14, green: 0.36, blue: 0.22, alpha: 1),
				], in: bounds, context: context)
		}
	}

	private static func drawGradient(colors: [CGColor], in bounds: CGRect, context: CGContext) {
		let space = CGColorSpace(name: CGColorSpace.sRGB)!
		if let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) {
			context.drawLinearGradient(
				gradient, start: CGPoint(x: 0, y: bounds.maxY), end: CGPoint(x: bounds.maxX, y: 0), options: [])
		}
	}

	private static func drawSampleControl(
		_ frame: CGRect, shape: RingShape, appearance: NSAppearance.Name, canvasRect: CGRect, context: CGContext
	) {
		let local = RingRenderer.localBottomLeft(frame, in: canvasRect)
		let isDark = appearance == .darkAqua
		context.saveGState()
		switch shape {
		case .pill:
			let r = min(local.width, local.height) / 2
			let track = CGPath(roundedRect: local, cornerWidth: r, cornerHeight: r, transform: nil)
			context.addPath(track)
			context.setFillColor(
				isDark
					? CGColor(srgbRed: 0.24, green: 0.24, blue: 0.26, alpha: 1)
					: CGColor(srgbRed: 0.80, green: 0.81, blue: 0.84, alpha: 1))
			context.fillPath()
			let knobD = max(4, local.height - 4)
			context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
			context.fillEllipse(in: CGRect(x: local.minX + 2, y: local.minY + 2, width: knobD, height: knobD))
		case .rounded(let radius):
			let r = min(radius, min(local.width, local.height) / 2)
			let path = CGPath(roundedRect: local, cornerWidth: r, cornerHeight: r, transform: nil)
			context.addPath(path)
			context.setFillColor(
				isDark
					? CGColor(srgbRed: 0.22, green: 0.22, blue: 0.25, alpha: 1)
					: CGColor(srgbRed: 0.96, green: 0.96, blue: 0.98, alpha: 1))
			context.fillPath()
			context.addPath(path)
			context.setStrokeColor(
				isDark
					? CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.16)
					: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.18))
			context.setLineWidth(1)
			context.strokePath()
		case .row:
			let path = CGPath(roundedRect: local, cornerWidth: 4, cornerHeight: 4, transform: nil)
			context.addPath(path)
			context.setFillColor(
				isDark
					? CGColor(srgbRed: 0.19, green: 0.20, blue: 0.23, alpha: 1)
					: CGColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1))
			context.fillPath()
		}
		context.restoreGState()
	}

	/// Small crisp macOS-style arrow cursor at `point` so preview boards show where the pointer sits.
	private static func drawPointerCursor(at point: CGPoint, canvasRect: CGRect, context: CGContext) {
		let tipX = point.x - canvasRect.minX
		let tipY = canvasRect.maxY - point.y
		let path = CGMutablePath()
		path.move(to: CGPoint(x: tipX, y: tipY))
		path.addLine(to: CGPoint(x: tipX, y: tipY - 14))
		path.addLine(to: CGPoint(x: tipX + 3.5, y: tipY - 10.5))
		path.addLine(to: CGPoint(x: tipX + 6.5, y: tipY - 16))
		path.addLine(to: CGPoint(x: tipX + 8.5, y: tipY - 15))
		path.addLine(to: CGPoint(x: tipX + 5.5, y: tipY - 9.5))
		path.addLine(to: CGPoint(x: tipX + 10, y: tipY - 9.5))
		path.closeSubpath()

		context.saveGState()
		context.addPath(path)
		context.setFillColor(CGColor(srgbRed: 0.06, green: 0.06, blue: 0.07, alpha: 1))
		context.fillPath()
		context.addPath(path)
		context.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.95))
		context.setLineWidth(1.2)
		context.strokePath()
		context.restoreGState()
	}

	private static func drawNotchBar(_ notch: CGRect, canvasRect: CGRect, context: CGContext) {
		let local = RingRenderer.localBottomLeft(notch, in: canvasRect)
		let path = CGPath(roundedRect: local.insetBy(dx: 0, dy: -4), cornerWidth: 8, cornerHeight: 8, transform: nil)
		context.saveGState()
		context.addPath(path)
		context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.94))
		context.fillPath()
		context.restoreGState()
	}
}
