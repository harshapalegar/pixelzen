import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

@Suite struct DictationKeyRouterTests {
	private let t0 = Date(timeIntervalSinceReferenceDate: 2000)

	// Virtual keycodes & hardware device masks matching macOS HIToolbox / IOKit.
	private let leftOptionCode: Int64 = 58
	private let rightOptionCode: Int64 = 61
	private let leftShiftCode: Int64 = 56
	private let rightShiftCode: Int64 = 60
	private let rightCommandCode: Int64 = 54
	private let fnCode: Int64 = 63
	private let vKeyCode: Int64 = 9

	private var leftOptionDown: CGEventFlags { CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x20) }
	private var rightOptionDown: CGEventFlags { CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x40) }
	private var leftShiftDown: CGEventFlags { CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x02) }
	private var rightShiftDown: CGEventFlags { CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x04) }
	private var rightCommandDown: CGEventFlags { CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x10) }
	private var fnDown: CGEventFlags { .maskSecondaryFn }
	private var shiftAndOptionDown: CGEventFlags {
		CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x02 | CGEventFlags.maskAlternate.rawValue | 0x20)
	}

	private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

	// MARK: Shift + Option chord (default config — previously broken!)

	@Test func shiftBeforeOptionStartsAndFinishesDictation() {
		var router = DictationKeyRouter()
		router.update(settings: DictationSettings())

		// Hold Shift, then press Option → starts dictation immediately.
		#expect(router.flagsChanged(keyCode: leftShiftCode, flags: leftShiftDown, at: at(0)) == nil)
		#expect(
			router.flagsChanged(keyCode: leftOptionCode, flags: shiftAndOptionDown, at: at(0.05)) == .start(.dictate))
		// Release Option while Shift is still briefly held → finishes dictation cleanly.
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: leftShiftDown, at: at(1.5)) == .finish(.dictate))
		#expect(router.flagsChanged(keyCode: leftShiftCode, flags: [], at: at(1.55)) == nil)
	}

	@Test func optionBeforeShiftUpgradesSeamlesslyToDictation() {
		var router = DictationKeyRouter()
		router.update(settings: DictationSettings())

		// Press Option slightly before Shift (natural simultaneous press).
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: leftOptionDown, at: at(0)) == .start(.talk))
		#expect(
			router.flagsChanged(keyCode: leftShiftCode, flags: shiftAndOptionDown, at: at(0.04)) == .upgradeToDictate)
		// Lift Shift early while still holding Option → stays dictating (no interrupt!).
		#expect(router.flagsChanged(keyCode: leftShiftCode, flags: leftOptionDown, at: at(1.2)) == nil)
		// Lift Option → finishes dictation!
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: [], at: at(1.3)) == .finish(.dictate))
	}

	@Test func optionAloneStillTalksToZen() {
		var router = DictationKeyRouter()
		router.update(settings: DictationSettings())

		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: leftOptionDown, at: at(0)) == .start(.talk))
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: [], at: at(1.0)) == .finish(.talk))
	}

	@Test func shiftOptionVShortcutIsInterruptedAndDiscarded() {
		var router = DictationKeyRouter()
		router.update(settings: DictationSettings())

		#expect(router.flagsChanged(keyCode: leftShiftCode, flags: leftShiftDown, at: at(0)) == nil)
		#expect(
			router.flagsChanged(keyCode: leftOptionCode, flags: shiftAndOptionDown, at: at(0.03)) == .start(.dictate))
		#expect(router.keyDown(keyCode: vKeyCode, at: at(0.08)) == .discard)
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: leftShiftDown, at: at(0.15)) == nil)
	}

	@Test func commandOptionIsIgnoredAsShortcut() {
		var router = DictationKeyRouter()
		router.update(settings: DictationSettings())

		let cmdOpt = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | 0x08 | leftOptionDown.rawValue)
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: cmdOpt, at: at(0)) == nil)
	}

	@Test func doubleTapShiftOptionLocksHandsFreeDictation() {
		var router = DictationKeyRouter()
		router.update(settings: DictationSettings())

		#expect(router.flagsChanged(keyCode: leftShiftCode, flags: leftShiftDown, at: at(0)) == nil)
		#expect(
			router.flagsChanged(keyCode: leftOptionCode, flags: shiftAndOptionDown, at: at(0.02)) == .start(.dictate))
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: leftShiftDown, at: at(0.10)) == .discard)
		#expect(
			router.flagsChanged(keyCode: leftOptionCode, flags: shiftAndOptionDown, at: at(0.22)) == .start(.dictate))
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: leftShiftDown, at: at(0.30)) == .lock(.dictate))
		// Release Shift while locked → stays locked.
		#expect(router.flagsChanged(keyCode: leftShiftCode, flags: [], at: at(0.35)) == nil)
		// Single tap of Option finishes locked dictation!
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: leftOptionDown, at: at(3.0)) == .finish(.dictate))
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: [], at: at(3.08)) == nil)
	}

	// MARK: Dedicated single-key Wispr Flow mode (Left ⌥ talks, Right ⌥ or fn dictates)

	@Test func dedicatedRightOptionSplitsFromLeftOptionCleanly() {
		var settings = DictationSettings()
		settings.key = .option
		settings.dictationKey = .rightOption
		#expect(settings.effectiveTalkKey == .leftOption)
		#expect(settings.hasDedicatedDictationKey)
		#expect(settings.talkLabel == "left ⌥")
		#expect(settings.dictateLabel == "right ⌥")

		var router = DictationKeyRouter()
		router.update(settings: settings)

		// Right Option alone → dictates!
		#expect(router.flagsChanged(keyCode: rightOptionCode, flags: rightOptionDown, at: at(0)) == .start(.dictate))
		#expect(router.flagsChanged(keyCode: rightOptionCode, flags: [], at: at(1.2)) == .finish(.dictate))

		// Left Option alone → talks to Zen!
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: leftOptionDown, at: at(2.0)) == .start(.talk))
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: [], at: at(3.2)) == .finish(.talk))
	}

	@Test func dedicatedFnKeySupportsHoldAndDoubleTapLock() {
		var settings = DictationSettings()
		settings.key = .option
		settings.dictationKey = .fn
		var router = DictationKeyRouter()
		router.update(settings: settings)

		// Globe key extra keyDown (179) does not interrupt fn dictation.
		#expect(router.flagsChanged(keyCode: fnCode, flags: fnDown, at: at(0)) == .start(.dictate))
		#expect(router.keyDown(keyCode: DictationKeyRouter.globeKeyCode, at: at(0.05)) == nil)
		#expect(router.flagsChanged(keyCode: fnCode, flags: [], at: at(1.0)) == .finish(.dictate))

		// Double-tap fn locks hands-free dictation, next tap finishes.
		#expect(router.flagsChanged(keyCode: fnCode, flags: fnDown, at: at(2.0)) == .start(.dictate))
		#expect(router.flagsChanged(keyCode: fnCode, flags: [], at: at(2.08)) == .discard)
		#expect(router.flagsChanged(keyCode: fnCode, flags: fnDown, at: at(2.20)) == .start(.dictate))
		#expect(router.flagsChanged(keyCode: fnCode, flags: [], at: at(2.28)) == .lock(.dictate))
		#expect(router.flagsChanged(keyCode: fnCode, flags: fnDown, at: at(5.0)) == .finish(.dictate))
	}

	@Test func dedicatedRightCommandAndRightShiftWorkAlone() {
		var settings = DictationSettings()
		settings.key = .option
		settings.dictationKey = .rightCommand
		var router = DictationKeyRouter()
		router.update(settings: settings)
		#expect(router.flagsChanged(keyCode: rightCommandCode, flags: rightCommandDown, at: at(0)) == .start(.dictate))
		#expect(router.flagsChanged(keyCode: rightCommandCode, flags: [], at: at(0.9)) == .finish(.dictate))

		settings.dictationKey = .rightShift
		router.update(settings: settings)
		#expect(router.flagsChanged(keyCode: rightShiftCode, flags: rightShiftDown, at: at(2)) == .start(.dictate))
		#expect(router.flagsChanged(keyCode: rightShiftCode, flags: [], at: at(3)) == .finish(.dictate))
	}

	@Test func legacyConfigJsonDecodesWithAllNewDefaults() throws {
		let json = #"{"dictation": {"isEnabled": true, "key": "option", "holdTalksToZen": true}}"#
		let config = try Config.decoded(data: Data(json.utf8))
		#expect(config.dictation.dictationKey == nil)
		#expect(config.dictation.isSmartCleanupEnabled)
		#expect(config.dictation.isAutoSpaceEnabled)
		#expect(config.dictation.isSoundEnabled)
		#expect(config.dictation.customWords.isEmpty)
	}

	@Test func unknownDedicatedDictationKeyDecodesAsNilNotOption() throws {
		let json = #"{"dictation": {"isEnabled": true, "key": "option", "dictationKey": "capsLock"}}"#
		let config = try Config.decoded(data: Data(json.utf8))
		#expect(config.dictation.dictationKey == nil)
		#expect(config.dictation.usesShiftChord)
	}

	@Test func matchingTalkAndDictationKeysSplitCleanly() {
		var settings = DictationSettings()
		settings.key = .rightOption
		settings.dictationKey = .rightOption
		#expect(settings.effectiveTalkKey == .leftOption)
		#expect(settings.hasDedicatedDictationKey)

		settings.key = .fn
		settings.dictationKey = .fn
		#expect(settings.effectiveTalkKey == .option)
		#expect(settings.hasDedicatedDictationKey)
	}

	@Test func talkTapThenOptionShiftUpgradeDoesNotFalselyLockDictation() {
		var router = DictationKeyRouter()
		router.update(settings: DictationSettings())

		// Quick tap of Talk (Option alone).
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: leftOptionDown, at: at(0)) == .start(.talk))
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: [], at: at(0.08)) == .discard)
		// Immediately press Option slightly before Shift and release quickly: must discard, not lock.
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: leftOptionDown, at: at(0.18)) == .start(.talk))
		#expect(
			router.flagsChanged(keyCode: leftShiftCode, flags: shiftAndOptionDown, at: at(0.20)) == .upgradeToDictate)
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: leftShiftDown, at: at(0.26)) == .discard)
	}

	@Test func dedicatedTalkTakeoverResetsLockedDictation() {
		var settings = DictationSettings()
		settings.key = .option
		settings.dictationKey = .rightOption
		var router = DictationKeyRouter()
		router.update(settings: settings)

		// Double-tap Right Option to lock dictation.
		#expect(router.flagsChanged(keyCode: rightOptionCode, flags: rightOptionDown, at: at(0)) == .start(.dictate))
		#expect(router.flagsChanged(keyCode: rightOptionCode, flags: [], at: at(0.08)) == .discard)
		#expect(router.flagsChanged(keyCode: rightOptionCode, flags: rightOptionDown, at: at(0.18)) == .start(.dictate))
		#expect(router.flagsChanged(keyCode: rightOptionCode, flags: [], at: at(0.25)) == .lock(.dictate))

		// Press Left Option to talk (takes over from locked dictation).
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: leftOptionDown, at: at(1.0)) == .start(.talk))
		#expect(router.flagsChanged(keyCode: leftOptionCode, flags: [], at: at(2.0)) == .finish(.talk))

		// Next Right Option press starts a fresh dictation instead of finishing the stale lock.
		#expect(router.flagsChanged(keyCode: rightOptionCode, flags: rightOptionDown, at: at(3.0)) == .start(.dictate))
		#expect(router.flagsChanged(keyCode: rightOptionCode, flags: [], at: at(4.0)) == .finish(.dictate))
	}
}
