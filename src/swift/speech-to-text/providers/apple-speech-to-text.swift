import AVFoundation
import Speech
import SwiftUI

/// Apple's speech recognizer, kept on this Mac (`requiresOnDeviceRecognition`): free, offline and streaming.
/// Zen's fallback while the Parakeet model downloads, and on Macs that can't run it.
struct AppleSpeechToText: SpeechToTextProvider {
	let id = SpeechToTextProviderID.apple
	let title = "Apple (on this Mac)"
	let subtitle = "Free and offline. Used while Parakeet downloads."
	let icon = "apple.logo"
	let credential = ProviderCredential.none

	func makeSession(config: Config) -> SpeechToTextSession { AppleSpeechSession() }

	@MainActor func settingsSection(model: SettingsModel) -> AnyView { AnyView(EmptyView()) }

	/// Whether this Mac can recognise speech without sending audio anywhere.
	static var isOnDeviceAvailable: Bool {
		SFSpeechRecognizer(locale: Locale.current)?.supportsOnDeviceRecognition == true
			|| SFSpeechRecognizer(locale: Locale(identifier: "en-US"))?.supportsOnDeviceRecognition == true
	}
}

/// Every word of a listen from Apple's recognizer, phrase by phrase (pure, tested).
///
/// On this Mac the recognizer starts over after each pause of a second or two. The result that closes a phrase
/// carries `speechRecognitionMetadata`, and the next result holds only the words said after it (seen on macOS 26.3 on
/// 2 Dec 2026; reported since iOS 18). Zen kept only the latest result, so the island lost everything said before the
/// last pause, and a listen that ended on Apple's words sent only the last phrase.
struct LivePhrases: Equatable {
	/// Phrases the recognizer has closed.
	private(set) var done: [String] = []
	/// The phrase it's hearing now.
	private(set) var current = ""

	var text: String { (done + [current]).filter { !$0.isEmpty }.joined(separator: " ") }

	/// A result's words. `closesPhrase`: the result carries the phrase's metadata, and the recognizer starts over
	/// after it.
	mutating func update(_ words: String, closesPhrase: Bool = false) {
		if current.isEmpty, let last = done.last, Self.continues(words, phrase: last) {
			done.removeLast()  // it didn't start over (a macOS that keeps every word in each result): same phrase
		} else if Self.startsOver(words, after: current) {
			done.append(current)  // it started over without a closing result
		}
		current = words
		if closesPhrase { close() }
	}

	/// The phrase so far is kept as heard: the recognizer is starting again, or the listen is ending.
	mutating func close() {
		guard !current.isEmpty else { return }
		done.append(current)
		current = ""
	}

	/// `words` is `phrase` again (its last word may have changed), maybe with more after it.
	static func continues(_ words: String, phrase: String) -> Bool {
		let next = normalized(words)
		let old = normalized(phrase)
		guard !old.isEmpty, next.count >= old.count else { return false }
		let kept = max(1, old.count - 1)
		return Array(next.prefix(kept)) == Array(old.prefix(kept))
	}

	/// One or two new words after a phrase of four or more, sharing none of its first words: the recognizer started
	/// over. A correction keeps some of them ("Then please open" → "Zen, please open").
	static func startsOver(_ words: String, after phrase: String) -> Bool {
		let next = normalized(words)
		let old = normalized(phrase)
		guard old.count >= 4, !next.isEmpty, next.count <= 2 else { return false }
		return Set(next).isDisjoint(with: old.prefix(3))
	}

	static func normalized(_ text: String) -> [String] {
		text.lowercased()
			.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" })
			.map(String.init)
	}
}

/// One utterance through Apple's recognizer. Parakeet's stand-in for live words while its model loads
/// (`ParakeetSession`).
///
/// The recognizer runs in macOS's own speech service, which can quit under it: on 1 Dec `localspeechrecognition`
/// aborted at every request while the disk was full, and each listen ended at once with kAFAssistantErrorDomain
/// 1107. Every word said after that was lost, and the listen never finished. Now a recognizer that stops before the
/// end is started again (`maxRestarts`); one that can't be says so (`onError`, `hasBroken`), and `flush()` always
/// finishes.
final class AppleSpeechSession: SpeechToTextSession {
	var onTranscript: ((Transcript) -> Void)?
	var onError: ((ServiceProblem) -> Void)?
	var onFinished: (() -> Void)?
	let isStreamingInterim = true

	/// The recognizer stopped with a fault rather than finishing: the speech service quit, recognition isn't
	/// allowed, or there's no on-device recognizer. Its words may be only part of what was said, or none of it.
	private(set) var hasBroken = false
	/// It stopped before `flush()` for good: what's said from then on isn't heard.
	private(set) var hasStoppedEarly = false

