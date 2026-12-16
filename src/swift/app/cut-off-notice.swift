/// What the card says when Zen's brain comes back with tasks it found cut off (a crash, a quit, a restart), and what
/// Zen says aloud with it. It's told once, with Continue; each task's card in the island keeps Continue and Discard.
enum CutOffNotice {
	struct Task: Equatable {
		let name: String
		/// The steps it had done.
		let step: Int
		/// The engine it ran on (`EngineID`'s raw value): only that one can carry it on.
		var engine = EngineID.claude.rawValue
	}

	struct Words: Equatable {
		let label: String
		let text: String
		/// The task's name, or the names.
		let detail: String
		let primary: String
		/// Nil: the primary button only (OK).
		let secondary: String?
		/// Said aloud as the card shows. It points at the card rather than asking: Zen isn't listening for an answer.
		let spoken: String
	}

	/// `engine`: the one Zen runs on now. A task carries on only on the engine it ran on: those that ran on this one are
	/// offered Continue, and for the others the card says which engine to switch to.
	static func words(for tasks: [Task], engine: String) -> Words {
		let isOne = tasks.count == 1
		let label = isOne ? "Task cut off" : "\(tasks.count) tasks cut off"
		let what: String
		if isOne, let step = tasks.first?.step {
			what =
				step > 0 ? "Zen restarted in the middle of it, after step \(step)." : "Zen restarted just as it began."
		} else {
			what = "Zen restarted in the middle of them."
		}
		let (it, they) = isOne ? ("it", "it") : ("them", "they")
		let told =
			isOne
			? "A task was cut off when I restarted: \(names(tasks))."
			: "\(tasks.count) tasks were cut off when I restarted: \(names(tasks))."
		let others = tasks.filter { $0.engine != engine }
		if let other = others.first.map({ title(of: $0.engine) }) {
			guard others.count < tasks.count else {
				return Words(
					label: label,
					text: "\(what) \(isOne ? "It" : "They") ran on \(other): switch to \(other) to carry \(it) on.",
					detail: names(tasks), primary: "OK", secondary: nil,
					spoken: "\(told) \(isOne ? "It" : "They") ran on \(other), so switch to \(other) to carry \(it) on."
				)
			}
			// Some ran on each (the engine was changed while they ran): Continue carries on the ones that ran on this one.
			let here = tasks.count - others.count
			let ones = here == 1 ? "the one" : "the \(here)"
			return Words(
				label: label,
				text:
					"\(what) Carry on \(ones) that ran on \(title(of: engine))? For \(names(others)), switch to \(other).",
				detail: names(tasks), primary: "Continue", secondary: "Not now",
				spoken: "\(told) Press Continue to carry on \(ones) that ran on \(title(of: engine)).")
		}
		let primary = isOne ? "Continue" : "Continue all"
		return Words(
			label: label, text: "\(what) Carry \(it) on where \(they) stopped?", detail: names(tasks),
			primary: primary, secondary: "Not now", spoken: "\(told) Press \(primary) to carry \(it) on.")
	}

	/// "Claude", "ChatGPT", or the name a newer PixelZen gave its engine.
	static func title(of engine: String) -> String { EngineID(rawValue: engine)?.title ?? engine }

	/// "Rename files", "Rename files and Weekly report", "A, B and C", "A, B and 2 more".
	static func names(_ tasks: [Task]) -> String {
		let names = tasks.map(\.name)
		switch names.count {
		case 0: return ""
		case 1: return names[0]
		case 2, 3: return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
		default: return names.prefix(2).joined(separator: ", ") + " and \(names.count - 2) more"
		}
	}
}
