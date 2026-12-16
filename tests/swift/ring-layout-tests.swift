import AppKit
import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

/// Pure geometry, AppKit coordinate conversion, and off-screen preview tests for package 2b (ring, caption, arrow).
@Suite struct RingLayoutTests {
	let display = CGRect(x: 0, y: 0, width: 1512, height: 950)
	let caption = CGSize(width: 180, height: 28)

	// MARK: - 2b.1 Ring rect = control frame outset 6 pt, minimum 24×24

	@Test func ringRectOutsetsControlBySixPoints() {
		let control = CGRect(x: 300, y: 200, width: 120, height: 32)
		let layout = RingLayout.place(
			controlFrame: control, shape: .rounded(radius: 6), captionSize: caption, in: display)
		#expect(layout.ringRect == control.insetBy(dx: -6, dy: -6))
		#expect(layout.ringRect == CGRect(x: 294, y: 194, width: 132, height: 44))
	}

	@Test func ringRectGrowsTinyTargetsToMinimum24By24() {
		let dot = CGRect(x: 500, y: 300, width: 4, height: 4)
		let ring = RingLayout.ringRect(for: dot)
		#expect(ring == CGRect(x: 490, y: 290, width: 24, height: 24))
		#expect(ring.midX == dot.midX)
		#expect(ring.midY == dot.midY)

		let point = CGRect(x: 400, y: 250, width: 0, height: 0)
		let pointRing = RingLayout.ringRect(for: point)
		#expect(pointRing == CGRect(x: 388, y: 238, width: 24, height: 24))

		// A macOS switch (38×22) already exceeds 24×24 after outsetting by 6 pt (50×34).
		let toggle = CGRect(x: 400, y: 250, width: 38, height: 22)
		#expect(RingLayout.ringRect(for: toggle) == toggle.insetBy(dx: -6, dy: -6))
	}

	// MARK: - 2b.2 Caption side order: right, left, below, above

	@Test func captionGoesRightLeftBelowAboveInOrder() {
		// Middle of display: right has room.
		let middle = RingLayout.place(
			controlFrame: CGRect(x: 400, y: 400, width: 100, height: 32), shape: .rounded(radius: 6),
			captionSize: caption, in: display)
		#expect(middle.captionSide == .right)
		#expect(middle.captionRect!.minX == middle.ringRect!.maxX + RingLayout.captionGap)

		// Near right screen edge: right has no room, left has room.
		let rightEdge = RingLayout.place(
			controlFrame: CGRect(x: 1380, y: 400, width: 100, height: 32), shape: .rounded(radius: 6),
			captionSize: caption, in: display)
		#expect(rightEdge.captionSide == .left)
		#expect(rightEdge.captionRect!.maxX == rightEdge.ringRect!.minX - RingLayout.captionGap)

		// Top-right with no room on right or left (wide bar or narrow viewport): goes below.
		let narrowDisplay = CGRect(x: 0, y: 0, width: 320, height: 600)
		let topRight = RingLayout.place(
			controlFrame: CGRect(x: 160, y: 12, width: 150, height: 32), shape: .rounded(radius: 6),
			captionSize: caption, in: narrowDisplay)
		#expect(topRight.captionSide == .below)
		#expect(topRight.captionRect!.minY == topRight.ringRect!.maxY + RingLayout.captionGap)

		// Bottom-right with no room on right, left, or below: goes above.
		let bottomRight = RingLayout.place(
			controlFrame: CGRect(x: 160, y: 556, width: 150, height: 32), shape: .rounded(radius: 6),
			captionSize: caption, in: narrowDisplay)
		#expect(bottomRight.captionSide == .above)
		#expect(bottomRight.captionRect!.maxY == bottomRight.ringRect!.minY - RingLayout.captionGap)
	}

	@Test func emptyCaptionProducesNoCaptionRect() {
		let layout = RingLayout.place(
			controlFrame: CGRect(x: 200, y: 200, width: 80, height: 30), shape: .rounded(radius: 6),
			captionSize: .zero, in: display)
		#expect(layout.captionRect == nil)
		#expect(layout.captionSide == nil)
	}

