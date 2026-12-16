import Foundation
import Testing

@testable import PixelZen

@Suite struct ConfigTests {
	@Test func migratesTheFlatLayout() throws {
		let legacy = """
			{
			  "bargeInEnabled": false, "bargeInThreshold": 0.3, "claudeInChrome": false, "claudeModel": "opus",
			  "confirmRiskyActions": false, "endOfSpeechSeconds": 1.1, "followUpEnabled": false, "followUpSeconds": 9,
			  "keyterms": ["Zen"], "language": "", "noizApiKey": "noiz-key", "noizEmotion": "{\\"Tenderness\\":0.5}",
			  "noizLanguage": "", "noizModel": "v2", "noizQualityPreset": 5, "noizSpeed": 1.2, "noizVoiceId": "abc",
			  "openaiApiKey": "  ", "screenAccess": "ask", "silentMode": true, "sttModel": "whisper-1",
			  "sttProvider": "openai", "ttsModel": "tts-1", "ttsProvider": "noiz", "ttsVoice": "onyx",
			  "systemVoiceId": "com.apple.voice.premium.en-US.Zoe", "bunPath": "/opt/bun"
			}
			"""
		let config = try Config.decoded(data: Data(legacy.utf8))
		#expect(config.isChromeEnabled == false)
		#expect(config.claudeModel == .opus)
		#expect(config.endOfSpeechSeconds == 1.1)
		#expect(config.isFollowUpEnabled == false)
		#expect(config.followUpSeconds == 9)
		#expect(config.isSilentMode == true)
		#expect(config.screenAccess == .auto)  // "ask" is gone
		#expect(config.textToSpeech.provider == .kokoro)  // Noiz is gone: its settings and key are dropped
		#expect(config.textToSpeech.openai.model == "tts-1")
		#expect(config.textToSpeech.openai.voice == "onyx")
		#expect(config.textToSpeech.system.voiceId == "com.apple.voice.premium.en-US.Zoe")
		#expect(config.speechToText.provider == .openai)
		#expect(config.speechToText.openai.model == "whisper-1")
		#expect(config.speechToText.openai.language == nil)
	}

