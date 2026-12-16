import AVFoundation
import SwiftUI

// Voice (text-to-speech) providers are plugins. To add one:
//  1. add a case to `TextToSpeechProviderID`,
//  2. write a `TextToSpeechProvider` in Providers/ (synthesis, settings and settings UI),
//  3. return it from `TextToSpeechProviders.provider(id:)` and add its settings to
//     `TextToSpeechSettings`.
// The compiler points at every switch that must handle the new case. `Speaker` plays whatever
// PCM a provider streams, and falls back to the macOS voice when Kokoro isn't ready or fails.

enum TextToSpeechProviderID: String, Codable, CaseIterable, Identifiable {
	/// On this Mac: the only ones Zen offers.
	case kokoro, system
	/// Bol's cloud voice. Never used: a config that still names it (or Noiz, which is gone) is moved to Kokoro.
	/// Its code goes with the M9 onboarding rewrite.
	case openai
	var id: String { rawValue }

	/// A stored voice that no longer exists (Noiz) reads as Kokoro, rather than making the whole config unreadable.
	init(from decoder: Decoder) throws {
		self = TextToSpeechProviderID(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .kokoro
	}

	static let offered: [TextToSpeechProviderID] = [.kokoro, .system]
	var isLocal: Bool { self == .kokoro || self == .system }
}

struct TextToSpeechSettings: Codable, Equatable {
	var provider = TextToSpeechProviderID.kokoro
	/// How fast Zen talks, with either voice (`VoiceSpeed`). It used to be Kokoro's own (`kokoro.speed`), moved here
	/// by `ConfigMigration.voiceSpeed`.
	var speed = VoiceSpeed.normal
	var kokoro = KokoroTextToSpeech.Settings()
	var openai = OpenAITextToSpeech.Settings()
	var system = SystemTextToSpeech.Settings()
}

/// How fast Zen talks: three quarters of its normal pace to one and a half times it, the same with Kokoro and the
/// macOS voice (Settings → Voice).
enum VoiceSpeed {
	static let normal = 1.0
	static let range: ClosedRange<Double> = 0.75...1.5

	/// A speed Zen can use: a hand-edited 3 or 0.2 comes back inside the range.
	static func clamped(_ speed: Double) -> Double {
		guard speed.isFinite else { return normal }
		return min(range.upperBound, max(range.lowerBound, speed))
	}

	/// "1×", "0.75×", "1.1×": as Settings shows it.
	static func label(_ speed: Double) -> String {
		String(format: "%g×", (speed * 100).rounded() / 100)
	}

	/// Where "talk slower" and "talk faster" go: five steps from the slowest to the fastest.
	static let steps = [0.75, 0.85, 1.0, 1.15, 1.3, 1.5]

	/// The next step down from `speed`, or nil at the slowest. From between two steps (1.2, set in Settings) it's the
	/// one below.
	static func slower(than speed: Double) -> Double? { steps.last { $0 < speed - 0.001 } }
	static func faster(than speed: Double) -> Double? { steps.first { $0 > speed + 0.001 } }
}

protocol TextToSpeechProvider {
	var id: TextToSpeechProviderID { get }
	var title: String { get }
	var subtitle: String { get }
	/// SF Symbol name.
	var icon: String { get }
	var credential: ProviderCredential { get }
	/// Audio for `text` in any PCM format, as it becomes available. Throw `TextToSpeechFailure`
	/// to say what is still unspoken, so the macOS voice can say it instead.
	func synthesize(text: String, config: Config) -> AsyncThrowingStream<AVAudioPCMBuffer, Error>
	/// Provider-specific sections for Settings → Voice.
	@MainActor func settingsSection(model: SettingsModel) -> AnyView
}

struct TextToSpeechFailure: Error {
	let reason: String
	/// Text not yet spoken, if known; nil when the provider failed mid-sentence.
	let unspokenText: String?
}

/// A voice model that never answers (a Neural Engine stuck after sleep), or a macOS voice that never says it's done,
/// left Zen "speaking" in silence until you stopped it, and at every reply after.
enum VoiceSilence {
	struct TimedOut: Error, CustomStringConvertible {
		var description: String { "timed out" }
	}

