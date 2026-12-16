import CoreGraphics
import Foundation

/// What holding or double-tapping a key is meant to do.
enum DictationIntent: Equatable {
	case talk, dictate, show, brush
}

/// Dictation in any app: hold a key, speak, let go and the text is pasted
/// where you're typing. Double-tap the key to keep listening hands-free; tap it again to paste.
struct DictationSettings: Codable, Equatable {
	var isEnabled = true
	/// Hold Option to talk, let go to send.
	var key = DictationKey.option
	/// Optional dedicated single key for Wispr Flow-style dictation (e.g. Right Option or fn), separate from the talk
	/// key. When nil and `holdTalksToZen` is true, hold ⇧ + `key` to dictate; when `holdTalksToZen` is false, `key`
	/// alone dictates.
	var dictationKey: DictationKey? = nil
	/// Double-tap the key to keep listening without holding it; tap again to finish.
	var isDoubleTapLockEnabled = true
	/// Holding `key` talks to Zen (push-to-talk); hold ⇧ + `key` (or `dictationKey`) to dictate into the app in front.
	/// Off: the key only dictates.
	var holdTalksToZen = true
	/// Local smart cleanup: removes stray fillers ("um", "uh"), fixes punctuation spacing, handles spoken "new line".
	var isSmartCleanupEnabled = true
	/// Automatically prepends a space when continuing right after existing text in a field.
	var isAutoSpaceEnabled = true
	/// Plays subtle start/paste feedback sounds when dictation triggers (respects silent mode and QuietTime).
	var isSoundEnabled = true
	/// Preferred spellings / custom vocabulary applied locally after transcription.
	var customWords: [String] = []
	var brush = BrushSettings()

	init() {}

	init(from decoder: Decoder) throws {
		let c = try decoder.container(keyedBy: CodingKeys.self)
		isEnabled = (try? c.decode(Bool.self, forKey: .isEnabled)) ?? true
		key = (try? c.decode(DictationKey.self, forKey: .key)) ?? .option
		if let raw = (try? c.decodeIfPresent(String.self, forKey: .dictationKey)) ?? nil {
			dictationKey = DictationKey(rawValue: raw)
		} else {
			dictationKey = nil
		}
		isDoubleTapLockEnabled = (try? c.decode(Bool.self, forKey: .isDoubleTapLockEnabled)) ?? true
		holdTalksToZen = (try? c.decode(Bool.self, forKey: .holdTalksToZen)) ?? true
		isSmartCleanupEnabled = (try? c.decode(Bool.self, forKey: .isSmartCleanupEnabled)) ?? true
		isAutoSpaceEnabled = (try? c.decode(Bool.self, forKey: .isAutoSpaceEnabled)) ?? true
		isSoundEnabled = (try? c.decode(Bool.self, forKey: .isSoundEnabled)) ?? true
		customWords = (try? c.decode([String].self, forKey: .customWords)) ?? []
		brush = (try? c.decode(BrushSettings.self, forKey: .brush)) ?? BrushSettings()
	}

	/// The physical talk key once a dedicated dictation key splits left/right Option cleanly.
	var effectiveTalkKey: DictationKey {
		guard isEnabled, holdTalksToZen, let dedicated = dictationKey else { return key }
		if key == .option, dedicated == .rightOption { return .leftOption }
		if key == .option, dedicated == .leftOption { return .rightOption }
		if key == dedicated { return dedicated == .rightOption ? .leftOption : .option }
		return key
	}

	/// Whether dictation uses a dedicated single key separate from the talk key (Wispr Flow style).
	var hasDedicatedDictationKey: Bool {
		isEnabled && holdTalksToZen && dictationKey != nil && dictationKey != effectiveTalkKey
	}

	/// Whether dictation shares the talk key via the ⇧ + key chord.
	var usesShiftChord: Bool {
		isEnabled && holdTalksToZen && dictationKey == nil && key != .rightShift
	}

	/// Key caps for starting dictation.
	var dictateGlyphs: [KeyGlyph] {
		if let dedicated = dictationKey { return [dedicated.glyph] }
		return holdTalksToZen ? [.shift, key.glyph] : [key.glyph]
	}

	/// Short readable label for starting dictation ("⇧ ⌥", "right ⌥", "fn"…).
	var dictateLabel: String {
		if let dedicated = dictationKey { return dedicated.label }
		return holdTalksToZen ? "⇧ \(key.label)" : key.label
	}

	/// Key caps for holding to talk to Zen.
	var talkGlyphs: [KeyGlyph] { [effectiveTalkKey.glyph] }

	/// Short readable label for holding to talk to Zen.
	var talkLabel: String { effectiveTalkKey.label }

