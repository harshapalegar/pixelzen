import Foundation

struct Walkthrough: Codable, Equatable {
	static let stepLimit = 20
	static let detourLimit: TimeInterval = 10
	/// Paused this long, it leaves the resting notch.
	static let quietAfter: TimeInterval = 60
	/// This long without a step, it ends.
	static let endsAfter: TimeInterval = 3600
	static let failurePrompt = "That didn't work. Try again, or skip it?"

	struct Instruction: Codable, Equatable {
		let caption: String
		let say: String
	}

	enum EvidenceKind: String, Codable {
		case automatic, click, field, navigation, spoken
	}

	struct Step: Codable, Equatable {
		enum Status: String, Codable { case pending, current, done, skipped, failed }

		let instruction: Instruction
		var evidence: EvidenceKind = .automatic
		var status: Status = .pending
	}

	enum Phase: String, Codable { case running, paused, finished }

	enum Move {
		case next, back, skip, stop
		case detour(awayFor: TimeInterval)
		case resume, fail, retry
		/// To any step, after something you said ("I've done that, what about the last one?"), also when paused.
		case jump(to: Int)
	}

	/// A change in guidance. Moves have no effects on the target app in any trust mode.
	enum Change: Equatable {
		case stepDone, stepSkipped, stepChanged, paused, resumed, failed, finished
	}

	let id: UUID
	let goal: String
	private(set) var steps: [Step]
	private(set) var index = 1
	private(set) var phase: Phase = .running
	private(set) var omitted: Int?

	init?(id: UUID = UUID(), goal: String, instructions: [Instruction]) {
		guard !instructions.isEmpty else { return nil }
		self.id = id
		self.goal = goal
		steps = instructions.prefix(Self.stepLimit).map { Step(instruction: $0) }
		steps[0].status = .current
		if instructions.count > steps.count { omitted = instructions.count - steps.count }
	}

	var planNote: String? {
		omitted.map {
			"Kept the first \(Self.stepLimit) steps. \($0) remaining step\($0 == 1 ? " was" : "s were") left out."
		}
	}

	var current: Step { steps[index - 1] }
	var summary: String {
		let done = steps.count(where: { $0.status == .done })
		let skipped = steps.count(where: { $0.status == .skipped })
		return "\(done) done, \(skipped) skipped"
	}

	mutating func setEvidence(_ kind: EvidenceKind) { steps[index - 1].evidence = kind }

	mutating func move(_ move: Move) -> Change? {
		guard phase != .finished else { return nil }
		switch move {
		case .stop:
			if current.status == .current { steps[index - 1].status = .pending }
			phase = .finished
			return .finished
		case .detour(let awayFor):
			guard phase == .running, awayFor > Self.detourLimit else { return nil }
			phase = .paused
			return .paused
		case .resume:
			guard phase == .paused else { return nil }
			phase = .running
			return current.status == .failed ? .failed : .resumed
		case .jump(let target):
			return jump(to: target)
		default:
			guard phase == .running else { return nil }
		}
		switch move {
		case .next:
			guard current.status == .current else { return nil }
			return advance(status: .done, change: .stepDone)
		case .skip:
			return advance(status: .skipped, change: .stepSkipped)
		case .back:
			guard index > 1 else { return nil }
			if current.status == .current || current.status == .failed { steps[index - 1].status = .pending }
			index -= 1
			if current.status == .failed { return .failed }
			steps[index - 1].status = .current
			return .stepChanged
		case .fail:
			guard current.status == .current else { return nil }
			steps[index - 1].status = .failed
			return .failed
		case .retry:
			guard current.status == .failed else { return nil }
			steps[index - 1].status = .current
			return .stepChanged
		case .stop, .detour, .resume, .jump:
			return nil
		}
	}

	func pausedForRestore() -> Self {
		var saved = self
		if saved.phase != .finished { saved.phase = .paused }
		return saved
	}

