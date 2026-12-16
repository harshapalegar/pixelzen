import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

@Suite struct ShowChordTests {
	enum Modifier: Int64 {
		case rightCommand = 54
		case command = 55
		case shift = 56
		case option = 58
		case rightOption = 61
		case fn = 63

		var flags: CGEventFlags {
			let (modifier, device): (CGEventFlags, UInt64) =
				switch self {
				case .rightCommand: (.maskCommand, 0x10)
				case .command: (.maskCommand, 0x08)
				case .shift: (.maskShift, 0x02)
				case .option: (.maskAlternate, 0x20)
				case .rightOption: (.maskAlternate, 0x40)
				case .fn: (.maskSecondaryFn, 0)
				}
			return CGEventFlags(rawValue: modifier.rawValue | device)
		}
	}

	struct Step {
		enum Input {
			case flags(Modifier, [Modifier])
			case key(Int64)
			case click
			case reveal(Bool)
		}

		let milliseconds: Int
		let input: Input
		let event: DictationKeyRouter.Event?
		var discard: ShowCancellation?
	}

	struct Scenario: CustomTestStringConvertible {
		let testDescription: String
		let steps: [Step]
		var talkKey: DictationKey = .option
		var dedicatedKey: DictationKey?
		var isShowEnabled = true
		var isLockEnabled = true
	}

	private static func flags(
		_ ms: Int, _ changed: Modifier, _ held: [Modifier], _ event: DictationKeyRouter.Event? = nil,
		discard: ShowCancellation? = nil
	) -> Step {
		Step(milliseconds: ms, input: .flags(changed, held), event: event, discard: discard)
	}

	private static func key(
		_ ms: Int, _ code: Int64, _ event: DictationKeyRouter.Event?, discard: ShowCancellation? = nil
	) -> Step {
		Step(milliseconds: ms, input: .key(code), event: event, discard: discard)
	}

	private static func reveal(_ ms: Int, _ expected: Bool = true) -> Step {
		Step(milliseconds: ms, input: .reveal(expected), event: nil)
	}

	private static let chord: [Modifier] = [.option, .command]
	private static let commandFirst = [flags(0, .command, [.command]), flags(0, .option, chord, .start(.show))]
	private static let shortTap =
		commandFirst + [
			flags(100, .option, [.command], .discard, discard: .tap), flags(105, .command, []),
		]

