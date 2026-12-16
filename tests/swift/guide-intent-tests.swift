import Foundation
import Testing

@testable import PixelZen

@Suite struct GuideIntentTests {
	private struct Example: CustomTestStringConvertible, Sendable {
		let id: String
		let said: String
		let intent: GuideIntent
		var testDescription: String { "\(id) \(said.prefix(80))" }

		init(_ id: String, _ said: String, _ intent: GuideIntent) {
			self.id = id
			self.said = said
			self.intent = intent
		}
	}

	// The same examples are run in guide-intent.test.ts.
	private static let examples: [Example] = [
		Example("1.1", "Where do I turn on FileVault?", .show),
		Example("1.2", "How do I change my wallpaper", .show),
		Example("1.3", "Show me the export button", .show),
		Example("1.4", "Which one is the Wi-Fi setting", .show),
		Example("1.5", "Turn on FileVault", .act),
		Example("1.6", "Change my wallpaper to blue", .act),
		Example("1.7", "Click export", .act),
		Example("1.8", "FileVault", .unclear),
		Example("1.9", "How do I turn on FileVault, actually just do it", .act),
		Example("1.10", "Can you turn on dark mode", .act),
		Example("1.11", "Where's my Downloads folder", .show),
		Example("1.12", "show me how to do it", .show),
		Example("1.12", "you do it", .act),
		Example("1.12", "just show me", .show),
		Example("1.12", "do it", .act),
		Example("1.13", "", .unclear),
		Example("1.13", "👀", .unclear),
		Example("1.13", String(repeating: "x", count: 2000), .unclear),
		Example("1.14", "UM, WHERE IS MY DOWNLOADS FOLDER?!", .show),
		Example("1.14", "WHERE’S MY DOWNLOADS FOLDER!", .show),
		Example("mixed", "show me and do it", .unclear),
		Example("mixed", "click export, actually show me", .show),
		Example("patterns", "which button turns off Wi-Fi", .show),
		Example("patterns", "find the Export button", .show),
		Example("patterns", "turn off Wi-Fi", .act),
		Example("patterns", "set the volume to 75", .act),
		Example("patterns", "open System Settings and go to General", .act),
	]

	@Test(arguments: examples) private func classifies(_ example: Example) {
		#expect(GuideIntent.classify(example.said) == example.intent)
		#expect(GuideIntent.classify(example.said, trust: .readOnly) == .show)
	}

	@Test func longAndNonverbalInputTakesUnderOneMillisecondOnAverage() {
		for text in ["", "👀", String(repeating: "x", count: 2000)] {
			_ = GuideIntent.classify(text)
			let clock = ContinuousClock()
			let elapsed = clock.measure {
				for _ in 0..<200 { _ = GuideIntent.classify(text) }
			}
			#expect(elapsed < .milliseconds(200))
		}
	}

	@Test func hintLinesAreReadyToPutBeforeTheRequest() {
		#expect(GuideIntent.show.promptLine == "Intent: show (point, don't act)")
		#expect(GuideIntent.act.promptLine == "Intent: act")
		#expect(GuideIntent.unclear.promptLine == "Intent: unclear (ask \"Want me to do it, or show you?\")")
	}

	@Test func versionOnePointOnePointOneConfigKeepsItsSavedTrustAndShowsTheNewLabel() throws {
		let fileText = """
			{"trust":{"level":"readOnly","alwaysAsk":["email"],"custom":["Invoice"],"isAnswerByVoiceEnabled":false},
			 "screenAccess":"auto","engine":"chatgpt","isSilentMode":true}
			"""
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: directory) }
		let file = directory.appendingPathComponent("config.json")
		try Data(fileText.utf8).write(to: file)

		let loaded = Config.stored(file: file)
		#expect(loaded.trust.level == .readOnly)
		#expect(loaded.trust.level.title == "Just show me")
		#expect(loaded.trust.level.subtitle == "Zen points and explains, and never clicks or types.")
		#expect(loaded.trust.alwaysAsk == [.email])
		#expect(loaded.trust.custom == ["Invoice"])
		#expect(!loaded.trust.isAnswerByVoiceEnabled)
		#expect(loaded.screenAccess == .auto)
		#expect(loaded.engine == .chatgpt)
		#expect(loaded.isSilentMode)
		#expect(try String(contentsOf: file, encoding: .utf8) == fileText)

		let encoded = try JSONEncoder().encode(loaded)
		#expect(try Config.decoded(data: encoded) == loaded)
		let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
		#expect((json["trust"] as? [String: Any])?["level"] as? String == "readOnly")
	}

	@Test func pointingIsAllowedInSwiftEvenWithARiskyCaption() {
		var settings = TrustSettings()
		settings.custom = ["invoice"]
		for level in TrustLevel.allCases {
			settings.level = level
			#expect(
				TrustPolicy.decide(tool: "mcp__zen__point_at", input: "send email invoice", settings: settings)
					== .allow)
		}
	}
}
