import Foundation

/// A thread's name: what it's about, from the first real thing asked in it. Every conversation used to be named for
/// the day it started ("MONDAY, 30 NOV"), so a day's threads all looked the same. Spoken requests come with fillers
/// and openers ("Uh, hey Zen, can you uh clear my Netflix stats?"): those go, so the name reads "Clear my Netflix stats".
enum ThreadTitle {
	static let maxLength = 48

	/// The first request worth naming the thread after (small talk is skipped), cleaned and shortened.
	static func make(requests: [String]) -> String? {
		let cleaned = requests.map(clean(text:)).filter { !$0.isEmpty }
		guard let chosen = cleaned.first(where: { !isSmallTalk(text: $0) }) ?? cleaned.first else { return nil }
		return shortened(text: chosen)
	}

	/// Without the wake word, fillers and polite openers; first letter capitalized; no trailing punctuation.
	static func clean(text: String) -> String {
		var t = " " + text.replacingOccurrences(of: "\n", with: " ") + " "
		// Fillers anywhere ("uh", "um"…), with the comma that often follows.
		t = t.replacingOccurrences(
			of: #"(?i)\b(uh+|um+|uhm|erm|hmm+|ah+|er)\b,?"#, with: " ", options: .regularExpression)
		t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
			.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
		// Openers, repeatedly: "Hey Zen, okay so can you please …".
		let openers = [
			#"^(hey|hi|hello|okay|ok|so|well|alright|all right|yo|yeah|yes|oh|ah|and)\b[ ,]*"#,
			#"^zen\b[ ,]*"#,
			// "Zen" as speech-to-text sometimes hears it, when it's who the request is addressed to ("Siri, what…").
			#"^(zan|san|sen|sin|siri|zane|zain|then|ten|yen|zed)\s*[,.!]\s*"#,
			#"^(can|could|would|will) you( please)?\b[ ,]*"#,
			#"^please\b[ ,]*"#,
			#"^i (want|need|would like) you to\b[ ,]*"#,
			#"^(i want to|i need to|i'd like to|help me|let's|let us)\b[ ,]*"#,
		]
		var isChanged = true
		while isChanged {
			isChanged = false
			for opener in openers {
				let next = t.replacingOccurrences(
					of: opener, with: "", options: [.regularExpression, .caseInsensitive])
				if next != t, !next.isEmpty {
					t = next
					isChanged = true
				}
			}
		}
		t = t.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.?!;:")))
		guard let first = t.first else { return "" }
		return first.uppercased() + t.dropFirst()
	}

	/// Greetings, thanks and one-word answers: not what a thread is about.
	static func isSmallTalk(text: String) -> Bool {
		let words = text.lowercased().split { !$0.isLetter && $0 != "'" }
		if words.count <= 7, words.joined(separator: " ").contains("how are you") { return true }
		guard words.count <= 5 else { return false }
		let phrase = words.joined(separator: " ")
		let small = [
			"hi", "hello", "hey", "thanks", "thank you", "ok", "okay", "yes", "yeah", "no", "nope", "bye", "goodbye",
			"good morning", "good night", "good evening", "good afternoon", "how are you", "how are you doing",
			"what's up", "whats up", "sure", "cool", "nice", "great", "stop", "never mind", "nevermind",
			"are you there", "you there", "can you hear me", "test", "testing", "what are you up to",
			"what are you doing", "who are you", "what can you do", "i understand", "understood", "got it", "i see",
			"makes sense", "that's fine", "all good", "perfect", "alright", "no problem", "of course", "right",
		]
		return words.isEmpty || small.contains { phrase == $0 || phrase.hasPrefix($0 + " ") && words.count <= 3 }
			|| phrase.contains("how are you")
	}

	/// Cut at a word, with "…", when longer than `maxLength`.
	static func shortened(text: String) -> String {
		guard text.count > maxLength else { return text }
		let cut = text.prefix(maxLength)
		let atWord = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
		return atWord.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-")) + "…"
	}
}