	static let cases: [Scenario] = [
		Scenario(
			testDescription: "9.1 Option first",
			steps: [
				flags(0, .option, [.option], .start(.talk)), flags(100, .command, chord, .upgradeToShow),
				reveal(399, false), reveal(400), flags(1500, .command, [.option], .finish(.show)),
				flags(1501, .option, []),
			]),
		Scenario(
			testDescription: "9.2 Command first",
			steps: [
				flags(0, .command, [.command]), flags(100, .option, chord, .start(.show)), reveal(400),
				flags(1500, .option, [.command], .finish(.show)), flags(1501, .command, []),
			]),
		Scenario(
			testDescription: "9.3 command joins already-listening Talk",
			steps: [
				flags(0, .option, [.option], .start(.talk)), flags(900, .command, chord, .upgradeToShow),
				reveal(1199, false), reveal(1200), flags(2000, .option, [.command], .finish(.show)),
			]),
		Scenario(
			testDescription: "9.4 Force Quit passes through the monitor",
			steps: commandFirst + [key(200, 53, .discard, discard: .escape), reveal(300, false)]),
		Scenario(
			testDescription: "9.5 Dock shortcut before reveal",
			steps: commandFirst + [key(150, 2, .discard, discard: .key), reveal(300, false)]),
		Scenario(
			testDescription: "9.6 after reveal a letter cancels",
			steps: commandFirst + [
				reveal(300), key(800, 4, .cancelShow(.key)), flags(900, .option, [.command]), flags(901, .command, []),
			]),
		Scenario(testDescription: "9.7 a quick tap is discarded", steps: shortTap + [reveal(300, false)]),
		Scenario(
			testDescription: "9.8 double-tap locks and re-forming the chord finishes",
			steps: shortTap + [
				flags(200, .option, [.option], .start(.talk)), flags(205, .command, chord, .upgradeToShow),
				flags(275, .command, [.option], .lock(.show)), flags(280, .option, []),
				reveal(504, false), reveal(505),
				flags(900, .option, [.option]), flags(930, .command, chord, .finish(.show)),
				flags(950, .command, [.option]), flags(955, .option, []),
			]),
		Scenario(
			testDescription: "9.9 Shift is ignored",
			steps: commandFirst + [
				reveal(300), flags(500, .shift, chord + [.shift]), flags(600, .shift, chord),
				flags(750, .option, [.command], .finish(.show)),
			]),
		Scenario(
			testDescription: "9.10 clicks do not cancel",
			steps: commandFirst + [
				Step(milliseconds: 50, input: .click, event: nil), reveal(300),
				Step(milliseconds: 600, input: .click, event: nil), flags(750, .option, [.command], .finish(.show)),
			]),
		Scenario(
			testDescription: "9.11 Command leaves Shift dictation running",
			steps: [
				flags(0, .option, [.option], .start(.talk)), flags(50, .shift, [.option, .shift], .upgradeToDictate),
				flags(100, .command, chord + [.shift]), reveal(400, false), flags(500, .shift, chord),
				flags(900, .option, [.command], .finish(.dictate)),
			]),
		Scenario(
			testDescription: "9.12 settings switch disables Show",
			steps: [
				flags(0, .command, [.command]), flags(100, .option, chord), reveal(400, false),
				flags(550, .option, [.command]), flags(600, .command, []),
				flags(650, .option, [.option], .start(.talk)), flags(700, .command, chord, .discard),
			],
			isShowEnabled: false),
		Scenario(
			testDescription: "9.13 right Command talk pairs with Option",
			steps: [
				flags(0, .option, [.option]), flags(100, .rightCommand, [.option, .rightCommand], .start(.show)),
				reveal(400), flags(500, .option, [.rightCommand], .finish(.show)), flags(501, .rightCommand, []),
				flags(600, .option, [.option]), flags(650, .command, chord), reveal(950, false),
				flags(1000, .command, [.option]), flags(1010, .option, []),
				flags(1100, .rightCommand, [.rightCommand], .start(.talk)),
				flags(1150, .option, [.rightCommand, .option], .upgradeToShow), reveal(1450),
				flags(1600, .rightCommand, [.option], .finish(.show)),
			],
			talkKey: .rightCommand),
		Scenario(
			testDescription: "9.14 left Option shows, dedicated right Option does not",
			steps: commandFirst + [
				reveal(300), flags(450, .option, [.command], .finish(.show)), flags(460, .command, []),
				flags(500, .command, [.command]), flags(550, .rightOption, [.command, .rightOption]),
				reveal(850, false), flags(900, .rightOption, [.command]), flags(910, .command, []),
				flags(1000, .rightOption, [.rightOption], .start(.dictate)),
				flags(1050, .command, [.command, .rightOption], .discard),
			],
			dedicatedKey: .rightOption),
		Scenario(
			testDescription: "Other macOS shortcuts invalidate the pending reveal",
			steps: commandFirst + [key(120, 9, .discard, discard: .key), reveal(300, false)]),
		Scenario(
			testDescription: "Escape cancels after reveal",
			steps: commandFirst + [reveal(300), key(600, 53, .cancelShow(.escape))]),
		Scenario(
			testDescription: "A modifier other than Shift cancels after reveal",
			steps: commandFirst + [reveal(300), flags(600, .rightCommand, chord + [.rightCommand], .cancelShow(.key))]),
		Scenario(
			testDescription: "Old Command and intervening keys do not start Show",
			steps: [
				flags(0, .command, [.command]), flags(350, .option, chord), flags(400, .option, [.command]),
				flags(405, .command, []), flags(450, .command, [.command]), key(500, 9, nil),
				flags(550, .option, chord), reveal(900, false),
			]),
		Scenario(
			testDescription: "Double-tap lock disabled",
			steps: shortTap + [
				flags(200, .command, [.command]), flags(205, .option, chord, .start(.show)),
				flags(275, .option, [.command], .discard, discard: .tap), reveal(505, false),
			],
			isLockEnabled: false),
		Scenario(
			testDescription: "Double-tap lock with Option pressed first on both taps",
			steps: [
				flags(0, .option, [.option], .start(.talk)), flags(10, .command, chord, .upgradeToShow),
				flags(90, .command, [.option], .discard, discard: .tap), flags(95, .option, []),
				flags(180, .option, [.option], .start(.talk)), flags(190, .command, chord, .upgradeToShow),
				flags(260, .command, [.option], .lock(.show)), flags(265, .option, []),
				reveal(490), flags(900, .command, [.command]), flags(920, .option, chord, .finish(.show)),
			]),
		Scenario(
			testDescription: "The Globe key-down echoes a configured fn talk key",
			steps: [
				flags(0, .fn, [.fn], .start(.talk)), key(5, DictationKeyRouter.globeKeyCode, nil),
				flags(100, .command, [.fn, .command], .upgradeToShow),
				key(105, DictationKeyRouter.globeKeyCode, nil), reveal(400),
				flags(500, .fn, [.command], .finish(.show)),
			],
			talkKey: .fn),
	]

