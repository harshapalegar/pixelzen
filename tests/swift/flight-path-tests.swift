import AppKit
import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

/// Package 3: Zen flies to the ring and back. Pure flight geometry (3.1–3.7), the multi-display table, and the
/// GuideStage forwarding with a fake ring and a fake flight.
@Suite struct FlightPathTests {
	/// A 14-inch MacBook Pro: notch 185 × 32, menu bar 32, Dock 70.
	static let laptop = FlightDisplay(
		frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
		visibleFrame: CGRect(x: 0, y: 32, width: 1512, height: 880),
		notch: CGRect(x: 663.5, y: 0, width: 185, height: 32), hasNotch: true, isMain: true)
	let caption = CGSize(width: 180, height: 28)

	private func target(control: CGRect, in display: FlightDisplay, caption size: CGSize? = nil) -> (
		FlightTarget, RingCaptionSide?
	) {
		let layout = RingLayout.place(
			controlFrame: control, shape: .rounded(radius: 6), captionSize: size ?? caption, in: display.visibleFrame)
		return (FlightTarget(ring: layout.ringRect!, control: control, caption: layout.captionRect), layout.captionSide)
	}

	private func isInside(_ rect: CGRect, _ bounds: CGRect) -> Bool {
		rect.minX >= bounds.minX - 0.001 && rect.maxX <= bounds.maxX + 0.001 && rect.minY >= bounds.minY - 0.001
			&& rect.maxY <= bounds.maxY + 0.001
	}

	private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

	// MARK: - 3.1 The perch never covers the ring, the control or the caption

	@Test func propertyPerchNeverIntersectsRingOrControlOver1000RandomTargets() {
		var random = SeededGenerator(state: 0x5EED_F1A6)
		for index in 0..<1000 {
			let width = random.cgFloat(in: 1024...3008)
			let height = random.cgFloat(in: 700...1692)
			let origin = CGPoint(x: random.cgFloat(in: -3000...3000), y: random.cgFloat(in: -1500...1500))
			let frame = CGRect(origin: origin, size: CGSize(width: width, height: height))
			let display = FlightDisplay(
				frame: frame,
				visibleFrame: CGRect(x: frame.minX, y: frame.minY + 25, width: width, height: height - 25 - 60))
			let size = CGSize(width: random.cgFloat(in: 4...480), height: random.cgFloat(in: 4...280))
			let control = CGRect(
				x: random.cgFloat(in: display.visibleFrame.minX...(display.visibleFrame.maxX - size.width)),
				y: random.cgFloat(in: display.visibleFrame.minY...(display.visibleFrame.maxY - size.height)),
				width: size.width, height: size.height)
			let captionSize = CGSize(width: random.cgFloat(in: 60...260), height: random.cgFloat(in: 26...44))
			let (aim, side) = target(control: control, in: display, caption: captionSize)
			let spriteSize: CGFloat = index.isMultiple(of: 3) ? 88 : FlightPath.spriteSize
			let perch = FlightPath.perch(for: aim, captionSide: side, on: display, spriteSize: spriteSize)
			for keepOut in [aim.ring, control] + [aim.caption].compactMap({ $0 }) {
				#expect(!perch.spriteFrame.intersects(keepOut), "#\(index) sprite \(perch.spriteFrame) on \(keepOut)")
				#expect(!perch.arrowRect.intersects(keepOut), "#\(index) arrow \(perch.arrowRect) on \(keepOut)")
			}
			#expect(isInside(perch.spriteFrame.union(perch.arrowRect), display.visibleFrame), "#\(index) off display")
			#expect(perch.spriteFrame.width == spriteSize)
		}
	}

	@Test func arrowSitsBetweenZenAndTheRingAndPointsAtIt() {
		let (aim, side) = target(control: CGRect(x: 700, y: 400, width: 38, height: 22), in: Self.laptop)
		let perch = FlightPath.perch(for: aim, captionSide: side, on: Self.laptop)
		#expect(perch.side == .left)
		#expect(perch.arrowPoints == .right)
		#expect(perch.arrowRect.maxX == aim.ring.minX - FlightPath.ringGap)
		#expect(perch.spriteFrame.maxX == perch.arrowRect.minX - FlightPath.arrowGap)
		#expect(perch.centre.y == aim.ring.midY)
	}

	// MARK: - 3.2 Opposite the caption, else the next free side

	@Test func perchIsOppositeTheCaption() {
		let ring = CGRect(x: 600, y: 400, width: 100, height: 40)
		let cases: [(RingCaptionSide?, RingCaptionSide, RingEdge)] = [
			(.right, .left, .right), (.left, .right, .left), (.below, .above, .bottom), (.above, .below, .top),
			(nil, .left, .right),
		]
		for (captionSide, expected, arrow) in cases {
			let aim = FlightTarget(ring: ring, control: ring.insetBy(dx: 6, dy: 6), caption: nil)
			let perch = FlightPath.perch(for: aim, captionSide: captionSide, on: Self.laptop)
			#expect(perch.side == expected, "caption \(String(describing: captionSide))")
			#expect(perch.arrowPoints == arrow)
		}
	}

