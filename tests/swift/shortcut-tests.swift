import Carbon.HIToolbox
import Foundation
import Testing

@testable import PixelZen

@Suite struct ShortcutTests {
	@Test func showsModifiersInMacOrder() {
		let shortcut = Shortcut(keyCode: kVK_ANSI_V, modifiers: [.shift, .option])
		#expect(shortcut.plainText == "⌥⇧V")
		#expect(shortcut.spokenText == "Option Shift V")
		#expect(shortcut.glyphs.map(\.symbol) == ["option", "shift", nil])
		#expect(shortcut.carbonModifiers == optionKey | shiftKey)
		#expect(shortcut.menuKeyEquivalent == "v")
		#expect(shortcut.menuModifierMask == [.option, .shift])
	}

	@Test func holdingOptionTalksSoThereIsNoTalkShortcut() {
		let settings = ShortcutSettings()
		#expect(settings.talk == nil)
		#expect(settings.pasteLastDictation?.plainText == "⌥⇧V")
		#expect(settings.openZen == nil)
		#expect(settings.newConversation == nil)
	}

	@Test func refusesCombinationsThatGetInTheWay() {
		let settings = ShortcutSettings()
		let plainLetter = Shortcut(keyCode: kVK_ANSI_K, modifiers: [.shift])
		#expect(settings.problem(shortcut: plainLetter, action: .openZen) != nil)
		let copy = Shortcut(keyCode: kVK_ANSI_C, modifiers: [.command])
		#expect(settings.problem(shortcut: copy, action: .openZen) == "⌘C is Copy in every app")
		var withTalk = settings
		withTalk.talk = Shortcut(keyCode: kVK_ANSI_J, modifiers: [.command])
		let taken = Shortcut(keyCode: kVK_ANSI_J, modifiers: [.command])
		#expect(withTalk.problem(shortcut: taken, action: .openZen) == "Already used for Talk to Zen")
		#expect(settings.problem(shortcut: taken, action: .talk) == nil)  // its own shortcut again
		#expect(settings.problem(shortcut: Shortcut(keyCode: kVK_F5, modifiers: []), action: .openZen) == nil)
		#expect(
			settings.problem(shortcut: Shortcut(keyCode: kVK_ANSI_B, modifiers: [.control, .option]), action: .openZen)
				== nil)
	}

	@Test func aClearedShortcutStaysCleared() throws {
		var config = Config()
		config.shortcuts.talk = nil
		config.shortcuts.openZen = Shortcut(keyCode: kVK_ANSI_B, modifiers: [.command, .option])
		let reloaded = try Config.decoded(data: JSONEncoder().encode(config))
		#expect(reloaded.shortcuts.talk == nil)
		#expect(reloaded.shortcuts.openZen == config.shortcuts.openZen)
		#expect(reloaded.shortcuts.pasteLastDictation == ShortcutSettings().pasteLastDictation)
	}

	/// Shortcuts no key press can be, or that would take a typed key from every app: from a config.json edited by hand.
	@Test(arguments: [
		#"{"keyCode": -1, "modifiers": ["command"]}"#,  // no key's number: registering it stopped Zen at every launch
		#"{"keyCode": 5000000000, "modifiers": ["command"]}"#,
		#"{"keyCode": 70000, "modifiers": ["command"]}"#,
		#"{"keyCode": 38, "modifiers": ["cmd"]}"#,  // read as J alone: nothing could type a J any more
		#"{"keyCode": 38, "modifiers": ["command", "hyper"]}"#,
		#"{"keyCode": 38, "modifiers": []}"#,
		#"{"keyCode": 38, "modifiers": ["shift"]}"#,
		#"{"keyCode": "J", "modifiers": ["command"]}"#,
		#"{"keyCode": 38, "modifiers": "command"}"#,
		#"{"modifiers": ["command"]}"#,
		#""cmd+j""#,
	])
	func oneThatCannotBeAShortcutTakesItsDefault(stored: String) throws {
		for action in ["talk", "pasteLastDictation"] {
			let json =
				#"{"shortcuts": {"\#(action)": \#(stored), "openZen": {"keyCode": 11, "modifiers": ["option"]}}}"#
			let read = try Config.read(data: Data(json.utf8))
			// As a whole: with the default's key or modifiers, "paste" took ⌘V from every app.
			#expect(read.config.shortcuts.talk == ShortcutSettings().talk)
			#expect(read.config.shortcuts.pasteLastDictation == ShortcutSettings().pasteLastDictation)
			#expect(read.config.shortcuts.openZen == Shortcut(keyCode: kVK_ANSI_B, modifiers: [.option]))
			#expect(read.reset == ["shortcuts.\(action)"])
		}
	}

	@Test func functionKeysStandAlone() throws {
		let json = #"{"shortcuts": {"talk": {"keyCode": \#(kVK_F5), "modifiers": []}}}"#
		#expect(try Config.decoded(data: Data(json.utf8)).shortcuts.talk == Shortcut(keyCode: kVK_F5, modifiers: []))
		// Keys on newer keyboards (Spotlight, dictation) have numbers above 127.
		let high = #"{"shortcuts": {"talk": {"keyCode": 177, "modifiers": ["command"]}}}"#
		#expect(try Config.decoded(data: Data(high.utf8)).shortcuts.talk?.keyCode == 177)
	}

	@Test func missingShortcutsTakeTheirDefaults() throws {
		let config = try Config.decoded(data: Data(#"{"shortcuts": {"openZen": null}}"#.utf8))
		#expect(config.shortcuts.talk == ShortcutSettings().talk)
		#expect(config.shortcuts.openZen == nil)
	}

	@Test func theOldPasteLastSwitchClearsItsShortcut() throws {
		let off = try Config.decoded(data: Data(#"{"dictation": {"isPasteLastEnabled": false}}"#.utf8))
		#expect(off.shortcuts.pasteLastDictation == nil)
		let on = try Config.decoded(data: Data(#"{"dictation": {"isPasteLastEnabled": true}}"#.utf8))
		#expect(on.shortcuts.pasteLastDictation == ShortcutSettings().pasteLastDictation)
	}

	@Test func namesSpecialKeys() {
		#expect(KeyNames.glyph(keyCode: kVK_Space).plain == "Space")
		#expect(KeyNames.glyph(keyCode: kVK_F12).plain == "F12")
		#expect(KeyNames.glyph(keyCode: kVK_Return).symbol == "return")
		#expect(DictationKey.rightOption.glyph.plain == "right ⌥")
	}
}