	/// Going on, the step left counts as done (you said to move on), one that had failed as skipped, and so do those
	/// jumped over. Going back, they're still to do.
	private mutating func jump(to target: Int) -> Change? {
		guard (1...steps.count).contains(target) else { return nil }
		if target > index {
			steps[index - 1].status = current.status == .failed ? .skipped : .done
			for step in index..<(target - 1) where steps[step].status != .done { steps[step].status = .skipped }
		} else if target < index {
			steps[index - 1].status = .pending
		}
		index = target
		steps[index - 1].status = .current
		phase = .running
		return .stepChanged
	}

	private mutating func advance(status: Step.Status, change: Change) -> Change {
		steps[index - 1].status = status
		guard index < steps.count else {
			phase = .finished
			return .finished
		}
		index += 1
		if current.status == .failed { return .failed }
		steps[index - 1].status = .current
		return change
	}

	init(from decoder: Decoder) throws {
		let values = try decoder.container(keyedBy: CodingKeys.self)
		id = try values.decode(UUID.self, forKey: .id)
		goal = try values.decode(String.self, forKey: .goal)
		steps = try values.decode([Step].self, forKey: .steps)
		index = try values.decode(Int.self, forKey: .index)
		phase = try values.decode(Phase.self, forKey: .phase)
		omitted = try values.decodeIfPresent(Int.self, forKey: .omitted)
		guard (1...Self.stepLimit).contains(steps.count), (1...steps.count).contains(index) else {
			throw DecodingError.dataCorruptedError(
				forKey: .index, in: values, debugDescription: "Invalid walkthrough steps.")
		}
	}
}

enum WalkthroughVoiceCommand: Equatable {
	case next, back, skip, stop, resume, retry

	/// Words around a command that don't change it: "Okay, next", "skip it please".
	private static let before: Set<String> = [
		"ok", "okay", "yes", "yeah", "yep", "alright", "great", "cool", "good", "perfect", "so", "now", "and", "then",
		"please", "just", "lets", "hey", "zen",
	]
	private static let after: Set<String> = ["please", "now", "zen", "then"]
	private static let phrases: [Self: Set<String>] = [
		.next: [
			"next", "done", "next step", "next one", "the next one", "the next step", "go to the next step",
			"go to the next one", "go to next step", "move on", "its done", "thats done", "this is done", "im done",
			"all done", "done it", "done that", "did it", "did that", "i did it", "i did that", "ive done it",
			"ive done that",
		],
		.back: ["back", "go back", "go back a step", "go back one step", "previous", "previous step", "previous one"],
		.skip: ["skip", "skip it", "skip this", "skip that", "skip this step", "skip this one", "skip that one"],
		.stop: ["stop", "stop the walkthrough", "end the walkthrough", "close the walkthrough"],
		.resume: [
			"continue", "go on", "carry on", "keep going", "resume", "continue it", "continue others",
			"continue the others", "continue with others", "continue with the others", "continue the rest",
			"continue with the rest", "continue the walkthrough", "resume the walkthrough", "continue the steps",
		],
		.retry: ["try again", "retry", "try it again", "try that again", "one more time"],
	]

	static func classify(_ text: String) -> Self? {
		var words = text.lowercased().replacingOccurrences(of: "['’]", with: "", options: .regularExpression)
			.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
		// A question or a longer sentence is for the AI: "What's next?", "Next time I open this, what do I do?"
		guard words.count <= 8, !text.contains("?") else { return nil }
		while words.count > 1, let first = words.first, before.contains(first) { words.removeFirst() }
		while words.count > 1, let last = words.last, after.contains(last) { words.removeLast() }
		let said = words.joined(separator: " ")
		return phrases.first { $0.value.contains(said) }?.key
	}

	var move: Walkthrough.Move {
		switch self {
		case .next: .next
		case .back: .back
		case .skip: .skip
		case .stop: .stop
		case .resume: .resume
		case .retry: .retry
		}
	}
}
