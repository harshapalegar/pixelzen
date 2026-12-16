import Foundation

/// What an engine's error really is, when Zen has a fix to offer for it (FOUNDATION-PLAN §8).
enum EngineProblem: Equatable {
	/// Its plan's limit is reached: the other engine can finish the request. `resets`: when it lifts, as the engine put
	/// it ("2:30pm", "Mon 9am", "in 3 hours").
	case limit(resets: String?)
	case signedOut
	/// The provider's servers are busy, failing or down ("529 Overloaded"): not the plan, not the Mac.
	case outage
	/// The request never got there (a dropped connection, a VPN, a firewall).
	case unreachable
	/// Declined under the provider's usage policy.
	case refused

	/// Claude Code words its limits as "You've hit your session limit · resets 2:30pm", which none of the wordings Zen
	/// knew matched: the limit was read out as a reply, and ChatGPT was never offered.
	static func read(text: String) -> EngineProblem? {
		func says(_ pattern: String) -> Bool {
			text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
		}
		// First: a refusal quotes the policy, and may mention a new session or another model, which read as others.
		if says(#"\busage polic(y|ies)\b|\bunable to respond to this request\b|\bflagged as potentially violating\b"#)
			|| says(#"\bcontent[_ ](policy|filter|management policy)\b"#)
		{
			return .refused
		}
		// The server is busy, or the conversation is full: the other engine isn't the way out.
		let isOtherLimit = says(#"not your usage limit|\b(context|window|token|turn)s? limits?\b"#)
		if !isOtherLimit,
			says(#"\b(hit|reached) (its|the|your)\b[^.·\n]{0,40}\blimits?\b"#)
				|| says(
					#"\b(usage|rate|plan|session|weekly|monthly|spend|5-hour) limits?\b|\blimit reached\b|\bhit its plan\b"#
				)
				|| says(#"\bout of (extra )?usage\b|\bcredit balance (is )?too low\b|\bquota\b|\b429\b"#)
		{
			return .limit(resets: resetTime(text: text))
		}
		if says(#"\b(signed out|(sign|log) ?in|logged (in|out)|login|unauthori[sz]ed|not authenticated)\b|\b401\b"#)
			|| says(#"\boauth token (has )?(been )?(expired|revoked)\b|\bfailed to authenticate\b"#)
		{
			return .signedOut
		}
		if says(
			#"\b(overloaded|over capacity|high demand|internal server error|service unavailable|bad gateway|gateway time-?out|temporarily unavailable)\b"#
		)
			|| says(
				#"\b(overloaded_error|server_error|api_error)\b|\b(api error|status|http|error)[: ]+5\d\d\b|^5\d\d\b"#)
		{
			return .outage
		}
		if says(#"\bconnection (error|closed|refused|reset|lost|timed out)\b|\bfetch failed\b|\bsocket hang up\b"#)
			|| says(#"\b(ECONNRESET|ECONNREFUSED|ENOTFOUND|ETIMEDOUT|EAI_AGAIN|ENETUNREACH|EHOSTUNREACH)\b"#)
			|| says(#"\bnetwork (error|is unreachable)\b|\b(request|discovery) timed out\b|\bstream disconnected\b"#)
			|| says(
				#"\berror sending request\b|\bcould not resolve host\b|\bcheck your (internet|connection|network)\b"#)
			|| says(#"\bnot connected to the internet\b"#)
		{
			return .unreachable
		}
		return nil
	}

	/// Claude Code says its error as a reply now and then ("API Error: 529 …", or a refusal): not an answer to read out.
	static func isErrorReply(text: String) -> Bool {
		let start = text.trimmingCharacters(in: .whitespacesAndNewlines)
		return start.hasPrefix("API Error") || start.range(of: "is unable to respond to this request") != nil
	}

	/// When a limit lifts, as the engine words it: "resets 2:30pm" → "2:30pm", "try again in 3 hours" → "in 3 hours".
	/// Only a time with a number in it: "try again later" says nothing.
	static func resetTime(text: String) -> String? {
		let patterns = [
			#"\bresets?\s+(?:at\s+|on\s+)?([^·∙.,;()\n]{1,40}?)\s*(?:$|[·∙,;()\n]|\.(?:\s|$))"#,
			#"\btry again\s+(?:at\s+|on\s+)?([^·∙.,;()\n]{1,40}?)\s*(?:$|[·∙,;()\n]|\.(?:\s|$))"#,
			#"\bwait until\s+([^·∙.,;()\n]{1,40}?)\s*(?:$|[·∙,;()\n]|\.(?:\s|$))"#,
		]
		for pattern in patterns {
			guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
			for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
				guard let range = Range(match.range(at: 1), in: text) else { continue }
				let when = text[range].trimmingCharacters(in: .whitespaces)
				if when.contains(where: \.isNumber), !when.lowercased().hasPrefix("every") { return when }
			}
		}
		return nil
	}

	/// As a card for `engine`. `canSwitch`: the other engine may be offered for a limit (Settings → AI).
	func problem(engine: EngineID, canSwitch: Bool) -> Problem {
		switch self {
		case .limit(let resets): return .limit(engine, resets: resets, canSwitch: canSwitch)
		case .signedOut: return .signedOut(engine)
		case .outage: return .outage(engine)
		case .unreachable: return .unreachable(engine)
		case .refused: return .refused(engine)
		}
	}
}
