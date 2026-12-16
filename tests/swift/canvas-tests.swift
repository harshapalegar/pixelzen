import AppKit
import Testing

@testable import PixelZen

/// The screen canvas (docs/zen/SKETCH-PLAN.md, package K): paths, displays, who sees what, and layers.
@Suite struct CanvasTests {
	private func stroke(
		_ points: [CGPoint], fill: CanvasStroke.Fill = .line, style: CanvasStyle = .ink, seconds: Double = 0.3
	) -> CanvasStroke {
		CanvasStroke(points: points, fill: fill, style: style, drawSeconds: seconds)
	}

	@Test func inkPassesThroughEveryPointAndPixelKeepsStraightLines() {
		let points = [
			CGPoint(x: 110, y: 210), CGPoint(x: 150, y: 260), CGPoint(x: 220, y: 230), CGPoint(x: 260, y: 300),
		]
		let origin = CGPoint(x: 100, y: 200)
		var ends: [CGPoint] = []
		var curves = 0
		var lines = 0
		CanvasGeometry.path(for: stroke(points), origin: origin).applyWithBlock { element in
			let e = element.pointee
			switch e.type {
			case .addCurveToPoint:
				curves += 1
				ends.append(e.points[2])
			case .moveToPoint: ends.append(e.points[0])
			default: break
			}
		}
		#expect(curves == 3)
		#expect(ends == points.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) })
		CanvasGeometry.path(for: stroke(points, style: .pixel), origin: .zero).applyWithBlock { element in
			if element.pointee.type == .addLineToPoint { lines += 1 }
			#expect(element.pointee.type != .addCurveToPoint)
		}
		#expect(lines == 3)
	}

	@Test func aSinglePointIsADotAndNoPointsIsNothing() {
		let dot = CanvasGeometry.path(for: stroke([CGPoint(x: 10, y: 10)]), origin: .zero)
		#expect(dot.boundingBox.width > 1)
		#expect(CanvasGeometry.path(for: stroke([]), origin: .zero).isEmpty)
	}

	@Test func aDrawingGoesOnTheDisplayHoldingItsCentre() {
		let laptop = CGRect(x: 0, y: 0, width: 1470, height: 956)
		let monitor = CGRect(x: 1470, y: -200, width: 2560, height: 1440)
		let displays = [laptop, monitor]
		#expect(CanvasGeometry.display(for: CGRect(x: 100, y: 100, width: 50, height: 50), among: displays) == 0)
		#expect(CanvasGeometry.display(for: CGRect(x: 1400, y: 100, width: 300, height: 50), among: displays) == 1)
		#expect(CanvasGeometry.display(for: CGRect(x: -500, y: 100, width: 600, height: 50), among: displays) == 0)
		#expect(CanvasGeometry.display(for: CGRect(x: 9000, y: 9000, width: 5, height: 5), among: displays) == 0)
		#expect(CanvasGeometry.display(for: .null, among: displays) == 0)
		#expect(CanvasGeometry.display(for: .zero, among: []) == nil)
	}

	@Test func ringsNeverShowInSharingSketchesOnlyWhenAskedAndTheBrushUnlessTurnedOff() {
		var settings = CanvasSettings()
		#expect(!CanvasGeometry.isShared(.ring, settings: settings))
		#expect(!CanvasGeometry.isShared(.sketch, settings: settings))
		#expect(CanvasGeometry.isShared(.brush, settings: settings))
		settings.sketchesShowInSharing = true
		settings.brushShowsInSharing = false
		#expect(CanvasGeometry.isShared(.sketch, settings: settings))
		#expect(!CanvasGeometry.isShared(.brush, settings: settings))
	}

	@Test func boundsCoverStrokeWidthsAndTextsAndOffsetMovesBoth() {
		var drawing = CanvasDrawing()
		drawing.strokes = [CanvasStroke(points: [CGPoint(x: 10, y: 10), CGPoint(x: 30, y: 10)], width: 4)]
		drawing.texts = [CanvasText(text: "Hi", frame: CGRect(x: 40, y: 0, width: 20, height: 20))]
		#expect(drawing.bounds == CGRect(x: 6, y: 0, width: 54, height: 20))
		let moved = drawing.offset(by: CGVector(dx: 5, dy: -3))
		#expect(moved.bounds == CGRect(x: 11, y: -3, width: 54, height: 20))
		#expect(CanvasDrawing().bounds.isNull)
	}

	@Test func revealTimeIsTheStrokesInTurnThenTheTexts() {
		var drawing = CanvasDrawing()
		drawing.strokes = [stroke([.zero, CGPoint(x: 1, y: 1)], seconds: 0.35), stroke([.zero], seconds: 0.08)]
		#expect(abs(CanvasGeometry.revealSeconds(drawing) - 0.43) < 0.0001)
		drawing.texts = [CanvasText(text: "x", frame: .zero)]
		#expect(abs(CanvasGeometry.revealSeconds(drawing) - 0.58) < 0.0001)
	}

