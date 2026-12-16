import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

/// Zen's own key presses and clicks aren't yours (FOUNDATION-PLAN §7): when you last pressed something leaves them out.
/// Times are seconds since the Mac started; `any` is the system's count, which takes in Zen's presses.
@Suite struct HandsOnTests {
	private func watching(yours: TimeInterval) -> HandsOnWatch.Seen {
		var seen = HandsOnWatch.Seen(isWatching: true)
		seen.pressed(isZens: false, at: yours)
		return seen
	}

	@Test func zensPressAfterYoursIsLeftOut() {
		var seen = watching(yours: 10)
		// Zen pressed "right" at 50: the system counts it then, the watch sees it a moment later.
		seen.pressed(isZens: true, at: 50.003)
		#expect(seen.lastAt(any: 50) == 10)
		// And more of its keys, typing a line.
		seen.pressed(isZens: true, at: 51.2)
		#expect(seen.lastAt(any: 51.198) == 10)
	}

	@Test func yourPressAfterZensCounts() {
		var seen = watching(yours: 10)
		seen.pressed(isZens: true, at: 50.003)
		seen.pressed(isZens: false, at: 60.002)
		#expect(seen.lastAt(any: 60) == 60)
		// Even one hard on its heels.
		seen.pressed(isZens: true, at: 70.003)
		seen.pressed(isZens: false, at: 70.012)
		#expect(seen.lastAt(any: 70.01) == 70.01)
	}

	/// A press the watch didn't see (a password field had the keyboard, or the tap was off a moment) is yours.
	@Test func aPressNotSeenIsYours() {
		var seen = watching(yours: 10)
		seen.pressed(isZens: true, at: 50.003)
		#expect(seen.lastAt(any: 70) == 70)
	}

	/// Keys go by unseen while a password field has the keyboard: every press counts, Zen's too, as before.
	@Test func whileKeysAreHiddenEveryPressCounts() {
		var seen = watching(yours: 10)
		seen.pressed(isZens: true, at: 50.003)
		#expect(seen.lastAt(any: 50, isHidden: true) == 50)
		#expect(seen.lastAt(any: 50, isHidden: false) == 10)
	}

	/// Before it watches (no Accessibility yet), the system's count stands: Zen can't send a key then either.
	@Test func notWatchingCountsEveryPress() {
		var seen = HandsOnWatch.Seen()
		seen.pressed(isZens: false, at: 10)
		seen.pressed(isZens: true, at: 50.003)
		#expect(seen.lastAt(any: 50) == 50)
	}

	@Test func seesWhosePressItIs() throws {
		let watch = HandsOnWatch()
		watch.began(anyAt: 5)  // what came before it watched is yours
		#expect(watch.seen == HandsOnWatch.Seen(isWatching: true, yoursAt: 5))
		let zen = Int64(getpid())
		func event(_ type: CGEventType, from process: Int64) throws -> CGEvent {
			let event =
				type == .keyDown
				? CGEvent(keyboardEventSource: nil, virtualKey: 124, keyDown: true)
				: CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .left)
			let made = try #require(event)
			made.setIntegerValueField(.eventSourceUnixProcessID, value: process)
			return made
		}
		watch.handle(type: .keyDown, event: try event(.keyDown, from: zen), at: 20)
		#expect(watch.seen == HandsOnWatch.Seen(isWatching: true, yoursAt: 5, zensAt: 20))
		// The mouse's own (no process), and another app's sent for you (a remote desktop, a keyboard tool).
		watch.handle(type: .leftMouseDown, event: try event(.leftMouseDown, from: 0), at: 30)
		watch.handle(type: .rightMouseDown, event: try event(.rightMouseDown, from: zen + 1), at: 40)
		#expect(watch.seen == HandsOnWatch.Seen(isWatching: true, yoursAt: 40, zensAt: 20))
		watch.handle(type: .otherMouseDown, event: try event(.otherMouseDown, from: zen), at: 45)
		#expect(watch.seen == HandsOnWatch.Seen(isWatching: true, yoursAt: 40, zensAt: 45))
		// The pointer moving is no press.
		watch.handle(type: .mouseMoved, event: try event(.mouseMoved, from: 0), at: 50)
		#expect(watch.seen == HandsOnWatch.Seen(isWatching: true, yoursAt: 40, zensAt: 45))
		// The tap was off a moment: a press of yours may have gone by.
		watch.handle(type: .tapDisabledByTimeout, event: try event(.keyDown, from: zen), at: 60)
		#expect(watch.seen == HandsOnWatch.Seen(isWatching: true, yoursAt: 60, zensAt: 45))
	}

	@Test func zensOwnEventsAreKnown() throws {
		let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
		#expect(HandsOn.isZens(event: key))  // made here: Zen's process, until it's said otherwise
		key.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
		#expect(!HandsOn.isZens(event: key))
	}

	@Test func knowsWhenYouLastPressedSomething() {
		// Read from the system, without any permission: some time in the past, never later than now.
		let now = Date()
		#expect(HandsOn.lastAt(now: now) <= now)
	}
}