	@Test func perchTakesTheNextFreeSideWhenTheOppositeHasNoRoom() {
		// At the left edge with the caption on the right: no room on the left, so below.
		let atLeft = target(control: CGRect(x: 10, y: 300, width: 80, height: 30), in: Self.laptop)
		#expect(atLeft.1 == .right)
		#expect(FlightPath.perch(for: atLeft.0, captionSide: atLeft.1, on: Self.laptop).side == .below)

		// At the right edge the caption goes left; no room on the right, so below.
		let atRight = target(control: CGRect(x: 1420, y: 300, width: 80, height: 30), in: Self.laptop)
		#expect(atRight.1 == .left)
		#expect(FlightPath.perch(for: atRight.0, captionSide: atRight.1, on: Self.laptop).side == .below)

		// Bottom-left corner: no room left or below, so above.
		let corner = target(control: CGRect(x: 10, y: 880, width: 80, height: 26), in: Self.laptop)
		#expect(FlightPath.perch(for: corner.0, captionSide: corner.1, on: Self.laptop).side == .above)

		// A row as wide as the display, caption below: no room left or right, opposite (above) is free.
		let row = target(control: CGRect(x: 0, y: 500, width: 1512, height: 28), in: Self.laptop)
		#expect(row.1 == .below)
		#expect(FlightPath.perch(for: row.0, captionSide: row.1, on: Self.laptop).side == .above)
	}

	@Test func perchSlidesAlongTheRingToStayOnTheDisplay() {
		// A tiny control right under the menu bar: Zen on the left, pushed down to fit, arrow still on the ring.
		let (aim, side) = target(control: CGRect(x: 400, y: 34, width: 16, height: 16), in: Self.laptop)
		let perch = FlightPath.perch(for: aim, captionSide: side, on: Self.laptop)
		#expect(perch.side == .left)
		#expect(perch.spriteFrame.minY == Self.laptop.visibleFrame.minY)
		#expect(perch.arrowRect.minY >= aim.ring.minY - FlightPath.arrowSize)
		#expect(perch.arrowRect.maxY <= perch.spriteFrame.maxY)
	}

	// MARK: - 3.3 Timing

	@Test func durationIs450msUnder200Points900msOver1500LinearBetween() {
		#expect(FlightPath.duration(forDistance: 0) == 0.45)
		#expect(FlightPath.duration(forDistance: 150) == 0.45)
		#expect(FlightPath.duration(forDistance: 200) == 0.45)
		#expect(abs(FlightPath.duration(forDistance: 850) - 0.675) < 1e-9)
		#expect(abs(FlightPath.duration(forDistance: 1175) - 0.7875) < 1e-9)
		#expect(FlightPath.duration(forDistance: 1500) == 0.9)
		#expect(FlightPath.duration(forDistance: 4000) == 0.9)
		var last = 0.0
		for distance in stride(from: CGFloat(0), through: 2000, by: 25) {
			let duration = FlightPath.duration(forDistance: distance)
			#expect(duration >= last)
			last = duration
		}
		let path = FlightPath.between(CGPoint(x: 100, y: 500), CGPoint(x: 1300, y: 500), within: [Self.laptop])
		#expect(abs(path.duration - FlightPath.duration(forDistance: 1200)) < 1e-9)
	}

	@Test func arcPeaks60PointsAboveTheLineAndEasesInAndOut() {
		let path = FlightPath.between(CGPoint(x: 200, y: 600), CGPoint(x: 1200, y: 600), within: [Self.laptop])
		let middle = path.point(at: path.duration / 2)
		#expect(abs(middle.x - 700) < 0.001)
		#expect(abs(middle.y - (600 - FlightPath.peak)) < 0.001)
		let highest = path.samples(400).map(\.y).min()!
		#expect(abs(highest - (600 - FlightPath.peak)) < 0.01)
		#expect(path.point(at: 0) == path.start)
		#expect(path.point(at: path.duration) == path.end)
		#expect(path.point(at: -1) == path.start)
		#expect(path.point(at: 99) == path.end)
		// Ease-in-out: still at both ends, fastest in the middle.
		let speed = { (t: TimeInterval) in hypot(path.velocity(at: t).dx, path.velocity(at: t).dy) }
		#expect(speed(0) < 0.001)
		#expect(speed(path.duration) < 0.001)
		#expect(speed(path.duration / 2) > speed(path.duration / 4))
		#expect(speed(path.duration / 2) > speed(path.duration * 3 / 4))
	}

