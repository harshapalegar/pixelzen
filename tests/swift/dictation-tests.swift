import AppKit
import Foundation
import Testing

@testable import PixelZen

@Suite struct DictationGestureTests {
	private let t0 = Date(timeIntervalSinceReferenceDate: 1000)

	private func run(
		_ steps: [(DictationGesture.Input, TimeInterval)], isLockEnabled: Bool = true
	) -> [DictationGesture.Output?] {
		var gesture = DictationGesture()
		gesture.isLockEnabled = isLockEnabled
		return steps.map { input, seconds in gesture.handle(input: input, at: t0.addingTimeInterval(seconds)) }
	}

	@Test func holdingDictatesUntilReleased() {
		#expect(run([(.press, 0), (.release, 2)]) == [.start, .finish])
	}

	@Test func aQuickTapIsDropped() {
		#expect(run([(.press, 0), (.release, 0.1)]) == [.start, .discard])
	}

	@Test func aDoubleTapLocksAndTheNextPressPastes() {
		let outputs = run([
			(.press, 0), (.release, 0.1), (.press, 0.25), (.release, 0.35), (.press, 4), (.release, 4.1),
		])
		#expect(outputs == [.start, .discard, .start, .lock, .finish, nil])
	}

	@Test func aSlowSecondTapIsJustAnotherTap() {
		#expect(
			run([(.press, 0), (.release, 0.1), (.press, 0.6), (.release, 0.7)]) == [.start, .discard, .start, .discard])
	}

	@Test func aSecondTapThatIsHeldIsAHold() {
		#expect(
			run([(.press, 0), (.release, 0.1), (.press, 0.2), (.release, 3)]) == [.start, .discard, .start, .finish])
	}

	@Test func doubleTapDoesNothingWhenLockIsOff() {
		let outputs = run([(.press, 0), (.release, 0.1), (.press, 0.2), (.release, 0.3)], isLockEnabled: false)
		#expect(outputs == [.start, .discard, .start, .discard])
	}

	@Test func aShortcutWithTheKeyIsDropped() {
		// fn-Delete: another key right after pressing the dictation key.
		#expect(run([(.press, 0), (.interrupt, 0.05), (.release, 0.2)]) == [.start, .discard, nil])
	}

	@Test func keysWellIntoAHoldAreIgnored() {
		#expect(run([(.press, 0), (.interrupt, 1), (.release, 2)]) == [.start, nil, .finish])
	}

	@Test func aLockedDictationIgnoresOtherKeys() {
		let outputs = run([(.press, 0), (.release, 0.1), (.press, 0.2), (.release, 0.3), (.interrupt, 1), (.press, 2)])
		#expect(outputs == [.start, .discard, .start, .lock, nil, .finish])
	}

	@Test func resetForgetsAPendingTap() {
		var gesture = DictationGesture()
		_ = gesture.handle(input: .press, at: t0)
		_ = gesture.handle(input: .release, at: t0.addingTimeInterval(0.1))
		gesture.reset()
		_ = gesture.handle(input: .press, at: t0.addingTimeInterval(0.2))
		#expect(gesture.handle(input: .release, at: t0.addingTimeInterval(0.3)) == .discard)
		#expect(gesture.state == .idle)
	}
}

@Suite struct DictationSettingsTests {
	@Test func dictationIsOnWithOptionByDefault() throws {
		let config = try Config.decoded(data: Data("{}".utf8))
		#expect(config.dictation == DictationSettings())
		#expect(config.dictation.isEnabled)
		#expect(config.dictation.key == .option)
	}