	/// Key caps for holding to show Zen what the pointer is on (talk key + ⌘, or right ⌘ + ⌥).
	var showGlyphs: [KeyGlyph] {
		[effectiveTalkKey.glyph, effectiveTalkKey == .rightCommand ? .option : .command]
	}

	/// Short readable label for Show Zen ("⌥ ⌘", "left ⌥ ⌘", "right ⌘ ⌥"…).
	var showLabel: String {
		"\(effectiveTalkKey.label) \(effectiveTalkKey == .rightCommand ? "⌥" : "⌘")"
	}

	var brushGlyphs: [KeyGlyph] { [effectiveTalkKey.glyph, Shortcut.Modifier.control.glyph] }

	/// Short readable label for the brush ("⌥⌃", "left ⌥⌃", "fn ⌃"…).
	var brushLabel: String { "\(effectiveTalkKey.label)\(effectiveTalkKey == .fn ? " " : "")⌃" }

	/// Options passed to `DictationCleanup`.
	var cleanupOptions: DictationCleanup.Options {
		DictationCleanup.Options(isSmartCleanupEnabled: isSmartCleanupEnabled, customWords: customWords)
	}
}

extension BrushSettings {
	private enum ConfigKey: String, CodingKey {
		case isEnabled, style, colour, showsInSharing, dimsWhileResting
	}

	init(from decoder: Decoder) throws {
		let fields = try decoder.container(keyedBy: ConfigKey.self)
		self.init()
		isEnabled = (try? fields.decode(Bool.self, forKey: .isEnabled)) ?? isEnabled
		style = (try? fields.decode(CanvasStyle.self, forKey: .style)) ?? style
		colour = (try? fields.decode(CanvasColour.self, forKey: .colour)) ?? colour
		showsInSharing = (try? fields.decode(Bool.self, forKey: .showsInSharing)) ?? showsInSharing
		dimsWhileResting = (try? fields.decode(Bool.self, forKey: .dimsWhileResting)) ?? dimsWhileResting
	}
}

/// A modifier key held on its own to dictate or talk.
enum DictationKey: String, Codable, CaseIterable, Identifiable {
	/// Either Option key, held on its own.
	case option, leftOption, rightOption, fn, rightCommand, rightShift

	var id: String { rawValue }

	/// Single-finger dedicated keys ideal for Wispr Flow-style dictation alongside Left/Any Option.
	static let dictationPresets: [DictationKey] = [.rightOption, .fn, .rightCommand, .rightShift]

	init(from decoder: Decoder) throws {
		self = DictationKey(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .option
	}

	var title: String {
		switch self {
		case .option: return "Option"
		case .leftOption: return "Left Option"
		case .rightOption: return "Right Option"
		case .fn: return "fn (Globe)"
		case .rightCommand: return "Right Command"
		case .rightShift: return "Right Shift"
		}
	}

	/// The key on a key cap.
	var glyph: KeyGlyph {
		switch self {
		case .option: return KeyGlyph(label: "⌥", spoken: "Option")
		case .leftOption: return KeyGlyph(text: "left", symbol: "option", plain: label, spoken: title)
		case .rightOption: return KeyGlyph(text: "right", symbol: "option", plain: label, spoken: title)
		case .fn: return KeyGlyph(label: "fn", spoken: "Function")
		case .rightCommand: return KeyGlyph(text: "right", symbol: "command", plain: label, spoken: title)
		case .rightShift: return KeyGlyph(text: "right", symbol: "shift", plain: label, spoken: title)
		}
	}

	/// Short label for sentences.
	var label: String {
		switch self {
		case .option: return "⌥"
		case .leftOption: return "left ⌥"
		case .rightOption: return "right ⌥"
		case .fn: return "fn"
		case .rightCommand: return "right ⌘"
		case .rightShift: return "right ⇧"
		}
	}

	/// The virtual key codes macOS reports in the key's flagsChanged event.
	var keyCodes: Set<Int64> {
		switch self {
		case .option: return [58, 61]  // kVK_Option, kVK_RightOption
		case .leftOption: return [58]  // kVK_Option
		case .rightOption: return [61]  // kVK_RightOption
		case .fn: return [63]  // kVK_Function
		case .rightCommand: return [54]  // kVK_RightCommand
		case .rightShift: return [60]  // kVK_RightShift
		}
	}

	/// The bit in an event's flags that is set while this physical key is down.
	var deviceMask: UInt64 {
		switch self {
		case .option: return 0x20 | 0x40  // NX_DEVICELALTKEYMASK | NX_DEVICERALTKEYMASK
		case .leftOption: return 0x20  // NX_DEVICELALTKEYMASK
		case .rightOption: return 0x40  // NX_DEVICERALTKEYMASK
		case .fn: return CGEventFlags.maskSecondaryFn.rawValue
		case .rightCommand: return 0x10  // NX_DEVICERCMDKEYMASK
		case .rightShift: return 0x04  // NX_DEVICERSHIFTKEYMASK
		}
	}

	/// The opposite-side physical bit for left/right-specific modifiers, so Left+Right together reads as another key.
	private var oppositeDeviceMask: UInt64 {
		switch self {
		case .leftOption: return 0x40
		case .rightOption: return 0x20
		case .rightCommand: return 0x08  // NX_DEVICELCMDKEYMASK
		case .rightShift: return 0x02  // NX_DEVICELSHIFTKEYMASK
		case .option, .fn: return 0
		}
	}

	/// The device-independent modifier this key sets.
	var modifier: CGEventFlags {
		switch self {
		case .option, .leftOption, .rightOption: return .maskAlternate
		case .fn: return .maskSecondaryFn
		case .rightCommand: return .maskCommand
		case .rightShift: return .maskShift
		}
	}

	/// Whether any modifier other than `self` (and `allowing`) is currently held in `flags`.
	func hasOtherModifiers(in flags: CGEventFlags, allowing: CGEventFlags = []) -> Bool {
		let all: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]
		if !flags.intersection(all).subtracting(modifier).subtracting(allowing).isEmpty { return true }
		return oppositeDeviceMask != 0 && (flags.rawValue & oppositeDeviceMask) != 0
	}
}