	@Test func velocityMatchesTheChangeInPosition() {
		let path = FlightPath.between(CGPoint(x: 756, y: 16), CGPoint(x: 300, y: 700), within: [Self.laptop])
		let h = 1e-5
		for share in [0.1, 0.3, 0.5, 0.7, 0.9] {
			let t = path.duration * share
			let a = path.point(at: t - h)
			let b = path.point(at: t + h)
			let v = path.velocity(at: t)
			#expect(abs((b.x - a.x) / (2 * h) - v.dx) < 0.05)
			#expect(abs((b.y - a.y) / (2 * h) - v.dy) < 0.05)
		}
	}

	// MARK: - 3.4 and 3.5 Across displays

	struct DisplayCase: Sendable, CustomTestStringConvertible {
		let name: String
		let displays: [FlightDisplay]
		var testDescription: String { name }
	}

	static let external = CGSize(width: 1920, height: 1080)

	static let displayCases: [DisplayCase] = [
		DisplayCase(
			name: "side by side",
			displays: [
				laptop,
				FlightDisplay(
					frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080),
					visibleFrame: CGRect(x: 1512, y: 25, width: 1920, height: 1055)),
			]),
		DisplayCase(
			name: "side by side, lower",
			displays: [
				laptop,
				FlightDisplay(
					frame: CGRect(x: 1512, y: 400, width: 1920, height: 1080),
					visibleFrame: CGRect(x: 1512, y: 425, width: 1920, height: 1055)),
			]),
		DisplayCase(
			name: "stacked above",
			displays: [
				laptop,
				FlightDisplay(
					frame: CGRect(x: -204, y: -1080, width: 1920, height: 1080),
					visibleFrame: CGRect(x: -204, y: -1055, width: 1920, height: 1055)),
			]),
		DisplayCase(
			name: "negative origin on the left",
			displays: [
				laptop,
				FlightDisplay(
					frame: CGRect(x: -2560, y: -300, width: 2560, height: 1440),
					visibleFrame: CGRect(x: -2560, y: -275, width: 2560, height: 1415)),
			]),
		DisplayCase(
			name: "touching at a corner only",
			displays: [
				laptop,
				FlightDisplay(
					frame: CGRect(x: 1512, y: 982, width: 1920, height: 1080),
					visibleFrame: CGRect(x: 1512, y: 1007, width: 1920, height: 1055)),
			]),
		DisplayCase(
			name: "second display with a notch",
			displays: [
				FlightDisplay(
					frame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
					visibleFrame: CGRect(x: -1920, y: 25, width: 1920, height: 1055), isMain: true),
				FlightDisplay(
					frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
					visibleFrame: CGRect(x: 0, y: 32, width: 1512, height: 880),
					notch: CGRect(x: 663.5, y: 0, width: 185, height: 32), hasNotch: true),
			]),
	]

	@Test(arguments: displayCases)
	func pathStaysOnTheDisplaysAndPerchOnTheTargetDisplay(_ setup: DisplayCase) {
		var random = SeededGenerator(state: 0xD15B_1A75)
		for display in setup.displays {
			for _ in 0..<150 {
				let visible = display.visibleFrame
				let size = CGSize(width: random.cgFloat(in: 10...300), height: random.cgFloat(in: 10...120))
				let control = CGRect(
					x: random.cgFloat(in: visible.minX...(visible.maxX - size.width)),
					y: random.cgFloat(in: visible.minY...(visible.maxY - size.height)), width: size.width,
					height: size.height)
				let (aim, side) = target(control: control, in: display)
				guard let plan = FlightPath.plan(to: aim, captionSide: side, displays: setup.displays),
					let path = plan.path
				else {
					Issue.record("no plan for \(control)")
					continue
				}
				#expect(isInside(plan.perch.spriteFrame, display.visibleFrame), "\(setup.name): perch off its display")
				#expect(path.end == plan.perch.centre)
				for point in path.samples(240) {
					let onSome = setup.displays.contains {
						FlightPath.holds($0.frame.insetBy(dx: -0.5, dy: -0.5), point)
					}
					#expect(onSome, "\(setup.name): \(point) is between displays (\(path.start) → \(path.end))")
					if !onSome { break }
				}
			}
		}
	}

	@Test func startIsTheTargetDisplaysNotchWhenItHasOne() {
		let setup = Self.displayCases.first { $0.name == "second display with a notch" }!
		let notched = setup.displays[1]
		let (aim, side) = target(control: CGRect(x: 300, y: 500, width: 120, height: 30), in: notched)
		let plan = FlightPath.plan(to: aim, captionSide: side, displays: setup.displays)!
		#expect(plan.path!.start == CGPoint(x: notched.notch.midX, y: notched.notch.midY))

		// A target on the main display (no notch) starts from the main display's notch.
		let main = setup.displays[0]
		let (onMain, mainSide) = target(control: CGRect(x: -1200, y: 500, width: 120, height: 30), in: main)
		let mainPlan = FlightPath.plan(to: onMain, captionSide: mainSide, displays: setup.displays)!
		#expect(mainPlan.path!.start == CGPoint(x: main.notch.midX, y: main.notch.midY))
	}

	@Test func notchlessTargetDisplayStartsFromTheMainNotch() {
		let setup = Self.displayCases.first { $0.name == "side by side" }!
		let (aim, side) = target(control: CGRect(x: 2400, y: 500, width: 120, height: 30), in: setup.displays[1])
		let plan = FlightPath.plan(to: aim, captionSide: side, displays: setup.displays)!
		#expect(plan.path!.start == CGPoint(x: Self.laptop.notch.midX, y: Self.laptop.notch.midY))
	}

	@Test func displaysThatOnlyTouchAtACornerStartFromTheTargetDisplaysTop() {
		let setup = Self.displayCases.first { $0.name == "touching at a corner only" }!
		let far = setup.displays[1]
		let (aim, side) = target(control: CGRect(x: 2800, y: 1700, width: 120, height: 30), in: far)
		let path = FlightPath.plan(to: aim, captionSide: side, displays: setup.displays)!.path!
		#expect(path.staysOn(setup.displays))
		#expect(FlightPath.holds(far.frame, path.start))
	}

	@Test func petStartsFromItsOwnSpot() {
		let (aim, side) = target(control: CGRect(x: 900, y: 300, width: 120, height: 30), in: Self.laptop)
		let spot = CGPoint(x: 200, y: 850)
		let plan = FlightPath.plan(to: aim, captionSide: side, displays: [Self.laptop], petSpot: spot, spriteSize: 88)!
		#expect(plan.path!.start == spot)
		#expect(plan.perch.spriteFrame.size == CGSize(width: 88, height: 88))
	}

	@Test func flightComesRoundTheRingNotThroughIt() {
		let display = FlightDisplay(
			frame: CGRect(x: 0, y: 0, width: 960, height: 600),
			visibleFrame: CGRect(x: 0, y: 30, width: 960, height: 570),
			notch: CGRect(x: 400, y: 0, width: 160, height: 30), hasNotch: true, isMain: true)
		func plan(_ control: CGRect) -> (FlightPath, plain: FlightPath, keepOut: [CGRect]) {
			let (aim, side) = target(control: control, in: display)
			let plan = FlightPath.plan(to: aim, captionSide: side, displays: [display])!
			#expect(plan.perch.side == .below)
			#expect(plan.path!.staysOn([display]))
			let plain = FlightPath.between(plan.path!.start, plan.path!.end, within: [display])
			return (plan.path!, plain, FlightPath.keepOut(aim))
		}
		// Perched below a button at the left edge: Zen swings out and comes in from below, never over the ring.
		let button = plan(CGRect(x: 30, y: 250, width: 110, height: 30))
		#expect(button.0.crossings(button.keepOut) == 0)
		#expect(button.plain.crossings(button.keepOut) > 0)
		// Below a row whose caption sits right under the notch: it can't be missed entirely, but crosses far less.
		let row = plan(CGRect(x: 560, y: 60, width: 380, height: 28))
		#expect(row.0.crossings(row.keepOut) * 2 < row.plain.crossings(row.keepOut))
	}

	// MARK: - 3.6 Retarget mid-flight

	@Test func retargetStartsWhereZenIsWithContinuousVelocity() {
		let displays = Self.displayCases.first { $0.name == "side by side" }!.displays
		let first = FlightPath.between(CGPoint(x: 756, y: 16), CGPoint(x: 300, y: 700), within: displays)
		for share in [0.05, 0.2, 0.4, 0.5, 0.65, 0.8, 0.95] {
			let t = first.duration * share
			let here = first.point(at: t)
			let speed = first.velocity(at: t)
			for end in [CGPoint(x: 1300, y: 200), CGPoint(x: 2600, y: 800), here, CGPoint(x: 310, y: 690)] {
				let next = FlightPath.retarget(from: here, velocity: speed, to: end, within: displays)
				#expect(next.point(at: 0) == here)
				let v = next.velocity(at: 0)
				#expect(abs(v.dx - speed.dx) < 1e-6 * max(1, abs(speed.dx)), "dx at \(share) to \(end)")
				#expect(abs(v.dy - speed.dy) < 1e-6 * max(1, abs(speed.dy)), "dy at \(share) to \(end)")
				#expect(distance(next.point(at: next.duration), end) < 1e-6)
				#expect(next.startSlope >= 0 && next.startSlope <= 3 + 1e-9)
				#expect(
					next.velocity(at: next.duration) == .zero
						|| hypot(
							next.velocity(at: next.duration).dx, next.velocity(at: next.duration).dy) < 1e-6
				)
			}
		}
	}

	@Test func retargetNeverJumpsBetweenFrames() {
		// At 120 Hz, no frame of the joined flight moves further than the fastest the flight ever goes.
		let displays = [Self.laptop]
		let first = FlightPath.between(CGPoint(x: 756, y: 16), CGPoint(x: 200, y: 800), within: displays)
		let switchAt = first.duration * 0.45
		let next = FlightPath.retarget(
			from: first.point(at: switchAt), velocity: first.velocity(at: switchAt), to: CGPoint(x: 1300, y: 600),
			within: displays)
		let frame = 1.0 / 120
		var points: [CGPoint] = []
		for t in stride(from: 0.0, to: switchAt, by: frame) { points.append(first.point(at: t)) }
		for t in stride(from: 0.0, through: next.duration, by: frame) { points.append(next.point(at: t)) }
		let steps = zip(points, points.dropFirst()).map { distance($0, $1) }
		let fastest = max(
			(0...200).map {
				hypot(
					first.velocity(at: first.duration * Double($0) / 200).dx,
					first.velocity(at: first.duration * Double($0) / 200).dy)
			}.max()!,
			(0...200).map {
				hypot(
					next.velocity(at: next.duration * Double($0) / 200).dx,
					next.velocity(at: next.duration * Double($0) / 200).dy)
			}.max()!)
		#expect(steps.max()! <= fastest * frame * 1.05)
	}

	@Test func retargetFromRestIsAnOrdinaryArc() {
		let a = FlightPath.retarget(
			from: CGPoint(x: 100, y: 500), velocity: .zero, to: CGPoint(x: 900, y: 500), within: [Self.laptop])
		let b = FlightPath.between(CGPoint(x: 100, y: 500), CGPoint(x: 900, y: 500), within: [Self.laptop])
		#expect(a == b)
	}

	// MARK: - 3.7 Reduce Motion

	@Test func reduceMotionGivesThePerchAndNoPath() {
		let (aim, side) = target(control: CGRect(x: 900, y: 300, width: 120, height: 30), in: Self.laptop)
		let moving = FlightPath.plan(to: aim, captionSide: side, displays: [Self.laptop])!
		let still = FlightPath.plan(to: aim, captionSide: side, displays: [Self.laptop], reduceMotion: true)!
		#expect(still.path == nil)
		#expect(moving.path != nil)
		#expect(still.perch == moving.perch)
	}

	@Test func displayHoldingPicksByCentreThenOverlapThenMain() {
		let setup = Self.displayCases.first { $0.name == "side by side" }!.displays
		#expect(FlightDisplay.holding(CGRect(x: 1600, y: 100, width: 10, height: 10), in: setup) == setup[1])
		#expect(FlightDisplay.holding(CGRect(x: 1400, y: 100, width: 300, height: 10), in: setup) == setup[1])
		#expect(FlightDisplay.holding(CGRect(x: 9000, y: 9000, width: 10, height: 10), in: setup) == setup[0])
		#expect(FlightDisplay.holding(.zero, in: []) == nil)
	}
}