	@MainActor @Test func linesGetAnOutlineUnderneathAndEveryStrokeIsRevealedInTurn() throws {
		var drawing = CanvasDrawing()
		drawing.strokes = [
			stroke([CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0), CGPoint(x: 50, y: 50)], seconds: 0.35),
			stroke([CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 0), CGPoint(x: 5, y: 8)], fill: .solid, seconds: 0.08),
			stroke([CGPoint(x: 0, y: 20), CGPoint(x: 80, y: 20)], fill: .marker, seconds: 0.2),
		]
		drawing.texts = [CanvasText(text: "Colour wheels", frame: CGRect(x: 60, y: 0, width: 120, height: 28))]
		let container = ScreenCanvas.build(drawing, origin: .zero, scale: 2, reveal: true, reduced: false)
		let layers = try #require(container.sublayers)
		#expect(layers.map(\.name) == ["line", "line", "solid", "marker", "pill", "text"])
		let outline = try #require(layers[0] as? CAShapeLayer)
		let line = try #require(layers[1] as? CAShapeLayer)
		#expect(outline.lineWidth == line.lineWidth + CanvasGeometry.outlineExtra)
		#expect(line.animation(forKey: "reveal")?.isKind(of: CABasicAnimation.self) == true)
		let lineBegin = try #require(line.animation(forKey: "reveal")).beginTime
		let headBegin = try #require(layers[2].animation(forKey: "reveal")).beginTime
		#expect(abs(headBegin - lineBegin - 0.35) < 0.001)
		#expect((layers[2].animation(forKey: "reveal") as? CABasicAnimation)?.keyPath == "opacity")
		#expect(layers[5].animation(forKey: "fade-in") != nil)
	}

	@MainActor @Test func reducedMotionShowsStrokesWholeWithAShortFade() throws {
		var drawing = CanvasDrawing()
		drawing.strokes = [stroke([.zero, CGPoint(x: 50, y: 0)], seconds: 0.35)]
		let container = ScreenCanvas.build(drawing, origin: .zero, scale: 2, reveal: true, reduced: true)
		let line = try #require(container.sublayers?[1])
		#expect(line.animation(forKey: "reveal") == nil)
		#expect(line.animation(forKey: "fade-in")?.duration == 0.15)
	}

	@MainActor @Test func aLiveDrawingIsRedrawnInPlaceUntilItsShapeChanges() throws {
		var drawing = CanvasDrawing()
		drawing.strokes = [stroke([.zero, CGPoint(x: 10, y: 0), CGPoint(x: 20, y: 5)], fill: .solid, seconds: 0)]
		let container = ScreenCanvas.build(drawing, origin: .zero, scale: 2, reveal: false, reduced: false)
		let before = try #require(container.sublayers?.first as? CAShapeLayer)
		#expect(before.animationKeys() == nil)
		var next = drawing
		next.strokes[0].points.append(CGPoint(x: 30, y: 9))
		#expect(ScreenCanvas.update(container, to: next, origin: .zero))
		#expect(container.sublayers?.first === before)
		#expect(before.path?.boundingBox.maxX ?? 0 >= 30)
		next.strokes.append(stroke([.zero, CGPoint(x: 1, y: 1)], seconds: 0))
		#expect(!ScreenCanvas.update(container, to: next, origin: .zero))
		next.strokes = [stroke([.zero, CGPoint(x: 1, y: 1)], fill: .line, seconds: 0)]
		#expect(!ScreenCanvas.update(container, to: next, origin: .zero))
	}

	@MainActor @Test func neonGlowsAndPixelHasSquareCorners() throws {
		let neon = ScreenCanvas.build(
			CanvasDrawing(strokes: [stroke([.zero, CGPoint(x: 9, y: 9)], style: .neon)]), origin: .zero, scale: 2,
			reveal: false, reduced: false)
		let glowing = try #require(neon.sublayers?[1] as? CAShapeLayer)
		#expect(glowing.shadowOpacity > 0.5)
		#expect((neon.sublayers?[0] as? CAShapeLayer)?.shadowOpacity == 0)
		let pixel = ScreenCanvas.build(
			CanvasDrawing(strokes: [stroke([.zero, CGPoint(x: 9, y: 9)], style: .pixel)]), origin: .zero, scale: 2,
			reveal: false, reduced: false)
		#expect((pixel.sublayers?[1] as? CAShapeLayer)?.lineJoin == .miter)
	}
}
