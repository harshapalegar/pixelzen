import Foundation

enum GuideIntent: String, Sendable {
	case show, act, unclear

	var promptLine: String {
		switch self {
		case .show: "Intent: show (point, don't act)"
		case .act: "Intent: act"
		case .unclear: "Intent: unclear (ask \"Want me to do it, or show you?\")"
		}
	}

	// Both languages match the start of each clause, so "turn on" inside "how do I turn on" doesn't ask Zen to act.
	private static let clauses = try! NSRegularExpression(pattern: #"[,;.!?\n]+|\b(?:and|but)\b"#)
	private static let filler = try! NSRegularExpression(pattern: #"^(?:(?:um+|uh+|hey zen|please|well)\s+)+"#)
	private static let correction = try! NSRegularExpression(pattern: #"^(?:actually|instead|on second thought)\s*\b"#)
	private static let showStart = try! NSRegularExpression(
		pattern:
			#"^(?:(?:can|could|would) you\s+)?(?:just\s+)?(?:where(?:'s| is| are| do i| can i)|how (?:do|can) i|show me|which\s+(?:one|button|control|setting|switch|toggle)|find the)\b"#
	)
	private static let actStart = try! NSRegularExpression(
		pattern:
			#"^(?:(?:can|could|would) you\s+|you\s+)?(?:please\s+)?(?:just\s+)?(?:turn (?:on|off)|change|set|click|do it)\b"#
	)
	private static let openStart = try! NSRegularExpression(
		pattern: #"^(?:(?:can|could|would) you\s+|you\s+)?(?:please\s+)?(?:just\s+)?open\b"#)

	static func classify(_ text: String, trust: TrustLevel = .askForRisky) -> GuideIntent {
		if trust == .readOnly { return .show }
		let said = text.lowercased().replacingOccurrences(of: "’", with: "'")
		var found: Set<GuideIntent> = []
		var start = said.startIndex
		for match in clauses.matches(in: said, range: NSRange(said.startIndex..., in: said)) {
			guard let range = Range(match.range, in: said) else { continue }
			readClause(String(said[start..<range.lowerBound]), joinsWithAnd: said[range] == "and", into: &found)
			start = range.upperBound
		}
		readClause(String(said[start...]), joinsWithAnd: false, into: &found)
		return found.count == 1 ? (found.first ?? .unclear) : .unclear
	}

	private static func readClause(_ raw: String, joinsWithAnd: Bool, into found: inout Set<GuideIntent>) {
		var clause = raw.trimmingCharacters(in: .whitespacesAndNewlines)
		clause = removingPrefix(filler, from: clause)
		let corrected = removingPrefix(correction, from: clause)
		let isCorrection = corrected != clause
		clause = removingPrefix(filler, from: corrected)
		let intent: GuideIntent
		if starts(clause, with: showStart) {
			intent = .show
		} else if starts(clause, with: actStart) || (joinsWithAnd && starts(clause, with: openStart)) {
			intent = .act
		} else {
			return
		}
		if isCorrection { found.removeAll() }
		found.insert(intent)
	}

	private static func starts(_ text: String, with pattern: NSRegularExpression) -> Bool {
		pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
	}

	private static func removingPrefix(_ pattern: NSRegularExpression, from text: String) -> String {
		guard let match = pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
			let range = Range(match.range, in: text)
		else { return text }
		return String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
	}
}
