import Foundation

/// Which replies are still wanted, and which of those are said as they're written. Each request has a number, and
/// what the engine sends back carries the number of the request it answers: the latest one, when a request sent in the
/// middle of a turn was taken into it.
///
/// Before, whatever came back was taken for the latest request's: one that was on its way when you said stop was said
/// as the answer to what you asked next.
struct ReplyVoice {
	/// Stopped with everything else: nothing that comes for requests up to this one is said or shown.
	private(set) var stoppedSeq = 0
	/// Dropped one at a time: you cut the reply off, or talked on after your request went out early.
	private var droppedSeqs: Set<Int> = []
	/// Stopped (Esc, typing, dictating, the Mac going to sleep) while they were still being written: what's left isn't
	/// spoken, and once it's all written it's shown once, quietly. The next sentence to arrive started talking again,
	/// and the finished reply was said from the start.
	private var silencedSeqs: Set<Int> = []
	/// The reply being written began while you were talking, or Zen was saying something else: it's said whole once
	/// it's done. Started later, from wherever it had got to, it was missing its beginning.
	private var missedSeq: Int?

	/// What to do with a sentence of a reply that's still being written.
	enum Sentence: Equatable {
		/// Nothing: it isn't wanted, or it's said (or shown) with the rest.
		case leave
		/// Goes on with the reply being said.
		case add
		/// The reply's first: said now if Zen is free to.
		case begin
	}

	/// Everything up to request `seq` was stopped.
	mutating func stopped(upTo seq: Int) {
		stoppedSeq = max(stoppedSeq, seq)
		if let missed = missedSeq, missed <= seq { missedSeq = nil }
	}

	/// The reply to request `seq` isn't wanted any more.
	mutating func dropped(seq: Int) {
		droppedSeqs = Self.recent(droppedSeqs, upTo: seq)
		if missedSeq == seq { missedSeq = nil }
	}

	/// The reply to request `seq` was stopped mid-writing.
	mutating func silenced(seq: Int) { silencedSeqs = Self.recent(silencedSeqs, upTo: seq) }

	/// The reply to request `seq` began and couldn't be said.
	mutating func missed(seq: Int) { missedSeq = max(missedSeq ?? seq, seq) }

	/// Whether what comes for request `seq` is still wanted. `nil`: nobody asked for it (a background command ended).
	func isWanted(seq: Int?) -> Bool {
		guard let seq else { return true }
		return seq > stoppedSeq && !droppedSeqs.contains(seq)
	}

	func isSilenced(seq: Int) -> Bool { silencedSeqs.contains(seq) }

	/// A sentence of the reply to request `seq`; `saying`: the request whose reply is being said as it's written.
	func sentence(of seq: Int, saying: Int?) -> Sentence {
		guard isWanted(seq: seq), !isSilenced(seq: seq) else { return .leave }
		if let saying { return seq >= saying ? .add : .leave }
		// Still the same turn until its result is in, whichever request it answers by now.
		return missedSeq == nil ? .begin : .leave
	}

	/// The result for request `seq` is in: the next sentence begins another reply.
	mutating func finished(seq: Int) {
		if let missed = missedSeq, seq >= missed { missedSeq = nil }
	}

	/// The engine has nothing left to do: whatever was missed is over.
	mutating func quiet() { missedSeq = nil }

	/// The finished reply is being shown: whether it was silenced (then it isn't said). Forgets it.
	mutating func shown(seq: Int) -> Bool { silencedSeqs.remove(seq) != nil }

	/// With `seq`, and without those long over: a stopped request may never finish.
	private static func recent(_ seqs: Set<Int>, upTo seq: Int) -> Set<Int> {
		seqs.union([seq]).filter { $0 > seq - 50 }
	}
}

/// Tracks a reply streaming visually sentence by sentence into the notch card in Silent mode or on a muted Mac (T1).
/// Coordinates with `ReplyVoice` so stale sequences, Esc, and new requests never flash old or duplicated text.
struct VisualReplyStream: Equatable {
	private(set) var seq: Int?
	private(set) var sentences: [String] = []
	private(set) var prompt = ""
	private(set) var clearedUpToSeq = 0

	var isActive: Bool { seq != nil }
	var text: String { sentences.joined(separator: " ") }

	/// Processes an incoming sentence for `seq`. Returns the full display text to stream into the notch, or nil if ignored.
	mutating func receive(
		sentence: String, seq: Int, prompt: String, isFree: Bool, replies: inout ReplyVoice
	) -> String? {
		let trimmed = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty, seq > clearedUpToSeq else { return nil }
		switch replies.sentence(of: seq, saying: self.seq) {
		case .leave:
			return nil
		case .add:
			guard self.seq != nil else { return nil }
			self.seq = seq
			if !prompt.isEmpty { self.prompt = prompt }
			sentences.append(trimmed)
			return text
		case .begin:
			guard isFree else {
				replies.missed(seq: seq)
				return nil
			}
			self.seq = seq
			self.prompt = prompt
			sentences = [trimmed]
			return text
		}
	}

	/// Finalizes an active visual stream when `.result` lands, replacing rather than appending so text is never duplicated.
	mutating func finish(resultText: String, seq: Int?) -> (wasStreaming: Bool, text: String, prompt: String) {
		guard let activeSeq = self.seq, let seq, seq >= activeSeq else {
			return (false, resultText, prompt)
		}
		let finalPrompt = prompt
		let streamed = text
		clear(upTo: seq)
		let finalText = resultText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? streamed : resultText
		return (true, finalText, finalPrompt)
	}

	/// Clears the active visual stream (Esc, Stop, or a new request). Late sentences up to `seq` are ignored.
	mutating func clear(upTo seq: Int? = nil) {
		if let seq { clearedUpToSeq = max(clearedUpToSeq, seq) }
		self.seq = nil
		sentences = []
		prompt = ""
	}
}
