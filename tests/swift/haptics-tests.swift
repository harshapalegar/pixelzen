import AppKit
import Foundation
import Testing

@testable import PixelZen

@Suite(.serialized) struct HapticsTests {
	private final class FakePerformer: @unchecked Sendable {
		private let lock = NSLock()
		private var calls: [(NSHapticFeedbackManager.FeedbackPattern, NSHapticFeedbackManager.PerformanceTime)] = []

		var performer: Haptics.Performer {
			{ [self] pattern, time in
				self.lock.withLock { self.calls.append((pattern, time)) }
			}
		}

		var recorded: [(NSHapticFeedbackManager.FeedbackPattern, NSHapticFeedbackManager.PerformanceTime)] {
			lock.withLock { calls }
		}
	}

	@Test func tapsForwardExactPatternsWhenEnabledAndSkipWhenDisabled() {
		let fake = FakePerformer()
		var enabled = true

		Haptics.tap(.alignment, isEnabled: { enabled }, performer: fake.performer)
		Haptics.tap(.generic, isEnabled: { enabled }, performer: fake.performer)
		enabled = false
		Haptics.tap(.alignment, isEnabled: { enabled }, performer: fake.performer)
		Haptics.tap(.generic, isEnabled: { enabled }, performer: fake.performer)

		let calls = fake.recorded
		#expect(calls.count == 2)
		#expect(calls[0].0 == .alignment && calls[0].1 == .now)
		#expect(calls[1].0 == .generic && calls[1].1 == .now)
	}

	@Test func staticHooksRouteThroughGlobalPerformerAndGate() {
		let previousEnabled = Haptics.isEnabled
		let previousPerform = Haptics.perform
		defer {
			Haptics.isEnabled = previousEnabled
			Haptics.perform = previousPerform
		}

		let fake = FakePerformer()
		Haptics.perform = fake.performer
		Haptics.isEnabled = { false }
		Haptics.tap(.alignment)
		#expect(fake.recorded.isEmpty)

		Haptics.isEnabled = { true }
		Haptics.tap(.alignment)
		Haptics.tap(.generic)
		#expect(fake.recorded.map(\.0) == [.alignment, .generic])
	}

	@Test func yieldedAndQuieterSentChimesHaveExpectedSoundsAndVolumes() {
		#expect(Chime.yielded.soundName == "Tink")
		#expect(abs(Chime.yielded.volume - 0.22) < 1e-5)
		#expect(Chime.sent.soundName == "Pop")
		#expect(Chime.sent.volume < 1.0 && abs(Chime.sent.volume - 0.65) < 1e-5)
		#expect(FileManager.default.fileExists(atPath: "/System/Library/Sounds/\(Chime.yielded.rawValue).aiff"))
	}

	@Test func pointerPaceAndHapticsConfigDefaultsAndPatching() throws {
		let defaults = Config()
		#expect(defaults.pointerPace == .normal)
		#expect(defaults.isHapticsEnabled == true)

		let unknownPace = try Config.decoded(data: Data(#"{"pointerPace": "warp", "isHapticsEnabled": false}"#.utf8))
		#expect(unknownPace.pointerPace == .normal)
		#expect(unknownPace.isHapticsEnabled == false)

		let patched = try #require(
			DevConfigPatch.apply(json: #"{"pointerPace": "slow", "isHapticsEnabled": false}"#, to: defaults))
		#expect(patched.pointerPace == .slow)
		#expect(patched.isHapticsEnabled == false)
	}
}
