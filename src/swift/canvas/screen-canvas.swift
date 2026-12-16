import AppKit

/// One drawing layer for what Zen puts on the screen besides the ring: sketches and the ⌥⌃ brush
/// (docs/zen/SKETCH-PLAN.md, package K). Drawings come in as plain data (`CanvasDrawing`) and become Core Animation
/// shape layers, so revealing and fading them is the render server's work, not ours.
///
/// One click-through panel per display and layer, made when something is first drawn there and closed once the last
/// drawing on it has faded: no panel, no timer and no observer while nothing is drawn. Each layer's panel decides who
/// sees it through its sharing type (`CanvasGeometry.isShared`); Zen's own screenshots leave out every PixelZen window.
@MainActor final class ScreenCanvas: CanvasDrawingSurface {
	var settings = CanvasSettings() {
		didSet {
			guard settings != oldValue else { return }
			for (key, surface) in surfaces { surface.panel.sharingType = Self.sharingType(key.layer, settings) }
		}
	}
	/// Injectable Reduce Motion check: with it on, drawings appear whole with a short fade.
	var isReducedMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
	/// Injectable display list (global top-left points, with each one's backing scale), for tests and harnesses.
	var displays: () -> [(frame: CGRect, scale: CGFloat)] = ScreenCanvas.currentDisplays

	private struct SurfaceKey: Hashable {
		var display: Int
		var layer: CanvasLayer
	}

	private final class Surface {
		var panel: CanvasPanel
		let root: CanvasRootView
		let frame: CGRect
		let scale: CGFloat

		init(panel: CanvasPanel, root: CanvasRootView, frame: CGRect, scale: CGFloat) {
			self.panel = panel
			self.root = root
			self.frame = frame
			self.scale = scale
		}
	}

	private struct Item {
		var drawing: CanvasDrawing
		var layer: CanvasLayer
		var key: SurfaceKey
		let container: CALayer
		var isHidden = false
	}

	private var surfaces: [SurfaceKey: Surface] = [:]
	private var items: [String: Item] = [:]
	/// Containers fading out, by surface, so a surface isn't closed under a fade.
	private var fading: [SurfaceKey: Int] = [:]
	private var screenObserver: NSObjectProtocol?

	deinit {
		if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
	}

	// MARK: - CanvasDrawingSurface

	func put(_ drawing: CanvasDrawing, id: String, layer: CanvasLayer) {
		let list = displays()
		guard let index = CanvasGeometry.display(for: drawing.bounds, among: list.map(\.frame)) else { return }
		let key = SurfaceKey(display: index, layer: layer)
		let isLive = drawing.strokes.allSatisfy { $0.drawSeconds <= 0 }
		if var existing = items[id], existing.key == key, isLive {
			// A drawing redrawn every frame (the brush's ribbon): new paths on the same layers, no reveal.
			let surface = surfaces[key]
			if let surface, Self.update(existing.container, to: drawing, origin: surface.frame.origin) {
				existing.drawing = drawing
				existing.isHidden = false
				existing.container.isHidden = false
				items[id] = existing
				return
			}
		}
		if let old = items.removeValue(forKey: id) { dropNow(old) }
		let surface = surface(for: key, display: list[index])
		let reduced = isReducedMotion()
		let container = Self.build(
			drawing, origin: surface.frame.origin, scale: surface.scale, reveal: !isLive, reduced: reduced)
		container.frame = CGRect(origin: .zero, size: surface.frame.size)
		Self.withoutActions { surface.root.canvas.addSublayer(container) }
		items[id] = Item(drawing: drawing, layer: layer, key: key, container: container)
		if layer == .sketch, !drawing.accessibilityLabel.isEmpty { announce(drawing.accessibilityLabel) }
		startObservingScreens()
	}