	@Test(arguments: cases) func gestures(_ scenario: Scenario) {
		var settings = DictationSettings()
		settings.key = scenario.talkKey
		settings.dictationKey = scenario.dedicatedKey
		settings.isDoubleTapLockEnabled = scenario.isLockEnabled
		var router = DictationKeyRouter()
		router.update(settings: settings, isShowEnabled: scenario.isShowEnabled)
		let start = Date(timeIntervalSinceReferenceDate: 1000)
		for step in scenario.steps {
			let now = start.addingTimeInterval(Double(step.milliseconds) / 1000)
			let event: DictationKeyRouter.Event?
			switch step.input {
			case .flags(let changed, let held):
				let flags = held.reduce(into: CGEventFlags()) { $0.formUnion($1.flags) }
				event = router.flagsChanged(keyCode: changed.rawValue, flags: flags, at: now)
			case .key(let code):
				event = router.keyDown(keyCode: code, at: now)
			case .click:
				event = router.mouseDown(at: now)
			case .reveal(let expected):
				#expect(router.revealShow(at: now) == expected, "\(step.milliseconds) ms")
				continue
			}
			#expect(event == step.event, "\(step.milliseconds) ms")
			#expect(router.showDiscardReason == step.discard, "\(step.milliseconds) ms")
		}
	}

	@Test func showKeyLabelsFollowTalkKey() {
		var settings = DictationSettings()
		#expect(settings.showLabel == "⌥ ⌘")
		#expect(settings.showGlyphs == [DictationKey.option.glyph, .command])

		settings.dictationKey = .rightOption
		#expect(settings.showLabel == "left ⌥ ⌘")
		#expect(settings.showGlyphs == [DictationKey.leftOption.glyph, .command])

		settings.dictationKey = nil
		settings.key = .rightCommand
		#expect(settings.showLabel == "right ⌘ ⌥")
		#expect(settings.showGlyphs == [DictationKey.rightCommand.glyph, .option])
	}

	@MainActor @Test func monitorRevealsShowAfterDelayAndCancelsCleanly() async throws {
		let monitor = DictationKeyMonitor(watchesKeyboard: false)
		monitor.update(settings: DictationSettings(), isShowEnabled: true)
		var revealed = 0
		var discarded: [ShowCancellation] = []
		var events: [DictationKeyRouter.Event] = []
		monitor.onShowReveal = { revealed += 1 }
		monitor.onShowDiscard = { discarded.append($0) }
		monitor.onEvent = { events.append($0) }

		let chordFlags = CGEventFlags(rawValue: Modifier.option.flags.rawValue | Modifier.command.flags.rawValue)
		// Shortcut within 0.3 s cancels the pending reveal timer and reports discard reason without revealing.
		monitor.route { router, at in
			router.flagsChanged(keyCode: Modifier.command.rawValue, flags: Modifier.command.flags, at: at)
		}
		monitor.route { router, at in
			router.flagsChanged(keyCode: Modifier.option.rawValue, flags: chordFlags, at: at)
		}
		#expect(monitor.hasPendingShowReveal)
		monitor.route { router, at in router.keyDown(keyCode: 2, at: at) }
		#expect(!monitor.hasPendingShowReveal)
		monitor.route { router, at in
			router.flagsChanged(keyCode: Modifier.option.rawValue, flags: Modifier.command.flags, at: at)
		}
		monitor.route { router, at in router.flagsChanged(keyCode: Modifier.command.rawValue, flags: [], at: at) }
		for _ in 0..<20 where discarded.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
		#expect(discarded == [.key])
		#expect(revealed == 0)

		// Holding past the 0.3 s reveal window fires onShowReveal once and leaves no timer behind.
		monitor.route { router, at in
			router.flagsChanged(keyCode: Modifier.command.rawValue, flags: Modifier.command.flags, at: at)
		}
		monitor.route { router, at in
			router.flagsChanged(keyCode: Modifier.option.rawValue, flags: chordFlags, at: at)
		}
		#expect(monitor.hasPendingShowReveal)
		for _ in 0..<40 where revealed == 0 { try await Task.sleep(for: .milliseconds(15)) }
		#expect(revealed == 1)
		#expect(!monitor.hasPendingShowReveal)

		// A key after reveal emits .cancelShow(.escape).
		monitor.route { router, at in router.keyDown(keyCode: 53, at: at) }
		for _ in 0..<20 where !events.contains(.cancelShow(.escape)) { try await Task.sleep(for: .milliseconds(10)) }
		#expect(events.contains(.cancelShow(.escape)))
		monitor.reset()
		#expect(!monitor.hasPendingShowReveal)
	}

	@Test func showSettingsDecodeIndependentDefaults() throws {
		let decoder = JSONDecoder()
		let empty = try decoder.decode(ShowSettings.self, from: Data("{}".utf8))
		let mixed = try decoder.decode(
			ShowSettings.self, from: Data(#"{"isEnabled":false,"isFlamesEnabled":null}"#.utf8))
		#expect(empty.isEnabled && empty.isFlamesEnabled)
		#expect(!mixed.isEnabled && mixed.isFlamesEnabled)
		let roundTrip = try decoder.decode(ShowSettings.self, from: JSONEncoder().encode(mixed))
		#expect(roundTrip == mixed)
	}
}
