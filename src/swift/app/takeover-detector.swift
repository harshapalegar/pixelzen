import CoreGraphics
import Foundation

/// One input event of yours or Zen's, as the `HandsOnWatch` taps see it.
struct InputSample: Equatable, Sendable {
	enum Kind: Equatable, Sendable {
		case moved
		case dragged
		case pressed
		case key
		case scrolled
	}

	var kind: Kind
	/// Global point, top-left origin (for moves and drags).
	var location: CGPoint
	/// `ProcessInfo.processInfo.systemUptime`.
	var at: TimeInterval
	/// Sent by Zen itself (the event's source pid is Zen's).
	var isZens: Bool
}

/// What the takeover detector decided.
enum TakeoverEvent: Equatable, Sendable {
	/// You took the mouse or the keyboard back.
	case took(kind: InputSample.Kind, at: TimeInterval)
}

enum TakeoverDefaults {
	/// Your pointer moving this far…
	static let distance: CGFloat = 24
	/// …within this window counts as taking over.
	static let window: TimeInterval = 0.15
}

/// A press, drag, key or scroll of yours is enough. For pointer moves, measure from your earliest point still in the
/// window, so a little back and forth on the trackpad never adds up to taking over
/// (docs/zen/LIVE-SCREEN-PLAN.md, part P1).
struct TakeoverDetector {
	private var moves: [InputSample] = []

	mutating func reset() {
		moves.removeAll(keepingCapacity: true)
	}

	mutating func feed(_ sample: InputSample) -> TakeoverEvent? {
		guard !sample.isZens else { return nil }
		if sample.kind == .moved {
			let cutoff = sample.at - TakeoverDefaults.window
			while let first = moves.first, first.at < cutoff { moves.removeFirst() }
			moves.append(sample)
			guard let start = moves.first?.location,
				hypot(sample.location.x - start.x, sample.location.y - start.y) >= TakeoverDefaults.distance
			else { return nil }
		}
		return .took(kind: sample.kind, at: sample.at)
	}

	/// Owners that recently acted on the screen ("" for your request, or background task ids), defaulting to `[""]`.
	static func owners(
		usedAt: [String: Date], now: Date = Date(), within: TimeInterval = GlowSchedule.thinkingSeconds
	) -> [String] {
		let since = now.addingTimeInterval(-within)
		let recent = usedAt.compactMap { owner, at in at > since ? owner : nil }.sorted()
		return recent.isEmpty ? [""] : recent
	}
}

/// Thread-safe takeover gate fed on `HandsOnWatch`'s tap thread and armed/disarmed on the main thread.
/// Disarms itself immediately after the first trigger so a burst of mouse events yields at most once.
final class TakeoverGuard: @unchecked Sendable {
	private let lock = NSLock()
	private var detector = TakeoverDetector()
	private var armed = false

	var isArmed: Bool {
		get { lock.withLock { armed } }
		set {
			lock.withLock {
				armed = newValue
				detector.reset()
			}
		}
	}

	func feed(_ sample: InputSample) -> TakeoverEvent? {
		lock.withLock {
			guard armed, let event = detector.feed(sample) else { return nil }
			armed = false
			detector.reset()
			return event
		}
	}
}