// MARK: - GuideStage

@MainActor @Suite struct GuideStageTests {
	let display = CGRect(x: 0, y: 32, width: 1512, height: 880)

	private func makeStage() -> (GuideStage, FakeRing, FakeFlight) {
		let ring = FakeRing(display: display)
		let flight = FakeFlight()
		let stage = GuideStage(ring: ring, flight: flight)
		stage.isReducedMotion = { false }
		return (stage, ring, flight)
	}

	private let spec = RingSpec(
		frame: CGRect(x: 700, y: 400, width: 38, height: 22), caption: "FileVault switch", shape: .pill)

	@Test func showShowsTheRingThenFliesZenBesideIt() {
		let (stage, ring, flight) = makeStage()
		stage.show(spec)
		#expect(ring.calls == ["show FileVault switch"])
		let layout = ring.shownLayout!
		#expect(flight.calls == ["fly"])
		#expect(
			flight.lastTarget == FlightTarget(ring: layout.ringRect!, control: spec.frame, caption: layout.captionRect))
		#expect(flight.lastSide == .right)
		#expect(stage.shownFrame == layout.panelFrame)
	}

	@Test func moveReperchesOnlyPastFortyPoints() {
		let (stage, ring, flight) = makeStage()
		stage.show(spec)
		stage.move(to: spec.frame.offsetBy(dx: 0, dy: 30))
		#expect(flight.calls == ["fly"])
		stage.move(to: spec.frame.offsetBy(dx: 0, dy: 40))
		#expect(flight.calls == ["fly"])
		// 30 then 40 then 45 from where Zen perched: only the last is far enough.
		stage.move(to: spec.frame.offsetBy(dx: 27, dy: 36))
		#expect(flight.calls == ["fly", "retarget"])
		#expect(flight.lastTarget?.control == spec.frame.offsetBy(dx: 27, dy: 36))
		// Measured from the new perch now.
		stage.move(to: spec.frame.offsetBy(dx: 27, dy: 70))
		#expect(flight.calls == ["fly", "retarget"])
		#expect(ring.calls.filter { $0 == "move" }.count == 4)
	}

	@Test func hideHidesBothAndTheNextMoveBringsZenBack() {
		let (stage, ring, flight) = makeStage()
		stage.show(spec)
		stage.hide()
		#expect(ring.calls.last == "hide")
		#expect(flight.calls == ["fly", "hide"])
		stage.move(to: spec.frame.offsetBy(dx: 0, dy: 2))
		#expect(flight.calls == ["fly", "hide", "retarget"])
	}

	@Test func endEndsTheRingAndFliesHome() {
		let (stage, ring, flight) = makeStage()
		stage.show(spec)
		stage.end(.clicked)
		#expect(ring.calls.last == "end clicked")
		#expect(flight.calls == ["fly", "home"])
		#expect(stage.shownFrame == nil)
	}

	@Test func aNewRingWhileOneIsUpFliesFromWhereZenIs() {
		let (stage, _, flight) = makeStage()
		stage.show(spec)
		stage.end(.replaced)
		stage.show(RingSpec(frame: CGRect(x: 200, y: 700, width: 80, height: 24), caption: "Export", shape: .row))
		#expect(flight.calls == ["fly", "home", "fly"])
		#expect(flight.lastTarget?.control == CGRect(x: 200, y: 700, width: 80, height: 24))
	}

	@Test func offscreenArrowGetsZenBesideIt() {
		let (stage, ring, flight) = makeStage()
		stage.showOffscreen(
			edge: .bottom, windowFrame: CGRect(x: 300, y: 200, width: 800, height: 600), caption: "Scroll down a little"
		)
		#expect(ring.calls == ["offscreen bottom"])
		let layout = ring.shownLayout!
		#expect(flight.calls == ["retarget"])
		#expect(flight.lastTarget?.ring == layout.arrowRect)
		#expect(flight.lastSide == layout.captionSide)
	}

	@Test func theSameEdgeArrowAgainLeavesZenWhereItIs() {
		let (stage, _, flight) = makeStage()
		let window = CGRect(x: 300, y: 200, width: 800, height: 600)
		stage.showOffscreen(edge: .bottom, windowFrame: window, caption: "Scroll down a little")
		stage.showOffscreen(edge: .bottom, windowFrame: window, caption: "Scroll down a little")
		#expect(flight.calls == ["retarget"])
		stage.showOffscreen(edge: .top, windowFrame: window, caption: "Scroll up a little")
		#expect(flight.calls == ["retarget", "retarget"])
	}

	@Test func reduceMotionShowsJustTheRing() {
		let (stage, ring, flight) = makeStage()
		stage.isReducedMotion = { true }
		stage.show(spec)
		stage.move(to: spec.frame.offsetBy(dx: 0, dy: 200))
		stage.showOffscreen(
			edge: .top, windowFrame: CGRect(x: 300, y: 200, width: 800, height: 600), caption: "Scroll up a little")
		#expect(ring.calls == ["show FileVault switch", "move", "offscreen top"])
		#expect(flight.calls.isEmpty)
	}

	@Test func moveWithNothingShownDoesNotFly() {
		let (stage, ring, flight) = makeStage()
		stage.move(to: spec.frame)
		#expect(ring.calls == ["move"])
		#expect(flight.calls.isEmpty)
	}
}

