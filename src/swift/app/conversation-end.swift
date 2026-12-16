import Foundation

// How a conversation with Zen ends (docs/zen/EXIT-PLAN.md): saying you're done never reaches the AI, and Zen listens
// for an answer after a reply only when it asked you something.

/// You're done talking: "thanks", "that's all", "you can go", "bye", "shut up and leave". Zen answers on the Mac in a
/// word or two, or not at all, and stops listening. Nothing goes to the AI.
struct Closer: Equatable {
	/// What one phrase of it says.
	enum Part: String, Hashable, Comparable {
		/// "Thanks", "thank you so much", "appreciate it".
		case thanks
		/// "That's all", "nothing else", "I'm good", "not now".
		case done
		/// "You can go", "take a rest", "I'll call you if I need anything".
		case dismiss
		/// "Bye", "good night", "see you later".
		case farewell
		/// "Shut up and leave", "go away".
		case rude
		/// "That's great", "good job", "that worked".
		case praise
		/// "Okay", "got it", "cool" on their own.
		case ack
		/// "No", "nope", "nah" on their own.
		case decline

		static func < (a: Part, b: Part) -> Bool { a.rawValue < b.rawValue }
	}

	let parts: Set<Part>
	/// What was said, normalized: "night" in it makes the goodbye "Good night."
	let said: String

	/// Parts that end a conversation whatever came before. The others (okay, perfect, no) can be an answer.
	static let strongParts: Set<Part> = [.thanks, .done, .dismiss, .farewell, .rude]
	/// Parts that, around a request, mean "and then leave me be": no listening after the reply.
	static let leavingParts: Set<Part> = [.done, .dismiss, .farewell, .rude]

	/// What Zen says back, or nil to go quiet. `variant` rotates the wording; `isWorking`: a request or a task is
	/// still running, and will report when it's done.
	func reply(variant: Int, isWorking: Bool) -> String? {
		func pick(_ options: [String]) -> String { options[abs(variant) % options.count] }
		let reply: String?
		if parts.contains(.rude) {
			reply = nil
		} else if parts.contains(.farewell) {
			reply = said.contains("night") ? "Good night." : pick(["Bye for now.", "See you."])
		} else if parts.contains(.thanks), !parts.contains(.decline) {
			reply = pick(["Anytime.", "You're welcome.", "Happy to help."])
		} else if parts.contains(.praise) {
			reply = pick(["Glad it helped.", "Glad to hear it."])
		} else if parts.contains(.done) || parts.contains(.decline) || parts.contains(.thanks) {
			reply = pick(["Okay.", "Sounds good."])
		} else {
			reply = nil  // "you can go", "okay": nothing to add
		}
		guard let reply else { return nil }
		return isWorking ? reply + " I'll tell you when it's done." : reply
	}
}

/// A closer, or a request wrapped in one.
enum Closing: Equatable {
	/// The whole utterance closes the conversation.
	case closer(Closer)
	/// A request with a closer before or after it ("Thanks. Now open Safari", "Play some jazz, that's all"): the
	/// request alone, and whether Zen stays quiet after replying to it.
	case request(String, endsConversation: Bool)

	var isCloser: Bool { if case .closer = self { true } else { false } }
}

extension Closer {
	/// What `text` means for the conversation, or nil when it's an ordinary request. `isAnswering`: Zen just asked
	/// something or is still working on a request, so "okay", "no" or "perfect" on their own are answers for the AI,
	/// not goodbyes.
	static func read(text: String, isAnswering: Bool) -> Closing? {
		let words = words(of: text)
		guard !words.isEmpty, words.count <= maxWords else { return nil }
		if let parts = cover(words: words), !parts.isEmpty {
			if parts.isDisjoint(with: strongParts), isAnswering { return nil }
			return .closer(Closer(parts: parts, said: words.joined(separator: " ")))
		}
		// Anything followed by "thank you" ends the conversation (the user, 2 Dec 2026: Zen listened on after "Sure,
		// thank you" heard as "Short thank you", and answered it).
		guard let thanks = thankedAtTheEnd(words: words) else { return wrapped(text: text) }
		// A word or two in front that isn't a request: "Sure, thank you" misheard ("Short thank you", "Hello, Carlo.
		// Ah, thank you"). Unless Zen just asked something: "Tuesday, thank you" is an answer.
		let said = words[..<thanks.start].filter { !fillers.contains($0) && !ackWords.contains($0) }
		if !isAnswering, said.count <= 2, !said.contains(where: meaningWords.contains),
			QuickCommand.parse(text: text, findApp: { _ in nil }) == nil
		{
			return .closer(Closer(parts: thanks.parts, said: words.joined(separator: " ")))
		}
		// A request, then thanks: done, and nothing more after its reply. The words stay as they are: "Reply to John,
		// thank you" may well be the message.
		if case .request(let request, _) = wrapped(text: text) { return .request(request, endsConversation: true) }
		return .request(text.trimmingCharacters(in: .whitespacesAndNewlines), endsConversation: true)
	}

