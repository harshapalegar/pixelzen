import Foundation

// Your turn (FOUNDATION-PLAN §6): a task that needs you (a sign-in, a code, a payment) says what for, with Open for the
// page or app where it's done, and waits until you press Done, tell Zen you're done, or stop it. The brain keeps the
// wait (src/typescript/your-turn.ts); these are the app's pure parts.

/// Where Open on a Your turn card goes: a web page (http or https only), named by its site, or an app by name. Never a
/// file or another kind of link, whatever the brain sends.
enum YourTurnDestination: Equatable {
	case page(url: URL, site: String)
	case app(name: String)

	/// From the brain's `open` (`{kind: "page", url}` or `{kind: "app", name}`); nil for anything else. The site is read
	/// from the address itself, so the card can't name one page and open another.
	static func from(kind: String, url: String?, name: String?) -> YourTurnDestination? {
		switch kind {
		case "page":
			guard let text = url, let url = URL(string: text), let scheme = url.scheme?.lowercased(),
				scheme == "http" || scheme == "https", let host = url.host?.lowercased(), !host.isEmpty,
				url.user == nil, url.password == nil
			else { return nil }
			let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
			return .page(url: url, site: url.port.map { "\(site):\($0)" } ?? site)
		case "app":
			let name = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
			guard !name.isEmpty, !name.contains(where: { "/\\:~".contains($0) }) else { return nil }
			return .app(name: name)
		default:
			return nil
		}
	}

	/// Its button: "Open github.com", "Open Messages".
	var title: String {
		switch self {
		case .page(_, let site): return "Open \(site)"
		case .app(let name): return "Open \(name)"
		}
	}
}

/// A task waiting for you, as the brain says: what for, where Open goes, and, shown again, how long it has waited.
struct YourTurnCard: Equatable {
	let id: String
	let job: String
	let name: String
	let what: String
	let destination: YourTurnDestination?
	/// Shown again after `minutes` (15, 30, 45), and not said.
	let isReminder: Bool
	let minutes: Int

	/// What Zen says as the card first comes up: "Release needs you. Sign in to GitHub."
	var spoken: String {
		let what = self.what.trimmingCharacters(in: .whitespacesAndNewlines)
		let isEnded = what.last.map { ".!?".contains($0) } ?? true
		return "\(name) needs you. \(what)\(isEnded ? "" : ".")"
	}

	/// The line under what it needs: who's waiting, and, shown again, for how long.
	var detail: String {
		isReminder ? "\(name) is still waiting · \(minutes) min" : "\(name) waits until you're done"
	}

	/// Names the card on the HUD, so it goes when the wait ends.
	var key: String { "yourTurn:\(id)" }
}

/// What you say to Zen when you've done what a task waited for: "done", "I'm done", "signed in", "I did it".
enum YourTurnSpeech {
	private static let leading = [
		"ok", "okay", "alright", "all right", "right", "yes", "yeah", "yep", "so", "hey zen", "zen",
	]
	private static let trailing = ["zen", "thanks", "thank you", "now", "already"]
	private static let done: NSRegularExpression = {
		// "I", "I've", "I have" ("ive" once the apostrophe is gone), or "we…".
		let who = "((i|we)( have)? |ive |weve )?"
		let phrases = [
			"(im|i am|were|we are|all|its|it is|thats|that is) (done|finished|complete)",
			"(done|finished|complete)( (it|that|with it|with that))?",
			"\(who)(done|did|finished) (it|that)",
			"\(who)(signed|logged) (in|on)",
			"\(who)(paid|approved( it)?|entered (it|the code)|typed (it|the code) in)",
			"(its|it is|thats|that is) (sorted|in)",
		]
		return try! NSRegularExpression(pattern: "^(\(phrases.joined(separator: "|")))$")
	}()

	/// Only the whole of what was said: "done" in "I'm done with the email, now book a flight" asks for more.
	static func isDone(text: String) -> Bool {
		var words = normalized(text)
		var isTrimmed = true
		while isTrimmed {
			isTrimmed = false
			for word in leading where words.hasPrefix(word + " ") {
				words = String(words.dropFirst(word.count + 1))
				isTrimmed = true
			}
			for word in trailing where words.hasSuffix(" " + word) {
				words = String(words.dropLast(word.count + 1))
				isTrimmed = true
			}
		}
		let range = NSRange(words.startIndex..., in: words)
		return done.firstMatch(in: words, range: range) != nil
	}

	/// Lowercased words, apostrophes gone ("I'm" is "im"), everything else a space.
	private static func normalized(_ text: String) -> String {
		let letters = text.lowercased().replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "'", with: "")
		let spaced = String(letters.map { $0.isLetter || $0.isNumber ? $0 : " " })
		return spaced.split(separator: " ").joined(separator: " ")
	}
}
