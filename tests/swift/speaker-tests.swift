import AVFoundation
import Foundation
import SwiftUI
import Testing

@testable import PixelZen

/// An output that takes its time to start, as Bluetooth headphones do while they go into call mode. It notes each call,
/// and every one made on the main thread.
private final class SlowOutput: SpeakerOutput, @unchecked Sendable {
	private let startSeconds: TimeInterval
	/// The first buffer never reports back until the player is stopped: the output went quiet under the reply.
	private let isFirstBufferStuck: Bool
	/// How many starts fail first, and how many after them start and are stopped by macOS at once.
	private var failingStarts: Int
	private var brokenStarts: Int
	struct NoOutput: Error {}
	private let lock = NSLock()
	private var log: [String] = []
	private var mainThreadCalls = 0
	private var running = false
	private var schedules = 0
	private var stuck: [() -> Void] = []

	init(
		startSeconds: TimeInterval, isFirstBufferStuck: Bool = false, failingStarts: Int = 0, brokenStarts: Int = 0
	) {
		self.startSeconds = startSeconds
		self.isFirstBufferStuck = isFirstBufferStuck
		self.failingStarts = failingStarts
		self.brokenStarts = brokenStarts
	}

	var calls: [String] { lock.withLock { log } }
	var callsOnMainThread: Int { lock.withLock { mainThreadCalls } }

	/// macOS stopped the engine: the output changed under it.
	func stopByItself() { lock.withLock { running = false } }

	private func note(_ call: String) {
		lock.withLock {
			log.append(call)
			if Thread.isMainThread { mainThreadCalls += 1 }
		}
	}

	var isRunning: Bool {
		lock.withLock {
			if Thread.isMainThread { mainThreadCalls += 1 }
			return running
		}
	}

	func start() throws {
		note("start")
		Thread.sleep(forTimeInterval: startSeconds)
		try lock.withLock {
			guard failingStarts == 0 else {
				failingStarts -= 1
				throw NoOutput()
			}
			running = brokenStarts == 0
			brokenStarts = max(0, brokenStarts - 1)
		}
	}

	func pause() {
		note("pause")
		lock.withLock { running = false }
	}

	func play() { note("play") }

	func stopPlaying() {
		note("stop")
		// A stopped player reports what it had waiting as played.
		let waiting = lock.withLock {
			let waiting = stuck
			stuck = []
			return waiting
		}
		for played in waiting { played() }
	}

	func setVolume(_ volume: Float) { note("volume \(volume)") }

	func schedule(buffer: AVAudioPCMBuffer, played: @escaping () -> Void) {
		note("schedule")
		let isStuck = lock.withLock {
			schedules += 1
			guard isFirstBufferStuck, schedules == 1 else { return false }
			stuck.append(played)
			return true
		}
		guard !isStuck else { return }
		let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
		DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: played)
	}
}

/// A voice that says each part as a quarter second of silence, at once.
private struct QuietVoice: TextToSpeechProvider {
	let id = TextToSpeechProviderID.kokoro
	let title = "Quiet"
	let subtitle = "Silence, for tests"
	let icon = "speaker"
	let credential = ProviderCredential.none

	func synthesize(text: String, config: Config) -> AsyncThrowingStream<AVAudioPCMBuffer, Error> {
		AsyncThrowingStream { continuation in
			if let format = AVAudioFormat(
				commonFormat: .pcmFormatFloat32, sampleRate: 24000, channels: 1, interleaved: false),
				let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 6000)
			{
				buffer.frameLength = 6000
				continuation.yield(buffer)
			}
			continuation.finish()
		}
	}

	@MainActor func settingsSection(model: SettingsModel) -> AnyView { AnyView(EmptyView()) }
}

/// A voice that gives its first `count` parts and then nothing, ever; it notes what it was asked to say.
private final class StuckVoice: TextToSpeechProvider, @unchecked Sendable {
	let id: TextToSpeechProviderID
	let title = "Stuck"
	let subtitle = "Stops answering, for tests"
	let icon = "speaker"
	let credential = ProviderCredential.none
	private let count: Int
	private let lock = NSLock()
	private var asked: [String] = []
	private var held: [AsyncThrowingStream<AVAudioPCMBuffer, Error>.Continuation] = []
	var said: [String] { lock.withLock { asked } }

	init(id: TextToSpeechProviderID, count: Int) {
		self.id = id
		self.count = count
	}

	func synthesize(text: String, config: Config) -> AsyncThrowingStream<AVAudioPCMBuffer, Error> {
		let isStuck = lock.withLock {
			asked.append(text)
			return asked.count > count
		}
		guard isStuck else { return QuietVoice().synthesize(text: text, config: config) }
		return AsyncThrowingStream { continuation in lock.withLock { held.append(continuation) } }
	}

