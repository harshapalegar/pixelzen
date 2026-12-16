import Foundation
import Testing

@testable import PixelZen

/// A listen must end with what was said even when Apple's live recognizer quits under it (macOS's speech service
/// aborted at every request on 1 Dec, with the disk full) while Parakeet is still loading.
@Suite(.serialized) struct SpeechSessionTests {
	private let quit = NSError(domain: "kAFAssistantErrorDomain", code: 1107)
	private let noSpeech = NSError(domain: "kAFAssistantErrorDomain", code: 1110)

	/// Runs `body` with Parakeet taken as not loaded yet (the first 20–30 s after launch).
	private func whileParakeetLoads(_ body: () -> Void) {
		let wasReady = ParakeetEngine.isReady
		defer { ParakeetEngine.isReady = wasReady }
		ParakeetEngine.isReady = false
		body()
	}

	// MARK: Where the words come from

	@Test func parakeetOnceLoaded() {
		#expect(FinalWords.source(isParakeetReady: true, isPreviewLive: true) == .parakeet)
		#expect(FinalWords.source(isParakeetReady: true, isPreviewLive: false) == .parakeet)
	}

	@Test func liveWordsWhileParakeetLoads() {
		#expect(FinalWords.source(isParakeetReady: false, isPreviewLive: true) == .preview)
	}

	/// The bug: the live words stopped, and nothing else had the audio.
	@Test func parakeetHearsItWhenTheLiveWordsStopped() {
		#expect(FinalWords.source(isParakeetReady: false, isPreviewLive: false) == .parakeet)
	}

	@Test func previewWordsOnlyWhenItFinishedCleanly() {
		#expect(FinalWords.previewWords("Open the calendar.", hasBroken: false) == "Open the calendar.")
		#expect(FinalWords.previewWords("", hasBroken: false) == "")
		#expect(FinalWords.previewWords("Open the", hasBroken: true) == nil)
		#expect(FinalWords.previewWords("", hasBroken: true) == nil)
	}

	@Test func keepsParakeetsSessionWhileItLoads() {
		whileParakeetLoads {
			var config = Config()
			config.speechToText.provider = .parakeet
			#expect(SpeechToTextProviders.active(config: config).id == .parakeet)
		}
	}

	// MARK: Apple's recognizer quitting

	@Test func quittingBeforeTheEndIsReported() {
		let session = AppleSpeechSession()
		var problems: [ServiceProblem] = []
		session.onError = { problems.append($0) }
		session.stopped(by: quit)
		#expect(problems.count == 1)
		#expect(problems.first?.title == "Apple's speech recognition stopped")
		#expect(session.hasBroken)
		#expect(session.hasStoppedEarly)
	}

	/// The listen used to hang here: flush() returned without finishing, so nothing said was ever sent.
	@Test func flushFinishesAfterTheRecognizerQuit() {
		let session = AppleSpeechSession()
		var finished = 0
		session.stopped(by: quit)
		session.onFinished = { finished += 1 }
		session.flush()
		#expect(finished == 1)
	}

	@Test func hearingNothingIsNoFault() {
		let session = AppleSpeechSession()
		var problems: [ServiceProblem] = []
		var finished = 0
		session.onError = { problems.append($0) }
		session.stopped(by: noSpeech)
		#expect(problems.isEmpty)
		#expect(!session.hasBroken)
		#expect(session.hasStoppedEarly)
		session.onFinished = { finished += 1 }
		session.flush()
		#expect(finished == 1)
	}

	@Test func noSpeechAtTheEndFinishesCleanly() {
		let session = AppleSpeechSession()
		var finals: [String] = []
		var finished = 0
		session.onTranscript = { if $0.isFinal { finals.append($0.text) } }
		session.onFinished = { finished += 1 }
		session.flush()
		session.stopped(by: noSpeech)
		#expect(finished == 1)
		#expect(finals == [""])
		#expect(!session.hasBroken)
		#expect(!session.hasStoppedEarly)
	}

	@Test func quittingWhileFinishingIsMarkedBroken() {
		let session = AppleSpeechSession()
		var finished = 0
		session.onFinished = { finished += 1 }
		session.flush()
		session.stopped(by: quit)
		#expect(finished == 1)
		#expect(session.hasBroken)
	}

	@Test func cancelledSessionsStayQuiet() {
		let session = AppleSpeechSession()
		var finished = 0
		session.onFinished = { finished += 1 }
		session.cancel()
		session.flush()
		session.stopped(by: quit)
		#expect(finished == 0)
	}

	@Test func saysWhenTheDiskIsTheReason() {
		let full = AppleSpeechSession.problem(for: quit, availableBytes: 200_000_000)
		#expect(full.detail.contains("disk is nearly full"))
		let roomy = AppleSpeechSession.problem(for: quit, availableBytes: 50_000_000_000)
		#expect(!roomy.detail.contains("disk"))
		#expect(roomy.detail.contains("1107"))
	}

