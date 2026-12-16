import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

@Suite struct BrushChordTests {
	enum Modifier: Int64 {
		case command = 55
		case shift = 56
		case option = 58
		case control = 59
		case rightOption = 61
		case rightControl = 62
		case fn = 63

		var flags: CGEventFlags {
			switch self {
			case .command: CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x08)
			case .shift: CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x02)
			case .option: CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20)
			case .control: CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x01)
			case .rightOption: CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40)
			case .rightControl: CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | 0x2000)
			case .fn: .maskSecondaryFn
			}
		}
	}

	private static let chord: [Modifier] = [.option, .control]

	private func at(_ ms: Int) -> Date { Date(timeIntervalSinceReferenceDate: Double(ms) / 1000) }

	private func flags(
		_ router: inout DictationKeyRouter, _ ms: Int, _ changed: Modifier, _ held: [Modifier]
	) -> DictationKeyRouter.Event? {
		router.flagsChanged(
			keyCode: changed.rawValue, flags: held.reduce(into: CGEventFlags()) { $0.formUnion($1.flags) }, at: at(ms))
	}

	@Test(arguments: [true, false])
	func eitherOrderRevealsAfterTwoTenthsAndEndsOnRelease(talkFirst: Bool) {
		var router = DictationKeyRouter()
		let first: Modifier = talkFirst ? .option : .control
		let second: Modifier = talkFirst ? .control : .option
		#expect(flags(&router, 0, first, [first]) == (talkFirst ? .start(.talk) : nil))
		#expect(flags(&router, 299, second, Self.chord) == (talkFirst ? .upgradeToBrush : .start(.brush)))
		#expect(router.brushRevealDeadline == at(299).addingTimeInterval(0.2))
		#expect(router.showRevealDeadline == nil)
		#expect(router.revealBrush(at: at(498)) == nil)
		#expect(router.revealBrush(at: at(500)) == .brush(.reveal))
		#expect(router.revealBrush(at: at(501)) == nil)
		#expect(flags(&router, 550, first, [second]) == .brush(.end))
		#expect(flags(&router, 560, second, []) == nil)
	}

	@Test(arguments: [true, false])
	func chordFailsOutsideTheOrderWindow(talkFirst: Bool) {
		var router = DictationKeyRouter()
		let first: Modifier = talkFirst ? .option : .control
		let second: Modifier = talkFirst ? .control : .option
		_ = flags(&router, 0, first, [first])
		#expect(flags(&router, 300, second, Self.chord) == nil)
		#expect(router.brushRevealDeadline == nil)
		#expect(flags(&router, 900, .option, [.control]) == (talkFirst ? .finish(.talk) : nil))
	}

	@Test func addingControlAfterWordsKeepsTheTalkHold() {
		var router = DictationKeyRouter()
		#expect(flags(&router, 0, .option, [.option]) == .start(.talk))
		router.noteTalkWords()
		#expect(flags(&router, 150, .control, Self.chord) == nil)
		#expect(router.brushRevealDeadline == nil)
		#expect(flags(&router, 440, .option, [.control]) == .finish(.talk))
		_ = flags(&router, 450, .control, [])
		#expect(flags(&router, 500, .option, [.option]) == .start(.talk))
		#expect(flags(&router, 550, .control, Self.chord) == .upgradeToBrush)
	}

	@Test(arguments: [Int64(123), 124, 0, 53])
	func shortcutsAndEscapeCancelBeforeReveal(keyCode: Int64) {
		var router = DictationKeyRouter()
		_ = flags(&router, 0, .control, [.control])
		#expect(flags(&router, 100, .option, Self.chord) == .start(.brush))
		#expect(router.keyDown(keyCode: keyCode, at: at(299)) == .brush(.cancel))
		#expect(router.revealBrush(at: at(500)) == nil)
		#expect(flags(&router, 550, .option, [.control]) == nil)
	}

	@Test func aKeyBetweenTheModifiersBreaksTheChord() {
		var router = DictationKeyRouter()
		_ = flags(&router, 0, .control, [.control])
		#expect(router.keyDown(keyCode: 0, at: at(20)) == nil)
		#expect(flags(&router, 100, .option, Self.chord) == nil)
		#expect(router.brushRevealDeadline == nil)
	}

	@Test(arguments: [Int64(0), 53])
	func aKeyCancelsARevealedHold(keyCode: Int64) {
		var router = DictationKeyRouter()
		_ = flags(&router, 0, .control, [.control])
		_ = flags(&router, 10, .option, Self.chord)
		#expect(router.revealBrush(at: at(220)) == .brush(.reveal))
		#expect(router.keyDown(keyCode: keyCode, at: at(300)) == .brush(.cancel))
		#expect(flags(&router, 350, .option, [.control]) == nil)
	}

	@Test func controlClickAndBrushingClicksLeaveTheMouseAlone() {
		var router = DictationKeyRouter()
		_ = flags(&router, 0, .control, [.control])
		#expect(router.mouseDown(at: at(20)) == nil)
		#expect(flags(&router, 30, .option, Self.chord) == nil)
		_ = flags(&router, 35, .option, [.control])
		_ = flags(&router, 40, .control, [])
		_ = flags(&router, 50, .control, [.control])
		#expect(flags(&router, 80, .option, Self.chord) == .start(.brush))
		#expect(router.mouseDown(at: at(100)) == nil)
		#expect(router.revealBrush(at: at(281)) == .brush(.reveal))
		#expect(router.mouseDown(at: at(350)) == nil)
		#expect(flags(&router, 450, .option, [.control]) == .brush(.end))
	}

	@Test(arguments: [true, false])
	func commandOptionControlCanRevealNeitherChord(brushFirst: Bool) {
		var router = DictationKeyRouter()
		let first: Modifier = brushFirst ? .control : .command
		let third: Modifier = brushFirst ? .command : .control
		_ = flags(&router, 0, first, [first])
		#expect(flags(&router, 100, .option, [.option, first]) == .start(brushFirst ? .brush : .show))
		#expect(
			flags(&router, 180, third, [.option, first, third]) == (brushFirst ? .brush(.cancel) : .discard))
		#expect(flags(&router, 200, third, [.option, first]) == nil)
		#expect(router.brushRevealDeadline == nil)
		#expect(router.showRevealDeadline == nil)
	}

	@Test(arguments: [Modifier.shift, .rightControl, .rightOption])
	func anotherModifierCancelsBeforeReveal(modifier: Modifier) {
		var router = DictationKeyRouter()
		_ = flags(&router, 0, .control, [.control])
		_ = flags(&router, 10, .option, Self.chord)
		#expect(flags(&router, 100, modifier, Self.chord + [modifier]) == .brush(.cancel))
		#expect(router.brushRevealDeadline == nil)
	}

	@Test(arguments: [true, false])
	func doubleTapLocksUntilTheChordOrEscape(escape: Bool) {
		var router = DictationKeyRouter()
		_ = flags(&router, 0, .control, [.control])
		_ = flags(&router, 10, .option, Self.chord)
		#expect(flags(&router, 80, .option, [.control]) == .brush(.cancel))
		#expect(router.revealBrush(at: at(90)) == nil)
		_ = flags(&router, 90, .control, [])
		#expect(flags(&router, 150, .option, [.option]) == .start(.talk))
		#expect(flags(&router, 170, .control, Self.chord) == .upgradeToBrush)
		#expect(flags(&router, 220, .control, [.option]) == .brush(.lock))
		#expect(flags(&router, 240, .option, []) == nil)
		#expect(router.revealBrush(at: at(369)) == nil)
		#expect(router.revealBrush(at: at(371)) == .brush(.reveal))
		// Presenting: typing and ⌘-Tab go on underneath a locked brush.
		#expect(router.keyDown(keyCode: 0, at: at(400)) == nil)
		#expect(flags(&router, 420, .command, [.command]) == nil)
		#expect(flags(&router, 440, .command, []) == nil)
		#expect(router.isBrushActive)
		if escape {
			#expect(router.keyDown(keyCode: 53, at: at(500)) == .brush(.end))
		} else {
			#expect(flags(&router, 500, .option, [.option]) == nil)
			#expect(flags(&router, 510, .control, Self.chord) == .brush(.end))
			#expect(flags(&router, 520, .option, [.control]) == nil)
		}
		#expect(!router.isBrushActive)
	}

	@Test(arguments: [true, false])
	func aLateOrDisabledSecondTapDoesNotLock(isLockEnabled: Bool) {
		var settings = DictationSettings()
		settings.isDoubleTapLockEnabled = isLockEnabled
		var router = DictationKeyRouter()
		router.update(settings: settings)
		_ = flags(&router, 0, .control, [.control])
		_ = flags(&router, 10, .option, Self.chord)
		#expect(flags(&router, 80, .option, [.control]) == .brush(.cancel))
		_ = flags(&router, 90, .control, [])
		let secondTap = isLockEnabled ? 381 : 200
		_ = flags(&router, secondTap - 10, .control, [.control])
		_ = flags(&router, secondTap, .option, Self.chord)
		#expect(flags(&router, secondTap + 50, .option, [.control]) == .brush(.cancel))
		#expect(router.brushRevealDeadline == nil)
	}

	@Test func nonOptionTalkKeyStillPairsWithEitherControlKey() {
		var settings = DictationSettings()
		settings.key = .fn
		var router = DictationKeyRouter()
		router.update(settings: settings)
		_ = flags(&router, 0, .rightControl, [.rightControl])
		#expect(flags(&router, 50, .fn, [.rightControl, .fn]) == .start(.brush))
		#expect(router.keyDown(keyCode: DictationKeyRouter.globeKeyCode, at: at(51)) == nil)
		#expect(router.revealBrush(at: at(251)) == .brush(.reveal))
		#expect(flags(&router, 350, .rightControl, [.fn]) == .brush(.end))
	}

	@Test func disablingBrushKeepsLegacyControlShortcutRouting() {
		var settings = DictationSettings()
		settings.brush.isEnabled = false
		var router = DictationKeyRouter()
		router.update(settings: settings)
		_ = flags(&router, 0, .control, [.control])
		#expect(flags(&router, 100, .option, Self.chord) == nil)
		#expect(router.brushRevealDeadline == nil)
		_ = flags(&router, 110, .control, [.option])
		_ = flags(&router, 120, .option, [])
		#expect(flags(&router, 150, .option, [.option]) == .start(.talk))
		#expect(flags(&router, 180, .control, Self.chord) == .discard)
		#expect(router.brushRevealDeadline == nil)
	}

	@Test func disablingBrushClearsAnActiveHold() {
		var router = DictationKeyRouter()
		_ = flags(&router, 0, .control, [.control])
		#expect(flags(&router, 100, .option, Self.chord) == .start(.brush))
		var settings = router.settings
		settings.brush.isEnabled = false
		router.update(settings: settings)
		#expect(!router.isBrushActive)
		#expect(router.revealBrush(at: at(400)) == nil)
		#expect(flags(&router, 450, .option, [.control]) == nil)
	}

	@Test @MainActor func monitorOwnsTheDeadlineAndDispatchesBrushEvents() async throws {
		let monitor = DictationKeyMonitor(watchesKeyboard: false)
		var events: [DictationKeyRouter.Event] = []
		monitor.onEvent = { events.append($0) }
		let control = Modifier.control.flags
		let chord = control.union(Modifier.option.flags)
		monitor.route { router, at in router.flagsChanged(keyCode: Modifier.control.rawValue, flags: control, at: at) }
		monitor.route { router, at in
			router.flagsChanged(keyCode: Modifier.option.rawValue, flags: chord, at: at)
		}
		#expect(monitor.hasPendingBrushReveal)
		monitor.route { router, at in router.keyDown(keyCode: 124, at: at) }
		#expect(!monitor.hasPendingBrushReveal)
		monitor.route { router, at in router.flagsChanged(keyCode: Modifier.option.rawValue, flags: control, at: at) }
		monitor.route { router, at in router.flagsChanged(keyCode: Modifier.control.rawValue, flags: [], at: at) }
		monitor.route { router, at in router.flagsChanged(keyCode: Modifier.control.rawValue, flags: control, at: at) }
		monitor.route { router, at in
			router.flagsChanged(keyCode: Modifier.option.rawValue, flags: chord, at: at)
		}
		for _ in 0..<50 where !events.contains(.brush(.reveal)) { try await Task.sleep(for: .milliseconds(15)) }
		#expect(!monitor.hasPendingBrushReveal)
		monitor.route { router, at in router.flagsChanged(keyCode: Modifier.option.rawValue, flags: control, at: at) }
		for _ in 0..<20 where !events.contains(.brush(.end)) { try await Task.sleep(for: .milliseconds(10)) }
		#expect(events == [.start(.brush), .brush(.cancel), .start(.brush), .brush(.reveal), .brush(.end)])
	}
}