	@MainActor func settingsSection(model: SettingsModel) -> AnyView { AnyView(EmptyView()) }
}

/// Waits (up to 5 s) for `condition`, looking every 10 ms.
@MainActor private func waitUntil(_ condition: () -> Bool) async {
	let deadline = Date().addingTimeInterval(5)
	while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
}

/// The speaker drives its output from a queue of its own: an output that takes seconds to start (the WH-1000XM5 going
/// into call mode froze Zen for ~5 s at a time, 1 and 2 Dec) never holds the main thread.
@Suite(.serialized) @MainActor struct SpeakerOutputTests {
	private func feed(_ text: String) -> SpeechFeed {
		let feed = SpeechFeed()
		feed.add(text)
		feed.finish()
		return feed
	}

	@Test(.timeLimit(.minutes(1))) func aSlowOutputStartNeverHoldsTheMainThread() async {
		let output = SlowOutput(startSeconds: 1.5)
		let speaker = Speaker(output: output)
		var isFinished = false
		let began = Date()
		speaker.speak(feed: feed("One moment."), config: Config(), voice: QuietVoice()) { isFinished = true }
		#expect(Date().timeIntervalSince(began) < 0.5)
		// The main thread answers at once, while the output is still starting.
		let asked = Date()
		await withCheckedContinuation { (answered: CheckedContinuation<Void, Never>) in
			DispatchQueue.main.async { answered.resume() }
		}
		#expect(Date().timeIntervalSince(asked) < 0.5)
		#expect(!isFinished)
		await waitUntil { isFinished }
		#expect(isFinished)
		await waitUntil { output.calls.count >= 6 }
		#expect(output.callsOnMainThread == 0)
		// The sentence went to the player once the output was up, played to the end, and then the player stopped. Had
		// it been counted while the output started, it would have been taken as heard and never played.
		#expect(output.calls == ["volume 1.0", "start", "play", "schedule", "stop", "volume 1.0"])
	}