	func move(id: String, to drawing: CanvasDrawing) {
		guard var item = items[id] else { return }
		let list = displays()
		let index = CanvasGeometry.display(for: drawing.bounds, among: list.map(\.frame)) ?? item.key.display
		if index == item.key.display, let surface = surfaces[item.key],
			Self.update(item.container, to: drawing, origin: surface.frame.origin)
		{
			item.drawing = drawing
			item.isHidden = false
			item.container.isHidden = false
			items[id] = item
			return
		}
		// Moved to another display, or its strokes changed: put it there whole, with no reveal.
		var still = drawing
		still.strokes = drawing.strokes.map { stroke in
			var copy = stroke
			copy.drawSeconds = 0
			return copy
		}
		let layer = item.layer
		items.removeValue(forKey: id)
		dropNow(item)
		put(still, id: id, layer: layer)
	}

	func hide(id: String) {
		guard var item = items[id], !item.isHidden else { return }
		item.isHidden = true
		Self.withoutActions { item.container.isHidden = true }
		items[id] = item
	}

	func remove(id: String, fade seconds: Double) {
		guard let item = items.removeValue(forKey: id) else { return }
		let fade = isReducedMotion() ? min(seconds, 0.15) : seconds
		guard fade > 0, !item.isHidden else { return dropNow(item) }
		fading[item.key, default: 0] += 1
		let container = item.container
		let key = item.key
		CATransaction.begin()
		CATransaction.setCompletionBlock { [weak self] in
			MainActor.assumeIsolated {
				container.removeFromSuperlayer()
				guard let self else { return }
				self.fading[key, default: 1] -= 1
				if self.fading[key] == 0 { self.fading.removeValue(forKey: key) }
				self.closeIdleSurfaces()
			}
		}
		let animation = CABasicAnimation(keyPath: "opacity")
		animation.fromValue = container.presentation()?.opacity ?? container.opacity
		animation.toValue = 0
		animation.duration = fade
		animation.timingFunction = CAMediaTimingFunction(name: .easeIn)
		container.opacity = 0
		container.add(animation, forKey: "fade")
		CATransaction.commit()
	}

	func clear(_ layer: CanvasLayer, fade seconds: Double) {
		for (id, item) in items where item.layer == layer { remove(id: id, fade: seconds) }
	}

	var shown: [String: CGRect] {
		items.filter { !$0.value.isHidden }.mapValues(\.drawing.bounds)
	}

	/// Whether anything is drawn or fading (for the idle check: nothing should be).
	var isIdle: Bool { items.isEmpty && fading.isEmpty && surfaces.isEmpty }

	// MARK: - Surfaces

	private func surface(for key: SurfaceKey, display: (frame: CGRect, scale: CGFloat)) -> Surface {
		if let existing = surfaces[key] { return existing }
		let primaryHeight = NSScreen.screens.first?.frame.height ?? display.frame.maxY
		let appKitFrame = RingLayout.toAppKit(display.frame, primaryScreenHeight: primaryHeight)
		let root = CanvasRootView(frame: NSRect(origin: .zero, size: display.frame.size))
		let panel = Self.makePanel(frame: appKitFrame, style: [.borderless, .nonactivatingPanel])
		panel.isOpaque = false
		panel.backgroundColor = .clear
		panel.hasShadow = false
		panel.ignoresMouseEvents = true
		panel.hidesOnDeactivate = false
		panel.isReleasedWhenClosed = false
		panel.sharingType = Self.sharingType(key.layer, settings)
		panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
		panel.level = Self.level(key.layer)
		panel.contentView = root
		panel.setAccessibilityLabel(key.layer == .brush ? "Zen brush" : "Zen drawing")
		panel.setFrame(appKitFrame, display: false)
		panel.orderFrontRegardless()
		var kept = panel
		OverlayPanel.keepOnActiveSpace(&kept, name: "canvas", make: Self.makePanel)
		let surface = Surface(panel: kept, root: root, frame: display.frame, scale: display.scale)
		surfaces[key] = surface
		return surface
	}

