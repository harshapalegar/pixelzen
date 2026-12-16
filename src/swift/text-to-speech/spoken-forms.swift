import Foundation

/// Written forms as they're said. Kokoro's own rules read most of them ("$1,200", "3:30 PM", "-5°C"); these it got
/// wrong: "₹4,200" came out as "four, two hundred", "~20 minutes" as one garbled word, "5–10" without its "to",
/// "2h 45m" as letters and a link as "HTTPS colon slash slash". What's shown stays as it was written.
enum SpokenForms {
	static func of(_ text: String) -> String {
		var said = withoutEmoji(text)
		for form in before { said = form.applied(to: said) }
		said = rupees(in: said)
		said = indianNumbers(in: said)
		said = thousands(in: said)
		said = durations(in: said)
		for form in after { said = form.applied(to: said) }
		return said.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
			.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	private struct Form {
		let pattern: NSRegularExpression
		let template: String

		/// The patterns are constants: one that doesn't compile is a typo the tests find.
		init(_ pattern: String, _ template: String) {
			self.pattern = try! NSRegularExpression(pattern: pattern)
			self.template = template
		}

		func applied(to text: String) -> String {
			pattern.stringByReplacingMatches(
				in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
		}
	}

	private static let number = "[0-9][0-9,]*(?:\\.[0-9]+)?"
	private static let days = "(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun|Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*"

	/// Before amounts and numbers are looked at.
	private static let before = [
		// A link: its site ("youtube.com"), without eating the end of the sentence.
		Form(
			"https?://(?:www\\.)?([^\\s/?#)\\]]+?)(?:[/?#][^\\s)\\]]*?)?(?=[.,;:!?]*(?:\\s|$|[)\\]]))", "$1"),
		// A path: what it ends in ("report.pdf").
		Form(
			"(?<![\\p{L}\\p{N}/:.])(?:~|/(?:Users|Applications|Volumes|Library|System|private|tmp|opt|usr|var|etc))"
				+ "(?:/[^\\s/,;:)]+)*/([^\\s/,;:)]+)/?", "$1"),
		// A typographic minus, which Kokoro drops.
		Form("[−‒](?=\\.?[0-9])", "-"),
		// Ranges: "5–10", "9 AM–5 PM", "Mon–Fri", "₹1,800-₹5,100".
		Form("(?<=[0-9%°]|[AaPp][Mm])–(?=[₹$€£~]?[0-9])", " to "),
		Form("([₹$€£]\\s?\(number)[kKmMlL]?)\\s?[-–]\\s?(?=[₹$€£]?\\s?[0-9])(?![₹$€£0-9.,\\s]*=)", "$1 to "),
		Form("\\b(\(days))–(?=\(days)\\b)", "$1 to "),
		Form("[~≈]\\s?(?=[₹$€£]?\\s?[-.]?[0-9])", " about "),
		Form("±\\s?(?=[0-9])", "plus or minus "),
	]

	private static let after = [
		Form("\\b(?:kmph|km/hr?)\\b", "kilometers per hour"),
		Form(
			"(?<=[0-9]|rupees?|lakh|crore|thousand|million|billion|dollars|euros|pounds)\\s?/\\s?"
				+ "(night|day|week|month|year|hour|minute|second|person|kg|kilo|lit(?:er|re)|piece|item|user|seat|ticket"
				+ "|head|page)\\b", " per $1"),
		Form("(?<=[0-9]|rupees?|lakh|crore|thousand|million)\\s?/\\s?mo\\b", " per month"),
		Form("(?<=[0-9]|rupees?|lakh|crore|thousand|million)\\s?/\\s?yr\\b", " per year"),
		Form("(?<=[0-9]|rupees?|lakh|crore|thousand|million)\\s?/\\s?hr\\b", " per hour"),
		Form("(?<![0-9/])24/7(?![0-9/])", "24 7"),
		Form("(?<![0-9/])50/50(?![0-9/])", "50 50"),
		// A rating. Whole numbers could be a fraction or a date.
		Form("(?<![0-9/.])([0-9]\\.[0-9])/(5|10)(?![0-9/])", "$1 out of $2"),
		Form("([$€£]\\s?\(number))\\s?[bB]n?\\b", "$1 billion"),
		Form("(?<![0-9.,$€£])([0-9]+\\.[0-9]+)\\s?M\\b", "$1 million"),
		// In a sum ("5 × 3 = 15") Kokoro says it; on its own it drops it.
		Form("(?<=[0-9)])\\s*×\\s*(?=[0-9(])(?![0-9.,()\\s×+÷-]*=)", " times "),
		Form("(?<=[0-9])×(?![0-9]|\\s[0-9(])", " times"),
		Form("\\s*(?:→|⇒|➔|➜|\\s->\\s)\\s*", " to "),
		Form("(?<=[\\p{L}\\p{N}])&(?=[\\p{L}\\p{N}])", " and "),
		Form("(?<=[\\p{L}\\p{N}])_(?=[\\p{L}\\p{N}])", " "),
		Form("\\b([A-G])#(?![\\p{L}\\p{N}])", "$1 sharp"),
		Form("#(?=[0-9])", "number "),
		Form("#", ""),
		Form("\\bNo\\.\\s?(?=[0-9])", "number "),
		Form("\\b[Aa]pprox\\.?(?=\\s)", "about"),
		Form("\\bmins\\b", "minutes"),
		Form("₂", "2"),
		Form("²", " squared"),
	]

	// MARK: Amounts and numbers

	private static let rupeeAmount = try! NSRegularExpression(
		pattern:
			"(?:₹|\\bRs\\.?|\\bINR)\\s?(\(number))(?:\\s?(lakhs?|crores?|thousand|million|billion|[kK]|[lL]|[cC][rR])\\b)?"
	)
	private static let rupeeUnits = ["k": "thousand", "l": "lakh", "cr": "crore"]

	/// "₹4,200" → "4,200 rupees", "Rs. 2 Cr" → "2 crore rupees".
	private static func rupees(in text: String) -> String {
		replacing(rupeeAmount, in: text) { groups in
			guard let amount = groups[1] else { return nil }
			let unit = groups[2].map { rupeeUnits[$0.lowercased()] ?? $0 }
			return [amount, unit, amount == "1" && unit == nil ? "rupee" : "rupees"].compactMap { $0 }
				.joined(separator: " ")
		}
	}

	private static let indianNumber = try! NSRegularExpression(
		pattern: "(?<![0-9,.])[0-9]{1,2}(?:,[0-9]{2})+,[0-9]{3}(?![0-9,]|\\.[0-9])")

	/// "12,34,567" → "12 lakh 34,567": Kokoro read it as two numbers.
	private static func indianNumbers(in text: String) -> String {
		replacing(indianNumber, in: text) { groups in
			guard let digits = groups[0]?.replacingOccurrences(of: ",", with: ""), let value = Int(digits) else {
				return nil
			}
			let (crore, lakh, rest) = (value / 10_000_000, value % 10_000_000 / 100_000, value % 100_000)
			let said = [
				crore > 0 ? "\(crore) crore" : nil, lakh > 0 ? "\(lakh) lakh" : nil,
				rest >= 1000 ? "\(rest / 1000),\(String(format: "%03d", rest % 1000))" : rest > 0 ? "\(rest)" : nil,
			]
			return said.compactMap { $0 }.joined(separator: " ")
		}
	}

	private static let thousandAmount = try! NSRegularExpression(pattern: "([$€£])\\s?(\(number))\\s?[kK]\\b")

	/// "$4.5K" → "$4,500": "$4 thousand" came out as "four dollars thousand".
	private static func thousands(in text: String) -> String {
		replacing(thousandAmount, in: text) { groups in
			guard let sign = groups[1],
				let amount = groups[2].flatMap({ Double($0.replacingOccurrences(of: ",", with: "")) }),
				amount < 1_000_000
			else { return nil }
			let value = Int((amount * 1000).rounded())
			let parts = [value / 1_000_000, value / 1000 % 1000, value % 1000]
			let first = parts.firstIndex { $0 > 0 } ?? 2
			return sign
				+ parts[first...].enumerated().map {
					$0.offset == 0 ? "\($0.element)" : String(format: "%03d", $0.element)
				}
				.joined(separator: ",")
		}
	}

	private static let hoursAndMinutes = try! NSRegularExpression(
		pattern: "(?<![0-9.,:])([0-9]{1,3})\\s?(?:h|hrs?)(?:\\s?([0-9]{1,2})\\s?(?:m|mins?))?(?![\\p{L}\\p{N}/])")

	/// "2h 45m" → "2 hours 45 minutes".
	private static func durations(in text: String) -> String {
		func counted(_ count: String, _ unit: String) -> String { "\(count) \(unit)\(Int(count) == 1 ? "" : "s")" }
		return replacing(hoursAndMinutes, in: text) { groups in
			guard let hours = groups[1] else { return nil }
			return [counted(hours, "hour"), groups[2].map { counted($0, "minute") }].compactMap { $0 }
				.joined(separator: " ")
		}
	}

	/// Each match replaced by what `said` makes of its groups (nil: left as it is).
	private static func replacing(
		_ pattern: NSRegularExpression, in text: String, said: ([String?]) -> String?
	) -> String {
		var result = text
		for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
			let groups = (0..<match.numberOfRanges).map { index in
				Range(match.range(at: index), in: text).map { String(text[$0]) }
			}
			guard let replacement = said(groups), let range = Range(match.range, in: result) else { continue }
			result.replaceSubrange(range, with: replacement)
		}
		return result
	}

	/// The macOS voice reads a "✅" out as "check mark button".
	private static func withoutEmoji(_ text: String) -> String {
		let kept = text.filter { character in
			guard let first = character.unicodeScalars.first?.properties else { return true }
			return !first.isEmojiPresentation
				&& !(first.isEmoji && character.unicodeScalars.contains { $0.value == 0xFE0F })
		}
		return kept.count == text.count ? text : kept
	}
}
