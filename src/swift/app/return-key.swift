import Foundation

/// When Return answers a confirm card.
///
/// While it does, Return is taken from every other app, and a card can come up at any moment: a task asks while you're
/// writing a message. The Return that was to send it allowed whatever the card asked, before you'd seen it. So it answers
/// only while you're waiting for Zen: since you last asked Zen something (or answered a card) you've pressed no key and
/// no mouse button, and since the card came up nothing else has come in front (another app, or another Space). Otherwise
/// the card takes a click, or a "yes" with the talk key held.
struct ReturnKey {
	/// You asked Zen something, or answered a card.
	private(set) var withZenAt = Date.distantPast
	/// The card on screen came up.
	private(set) var cardAt = Date.distantPast

	/// Longer than this with nothing done, and you may be somewhere else entirely.
	static let waitSeconds: TimeInterval = 120
	/// A card can't have been read any sooner: a second press of Return was for the one before it.
	static let readSeconds: TimeInterval = 0.6
	/// Typing that went on right up to a follow-up's start goes on into it.
	static let typingSeconds: TimeInterval = 3

	mutating func wasWithZen(at date: Date = Date()) { withZenAt = max(withZenAt, date) }

	mutating func cardCameUp(at date: Date = Date()) { cardAt = date }

	/// Whether Return is the card's; `handsOnAt`: when you last pressed a key or a mouse button; `movedAt`: when another
	/// app or Space last came in front (an app that comes forward by itself, a swipe to another desktop: no press, but
	/// a Return now is for what's in front).
	func answersCard(handsOnAt: Date, movedAt: Date = .distantPast, now: Date = Date()) -> Bool {
		handsOnAt <= withZenAt && movedAt <= cardAt && now.timeIntervalSince(withZenAt) < Self.waitSeconds
	}

	/// Whether a press of it now is an answer to the card, which has been there long enough to be read.
	func hasBeenRead(now: Date = Date()) -> Bool { now.timeIntervalSince(cardAt) >= Self.readSeconds }

	/// Whether Return sends what you say to a follow-up that began then: not while you're typing somewhere else.
	static func sendsFollowUp(startedAt: Date, handsOnAt: Date) -> Bool {
		handsOnAt <= startedAt.addingTimeInterval(-typingSeconds)
	}
}