	// MARK: Parakeet's session

	@Test func liveWordsStopWhenThePreviewQuits() {
		whileParakeetLoads {
			let preview = AppleSpeechSession()
			let session = ParakeetSession(preview: preview)
			#expect(session.isStreamingInterim)
			preview.stopped(by: quit)
			#expect(!session.isStreamingInterim)  // the mic level tells when you're talking now
		}
	}

	@Test func noPreviewMeansNoLiveWordsWhileParakeetLoads() {
		whileParakeetLoads {
			#expect(!ParakeetSession(preview: nil).isStreamingInterim)
		}
	}

	/// Once Parakeet is loaded, its own reads are the live words, and Apple's recognizer isn't started at all.
	@Test func parakeetGivesTheLiveWordsOnceLoaded() {
		let wasReady = ParakeetEngine.isReady
		defer { ParakeetEngine.isReady = wasReady }
		ParakeetEngine.isReady = true
		#expect(ParakeetSession.makePreview() == nil)
		#expect(ParakeetSession(preview: nil).isStreamingInterim)
	}

	// MARK: Apple's phrases (it starts over after each pause)

	/// What Apple's recognizer sent on 2 Dec (macOS 26.3) for three sentences with 2.5 s pauses between them: each
	/// phrase ends with a result carrying metadata, and the next result holds only the new words. Zen showed only
	/// the last phrase.
	@Test func keepsEveryPhraseAcrossPauses() {
		var phrases = LivePhrases()
		for words in ["Please", "Please check my", "Please check my calendar for tomorrow morning"] {
			phrases.update(words)
		}
		phrases.update("Please check my calendar for tomorrow morning", closesPhrase: true)
		#expect(phrases.text == "Please check my calendar for tomorrow morning")
		for words in [
			"And", "And then", "And then send a message to Pri",
			"And then send a message to Priya, saying I will be late",
		] {
			phrases.update(words)
		}
		phrases.update("And then send a message to Priya, saying I will be late", closesPhrase: true)
		phrases.update("Thanks")
		phrases.update("Thanks a lot")
		#expect(
			phrases.text
				== "Please check my calendar for tomorrow morning And then send a message to Priya, saying I will be late Thanks a lot"
		)
	}

	/// A macOS that keeps every word in each result (no starting over) mustn't get them twice.
	@Test func phrasesThatGoOnAreNotDoubled() {
		var phrases = LivePhrases()
		phrases.update("Open the calendar", closesPhrase: true)
		phrases.update("Open the calendar and check tomorrow")
		#expect(phrases.text == "Open the calendar and check tomorrow")
		// Its last word changed: still the same phrase.
		phrases.update("Open the calendar and check tomorrow", closesPhrase: true)
		phrases.update("Open the calendar and check tomorrow's plans")
		#expect(phrases.text == "Open the calendar and check tomorrow's plans")
	}

	/// No closing result, but the recognizer plainly started over.
	@Test func startingOverWithoutMetadata() {
		var phrases = LivePhrases()
		phrases.update("Please check my calendar for tomorrow")
		phrases.update("And then")
		#expect(phrases.text == "Please check my calendar for tomorrow And then")
	}

	/// A correction of the first words isn't a new phrase.
	@Test func correctionsReplaceThePhrase() {
		var phrases = LivePhrases()
		phrases.update("Then please open")
		phrases.update("Zen, please open the")
		#expect(phrases.text == "Zen, please open the")
		phrases.update("Zen, please open the search for next Friday")
		phrases.update("Zen, please open the search for flights next Friday")
		#expect(phrases.text == "Zen, please open the search for flights next Friday")
	}

	@Test func closingKeepsTheWordsSoFar() {
		var phrases = LivePhrases()
		phrases.update("Check my")
		phrases.close()
		phrases.update("email")
		#expect(phrases.text == "Check my email")
		phrases.close()
		phrases.close()
		#expect(phrases.text == "Check my email")
	}

	// MARK: Parakeet's live reads

	private let second = LiveReads.bytes(1)

	@Test func readsEveryFewTenthsWhileYouTalk() {
		var reads = LiveReads()
		let tooSoon = reads.heard(count: LiveReads.bytes(0.2), isSound: true)
		#expect(tooSoon == nil)
		let first = reads.heard(count: LiveReads.bytes(0.4), isSound: true)
		#expect(first == LiveReads.Job(anchor: 0, end: LiveReads.bytes(0.4), keepsStart: false))
		let meanwhile = reads.heard(count: LiveReads.bytes(0.9), isSound: true)
		#expect(meanwhile == nil)  // one at a time
		reads.finished(words: "Please check")
		#expect(reads.text == "Please check")
		#expect(reads.hasRead)
		let next = reads.heard(count: LiveReads.bytes(1.0), isSound: true)
		#expect(next?.end == LiveReads.bytes(1.0))
	}

	@Test func quietIsNotReadAgain() {
		var reads = LiveReads()
		let silent = reads.heard(count: second, isSound: false)
		#expect(silent == nil)  // nobody talking yet
		_ = reads.heard(count: 2 * second, isSound: true)
		reads.finished(words: "Hello")
		// One more read once it's quiet (the last one may have caught a word half said), then none.
		let owed = reads.heard(count: 3 * second, isSound: false)
		#expect(owed != nil)
		reads.finished(words: "Hello there.")
		let after = reads.heard(count: 4 * second, isSound: false)
		let later = reads.heard(count: 5 * second, isSound: false)
		#expect(after == nil)
		#expect(later == nil)
		#expect(reads.text == "Hello there.")
	}

	@Test func aFailedReadKeepsTheWords() {
		var reads = LiveReads()
		_ = reads.heard(count: second, isSound: true)
		reads.finished(words: "Open Notes")
		_ = reads.heard(count: 2 * second, isSound: true)
		reads.finished(words: nil)
		#expect(reads.text == "Open Notes")
		#expect(!reads.isReading)
	}

	/// A long dictation is read in stretches: the start of a long one is read once, kept, and not read again.
	@Test func longStretchesKeepTheirStart() {
		var reads = LiveReads()
		_ = reads.heard(count: 9 * second, isSound: true)
		reads.finished(words: "First part of it")
		let job = reads.heard(count: 11 * second, isSound: true)
		#expect(job?.keepsStart == true)
		reads.finished(words: "and the rest", keeping: (words: "First part of it, all of it.", cut: 8 * second))
		#expect(reads.text == "First part of it, all of it. and the rest")
		#expect(reads.anchor == 8 * second)
		let next = reads.heard(count: 12 * second, isSound: true)
		#expect(next == LiveReads.Job(anchor: 8 * second, end: 12 * second, keepsStart: false))
	}

	/// Kept, but the rest couldn't be read: the old read covered the kept audio, so it goes.
	@Test func keptWithoutTheRest() {
		var reads = LiveReads()
		_ = reads.heard(count: 11 * second, isSound: true)
		reads.finished(words: nil, keeping: (words: "All of the start.", cut: 7 * second))
		#expect(reads.text == "All of the start.")
	}

	/// 16 kHz s16le: a tone, with silence from `gapStart` to `gapEnd` seconds.
	private func speech(seconds: Double, gapStart: Double, gapEnd: Double) -> Data {
		let count = Int(seconds * 16000)
		var samples = [Int16](repeating: 0, count: count)
		for i in 0..<count {
			let t = Double(i) / 16000
			if t < gapStart || t >= gapEnd { samples[i] = Int16(8000 * sin(2 * .pi * 220 * t)) }
		}
		return samples.withUnsafeBytes { Data($0) }
	}

	@Test func cutsInThePause() {
		let pcm = speech(seconds: 11, gapStart: 6.2, gapEnd: 6.8)
		let cut = Double(LiveReads.cut(in: pcm, from: 0, to: pcm.count)) / Double(second)
		#expect(cut > 6.2 && cut < 6.8)
		#expect(LiveReads.cut(in: pcm, from: 0, to: pcm.count) % 2 == 0)
	}

	@Test func cutsNeitherTooEarlyNorTooLate() {
		// The only silence is in the first second: the cut still leaves 2 s before it and 1.5 s after.
		let pcm = speech(seconds: 11, gapStart: 0.2, gapEnd: 0.8)
		let cut = LiveReads.cut(in: pcm, from: 0, to: pcm.count)
		#expect(cut >= 2 * second)
		#expect(cut <= pcm.count - LiveReads.bytes(1.5))
	}

	@Test func soundOrQuiet() {
		#expect(LiveReads.isSound(speech(seconds: 0.1, gapStart: 1, gapEnd: 1)))
		#expect(!LiveReads.isSound(speech(seconds: 0.1, gapStart: 0, gapEnd: 1)))
		#expect(!LiveReads.isSound(Data()))
	}

	/// While Parakeet loads, a preview that heard you to the end gives the words (no wait for the model).
	@Test func usesTheLiveWordsWhileParakeetLoads() {
		whileParakeetLoads {
			let preview = AppleSpeechSession()
			let session = ParakeetSession(preview: preview)
			var finals: [String] = []
			var finished = 0
			session.onTranscript = { if $0.isFinal { finals.append($0.text) } }
			session.onFinished = { finished += 1 }
			session.flush()
			preview.stopped(by: noSpeech)  // how the preview finishes a listen it heard nothing in
			#expect(finished == 1)
			#expect(finals == [""])
		}
	}
}
