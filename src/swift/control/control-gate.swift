/// Who may still have Zen use the Mac (docs/zen/FOUNDATION-PLAN.md §4). Stop shuts it on a task, or on your own request
/// (the conversation, ""), at once: whatever that still asks for is refused, not done, before the brain has even heard
/// of the stop. It opens again when you carry the task on or ask Zen something new; and for a task the brain carries on
/// by itself (the conversation messaged it), when the brain says it runs again after saying it stopped. A "running"
/// sent before the brain heard of the stop is old news, still on its way, and opens nothing.
///
/// Pure: `ComputerControl` holds one and asks it before each action.
struct ControlGate {
	/// What a refused action answers.
	static let refusal = "This was stopped, so Zen didn't do it."

	/// Who is stopped, and whether the brain has said so since (or can no longer say otherwise).
	private var stopped: [String: Bool] = [:]

	/// Whether `owner` (a task's id, or "" for your own request) may act now.
	func allows(_ owner: String) -> Bool { stopped[owner] == nil }

	/// Stopped here: Stop, Esc, a cut-off task. Stopped again before it was carried on, it keeps what the brain said of
	/// the first stop: the brain says nothing of the second.
	mutating func stop(_ owner: String) {
		if stopped[owner] == nil { stopped[owner] = false }
	}

	/// You carried it on (Continue, a message to it) or asked Zen something new: it may act again.
	mutating func carryOn(_ owner: String) { stopped[owner] = nil }

	/// What the brain says of task `job`: going (running, waiting, queued) or not (it stopped, ended or was cut off).
	mutating func brainSays(job: String, isGoing: Bool) {
		guard let hasSaidStopped = stopped[job] else { return }
		if !isGoing {
			stopped[job] = true
		} else if hasSaidStopped {
			stopped[job] = nil  // carried on after its stop: the conversation messaged it
		}
	}

	/// The brain restarted: nothing the old one said is still on its way, so whatever the new one says is news.
	mutating func brainRestarted() {
		for owner in stopped.keys { stopped[owner] = true }
	}
}
