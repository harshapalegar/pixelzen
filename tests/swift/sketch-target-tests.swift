import AppKit
import ApplicationServices
import Testing

@testable import PixelZen

@Suite struct SketchTargetTests {
	private let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
	private let window = AXUIElementCreateSystemWide()

	private func listing(_ items: [(label: String, kind: String, frame: CGRect)]) -> UIElements.Listing {
		var list = UIElements.Listing()
		list.elements = items.map { item in
			UIElements.Element(
				ref: AXUIElementCreateSystemWide(), kind: item.kind, label: item.label, value: nil,
				frame: item.frame, place: .app, isVisible: true)
		}
		return list
	}

	@Test func decodesSketchControlActionAndAllowsInReadOnlyTrust() throws {
		let json = """
			{
				"name": "sketch",
				"caption": "Colour pipeline",
				"add": true,
				"shapes": [
					{"shape": "circle", "target": {"element": 12}, "say": 0},
					{"shape": "arrow", "target": {"element": 12}, "to": {"element": 31}, "say": 1},
					{"shape": "label", "target": {"coordinate": [400, 220]}, "text": "Colour wheels", "say": 1},
					{"shape": "bracket", "target": {"region": [10, 20, 120, 300]}, "say": 2},
					{"shape": "number", "target": {"element": 12}, "n": 1},
					{"shape": "card", "target": {"element": 31}, "title": "Nodes", "body": "Left to right"},
					{"shape": "path", "points": [[10, 20], [50, 60]]}
				]
			}
			"""
		let action = try JSONDecoder().decode(ControlAction.self, from: Data(json.utf8))
		#expect(action.name == .sketch)
		#expect(!action.name.isOnScreen)
		#expect(!action.name.isAct)
		#expect(action.caption == "Colour pipeline")
		#expect(action.add == true)
		#expect(action.shapes?.count == 7)
		#expect(action.shapes?[1].to?.element == 31)
		#expect(action.shapes?[3].target?.region == [10, 20, 120, 300])

		var readOnly = TrustSettings()
		readOnly.level = .readOnly
		#expect(TrustPolicy.decide(tool: "mcp__zen__sketch", input: "pay now", settings: readOnly) == .allow)
		var risky = TrustSettings()
		risky.level = .askForRisky
		risky.custom = ["Inspector"]
		#expect(TrustPolicy.decide(tool: "mcp__zen__sketch", input: "Inspector", settings: risky) == .allow)
	}

	@Test func selectionRequiresExactlyOneTargetKind() throws {
		let none = #expect(throws: ControlError.self) {
			try SketchTarget.Selection(from: SketchInput.Target())
		}
		#expect(none?.message.contains("needs one of") == true)

