import Testing

@testable import PixelZen

/// A muted Mac keeps the reply on screen, with Copy and Turn sound up (FOUNDATION-PLAN §11).
@Suite struct MutedMacTests {
	@Test func whatCountsAsMuted() {
		#expect(SoundOutput.isSilent(mute: true, volume: 0.5))
		#expect(SoundOutput.isSilent(mute: false, volume: 0))
		#expect(SoundOutput.isSilent(mute: nil, volume: 0.005))
		#expect(SoundOutput.isSilent(mute: true, volume: nil))
		#expect(!SoundOutput.isSilent(mute: false, volume: 0.38))
		#expect(!SoundOutput.isSilent(mute: false, volume: 1 / 16))  // the menu bar's lowest step is heard
		// An output that can't tell (HDMI, some USB speakers) counts as heard.
		#expect(!SoundOutput.isSilent(mute: nil, volume: nil))
		#expect(!SoundOutput.isSilent(mute: false, volume: nil))
	}

	/// "What time is it", "talk faster", small talk: shown with Turn sound up rather than said to nobody.
	@Test func ownRepliesOnAMutedMac() {
		let said = "It's 2:20."
		func after(_ reply: String?, stopped: Bool = false, free: Bool = true, silent: Bool = false, muted: Bool = true)
			-> OwnReply
		{
			OwnReply.after(reply, wasStopped: stopped, isFree: free, isSilentMode: silent, isMuted: muted)
		}
		#expect(after(said) == .muted(said))
		#expect(after(said, muted: false) == .say(said))
		// Silent mode, or Zen busy with you, shows it as before; stopped, nothing; one it couldn't do, the engine.
		#expect(after(said, silent: true) == .show(said))
		#expect(after(said, free: false) == .show(said))
		#expect(after(said, stopped: true) == .nothing)
		#expect(after("") == .nothing)
		#expect(after(nil) == .askEngine)
	}

	/// Reading the real output never fails, whatever this Mac plays through.
	@Test func readingTheMacsSound() {
		_ = SoundOutput.isMuted
	}
}
