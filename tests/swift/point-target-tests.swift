import AppKit
import ApplicationServices
import Testing

@testable import PixelZen

@Suite struct PointTargetTests {
	private let frame = CGRect(x: 80, y: 20, width: 60, height: 30)
	private let window = AXUIElementCreateSystemWide()

	private func listing(_ label: String, frame: CGRect) -> UIElements.Listing {
		var list = UIElements.Listing()
		list.elements = [
			UIElements.Element(
				ref: AXUIElementCreateSystemWide(), kind: "switch", label: label, value: nil,
				frame: frame, place: .app, isVisible: true)
		]
		return list
	}

	@Test func latestNumberFindsTheCurrentFrame() throws {
		var lists = ControlLists()
		let latest = lists.add(listing("FileVault", frame: .zero), app: .current, window: window)
		let target = try PointTarget.resolve(
			.element(latest.first), caption: "FileVault", lists: lists, mapping: nil, displays: [],
			hasAccessibility: true,
			currentLabel: { _ in
				Issue.record("The newest list should keep the reference it just listed.")
				return nil
			},
			isPrivateElement: { _ in false },
			read: { anchor, _ in
				#expect(CFEqual(anchor.ref, latest.listing.elements[0].ref))
				#expect(anchor.label == "FileVault")
				return PointTarget.Geometry(frame: frame)
			})
		#expect(target.geometry.frame == frame)
		#expect(target.answer == "Pointing at \"FileVault\" (switch) in \(target.app).")
		#expect(
			target.logLine == "guide: point element \(latest.first) \"FileVault\" switch in \(target.app) (display 1)")
	}

	@Test func olderNumberStaysWithItsOriginalControlAndChecksItsLabel() throws {
		var lists = ControlLists()
		let old = lists.add(listing("FileVault", frame: .zero), app: .current, window: window)
		let latest = lists.add(listing("Wi-Fi", frame: .zero), app: .current, window: window)
		#expect(latest.first != old.first)
		let target = try PointTarget.resolve(
			.element(old.first), caption: "FileVault", lists: lists, mapping: nil, displays: [], hasAccessibility: true,
			currentLabel: { $0.label }, isPrivateElement: { _ in false },
			read: { _, _ in PointTarget.Geometry(frame: frame) })
		#expect(target.label == "FileVault")
		#expect(target.geometry.frame == frame)
		let error = #expect(throws: ControlError.self) {
			try PointTarget.resolve(
				.element(old.first), caption: "FileVault", lists: lists, mapping: nil, displays: [],
				hasAccessibility: true,
				currentLabel: { _ in "Other" },
				isPrivateElement: { _ in false },
				read: { _, _ in
					Issue.record("A recycled control should be refused before reading its geometry.")
					return nil
				})
		}
		#expect(error?.message.contains("Call ui_elements again.") == true)
	}

	@Test func unknownOrGoneControlsLeaveNothingToShow() {
		var lists = ControlLists()
		let list = lists.add(listing("FileVault", frame: frame), app: .current, window: window)
		let unknown = #expect(throws: ControlError.self) {
			try PointTarget.resolve(
				.element(list.first + 1), caption: "FileVault", lists: lists, mapping: nil, displays: [],
				hasAccessibility: true,
				read: { _, _ in
					Issue.record("An unknown number must never resolve to a ring.")
					return nil
				})
		}
		#expect(unknown?.message.contains("list again") == true)
		let gone = #expect(throws: ControlError.self) {
			try PointTarget.resolve(
				.element(list.first), caption: "FileVault", lists: lists, mapping: nil, displays: [],
				hasAccessibility: true, isPrivateElement: { _ in false }, read: { _, _ in nil })
		}
		#expect(gone?.message == "That control is gone; list again")
	}

	@Test func latestNumberChecksLivePasswordAncestryBeforePointing() {
		var lists = ControlLists()
		let latest = lists.add(listing("Reused control", frame: frame), app: .current, window: window)
		let error = #expect(throws: ControlError.self) {
			try PointTarget.resolve(
				.element(latest.first), caption: "Control", lists: lists, mapping: nil, displays: [],
				hasAccessibility: true, isPrivateElement: { _ in true },
				read: { _, _ in
					Issue.record("A password descendant must never resolve to a ring")
					return nil
				})
		}
		#expect(error?.message == "Zen doesn't point into password fields.")
	}

	@Test func exactlyOneTargetIsRequired() throws {
		let both = #expect(throws: ControlError.self) {
			try PointTarget.Selection(element: 3, coordinate: [1, 2])
		}
		#expect(both?.message.contains("not both") == true)
		let neither = #expect(throws: ControlError.self) {
			try PointTarget.Selection(element: nil, coordinate: nil)
		}
		#expect(neither?.message.contains("needs either element or coordinate") == true)
		#expect(try PointTarget.Selection(element: 3, coordinate: nil) == .element(3))
		#expect(try PointTarget.Selection(element: nil, coordinate: [1, 2]) == .coordinate(x: 1, y: 2))
	}

	@Test func screenshotPixelsMapToTheRightDisplayAndBecomeATrackedAXControl() throws {
		let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
		let layouts: [(name: String, frame: CGRect, scale: CGFloat, point: CGPoint)] = [
			("side by side", CGRect(x: 1440, y: 0, width: 1000, height: 800), 2, CGPoint(x: 1543.5, y: 52.5)),
			("stacked", CGRect(x: 300, y: -800, width: 1000, height: 800), 2, CGPoint(x: 403.5, y: -747.5)),
			(
				"negative origin left", CGRect(x: -1000, y: -80, width: 1000, height: 800), 2,
				CGPoint(x: -896.5, y: -27.5)
			),
			("mixed scale", CGRect(x: 1440, y: 140, width: 1000, height: 800), 2, CGPoint(x: 1543.5, y: 192.5)),
		]
		for layout in layouts {
			let mapping = ScreenMapping(frame: layout.frame, scale: layout.scale, displayName: "Second")
			let point = try PointTarget.screenPoint(x: 207, y: 105, mapping: mapping)
			#expect(point == layout.point, "\(layout.name)")
			let target = try PointTarget.resolve(
				.coordinate(x: 207, y: 105), caption: "FileVault", lists: ControlLists(), mapping: mapping,
				displays: [primary, layout.frame], hasAccessibility: true,
				read: { _, displays in
					PointTarget.Geometry(
						frame: CGRect(origin: point, size: CGSize(width: 40, height: 30)), displays: displays)
				},
				hit: {
					#expect($0 == layout.point)
					return PointTarget.Anchor(
						ref: window, window: nil, label: "FileVault", kind: "switch", app: "System Settings")
				})
			#expect(target.geometry.display == 2, "\(layout.name)")
			#expect(target.anchor.map { CFEqual($0.ref, window) } == true)
			#expect(target.refresh?() == target.geometry)
		}
	}

	@Test func offscreenTargetsShowTheWindowEdgeAboveOrBelow() {
		let view = CGRect(x: 30, y: 30, width: 400, height: 500)
		let below = PointTarget.Geometry(frame: CGRect(x: 100, y: 600, width: 40, height: 20), visibleArea: view)
		let above = PointTarget.Geometry(frame: CGRect(x: 100, y: 0, width: 40, height: 20), visibleArea: view)
		#expect(below.placement == .offscreen(edge: .bottom, windowFrame: view))
		#expect(above.placement == .offscreen(edge: .top, windowFrame: view))
		#expect(PointTarget.scrollCaption(.bottom) == "Scroll down a little")
		#expect(PointTarget.scrollCaption(.top) == "Scroll up a little")
	}

	@Test func aFourPointTargetGetsACenteredTwentyFourPointRing() {
		let tiny = PointTarget.Geometry(frame: CGRect(x: 50, y: 100, width: 4, height: 4))
		#expect(tiny.ringFrame == CGRect(x: 40, y: 90, width: 24, height: 24))
	}

	@Test func aLongCaptionEndsAtAWordWithAnEllipsis() {
		let leading = "Use the FileVault switch on the Privacy and Security pane"
		let long = leading + " under Security"
		let caption = PointTarget.shortenedCaption(long)
		#expect(caption == leading + "…")
		#expect(caption.count <= 60)
		let emoji = "🙋🏽‍♀️"
		#expect(PointTarget.shortenedCaption(String(repeating: emoji, count: 60)).count == 60)
		#expect(
			PointTarget.shortenedCaption(String(repeating: emoji, count: 61)) == String(repeating: emoji, count: 59)
				+ "…")
	}

	@Test func theActionDecoderAcceptsPointAtAndAnOlderAction() throws {
		let point = try JSONDecoder().decode(
			ControlAction.self,
			from: Data(
				#"{"name":"point_at","element":12,"caption":"FileVault","say":"It's here","step":{"index":2,"total":3}}"#
					.utf8))
		#expect(point.name == .pointAt)
		#expect(!point.name.isAct && !point.name.sendsEvents)
		#expect(point.element == 12)
		#expect(point.caption == "FileVault")
		#expect(point.say == "It's here")
		#expect(point.step?.index == 2 && point.step?.total == 3)
		let press = try JSONDecoder().decode(ControlAction.self, from: Data(#"{"name":"press","element":12}"#.utf8))
		#expect(press.name == .press && press.element == 12 && press.caption == nil && press.step == nil)
	}
}
