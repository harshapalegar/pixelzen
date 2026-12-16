import AVFoundation
import Foundation
import Testing

@testable import PixelZen

@Suite struct ServiceDiagnosisTests {
	@Test func rejectedSignInAsksToSignInAgain() {
		let problem = ServiceDiagnosis.claudeSpeechToText(status: 401, error: nil, serverMessage: nil)
		#expect(problem.fix == .signInToClaude && problem.isOutage)
		#expect(problem.detail.contains("OpenAI"))
	}

	@Test func aChangedEndpointIsAnOutageWithTheOpenAIWayOut() {
		for status in [400, 404, 410, 426] {
			let problem = ServiceDiagnosis.claudeSpeechToText(status: status, error: nil, serverMessage: nil)
			#expect(problem.title == "Claude's speech-to-text has changed")
			#expect(problem.fix == .useOpenAIForListening && problem.isOutage)
		}
	}

	@Test func temporaryTroubleIsNotAnOutage() {
		for status in [429, 500, 503] {
			let problem = ServiceDiagnosis.claudeSpeechToText(status: status, error: nil, serverMessage: nil)
			#expect(problem.fix == .tryAgain && !problem.isOutage)
		}
	}

	@Test func networkFailuresTalkAboutTheConnection() {
		let offline = ServiceDiagnosis.claudeSpeechToText(
			status: nil, error: URLError(.notConnectedToInternet), serverMessage: nil)
		#expect(offline.title == "You're offline" && offline.fix == .checkConnection && !offline.isOutage)
		let unreachable = ServiceDiagnosis.planUsage(status: nil, error: URLError(.cannotFindHost))
		#expect(unreachable.title == "Can't reach Anthropic")
	}

	@Test func serverMessagesPassThrough() {
		let problem = ServiceDiagnosis.claudeSpeechToText(status: nil, error: nil, serverMessage: "audio too short")
		#expect(problem.detail == "audio too short" && problem.fix == .tryAgain)
	}

	@Test func aSuccessfulUpgradeIsNotTreatedAsAnHTTPError() {
		let problem = ServiceDiagnosis.claudeSpeechToText(status: 101, error: nil, serverMessage: nil)
		#expect(problem.title == "Claude's speech-to-text didn't respond")
	}

	@Test func planUsageOnlyBlocksOnLoginProblems() {
		#expect(ServiceDiagnosis.planUsage(status: 401, error: nil).fix == .signInToClaude)
		#expect(ServiceDiagnosis.planUsage(status: 403, error: nil).fix == .signInToClaude)
		let changed = ServiceDiagnosis.planUsage(status: 404, error: nil)
		#expect(changed.fix == .none && changed.isOutage)
		#expect(changed.detail.contains("works without it"))
	}
}

/// Voice never leaves the Mac: whatever is stored, the provider in use is Parakeet or Apple's on-device one.
@Suite(.serialized) struct SpeechToTextLocalOnlyTests {
	private func config(provider: SpeechToTextProviderID) -> Config {
		var config = Config()
		config.speechToText.provider = provider
		config.apiKeys[.openai] = "sk-test"
		return config
	}

	@Test func defaultsToParakeet() {
		#expect(Config().speechToText.provider == .parakeet)
	}

	@Test func cloudChoicesNeverRun() {
		for stored in [SpeechToTextProviderID.claude, .openai] {
			#expect(SpeechToTextProviders.active(config: config(provider: stored)).id.isLocal)
		}
	}

	@Test func offersOnlyLocalProviders() {
		#expect(SpeechToTextProviders.all.map(\.id) == [.parakeet, .apple])
	}

	@Test func usesParakeetOnceItIsReady() {
		let wasReady = ParakeetEngine.isReady
		defer { ParakeetEngine.isReady = wasReady }
		ParakeetEngine.isReady = true
		#expect(SpeechToTextProviders.active(config: config(provider: .parakeet)).id == .parakeet)
	}

	@Test func appleCanBeChosenOutright() {
		#expect(SpeechToTextProviders.active(config: config(provider: .apple)).id == .apple)
	}

	@Test func convertsPCMToFloats() {
		let pcm = Data([0x00, 0x80, 0xFF, 0x7F, 0x00, 0x00])  // -32768, 32767, 0 (little-endian)
		let floats = ParakeetSession.floats(from: pcm)
		#expect(floats.count == 3)
		#expect(floats[0] == -1)
		#expect(abs(floats[1] - 1) < 0.001)
		#expect(floats[2] == 0)
	}
}

/// Zen's voice never leaves the Mac either: whatever is stored, it speaks with Kokoro or the macOS voice.
@Suite(.serialized) struct TextToSpeechLocalOnlyTests {
	private func config(provider: TextToSpeechProviderID) -> Config {
		var config = Config()
		config.textToSpeech.provider = provider
		config.apiKeys[.openai] = "sk-test"
		return config
	}

	/// Runs `body` as if Kokoro were loaded (so no test starts a model download).
	private func withKokoroReady(_ body: () -> Void) {
		let wasReady = KokoroEngine.isReady
		defer { KokoroEngine.isReady = wasReady }
		KokoroEngine.isReady = true
		body()
	}

	@Test func defaultsToKokoro() {
		#expect(Config().textToSpeech.provider == .kokoro)
	}

	@Test func offersOnlyLocalVoices() {
		#expect(TextToSpeechProviders.all.map(\.id) == [.kokoro, .system])
	}

	@Test func cloudChoicesBecomeKokoro() {
		withKokoroReady {
			#expect(TextToSpeechProviders.active(config: config(provider: .openai)).id == .kokoro)
			#expect(TextToSpeechProviders.chosen(config: config(provider: .openai)).id == .kokoro)
		}
	}

	@Test func aStoredNoizChoiceReadsAsKokoro() throws {
		let config = try Config.decoded(
			data: Data(#"{"textToSpeech": {"provider": "noiz"}, "apiKeys": {"noiz": "k"}}"#.utf8))
		#expect(config.textToSpeech.provider == .kokoro)
	}

	@Test func macOSVoiceCanBeChosenOutright() {
		#expect(TextToSpeechProviders.active(config: config(provider: .system)).id == .system)
	}

	@Test func kokoroSamplesBecomeA24kBuffer() {
		let buffer = KokoroTextToSpeech.buffer(samples: [0, 0.5, -0.5])
		#expect(buffer?.format.sampleRate == 24000)
		#expect(buffer?.frameLength == 3)
		#expect(buffer?.floatChannelData?[0][1] == 0.5)
	}
}
