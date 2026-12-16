import Carbon.HIToolbox
import Foundation

/// What typing a text comes down to: pieces of text short enough for one event, and the keys that aren't text.
enum Keystroke: Equatable {
	case text(String)
	case key(CGKeyCode)

	/// How much text one event carries, in UTF-16 units.
	static let pieceUnits = 16

	/// A new line is Return and a tab is Tab, whichever way they're written; any other control character would act as a
	/// key (Esc, Delete, Enter) and isn't text. A character stays whole: an emoji cut in two was typed as garbage.
	static func of(text: String) -> [Keystroke] {
		var strokes: [Keystroke] = []
		var piece = ""
		func add(_ part: String) {
			if piece.utf16.count + part.utf16.count > pieceUnits { flush() }
			piece += part
		}
		func flush() {
			if !piece.isEmpty { strokes.append(.text(piece)) }
			piece = ""
		}
		for character in text {
			switch character {
			case "\n", "\r\n", "\r":
				flush()
				strokes.append(.key(CGKeyCode(kVK_Return)))
			case "\t":
				flush()
				strokes.append(.key(CGKeyCode(kVK_Tab)))
			default:
				let scalars = character.unicodeScalars.filter { $0.properties.generalCategory != .control }
				guard !scalars.isEmpty else { continue }
				guard character.utf16.count > pieceUnits else {
					add(String(String.UnicodeScalarView(scalars)))
					continue
				}
				// One character longer than a piece (a letter under a pile of accents): its parts, none of them cut.
				for scalar in scalars { add(String(scalar)) }
			}
		}
		flush()
		return strokes
	}
}
