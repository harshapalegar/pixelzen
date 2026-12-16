import SwiftUI

// Speech-to-text providers are plugins. To add one:
//  1. add a case to `SpeechToTextProviderID`,
//  2. write a `SpeechToTextProvider` in Providers/ (its session, settings and settings UI),
//  3. return it from `SpeechToTextProviders.provider(id:)`, and add its settings to
//     `SpeechToTextSettings` if it has any.
// The compiler points at every switch that must handle the new case.

enum SpeechToTextProviderID: String, Codable, CaseIterable, Identifiable {
	/// On this Mac: the only ones Zen offers.
	case parakeet, apple
	/// Bol's cloud providers. Never used: a config that still names them is moved to Parakeet. Their code goes
	/// with the M9 onboarding rewrite (Bol's mic check still uses the Claude session).
	case claude, openai
	var id: String { rawValue }

	static let offered: [SpeechToTextProviderID] = [.parakeet, .apple]
	var isLocal: Bool { self == .parakeet || self == .apple }
}

struct SpeechToTextSettings: Codable, Equatable {
	var provider = SpeechToTextProviderID.parakeet
	var openai = OpenAISpeechToText.Settings()
}

protocol SpeechToTextProvider {
	var id: SpeechToTextProviderID { get }
	var title: String { get }
	var subtitle: String { get }
	/// SF Symbol name.
	var icon: String { get }
	var credential: ProviderCredential { get }
	func makeSession(config: Config) -> SpeechToTextSession
	/// Provider-specific rows for Settings → Voice.
	@MainActor func settingsSection(model: SettingsModel) -> AnyView
}

enum SpeechToTextProviders {
	static func provider(id: SpeechToTextProviderID) -> SpeechToTextProvider {
		switch id {
		case .parakeet: return ParakeetSpeechToText()
		case .apple: return AppleSpeechToText()
		case .claude: return ClaudeSpeechToText()
		case .openai: return OpenAISpeechToText()
		}
	}

	static var all: [SpeechToTextProvider] { SpeechToTextProviderID.offered.map { provider(id: $0) } }

	/// The provider shown as chosen (a stored cloud choice reads as Parakeet, matching `active(config:)`).
	static func chosen(config: Config) -> SpeechToTextProvider {
		provider(id: config.speechToText.provider.isLocal ? config.speechToText.provider : .parakeet)
	}

	/// The provider actually used. Always on this Mac. A stored cloud choice becomes Parakeet. Parakeet's session
	/// is used even while its model loads: Apple's live words stand in until it's ready (`FinalWords`), and if
	/// they stop, the audio is still there for Parakeet.
	static func active(config: Config) -> SpeechToTextProvider {
		let chosen = chosen(config: config)
		if chosen.id == .parakeet, !ParakeetEngine.isReady {
			Task { try? await ParakeetEngine.shared.prepare() }  // ready for next time
		}
		return chosen
	}
}

struct Transcript {
	let text: String
	/// Streaming providers send growing interim text, then a final one per segment.
	let isFinal: Bool
}

/// One utterance. Audio is 16 kHz mono signed 16-bit PCM.
protocol SpeechToTextSession: AnyObject {
	var onTranscript: ((Transcript) -> Void)? { get set }
	/// Why transcription failed, worded for the user (see `ServiceDiagnosis`).
	var onError: ((ServiceProblem) -> Void)? { get set }
	/// Called once, after `flush()` produced its final text (or failed).
	var onFinished: (() -> Void)? { get set }
	/// Whether text arrives while the user is still speaking.
	var isStreamingInterim: Bool { get }

	/// `claudeToken` is set when the provider's credential is `.claudeSubscription`.
	func start(claudeToken: String?)
	func send(pcm: Data)
	func flush()
	func cancel()
}