	@Test func fillsMissingKeysWithDefaults() throws {
		let config = try Config.decoded(
			data: Data(#"{"isSilentMode": true, "textToSpeech": {"provider": "system"}}"#.utf8))
		#expect(config.isSilentMode == true)
		#expect(config.textToSpeech.provider == .system)
		#expect(config.textToSpeech.openai == OpenAITextToSpeech.Settings())
		#expect(config.isFollowUpEnabled == Config().isFollowUpEnabled)
	}

	@Test func roundTripsTheCurrentLayout() throws {
		var original = Config()
		original.textToSpeech.provider = .system
		original.textToSpeech.kokoro.voice = "bf_emma"
		original.apiKeys[.openai] = "sk-test"
		let data = try JSONEncoder().encode(original)
		#expect(try Config.decoded(data: data) == original)
	}

	@Test func storesOnlyNonEmptyTrimmedKeys() {
		var keys = APIKeys()
		keys[.openai] = "  sk-abc \n"
		#expect(keys[.openai] == "sk-abc")
		keys[.openai] = "   "
		#expect(keys[.openai] == nil)
	}
}

/// One value this version can't read takes its default; the rest of the file is kept (it used to reset everything,
/// and the defaults were then saved over the user's file).
@Suite struct StoredConfigTests {
	private func file(_ text: String) throws -> URL {
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stored-config-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		let file = folder.appendingPathComponent("config.json")
		try Data(text.utf8).write(to: file)
		return file
	}

	/// Looking at the settings wrote them back, over a change still on its way to the disk.
	@Test func looksWithoutWriting() throws {
		let text = #"{"isSilentMode": true}"#
		let file = try file(text)
		defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
		#expect(Config.stored(file: file).isSilentMode)
		#expect(try String(contentsOf: file, encoding: .utf8) == text)
	}

	@Test func leavesAnUnreadableOneAlone() throws {
		let file = try file("{ not json")
		let folder = file.deletingLastPathComponent()
		defer { try? FileManager.default.removeItem(at: folder) }
		#expect(Config.stored(file: file) == Config())
		#expect(Config.stored(file: folder.appendingPathComponent("missing.json")) == Config())
		#expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["config.json"])
		#expect(try String(contentsOf: file, encoding: .utf8) == "{ not json")
	}
}

@Suite struct UnreadableConfigTests {
	@Test func oneUnknownChoiceKeepsEverythingElse() throws {
		let json = """
			{"otherAudio": "off", "engine": "chatgpt", "hasCompletedOnboarding": true, "microphone": "BuiltInMic",
			 "acceptedTerms": {"version": "7", "acceptedAt": "2026-11-25T13:40:00Z"}, "apiKeys": {"openai": "sk-1"}}
			"""
		let read = try Config.read(data: Data(json.utf8))
		#expect(read.config.otherAudio == Config().otherAudio)
		#expect(read.config.engine == .chatgpt)
		#expect(read.config.hasCompletedOnboarding)
		#expect(read.config.microphone == "BuiltInMic")
		#expect(read.config.acceptedTerms?.version == "7")
		#expect(read.config.apiKeys[.openai] == "sk-1")
		#expect(read.reset == ["otherAudio"])
		#expect(try Config.decoded(data: Data(json.utf8)) == read.config)
	}

	@Test func resetsOnlyTheNestedValueThatFailed() throws {
		let json = #"{"wake": {"isEnabled": "yes", "isRelaxed": true}, "followUpSeconds": null, "isSilentMode": true}"#
		let read = try Config.read(data: Data(json.utf8))
		#expect(read.config.wake.isEnabled == Config().wake.isEnabled)
		#expect(read.config.wake.isRelaxed)
		#expect(read.config.followUpSeconds == Config().followUpSeconds)
		#expect(read.config.isSilentMode)
		#expect(Set(read.reset) == ["wake.isEnabled", "followUpSeconds"])
	}

	@Test func resetsAWholeListOrObjectThatDoesntFit() throws {
		let json =
			#"{"otherLanguages": ["hi", 5], "pet": true, "acceptedTerms": {"version": "7"}, "isSilentMode": true}"#
		let read = try Config.read(data: Data(json.utf8))
		#expect(read.config.otherLanguages == [])
		#expect(read.config.pet == PetSettings())
		#expect(read.config.acceptedTerms == nil)  // missing its date: dropped, so setup asks again
		#expect(read.config.isSilentMode)
		#expect(Set(read.reset) == ["otherLanguages", "pet", "acceptedTerms"])
	}

	@Test func stillRefusesWhatIsNotAConfig() {
		#expect(throws: (any Error).self) { try Config.read(data: Data("[1]".utf8)) }
		#expect(throws: (any Error).self) { try Config.read(data: Data("{not json".utf8)) }
	}

	@Test func keepsAPrivateCopyOfTheFileBeforeItsOverwritten() throws {
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zen-config-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: folder) }
		let file = folder.appendingPathComponent("config.json")
		try Data(#"{"otherAudio": "off"}"#.utf8).write(to: file)
		try Data("older copy".utf8).write(to: file.appendingPathExtension("unreadable"))
		let copy = try #require(Config.keepUnreadableCopy(of: file))
		#expect(copy.lastPathComponent == "config.json.unreadable")
		#expect(try Data(contentsOf: copy) == Data(contentsOf: file))  // replaces an older copy
		let mode = try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int
		#expect(mode == 0o600)
	}

	@Test func theDevHookRefusesAValueSettingsCouldntSet() {
		#expect(DevConfigPatch.apply(json: #"{"otherAudio": "off"}"#, to: Config()) == nil)
		#expect(DevConfigPatch.apply(json: #"{"otherAudio": "mute"}"#, to: Config())?.otherAudio == .mute)
	}
}

/// The user's real config, if present: it must decode without falling back to defaults.
@Suite struct InstalledConfigTests {
	@Test func decodesTheInstalledConfig() throws {
		let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".pixelzen/config.json")
		guard let data = try? Data(contentsOf: url) else { return }
		let config = try Config.decoded(data: data)
		let stored = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
		if let provider = stored["ttsProvider"] as? String {
			#expect(config.textToSpeech.provider.rawValue == (provider == "noiz" ? "kokoro" : provider))
		}
		if let key = stored["openaiApiKey"] as? String, !key.isEmpty {
			#expect(config.apiKeys[.openai] == key)
		}
	}
}

@Suite struct SendAfterPauseTests {
	@Test func followUpsSendAfterAFiveSecondPauseByDefault() throws {
		let config = try Config.decoded(data: Data("{}".utf8))
		#expect(config.sendAfterPauseSeconds == 5)
	}

	@Test func theOldPauseSettingDoesntChangeIt() throws {
		let config = try Config.decoded(data: Data(#"{"endOfSpeechSeconds": 1.1}"#.utf8))
		#expect(config.sendAfterPauseSeconds == 5)
	}
}
