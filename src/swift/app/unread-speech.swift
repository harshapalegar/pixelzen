import Foundation

/// What you've said that Zen hasn't acted on yet: each is read to the end and checked against the Mac's own sound, then
/// acted on, in the order you said them (pure, tested).
///
/// What was still being read when you began to say the next thing used to be dropped: the second of two quick dictations
/// lost the first, and a long one takes a second or two to read.
struct UnreadSpeech<Utterance: AnyObject> {
	/// One that takes long to read holds up what was said after it this long at most.
	static var patience: TimeInterval { 3 }

	private struct Entry {
		let utterance: Utterance
		/// Its words, once it has been read.
		var text: String?
		var readAt = Date.distantFuture
	}
	private var entries: [Entry] = []

	var isEmpty: Bool { entries.isEmpty }
	var utterances: [Utterance] { entries.map(\.utterance) }
	/// Something has been read that waits for what was said before it.
	var isHeldUp: Bool { entries.contains { $0.text != nil } }

	func contains(_ utterance: Utterance) -> Bool { entries.contains { $0.utterance === utterance } }

	mutating func add(_ utterance: Utterance) {
		guard !contains(utterance) else { return }
		entries.append(Entry(utterance: utterance))
	}

	/// It has been read. One that was taken back meanwhile (Esc, Stop) stays taken back.
	mutating func read(_ utterance: Utterance, as text: String, at now: Date = Date()) {
		guard let index = entries.firstIndex(where: { $0.utterance === utterance }) else { return }
		entries[index].text = text
		entries[index].readAt = now
	}

	/// The next to act on: the first you said, once it has been read, or one that has waited long enough for those
	/// before it. It's no longer unread.
	mutating func next(at now: Date = Date()) -> (utterance: Utterance, text: String)? {
		for (index, entry) in entries.enumerated() {
			guard let text = entry.text, index == 0 || now.timeIntervalSince(entry.readAt) >= Self.patience else {
				continue
			}
			entries.remove(at: index)
			return (entry.utterance, text)
		}
		return nil
	}

	/// Takes back those that match, and returns them.
	@discardableResult mutating func remove(where matches: (Utterance) -> Bool = { _ in true }) -> [Utterance] {
		let removed = utterances.filter(matches)
		entries.removeAll { entry in removed.contains { $0 === entry.utterance } }
		return removed
	}
}

/// The end of what you say as you let go of the key (pure, tested). The mic hands its sound on every 40 ms, and a
/// Bluetooth headset's comes up to a quarter of a second late: the last word's end was cut off ("another" was heard as
/// "ano"). While you're still heard talking, the mic stays open that much longer. After a pause there's nothing to wait
/// for: what you said goes out at once.
enum LastWord {
	static let seconds: TimeInterval = 0.1
	static let bluetoothSeconds: TimeInterval = 0.25

	/// `isOnMic`: it's heard from an open mic (not from a file, or as scripted).
	static func tailSeconds(isTalking: Bool, isBluetooth: Bool, isOnMic: Bool) -> TimeInterval {
		guard isTalking, isOnMic else { return 0 }
		return isBluetooth ? bluetoothSeconds : seconds
	}
}