	// MARK: - 2b.3 Property test: 1,000 random frames never intersect control and stay on display

	@Test func propertyCaptionNeverIntersectsControlAndStaysOnDisplayOver1000RandomFrames() {
		var rng = SeededGenerator(state: 0x5EED_2B03_1234_5678)
		let displays: [CGRect] = [
			CGRect(x: 0, y: 0, width: 1512, height: 950),
			CGRect(x: -1920, y: 0, width: 1920, height: 1050),
			CGRect(x: 1512, y: 0, width: 2560, height: 1415),
			CGRect(x: 0, y: -1080, width: 1920, height: 1080),
			CGRect(x: 0, y: 0, width: 800, height: 600),
		]
		var placedCaptionCount = 0

		for i in 0..<1000 {
			let screen = displays[i % displays.count]
			let controlWidth = rng.cgFloat(in: 4...min(screen.width * 0.75, 500))
			let controlHeight = rng.cgFloat(in: 4...min(screen.height * 0.65, 300))
			let controlX = rng.cgFloat(in: screen.minX...(screen.maxX - controlWidth))
			let controlY = rng.cgFloat(in: screen.minY...(screen.maxY - controlHeight))
			let control = CGRect(x: controlX, y: controlY, width: controlWidth, height: controlHeight)
			let capSize = CGSize(width: rng.cgFloat(in: 60...260), height: rng.cgFloat(in: 24...56))

			let layout = RingLayout.place(
				controlFrame: control, shape: .rounded(radius: 6), captionSize: capSize, in: screen)
			let ring = try! #require(layout.ringRect)

			// Ring stays inside its display.
			#expect(ring.minX >= screen.minX)
			#expect(ring.maxX <= screen.maxX)
			#expect(ring.minY >= screen.minY)
			#expect(ring.maxY <= screen.maxY)

			// Caption must exist here (controls cover at most 75%×65% of the screen, leaving room on some side),
			// must never intersect the control, and must stay inside the display.
			let cap = try! #require(layout.captionRect)
			placedCaptionCount += 1
			#expect(!cap.intersects(control), "iteration \(i): caption \(cap) intersected control \(control)")
			#expect(cap.minX >= screen.minX, "iteration \(i): caption left off display")
			#expect(cap.maxX <= screen.maxX, "iteration \(i): caption right off display")
			#expect(cap.minY >= screen.minY, "iteration \(i): caption top off display")
			#expect(cap.maxY <= screen.maxY, "iteration \(i): caption bottom off display")
		}
		#expect(placedCaptionCount == 1000)
	}

	// MARK: - 2b.4 Multi-display table including negative-origin displays

	struct DisplayCase: Sendable {
		let name: String
		let display: CGRect
		let control: CGRect
	}

	@Test(arguments: [
		DisplayCase(
			name: "main top-left corner", display: CGRect(x: 0, y: 0, width: 1512, height: 950),
			control: CGRect(x: 0, y: 0, width: 80, height: 28)),
		DisplayCase(
			name: "main bottom-right corner", display: CGRect(x: 0, y: 0, width: 1512, height: 950),
			control: CGRect(x: 1432, y: 922, width: 80, height: 28)),
		DisplayCase(
			name: "negative-X left display, left edge", display: CGRect(x: -1920, y: 0, width: 1920, height: 1050),
			control: CGRect(x: -1920, y: 300, width: 100, height: 32)),
		DisplayCase(
			name: "negative-X left display, right edge", display: CGRect(x: -1920, y: 0, width: 1920, height: 1050),
			control: CGRect(x: -100, y: 300, width: 100, height: 32)),
		DisplayCase(
			name: "right display, bottom edge", display: CGRect(x: 1512, y: 0, width: 2560, height: 1415),
			control: CGRect(x: 3960, y: 1383, width: 112, height: 32)),
		DisplayCase(
			name: "negative-Y stacked display, top-right", display: CGRect(x: 0, y: -1080, width: 1920, height: 1080),
			control: CGRect(x: 1800, y: -1080, width: 120, height: 32)),
		DisplayCase(
			name: "negative-X and negative-Y display, bottom-left",
			display: CGRect(x: -1440, y: -900, width: 1440, height: 900),
			control: CGRect(x: -1440, y: -32, width: 90, height: 32)),
	])
	func ringAndCaptionStayInsideTargetDisplay(_ item: DisplayCase) {
		let layout = RingLayout.place(
			controlFrame: item.control, shape: .rounded(radius: 6), captionSize: caption, in: item.display)
		let ring = try! #require(layout.ringRect)
		let cap = try! #require(layout.captionRect)

		#expect(ring.minX >= item.display.minX, "\(item.name)")
		#expect(ring.maxX <= item.display.maxX, "\(item.name)")
		#expect(ring.minY >= item.display.minY, "\(item.name)")
		#expect(ring.maxY <= item.display.maxY, "\(item.name)")

		#expect(cap.minX >= item.display.minX, "\(item.name)")
		#expect(cap.maxX <= item.display.maxX, "\(item.name)")
		#expect(cap.minY >= item.display.minY, "\(item.name)")
		#expect(cap.maxY <= item.display.maxY, "\(item.name)")
		#expect(!cap.intersects(item.control), "\(item.name)")
	}

