import AppKit
import CoreGraphics
import CoreText
import Foundation
import Testing

@testable import PixelZen

/// Pure geometry and layout tests for `SketchLayout` (docs/zen/SKETCH-PLAN.md, package S2).
@Suite struct SketchLayoutTests {
	let screen = CGRect(x: 0, y: 0, width: 1512, height: 950)
	let target = CGRect(x: 400, y: 300, width: 120, height: 36)

	private func placement(
		target: CGRect? = nil, to: CGRect? = nil, screen: CGRect? = nil, avoid: [CGRect] = [],
		style: CanvasStyle = .ink, colour: CanvasColour = .sky, seed: UInt64 = 42, reduceMotion: Bool = false
	) -> SketchPlacement {
		SketchPlacement(
			target: target ?? self.target, to: to, screen: screen ?? self.screen, avoid: avoid,
			style: style, colour: colour, seed: seed, reduceMotion: reduceMotion)
	}

	private var allShapes: [SketchShape] {
		[
			.circle,
			.box,
			.underline,
			.highlight,
			.arrow,
			.bracket,
			.number(3),
			.label("Colour wheels"),
			.path([CGPoint(x: 420, y: 310), CGPoint(x: 500, y: 360), CGPoint(x: 610, y: 340)]),
			.card(title: "Node flow", body: "Drag from the output dot to chain a new colour grade node."),
		]
	}

	// MARK: - Circle

	@Test func circleSurroundsTargetStartsNearTenOClockAndOverlaps() {
		let p = placement()
		let drawing = SketchLayout.drawing(for: .circle, at: p)
		#expect(drawing.accessibilityLabel == "Circle")
		#expect(drawing.strokes.count == 1)

		let stroke = drawing.strokes[0]
		#expect(stroke.fill == .line)
		#expect(stroke.width == 3)
		#expect(stroke.colour == .sky)
		#expect(!stroke.closed)
		#expect(stroke.points.count >= 24 && stroke.points.count <= 40)
		#expect(abs(stroke.drawSeconds - 0.35) < 0.001)

		// Every single point lies strictly outside the target rect.
		for point in stroke.points {
			#expect(!target.contains(point), "circle point \(point) landed inside target \(target)")
		}
		// Circle encloses all four corners of the target.
		let xs = stroke.points.map(\.x)
		let ys = stroke.points.map(\.y)
		#expect((xs.min() ?? .infinity) < target.minX - 6)
		#expect((xs.max() ?? -.infinity) > target.maxX + 6)
		#expect((ys.min() ?? .infinity) < target.minY - 6)
		#expect((ys.max() ?? -.infinity) > target.maxY + 6)

		// Starts near 10 o'clock (left and above target centre).
		let start = stroke.points[0]
		#expect(start.x < target.midX)
		#expect(start.y < target.midY)
		#expect(SketchLayout.penStart(for: .circle, at: p) == start)

		// Cumulative angular sweep is around 380° (overlaps start slightly).
		let centre = CGPoint(x: target.midX, y: target.midY)
		var totalSweep: CGFloat = 0
		for i in 1..<stroke.points.count {
			let a0 = atan2(stroke.points[i - 1].y - centre.y, stroke.points[i - 1].x - centre.x)
			let a1 = atan2(stroke.points[i].y - centre.y, stroke.points[i].x - centre.x)
			var delta = a1 - a0
			if delta < -.pi { delta += 2 * .pi }
			if delta > .pi { delta -= 2 * .pi }
			totalSweep += delta
		}
		let sweepDegrees = totalSweep * 180 / .pi
		#expect(sweepDegrees > 368 && sweepDegrees < 395, "expected ~380° sweep, got \(sweepDegrees)°")
	}

	@Test func circleStaysOutsideWideThinTarget() {
		let wide = CGRect(x: 300, y: 400, width: 420, height: 24)
		for seed: UInt64 in 1...10 {
			let drawing = SketchLayout.drawing(for: .circle, at: placement(target: wide, seed: seed))
			for point in drawing.strokes[0].points {
				#expect(!wide.contains(point), "seed \(seed): point \(point) hit wide target \(wide)")
			}
		}
	}

	// MARK: - Box

