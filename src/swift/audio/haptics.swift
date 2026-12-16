import AppKit
import Foundation

/// Subtle Force Touch trackpad taps at key discrete transitions (docs/zen/LIVE-SCREEN-PLAN.md, part P1).
/// Silent no-op on hardware without a Force Touch trackpad or when `Config.isHapticsEnabled` is off.
/// Never call inside per-frame or tight loops.
enum Haptics {
	typealias Performer =
		@Sendable (
			NSHapticFeedbackManager.FeedbackPattern, NSHapticFeedbackManager.PerformanceTime
		) -> Void

	private static let lock = NSLock()
	nonisolated(unsafe) private static var _isEnabled: () -> Bool = { Config.stored().isHapticsEnabled }
	nonisolated(unsafe) private static var _perform: Performer = Self.defaultPerformer

	static let defaultPerformer: Performer = { pattern, time in
		if Thread.isMainThread {
			NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: time)
		} else {
			DispatchQueue.main.async {
				NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: time)
			}
		}
	}

	/// Gate checked before each tap; `Controller` keeps this in sync with live `config.isHapticsEnabled`.
	static var isEnabled: () -> Bool {
		get { lock.withLock { _isEnabled } }
		set { lock.withLock { _isEnabled = newValue } }
	}

	/// Injectable performer for tests; defaults to `NSHapticFeedbackManager.defaultPerformer`.
	static var perform: Performer {
		get { lock.withLock { _perform } }
		set { lock.withLock { _perform = newValue } }
	}

	/// Performs a single haptic tap when enabled.
	static func tap(
		_ pattern: NSHapticFeedbackManager.FeedbackPattern,
		isEnabled enabledOverride: (() -> Bool)? = nil,
		performer performerOverride: Performer? = nil
	) {
		let (enabled, performer) = lock.withLock {
			(enabledOverride ?? _isEnabled, performerOverride ?? _perform)
		}
		guard enabled() else { return }
		performer(pattern, .now)
	}
}