/// Turns presses of a single key into start / lock / finish / discard. Pure, so it's tested
/// without a keyboard.
///
/// - Hold for longer than a tap: listen until the key is let go, then finish.
/// - A quick tap is dropped (it was probably meant for something else), but a second tap right
///   after it locks hands-free; the next press finishes.
/// - Another key, modifier or click within a tap of pressing means the key was part of a shortcut
///   (fn-Delete, ⌥-click): dropped. Later ones are ignored.
struct DictationGesture {
	enum Input: Equatable {
		case press, release
		/// Another key, modifier or mouse button went down while the key was held.
		case interrupt
	}

	enum Output: Equatable {
		/// Start listening (it may still be dropped).
		case start
		/// Keep listening after the key is let go.
		case lock
		/// Stop listening and finish (send or paste).
		case finish
		/// Stop listening and throw it away, quietly.
		case discard
	}

	enum State: Equatable {
		case idle
		case holding(since: Date, isSecondTap: Bool)
		case locked
	}

	/// Shorter than this is a tap, not a hold; two taps closer than this are a double-tap.
	static let tapSeconds: TimeInterval = 0.3

	var isLockEnabled = true
	private(set) var state = State.idle
	/// When a quick tap ended, for spotting the second tap of a double-tap.
	private var lastTapAt: Date?

	mutating func handle(input: Input, at now: Date) -> Output? {
		switch (state, input) {
		case (.idle, .press):
			let isSecondTap = isLockEnabled && lastTapAt.map { now.timeIntervalSince($0) < Self.tapSeconds } == true
			lastTapAt = nil
			state = .holding(since: now, isSecondTap: isSecondTap)
			return .start
		case (.holding(let since, let isSecondTap), .release):
			guard now.timeIntervalSince(since) < Self.tapSeconds else {
				state = .idle
				return .finish
			}
			if isSecondTap {
				state = .locked
				return .lock
			}
			state = .idle
			lastTapAt = isLockEnabled ? now : nil
			return .discard
		case (.holding(let since, _), .interrupt):
			guard now.timeIntervalSince(since) < Self.tapSeconds else { return nil }
			state = .idle
			lastTapAt = nil
			return .discard
		case (.locked, .press):
			state = .idle
			return .finish
		case (.idle, .release), (.idle, .interrupt), (.holding, .press), (.locked, .release), (.locked, .interrupt):
			return nil
		}
	}

	/// Clears any pending first-tap timestamp (e.g. when a second tap switched intent from Talk to Dictate).
	mutating func forgetLastTap() { lastTapAt = nil }

	/// Drops the second-tap lock flag on an active hold (e.g. when a Talk tap upgraded into a Shift+key dictation chord).
	mutating func clearSecondTap() {
		if case .holding(let since, true) = state { state = .holding(since: since, isSecondTap: false) }
	}

	/// Listening ended some other way (Esc, ⌘J, an error): forget any tap in progress.
	mutating func reset() {
		state = .idle
		lastTapAt = nil
	}
}