	/// The utterance ends with thanks ("…, thank you", "… thanks a lot", "… okay, thank you so much"): where that
	/// begins, and what it says. Nil when it doesn't, or when it's all thanks (`cover` reads that).
	static func thankedAtTheEnd(words: [String]) -> (start: Int, parts: Set<Part>)? {
		for start in words.indices.dropFirst() {
			guard let parts = cover(words: Array(words[start...])), parts.contains(.thanks),
				parts.isSubset(of: [.thanks, .ack, .praise])
			else { continue }
			return (start, parts)
		}
		return nil
	}

	/// Words that make a word or two before "thank you" a request ("Mute, thank you") or something said to Zen ("I'm
	/// good, thank you"), for the AI, rather than a mishearing.
	private static let meaningWords: Set<String> = [
		"open", "play", "pause", "stop", "close", "show", "turn", "set", "call", "send", "check", "find", "search",
		"read", "reply", "tell", "remind", "start", "mute", "unmute", "skip", "resume", "launch", "quit", "text",
		"message", "email", "write", "make", "add", "delete", "remove", "book", "schedule", "order", "buy", "look",
		"google", "summarize", "translate", "explain", "give", "get", "take", "create", "save", "copy", "paste", "move",
		"switch", "lock", "restart", "repeat", "continue", "undo", "next", "previous", "louder", "quieter", "volume",
		"what", "whats", "when", "where", "who", "why", "how", "which", "can", "could", "would", "will", "is", "are",
		"do", "does", "dark", "light", "lights", "brightness", "wifi", "bluetooth", "battery", "mode", "i", "im", "ive",
		"id", "ill", "my", "me", "we", "were", "our", "you", "youre", "your", "it", "its", "this", "that", "thats",
		"he", "she", "they", "theyre", "not", "no",
	]

	/// No Latin letters at all: Parakeet wrote what it heard in another alphabet ("Шарп тэнкю" for "Sure, thank you",
	/// 2 Dec). For someone who speaks only English to Zen, it's a mishearing.
	static func isOtherAlphabet(text: String) -> Bool {
		let letters = text.unicodeScalars.filter(\.properties.isAlphabetic)
		guard !letters.isEmpty else { return false }
		return !letters.contains { (0x41...0x24F).contains($0.value) || (0x1E00...0x1EFF).contains($0.value) }
	}

	/// Any letters of another alphabet (Greek, Cyrillic, Chinese…), also among Latin ones.
	static func hasOtherAlphabet(text: String) -> Bool {
		text.unicodeScalars.contains {
			$0.properties.isAlphabetic && $0.value >= 0x370 && !(0x1D00...0x214F).contains($0.value)
		}
	}

	/// Only hesitation sounds ("uh", "hmm", "mm"): nothing was said.
	static func isNoise(text: String) -> Bool {
		let said = text.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
		return !said.isEmpty && said.allSatisfy(disfluencies.contains)
	}

	/// Longer than this, it's a request, whatever it starts with.
	private static let maxWords = 30

