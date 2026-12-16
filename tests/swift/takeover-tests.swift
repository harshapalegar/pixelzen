import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

@Suite struct TakeoverDetectorTests {
	private func move(_ x: CGFloat, at time: TimeInterval, zen: Bool = false) -> InputSample {
		InputSample(kind: .moved, location: CGPoint(x: x, y: 10), at: time, isZens: zen)
	}

	@Test func jitterDoesNotAddUp() {
		var detector = TakeoverDetector()
		for i in 0..<50 {
			#expect(detector.feed(move(i.isMultiple(of: 2) ? 0 : 12, at: Double(i) / 100)) == nil)
		}
	}

	@Test func measuresFromTheEarliestPointStillInTheWindow() {
		var detector = TakeoverDetector()
		#expect(detector.feed(move(0, at: 0)) == nil)
		#expect(detector.feed(move(10, at: 0.1)) == nil)
		// 0.2 - 0.15 = 0.05 evicts (0, 0); distance from (10, 10) to (33, 10) is 23 < 24.
		#expect(detector.feed(move(33, at: 0.2)) == nil)
		// Distance from (10, 10) to (34, 10) is 24 >= 24 within 0.13 s <= 0.15 s.
		#expect(detector.feed(move(34, at: 0.23)) == .took(kind: .moved, at: 0.23))
	}

	@Test func diagonalMoveCountsAndResetForgetsIt() {
		var detector = TakeoverDetector()
		#expect(detector.feed(move(0, at: 0)) == nil)
		var diagonal = move(18, at: 0.05)
		diagonal.location.y += 18
		#expect(detector.feed(diagonal) == .took(kind: .moved, at: 0.05))
		detector.reset()
		#expect(detector.feed(move(80, at: 0.1)) == nil)
	}

	@Test func zensGlideIsLeftOut() {
		var detector = TakeoverDetector()
		#expect(detector.feed(move(100, at: 0, zen: true)) == nil)
		#expect(detector.feed(move(300, at: 0.02, zen: true)) == nil)
		#expect(detector.feed(move(10, at: 0.04)) == nil)
		#expect(detector.feed(move(500, at: 0.06, zen: true)) == nil)
		#expect(detector.feed(move(11, at: 0.08)) == nil)
	}

	@Test(arguments: [InputSample.Kind.pressed, .key, .scrolled, .dragged])
	func yoursTakesOverAtOnce(_ kind: InputSample.Kind) {
		var detector = TakeoverDetector()
		var sample = InputSample(kind: kind, location: .zero, at: 1, isZens: true)
		#expect(detector.feed(sample) == nil)
		sample.isZens = false
		#expect(detector.feed(sample) == .took(kind: kind, at: 1))
	}

	@Test func takeoverGuardFiresOnlyOnceWhileArmed() {
		let guardBox = TakeoverGuard()
		let press = InputSample(kind: .pressed, location: .zero, at: 1, isZens: false)
		#expect(guardBox.feed(press) == nil)  // disarmed

		guardBox.isArmed = true
		#expect(guardBox.feed(press) == .took(kind: .pressed, at: 1))
		#expect(!guardBox.isArmed)
		#expect(guardBox.feed(press) == nil)  // already triggered once

		guardBox.isArmed = true
		#expect(guardBox.feed(move(0, at: 2)) == nil)
		#expect(guardBox.feed(move(30, at: 2.05)) == .took(kind: .moved, at: 2.05))
	}

	@Test func tapForwardsBothWithoutCountingMovesDragsOrScrollsAsPresses() throws {
		let watch = HandsOnWatch()
		watch.began(anyAt: 1)
		var samples: [InputSample] = []
		watch.onSample = { samples.append($0) }
		let event = try #require(CGEvent(source: nil))
		event.location = CGPoint(x: 12, y: 34)
		event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
		for type in [CGEventType.mouseMoved, .leftMouseDragged, .rightMouseDragged, .scrollWheel] {
			watch.handle(type: type, event: event, at: 2)
		}
		#expect(watch.seen == HandsOnWatch.Seen(isWatching: true, yoursAt: 1))
		watch.handle(type: .otherMouseDown, event: event, at: 3)
		event.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
		watch.handle(type: .keyDown, event: event, at: 4)
		// Bare Escape is Zen's hard-stop hotkey: counted as a press in `seen`, not forwarded to soft takeover.
		let esc = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Escape), keyDown: true))
		esc.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
		watch.handle(type: .keyDown, event: esc, at: 4.5)
		#expect(watch.seen == HandsOnWatch.Seen(isWatching: true, yoursAt: 4.5, zensAt: 4))

		watch.onSample = nil
		watch.handle(type: .mouseMoved, event: event, at: 5)
		#expect(samples.map(\.kind) == [.moved, .dragged, .dragged, .scrolled, .pressed, .key])
		#expect(samples.first == InputSample(kind: .moved, location: event.location, at: 2, isZens: false))
		#expect(samples.last?.isZens == true)
	}

	@Test func takeoverOwnersSelectsOnlyRecentlyActiveOwners() {
		let now = Date(timeIntervalSinceReferenceDate: 1_000_000)
		let recent = now.addingTimeInterval(-1.5)
		let stale = now.addingTimeInterval(-10)
		#expect(TakeoverDetector.owners(usedAt: ["": recent, "t1": stale], now: now) == [""])
		#expect(TakeoverDetector.owners(usedAt: ["": recent, "t1": recent], now: now) == ["", "t1"])
		#expect(TakeoverDetector.owners(usedAt: ["t1": recent], now: now) == ["t1"])
		#expect(TakeoverDetector.owners(usedAt: ["t1": stale], now: now) == [""])
		#expect(TakeoverDetector.owners(usedAt: [:], now: now) == [""])
	}
}