/// Routes physical Quartz modifier/key/click events into Talk-to-Zen and Dictation gestures. Pure and unit-tested.
///
/// Supports three ergonomics seamlessly:
/// 1. Dedicated single dictation key (Wispr Flow style, e.g. Right ⌥ or fn) alongside a separate Talk key (Left ⌥).
/// 2. Shared Talk key with Shift chord (`⇧ + ⌥` in EITHER press order: `⇧` then `⌥`, or `⌥` then `⇧` within 0.3 s).
/// 3. Single-key only mode (dictation-only or talk-only).
struct DictationKeyRouter {
	enum Event: Equatable {
		case start(DictationIntent)
		/// An unrevealed Talk hold seamlessly became Dictation when Shift joined within the chord window.
		case upgradeToDictate
		case upgradeToShow
		/// A Talk hold with no words yet became a brush hold. Drop the listen quietly.
		case upgradeToBrush
		case lock(DictationIntent)
		case finish(DictationIntent)
		case discard
		case cancelShow(ShowCancellation)
		case brush(BrushChordEvent)
	}

	/// The Globe key can also send a keyDown event of its own beside the fn flag change.
	static let globeKeyCode: Int64 = 179
	private static let shiftKeyCodes: Set<Int64> = [56, 60]  // kVK_Shift, kVK_RightShift
	private static let commandKeyCodes: Set<Int64> = [54, 55]
	private static let controlKeyCodes: Set<Int64> = [59, 62]
	private static let controlDeviceMask: UInt64 = 0x01 | 0x2000  // NX_DEVICELCTLKEYMASK | NX_DEVICERCTLKEYMASK
	private static let brushRevealSeconds: TimeInterval = 0.2
	private static let modifierDeviceMasks: [Int64: UInt64] = [
		54: 0x10, 55: 0x08, 56: 0x02, 57: CGEventFlags.maskAlphaShift.rawValue,
		58: 0x20, 59: 0x01, 60: 0x04, 61: 0x40, 62: 0x2000, 63: CGEventFlags.maskSecondaryFn.rawValue,
	]

	private(set) var settings = DictationSettings()
	private(set) var isShowEnabled = true
	private var talkGesture = DictationGesture()
	private var dictateGesture = DictationGesture()
	private var isTalkDown = false
	private var isDictateDown = false
	/// Shared-chord mode state: intent of the current hold/lock/last-tap on `talkGesture`.
	private var sharedIntent: DictationIntent = .talk
	private var lastSharedTapIntent: DictationIntent?
	private var talkHasWords = false

	private enum ShowState {
		case idle
		case holding(revealAt: Date, isSecondTap: Bool)
		case locked(revealAt: Date)
	}
	private var showState = ShowState.idle
	private var showPartnerPress: (keyCode: Int64, at: Date)?
	private var lastShowTapAt: Date?
	private var isShowRevealed = false
	/// Read alongside a routed `.discard` under the monitor's router lock.
	private(set) var showDiscardReason: ShowCancellation?

	var showRevealDeadline: Date? {
		guard !isShowRevealed else { return nil }
		switch showState {
		case .idle: return nil
		case .holding(let revealAt, _), .locked(let revealAt): return revealAt
		}
	}

	/// Claim the pending reveal on the monitor's clock. A release or interrupt invalidates it.
	mutating func revealShow(at now: Date) -> Bool {
		guard let deadline = showRevealDeadline, now >= deadline else { return false }
		isShowRevealed = true
		return true
	}

	private enum BrushState {
		case idle
		case holding(since: Date, isSecondTap: Bool)
		case locked(since: Date)
	}
	private var brushState = BrushState.idle
	private var brushPartnerPress: (keyCode: Int64, at: Date)?
	private var brushLockedTalkPress: Date?
	private var lastBrushTapAt: Date?
	private var isBrushRevealed = false

	var isBrushActive: Bool {
		if case .idle = brushState { return false }
		return true
	}

	var brushRevealDeadline: Date? {
		guard !isBrushRevealed else { return nil }
		switch brushState {
		case .idle: return nil
		case .holding(let since, _), .locked(let since): return since.addingTimeInterval(Self.brushRevealSeconds)
		}
	}

	/// Claim the reveal once. A released or interrupted hold no longer has a deadline.
	mutating func revealBrush(at now: Date) -> Event? {
		guard let deadline = brushRevealDeadline, now >= deadline else { return nil }
		isBrushRevealed = true
		return .brush(.reveal)
	}

	mutating func noteTalkWords() {
		if case .holding = talkGesture.state, sharedIntent == .talk { talkHasWords = true }
	}

	var isWatching: Bool { settings.isEnabled || settings.holdTalksToZen }
	var isAnyKeyDown: Bool { isTalkDown || isDictateDown }