	/// Clauses of `text` split at punctuation: a closer at the start ("Thanks. Now open Safari") is dropped; at the end
	/// ("Play jazz, that's all") only when it says to leave, since a trailing "thanks" is just politeness, and
	/// "Reply to John, thank you" may well be the message.
	private static func wrapped(text: String) -> Closing? {
		guard let regex = try? NSRegularExpression(pattern: #"[^.,!?;…]+"#) else { return nil }
		let ns = text as NSString
		let clauses = regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
			.filter { !words(of: ns.substring(with: $0)).isEmpty }
		guard clauses.count >= 2 else { return nil }
		let covers = clauses.map { cover(words: words(of: ns.substring(with: $0))) }

		var first = 0
		var lead: Set<Part> = []
		while first < clauses.count, let parts = covers[first] {
			lead.formUnion(parts)
			first += 1
		}
		if lead.isDisjoint(with: strongParts) {
			first = 0
			lead = []
		}
		var last = clauses.count - 1
		var trail: Set<Part> = []
		while last >= first, let parts = covers[last] {
			trail.formUnion(parts)
			last -= 1
		}
		if trail.isDisjoint(with: leavingParts) {
			last = clauses.count - 1
			trail = []
		}
		guard first <= last, first > 0 || last < clauses.count - 1 else { return nil }

		let start = clauses[first].location
		let end = last == clauses.count - 1 ? ns.length : NSMaxRange(clauses[last])
		let rest = ns.substring(with: NSRange(location: start, length: end - start))
			.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !rest.isEmpty else { return nil }
		return .request(rest, endsConversation: !lead.union(trail).isDisjoint(with: leavingParts))
	}

	/// Every word of `words` is part of a closing phrase or filler: the parts said, or nil if anything else is in
	/// there. An empty set means only filler ("yes", "sure").
	static func cover(words: [String]) -> Set<Part>? {
		guard !words.isEmpty else { return nil }
		var reach = [Set<Part>?](repeating: nil, count: words.count + 1)
		reach[0] = []
		for i in words.indices {
			guard let sofar = reach[i] else { continue }
			func mark(_ end: Int, _ part: Part?) {
				var parts = sofar
				if let part { parts.insert(part) }
				reach[end] = (reach[end] ?? []).union(parts)
			}
			if fillers.contains(words[i]) { mark(i + 1, nil) }
			if ackWords.contains(words[i]) { mark(i + 1, .ack) }
			let rest = words[i...].joined(separator: " ")
			let range = NSRange(location: 0, length: (rest as NSString).length)
			for (part, regex) in phrases {
				guard let match = regex.firstMatch(in: rest, range: range), match.range.length > 0 else { continue }
				let count = (rest as NSString).substring(with: match.range).split(separator: " ").count
				mark(i + count, part)
			}
		}
		return reach[words.count]
	}

	/// Lower case, no punctuation or hesitation sounds, and contractions joined the way speech-to-text spells them
	/// both ways: "That is all, uh, thank you!" → ["thats", "all", "thank", "you"].
	static func words(of text: String) -> [String] {
		var said = text.lowercased().replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "")
		said = said.components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted)
			.joined(separator: " ")
		said = said.split(separator: " ").map(String.init).filter { !disfluencies.contains($0) }
			.joined(separator: " ")
		for (long, short) in contractions {
			said = said.replacingOccurrences(of: "\\b\(long)\\b", with: short, options: .regularExpression)
		}
		return said.split(separator: " ").map(String.init)
	}

	private static let contractions: [(String, String)] = [
		("that is", "thats"), ("i am", "im"), ("we are", "were"), ("you are", "youre"), ("that will", "thatll"),
		("i will", "ill"), ("do not", "dont"), ("it is", "its"), ("good bye", "goodbye"), ("good night", "goodnight"),
		("bye bye", "bye"), ("all right", "alright"), ("thank u", "thank you"), ("thankyou", "thank you"),
		// "Sure, thank you" as Parakeet wrote it in Cyrillic for an Indian English accent (2 Dec: "Шарп тэнкю",
		// "Шар танги"), and the usual Russian spellings of "thank you".
		("тэнкю", "thank you"), ("тенкю", "thank you"), ("сенкью", "thank you"), ("сэнкью", "thank you"),
		("тенкью", "thank you"), ("тэнкью", "thank you"), ("танги", "thank you"), ("шарп", "sure"), ("шар", "sure"),
		("шуа", "sure"),
	]

	private static let disfluencies: Set<String> = [
		"uh", "uhh", "um", "umm", "uhm", "er", "erm", "hmm", "hm", "mm", "mmm", "mhm", "ah", "ahh",
	]

	/// Words that change nothing around a closer: "Sure, thank you", "oh, that's great, thanks so much Zen".
	private static let fillers: Set<String> = [
		"oh", "well", "so", "and", "but", "zen", "please", "now", "then", "just", "yeah", "yes", "yep", "sure",
		"really",
		"very", "much", "again", "too", "for", "a", "lot", "the", "today", "tonight", "actually", "anyway", "hey", "hi",
		"okay", "ok", "fuck", "fucking", "freaking", "damn", "bloody", "god", "man", "buddy", "mate",
	]

	/// On their own, these say "understood": after a statement that's the end; after a question, an answer.
	private static let ackWords: Set<String> = [
		"ok", "okay", "alright", "cool", "great", "perfect", "nice", "good", "awesome", "fine", "excellent", "amazing",
		"wonderful", "brilliant", "lovely", "sweet", "fantastic", "incredible", "noted", "understood", "gotcha",
		"right",
		"superb",
	]

	/// Each phrase is a regular expression over the normalized words, matched from a word boundary.
	private static let phrases: [(Part, NSRegularExpression)] = {
		let table: [(Part, [String])] = [
			(
				.thanks,
				[
					"(thank you|thanks)( (so|very) much| a lot| a ton| a bunch| loads| a million)?( again)?",
					"(thank you|thanks) for (your help|the help|helping( me)?( out)?|asking|that|this|everything|doing (that|this|it)|the (info|information|update|answer|reminder)|letting me know|your time)",
					"thank ya", "thanx", "thx", "ty", "tysm", "many thanks", "cheers", "much appreciated",
					"appreciated",
					"(i )?(really )?appreciate (it|that|you|the help|your help)",
				]
			),
			(
				.done,
				[
					"thats (all|it|everything|enough)( for (now|today|tonight|the day))?",
					"thats all i (need|needed|wanted)", "that was all", "thatll (be all|do)", "that will do",
					"nothing( else| more)( for (now|today))?( right now)?", "nothing (for now|right now)", "no more",
					"(im|were) (done|all set|set|all good)( here)?( for (now|today))?",
					"(im|were) good( here)? for (now|today)",
					"all (good|set|done)", "done for (now|today)", "no need", "enough for (now|today)",
					"(i )?dont need anything( else| more)?( right now| for now)?", "not (now|right now|today)",
					"maybe later", "no thanks", "no thank you", "nothing else now",
				]
			),
			(
				.dismiss,
				[
					"(you can|you may|feel free to) (go|leave|rest|relax|sleep|chill|close|stop listening|take (a )?(rest|break|nap)|go (now|rest|to sleep|back to sleep|away|idle))( now)?",
					"(go|time to) (rest|relax|sleep|to sleep|back to sleep|take (a )?(rest|break))",
					"take (a )?(rest|break|nap)", "get some rest", "rest now", "off you go", "dismissed",
					"leave", "stand ?by", "stop listening",
					"ill (call|ping|shout at|get back to|let) you( know)?( later)?( (if|when) i need (anything|something|you|more|help|it))?",
					"ill be back", "thats all zen",
				]
			),
			(
				.farewell,
				[
					"(bye|goodbye)( for now)?", "goodnight", "night night", "nighty night",
					"see (you|ya)( later| soon| tomorrow| around| next time)?",
					"(talk|speak|chat)( to you)? (later|soon|tomorrow)", "catch you later",
					"have a (good|great|nice|lovely) (day|night|evening|one|weekend)", "have a goodnight", "take care",
					"ciao", "cya",
					"peace out", "until next time", "sleep well", "sweet dreams",
				]
			),
			(
				.rude,
				[
					"shut (the fuck|the hell|the f|it) up", "shut up", "shut it", "go away", "leave me alone",
					"get lost", "get out( of here)?", "piss off", "(fuck|f) off", "buzz off", "screw off",
					"stop (talking|bothering me)", "be quiet", "quiet", "enough",
				]
			),
			(
				.praise,
				[
					"thats (great|perfect|good|amazing|awesome|incredible|wonderful|brilliant|fantastic|nice|cool|helpful|lovely|excellent|exactly it|exactly what i (wanted|needed)|what i (wanted|needed)|(very|so|super) helpful)",
					"this is (great|perfect|amazing|awesome|helpful)",
					"(great|good|nice|awesome|perfect|excellent|amazing) (job|work|stuff)", "well done", "nice one",
					"good one", "youre (the best|awesome|amazing|a star|a lifesaver|great|brilliant)", "you rock",
					"(i )?love it", "(that|it) (works|worked|helps|helped)",
					"that was (quick|fast|great|helpful|perfect)",
					"(that|it) looks (great|good|perfect)",
				]
			),
			(
				.ack,
				[
					"got it", "i see", "makes sense", "that makes sense", "sounds (good|great|perfect)", "fair enough",
					"will do", "no problem", "no worries", "thats (fine|right|correct|okay|ok)",
					"(im|were) (good|fine|okay|ok)( here)?",
				]
			),
			(.decline, ["no", "nope", "nah", "no no", "not really", "negative"]),
		]
		return table.flatMap { part, patterns in
			// Longest first: ICU takes the first alternative that matches, and a phrase must end on a word boundary.
			let sorted = patterns.sorted { $0.count > $1.count }
			let regex = try! NSRegularExpression(pattern: "^(?:\(sorted.joined(separator: "|")))(?= |$)")
			return [(part, regex)]
		}
	}()
}

/// When Zen listens for an answer after a reply, without the talk key (Settings → General → Follow-up listening).
enum FollowUp {
	/// The reply ends on a question: Zen is waiting for you.
	static func asksQuestion(_ reply: String) -> Bool {
		let trimmed = reply.trimmingCharacters(
			in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'”’)]*_")))
		return trimmed.hasSuffix("?")
	}

	static func shouldListen(after reply: String, mode: FollowUpMode) -> Bool {
		switch mode {
		case .never: return false
		case .always: return true
		case .whenAsked: return asksQuestion(reply)
		}
	}
}