	@Test(.timeLimit(.minutes(1))) func aChangedOutputStartsAgainOffTheMainThreadAndTheSentencePlaysAgain() async {
		let output = SlowOutput(startSeconds: 0.8, isFirstBufferStuck: true)
		let speaker = Speaker(output: output)
		var isFinished = false
		speaker.speak(feed: feed("The weather is fine today."), config: Config(), voice: QuietVoice()) {
			isFinished = true
		}
		await waitUntil { output.calls.contains("schedule") }
		// A headset going into call mode: macOS stops the engine, and the sentence's sound is gone with it.
		output.stopByItself()
		speaker.outputChanged()
		await waitUntil { isFinished }
		#expect(isFinished)
		await waitUntil { output.calls.count >= 10 }
		#expect(output.callsOnMainThread == 0)
		#expect(
			output.calls == [
				"volume 1.0", "start", "play", "schedule",
				"stop", "start", "play", "schedule",  // played again from its start, on the output as it is now
				"stop", "volume 1.0",
			])
	}

	@Test(.timeLimit(.minutes(1))) func stoppingAndDippingNeverWaitOnTheOutput() async {
		let output = SlowOutput(startSeconds: 2)
		let speaker = Speaker(output: output)
		var finished = false
		speaker.speak(feed: feed("Hello there."), config: Config(), voice: QuietVoice()) { finished = true }
		let began = Date()
		speaker.setDipped(true)
		speaker.stop()  // Esc while the headset is still switching
		#expect(Date().timeIntervalSince(began) < 0.5)
		#expect(finished)
		#expect(!speaker.isSpeaking)
		await waitUntil { output.calls.count >= 6 }
		#expect(output.callsOnMainThread == 0)
		#expect(output.calls == ["volume 1.0", "start", "play", "volume 0.3", "stop", "volume 1.0"])
	}

	/// A headset busy with its switch of modes can't be started yet: the reply was given up, and only ever shown.
	@Test(.timeLimit(.minutes(1))) func aReplyWhoseOutputIsNotThereYetIsTriedAgain() async {
		let output = SlowOutput(startSeconds: 0, failingStarts: 2, brokenStarts: 1)
		let speaker = Speaker(output: output)
		var isFinished = false
		speaker.speak(feed: feed("One moment."), config: Config(), voice: QuietVoice()) { isFinished = true }
		await waitUntil { isFinished }
		#expect(isFinished)
		await waitUntil { output.calls.count >= 8 }
		// The start that macOS undid at once isn't played on: a player on a stopped engine takes the app down.
		#expect(
			output.calls == [
				"volume 1.0", "start", "start", "start", "start", "play", "schedule", "stop", "volume 1.0",
			])
	}

	@Test(.timeLimit(.minutes(1))) func aReplyWithNoOutputAtAllFinishes() async {
		let output = SlowOutput(startSeconds: 0, failingStarts: 100)
		let speaker = Speaker(output: output)
		var isFinished = false
		speaker.speak(feed: feed("One moment."), config: Config(), voice: QuietVoice()) { isFinished = true }
		await waitUntil { isFinished }
		#expect(isFinished)
		#expect(!output.calls.contains("play"))
		#expect(output.calls.filter { $0 == "start" }.count == Constants.speakerRestartTries)
	}

	/// A model stuck on the Neural Engine left Zen "speaking" in silence until you stopped it.
	@Test(.timeLimit(.minutes(1))) func aVoiceThatStopsAnsweringIsTakenOverFrom() async {
		let output = SlowOutput(startSeconds: 0)
		let speaker = Speaker(output: output)
		let stuck = StuckVoice(id: .openai, count: 1)
		let other = StuckVoice(id: .system, count: 100)
		speaker.voiceSilenceLimit = 0.3
		speaker.fallbackVoice = other
		let feed = SpeechFeed()
		for sentence in ["The first one is said.", "The second one isn't.", "Nor the third."] { feed.add(sentence) }
		feed.finish()
		var isFinished = false
		speaker.speak(feed: feed, config: Config(), voice: stuck) { isFinished = true }
		await waitUntil { isFinished }
		#expect(isFinished)
		#expect(stuck.said == ["The first one is said.", "The second one isn't."])
		#expect(other.said == ["The second one isn't.", "Nor the third."])
	}

	@Test(.timeLimit(.minutes(1))) func withNoVoiceAnsweringTheReplyFinishes() async {
		let output = SlowOutput(startSeconds: 0)
		let speaker = Speaker(output: output)
		let stuck = StuckVoice(id: .openai, count: 0)
		let other = StuckVoice(id: .system, count: 0)
		speaker.voiceSilenceLimit = 0.2
		speaker.fallbackVoice = other
		let feed = SpeechFeed()
		for number in 1...20 { feed.add("This is sentence number \(number).") }
		feed.finish()
		var isFinished = false
		let began = Date()
		speaker.speak(feed: feed, config: Config(), voice: stuck) { isFinished = true }
		await waitUntil { isFinished }
		#expect(isFinished)
		#expect(Date().timeIntervalSince(began) < 3)  // not 0.2 s for each of the twenty
		#expect(other.said.count == 1)
	}

	/// Slow isn't stuck: audio that keeps coming, however long in all, is played to the end.
	@Test(.timeLimit(.minutes(1))) func aSlowVoiceIsWaitedFor() async throws {
		let slow = AsyncThrowingStream<AVAudioPCMBuffer, Error> { continuation in
			Task {
				for _ in 0..<5 {
					try? await Task.sleep(nanoseconds: 150_000_000)
					guard let buffer = KokoroTextToSpeech.buffer(samples: [0, 0, 0]) else { continue }
					continuation.yield(buffer)
				}
				continuation.finish()
			}
		}
		var count = 0
		for try await _ in VoiceSilence.failing(slow, afterSilenceOf: 0.5) { count += 1 }
		#expect(count == 5)
		let failing = AsyncThrowingStream<AVAudioPCMBuffer, Error> { $0.finish(throwing: SlowOutput.NoOutput()) }
		await #expect(throws: SlowOutput.NoOutput.self) {
			for try await _ in VoiceSilence.failing(failing, afterSilenceOf: 5) {}
		}
	}

	/// Stopped by you: the voice is told, so it doesn't work on for nothing.
	@Test(.timeLimit(.minutes(1))) func aReplyCutOffStopsTheVoice() async {
		let wasStopped = NSLock()
		var isStopped = false
		let endless = AsyncThrowingStream<AVAudioPCMBuffer, Error> { continuation in
			continuation.onTermination = { _ in wasStopped.withLock { isStopped = true } }
		}
		let listening = Task {
			for try await _ in VoiceSilence.failing(endless, afterSilenceOf: 30) {}
		}
		try? await Task.sleep(nanoseconds: 50_000_000)
		listening.cancel()
		await waitUntil { wasStopped.withLock { isStopped } }
		#expect(wasStopped.withLock { isStopped })
	}

	/// After a timeout starts reloading Kokoro, becoming ready again lifts the 60 s rest immediately so the next reply
	/// uses Kokoro instead of staying on the macOS voice.
	@Test func becomingReadyLiftsKokoroRestImmediately() {
		let wasReady = KokoroEngine.isReady
		let oldStatus = KokoroEngine.status
		defer {
			KokoroEngine.set(status: oldStatus)
			KokoroEngine.isReady = wasReady
		}
		KokoroEngine.rest(seconds: 60, reload: false)
		#expect(KokoroEngine.isResting)
		KokoroEngine.set(status: .loading)
		#expect(KokoroEngine.isResting)
		KokoroEngine.set(status: .ready)
		#expect(!KokoroEngine.isResting)
		#expect(KokoroEngine.isReady)
	}
}
