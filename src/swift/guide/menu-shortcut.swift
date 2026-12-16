import ApplicationServices
import Carbon.HIToolbox

enum MenuShortcut {
	static func read(_ item: AXUIElement) -> String? {
		format(
			character: UIElements.attribute(item, kAXMenuItemCmdCharAttribute),
			modifiers: UIElements.attribute(item, kAXMenuItemCmdModifiersAttribute),
			virtualKey: UIElements.attribute(item, kAXMenuItemCmdVirtualKeyAttribute))
	}

	static func format(character: String?, modifiers: Int?, virtualKey: Int?) -> String? {
		let key: String
		if let virtualKey, let special = specialKeys[virtualKey] {
			key = special
		} else if let scalar = character?.unicodeScalars.first, (0xF704...0xF726).contains(scalar.value) {
			key = "F\(scalar.value - 0xF704 + 1)"
		} else if let character, !character.isEmpty {
			key = character == " " ? "Space" : character.uppercased()
		} else {
			return nil
		}
		// AX uses the absence of the noCommand bit for ⌘.
		let modifiers = modifiers ?? 0
		let symbols = [
			modifiers & 4 != 0 ? "⌃" : "",
			modifiers & 2 != 0 ? "⌥" : "",
			modifiers & 1 != 0 ? "⇧" : "",
			modifiers & 8 == 0 ? "⌘" : "",
		]
		return symbols.joined() + key
	}

	private static let specialKeys: [Int: String] = {
		let functions = [
			kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
			kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20,
		]
		var keys: [Int: String] = [
			kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Escape: "⎋", kVK_Delete: "⌫",
			kVK_ForwardDelete: "⌦", kVK_Space: "Space", kVK_LeftArrow: "←", kVK_RightArrow: "→",
			kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
		]
		for (index, code) in functions.enumerated() { keys[code] = "F\(index + 1)" }
		return keys
	}()
}