	mutating func update(settings newSettings: DictationSettings, isShowEnabled: Bool = true) {
		let keyChanged =
			settings.key != newSettings.key || settings.dictationKey != newSettings.dictationKey
			|| settings.holdTalksToZen != newSettings.holdTalksToZen || settings.isEnabled != newSettings.isEnabled
			|| self.isShowEnabled != isShowEnabled
		if settings.brush.isEnabled != newSettings.brush.isEnabled { clearBrush() }
		settings = newSettings
		self.isShowEnabled = isShowEnabled
		talkGesture.isLockEnabled = newSettings.isDoubleTapLockEnabled
		dictateGesture.isLockEnabled = newSettings.isDoubleTapLockEnabled
		if !isWatching || keyChanged { reset() }
	}

	mutating func reset() {
		talkGesture.reset()
		dictateGesture.reset()
		isTalkDown = false
		isDictateDown = false
		sharedIntent = .talk
		lastSharedTapIntent = nil
		talkHasWords = false
		clearShow()
		clearBrush()
		showDiscardReason = nil
	}

	mutating func flagsChanged(keyCode: Int64, flags: CGEventFlags, at now: Date) -> Event? {
		showDiscardReason = nil
		guard isWatching else {
			isTalkDown = false
			isDictateDown = false
			return nil
		}
		if settings.brush.isEnabled, settings.holdTalksToZen, case .idle = showState {
			let brush = routeBrushFlags(keyCode: keyCode, flags: flags, at: now)
			if brush.handled { return brush.event }
		}
		if isShowEnabled, settings.holdTalksToZen {
			let show = routeShowFlags(keyCode: keyCode, flags: flags, at: now)
			if show.handled { return show.event }
		}
		if settings.hasDedicatedDictationKey, let dictKey = settings.dictationKey {
			return handleDedicated(
				talkKey: settings.effectiveTalkKey, dictKey: dictKey, keyCode: keyCode, flags: flags, at: now)
		}
		if settings.usesShiftChord {
			return handleShiftChord(key: settings.key, keyCode: keyCode, flags: flags, at: now)
		}
		// Single-key mode: either dictation-only (holdTalksToZen == false) or talk-only (isEnabled == false).
		let intent: DictationIntent = settings.holdTalksToZen ? .talk : .dictate
		let activeKey = (!settings.holdTalksToZen ? settings.dictationKey : nil) ?? settings.key
		return handleSingleKey(key: activeKey, intent: intent, keyCode: keyCode, flags: flags, at: now)
	}

	mutating func keyDown(keyCode: Int64, at now: Date) -> Event? {
		showDiscardReason = nil
		if keyCode == Self.globeKeyCode, settings.effectiveTalkKey == .fn { return nil }
		clearShowCandidate()
		if isBrushActive {
			// A locked brush is for presenting: typing and shortcuts go on underneath it, and only Esc ends it.
			if case .locked = brushState { return keyCode == 53 ? stopBrush(.end) : nil }
			return stopBrush(.cancel)
		}
		clearBrushCandidate()
		if case .idle = showState {} else { return cancelShow(keyCode == 53 ? .escape : .key) }
		guard isWatching, keyCode != Self.globeKeyCode else { return nil }
		return interruptHeld(at: now)
	}

	mutating func mouseDown(at now: Date) -> Event? {
		showDiscardReason = nil
		guard case .idle = showState else { return nil }
		guard !isBrushActive else { return nil }
		clearShowCandidate()
		clearBrushCandidate()
		guard isWatching else { return nil }
		return interruptHeld(at: now)
	}

	private var showPartnerModifier: CGEventFlags {
		settings.effectiveTalkKey == .rightCommand ? .maskAlternate : .maskCommand
	}

	private var showPartnerCodes: Set<Int64> {
		settings.effectiveTalkKey == .rightCommand ? DictationKey.option.keyCodes : Self.commandKeyCodes
	}