		let both = #expect(throws: ControlError.self) {
			try SketchTarget.Selection(from: SketchInput.Target(element: 1, coordinate: [10, 20]))
		}
		#expect(both?.message.contains("only one of") == true)

		let zeroWidth = #expect(throws: ControlError.self) {
			try SketchTarget.Selection(from: SketchInput.Target(region: [10, 20, 0, 50]))
		}
		#expect(zeroWidth?.message.contains("positive width and height") == true)

		#expect(try SketchTarget.Selection(from: SketchInput.Target(element: 4)) == .element(4))
		#expect(try SketchTarget.Selection(from: SketchInput.Target(coordinate: [5, 6])) == .coordinate(x: 5, y: 6))
		#expect(
			try SketchTarget.Selection(from: SketchInput.Target(region: [1, 2, 30, 40]))
				== .region(x: 1, y: 2, width: 30, height: 40))
	}

	@Test func unknownElementReturnsListAgainErrorWithoutGuessing() {
		var lists = ControlLists()
		let list = lists.add(
			listing([("Inspector", "button", CGRect(x: 100, y: 100, width: 80, height: 30))]),
			app: .current, window: window)
		let error = #expect(throws: ControlError.self) {
			try SketchTarget.resolve(
				shapes: [SketchInput.Shape(shape: "circle", target: .init(element: list.first + 99))],
				caption: nil, add: false, lists: lists, mapping: nil, displays: [primary], hasAccessibility: true,
				read: { _, _ in
					Issue.record("Unknown element should fail before reading geometry.")
					return nil
				})
		}
		#expect(error?.message.contains("list again") == true)
	}

	@Test func refusesPasswordFieldsAndNeverLookAtRegions() {
		var lists = ControlLists()
		let list = lists.add(
			listing([("Secret", "text field", CGRect(x: 100, y: 100, width: 120, height: 24))]),
			app: .current, window: window)

		let passwordError = #expect(throws: ControlError.self) {
			try SketchTarget.resolve(
				shapes: [SketchInput.Shape(shape: "box", target: .init(element: list.first))],
				caption: nil, add: false, lists: lists, mapping: nil, displays: [primary], hasAccessibility: true,
				isPrivateElement: { _ in true },
				read: { _, _ in PointTarget.Geometry(frame: CGRect(x: 100, y: 100, width: 120, height: 24)) })
		}
		#expect(passwordError?.message.contains("password") == true)

		let mapping = ScreenMapping(frame: primary, scale: 0.5, displayName: "Built-in")
		let blockedError = #expect(throws: ControlError.self) {
			try SketchTarget.resolve(
				shapes: [SketchInput.Shape(shape: "box", target: .init(region: [50, 50, 100, 80]))],
				caption: nil, add: false, lists: lists, mapping: mapping, displays: [primary], hasAccessibility: false,
				windowAt: { _ in throw ControlError(message: "PixelZen is set never to look at 1Password.") })
		}
		#expect(blockedError?.message.contains("never to look at 1Password") == true)
	}

	@Test func mapsCoordinatesAndRegionsByScreenshotScaleAcrossDisplays() throws {
		let sideDisplay = CGRect(x: 1440, y: 0, width: 2000, height: 1000)
		let mapping = ScreenMapping(frame: sideDisplay, scale: 0.5, displayName: "External")
		let point = try SketchTarget.screenPoint(x: 100, y: 50, mapping: mapping)
		#expect(point == CGPoint(x: 1640, y: 100))

		let rect = try SketchTarget.screenRect(x: 100, y: 50, width: 200, height: 100, mapping: mapping)
		#expect(rect == CGRect(x: 1640, y: 100, width: 400, height: 200))

		let outOfBounds = #expect(throws: ControlError.self) {
			try SketchTarget.screenRect(x: 950, y: 0, width: 100, height: 100, mapping: mapping)
		}
		#expect(outOfBounds?.message.contains("outside the latest screenshot") == true)

		let missingMapping = #expect(throws: ControlError.self) {
			try SketchTarget.screenPoint(x: 10, y: 10, mapping: nil)
		}
		#expect(missingMapping?.message.contains("Take a screenshot") == true)
	}

	@Test func resolvesMultipleShapesWithAvoidSpecificAccessibilityLabelsAndSummary() throws {
		let inspectorFrame = CGRect(x: 200, y: 200, width: 100, height: 40)
		let timelineFrame = CGRect(x: 600, y: 400, width: 140, height: 40)
		var lists = ControlLists()
		let list = lists.add(
			listing([
				("Inspector", "button", inspectorFrame),
				("Timeline", "button", timelineFrame),
			]),
			app: .current, window: window)

		let framesByLabel = ["Inspector": inspectorFrame, "Timeline": timelineFrame]
		let sketch = try SketchTarget.resolve(
			shapes: [
				SketchInput.Shape(shape: "circle", target: .init(element: list.first), say: 0),
				SketchInput.Shape(
					shape: "arrow", from: .init(element: list.first), to: .init(element: list.first + 1), say: 1),
				SketchInput.Shape(
					shape: "label", target: .init(element: list.first + 1), text: "Colour wheels", say: 1),
			],
			caption: "How a grade flows",
			add: false,
			lists: lists,
			mapping: nil,
			displays: [primary],
			hasAccessibility: true,
			seedBase: 42,
			isPrivateElement: { _ in false },
			read: { anchor, displays in
				guard let frame = framesByLabel[anchor.label] else { return nil }
				return PointTarget.Geometry(frame: frame, displays: displays)
			})

		#expect(sketch.shapes.count == 3)
		#expect(sketch.shapes[0].drawing.accessibilityLabel == "Circle around Inspector")
		#expect(sketch.shapes[1].drawing.accessibilityLabel == "Arrow from Inspector to Timeline")
		#expect(sketch.shapes[2].drawing.accessibilityLabel == "Label \"Colour wheels\" on Timeline")
		#expect(
			sketch.answer
				== "Drew 3 shapes: circle around \"Inspector\", arrow from \"Inspector\" to \"Timeline\", label \"Colour wheels\"."
		)
		#expect(
			sketch.logLine
				== "sketch: drew 3 shapes (circle around \"Inspector\", arrow from \"Inspector\" to \"Timeline\", label \"Colour wheels\")"
		)
		#expect(sketch.shapes[0].say == 0)
		#expect(sketch.shapes[1].say == 1)
		#expect(sketch.shapes[2].say == 1)
		#expect(sketch.shapes.allSatisfy { !$0.drawing.strokes.isEmpty })
	}

	@Test func resolvesPathAndRegionWithoutAccessibility() throws {
		let mapping = ScreenMapping(frame: primary, scale: 1, displayName: "Built-in")
		let win = RingWindow(id: 77, pid: 100, frame: CGRect(x: 0, y: 0, width: 1000, height: 800), layer: 0)
		let sketch = try SketchTarget.resolve(
			shapes: [
				SketchInput.Shape(shape: "highlight", target: .init(region: [100, 120, 200, 32]), say: 0),
				SketchInput.Shape(shape: "path", points: [[150, 200], [250, 280], [350, 260]], say: 1),
			],
			caption: nil,
			add: false,
			lists: ControlLists(),
			mapping: mapping,
			displays: [primary],
			hasAccessibility: false,
			seedBase: 7,
			windowAt: { _ in ("Preview", win) })

		#expect(sketch.shapes.count == 2)
		#expect(sketch.shapes[0].colour == .sun)
		#expect(sketch.shapes[0].target.frame == CGRect(x: 100, y: 120, width: 200, height: 32))
		if case .path(let points) = sketch.shapes[1].shape {
			#expect(points == [CGPoint(x: 150, y: 200), CGPoint(x: 250, y: 280), CGPoint(x: 350, y: 260)])
		} else {
			Issue.record("Expected path shape")
		}
	}
}