@MainActor private final class FakeRing: GuideRing {
	let display: CGRect
	var calls: [String] = []
	var shownLayout: RingLayout?
	private var spec: RingSpec?

	init(display: CGRect) { self.display = display }

	var shownFrame: CGRect? { shownLayout?.panelFrame }

	func show(_ ring: RingSpec) {
		calls.append("show \(ring.caption)")
		spec = ring
		shownLayout = layout(ring)
	}

	func move(to frame: CGRect) {
		calls.append("move")
		guard var current = spec else { return }
		current.frame = frame
		spec = current
		shownLayout = layout(current)
	}

	func showOffscreen(edge: RingEdge, windowFrame: CGRect, caption: String) {
		calls.append("offscreen \(edge)")
		shownLayout = RingLayout.placeOffscreen(
			edge: edge, windowFrame: windowFrame, captionSize: CGSize(width: 180, height: 28), in: display)
	}

	func hide() {
		calls.append("hide")
		shownLayout = nil
	}

	func end(_ reason: RingEnding) {
		calls.append("end \(reason.rawValue)")
		shownLayout = nil
		spec = nil
	}

	private func layout(_ ring: RingSpec) -> RingLayout {
		RingLayout.place(
			controlFrame: ring.frame, shape: ring.shape, captionSize: CGSize(width: 160, height: 28), in: display)
	}
}