	/// How often one listen starts the recognizer again when it stops before the end (it gave up, or the speech
	/// service quit). Audio meanwhile waits in `pending`, so the new one hears it.
	static let maxRestarts = 2

	/// Dev-only (local builds with ZenDevHooks on, and `defaults write com.pixelzen.app ZenTestBreakAppleSpeech -bool
	/// true`): the recognizer quits right after it starts, as macOS's speech service did with the disk full. Read per
	/// session. Compiled out of releases, like the other dev hooks: any program could set those two defaults.
	static var isBreakTest: Bool {
		#if ZEN_DEV_HOOKS
			return UserDefaults.standard.bool(forKey: Constants.devHooksDefaultsKey)
				&& UserDefaults.standard.bool(forKey: Constants.breakAppleSpeechDefaultsKey)
		#else
			return false
		#endif
	}

	/// "No speech detected": how the recognizer ends a listen it heard nothing in. Not a fault.
	static func isNoSpeech(_ error: NSError) -> Bool {
		error.domain == "kAFAssistantErrorDomain" && error.code == 1110
	}

	/// What to tell someone using Apple's recognizer on its own when it quits before hearing anything.
	static func problem(for error: NSError, availableBytes: Int64? = VoiceModels.availableBytes()) -> ServiceProblem {
		let isDiskLow = availableBytes.map { $0 < 2_000_000_000 } ?? false
		return ServiceProblem(
			title: "Apple's speech recognition stopped",
			detail: isDiskLow
				? "macOS's speech service quit (error \(error.code)): your Mac's disk is nearly full. Free some space, then try again."
				: "macOS's speech service quit (error \(error.code)). Try again, or choose Parakeet under Settings → Voice.",
			fix: .tryAgain)
	}

	private var recognizer: SFSpeechRecognizer?
	/// Audio arrives on the audio queue; the request is made on main once Speech Recognition says yes. Until then
	/// (and while the recognizer starts again) the audio waits in `pending`, so no words are lost (a wake word's
	/// pre-roll, say).
	private let lock = NSLock()
	private var request: SFSpeechAudioBufferRecognitionRequest?
	private var pending: [AVAudioPCMBuffer] = []
	private var pendingFrames = 0
	private var isClosed = false
	private var task: SFSpeechRecognitionTask?
	/// Everything heard so far, across the recognizer's pauses and restarts.
	private var phrases = LivePhrases()
	private var latest: String { phrases.text }
	/// Counts recognition tasks: results from one that was replaced are ignored.
	private var generation = 0
	private var restarts = 0
	private var isDone = false
	/// `flush()` was called: the audio has ended, and an error from here on is the recognizer's way of finishing.
	private var isFlushing = false
	/// `cancel()` was called: nothing more is reported.
	private var isCancelled = false
	private let format = AVAudioFormat(
		commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

	func start(claudeToken: String?) {
		SFSpeechRecognizer.requestAuthorization { status in
			DispatchQueue.main.async { [weak self] in
				guard let self, !self.isDone else { return }
				guard status == .authorized else {
					Log.info(message: "apple speech: not allowed (\(status.rawValue))")
					self.fail(
						title: "Speech recognition is off",
						detail: "Allow Zen under System Settings → Privacy & Security → Speech Recognition.")
					return
				}
				self.begin()
			}
		}
	}

	private func begin() {
		guard !isDone else { return }
		let recognizer =
			self.recognizer
			?? [SFSpeechRecognizer(locale: Locale.current), SFSpeechRecognizer(locale: Locale(identifier: "en-US"))]
			.compactMap { $0 }.first { $0.supportsOnDeviceRecognition }
		guard let recognizer else {
			Log.info(message: "apple speech: no on-device recognizer for \(Locale.current.identifier)")
			fail(
				title: "On-device speech isn't available",
				detail:
					"Zen keeps your voice on this Mac. Wait for Parakeet to finish downloading (Settings → Voice).")
			return
		}
		self.recognizer = recognizer
		let request = SFSpeechAudioBufferRecognitionRequest()
		request.shouldReportPartialResults = true
		request.requiresOnDeviceRecognition = true
		request.addsPunctuation = true
		request.contextualStrings = Constants.speechKeyterms
		lock.withLock {
			guard !isClosed else { return }
			for buffer in pending { request.append(buffer) }
			pending = []
			pendingFrames = 0
			self.request = request
		}
		generation += 1
		let generation = generation
		if Self.isBreakTest {
			Log.info(message: "apple speech: breaking on purpose (ZenTestBreakAppleSpeech)")
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
				guard let self, self.generation == generation else { return }
				self.stopped(by: NSError(domain: "kAFAssistantErrorDomain", code: 1107))
			}
		}
		task = recognizer.recognitionTask(with: request) { [weak self] result, error in
			DispatchQueue.main.async {
				guard let self, self.generation == generation else { return }
				if let result {
					self.handle(result: result)
				} else if let error {
					self.stopped(by: error as NSError)
				}
			}
		}
		// Started again after the audio had already ended: there's nothing more to wait for.
		if isFlushing { request.endAudio() }
	}

