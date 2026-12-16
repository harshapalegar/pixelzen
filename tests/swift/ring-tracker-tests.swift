import AppKit
import ApplicationServices
import Testing

@testable import PixelZen

@Suite struct RingWindowTests {
	@Test func sameAppWindowCoversTheRingAndUncoveringRestoresIt() {
		let frame = CGRect(x: 35, y: 50, width: 80, height: 35)
		let geometry = PointTarget.Geometry(frame: frame)
		let state = TrackDecision(geometry: geometry)
		let target = RingWindow(id: 10, pid: 42, frame: frame.insetBy(dx: -10, dy: -10), layer: 0)
		let cover = RingWindow(id: 12, pid: target.pid, frame: target.frame, layer: 0)
		let covered = RingWindow.reading(geometry, windowID: target.id, pid: target.pid, windows: [cover, target])
		let hidden = TrackDecision.next(state, covered)
		#expect(hidden.action == .hide(.covered))
		let uncovered = RingWindow.reading(geometry, windowID: target.id, pid: target.pid, windows: [target, cover])
		#expect(TrackDecision.next(hidden.state, uncovered).action == .move(geometry))
	}

	@Test func theDockAndTheMenuBarNeverCoverTheRing() {
		let frame = CGRect(x: 35, y: 50, width: 80, height: 35)
		let geometry = PointTarget.Geometry(frame: frame)
		let target = RingWindow(id: 10, pid: 42, frame: frame.insetBy(dx: -10, dy: -10), layer: 0)
		let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
		let dock = RingWindow(id: 20, pid: 7, frame: screen, layer: RingWindow.dockLevel, owner: "Dock")
		let menuBar = RingWindow(id: 21, pid: 8, frame: screen, layer: 24, owner: "Window Server")
		let panel = RingWindow(id: 22, pid: 9, frame: screen, layer: 3)
		let reading = RingWindow.reading(
			geometry, windowID: target.id, pid: target.pid, windows: [menuBar, dock, target])
		#expect(TrackDecision.next(TrackDecision(geometry: geometry), reading).action == .stay)
		let underPanel = RingWindow.reading(
			geometry, windowID: target.id, pid: target.pid, windows: [dock, panel, target])
		#expect(TrackDecision.next(TrackDecision(geometry: geometry), underPanel).action == .hide(.covered))
	}

	@Test func aPointOnTheScreenBelongsToTheAppWindowNotTheDock() {
		let screen = CGRect(x: 0, y: 0, width: 1470, height: 956)
		let dock = RingWindow(id: 20, pid: 7, frame: screen, layer: RingWindow.dockLevel, owner: "Dock")
		let menuBar = RingWindow(id: 21, pid: 8, frame: screen, layer: 24, owner: "Window Server")
		let canvas = RingWindow(id: 30, pid: 42, frame: CGRect(x: 300, y: 200, width: 700, height: 528), layer: 0)
		let point = CGPoint(x: 550, y: 448)
		#expect(PointTarget.window(at: point, in: [menuBar, dock, canvas])?.id == canvas.id)
		#expect(PointTarget.window(at: CGPoint(x: 50, y: 900), in: [menuBar, dock, canvas]) == nil)
	}

	@Test func aClickInAnOverlappingWindowCannotEndTheRing() {
		#expect(!RingWindow.acceptsClick(target: 10, clicked: 12))
		#expect(!RingWindow.acceptsClick(target: 10, clicked: nil))
		#expect(!RingWindow.acceptsClick(target: nil, clicked: nil))
		#expect(RingWindow.acceptsClick(target: 10, clicked: 10))
	}
}

@Suite struct TrackDecisionTests {
	private let window = CGRect(x: 0, y: 0, width: 200, height: 300)
	private let frame = CGRect(x: 40, y: 80, width: 30, height: 20)
	private var geometry: PointTarget.Geometry { .init(frame: frame, visibleArea: window) }
	private var initial: TrackDecision { .init(geometry: geometry) }

	@Test func stationaryReadingsStay() {
		var state = initial
		for _ in 0..<100 {
			let next = TrackDecision.next(state, .frame(geometry))
			#expect(next.action == .stay)
			state = next.state
		}
	}

	@Test func scrollingMovesTheRing() {
		let shifted = PointTarget.Geometry(frame: frame.offsetBy(dx: 0, dy: -40), visibleArea: window)
		#expect(TrackDecision.next(initial, .frame(shifted)).action == .move(shifted))
	}

	@Test func offscreenUsesTheRightEdgeAndAFrameReturningMovesBack() {
		let outside = PointTarget.Geometry(frame: frame.offsetBy(dx: 200, dy: 0), visibleArea: window)
		#expect(outside.placement == .offscreen(edge: .right, windowFrame: window))
		let next = TrackDecision.next(initial, .frame(outside))
		#expect(next.action == .move(outside))
		#expect(TrackDecision.next(next.state, .frame(geometry)).action == .move(geometry))
	}