@MainActor private final class FakeFlight: GuideFlying {
	var calls: [String] = []
	var lastTarget: FlightTarget?
	var lastSide: RingCaptionSide?

	func fly(to target: FlightTarget, captionSide: RingCaptionSide?) {
		calls.append("fly")
		lastTarget = target
		lastSide = captionSide
	}

	func retarget(to target: FlightTarget, captionSide: RingCaptionSide?) {
		calls.append("retarget")
		lastTarget = target
		lastSide = captionSide
	}

	func hide() { calls.append("hide") }

	func flyHome(completion: (() -> Void)?) {
		calls.append("home")
		completion?()
	}
}

// MARK: - Preview frames (PIXELZEN_WRITE_FLIGHT_PREVIEWS=1)

@MainActor @Suite struct FlightPreviewTests {
	static let directory =
		"/private/tmp/claude-501/-Users-harshapalegar-pixelzen/b32f9285-2130-41a7-a57d-f3fc3475aabb/scratchpad/flight"

	@Test func writesFlightFrames() throws {
		guard ProcessInfo.processInfo.environment["PIXELZEN_WRITE_FLIGHT_PREVIEWS"] == "1" else { return }
		let size = CGSize(width: 960, height: 600)
		let display = FlightDisplay(
			frame: CGRect(origin: .zero, size: size), visibleFrame: CGRect(x: 0, y: 30, width: 960, height: 570),
			notch: CGRect(x: 400, y: 0, width: 160, height: 30), hasNotch: true, isMain: true)
		let scenes: [(String, CGRect, Bool)] = [
			("switch", CGRect(x: 640, y: 380, width: 38, height: 22), true),
			("button-left-edge", CGRect(x: 30, y: 250, width: 110, height: 30), false),
			("row-top-right", CGRect(x: 560, y: 60, width: 380, height: 28), false),
		]
		for (name, control, isSwitch) in scenes {
			let shape: RingShape = isSwitch ? .pill : name.hasPrefix("row") ? .row : .rounded(radius: 6)
			let caption = isSwitch ? "FileVault switch" : name.hasPrefix("row") ? "Privacy & Security" : "Export"
			let captionSize = RingRenderer.measureCaption(caption)
			let layout = RingLayout.place(
				controlFrame: control, shape: shape, captionSize: captionSize, in: display.visibleFrame)
			let aim = FlightTarget(ring: layout.ringRect!, control: control, caption: layout.captionRect)
			let plan = try #require(FlightPath.plan(to: aim, captionSide: layout.captionSide, displays: [display]))
			let path = try #require(plan.path)
			let flying = try #require(GuideSprite.image(perchedLooking: nil, scale: 2))
			let perched = try #require(GuideSprite.image(perchedLooking: plan.perch.arrowPoints, scale: 2))
			let arrow = try #require(
				GuideSprite.arrow(pointing: plan.perch.arrowPoints, size: FlightPath.arrowSize, scale: 2))

			// The whole flight as a trail of frames every 1/30 s, then Zen perched with its arrow.
			let trail = RingRenderer.renderImage(size: size, scale: 2) { context in
				Self.drawDesk(display: display, control: control, isSwitch: isSwitch, context: context, size: size)
				context.setStrokeColor(CGColor(srgbRed: 0.36, green: 0.8, blue: 0.98, alpha: 0.5))
				context.setLineWidth(1)
				context.setLineDash(phase: 0, lengths: [3, 3])
				let samples = path.samples(80)
				context.move(to: CGPoint(x: samples[0].x, y: size.height - samples[0].y))
				for point in samples.dropFirst() { context.addLine(to: CGPoint(x: point.x, y: size.height - point.y)) }
				context.strokePath()
				context.setLineDash(phase: 0, lengths: [])
				var t = 0.0
				while t < path.duration {
					let progress = CGFloat(t / path.duration)
					let scale =
						GuideFlight.notchScale + (1 - GuideFlight.notchScale)
						* min(1, progress / GuideFlight.emergeShare)
					let lean = max(-14, min(14, path.velocity(at: t).dx / 900 * 14))
					Self.drawSprite(
						flying, at: path.point(at: t), scale: scale, lean: lean, alpha: 0.35, context: context,
						height: size.height)
					t += 1.0 / 30
				}
				RingRenderer.drawHighlight(layout: layout, in: context, canvasRect: CGRect(origin: .zero, size: size))
				RingRenderer.drawCaption(
					caption, step: nil, layout: layout, in: context, canvasRect: CGRect(origin: .zero, size: size))
				Self.drawSprite(
					perched, at: plan.perch.centre, scale: 1, lean: 0, alpha: 1, context: context, height: size.height)
				context.draw(
					arrow, in: RingRenderer.localBottomLeft(plan.perch.arrowRect, in: CGRect(origin: .zero, size: size))
				)
			}
			#expect(
				RingPreview.writePNG(
					try #require(trail), to: URL(fileURLWithPath: "\(Self.directory)/\(name)-trail.png")))

			// Single frames at a quarter, half and three quarters of the way.
			for share in [0.25, 0.5, 0.75] {
				let t = path.duration * share
				let frame = RingRenderer.renderImage(size: size, scale: 2) { context in
					Self.drawDesk(display: display, control: control, isSwitch: isSwitch, context: context, size: size)
					RingRenderer.drawHighlight(
						layout: layout, in: context, canvasRect: CGRect(origin: .zero, size: size))
					RingRenderer.drawCaption(
						caption, step: nil, layout: layout, in: context, canvasRect: CGRect(origin: .zero, size: size))
					let scale =
						GuideFlight.notchScale + (1 - GuideFlight.notchScale)
						* min(1, CGFloat(share) / GuideFlight.emergeShare)
					let lean = max(-14, min(14, path.velocity(at: t).dx / 900 * 14))
					Self.drawSprite(
						flying, at: path.point(at: t), scale: scale, lean: lean, alpha: 1, context: context,
						height: size.height)
				}
				#expect(
					RingPreview.writePNG(
						try #require(frame),
						to: URL(fileURLWithPath: "\(Self.directory)/\(name)-\(Int(share * 100)).png")))
			}

			// Perched, zoomed in.
			let crop = plan.perch.spriteFrame.union(layout.panelFrame).insetBy(dx: -24, dy: -24)
			let zoom = RingRenderer.renderImage(size: crop.size, scale: 3) { context in
				context.translateBy(x: -crop.minX, y: -(size.height - crop.maxY))
				Self.drawDesk(display: display, control: control, isSwitch: isSwitch, context: context, size: size)
				RingRenderer.drawHighlight(layout: layout, in: context, canvasRect: CGRect(origin: .zero, size: size))
				RingRenderer.drawCaption(
					caption, step: nil, layout: layout, in: context, canvasRect: CGRect(origin: .zero, size: size))
				Self.drawSprite(
					perched, at: plan.perch.centre, scale: 1, lean: 0, alpha: 1, context: context, height: size.height)
				context.draw(
					arrow, in: RingRenderer.localBottomLeft(plan.perch.arrowRect, in: CGRect(origin: .zero, size: size))
				)
			}
			#expect(
				RingPreview.writePNG(
					try #require(zoom), to: URL(fileURLWithPath: "\(Self.directory)/\(name)-perched.png")))
		}
	}

