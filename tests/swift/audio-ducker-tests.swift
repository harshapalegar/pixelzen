import Foundation
import Testing

@testable import PixelZen

@Suite struct AudioDuckerTests {
	/// Runs the ramp for `seconds` at 48 kHz and returns the last gain.
	private func run(ramp: AudioDucker.Ramp, seconds: Double) -> Float {
		let frames = Int(seconds * 48_000)
		let gains = UnsafeMutablePointer<Float>.allocate(capacity: frames)
		defer { gains.deallocate() }
		ramp.advance(frames: frames, sampleRate: 48_000, gains: gains)
		return gains[frames - 1]
	}

	@Test func fadesDownInABreathAndUpGently() {
		let ramp = AudioDucker.Ramp()
		ramp.target = 0.2
		#expect(run(ramp: ramp, seconds: 0.15) > 0.3)  // halfway down, not there yet
		#expect(abs(run(ramp: ramp, seconds: 0.16) - 0.2) < 0.001)  // down within 0.3 s
		ramp.target = 1
		#expect(run(ramp: ramp, seconds: 0.6) < 0.9)  // still rising after half its fade
		#expect(abs(run(ramp: ramp, seconds: 0.61) - 1) < 0.001)  // back up within 1.2 s
		#expect(ramp.gain >= 0.999)
	}

	@Test func aNewTapStartsFromFullLevel() {
		let ramp = AudioDucker.Ramp()
		ramp.target = 0.2
		_ = run(ramp: ramp, seconds: 0.5)
		ramp.loudest = 0.5
		ramp.reset()
		#expect(ramp.gain == 1)
		#expect(ramp.loudest == 0)
		#expect(run(ramp: ramp, seconds: 0.001) > 0.99)  // fades down from full again, no jump
	}

	@Test func aNewTargetMidFadeStartsFromWhereTheGainIs() {
		let ramp = AudioDucker.Ramp()
		ramp.target = 0
		let halfway = run(ramp: ramp, seconds: 0.15)
		ramp.target = 1
		let next = run(ramp: ramp, seconds: 0.001)
		#expect(abs(next - halfway) < 0.01)  // no jump when the direction changes
	}
}

/// "Pause media": players Zen paused to listen are playing, as far as you're concerned.
@Suite struct HeldPlayersTests {
	@Test func pausingTheMusicLeavesItPaused() {
		for media in [QuickCommand.Media.pause, .playPause] {
			let ducker = AudioDucker(paused: [.music, .spotify])
			#expect(ducker.take(media))  // the key would have started them
			#expect(ducker.pausedPlayers.isEmpty)  // and they aren't started again afterwards
			#expect(!ducker.take(media))  // nothing held any more: the key is pressed as ever
		}
	}

	@Test func playingItNeedsNothing() {
		let ducker = AudioDucker(paused: [.music])
		#expect(ducker.take(.play))
		#expect(ducker.pausedPlayers == [.music])  // started again when Zen is done
	}

	@Test func anotherTrackIsStillAskedFor() {
		let ducker = AudioDucker(paused: [.music])
		#expect(!ducker.take(.next))
		#expect(!ducker.take(.previous))
		#expect(ducker.pausedPlayers == [.music])
	}

	@Test func withNothingHeldEveryKeyIsPressed() {
		let ducker = AudioDucker()
		for media in [QuickCommand.Media.play, .pause, .playPause, .next, .previous] { #expect(!ducker.take(media)) }
	}

	@Test func noKeyIsPressedForPlayersZenHolds() {
		let before = QuickCommand.heldPlayers
		defer { QuickCommand.heldPlayers = before }
		var pressed: [QuickCommand.Media] = []
		func press(_ media: QuickCommand.Media) -> Bool {
			pressed.append(media)
			return true
		}
		QuickCommand.heldPlayers = { $0 == .pause }
		#expect(QuickCommand.media(.pause).run(pressing: press) == "Done.")
		#expect(pressed.isEmpty)  // play/pause would have started them
		#expect(QuickCommand.media(.next).run(pressing: press) == "Next one.")
		#expect(pressed == [.next])
		QuickCommand.heldPlayers = nil
		#expect(QuickCommand.media(.pause).run(pressing: press, mayBePlaying: { true }) == "Done.")
		#expect(pressed == [.next, .pause])
		// A key macOS drops (no Accessibility): not "Done", the engine gets the request.
		#expect(QuickCommand.media(.pause).run(pressing: { _ in false }, mayBePlaying: { true }) == nil)
	}

	/// The key plays what it pauses: "pause", with nothing playing, opened Music and played it.
	@Test func pauseWithNothingPlayingPressesNothing() {
		let before = QuickCommand.heldPlayers
		defer { QuickCommand.heldPlayers = before }
		QuickCommand.heldPlayers = nil
		var pressed: [QuickCommand.Media] = []
		func press(_ media: QuickCommand.Media) -> Bool {
			pressed.append(media)
			return true
		}
		#expect(QuickCommand.media(.pause).run(pressing: press, mayBePlaying: { false }) == "Nothing's playing.")
		#expect(pressed.isEmpty)
		// Asked for, playing starts it as before, and the play/pause key is the key.
		#expect(QuickCommand.media(.play).run(pressing: press, mayBePlaying: { false }) == "Done.")
		#expect(QuickCommand.media(.playPause).run(pressing: press, mayBePlaying: { false }) == "Done.")
		#expect(pressed == [.play, .playPause])
	}

	@Test func onlyWhatsCertainSaysNothingIsPlaying() {
		#expect(!NowPlaying.mayBePlaying(isSoundGoingOut: false, openApps: ["com.google.Chrome", "com.apple.finder"]))
		#expect(NowPlaying.mayBePlaying(isSoundGoingOut: true, openApps: []))
		#expect(NowPlaying.mayBePlaying(isSoundGoingOut: nil, openApps: []))  // Core Audio couldn't tell
		// They can play on other speakers, where the Mac hears nothing.
		for app in ["com.apple.Music", "com.spotify.client", "com.apple.Safari", "com.apple.TV"] {
			#expect(NowPlaying.mayBePlaying(isSoundGoingOut: false, openApps: [app]))
		}
	}
}

@Suite struct AudioCaptureRestartTests {
	private let mic = CaptureFormat(sampleRate: 48_000, channels: 1)

	@Test func aNoticeAboutSomethingElseKeepsTheMicOpen() {
		// Ducking creates its private output device: the notice comes, the input is untouched.
		#expect(CapturePlan.response(open: 81, openFormat: mic, target: 81, targetFormat: mic) == .keep)
	}

	@Test func aRealInputChangeIsFollowed() {
		#expect(CapturePlan.response(open: 81, openFormat: mic, target: 92, targetFormat: mic) == .reopen(92))
		let resampled = CaptureFormat(sampleRate: 44_100, channels: 1)
		#expect(CapturePlan.response(open: 81, openFormat: mic, target: 81, targetFormat: resampled) == .reformat)
	}
}

@Suite struct ParakeetPaddingTests {
	@Test func aQuickYesIsPaddedToWhatParakeetAccepts() {
		let yes = [Float](repeating: 0.1, count: 3_000)  // under 0.2 s
		let padded = ParakeetEngine.padded(yes)
		#expect(padded.count == ParakeetEngine.minimumSamples)
		#expect(Array(padded.prefix(3_000)) == yes)
		let long = [Float](repeating: 0.1, count: 20_000)
		#expect(ParakeetEngine.padded(long) == long)
	}
}