	private func handle(result: SFSpeechRecognitionResult) {
		guard !isDone else { return }
		let words = result.bestTranscription.formattedString
		// The last result can come back empty after its phrases were closed: what was heard stands.
		if !(result.isFinal && words.isEmpty) {
			phrases.update(words, closesPhrase: !result.isFinal && result.speechRecognitionMetadata != nil)
		}
		if !result.isFinal {
			onTranscript?(Transcript(text: latest, isFinal: false))
		} else if !isFlushing, canRestart {
			// It finished on its own while you may still be talking.
			onTranscript?(Transcript(text: latest, isFinal: false))
			restart(reason: "it finished early")
		} else {
			finish()
		}
	}

	/// The recognizer ended with an error (main thread). After `flush()` that's how it finishes (with "no speech"
	/// when it heard nothing): what it heard is the answer. Before then it's started again, up to `maxRestarts`
	/// times; after that the words so far are kept, and `onError` says it stopped (Zen tells you, if it heard
	/// nothing; Parakeet still has the audio).
	func stopped(by error: NSError) {
		guard !isDone else { return }
		Log.info(message: "apple speech: ended (\(error.domain) \(error.code)) after \(latest.count) characters")
		let isFault = !Self.isNoSpeech(error)
		// Its words may miss what it was hearing as it quit, even once it's running again.
		if isFault { hasBroken = true }
		if isFlushing {
			finish()
			return
		}
		if canRestart {
			restart(reason: isFault ? "error \(error.code)" : "it heard nothing for a while")
			return
		}
		isDone = true
		hasStoppedEarly = true
		task?.cancel()
		close()
		if !latest.isEmpty { onTranscript?(Transcript(text: latest, isFinal: true)) }
		// Hearing nothing is no fault: the listen goes on to its own end (`flush()` then finishes it).
		if isFault { onError?(Self.problem(for: error)) }
	}

	/// Only a recognizer that really started is started again (not one that was never allowed or available).
	private var canRestart: Bool { recognizer != nil && restarts < Self.maxRestarts && !isCancelled }

	/// A new recognition task for the rest of the listen. The words so far are kept, and the audio meanwhile waits
	/// in `pending`.
	private func restart(reason: String) {
		restarts += 1
		Log.info(message: "apple speech: starting again (\(reason); \(restarts) of \(Self.maxRestarts))")
		phrases.close()
		generation += 1  // the old task's results are ignored from here
		task?.cancel()
		task = nil
		lock.withLock { request = nil }
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.begin() }
	}

	func send(pcm: Data) {
		let count = pcm.count / 2
		guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))
		else {
			return
		}
		buffer.frameLength = AVAudioFrameCount(count)
		let out = buffer.floatChannelData![0]
		pcm.withUnsafeBytes { raw in
			let samples = raw.bindMemory(to: Int16.self)
			for i in 0..<count { out[i] = Float(samples[i]) / 32768 }
		}
		lock.withLock {
			guard !isClosed else { return }
			if let request {
				request.append(buffer)
			} else if pendingFrames < 30 * 16000 {
				pending.append(buffer)
				pendingFrames += count
			}
		}
	}

	private func close() {
		lock.withLock {
			isClosed = true
			request = nil
			pending = []
		}
	}

	/// Always ends in `onFinished` (unless cancelled), even when the recognizer stopped long before: a listen left
	/// waiting on a recognizer that had quit never ended, and nothing said in it was sent.
	func flush() {
		guard !isCancelled else { return }
		guard !isDone else {
			onFinished?()  // it stopped early: what it heard (already passed on) is all there is
			return
		}
		isFlushing = true
		lock.withLock { request }?.endAudio()
		// The final result normally lands within a moment; don't wait forever for it.
		DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.finish() }
	}

	func cancel() {
		isCancelled = true
		isDone = true
		task?.cancel()
		close()
	}

	private func finish() {
		guard !isDone else { return }
		isDone = true
		if !isFlushing { hasStoppedEarly = true }
		task?.finish()
		close()
		onTranscript?(Transcript(text: latest, isFinal: true))
		onFinished?()
	}

	private func fail(title: String, detail: String) {
		guard !isDone else { return }
		isDone = true
		hasBroken = true
		hasStoppedEarly = true
		close()
		onError?(ServiceProblem(title: title, detail: detail))
		onFinished?()
	}
}