	/// A light desktop with a window, the notch, and the control.
	private static func drawDesk(
		display: FlightDisplay, control: CGRect, isSwitch: Bool, context: CGContext, size: CGSize
	) {
		let canvas = CGRect(origin: .zero, size: size)
		context.setFillColor(CGColor(srgbRed: 0.93, green: 0.94, blue: 0.96, alpha: 1))
		context.fill(canvas)
		context.setFillColor(CGColor(srgbRed: 0.98, green: 0.98, blue: 0.98, alpha: 1))
		context.fill(CGRect(x: 0, y: size.height - 30, width: size.width, height: 30))
		let window = RingRenderer.localBottomLeft(CGRect(x: 20, y: 50, width: 920, height: 520), in: canvas)
		context.setFillColor(.white)
		context.addPath(CGPath(roundedRect: window, cornerWidth: 10, cornerHeight: 10, transform: nil))
		context.fillPath()
		context.setStrokeColor(CGColor(gray: 0, alpha: 0.12))
		context.addPath(CGPath(roundedRect: window, cornerWidth: 10, cornerHeight: 10, transform: nil))
		context.strokePath()
		let notch = RingRenderer.localBottomLeft(display.notch, in: canvas)
		context.setFillColor(.black)
		context.addPath(CGPath(roundedRect: notch, cornerWidth: 10, cornerHeight: 10, transform: nil))
		context.fillPath()
		context.fill(notch.insetBy(dx: 0, dy: 0).offsetBy(dx: 0, dy: 10).intersection(notch))
		let local = RingRenderer.localBottomLeft(control, in: canvas)
		if isSwitch {
			context.setFillColor(CGColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1))
			context.addPath(
				CGPath(
					roundedRect: local, cornerWidth: local.height / 2, cornerHeight: local.height / 2, transform: nil))
			context.fillPath()
			context.setFillColor(.white)
			context.fillEllipse(
				in: CGRect(
					x: local.maxX - local.height + 2, y: local.minY + 2, width: local.height - 4,
					height: local.height - 4))
		} else {
			context.setFillColor(CGColor(gray: 0.9, alpha: 1))
			context.addPath(CGPath(roundedRect: local, cornerWidth: 6, cornerHeight: 6, transform: nil))
			context.fillPath()
		}
	}

	private static func drawSprite(
		_ image: CGImage, at centre: CGPoint, scale: CGFloat, lean: CGFloat, alpha: CGFloat, context: CGContext,
		height: CGFloat
	) {
		let box = FlightPath.spriteSize * 1.25
		context.saveGState()
		context.setAlpha(alpha * min(1, 0.2 + scale))
		context.translateBy(x: centre.x, y: height - centre.y)
		context.rotate(by: -lean * .pi / 180)
		context.scaleBy(x: scale, y: scale)
		context.draw(image, in: CGRect(x: -box / 2, y: -box / 2, width: box, height: box))
		context.restoreGState()
	}
}

/// Deterministic splitmix64, as in the ring layout tests.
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