	private mutating func routeShowFlags(keyCode: Int64, flags: CGEventFlags, at now: Date) -> (
		handled: Bool, event: Event?
	) {
		let talkKey = settings.effectiveTalkKey
		let isTalkKey = talkKey.keyCodes.contains(keyCode)
		let isPartnerKey = showPartnerCodes.contains(keyCode)
		let isDown = Self.modifierDeviceMasks[keyCode].map { flags.rawValue & $0 != 0 } ?? false
		let hasChord =
			flags.contains(talkKey.modifier) && flags.rawValue & talkKey.deviceMask != 0
			&& flags.contains(showPartnerModifier)
		if isPartnerKey {
			if isDown {
				showPartnerPress = (keyCode, now)
			} else if showPartnerPress?.keyCode == keyCode {
				showPartnerPress = nil
			}
		}
		let allowed = showPartnerModifier.union(.maskShift)
		let isClean = !talkKey.hasOtherModifiers(in: flags, allowing: allowed)

		switch showState {
		case .holding(let revealAt, let isSecondTap):
			if isTalkKey { isTalkDown = (flags.rawValue & talkKey.deviceMask) != 0 }
			if !hasChord, isTalkKey || isPartnerKey {
				return (true, releaseShow(revealAt: revealAt, isSecondTap: isSecondTap, at: now))
			}
			if isDown, !Self.shiftKeyCodes.contains(keyCode) { return (true, cancelShow(.key)) }
			return (true, nil)
		case .locked:
			if isTalkKey { isTalkDown = (flags.rawValue & talkKey.deviceMask) != 0 }
			if isDown, isTalkKey || isPartnerKey {
				guard hasChord else { return (true, nil) }
				if isClean {
					clearShow()
					return (true, .finish(.show))
				}
			}
			if isDown, !Self.shiftKeyCodes.contains(keyCode) { return (true, cancelShow(.key)) }
			return (true, nil)
		case .idle:
			break
		}

		if isDown, !isTalkKey, !isPartnerKey, !Self.shiftKeyCodes.contains(keyCode) { clearShowCandidate() }
		guard isDown, hasChord, isClean else { return (false, nil) }
		if isPartnerKey, isTalkDown, case .holding = talkGesture.state,
			!settings.usesShiftChord || sharedIntent == .talk
		{
			return (true, startShow(at: now, upgrading: true))
		}
		if isTalkKey, !isTalkDown, let partner = showPartnerPress,
			now < partner.at.addingTimeInterval(DictationGesture.tapSeconds)
		{
			isTalkDown = true
			return (true, startShow(at: now, upgrading: false))
		}
		return (false, nil)
	}

	private mutating func startShow(at now: Date, upgrading: Bool) -> Event {
		let isSecondTap =
			settings.isDoubleTapLockEnabled
			&& lastShowTapAt.map { now < $0.addingTimeInterval(DictationGesture.tapSeconds) } == true
		lastShowTapAt = nil
		talkGesture.reset()
		dictateGesture.reset()
		lastSharedTapIntent = nil
		clearBrush()
		showState = .holding(revealAt: now.addingTimeInterval(DictationGesture.tapSeconds), isSecondTap: isSecondTap)
		return upgrading ? .upgradeToShow : .start(.show)
	}

	private mutating func releaseShow(revealAt: Date, isSecondTap: Bool, at now: Date) -> Event {
		if now >= revealAt {
			clearShow()
			return .finish(.show)
		}
		if isSecondTap {
			showState = .locked(revealAt: revealAt)
			return .lock(.show)
		}
		showState = .idle
		lastShowTapAt = settings.isDoubleTapLockEnabled ? now : nil
		showDiscardReason = .tap
		return .discard
	}

	private mutating func cancelShow(_ reason: ShowCancellation) -> Event {
		let wasRevealed = isShowRevealed
		clearShow()
		if wasRevealed { return .cancelShow(reason) }
		showDiscardReason = reason
		return .discard
	}

	private mutating func clearShowCandidate() {
		showPartnerPress = nil
		lastShowTapAt = nil
	}

	private mutating func clearShow() {
		showState = .idle
		isShowRevealed = false
		clearShowCandidate()
	}

	private mutating func routeBrushFlags(keyCode: Int64, flags: CGEventFlags, at now: Date) -> (
		handled: Bool, event: Event?
	) {
		let talkKey = settings.effectiveTalkKey
		let isTalkKey = talkKey.keyCodes.contains(keyCode)
		let isPartnerKey = Self.controlKeyCodes.contains(keyCode)
		let isDown = Self.modifierDeviceMasks[keyCode].map { flags.rawValue & $0 != 0 } ?? false
		let isTalkHeld = flags.rawValue & talkKey.deviceMask != 0
		let hasChord = isTalkHeld && flags.contains(talkKey.modifier) && flags.contains(.maskControl)
		let isClean =
			!talkKey.hasOtherModifiers(in: flags, allowing: .maskControl)
			&& flags.rawValue & Self.controlDeviceMask != Self.controlDeviceMask

		if isPartnerKey {
			if isDown, isClean {
				brushPartnerPress = (keyCode, now)
			} else if brushPartnerPress?.keyCode == keyCode {
				brushPartnerPress = nil
			}
		}

		switch brushState {
		case .holding(let since, let isSecondTap):
			if isTalkKey { isTalkDown = isTalkHeld }
			if !hasChord, isTalkKey || isPartnerKey {
				return (true, releaseBrush(since: since, isSecondTap: isSecondTap, at: now))
			}
			if isDown || keyCode == 57 { return (true, stopBrush(.cancel)) }
			return (true, nil)
		case .locked:
			if isTalkKey {
				isTalkDown = isTalkHeld
				brushLockedTalkPress = isDown && isClean ? now : nil
			}
			if (isDown && !isClean) || keyCode == 57 { return (true, nil) }  // ⌘-Tab and the like leave it on
			let otherPress = isTalkKey ? brushPartnerPress?.at : brushLockedTalkPress
			if isDown, hasChord, isTalkKey || isPartnerKey, let otherPress,
				now < otherPress.addingTimeInterval(DictationGesture.tapSeconds)
			{
				return (true, stopBrush(.end))
			}
			return (true, nil)
		case .idle:
			break
		}

		if (isDown && (!isClean || (!isTalkKey && !isPartnerKey))) || keyCode == 57 {
			clearBrushCandidate()
		}
		guard isDown, hasChord, isClean else { return (false, nil) }
		if isPartnerKey, isTalkDown, case .holding(let since, _) = talkGesture.state, sharedIntent == .talk {
			if talkHasWords { return (true, nil) }
			if now < since.addingTimeInterval(DictationGesture.tapSeconds) {
				return (true, startBrush(at: now, upgrading: true))
			}
		}
		if isTalkKey, !isTalkDown, let partner = brushPartnerPress,
			now < partner.at.addingTimeInterval(DictationGesture.tapSeconds)
		{
			isTalkDown = true
			return (true, startBrush(at: now, upgrading: false))
		}
		return (false, nil)
	}