	@Test func aCoveredControlHidesUntilItIsOnTopAgain() {
		let next = TrackDecision.next(initial, .frame(geometry, covered: true))
		#expect(next.action == .hide(.covered))
		#expect(TrackDecision.next(next.state, .frame(geometry, covered: true)).action == .stay)
		#expect(TrackDecision.next(next.state, .frame(geometry)).action == .move(geometry))
	}

	@Test func aMinimizedWindowOrWindowOnAnotherSpaceBecomesVisibleAgain() {
		let next = TrackDecision.next(initial, .unavailable)
		#expect(next.action == .hide(.space))
		#expect(TrackDecision.next(next.state, .frame(geometry)).action == .move(geometry))
	}

	@Test func onlyThreeConsecutiveFailuresEndTheRing() {
		let one = TrackDecision.next(initial, .failed)
		let two = TrackDecision.next(one.state, .failed)
		let three = TrackDecision.next(two.state, .failed)
		#expect(one.action == .stay)
		#expect(two.action == .stay)
		#expect(three.action == .end(.gone))
		let recovered = TrackDecision.next(two.state, .frame(geometry))
		#expect(TrackDecision.next(recovered.state, .failed).action == .stay)
	}

	@Test func destructionEndsImmediately() {
		#expect(TrackDecision.next(initial, .destroyed).action == .end(.gone))
	}

	@Test func displayChangeRequestsAReadAndRefreshesTheLayout() {
		let next = TrackDecision.next(initial, .displayChanged)
		#expect(next.action == .reread)
		#expect(TrackDecision.next(next.state, .frame(geometry)).action == .move(geometry))
	}

	@Test func aClosedMenuEndsImmediately() {
		#expect(TrackDecision.next(initial, .menuClosed).action == .end(.menuClosed))
	}
}

@MainActor @Suite struct RingTrackerTests {
	private final class Display: RingDisplay {
		var shownFrame: CGRect?
		var spec: RingSpec?
		var endings: [RingEnding] = []

		func show(_ ring: RingSpec) {
			spec = ring
			shownFrame = ring.frame
		}
		func move(to frame: CGRect) { shownFrame = frame }
		func showOffscreen(edge: RingEdge, windowFrame: CGRect, caption: String) { shownFrame = windowFrame }
		func hide() { shownFrame = nil }

		func end(_ reason: RingEnding) {
			shownFrame = nil
			endings.append(reason)
		}
	}

	@Test func pointSessionHidesAndRestoresAnUnmovedMenuItem() {
		let display = Display()
		let session = PointSession(display: display)
		let geometry = PointTarget.Geometry(frame: CGRect(x: 20, y: 30, width: 80, height: 30))
		let anchor = PointTarget.Anchor(
			ref: AXUIElementCreateSystemWide(), window: nil, label: "New Folder", kind: "menu item",
			app: "Finder", isInMenu: true)
		let target = PointTarget(
			selection: .element(1), geometry: geometry, anchor: anchor, label: anchor.label, kind: anchor.kind,
			app: anchor.app, caption: anchor.label, say: nil, step: nil, refresh: nil, shortcut: "⇧⌘N")
		#expect(target.answer.hasSuffix("Shortcut: ⇧⌘N."))
		session.show(target, at: 0)
		#expect(display.spec?.isInMenu == true)
		session.receive(.tracking(.frame(geometry, covered: true), at: 1))
		#expect(display.shownFrame == nil)
		#expect(session.receive(.click(CGPoint(x: 30, y: 40))) == nil)
		session.receive(.tracking(.frame(geometry), at: 2))
		#expect(display.shownFrame == geometry.ringFrame)
		#expect(session.receive(.tracking(.menuClosed, at: 3)) == .menuClosed)
		#expect(display.endings == [.menuClosed])
	}

	@Test func teardownStopsTheTimerAndDetachesTheObserver() async throws {
		let ref = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
		let anchor = PointTarget.Anchor(ref: ref, window: nil, label: "", kind: "", app: "")
		var updates = 0
		var tracker: RingTracker? = RingTracker(
			anchor: anchor, read: { _ in .failed }, update: { _, _, _ in updates += 1 })
		weak var weakTracker = tracker
		for _ in 0..<100 {
			if updates > 0, tracker?.observerSource != nil { break }
			try await Task.sleep(for: .milliseconds(10))
		}
		let source = try #require(tracker?.observerSource)
		#expect(updates > 0)
		#expect(CFRunLoopContainsSource(CFRunLoopGetMain(), source, .commonModes))
		tracker?.stop()
		#expect(!CFRunLoopContainsSource(CFRunLoopGetMain(), source, .commonModes))
		let before = updates
		tracker = nil
		#expect(weakTracker == nil)
		try await Task.sleep(for: .milliseconds(160))
		#expect(updates == before)
	}
}
