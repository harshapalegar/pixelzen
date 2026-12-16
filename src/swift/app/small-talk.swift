import Foundation

#if canImport(FoundationModels)
	import FoundationModels
#endif

/// Small talk ("hi", "how are you", "what can you do") answered on the Mac by Apple's on-device model: about half a
/// second, nothing leaves the Mac, nothing spent from your plan. Text only: voice stays on Parakeet and Kokoro. Where
/// the model isn't available (macOS before 26, Apple Intelligence off), it goes to the engine as before
/// (docs/zen/SPEED-PLAN.md R6.2).
enum SmallTalk {
	/// Only whole utterances that are clearly chat; anything with a request in it goes to the engine. Thanks, "that's
	/// all" and goodbyes never get here: they end the conversation (`Closer`).
	static func isSmallTalk(text: String) -> Bool {
		let said = normalized(text)
		guard !said.isEmpty, said.split(separator: " ").count <= 8 else { return false }
		let patterns = [
			"(hi|hello|hey|yo|good (morning|afternoon|evening))( there)?",
			"(how are you|how are you doing|hows it going|whats up|how do you do)( today)?",
			"(who are you|what are you|whats your name|what is your name|what should i call you)",
			"(what can you do|what are you able to do|how can you help( me)?)",
		]
		return patterns.contains { said.range(of: "^(\($0))$", options: .regularExpression) != nil }
	}

	/// Lower case, no punctuation, and "Zen" / "please" around it dropped: "Hi Zen!" → "hi".
	static func normalized(_ text: String) -> String {
		var said = text.lowercased().replacingOccurrences(of: "’", with: "").replacingOccurrences(of: "'", with: "")
			.components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted).joined(separator: " ")
			.split(separator: " ").joined(separator: " ")
		said = said.replacingOccurrences(of: #"^((zen|please) )+"#, with: "", options: .regularExpression)
		said = said.replacingOccurrences(of: #"( (zen|please))+$"#, with: "", options: .regularExpression)
		return said
	}

	/// Whether the on-device model can answer right now.
	static var isAvailable: Bool {
		#if canImport(FoundationModels)
			if #available(macOS 26.0, *) { return SystemLanguageModel.default.isAvailable }
		#endif
		return false
	}

	/// Zen's reply, or nil (not available, too slow, or it failed): the engine answers instead.
	static func reply(to text: String) async -> String? {
		#if canImport(FoundationModels)
			if #available(macOS 26.0, *) {
				guard SystemLanguageModel.default.isAvailable else { return nil }
				let session = LanguageModelSession(instructions: instructions)
				// By the clock: a model that doesn't notice it was cancelled held your "hi" for as long as it took.
				let reply = try? await Deadline.run(within: Constants.smallTalkTimeoutSeconds, stopsLate: true) {
					try await session.respond(to: text).content
				}
				return reply.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap {
					$0.isEmpty ? nil : $0
				}
			}
		#endif
		return nil
	}

	private static let instructions = """
		You are Zen, a voice assistant that lives in the Mac's notch, part of PixelZen. You're calm, capable and dryly \
		witty, never sycophantic. The user is making small talk out loud. Reply in one short spoken sentence, at most \
		15 words: no emoji, no lists, no questions back unless they asked one. If they ask what you can do: you can \
		run things on their Mac by voice (apps, files, the browser, settings), answer questions, and work on tasks in \
		the background.
		"""
}
