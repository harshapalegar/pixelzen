import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Background painted behind a preview render of a ring and caption.
enum RingPreviewBackground: Sendable {
	case white
	case black
	case color(CGColor)
	/// Synthetic busy photo backdrop (bright sky, saturated midtones, warm glow, dark shadow) for contrast checks.
	case photo
	/// Existing screenshot or photo image.
	case image(CGImage)
}

/// Off-screen renderer for visual review boards and the live dev-hook entry point (`ring x y w h caption`).
enum RingPreview {
	/// Renders `spec`'s ring and caption into a `CGImage` without creating a window.
	static func render(
		spec: RingSpec, appearance: NSAppearance.Name = .darkAqua, background: RingPreviewBackground = .white,
		canvasSize: CGSize? = nil, scale: CGFloat = 2, showsSampleControl: Bool = false
	) -> CGImage? {
		let size = resolvedCanvasSize(for: spec.frame, background: background, explicit: canvasSize, scale: scale)
		let canvasRect = CGRect(origin: .zero, size: size)
		let captionSize = RingRenderer.measureCaption(spec.caption, step: spec.step)
		let layout = RingLayout.place(
			controlFrame: spec.frame, shape: spec.shape, captionSize: captionSize, in: canvasRect)
		return RingRenderer.renderImage(size: size, scale: scale) { context in
			drawBackground(background, size: size, context: context)
			if showsSampleControl {
				drawSampleControl(
					spec.frame, shape: spec.shape, appearance: appearance, canvasRect: canvasRect, context: context)
			}
			RingRenderer.drawHighlight(layout: layout, in: context, canvasRect: canvasRect)
			RingRenderer.drawCaption(
				spec.caption, step: spec.step, layout: layout, in: context, canvasRect: canvasRect,
				appearance: appearance)
		}
	}

	/// Renders an off-screen edge arrow and caption into a `CGImage` without creating a window.
	static func renderOffscreen(
		edge: RingEdge, windowFrame: CGRect, caption: String, appearance: NSAppearance.Name = .darkAqua,
		background: RingPreviewBackground = .white, canvasSize: CGSize? = nil, scale: CGFloat = 2
	) -> CGImage? {
		let size = resolvedCanvasSize(for: windowFrame, background: background, explicit: canvasSize, scale: scale)
		let canvasRect = CGRect(origin: .zero, size: size)
		let captionSize = RingRenderer.measureCaption(caption)
		let layout = RingLayout.placeOffscreen(
			edge: edge, windowFrame: windowFrame, captionSize: captionSize, in: canvasRect)
		return RingRenderer.renderImage(size: size, scale: scale) { context in
			drawBackground(background, size: size, context: context)
			let localWindow = RingRenderer.localBottomLeft(windowFrame, in: canvasRect)
			context.saveGState()
			context.setStrokeColor(
				CGColor(
					srgbRed: appearance == .darkAqua ? 1 : 0, green: appearance == .darkAqua ? 1 : 0,
					blue: appearance == .darkAqua ? 1 : 0, alpha: 0.2))
			context.setLineWidth(1)
			context.stroke(localWindow.insetBy(dx: 0.5, dy: 0.5))
			context.restoreGState()
			RingRenderer.drawHighlight(layout: layout, in: context, canvasRect: canvasRect)
			RingRenderer.drawCaption(
				caption, step: nil, layout: layout, in: context, canvasRect: canvasRect, appearance: appearance)
		}
	}

	/// Writes `image` to `url` as a PNG file.
	@discardableResult
	static func writePNG(_ image: CGImage, to url: URL) -> Bool {
		let directory = url.deletingLastPathComponent()
		try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		guard
			let destination = CGImageDestinationCreateWithURL(
				url as CFURL, UTType.png.identifier as CFString, 1, nil)
		else { return false }
		CGImageDestinationAddImage(destination, image, nil)
		return CGImageDestinationFinalize(destination)
	}

	// MARK: - Dev hook

	@MainActor private static var devPanel: RingPanel?

	/// Shows a ring at `frame` with `caption` from the `ring x y w h caption` dev hook. Passing an empty frame
	/// dismisses the dev ring.
	@MainActor static func showForDevHook(
		frame: CGRect, caption: String, shape: RingShape = .rounded(radius: 6), isInMenu: Bool = false
	) {
		if frame.isEmpty {
			hideForDevHook()
			return
		}
		let panel = devPanel ?? RingPanel()
		devPanel = panel
		panel.show(RingSpec(frame: frame, caption: caption, shape: shape, isInMenu: isInMenu))
	}

	/// Dismisses any ring shown via `showForDevHook`.
	@MainActor static func hideForDevHook() {
		devPanel?.end(.escape)
		devPanel = nil
	}

	/// The current dev ring's panel frame (global top-left coordinates), or nil when hidden.
	@MainActor static var devShownFrame: CGRect? { devPanel?.shownFrame }

	// MARK: - Backdrop drawing