	/// `audio`, failing once nothing has come for `seconds`. The voice isn't told to stop then: one that is only slow
	/// (a voice pack on its way) is ready the next time.
	static func failing(
		_ audio: AsyncThrowingStream<AVAudioPCMBuffer, Error>, afterSilenceOf seconds: Double
	) -> AsyncThrowingStream<AVAudioPCMBuffer, Error> {
		AsyncThrowingStream { continuation in
			let clock = Clock(seconds: seconds) { continuation.finish(throwing: TimedOut()) }
			let task = Task {
				do {
					for try await buffer in audio {
						clock.heard()
						continuation.yield(buffer)
					}
					continuation.finish()
				} catch {
					continuation.finish(throwing: error)
				}
			}
			continuation.onTermination = { _ in
				if clock.stop() { task.cancel() }
			}
			clock.heard()
		}
	}

	/// Runs `onSilence` once `seconds` have passed since `heard` (time the Mac is asleep doesn't count).
	private final class Clock: @unchecked Sendable {
		private let seconds: Double
		private let onSilence: () -> Void
		private let lock = NSLock()
		private var work: DispatchWorkItem?
		private var isOver = false

		init(seconds: Double, onSilence: @escaping () -> Void) {
			self.seconds = seconds
			self.onSilence = onSilence
		}

		func heard() {
			let next = DispatchWorkItem { [weak self] in
				guard let self, self.stop() else { return }
				self.onSilence()
			}
			lock.lock()
			defer { lock.unlock() }
			guard !isOver else { return }
			work?.cancel()
			work = next
			DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds, execute: next)
		}

		/// False: it was over already.
		@discardableResult func stop() -> Bool {
			lock.lock()
			defer { lock.unlock() }
			guard !isOver else { return false }
			isOver = true
			work?.cancel()
			work = nil
			return true
		}
	}
}

enum TextToSpeechProviders {
	static func provider(id: TextToSpeechProviderID) -> TextToSpeechProvider {
		switch id {
		case .kokoro: return KokoroTextToSpeech()
		case .openai: return OpenAITextToSpeech()
		case .system: return SystemTextToSpeech()
		}
	}

	static var all: [TextToSpeechProvider] { TextToSpeechProviderID.offered.map { provider(id: $0) } }

	/// The voice actually used. Always on this Mac: Kokoro once its model is loaded, the macOS voice until then.
	/// A stored cloud choice becomes Kokoro.
	static func active(config: Config) -> TextToSpeechProvider {
		let chosen = config.textToSpeech.provider.isLocal ? config.textToSpeech.provider : .kokoro
		if chosen == .kokoro, KokoroEngine.isResting { return SystemTextToSpeech() }
		if chosen == .kokoro, !KokoroEngine.isReady {
			Task { try? await KokoroEngine.shared.prepare() }  // ready for next time
			return SystemTextToSpeech()
		}
		return provider(id: chosen)
	}

	/// The voice shown as chosen in Settings and onboarding (a stored cloud choice reads as Kokoro).
	static func chosen(config: Config) -> TextToSpeechProvider {
		provider(id: config.textToSpeech.provider.isLocal ? config.textToSpeech.provider : .kokoro)
	}
}

/// Text cleanup and splitting shared by providers.
enum SpeechText {
	/// What the voice is given: `cleaned`, with written forms it would misread put as they're said.
	static func spoken(text: String) -> String {
		// A line without a full stop (a heading, a list's items) ran into the next one.
		let lines = text.replacingOccurrences(
			of: "(?<=[\\p{L}\\p{N})%”\"’'])[ \\t]*\\r?\\n\\s*", with: ".\n", options: .regularExpression)
		return SpokenForms.of(cleaned(text: lines))
	}