	private mutating func startBrush(at now: Date, upgrading: Bool) -> Event {
		let isSecondTap =
			settings.isDoubleTapLockEnabled
			&& lastBrushTapAt.map { now < $0.addingTimeInterval(DictationGesture.tapSeconds) } == true
		clearBrushCandidate()
		clearShowCandidate()
		talkGesture.reset()
		dictateGesture.reset()
		lastSharedTapIntent = nil
		talkHasWords = false
		brushState = .holding(since: now, isSecondTap: isSecondTap)
		return upgrading ? .upgradeToBrush : .start(.brush)
	}

	private mutating func releaseBrush(since: Date, isSecondTap: Bool, at now: Date) -> Event {
		let isTap = now < since.addingTimeInterval(DictationGesture.tapSeconds)
		if isTap, isSecondTap {
			clearBrushCandidate()
			brushState = .locked(since: since)
			return .brush(.lock)
		}
		let event = stopBrush(isBrushRevealed ? .end : .cancel)
		if isTap, settings.isDoubleTapLockEnabled { lastBrushTapAt = now }
		return event
	}

	private mutating func stopBrush(_ event: BrushChordEvent) -> Event {
		clearBrush()
		return .brush(event)
	}

	private mutating func clearBrush() {
		brushState = .idle
		isBrushRevealed = false
		clearBrushCandidate()
	}

	private mutating func clearBrushCandidate() {
		brushPartnerPress = nil
		brushLockedTalkPress = nil
		lastBrushTapAt = nil
	}

	// MARK: Mode handlers

	/// Mode 1: Separate single keys for Talk and Dictation (e.g. Left ⌥ talks, Right ⌥ or fn dictates).
	private mutating func handleDedicated(
		talkKey: DictationKey, dictKey: DictationKey, keyCode: Int64, flags: CGEventFlags, at now: Date
	) -> Event? {
		if dictKey.keyCodes.contains(keyCode) {
			let isDown = (flags.rawValue & dictKey.deviceMask) != 0
			guard isDown != isDictateDown else { return nil }
			isDictateDown = isDown
			if isDown {
				// Ignore if held with another modifier (e.g. ⌘ + Right ⌥), and interrupt Talk if it was held.
				if dictKey.hasOtherModifiers(in: flags) {
					if isTalkDown { return map(talkGesture.handle(input: .interrupt, at: now), intent: .talk) }
					return nil
				}
				if talkGesture.state == .locked { talkGesture.reset() }
				return map(dictateGesture.handle(input: .press, at: now), intent: .dictate)
			}
			return map(dictateGesture.handle(input: .release, at: now), intent: .dictate)
		}
		if talkKey.keyCodes.contains(keyCode) {
			let isDown = (flags.rawValue & talkKey.deviceMask) != 0
			guard isDown != isTalkDown else { return nil }
			isTalkDown = isDown
			if isDown {
				if talkKey.hasOtherModifiers(in: flags) {
					if isDictateDown {
						return map(dictateGesture.handle(input: .interrupt, at: now), intent: .dictate)
					}
					return nil
				}
				if dictateGesture.state == .locked { dictateGesture.reset() }
				return map(talkGesture.handle(input: .press, at: now), intent: .talk)
			}
			return map(talkGesture.handle(input: .release, at: now), intent: .talk)
		}
		// Another modifier went down while either key is held.
		if isDictateDown, dictKey.hasOtherModifiers(in: flags) {
			return map(dictateGesture.handle(input: .interrupt, at: now), intent: .dictate)
		}
		if isTalkDown, talkKey.hasOtherModifiers(in: flags) {
			return map(talkGesture.handle(input: .interrupt, at: now), intent: .talk)
		}
		return nil
	}

