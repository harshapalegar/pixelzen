import Carbon.HIToolbox
import Testing

@testable import PixelZen

@Suite struct MenuShortcutTests {
	@Test(arguments: [
		("n", 0, "⌘N"), ("n", 1, "⇧⌘N"), ("n", 2, "⌥⌘N"), ("n", 7, "⌃⌥⇧⌘N"), ("n", 10, "⌥N"),
	])
	func modifiers(_ character: String, _ mask: Int, _ expected: String) {
		#expect(MenuShortcut.format(character: character, modifiers: mask, virtualKey: nil) == expected)
	}

	@Test func functionKeysAndNoShortcut() {
		#expect(MenuShortcut.format(character: "", modifiers: 8, virtualKey: kVK_F5) == "F5")
		#expect(MenuShortcut.format(character: "\u{F704}", modifiers: 4, virtualKey: nil) == "⌃⌘F1")
		#expect(MenuShortcut.format(character: "", modifiers: 0, virtualKey: kVK_LeftArrow) == "⌘←")
		#expect(MenuShortcut.format(character: "", modifiers: 0, virtualKey: nil) == nil)
		#expect(MenuShortcut.format(character: nil, modifiers: nil, virtualKey: nil) == nil)
	}
}
