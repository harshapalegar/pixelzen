import Carbon.HIToolbox
import Testing

@testable import PixelZen

/// Typing a text with keyboard events: what goes out as text and what as a key.
@Suite struct KeystrokeTests {
	private let enter = Keystroke.key(CGKeyCode(kVK_Return))
	private let tab = Keystroke.key(CGKeyCode(kVK_Tab))

	private func typed(_ strokes: [Keystroke]) -> String {
		strokes.map { if case .text(let piece) = $0 { piece } else { "" } }.joined()
	}

	@Test func aNewLineIsReturnWhicheverWayItsWritten() {
		#expect(
			Keystroke.of(text: "a\nb\r\nc\rd") == [.text("a"), enter, .text("b"), enter, .text("c"), enter, .text("d")])
		#expect(Keystroke.of(text: "\n\n") == [enter, enter])
		#expect(Keystroke.of(text: "name\tvalue\t") == [.text("name"), tab, .text("value"), tab])
	}

	@Test func otherControlCharactersArentKeys() {
		#expect(Keystroke.of(text: "a\u{1B}b\u{7F}c\u{8}d\u{3}e") == [.text("abcde")])
		#expect(Keystroke.of(text: "\u{1B}") == [])
		#expect(Keystroke.of(text: "") == [])
	}

	@Test func longTextGoesOutInPieces() {
		let text = "The quick brown fox jumps over the lazy dog, twice."
		let strokes = Keystroke.of(text: text)
		#expect(strokes.first == .text("The quick brown "))
		#expect(strokes.count == 4)
		#expect(typed(strokes) == text)
	}

	@Test func aCharacterIsNeverCutInTwo() {
		// Pieces of 16 units used to end halfway through whatever stood there.
		for text in [
			String(repeating: "a", count: 15) + "😀b",
			"Ship it 🚀🚀🚀 and celebrate 🎉🎉🎉🎉🎉🎉🎉🎉🎉🎉",
			String(repeating: "👩‍👩‍👧‍👦", count: 4) + "🇮🇳🇯🇵é",
			"x" + String(repeating: "\u{0301}", count: 40) + "😀",
		] {
			let strokes = Keystroke.of(text: text)
			#expect(typed(strokes) == text)
			for case .text(let piece) in strokes {
				#expect(piece.utf16.count <= Keystroke.pieceUnits)
				#expect(String(decoding: Array(piece.utf16), as: UTF16.self) == piece)
				#expect(!piece.unicodeScalars.contains("\u{FFFD}"))
			}
		}
		#expect(
			Keystroke.of(text: String(repeating: "a", count: 15) + "😀b") == [
				.text(String(repeating: "a", count: 15)), .text("😀b"),
			])
	}
}