	private static func resolvedCanvasSize(
		for frame: CGRect, background: RingPreviewBackground, explicit: CGSize?, scale: CGFloat
	) -> CGSize {
		if let explicit { return explicit }
		if case .image(let cgImage) = background {
			return CGSize(width: CGFloat(cgImage.width) / scale, height: CGFloat(cgImage.height) / scale)
		}
		let width = max(520, ceil(frame.maxX + 80))
		let height = max(200, ceil(frame.maxY + 80))
		return CGSize(width: width, height: height)
	}

	private static func drawBackground(_ background: RingPreviewBackground, size: CGSize, context: CGContext) {
		let bounds = CGRect(origin: .zero, size: size)
		switch background {
		case .white:
			context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
			context.fill(bounds)
		case .black:
			context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
			context.fill(bounds)
		case .color(let color):
			context.setFillColor(color)
			context.fill(bounds)
		case .photo:
			drawPhotoBackdrop(bounds, context: context)
		case .image(let image):
			context.draw(image, in: bounds)
		}
	}

	private static func drawPhotoBackdrop(_ bounds: CGRect, context: CGContext) {
		context.saveGState()
		let space = CGColorSpace(name: CGColorSpace.sRGB)!
		let colors =
			[
				CGColor(srgbRed: 0.08, green: 0.16, blue: 0.28, alpha: 1),
				CGColor(srgbRed: 0.18, green: 0.56, blue: 0.72, alpha: 1),
				CGColor(srgbRed: 0.96, green: 0.68, blue: 0.36, alpha: 1),
				CGColor(srgbRed: 0.88, green: 0.34, blue: 0.42, alpha: 1),
				CGColor(srgbRed: 0.16, green: 0.42, blue: 0.24, alpha: 1),
			] as CFArray
		let locations: [CGFloat] = [0.0, 0.28, 0.55, 0.76, 1.0]
		if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: locations) {
			context.drawLinearGradient(
				gradient, start: CGPoint(x: 0, y: bounds.maxY), end: CGPoint(x: bounds.maxX, y: 0), options: [])
		}
		// High-contrast sunlit highlight and dark pine silhouette to stress-test edge visibility.
		context.setFillColor(CGColor(srgbRed: 1, green: 0.96, blue: 0.85, alpha: 0.55))
		context.fillEllipse(
			in: CGRect(
				x: bounds.width * 0.58, y: bounds.height * 0.52, width: bounds.height * 0.55,
				height: bounds.height * 0.55))
		context.setFillColor(CGColor(srgbRed: 0.06, green: 0.09, blue: 0.12, alpha: 0.65))
		context.move(to: CGPoint(x: 0, y: 0))
		context.addLine(to: CGPoint(x: 0, y: bounds.height * 0.36))
		context.addLine(to: CGPoint(x: bounds.width * 0.35, y: bounds.height * 0.54))
		context.addLine(to: CGPoint(x: bounds.width * 0.62, y: bounds.height * 0.24))
		context.addLine(to: CGPoint(x: bounds.width, y: bounds.height * 0.44))
		context.addLine(to: CGPoint(x: bounds.width, y: 0))
		context.closePath()
		context.fillPath()
		context.restoreGState()
	}

	private static func drawSampleControl(
		_ frame: CGRect, shape: RingShape, appearance: NSAppearance.Name, canvasRect: CGRect, context: CGContext
	) {
		let local = RingRenderer.localBottomLeft(frame, in: canvasRect)
		let isDark = appearance == .darkAqua
		context.saveGState()
		switch shape {
		case .pill:
			let radius = min(local.width, local.height) / 2
			let track = CGPath(roundedRect: local, cornerWidth: radius, cornerHeight: radius, transform: nil)
			context.addPath(track)
			context.setFillColor(
				isDark
					? CGColor(srgbRed: 0.24, green: 0.24, blue: 0.26, alpha: 1)
					: CGColor(srgbRed: 0.82, green: 0.82, blue: 0.85, alpha: 1))
			context.fillPath()
			let knobDiameter = max(4, local.height - 4)
			let knob = CGRect(x: local.minX + 2, y: local.minY + 2, width: knobDiameter, height: knobDiameter)
			context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
			context.fillEllipse(in: knob)
		case .rounded(let radius):
			let r = min(radius, min(local.width, local.height) / 2)
			let path = CGPath(roundedRect: local, cornerWidth: r, cornerHeight: r, transform: nil)
			context.addPath(path)
			context.setFillColor(
				isDark
					? CGColor(srgbRed: 0.22, green: 0.22, blue: 0.24, alpha: 1)
					: CGColor(srgbRed: 0.93, green: 0.93, blue: 0.95, alpha: 1))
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
					? CGColor(srgbRed: 0.18, green: 0.19, blue: 0.21, alpha: 1)
					: CGColor(srgbRed: 0.91, green: 0.92, blue: 0.95, alpha: 1))
			context.fillPath()
		}
		context.restoreGState()
	}
}