	private func closeIdleSurfaces() {
		let busy = Set(items.values.map(\.key)).union(fading.keys)
		for (key, surface) in surfaces where !busy.contains(key) {
			surface.panel.orderOut(nil)
			surface.panel.contentView = nil
			surface.panel.close()
			surfaces.removeValue(forKey: key)
		}
		if surfaces.isEmpty { stopObservingScreens() }
	}

	private func dropNow(_ item: Item) {
		Self.withoutActions { item.container.removeFromSuperlayer() }
		closeIdleSurfaces()
	}

	/// Displays changed (one plugged in, a resolution change): every drawing is put again, whole, on the new panels.
	private func rebuildForNewDisplays() {
		let kept = items
		for item in kept.values { Self.withoutActions { item.container.removeFromSuperlayer() } }
		items.removeAll()
		for surface in surfaces.values {
			surface.panel.orderOut(nil)
			surface.panel.contentView = nil
			surface.panel.close()
		}
		surfaces.removeAll()
		fading.removeAll()
		for (id, item) in kept where !item.isHidden {
			var still = item.drawing
			still.strokes = item.drawing.strokes.map { stroke in
				var copy = stroke
				copy.drawSeconds = 0
				return copy
			}
			put(still, id: id, layer: item.layer)
		}
		closeIdleSurfaces()
	}

	private func startObservingScreens() {
		guard screenObserver == nil else { return }
		screenObserver = NotificationCenter.default.addObserver(
			forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated { self?.rebuildForNewDisplays() }
		}
	}

	private func stopObservingScreens() {
		guard let screenObserver else { return }
		NotificationCenter.default.removeObserver(screenObserver)
		self.screenObserver = nil
	}

	private static func sharingType(_ layer: CanvasLayer, _ settings: CanvasSettings) -> NSWindow.SharingType {
		CanvasGeometry.isShared(layer, settings: settings) ? .readOnly : .none
	}