	@Test func boxSurroundsTargetWithOvershootingInkCornersAndSteppedPixelCorners() {
		let ink = SketchLayout.drawing(for: .box, at: placement(style: .ink))
		#expect(ink.accessibilityLabel == "Box")
		#expect(ink.strokes.count == 4)
		let inkPoints = ink.strokes.flatMap(\.points)
		for point in inkPoints {
			#expect(!target.contains(point), "ink box point \(point) landed inside target")
		}
		// Overshooting corners extend past the nominal padded rectangle (target.minX - 10, target.maxX + 10).
		#expect((inkPoints.map(\.x).min() ?? .infinity) < target.minX - 11)
		#expect((inkPoints.map(\.x).max() ?? -.infinity) > target.maxX + 11)
		let inkDuration = ink.strokes.reduce(0.0) { $0 + $1.drawSeconds }
		#expect(abs(inkDuration - 0.35) < 0.01)

		let pixel = SketchLayout.drawing(for: .box, at: placement(style: .pixel))
		#expect(pixel.strokes.count == 1)
		#expect(pixel.strokes[0].closed)
		// Stepped corners have more vertices than a plain 4-corner rectangle.
		#expect(pixel.strokes[0].points.count > 4)
		for point in pixel.strokes[0].points {
			#expect(!target.contains(point), "pixel box point \(point) landed inside target")
		}
	}

	// MARK: - Underline

	@Test func underlineSitsBelowTargetAndExtendsSlightlyPastBothEnds() {
		let drawing = SketchLayout.drawing(for: .underline, at: placement())
		#expect(drawing.accessibilityLabel == "Underline")
		#expect(drawing.strokes.count == 1)

		let stroke = drawing.strokes[0]
		#expect(stroke.fill == .line)
		#expect(stroke.width == 3)
		#expect(abs(stroke.drawSeconds - 0.25) < 0.001)

		for point in stroke.points {
			#expect(point.y > target.maxY, "underline point \(point) must be below target.maxY \(target.maxY)")
			#expect(point.y < target.maxY + 12)
		}
		let minX = stroke.points.map(\.x).min() ?? .infinity
		let maxX = stroke.points.map(\.x).max() ?? -.infinity
		#expect(minX < target.minX)
		#expect(maxX > target.maxX)
	}

	// MARK: - Highlight

	@Test func highlightIsMarkerAcrossVerticalCentreWith70PercentHeight() {
		let drawing = SketchLayout.drawing(for: .highlight, at: placement(colour: .sun))
		#expect(drawing.accessibilityLabel == "Highlight")
		#expect(drawing.strokes.count == 1)

		let stroke = drawing.strokes[0]
		#expect(stroke.fill == .marker)
		#expect(stroke.colour == .sun)
		#expect(abs(stroke.width - target.height * 0.7) < 0.01)

		let minX = stroke.points.map(\.x).min() ?? .infinity
		let maxX = stroke.points.map(\.x).max() ?? -.infinity
		#expect(minX < target.minX)
		#expect(maxX > target.maxX)
		let avgY = stroke.points.map(\.y).reduce(0, +) / CGFloat(stroke.points.count)
		#expect(abs(avgY - target.midY) < 3)
	}

	// MARK: - Bracket

	@Test func bracketSitsOnLeftAndFlipsToRightWhenLeftHasNoRoom() {
		let leftDrawing = SketchLayout.drawing(for: .bracket, at: placement())
		#expect(leftDrawing.accessibilityLabel == "Bracket")
		#expect(leftDrawing.strokes.count == 1)
		let leftPoints = leftDrawing.strokes[0].points
		for point in leftPoints {
			#expect(point.x < target.minX, "expected bracket on left of target, got \(point)")
		}
		#expect((leftPoints.map(\.y).min() ?? .infinity) <= target.minY + 2)
		#expect((leftPoints.map(\.y).max() ?? -.infinity) >= target.maxY - 2)

		// Target flush against the left edge of the screen: bracket flips to the right.
		let leftEdgeTarget = CGRect(x: 4, y: 300, width: 100, height: 120)
		let rightDrawing = SketchLayout.drawing(for: .bracket, at: placement(target: leftEdgeTarget))
		for point in rightDrawing.strokes[0].points {
			#expect(point.x > leftEdgeTarget.maxX, "expected bracket flipped to right, got \(point)")
			#expect(point.x <= screen.maxX)
		}
	}