	// MARK: - 2b.5 Panel frame = union of ring, caption and arrow + 4 pt; bounded for normal controls

	@Test func panelFrameIsUnionPlusFourPointsAndCompactForNormalControl() {
		let control = CGRect(x: 420, y: 310, width: 120, height: 32)
		let maxCaptionText = "FileVault encrypts your disk to protect all your files here."
		let measured = RingRenderer.measureCaption(maxCaptionText)
		let layout = RingLayout.place(
			controlFrame: control, shape: .rounded(radius: 6), captionSize: measured, in: display)

		let expectedUnion = layout.ringRect!.union(layout.captionRect!)
		#expect(layout.panelFrame == expectedUnion.insetBy(dx: -4, dy: -4))
		#expect(layout.panelFrame.width <= 600)
		#expect(layout.panelFrame.height <= 400)
	}

	// MARK: - 2b.6 Corner radius by RingShape

	@Test func cornerRadiusMatchesControlShape() {
		let switchRing = RingLayout.ringRect(for: CGRect(x: 100, y: 100, width: 38, height: 22))
		#expect(RingLayout.cornerRadius(for: .pill, in: switchRing) == switchRing.height / 2)
		#expect(RingLayout.cornerRadius(for: RingShape.forKind("switch"), in: switchRing) == switchRing.height / 2)

		let buttonRing = RingLayout.ringRect(for: CGRect(x: 100, y: 100, width: 110, height: 30))
		#expect(RingLayout.cornerRadius(for: .rounded(radius: 6), in: buttonRing) == 6)
		#expect(RingLayout.cornerRadius(for: RingShape.forKind("button"), in: buttonRing) == 6)

		let rowRing = RingLayout.ringRect(for: CGRect(x: 100, y: 100, width: 320, height: 26))
		#expect(RingLayout.cornerRadius(for: .row, in: rowRing) == 2)
		#expect(RingLayout.cornerRadius(for: RingShape.forKind("row"), in: rowRing) == 2)
		#expect(RingLayout.cornerRadius(for: RingShape.forKind("menu item"), in: rowRing) == 2)
	}

	// MARK: - 2b.7 Edge arrow placement for each RingEdge