	/// Sketches sit where the ring does; the brush goes over open menus too, as a presenter's pointer should.
	private static func level(_ layer: CanvasLayer) -> NSWindow.Level {
		layer == .brush ? NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1) : .floating
	}

	private static func makePanel(frame: NSRect, style: NSWindow.StyleMask) -> CanvasPanel {
		CanvasPanel(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
	}

	static func currentDisplays() -> [(frame: CGRect, scale: CGFloat)] {
		let screens = NSScreen.screens
		guard let primaryHeight = screens.first?.frame.height else { return [] }
		return screens.map {
			(RingLayout.fromAppKit($0.frame, primaryScreenHeight: primaryHeight), $0.backingScaleFactor)
		}
	}

	private func announce(_ message: String) {
		guard let app = NSApp else { return }
		NSAccessibility.post(
			element: app, notification: .announcementRequested,
			userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
	}

	// MARK: - Layers

	/// The layers for one drawing: per stroke an outline (lines only) and the stroke itself, then a pill and text
	/// per text. With `reveal`, strokes draw one after another (`strokeEnd`; filled ones fade in) and texts fade in
	/// once they're done.
	static func build(
		_ drawing: CanvasDrawing, origin: CGPoint, scale: CGFloat, reveal: Bool, reduced: Bool
	) -> CALayer {
		let container = CALayer()
		container.name = "drawing"
		let now = CACurrentMediaTime()
		var offset: Double = 0
		for stroke in drawing.strokes {
			let path = CanvasGeometry.path(for: stroke, origin: origin)
			let layers = strokeLayers(for: stroke, path: path)
			let seconds = reveal ? (reduced ? 0 : max(0, stroke.drawSeconds)) : 0
			for layer in layers {
				container.addSublayer(layer)
				if seconds > 0 {
					addReveal(to: layer, fill: stroke.fill, begin: now + offset, seconds: seconds)
				} else if reveal, reduced {
					addFade(to: layer, begin: now + offset, seconds: 0.15)
				}
			}
			offset += seconds
		}
		for text in drawing.texts {
			let layers = textLayers(for: text, origin: origin, scale: scale)
			for layer in layers {
				container.addSublayer(layer)
				if reveal { addFade(to: layer, begin: now + offset, seconds: CanvasGeometry.textFadeSeconds) }
			}
		}
		return container
	}

	/// New paths for the same strokes, in place and without implicit animation. False when the drawing's structure
	/// changed (another number of strokes or texts, another fill), so the caller builds it again.
	static func update(_ container: CALayer, to drawing: CanvasDrawing, origin: CGPoint) -> Bool {
		guard drawing.texts.isEmpty else { return false }
		let layers = container.sublayers ?? []
		let expected = drawing.strokes.reduce(0) { $0 + ($1.fill == .line ? 2 : 1) }
		guard layers.count == expected else { return false }
		var index = 0
		var ok = true
		withoutActions {
			for stroke in drawing.strokes {
				let path = CanvasGeometry.path(for: stroke, origin: origin)
				let parts: [Bool] = stroke.fill == .line ? [true, false] : [false]  // outline first, for lines
				for isOutline in parts {
					guard let shape = layers[index] as? CAShapeLayer, shape.name == stroke.fill.layerName else {
						ok = false
						return
					}
					shape.removeAllAnimations()
					shape.path = path
					style(shape, for: stroke, isOutline: isOutline)
					index += 1
				}
			}
		}
		return ok
	}

	private static func strokeLayers(for stroke: CanvasStroke, path: CGPath) -> [CAShapeLayer] {
		switch stroke.fill {
		case .line:
			let outline = CAShapeLayer()
			outline.name = CanvasStroke.Fill.line.layerName
			outline.path = path
			style(outline, for: stroke, isOutline: true)
			let line = CAShapeLayer()
			line.name = CanvasStroke.Fill.line.layerName
			line.path = path
			style(line, for: stroke, isOutline: false)
			return [outline, line]
		case .marker, .solid:
			let layer = CAShapeLayer()
			layer.name = stroke.fill.layerName
			layer.path = path
			style(layer, for: stroke, isOutline: false)
			return [layer]
		}
	}

	private static func style(_ layer: CAShapeLayer, for stroke: CanvasStroke, isOutline: Bool) {
		let pixel = stroke.style == .pixel
		layer.lineJoin = pixel ? .miter : .round
		layer.lineCap = pixel ? .square : .round
		layer.contentsScale = 2
		switch stroke.fill {
		case .line:
			layer.fillColor = nil
			if isOutline {
				layer.strokeColor = outlineColour(stroke.opacity)
				layer.lineWidth = stroke.width + CanvasGeometry.outlineExtra
			} else {
				layer.strokeColor = stroke.colour.cgColor(alpha: stroke.opacity)
				layer.lineWidth = stroke.width
				glow(layer, for: stroke)
			}
		case .marker:
			layer.fillColor = nil
			layer.lineCap = .butt
			layer.strokeColor = stroke.colour.cgColor(alpha: CanvasGeometry.markerOpacity * stroke.opacity)
			layer.lineWidth = stroke.width
		case .solid:
			layer.fillColor = stroke.colour.cgColor(alpha: stroke.opacity)
			// A width of 0 means no outline: the brush ribbon's bands meet edge to edge.
			layer.strokeColor = stroke.width > 0 ? outlineColour(stroke.opacity * 0.8) : nil
			layer.lineWidth = stroke.width > 0 ? 1 : 0
			glow(layer, for: stroke)
		}
	}

	/// Neon strokes glow in their own colour (a shadow, drawn by the render server).
	private static func glow(_ layer: CAShapeLayer, for stroke: CanvasStroke) {
		guard stroke.style == .neon else {
			layer.shadowOpacity = 0
			return
		}
		layer.shadowColor = stroke.colour.cgColor()
		layer.shadowOpacity = Float(0.9 * stroke.opacity)
		layer.shadowRadius = 7
		layer.shadowOffset = .zero
	}

	private static func outlineColour(_ opacity: CGFloat) -> CGColor {
		CanvasGeometry.outlineColour.copy(alpha: CanvasGeometry.outlineColour.alpha * opacity)
			?? CanvasGeometry.outlineColour
	}

	private static func textLayers(for text: CanvasText, origin: CGPoint, scale: CGFloat) -> [CALayer] {
		let frame = text.frame.offsetBy(dx: -origin.x, dy: -origin.y)
		var layers: [CALayer] = []
		if !text.bare {
			let pill = CAShapeLayer()
			pill.name = "pill"
			let radius = min(12, frame.height / 2)
			pill.path = CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil)
			pill.fillColor = CanvasGeometry.pillFill
			pill.strokeColor = CanvasColour.sky.cgColor(alpha: 0.92)
			pill.lineWidth = 1
			layers.append(pill)
		}
		let label = CATextLayer()
		label.name = "text"
		let font =
			text.isBold
			? NSFont.systemFont(ofSize: text.fontSize, weight: .semibold) : NSFont.systemFont(ofSize: text.fontSize)
		let paragraph = NSMutableParagraphStyle()
		paragraph.alignment = text.isCentred ? .center : .left
		paragraph.lineBreakMode = .byWordWrapping
		label.string = NSAttributedString(
			string: text.text,
			attributes: [
				.font: font, .foregroundColor: NSColor(cgColor: text.colour.cgColor()) ?? .white,
				.paragraphStyle: paragraph,
			])
		label.isWrapped = true
		label.alignmentMode = text.isCentred ? .center : .left  // CATextLayer goes by this, not the paragraph style
		label.contentsScale = scale
		label.frame =
			text.bare
			? frame : frame.insetBy(dx: CanvasGeometry.pillPadding.width, dy: CanvasGeometry.pillPadding.height)
		layers.append(label)
		return layers
	}

	private static func addReveal(
		to layer: CAShapeLayer, fill: CanvasStroke.Fill, begin: CFTimeInterval, seconds: Double
	) {
		let animation: CABasicAnimation
		if fill == .solid {
			animation = CABasicAnimation(keyPath: "opacity")
		} else {
			animation = CABasicAnimation(keyPath: "strokeEnd")
		}
		animation.fromValue = 0
		animation.toValue = 1
		animation.beginTime = begin
		animation.duration = seconds
		animation.fillMode = .backwards
		animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
		layer.add(animation, forKey: "reveal")
	}

	private static func addFade(to layer: CALayer, begin: CFTimeInterval, seconds: Double) {
		let animation = CABasicAnimation(keyPath: "opacity")
		animation.fromValue = 0
		animation.toValue = 1
		animation.beginTime = begin
		animation.duration = seconds
		animation.fillMode = .backwards
		layer.add(animation, forKey: "fade-in")
	}

	private static func withoutActions(_ body: () -> Void) {
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		body()
		CATransaction.commit()
	}
}

extension CanvasStroke.Fill {
	fileprivate var layerName: String {
		switch self {
		case .line: "line"
		case .marker: "marker"
		case .solid: "solid"
		}
	}
}

private final class CanvasPanel: NSPanel {
	override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
	override var canBecomeKey: Bool { false }
	override var canBecomeMain: Bool { false }
}

/// The panel's content: a layer-backed view whose flipped `canvas` layer holds the drawings in top-left points.
private final class CanvasRootView: NSView {
	let canvas = CALayer()

	override init(frame: NSRect) {
		super.init(frame: frame)
		wantsLayer = true
		layer?.backgroundColor = .clear
		canvas.frame = bounds
		canvas.isGeometryFlipped = true  // the view isn't flipped, so this makes drawings' top-left points land as-is
		canvas.masksToBounds = false
		layer?.addSublayer(canvas)
	}

	@available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

	override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
