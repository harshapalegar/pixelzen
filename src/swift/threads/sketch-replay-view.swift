import AppKit
import SwiftUI

/// Renders a saved sketch's `CanvasDrawing`s inside a SwiftUI view using the same `ScreenCanvas.build` Core Animation
/// layers as the live overlay (docs/zen/SKETCH-PLAN.md §1, package S4).
/// `replayToken == 0` renders all shapes static (thumbnail); incrementing `replayToken` replays the strokes in order.
struct SketchOverlayView: NSViewRepresentable {
	let sketchID: String
	let steps: [SavedSketch.Step]
	let displayFrame: CGRect
	let replayToken: Int

	func makeNSView(context: Context) -> SketchOverlayNSView {
		let view = SketchOverlayNSView()
		view.configure(sketchID: sketchID, steps: steps, displayFrame: displayFrame, replayToken: replayToken)
		return view
	}

	func updateNSView(_ view: SketchOverlayNSView, context: Context) {
		view.configure(sketchID: sketchID, steps: steps, displayFrame: displayFrame, replayToken: replayToken)
	}
}

/// Non-flipped AppKit view whose geometry-flipped `canvasLayer` holds `ScreenCanvas.build` layers scaled to fit the
/// screenshot bounds (matching `CanvasRootView` in `screen-canvas.swift`).
@MainActor final class SketchOverlayNSView: NSView {
	private struct ConfigKey: Equatable {
		let sketchID: String
		let steps: [SavedSketch.Step]
		let replayToken: Int
	}

	private let canvasLayer = CALayer()
	private var displayFrame = CGRect.zero
	private var currentKey: ConfigKey?
	private var replayTasks: [Task<Void, Never>] = []

	override init(frame: NSRect) {
		super.init(frame: frame)
		wantsLayer = true
		layer?.backgroundColor = .clear
		layer?.masksToBounds = true
		canvasLayer.isGeometryFlipped = true
		canvasLayer.masksToBounds = false
		canvasLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
		layer?.addSublayer(canvasLayer)
	}

	@available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

	deinit {
		for task in replayTasks { task.cancel() }
	}

	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		if window == nil { cancelReplay() }
	}

	override func layout() {
		super.layout()
		layoutCanvasLayer()
	}

	func configure(sketchID: String, steps: [SavedSketch.Step], displayFrame: CGRect, replayToken: Int) {
		self.displayFrame = displayFrame
		layoutCanvasLayer()
		let key = ConfigKey(sketchID: sketchID, steps: steps, replayToken: replayToken)
		if currentKey == key { return }
		currentKey = key
		cancelReplay()
		clearSublayers()
		guard !steps.isEmpty, displayFrame.width > 0, displayFrame.height > 0 else { return }

		let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
		let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

		if replayToken == 0 {
			for step in steps {
				let container = ScreenCanvas.build(
					step.drawing, origin: displayFrame.origin, scale: scale, reveal: false, reduced: true)
				container.frame = CGRect(origin: .zero, size: displayFrame.size)
				withoutActions { canvasLayer.addSublayer(container) }
			}
			return
		}

		let offsets = SketchReplayTiming.schedule(for: steps, reduceMotion: reduced)
		for (step, delay) in zip(steps, offsets) {
			if delay <= 0 {
				addReplayStep(step, scale: scale, reduced: reduced)
			} else {
				let task = Task { @MainActor [weak self] in
					do { try await Task.sleep(for: .seconds(delay)) } catch { return }
					self?.addReplayStep(step, scale: scale, reduced: reduced)
				}
				replayTasks.append(task)
			}
		}
	}

	private func addReplayStep(_ step: SavedSketch.Step, scale: CGFloat, reduced: Bool) {
		let container = ScreenCanvas.build(
			step.drawing, origin: displayFrame.origin, scale: scale, reveal: true, reduced: reduced)
		container.frame = CGRect(origin: .zero, size: displayFrame.size)
		withoutActions { canvasLayer.addSublayer(container) }
	}

	private func layoutCanvasLayer() {
		guard displayFrame.width > 0, displayFrame.height > 0, bounds.width > 0, bounds.height > 0 else { return }
		let scale = min(bounds.width / displayFrame.width, bounds.height / displayFrame.height)
		withoutActions {
			canvasLayer.transform = CATransform3DIdentity
			canvasLayer.bounds = CGRect(origin: .zero, size: displayFrame.size)
			canvasLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
			canvasLayer.transform = CATransform3DMakeScale(scale, scale, 1)
		}
	}

	private func clearSublayers() {
		withoutActions {
			for sublayer in canvasLayer.sublayers ?? [] { sublayer.removeFromSuperlayer() }
		}
	}

	private func cancelReplay() {
		for task in replayTasks { task.cancel() }
		replayTasks.removeAll()
	}

	private func withoutActions(_ body: () -> Void) {
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		body()
		CATransaction.commit()
	}
}

/// Inline row in the Threads conversation showing a saved sketch's screenshot thumbnail with its drawings over it.
/// Clicking opens the replay sheet to watch the strokes draw in order.
struct SketchRowView: View {
	let sketch: SavedSketch
	@State private var image: NSImage?
	@State private var isHovering = false
	@State private var isReplaying = false

	private var aspectRatio: CGFloat {
		guard sketch.displayFrame.width > 0, sketch.displayFrame.height > 0 else { return 16 / 10 }
		return sketch.displayFrame.width / sketch.displayFrame.height
	}