	@Test func offscreenEdgeArrowPlacementForAllFourEdges() {
		let window = CGRect(x: 200, y: 120, width: 900, height: 640)
		let scrollCaption = CGSize(width: 170, height: 28)

		let top = RingLayout.placeOffscreen(edge: .top, windowFrame: window, captionSize: scrollCaption, in: display)
		#expect(top.ringRect == nil)
		#expect(top.arrowEdge == .top)
		#expect(top.arrowRect!.minY == window.minY + RingLayout.edgeInset)
		#expect(top.arrowRect!.midX == window.midX)
		#expect(top.captionSide == .below)
		#expect(top.panelFrame == top.arrowRect!.union(top.captionRect!).insetBy(dx: -4, dy: -4))

		let bottom = RingLayout.placeOffscreen(
			edge: .bottom, windowFrame: window, captionSize: scrollCaption, in: display)
		#expect(bottom.arrowEdge == .bottom)
		#expect(bottom.arrowRect!.maxY == window.maxY - RingLayout.edgeInset)
		#expect(bottom.arrowRect!.midX == window.midX)
		#expect(bottom.captionSide == .above)
		#expect(!bottom.captionRect!.intersects(bottom.arrowRect!))

		let left = RingLayout.placeOffscreen(edge: .left, windowFrame: window, captionSize: scrollCaption, in: display)
		#expect(left.arrowEdge == .left)
		#expect(left.arrowRect!.minX == window.minX + RingLayout.edgeInset)
		#expect(left.arrowRect!.midY == window.midY)
		#expect(left.captionSide == .right)
		#expect(!left.captionRect!.intersects(left.arrowRect!))

		let right = RingLayout.placeOffscreen(
			edge: .right, windowFrame: window, captionSize: scrollCaption, in: display)
		#expect(right.arrowEdge == .right)
		#expect(right.arrowRect!.maxX == window.maxX - RingLayout.edgeInset)
		#expect(right.arrowRect!.midY == window.midY)
		#expect(right.captionSide == .left)
		#expect(!right.captionRect!.intersects(right.arrowRect!))

		for layout in [top, bottom, left, right] {
			#expect(display.contains(layout.arrowRect!))
			#expect(display.contains(layout.captionRect!))
			#expect(layout.panelFrame == layout.arrowRect!.union(layout.captionRect!).insetBy(dx: -4, dy: -4))
		}
	}

	// MARK: - AppKit coordinate boundary helper

	@Test func appKitCoordinateConversionHandlesPrimaryAndSecondaryDisplays() {
		let primaryHeight: CGFloat = 982

		// Primary display rect: 100 pt below top, height 40 -> AppKit y = 982 - 140 = 842.
		let mainTopLeft = CGRect(x: 240, y: 100, width: 120, height: 40)
		let mainAppKit = RingLayout.toAppKit(mainTopLeft, primaryScreenHeight: primaryHeight)
		#expect(mainAppKit == CGRect(x: 240, y: 842, width: 120, height: 40))
		#expect(RingLayout.fromAppKit(mainAppKit, primaryScreenHeight: primaryHeight) == mainTopLeft)

		// Negative-origin display to the left (1920×1080 aligned at top: y goes 0...1080 in top-left).
		let leftTopLeft = CGRect(x: -1800, y: 1020, width: 100, height: 40)
		let leftAppKit = RingLayout.toAppKit(leftTopLeft, primaryScreenHeight: primaryHeight)
		#expect(leftAppKit == CGRect(x: -1800, y: -78, width: 100, height: 40))
		#expect(RingLayout.fromAppKit(leftAppKit, primaryScreenHeight: primaryHeight) == leftTopLeft)

		// Display stacked above primary (negative Y in top-left -> y >= primaryHeight in AppKit).
		let aboveTopLeft = CGRect(x: 300, y: -200, width: 150, height: 50)
		let aboveAppKit = RingLayout.toAppKit(aboveTopLeft, primaryScreenHeight: primaryHeight)
		#expect(aboveAppKit == CGRect(x: 300, y: 1132, width: 150, height: 50))
		#expect(RingLayout.fromAppKit(aboveAppKit, primaryScreenHeight: primaryHeight) == aboveTopLeft)
	}

	// MARK: - Off-screen preview rendering (and optional board dump)