	/// Markdown and code stripped.
	static func cleaned(text: String) -> String {
		var t = text
		t = t.replacingOccurrences(of: "```[\\s\\S]*?```", with: "", options: .regularExpression)
		t = t.replacingOccurrences(of: "`([^`]*)`", with: "$1", options: .regularExpression)
		t = t.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
		// Headings, bullets, rules and quotes. A minus sign isn't a bullet: "-5 degrees" was read as "5 degrees".
		t = t.replacingOccurrences(
			of: "(?m)^\\s*(?:[#*•-]+(?=\\s|$)\\s*|>+\\s*)+", with: "", options: .regularExpression)
		// Emphasis goes, but not what isn't one: "5 * 3" was read as "5 3", and "my_file" as "myfile".
		t = t.replacingOccurrences(
			of: "(?<=[0-9)]) \\* (?=[0-9(])|(?<=[0-9])\\*(?=[0-9])", with: " × ", options: .regularExpression)
		t = t.replacingOccurrences(
			of: "\\*|(?<![\\p{L}\\p{N}])_|_(?![\\p{L}\\p{N}])", with: "", options: .regularExpression)
		t = t.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
		return t.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	/// Sentence-sized pieces (short sentences merged); the first is kept short so audio starts quickly.
	static func split(text: String, firstLimit: Int = 80, limit: Int = 140) -> [String] {
		splitWithSentences(text: text, startingAt: 0, continuesPrevious: false, firstLimit: firstLimit, limit: limit)
			.parts.map(\.text)
	}

	/// True when a streamed piece ended on a mid-sentence clause break (comma, colon, semicolon, dash) rather than
	/// sentence-ending punctuation, so the next streamed piece continues the same sentence index.
	static func endsMidSentence(_ text: String) -> Bool {
		guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
		return [",", ";", ":", "—", "–"].contains(last)
	}

	/// Splits `text` into Kokoro-sized chunks while preserving which 0-based sentence indices each chunk starts.
	static func splitWithSentences(
		text: String, startingAt startIndex: Int, continuesPrevious: Bool = false,
		firstLimit: Int = 80, limit: Int = 140
	) -> (parts: [(text: String, sentences: [Int])], nextIndex: Int) {
		var sentences: [String] = []
		text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
			if let s = sentence?.trimmingCharacters(in: .whitespaces), !s.isEmpty { sentences.append(s) }
		}
		if sentences.isEmpty { sentences = [text] }

		var nextIndex = startIndex
		var numbered: [(text: String, index: Int)] = []
		numbered.reserveCapacity(sentences.count)
		for (offset, sentence) in sentences.enumerated() {
			if offset == 0, continuesPrevious, startIndex > 0 {
				numbered.append((sentence, startIndex - 1))
			} else {
				numbered.append((sentence, nextIndex))
				nextIndex += 1
			}
		}

		var parts: [(text: String, sentences: [Int])] = []
		var current = ""
		var currentIndices: [Int] = []
		for item in numbered {
			let partLimit = parts.isEmpty ? firstLimit : limit
			if current.isEmpty {
				current = item.text
				currentIndices = [item.index]
			} else if current.count + item.text.count + 1 <= partLimit {
				current += " " + item.text
				if !currentIndices.contains(item.index) { currentIndices.append(item.index) }
			} else {
				parts.append((current, currentIndices))
				current = item.text
				currentIndices = [item.index]
			}
		}
		if !current.isEmpty { parts.append((current, currentIndices)) }
		return (parts, nextIndex)
	}

	/// Short, human version of a provider error.
	static func friendlyFailure(reason: String) -> String {
		let r = reason.lowercased()
		if r.contains("401") || (r.contains("invalid") && r.contains("key")) { return "API key was rejected" }
		if r.contains("402") || r.contains("payment") || r.contains("credit") || r.contains("quota") {
			return "Out of credits"
		}
		if r.contains("429") || r.contains("rate") { return "Rate limited, try again in a moment" }
		if r.contains("timed out") || r.contains("timeout") { return "The voice service timed out" }
		if r.contains("offline") || r.contains("network") || r.contains("internet") { return "No internet connection" }
		return "The voice service returned an error"
	}
}
