import Foundation

/// Who Esc stops while Zen is at rest (docs/zen/FOUNDATION-PLAN.md §4): whatever used the screen in the last few
/// seconds, as the "Zen is using your screen · Esc to stop" notice says. Your own request counts while it works out of
/// sight; a task counts unless a card is open, which Esc closes first. Nobody: Esc closes what's showing, as before.
enum EscapeStop {
	struct Whom: Equatable {
		/// Your request, working out of sight: everything stops.
		var isYours = false
		/// The tasks that stop.
		var jobs: [String] = []

		var isNobody: Bool { !isYours && jobs.isEmpty }
	}

	/// `usedAt`: when each last used the screen ("" for your request, a task by its id); `tasks`: the tasks going.
	static func whom(
		isWorking: Bool, isCardOpen: Bool, tasks: [String], usedAt: [String: Date], now: Date = Date(),
		within: TimeInterval
	) -> Whom {
		let since = now.addingTimeInterval(-within)
		let isRecent = { (owner: String) in (usedAt[owner] ?? .distantPast) > since }
		return Whom(isYours: isWorking && isRecent(""), jobs: isCardOpen ? [] : tasks.filter(isRecent))
	}
}
