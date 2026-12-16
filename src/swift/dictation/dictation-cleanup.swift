import Foundation

/// Local, zero-latency dictation text polish (Wispr Flow style): filler removal, spoken line breaks,
/// punctuation spacing, personal vocabulary, and auto-space before continuation. Pure and unit-tested.
enum DictationCleanup {
	struct Options: Equatable {
		var isSmartCleanupEnabled = true
		var customWords: [String] = []
	}

	/// Cleans raw transcribed speech for insertion. When `isTerminal` is true, line breaks are never inserted.
	static func clean(_ raw: String, isTerminal: Bool = false, options: Options = Options()) -> String {
		var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !text.isEmpty else { return "" }

		if options.isSmartCleanupEnabled {
			text = stripFillers(text)
			if !isTerminal { text = applySpokenNewlines(text) }
			text = fixSpacingAndPunctuation(text, isTerminal: isTerminal)
		}

		if !options.customWords.isEmpty {
			text = applyCustomWords(text, words: options.customWords)
		}

		return text.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	/// Prepends a single space when inserting into an existing field right after text or closing punctuation.
	static func withAutoSpace(_ text: String, precedingCharacter: Character?) -> String {
		guard !text.isEmpty, let before = precedingCharacter else { return text }
		guard let first = text.first else { return text }
		// Never add a space if the text already starts with whitespace, newline, or closing punctuation.
		if first.isWhitespace || first.isNewline || Self.noSpaceBefore.contains(first) { return text }
		// Never add a space after whitespace, newline, or opening delimiters/slashes.
		if before.isWhitespace || before.isNewline || Self.noSpaceAfter.contains(before) { return text }
		// CJK scripts don't separate words with spaces.
		if isCJK(before) && isCJK(first) { return text }
		return " " + text
	}

	private static let noSpaceBefore: Set<Character> = [".", ",", "!", "?", ";", ":", ")", "]", "}", "”", "’", "…"]
	private static let noSpaceAfter: Set<Character> = [
		"(", "[", "{", "/", "\\", "@", "#", "$", "“", "‘", "\"", "'", "-",
	]

	private static func isCJK(_ character: Character) -> Bool {
		guard let scalar = character.unicodeScalars.first else { return false }
		switch scalar.value {
		case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F: return true
		default: return false
		}
	}

	/// A hesitation filler with what trails it. A bare "um" is a word in Portuguese ("tenho um carro"), so it counts only
	/// with a comma or "..." after it or at the very end; "umm", "uh", "erm" and "hmm" count anywhere.
	private static let fillerPattern =
		#"(?i)(?:(?:u+h+|e+r+m+|h+m+m*|u{2,}m+|u+m{2,})(?:[,\s]*\.\.\.|,)?|u+m+(?:[,\s]*\.\.\.|\s*,|\s*[—–]|(?=\s*$)))(?=$|[\s)\].,!?;:”"—–])"#

	/// Removes standalone hesitation fillers ("um", "uh", "erm", "hmm") without touching real words or hyphenated tokens.
	private static func stripFillers(_ input: String) -> String {
		let startsUpper = input.first?.isUppercase == true
		let hadLeadingFiller =
			input.range(
				of: "^" + fillerPattern, options: .regularExpression) != nil
		var result = input
		// Match standalone fillers optionally followed by a comma/ellipsis. ASCII '-' is excluded so hyphenated words
		// ("uh-oh", "uh-huh"), CLI flags ("--hm"), and URL slugs ("/um-test") stay intact.
		let pattern = #"(?:^|(?<=[\s(\[“"—–]))"# + fillerPattern
		result = result.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
		// Clean up leading separator left behind after stripping a leading filler ("Um — hello" -> "hello"),
		// without touching negative numbers ("-5"), CLI flags ("--flag"), bullets ("- item"), or ":wq".
		if hadLeadingFiller {
			result = result.replacingOccurrences(
				of: #"^\s*(?:[,;:–—]+\s*|-\s+)+"#, with: "", options: .regularExpression)
		}
		// Collapse extra spaces introduced inside a line while preserving newlines.
		result = result.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
		result = result.trimmingCharacters(in: .whitespaces)
		// Re-capitalize the first letter if the utterance originally began capitalized.
		if startsUpper, let first = result.first, first.isLowercase {
			result = first.uppercased() + result.dropFirst()
		}
		return result
	}

	/// Turns explicit spoken "new paragraph" and "new line" into real line breaks.
	private static func applySpokenNewlines(_ input: String) -> String {
		var text = input
		text = text.replacingOccurrences(
			of: #"(?i)\s*\bnew\s+paragraph\b[.,]?\s*"#, with: "\n\n", options: .regularExpression)
		text = text.replacingOccurrences(
			of: #"(?i)\s*\bnew\s+line\b[.,]?\s*"#, with: "\n", options: .regularExpression)
		// Trim stray spaces on either side of a newline, and capitalize the start of a new paragraph.
		text = text.replacingOccurrences(of: #"[ \t]*\n[ \t]*"#, with: "\n", options: .regularExpression)
		return capitalizeAfterParagraphBreak(text)
	}

	private static func capitalizeAfterParagraphBreak(_ text: String) -> String {
		let paragraphs = text.components(separatedBy: "\n\n")
		guard paragraphs.count > 1 else { return text }
		return paragraphs.enumerated().map { index, para in
			guard index > 0, let first = para.first, first.isLowercase else { return para }
			return first.uppercased() + para.dropFirst()
		}.joined(separator: "\n\n")
	}

	/// Tidies accidental spaces before punctuation and collapses duplicate spaces per line.
	private static func fixSpacingAndPunctuation(_ input: String, isTerminal: Bool) -> String {
		var text = input
		// Remove space before standalone closing punctuation ("hello , world" -> "hello, world"),
		// leaving code/path/decimal tokens ("cd ..", "open .env", "if !ok", "costs .50", terminal "git add .") intact.
		if !isTerminal {
			text = text.replacingOccurrences(
				of: #"[ \t]+([.,!?;:])(?=$|[\s)\]”"’'])"#, with: "$1", options: .regularExpression)
		}
		// Collapse duplicate commas left when a filler between commas was stripped (", ," -> ",").
		text = text.replacingOccurrences(of: #",(?:\s*,)+"#, with: ",", options: .regularExpression)
		// Collapse multiple spaces within lines.
		text = text.replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
		return text
	}

	/// Applies user's preferred casing/spelling for custom words & phrases (whole-word, case-insensitive),
	/// leaving URLs untouched so case-sensitive paths aren't altered.
	private static func applyCustomWords(_ input: String, words: [String]) -> String {
		let cleaned =
			words
			.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
			.filter { !$0.isEmpty }
			.sorted { $0.count > $1.count }
		guard !cleaned.isEmpty else { return input }

		func replaceWords(in segment: String) -> String {
			var text = segment
			for word in cleaned {
				let escaped = NSRegularExpression.escapedPattern(for: word)
				let pattern = #"(?i)(?<![\p{L}\p{N}_])"# + escaped + #"(?![\p{L}\p{N}_])"#
				let replacement = NSRegularExpression.escapedTemplate(for: word)
				text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
			}
			return text
		}

		guard let urlRegex = try? NSRegularExpression(pattern: #"https?://\S+"#, options: [.caseInsensitive]) else {
			return replaceWords(in: input)
		}
		let ns = input as NSString
		let matches = urlRegex.matches(in: input, range: NSRange(location: 0, length: ns.length))
		guard !matches.isEmpty else { return replaceWords(in: input) }

		var out = ""
		var cursor = 0
		for match in matches {
			if match.range.location > cursor {
				let chunk = ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
				out += replaceWords(in: chunk)
			}
			out += ns.substring(with: match.range)
			cursor = match.range.location + match.range.length
		}
		if cursor < ns.length {
			out += replaceWords(in: ns.substring(from: cursor))
		}
		return out
	}
}