	@Test func anUnknownKeyFallsBackToOption() throws {
		let config = try Config.decoded(data: Data(#"{"dictation": {"key": "capsLock", "isEnabled": false}}"#.utf8))
		#expect(config.dictation.key == .option)
		#expect(config.dictation.isEnabled == false)
	}

	@Test func brushSettingsDecodeOldConfigsAndDefaultMissingFields() throws {
		let old = try Config.decoded(data: Data(#"{"dictation":{"key":"fn"}}"#.utf8))
		#expect(old.dictation.key == .fn)
		#expect(old.dictation.brush == BrushSettings())

		var partial = try Config.decoded(
			data: Data(#"{"dictation":{"brush":{"isEnabled":false,"style":"neon","dimsWhileResting":true}}}"#.utf8))
		let brush = partial.dictation.brush
		#expect(!brush.isEnabled)
		#expect(brush.style == .neon)
		#expect(brush.colour == .sky)
		#expect(brush.showsInSharing)
		#expect(brush.dimsWhileResting)
		partial.dictation.brush.colour = .violet
		partial.dictation.brush.showsInSharing = false
		#expect(try Config.decoded(data: JSONEncoder().encode(partial)).dictation.brush == partial.dictation.brush)
	}

	@Test func brushCapsFollowTheEffectiveTalkKey() {
		var settings = DictationSettings()
		let control = Shortcut.Modifier.control.glyph
		#expect(settings.brushLabel == "⌥⌃")
		#expect(settings.brushGlyphs == [DictationKey.option.glyph, control])
		settings.dictationKey = .rightOption
		#expect(settings.brushGlyphs == [DictationKey.leftOption.glyph, control])
		settings.key = .fn
		#expect(settings.brushLabel == "fn ⌃")
		#expect(settings.brushGlyphs == [DictationKey.fn.glyph, control])
	}
}

/// Zen's own keys and clicks aren't yours.
@Suite struct DictationKeyMonitorTests {
	@Test func zensOwnKeysAreKnown() throws {
		let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
		let click = try #require(
			CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left))
		for event in [key, click] {
			event.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
			#expect(DictationKeyMonitor.isZens(event: event))
			// The keyboard's and the mouse's own (no process), and another app's.
			for process in [0, Int64(getpid()) + 1] {
				event.setIntegerValueField(.eventSourceUnixProcessID, value: process)
				#expect(!DictationKeyMonitor.isZens(event: event))
			}
		}
	}

	/// What an event made here says before it's sent: Zen's process, as the monitor expects.
	@Test func anEventZenMakesSaysSo() throws {
		let key = try #require(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
		#expect(DictationKeyMonitor.isZens(event: key))
	}
}

/// Pasting a dictation, and giving the clipboard back. On clipboards of the tests' own, and no key is pressed.
@Suite(.serialized) @MainActor struct PasterTests {
	private let pasteboard = NSPasteboard.withUniqueName()

	private func copy(_ text: String, also: [NSPasteboard.PasteboardType: String] = [:]) {
		pasteboard.clearContents()
		let item = NSPasteboardItem()
		for (type, value) in also { item.setString(value, forType: type) }
		item.setString(text, forType: .string)
		pasteboard.writeObjects([item])
	}

	private var text: String? { pasteboard.string(forType: .string) }

	private func paste(_ text: String, isTrusted: Bool = true) -> Bool {
		Paster.paste(text: text, pasteboard: pasteboard, isTrusted: isTrusted, press: {})
	}

	private func wait(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }

	@Test func theClipboardComesBackAfterAPaste() async throws {
		copy("mine", also: [.html: "<b>mine</b>"])
		#expect(paste("dictated"))
		#expect(text == "dictated")
		try await wait(Paster.restoreSeconds + 0.4)
		#expect(text == "mine")
		#expect(pasteboard.string(forType: .html) == "<b>mine</b>")
		pasteboard.releaseGlobally()
	}

	@Test func twiceInQuickSuccessionStillGivesItBack() async throws {
		copy("mine")
		#expect(paste("first"))
		try await wait(0.2)
		#expect(paste("second"))
		#expect(text == "second")
		try await wait(Paster.restoreSeconds + 0.4)
		#expect(text == "mine")  // not "first"
		// And a paste long after starts afresh.
		copy("newer")
		#expect(paste("third"))
		try await wait(Paster.restoreSeconds + 0.4)
		#expect(text == "newer")
		pasteboard.releaseGlobally()
	}

	@Test func whatYouCopyMeanwhileStays() async throws {
		copy("mine")
		#expect(paste("dictated"))
		try await wait(0.1)
		copy("copied since")
		try await wait(Paster.restoreSeconds + 0.4)
		#expect(text == "copied since")
		// Copied between two pastes: that's what comes back.
		#expect(paste("first"))
		copy("in between")
		#expect(paste("second"))
		try await wait(Paster.restoreSeconds + 0.4)
		#expect(text == "in between")
		pasteboard.releaseGlobally()
	}

	@Test func withoutAccessibilityTheTextStaysOnTheClipboard() async throws {
		copy("mine")
		#expect(!paste("dictated", isTrusted: false))
		try await wait(Paster.restoreSeconds + 0.4)
		#expect(text == "dictated")
		pasteboard.releaseGlobally()
	}
}