	var body: some View {
		Button {
			isReplaying = true
		} label: {
			VStack(alignment: .leading, spacing: 10) {
				HStack(spacing: 8) {
					Image(systemName: "scribble.variable")
						.font(.system(size: 11.5, weight: .semibold))
						.foregroundStyle(ZenColor.sky)
					Text(sketch.caption ?? "Zen sketch")
						.font(.system(size: 13, weight: .semibold))
						.foregroundStyle(ZenColor.dial)
						.lineLimit(1)
					Text("· \(sketch.steps.count) shape\(sketch.steps.count == 1 ? "" : "s")")
						.font(.system(size: 11.5))
						.foregroundStyle(.secondary)
					Spacer(minLength: 8)
					HStack(spacing: 4) {
						Image(systemName: "play.fill").font(.system(size: 8.5, weight: .bold))
						Text("Replay").font(.system(size: 11, weight: .medium))
					}
					.foregroundStyle(isHovering ? ZenColor.ink : ZenColor.sky)
					.padding(.horizontal, 8)
					.frame(height: 22)
					.background(
						Capsule().fill(isHovering ? ZenColor.sky : ZenColor.sky.opacity(0.14)))
					Text(Format.time(date: sketch.createdAt))
						.font(.system(size: 10.5).monospacedDigit())
						.foregroundStyle(.tertiary)
				}

				ZStack {
					if let image {
						Image(nsImage: image)
							.resizable()
							.aspectRatio(contentMode: .fit)
					} else {
						Rectangle()
							.fill(Color.black.opacity(0.35))
							.aspectRatio(aspectRatio, contentMode: .fit)
					}
				}
				.overlay {
					SketchOverlayView(
						sketchID: sketch.id, steps: sketch.steps, displayFrame: sketch.displayFrame, replayToken: 0
					)
					.allowsHitTesting(false)
				}
				.frame(maxWidth: 480, maxHeight: 270, alignment: .leading)
				.clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
				.overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(UI.hairline))

				if !sketch.summary.isEmpty {
					Text(sketch.summary)
						.font(.system(size: 11.5))
						.foregroundStyle(.secondary)
						.lineLimit(2)
						.multilineTextAlignment(.leading)
				}
			}
			.padding(12)
			.frame(maxWidth: .infinity, alignment: .leading)
			.background(
				RoundedRectangle(cornerRadius: 10, style: .continuous)
					.fill(Color.primary.opacity(isHovering ? 0.055 : 0.035))
			)
			.overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(UI.hairline))
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.help("Replay Zen's sketch strokes over the screenshot")
		.task(id: sketch.id) { loadThumbnail() }
		.sheet(isPresented: $isReplaying) {
			SketchReplaySheet(sketch: sketch, image: image)
		}
	}

	private func loadThumbnail() {
		guard let url = SketchStore.screenshotURL(for: sketch) else { return }
		Task.detached(priority: .utility) {
			let loaded = NSImage(contentsOf: url)
			await MainActor.run { self.image = loaded }
		}
	}
}

/// Modal player that replays the sketch's strokes over the redacted screenshot in order.
struct SketchReplaySheet: View {
	let sketch: SavedSketch
	let image: NSImage?
	@Environment(\.dismiss) private var dismiss
	@State private var replayToken = 1

	private var aspectRatio: CGFloat {
		guard sketch.displayFrame.width > 0, sketch.displayFrame.height > 0 else { return 16 / 10 }
		return sketch.displayFrame.width / sketch.displayFrame.height
	}

	var body: some View {
		VStack(spacing: 0) {
			HStack(spacing: 10) {
				Image(systemName: "scribble.variable")
					.font(.system(size: 13, weight: .semibold))
					.foregroundStyle(ZenColor.sky)
				VStack(alignment: .leading, spacing: 2) {
					Text(sketch.caption ?? "Zen sketch")
						.font(.system(size: 14, weight: .semibold))
						.foregroundStyle(ZenColor.dial)
						.lineLimit(1)
					if !sketch.summary.isEmpty {
						Text(sketch.summary)
							.font(.system(size: 11.5))
							.foregroundStyle(.secondary)
							.lineLimit(1)
					}
				}
				Spacer(minLength: 8)
				Button {
					replayToken += 1
				} label: {
					Label("Replay", systemImage: "arrow.counterclockwise")
						.font(.system(size: 12, weight: .medium))
				}
				.controlSize(.small)
				Button("Done") { dismiss() }
					.keyboardShortcut(.cancelAction)
					.controlSize(.small)
			}
			.padding(.horizontal, 18)
			.padding(.vertical, 12)
			Rectangle().fill(UI.hairline).frame(height: 1)

			ZStack {
				if let image {
					Image(nsImage: image)
						.resizable()
						.aspectRatio(contentMode: .fit)
				} else {
					Rectangle()
						.fill(Color.black.opacity(0.4))
						.aspectRatio(aspectRatio, contentMode: .fit)
				}
			}
			.overlay {
				SketchOverlayView(
					sketchID: sketch.id, steps: sketch.steps, displayFrame: sketch.displayFrame,
					replayToken: replayToken
				)
				.allowsHitTesting(false)
			}
			.clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
			.overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(UI.hairline))
			.padding(18)
			.contentShape(Rectangle())
			.onTapGesture { replayToken += 1 }
			.frame(maxWidth: .infinity, maxHeight: .infinity)
		}
		.frame(minWidth: 680, idealWidth: 860, minHeight: 460, idealHeight: 580)
		.background(ZenColor.window)
		.environment(\.colorScheme, .dark)
	}
}