	// MARK: - Number badge

	@Test func numberBadgeIsFilledCircleOutsideTopLeftWithCentredBareBoldText() {
		let drawing = SketchLayout.drawing(for: .number(2), at: placement())
		#expect(drawing.accessibilityLabel == "Number 2")
		#expect(drawing.strokes.count == 1)
		#expect(drawing.texts.count == 1)

		let badge = drawing.strokes[0]
		#expect(badge.fill == .solid)
		#expect(badge.closed)
		#expect(badge.colour == .sky)

		let xs = badge.points.map(\.x)
		let ys = badge.points.map(\.y)
		let badgeWidth = (xs.max() ?? 0) - (xs.min() ?? 0)
		let badgeHeight = (ys.max() ?? 0) - (ys.min() ?? 0)
		#expect(abs(badgeWidth - 22) < 2)
		#expect(abs(badgeHeight - 22) < 2)
		for point in badge.points {
			#expect(!target.contains(point), "badge point \(point) overlapped target")
			#expect(point.x < target.minX)
		}

		let text = drawing.texts[0]
		#expect(text.text == "2")
		#expect(text.bare)
		#expect(text.isBold)
		#expect(text.colour == .paper)
		let badgeMidX = ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2
		let badgeMidY = ((ys.min() ?? 0) + (ys.max() ?? 0)) / 2
		#expect(abs(text.frame.midX - badgeMidX) < 1)
		#expect(abs(text.frame.midY - badgeMidY) < 1)
	}

	// MARK: - Arrow routing & head tangent

	@Test func arrowBowSideAvoidsObstacleAndScreenEdge() {
		let fromRect = CGRect(x: 200, y: 400, width: 80, height: 32)
		let toRect = CGRect(x: 560, y: 400, width: 80, height: 32)

		// Obstacle placed above the midpoint of the chord: arrow should bow downward (y > midY).
		let obstacleAbove = CGRect(x: 380, y: 345, width: 80, height: 45)
		let bowedDown = SketchLayout.drawing(
			for: .arrow, at: placement(target: fromRect, to: toRect, avoid: [obstacleAbove]))
		#expect(bowedDown.accessibilityLabel == "Arrow")
		#expect(bowedDown.strokes.count == 2)
		let downShaft = bowedDown.strokes[0]
		let downMid = downShaft.points[downShaft.points.count / 2]
		#expect(downMid.y > fromRect.midY + 15, "expected downward bow to avoid top obstacle, mid=\(downMid)")
		for point in downShaft.points {
			#expect(!obstacleAbove.contains(point))
		}

		// Obstacle placed below the midpoint of the chord: arrow should bow upward (y < midY).
		let obstacleBelow = CGRect(x: 380, y: 425, width: 80, height: 45)
		let bowedUp = SketchLayout.drawing(
			for: .arrow, at: placement(target: fromRect, to: toRect, avoid: [obstacleBelow]))
		let upShaft = bowedUp.strokes[0]
		let upMid = upShaft.points[upShaft.points.count / 2]
		#expect(upMid.y < fromRect.midY - 15, "expected upward bow to avoid bottom obstacle, mid=\(upMid)")
		for point in upShaft.points {
			#expect(!obstacleBelow.contains(point))
		}

		// Arrow near top of screen: must bow downward to stay inside screen.
		let topFrom = CGRect(x: 200, y: 8, width: 80, height: 24)
		let topTo = CGRect(x: 560, y: 8, width: 80, height: 24)
		let nearTop = SketchLayout.drawing(for: .arrow, at: placement(target: topFrom, to: topTo))
		let topMid = nearTop.strokes[0].points[nearTop.strokes[0].points.count / 2]
		#expect(topMid.y > topFrom.midY, "arrow near top edge should bow downward into screen")
	}