	/// Mode 2: Shared key talks alone, `⇧ + key` dictates in either press order.
	private mutating func handleShiftChord(
		key: DictationKey, keyCode: Int64, flags: CGEventFlags, at now: Date
	) -> Event? {
		let isShiftDown = flags.contains(.maskShift)
		let allowed: CGEventFlags =
			isShowEnabled && isTalkDown && sharedIntent == .dictate ? [.maskShift, showPartnerModifier] : .maskShift
		let hasForbidden = key.hasOtherModifiers(in: flags, allowing: allowed)

		if key.keyCodes.contains(keyCode) {
			let isDown = (flags.rawValue & key.deviceMask) != 0
			guard isDown != isTalkDown else { return nil }
			isTalkDown = isDown
			if isDown {
				guard !hasForbidden else { return nil }
				if talkGesture.state == .locked {
					let finished = sharedIntent
					return map(talkGesture.handle(input: .press, at: now), intent: finished)
				}
				let intent: DictationIntent = isShiftDown ? .dictate : .talk
				// A quick tap of Talk followed immediately by ⇧ + key shouldn't accidentally lock Talk.
				if let prev = lastSharedTapIntent, prev != intent { talkGesture.forgetLastTap() }
				sharedIntent = intent
				return map(talkGesture.handle(input: .press, at: now), intent: intent)
			} else {
				let output = talkGesture.handle(input: .release, at: now)
				if output == .discard { lastSharedTapIntent = sharedIntent } else { lastSharedTapIntent = nil }
				return map(output, intent: sharedIntent)
			}
		}

		// Shift changed while the primary key is held.
		if isTalkDown, Self.shiftKeyCodes.contains(keyCode) {
			if hasForbidden {
				lastSharedTapIntent = nil
				return map(talkGesture.handle(input: .interrupt, at: now), intent: sharedIntent)
			}
			// Pressed key first, then Shift within the tap window: upgrade seamlessly to dictation!
			if isShiftDown, case .holding(let since, _) = talkGesture.state, sharedIntent == .talk,
				now.timeIntervalSince(since) < DictationGesture.tapSeconds
			{
				if lastSharedTapIntent == .talk { talkGesture.clearSecondTap() }
				lastSharedTapIntent = nil
				sharedIntent = .dictate
				return .upgradeToDictate
			}
			// Releasing Shift early (or pressing Shift late into a hold) never interrupts.
			return nil
		}

		// Any other modifier (⌘, ⌃, fn) while held interrupts as a shortcut.
		if isTalkDown, hasForbidden {
			lastSharedTapIntent = nil
			return map(talkGesture.handle(input: .interrupt, at: now), intent: sharedIntent)
		}
		return nil
	}

	/// Mode 3: Single key with one fixed intent (dictation-only or talk-only).
	private mutating func handleSingleKey(
		key: DictationKey, intent: DictationIntent, keyCode: Int64, flags: CGEventFlags, at now: Date
	) -> Event? {
		if key.keyCodes.contains(keyCode) {
			let isDown = (flags.rawValue & key.deviceMask) != 0
			guard isDown != isTalkDown else { return nil }
			isTalkDown = isDown
			if isDown {
				if key.hasOtherModifiers(in: flags) { return nil }
				return map(talkGesture.handle(input: .press, at: now), intent: intent)
			}
			return map(talkGesture.handle(input: .release, at: now), intent: intent)
		}
		if isTalkDown, key.hasOtherModifiers(in: flags) {
			return map(talkGesture.handle(input: .interrupt, at: now), intent: intent)
		}
		return nil
	}

	private mutating func interruptHeld(at now: Date) -> Event? {
		if isDictateDown {
			if let event = map(dictateGesture.handle(input: .interrupt, at: now), intent: .dictate) { return event }
		}
		if isTalkDown {
			lastSharedTapIntent = nil
			return map(talkGesture.handle(input: .interrupt, at: now), intent: sharedIntent)
		}
		return nil
	}

	private mutating func map(_ output: DictationGesture.Output?, intent: DictationIntent) -> Event? {
		switch output {
		case .start:
			if intent == .talk { talkHasWords = false }
			return .start(intent)
		case .lock: return .lock(intent)
		case .finish: return .finish(intent)
		case .discard: return .discard
		case nil: return nil
		}
	}
}
