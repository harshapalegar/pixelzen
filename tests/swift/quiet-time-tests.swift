import Foundation
import Testing

@testable import PixelZen

/// Quiet on real calls and while the screen is mirrored (FOUNDATION-PLAN §11): what counts as a call.
@Suite struct QuietTimeTests {
	/// A mic open in an app that calls is a call; in one that records, it isn't.
	@Test func realCallsOnly() {
		let calls = [
			"us.zoom.xos", "com.microsoft.teams2", "com.apple.FaceTime", "com.google.Chrome.helper",
			"com.apple.WebKit.GPU", "com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.apple.iChat",
			"net.whatsapp.WhatsApp", "com.apple.ScreenSharing",
		]
		for call in calls { #expect(RecordingApps.isCall(bundleID: call), "\(call)") }
		let recorders = [
			"com.apple.garageband10", "com.apple.logic10", "com.apple.QuickTimePlayerX", "com.apple.VoiceMemos",
			"com.apple.PhotoBooth", "com.obsproject.obs-studio", "com.rogueamoeba.audiohijack",
			"net.telestream.screenflow10", "com.techsmith.camtasia2023", "org.audacityteam.audacity",
			"com.loom.desktop",
		]
		for recorder in recorders { #expect(!RecordingApps.isCall(bundleID: recorder), "\(recorder)") }
	}

	/// The name in "You're on a call in …": a helper's is its app's, and no invisible marks ride along.
	@Test func appNamesAsShown() {
		#expect(RecordingApps.readable("\u{200E}WhatsApp") == "WhatsApp")
		#expect(RecordingApps.readable("Google Chrome Helper") == "Google Chrome")
		#expect(RecordingApps.readable("Google Chrome Helper (Renderer)") == "Google Chrome")
		#expect(RecordingApps.readable("zoom.us") == "zoom.us")
		#expect(RecordingApps.readable("\u{202B}Telegram\u{202C}") == "Telegram")
	}

	@Test func whatTheLogAndTheCardSay() {
		#expect(QuietTime.call(app: "zoom.us").reason == "on a call in zoom.us")
		#expect(QuietTime.call(app: "zoom.us").note == "You're on a call")
		#expect(QuietTime.presenting.reason == "the screen is mirrored")
		#expect(QuietTime.presenting.note == "Your screen is mirrored")
	}

	/// The dev hook `fakeCall` (Scripts/calls-test.sh).
	@Test func theDevHooksWords() {
		#expect(QuietTime.fake(app: "zoom.us") == .some(.call(app: "zoom.us")))
		#expect(QuietTime.fake(app: "mirrored") == .some(.presenting))
		#expect(QuietTime.fake(app: "none") == .some(nil))
		#expect(QuietTime.fake(app: "real") == nil)
		#expect(QuietTime.fake(app: "") == nil)
	}
}