	@Test func arrowHeadFollowsEndTangentAcrossOrientations() {
		let pairs: [(String, CGRect, CGRect)] = [
			(
				"left-to-right", CGRect(x: 200, y: 400, width: 80, height: 32),
				CGRect(x: 520, y: 400, width: 80, height: 32)
			),
			(
				"right-to-left", CGRect(x: 620, y: 400, width: 80, height: 32),
				CGRect(x: 260, y: 400, width: 80, height: 32)
			),
			(
				"top-to-bottom", CGRect(x: 400, y: 180, width: 80, height: 32),
				CGRect(x: 400, y: 560, width: 80, height: 32)
			),
			("diagonal", CGRect(x: 200, y: 200, width: 90, height: 36), CGRect(x: 580, y: 520, width: 90, height: 36)),
		]

		for (name, fromRect, toRect) in pairs {
			let drawing = SketchLayout.drawing(for: .arrow, at: placement(target: fromRect, to: toRect))
			#expect(drawing.strokes.count == 2, "\(name)")
			let shaft = drawing.strokes[0]
			let head = drawing.strokes[1]

			#expect(shaft.fill == .line)
			#expect(abs(shaft.drawSeconds - 0.4) < 0.001)
			#expect(head.fill == .solid)
			#expect(head.closed)
			#expect(abs(head.drawSeconds - 0.08) < 0.001)

			// Shaft ends and tip stops short of `toRect`.
			let tip = head.points[0]
			#expect(!toRect.contains(tip), "\(name): arrow tip \(tip) entered target \(toRect)")

			// Shaft's end tangent matches the head's axis (base midpoint -> tip).
			let n = shaft.points.count
			let shaftEndVec = SketchGeometry.sub(shaft.points[n - 1], shaft.points[n - 2])
			let shaftTangent = try! #require(SketchGeometry.normalize(shaftEndVec))

			// For a 9-point subdivided triangle, vertices are at indices 0 (tip), 3 (leftWing), 6 (rightWing).
			let leftWing = head.points[3]
			let rightWing = head.points[6]
			let baseMid = SketchGeometry.lerp(leftWing, rightWing, t: 0.5)
			let headAxis = try! #require(SketchGeometry.normalize(SketchGeometry.sub(tip, baseMid)))

			let dot = shaftTangent.x * headAxis.x + shaftTangent.y * headAxis.y
			#expect(
				dot > 0.98,
				"\(name): head axis \(headAxis) misaligned with shaft end tangent \(shaftTangent) (dot=\(dot))")
		}
	}

	// MARK: - Label side selection, AppKit measurement, truncation

	@Test func labelChoosesRightLeftBelowAboveAndAvoidsObstacles() {
		// Middle of screen, no obstacles: chooses right.
		let right = SketchLayout.drawing(for: .label("Colour wheels"), at: placement())
		#expect(right.accessibilityLabel == "Label: Colour wheels")
		#expect(right.strokes.count == 1)
		#expect(right.texts.count == 1)
		let rightPill = right.texts[0]
		#expect(!rightPill.bare)
		#expect(rightPill.frame.minX > target.maxX)

		// Verify pill frame matches AppKit NSAttributedString.size() + 10×5 padding (+2 pt wrap slack).
		let measured = SketchGeometry.measureSingleLine("Colour wheels", fontSize: rightPill.fontSize, isBold: false)
		#expect(abs(rightPill.frame.width - (measured.width + 2 + 20)) < 0.5)
		#expect(abs(rightPill.frame.height - (measured.height + 10)) < 0.5)

		// Obstacle on the right: flips to left.
		let blockRight = CGRect(x: target.maxX + 4, y: target.minY - 20, width: 220, height: 100)
		let left = SketchLayout.drawing(for: .label("Colour wheels"), at: placement(avoid: [blockRight]))
		#expect(left.texts[0].frame.maxX < target.minX)

		// Obstacles on right and left: flips below.
		let blockLeft = CGRect(x: target.minX - 224, y: target.minY - 20, width: 220, height: 100)
		let below = SketchLayout.drawing(for: .label("Colour wheels"), at: placement(avoid: [blockRight, blockLeft]))
		#expect(below.texts[0].frame.minY > target.maxY)

		// Obstacles on right, left, and below: flips above.
		let blockBelow = CGRect(x: target.minX - 40, y: target.maxY + 4, width: 240, height: 90)
		let above = SketchLayout.drawing(
			for: .label("Colour wheels"), at: placement(avoid: [blockRight, blockLeft, blockBelow]))
		#expect(above.texts[0].frame.maxY < target.minY)

		// Screen edge fallback: near right edge chooses left.
		let nearRight = CGRect(x: 1400, y: 300, width: 100, height: 32)
		let edgeLeft = SketchLayout.drawing(for: .label("Colour wheels"), at: placement(target: nearRight))
		#expect(edgeLeft.texts[0].frame.maxX < nearRight.minX)
	}

	@Test func labelTruncatesLongTextOver40CharactersWithEllipsis() {
		let shortText = "Exactly forty characters fits cleanly!!!"
		#expect(shortText.count == 40)
		let shortDrawing = SketchLayout.drawing(for: .label(shortText), at: placement())
		#expect(shortDrawing.texts[0].text == shortText)

		let longText = "This label is deliberately much longer than forty characters to verify truncation"
		let longDrawing = SketchLayout.drawing(for: .label(longText), at: placement())
		let shown = longDrawing.texts[0].text
		#expect(shown.hasSuffix("…"))
		#expect(shown.count <= 40)
		#expect(shown.count >= 35)
	}

	// MARK: - Card wrapping and layout

	@Test func cardWrapsUpToTwoLinesWithin240PtAndNestsBareBodyInsideTitlePill() {
		let longBody =
			"This explanation card has quite a lot of descriptive prose so it must wrap cleanly onto two lines and truncate anything that would spill onto a third line."
		let drawing = SketchLayout.drawing(for: .card(title: "Colour grade", body: longBody), at: placement())

		#expect(drawing.strokes.count == 1)  // leader line
		#expect(drawing.texts.count == 2)

		let title = drawing.texts[0]
		let body = drawing.texts[1]

		#expect(title.isBold)
		#expect(!title.bare)
		#expect(!body.isBold)
		#expect(body.bare)

		// Card width stays within ~240 pt and body frame sits strictly inside title's pill below the title.
		#expect(title.frame.width <= 240.5)
		#expect(title.frame.contains(body.frame))
		#expect(body.frame.minX >= title.frame.minX + 9.5)
		#expect(body.frame.maxX <= title.frame.maxX - 9.5)
		#expect(body.frame.maxY <= title.frame.maxY - 4.5)

		// Body truncated with ellipsis and lays out into at most 2 lines at its frame width.
		#expect(body.text.hasSuffix("…"))
		let font = NSFont.systemFont(ofSize: body.fontSize)
		let paragraph = NSMutableParagraphStyle()
		paragraph.lineBreakMode = .byWordWrapping
		let attr = NSAttributedString(string: body.text, attributes: [.font: font, .paragraphStyle: paragraph])
		let framesetter = CTFramesetterCreateWithAttributedString(attr)
		let path = CGPath(rect: CGRect(x: 0, y: 0, width: body.frame.width, height: 1000), transform: nil)
		let ctFrame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
		let lines = (CTFrameGetLines(ctFrame) as? [CTLine]) ?? []
		#expect(lines.count <= 2, "expected <= 2 lines in body, got \(lines.count)")

		// Short body stays untruncated.
		let shortCard = SketchLayout.drawing(
			for: .card(title: "Tip", body: "Click to toggle."), at: placement())
		#expect(shortCard.texts[1].text == "Click to toggle.")
		#expect(!shortCard.texts[1].text.hasSuffix("…"))
	}

	// MARK: - Determinism & seed sensitivity

	@Test func sameSeedIsDeterministicAndDifferentSeedVariesInkOutput() {
		let toRect = CGRect(x: 720, y: 380, width: 100, height: 36)
		for shape in allShapes {
			let a1 = SketchLayout.drawing(for: shape, at: placement(to: toRect, style: .ink, seed: 101))
			let a2 = SketchLayout.drawing(for: shape, at: placement(to: toRect, style: .ink, seed: 101))
			let b = SketchLayout.drawing(for: shape, at: placement(to: toRect, style: .ink, seed: 999))
			#expect(a1 == a2, "shape \(shape) was not deterministic for identical seed")
			#expect(a1 != b, "shape \(shape) did not vary between seeds 101 and 999")
		}
	}

	// MARK: - Reduce Motion

	@Test func reduceMotionSetsEveryStrokeDrawSecondsToZero() {
		let toRect = CGRect(x: 720, y: 380, width: 100, height: 36)
		for shape in allShapes {
			let normal = SketchLayout.drawing(for: shape, at: placement(to: toRect, reduceMotion: false))
			let reduced = SketchLayout.drawing(for: shape, at: placement(to: toRect, reduceMotion: true))
			#expect(!reduced.strokes.isEmpty)
			for stroke in normal.strokes {
				#expect(stroke.drawSeconds > 0, "expected positive drawSeconds for \(shape)")
			}
			for stroke in reduced.strokes {
				#expect(stroke.drawSeconds == 0, "expected 0 drawSeconds under Reduce Motion for \(shape)")
			}
		}
	}

	// MARK: - Pixel grid

	@Test func pixelStyleSnapsEveryPointToTwoPointGridWithNoConsecutiveDuplicates() {
		let toRect = CGRect(x: 721, y: 381, width: 101, height: 35)
		// Odd-edged screen verifies grid snapping stays strictly inside the screen too.
		let oddScreen = CGRect(x: 1, y: 1, width: 1510, height: 949)
		let oddTarget = CGRect(x: 401.3, y: 301.7, width: 119.4, height: 35.2)

		for shape in allShapes {
			let p = placement(target: oddTarget, to: toRect, screen: oddScreen, style: .pixel)
			let drawing = SketchLayout.drawing(for: shape, at: p)
			for stroke in drawing.strokes {
				#expect(stroke.style == .pixel)
				for (idx, point) in stroke.points.enumerated() {
					#expect(
						point.x.truncatingRemainder(dividingBy: 2) == 0,
						"\(shape) point \(point) x not on 2 pt grid")
					#expect(
						point.y.truncatingRemainder(dividingBy: 2) == 0,
						"\(shape) point \(point) y not on 2 pt grid")
					#expect(point.x >= oddScreen.minX && point.x <= oddScreen.maxX, "\(shape) x outside screen")
					#expect(point.y >= oddScreen.minY && point.y <= oddScreen.maxY, "\(shape) y outside screen")
					if idx > 0 {
						#expect(point != stroke.points[idx - 1], "\(shape) had consecutive duplicate point \(point)")
					}
				}
				if stroke.closed, stroke.points.count > 1 {
					#expect(stroke.points.first != stroke.points.last, "\(shape) closed stroke repeated first point")
				}
			}
		}

		// Path explicitly drops near-identical points after snapping to the 2 pt grid.
		let noisyPath: SketchShape = .path([
			CGPoint(x: 100.1, y: 200.2), CGPoint(x: 100.4, y: 199.8), CGPoint(x: 120.3, y: 210.7),
		])
		let snapped = SketchLayout.drawing(for: noisyPath, at: placement(style: .pixel))
		#expect(snapped.strokes[0].points == [CGPoint(x: 100, y: 200), CGPoint(x: 120, y: 210)])
	}

	// MARK: - Screen clamping at every edge, corner and negative-origin display

	struct EdgeCase: Sendable {
		let name: String
		let screen: CGRect
		let target: CGRect
		let to: CGRect
	}

	@Test(arguments: [
		EdgeCase(
			name: "top-left corner", screen: CGRect(x: 0, y: 0, width: 1512, height: 950),
			target: CGRect(x: 0, y: 0, width: 80, height: 28), to: CGRect(x: 180, y: 40, width: 80, height: 28)),
		EdgeCase(
			name: "top-right corner", screen: CGRect(x: 0, y: 0, width: 1512, height: 950),
			target: CGRect(x: 1432, y: 0, width: 80, height: 28), to: CGRect(x: 1240, y: 60, width: 80, height: 28)),
		EdgeCase(
			name: "bottom-left corner", screen: CGRect(x: 0, y: 0, width: 1512, height: 950),
			target: CGRect(x: 0, y: 922, width: 80, height: 28), to: CGRect(x: 200, y: 880, width: 80, height: 28)),
		EdgeCase(
			name: "bottom-right corner", screen: CGRect(x: 0, y: 0, width: 1512, height: 950),
			target: CGRect(x: 1432, y: 922, width: 80, height: 28), to: CGRect(x: 1240, y: 860, width: 80, height: 28)),
		EdgeCase(
			name: "top edge", screen: CGRect(x: 0, y: 0, width: 1512, height: 950),
			target: CGRect(x: 700, y: 0, width: 100, height: 28), to: CGRect(x: 900, y: 12, width: 100, height: 28)),
		EdgeCase(
			name: "bottom edge", screen: CGRect(x: 0, y: 0, width: 1512, height: 950),
			target: CGRect(x: 700, y: 922, width: 100, height: 28), to: CGRect(x: 900, y: 910, width: 100, height: 28)),
		EdgeCase(
			name: "left edge", screen: CGRect(x: 0, y: 0, width: 1512, height: 950),
			target: CGRect(x: 0, y: 450, width: 100, height: 32), to: CGRect(x: 24, y: 620, width: 100, height: 32)),
		EdgeCase(
			name: "right edge", screen: CGRect(x: 0, y: 0, width: 1512, height: 950),
			target: CGRect(x: 1412, y: 450, width: 100, height: 32), to: CGRect(x: 1400, y: 620, width: 100, height: 32)
		),
		EdgeCase(
			name: "negative-origin secondary display", screen: CGRect(x: -1920, y: -1080, width: 1920, height: 1080),
			target: CGRect(x: -1920, y: -1080, width: 90, height: 32),
			to: CGRect(x: -1700, y: -1040, width: 90, height: 32)),
	])
	func everyShapeStaysInsideScreenAtEveryEdgeAndCorner(_ edge: EdgeCase) {
		let offscreenPath: SketchShape = .path([
			CGPoint(x: edge.screen.minX - 50, y: edge.screen.minY - 50),
			CGPoint(x: edge.screen.maxX + 50, y: edge.screen.maxY + 50),
		])
		let shapes =
			allShapes.filter {
				if case .path = $0 { return false }
				return true
			} + [offscreenPath]

		for style in [CanvasStyle.ink, .pixel] {
			let p = placement(target: edge.target, to: edge.to, screen: edge.screen, style: style)
			for shape in shapes {
				let drawing = SketchLayout.drawing(for: shape, at: p)
				for stroke in drawing.strokes {
					for point in stroke.points {
						#expect(
							point.x >= edge.screen.minX && point.x <= edge.screen.maxX,
							"\(edge.name) \(style) \(shape): x=\(point.x) outside \(edge.screen)")
						#expect(
							point.y >= edge.screen.minY && point.y <= edge.screen.maxY,
							"\(edge.name) \(style) \(shape): y=\(point.y) outside \(edge.screen)")
					}
				}
				for text in drawing.texts {
					#expect(
						text.frame.minX >= edge.screen.minX && text.frame.maxX <= edge.screen.maxX,
						"\(edge.name) \(style) \(shape): text x frame \(text.frame) outside \(edge.screen)")
					#expect(
						text.frame.minY >= edge.screen.minY && text.frame.maxY <= edge.screen.maxY,
						"\(edge.name) \(style) \(shape): text y frame \(text.frame) outside \(edge.screen)")
				}
				let start = SketchLayout.penStart(for: shape, at: p)
				#expect(
					start.x >= edge.screen.minX && start.x <= edge.screen.maxX && start.y >= edge.screen.minY
						&& start.y <= edge.screen.maxY,
					"\(edge.name) \(style) \(shape): penStart \(start) outside \(edge.screen)")
			}
		}
	}

	// MARK: - Edge cases

	@Test func emptyPathAndNilArrowTargetDoNotCrash() {
		let emptyPath = SketchLayout.drawing(for: .path([]), at: placement())
		#expect(emptyPath.strokes.isEmpty)
		#expect(emptyPath.accessibilityLabel == "Path")
		let start = SketchLayout.penStart(for: .path([]), at: placement())
		#expect(screen.contains(start))

		let noToArrow = SketchLayout.drawing(for: .arrow, at: placement(to: nil))
		#expect(noToArrow.strokes.count == 2)
		#expect(noToArrow.accessibilityLabel == "Arrow")
	}
}
