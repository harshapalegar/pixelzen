import Foundation

struct Walkthrough: Codable, Equatable {
	static let stepLimit = 20
	static let detourLimit: TimeInterval = 10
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
		case .stop, .detour, .resume:
			return nil
		}
	}

	func pausedForRestore() -> Self {
		var saved = self
		if saved.phase != .finished { saved.phase = .paused }
		return saved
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

	static func classify(_ text: String) -> Self? {
		let said = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
		switch said {
		case "next", "done": return .next
		case "back": return .back
		case "skip": return .skip
		case "stop": return .stop
		case "continue": return .resume
		case "try again", "retry": return .retry
		default: return nil
		}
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
