import AppKit
import Testing

@testable import PixelZen

@MainActor @Suite struct PointSessionTests {
	private final class Display: RingDisplay {
		var shownFrame: CGRect?
		var changes: [String] = []
		var endings: [RingEnding] = []

		func show(_ spec: RingSpec) {
			shownFrame = spec.frame
			changes.append("show")
		}

		func move(to frame: CGRect) {
			shownFrame = frame
			changes.append("move")
		}

		func showOffscreen(edge: RingEdge, windowFrame: CGRect, caption: String) {
			shownFrame = windowFrame
			changes.append("arrow")
		}

		func hide() { shownFrame = nil }

		func end(_ reason: RingEnding) {
			shownFrame = nil
			changes.append("end")
			endings.append(reason)
		}
	}

	private static let frame = CGRect(x: 10, y: 20, width: 12, height: 12)

	private func target(geometry: PointTarget.Geometry = .init(frame: PointSessionTests.frame), say: String? = nil)
		-> PointTarget
	{
		PointTarget(
			selection: .element(12), geometry: geometry, anchor: nil, label: "FileVault", kind: "switch",
			app: "System Settings", caption: "FileVault", say: say, step: nil, refresh: nil)
	}

	@Test(arguments: [RingEnding.clicked, .escape, .thanks, .gone, .moved, .timeout, .replaced])
	func eachEndingIsReportedOnce(_ reason: RingEnding) {
		let display = Display()
		let session = PointSession(display: display)
		let target = target()
		session.show(target, at: 100)
		#expect(display.shownFrame == target.geometry.ringFrame)
		#expect(session.receive(.utterance("Thanks, now open Notes")) == nil)
		#expect(session.receive(.sample(target.geometry, at: 159.99)) == nil)
		switch reason {
		case .clicked:
			#expect(session.receive(.click(CGPoint(x: 11, y: 21))) == reason)
		case .escape:
			#expect(session.receive(.escape) == reason)
		case .thanks:
			#expect(session.receive(.utterance("  GOT IT!  ")) == reason)
		case .gone:
			#expect(session.receive(.sample(nil, at: 160)) == reason)
		case .moved:
			#expect(session.receive(.tracking(.patchLost, at: 160)) == reason)
		case .timeout:
			#expect(session.receive(.sample(target.geometry, at: 160)) == reason)
		case .replaced:
			session.show(target, at: 160)
			#expect(display.changes == ["show", "end", "show"])
			#expect(display.endings == [.replaced])
			#expect(display.shownFrame == target.geometry.ringFrame)
			return
		case .menuClosed:
			Issue.record("Menu endings are part of the menus package.")
		}
		#expect(display.shownFrame == nil)
		#expect(session.receive(.escape) == nil)
		#expect(session.receive(.newRequest) == nil)
		#expect(session.receive(.sample(nil, at: 170)) == nil)
		#expect(display.endings == [reason])
		#expect(display.changes == ["show", "end"])
	}

	@Test(arguments: ["thanks", "got it", "ok"])
	func anAcknowledgementEndsTheRing(_ text: String) {
		let display = Display()
		let session = PointSession(display: display)
		session.show(target(), at: 100)
		#expect(session.receive(.utterance(text)) == .thanks)
		#expect(session.receive(.utterance(text)) == nil)
		#expect(display.endings == [.thanks])
	}

	@Test func clicksUseTheActualFrameAndFollowItsMoves() {
		let display = Display()
		let session = PointSession(display: display)
		session.show(target(), at: 100)
		#expect(session.receive(.click(CGPoint(x: 5, y: 22))) == nil)  // Inside the ring, outside the control.
		let moving = PointTarget.Geometry(frame: Self.frame.offsetBy(dx: 80, dy: 30))
		#expect(session.receive(.sample(moving, at: 120)) == nil)
		#expect(display.shownFrame == moving.ringFrame)
		#expect(session.receive(.click(CGPoint(x: 11, y: 21))) == nil)  // Inside where the control used to be.
		#expect(session.receive(.click(CGPoint(x: 91, y: 51))) == .clicked)
		#expect(display.endings == [.clicked])
		#expect(display.changes == ["show", "move", "end"])
	}

	@Test func movementRestartsTheIdleTimeout() {
		let display = Display()
		let session = PointSession(display: display)
		session.show(target(), at: 100)
		let moved = PointTarget.Geometry(frame: Self.frame.offsetBy(dx: 80, dy: 30))
		#expect(session.receive(.sample(moved, at: 159)) == nil)
		#expect(session.receive(.sample(moved, at: 218.99)) == nil)
		#expect(session.receive(.sample(moved, at: 219)) == .timeout)
		#expect(display.endings == [.timeout])
	}

	@Test func whenAnOffscreenControlReturnsTheArrowBecomesARing() {
		let display = Display()
		let session = PointSession(display: display)
		let viewport = CGRect(x: 0, y: 40, width: 200, height: 200)
		let offscreen = PointTarget.Geometry(frame: Self.frame, visibleArea: viewport)
		session.show(target(geometry: offscreen), at: 100)
		#expect(session.receive(.click(CGPoint(x: 11, y: 21))) == nil)
		let onscreen = PointTarget.Geometry(frame: Self.frame.offsetBy(dx: 0, dy: 60), visibleArea: viewport)
		session.receive(.sample(onscreen, at: 110))
		#expect(display.changes == ["arrow", "show"])
		#expect(display.shownFrame == onscreen.ringFrame)
	}

	@Test func onlyTheForegroundRequestPlaysItsOptionalCue() {
		let session = PointSession(display: Display())
		var spoken: [String] = []
		session.onSay = { spoken.append($0) }
		let target = target(say: "It's the FileVault switch.")
		session.show(target, speaks: false, at: 100)
		session.show(target, at: 120)
		#expect(spoken == ["It's the FileVault switch."])
	}
}