	@Test func previewRendersImagesAcrossAppearancesAndBackgrounds() {
		let spec = RingSpec(
			frame: CGRect(x: 60, y: 80, width: 42, height: 24), caption: "Turn on FileVault", shape: .pill,
			step: (index: 2, total: 5))
		let white = RingPreview.render(spec: spec, appearance: .aqua, background: .white, showsSampleControl: true)
		let black = RingPreview.render(spec: spec, appearance: .darkAqua, background: .black, showsSampleControl: true)
		let photo = RingPreview.render(spec: spec, appearance: .darkAqua, background: .photo, showsSampleControl: true)
		#expect(white != nil)
		#expect(black != nil)
		#expect(photo != nil)

		if ProcessInfo.processInfo.environment["PIXELZEN_WRITE_RING_PREVIEWS"] == "1" {
			let dir = URL(
				fileURLWithPath:
					"/private/tmp/claude-501/-Users-harshapalegar-pixelzen/b32f9285-2130-41a7-a57d-f3fc3475aabb/scratchpad/rings"
			)
			let cases: [(String, RingSpec, NSAppearance.Name, RingPreviewBackground, CGSize)] = [
				(
					"pill-light-white",
					RingSpec(
						frame: CGRect(x: 60, y: 78, width: 38, height: 22), caption: "FileVault switch", shape: .pill),
					.aqua, .white, CGSize(width: 460, height: 180)
				),
				(
					"pill-dark-black",
					RingSpec(
						frame: CGRect(x: 60, y: 78, width: 38, height: 22), caption: "FileVault switch", shape: .pill,
						step: (index: 2, total: 5)),
					.darkAqua, .black, CGSize(width: 460, height: 180)
				),
				(
					"button-photo",
					RingSpec(
						frame: CGRect(x: 60, y: 74, width: 112, height: 32), caption: "Click Export...",
						shape: .rounded(radius: 6)),
					.darkAqua, .photo, CGSize(width: 480, height: 180)
				),
				(
					"row-left-caption",
					RingSpec(
						frame: CGRect(x: 240, y: 76, width: 200, height: 28), caption: "Privacy & Security", shape: .row
					),
					.aqua, .white, CGSize(width: 460, height: 180)
				),
				(
					"caption-below-dark",
					RingSpec(
						frame: CGRect(x: 60, y: 20, width: 220, height: 30), caption: "Open General settings",
						shape: .rounded(radius: 6)),
					.darkAqua, .black, CGSize(width: 340, height: 160)
				),
				(
					"caption-above-light",
					RingSpec(
						frame: CGRect(x: 60, y: 110, width: 220, height: 30), caption: "Save your changes",
						shape: .rounded(radius: 6)),
					.aqua, .white, CGSize(width: 340, height: 160)
				),
			]
			for (name, item, appearance, bg, size) in cases {
				if let image = RingPreview.render(
					spec: item, appearance: appearance, background: bg, canvasSize: size, showsSampleControl: true)
				{
					#expect(RingPreview.writePNG(image, to: dir.appendingPathComponent("\(name).png")))
				}
			}
			for (name, edge, label) in [
				("offscreen-bottom-photo", RingEdge.bottom, "Scroll down a little"),
				("offscreen-top-white", RingEdge.top, "Scroll up a little"),
				("offscreen-left-black", RingEdge.left, "Scroll left"),
				("offscreen-right-white", RingEdge.right, "Scroll right"),
			] {
				let bg: RingPreviewBackground =
					name.contains("photo") ? .photo : name.contains("black") ? .black : .white
				let appearance: NSAppearance.Name = name.contains("white") ? .aqua : .darkAqua
				if let image = RingPreview.renderOffscreen(
					edge: edge, windowFrame: CGRect(x: 20, y: 20, width: 420, height: 200), caption: label,
					appearance: appearance, background: bg, canvasSize: CGSize(width: 460, height: 240))
				{
					#expect(RingPreview.writePNG(image, to: dir.appendingPathComponent("\(name).png")))
				}
			}
		}
	}
}

/// Deterministic splitmix64 PRNG so the 1,000-frame property test is reproducible on every run.
private struct SeededGenerator {
	var state: UInt64

	mutating func next() -> UInt64 {
		state &+= 0x9E37_79B9_7F4A_7C15
		var z = state
		z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
		z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
		return z ^ (z >> 31)
	}

	mutating func cgFloat(in range: ClosedRange<CGFloat>) -> CGFloat {
		let unit = Double(next() >> 11) / Double(1 << 53)
		return range.lowerBound + CGFloat(unit) * (range.upperBound - range.lowerBound)
	}
}
