import CoreAudio
import Foundation
import Testing

@testable import PixelZen

/// docs/zen/WAKE-PLAN.md: "Hey Zen".
@Suite struct WakeWordTests {
	// MARK: The phrase

	@Test(arguments: [
		("Hey Zen", ""), ("Hey Zen.", ""), ("Hey, Zen!", ""), ("hey zen what time is it", "what time is it"),
		("Hi Zen, open Notes.", "open Notes."), ("Okay Zen, play some jazz", "play some jazz"),
		("OK, Zen. What's 2 + 2?", "What's 2 + 2?"), ("Um, hey Zen, open Safari", "open Safari"),
		("Hazen, what's the weather?", "what's the weather?"), ("Hello Zen", ""), ("Hey Zén, stop.", "stop."),
		("Oh hey Zen — thanks", "thanks"),
		// How Parakeet heard a clear "Hey Zen" in live checks.
		("Hey Zan.", ""), ("Hey San, what time is it?", "what time is it?"), ("Hi Sen, open Notes", "open Notes"),
		// …and a soft one in an Indian English voice (4 Dec).
		("Hey Zim, what time is it?", "what time is it?"), ("Hey Z what time is it?", "what time is it?"),
	])
	func heyZenWakesWithWhatFollows(text: String, rest: String) {
		#expect(WakePhrase.match(text: text, isRelaxed: false) == rest)
	}

	@Test(arguments: [
		"I love Zen gardens", "Then send it", "Hey Jen, how are you?", "Hey then", "Ben is here",
		"Zen, open Notes", "Send it to Zen", "", "Hey", "Zenith is a brand", "So I said hey Zen to it",
		"Hey Zen's the name", "The zen of it", "Okay San Francisco it is", "OK, then we go", "Hey Sam",
	])
	func anythingElseDoesNot(text: String) {
		#expect(WakePhrase.match(text: text, isRelaxed: false) == nil)
	}

	/// Said alone in an Indian English accent (live, a person and the Rishi voice), Parakeet wrote "Hey Zen" as these.
	@Test(arguments: [
		"It's in.", "He's in.", "As in", "Is in.", "Hazen.", "Um, it's in.", "Hey Zen.", "Hi sin.", "Its in",
		"hes in", "Hey Zen", "Hey, then.", "Hey Z.", "Hi Zed",
		// Said softly (the Rishi and Aman voices, 4 Dec).
		"It is in.", "He is in.", "P is in.", "Please in.", "Please end.", "As and.",
	])
	func theAccentedPhraseSaidAloneWakes(text: String) {
		#expect(WakePhrase.isSaidAlone(text: text))
	}

	@Test(arguments: [
		"It's on.", "Hey son.", "He's in the kitchen.", "As in what?", "Season.", "Hasan!", "Hey Sean.", "Hey Jen.",
		"Then.", "Is it in?", "She's in.", "Yes in.", "Raisin.", "", "Okay.", "Austin.", "Hey Zane.", "Essen.",
		"Hey, Zain?", "Okay then.", "Hey then, what now?", "Hey Jen", "Hey.",
		"It is on.", "Please.", "Please stop.", "Please end it.", "It is in the drawer.", "He is in the office.",
	])
	func otherShortThingsSaidAloneDont(text: String) {
		#expect(!WakePhrase.isSaidAlone(text: text))
	}

	@Test func aCallReadOnPastItsSoundStillWakes() {
		// Half a second of sound can't hold "the middle of the": Parakeet ran on (the Tara voice, 4 Dec).
		#expect(WakePhrase.isSaidAlone(text: "He's in the middle of the", soundSeconds: 0.5))
		#expect(WakePhrase.isSaidAlone(text: "P is in the right.", soundSeconds: 0.6))
		// Long enough to have been said, or not known: the words as they are.
		#expect(!WakePhrase.isSaidAlone(text: "He's in the middle of the", soundSeconds: 1.4))
		#expect(!WakePhrase.isSaidAlone(text: "He's in the middle of the"))
		#expect(!WakePhrase.isSaidAlone(text: "He's in the kitchen.", soundSeconds: 1.0))
		#expect(!WakePhrase.isSaidAlone(text: "Is it in the box?", soundSeconds: 0.5))
	}

	@Test func saidAloneWakesOnlyOnceTheSoundHasEnded() {
		#expect(
			WakePhrase.wake(text: "Hey Zen, open Notes.", isEnded: false, isRelaxed: false, soundSeconds: nil)
				== "open Notes.")
		#expect(WakePhrase.wake(text: "He's in.", isEnded: true, isRelaxed: false, soundSeconds: 0.4) == "")
		#expect(WakePhrase.wake(text: "He's in.", isEnded: false, isRelaxed: false, soundSeconds: 0.4) == nil)
		#expect(WakePhrase.wake(text: "He's in the kitchen.", isEnded: true, isRelaxed: false, soundSeconds: 1) == nil)
		// What a cut-off "Has anything else?" read as, with the quiet back in.
		#expect(WakePhrase.wake(text: "Has anything else?", isEnded: true, isRelaxed: false, soundSeconds: 0.5) == nil)
	}

	@Test(arguments: [
		("Hey Zen.", true), ("Um, hi Zen, open Notes", true), ("Okay Zen", true), ("Hazen.", false),
		("He's in.", false),
		("Hey Zan.", false), ("A Zen.", false), ("Hey", false), ("Zen", false), ("", false),
	])
	func onlyTheGreetingAndTheNameArePlain(text: String, isPlain: Bool) {
		#expect(WakePhrase.isPlain(text: text) == isPlain)
	}

	// MARK: What's read

	/// A room's quiet (about -60 dBFS) with `loud` stretches (seconds) of a -30 dBFS tone in it.
	private func room(seconds: Double, loud: [ClosedRange<Double>]) -> [Float] {
		var seed: UInt32 = 12345
		return (0..<Int(seconds * 16_000)).map { index in
			seed = seed &* 1_664_525 &+ 1_013_904_223
			let noise = (Float(seed) / Float(UInt32.max) * 2 - 1) * 0.0017
			let time = Double(index) / 16_000
			let isLoud = loud.contains { $0.contains(time) }
			return noise + (isLoud ? 0.045 * Float(sin(2 * Double.pi * 220 * time)) : 0)
		}
	}

	@Test func aCallIsReadWithoutTheQuietAroundIt() {
		let samples = room(seconds: 2.5, loud: [0.6...1.2])
		let trimmed = WakeAudio.trimmed(samples)
		let seconds = Double(trimmed.count) / 16_000
		// 0.2 s before the sound, 0.3 s after it.
		#expect(abs(seconds - 1.1) < 0.05)
	}

	@Test func whatsSaidAfterAPauseIsKept() {
		// "Hey Zen, … what time is it?": from the first sound to the last.
		let trimmed = WakeAudio.trimmed(room(seconds: 3, loud: [0.5...0.9, 1.3...2.2]))
		#expect(abs(Double(trimmed.count) / 16_000 - 2.2) < 0.05)
	}

	@Test func quietOrShortAudioIsReadAsItIs() {
		let quiet = room(seconds: 2, loud: [])
		#expect(WakeAudio.trimmed(quiet).count == quiet.count)
		let short = room(seconds: 0.15, loud: [0...0.1])
		#expect(WakeAudio.trimmed(short).count == short.count)
		// Sound to its very edges: nothing to cut.
		let full = room(seconds: 1.5, loud: [0...1.5])
		#expect(WakeAudio.trimmed(full).count == full.count)
	}

	@Test func relaxedTakesTheNameWhenAPauseFollows() {
		#expect(WakePhrase.match(text: "Zen, open Notes", isRelaxed: true) == "open Notes")
		#expect(WakePhrase.match(text: "Zen.", isRelaxed: true) == "")
		#expect(WakePhrase.match(text: "Zen", isRelaxed: true) == "")
		#expect(WakePhrase.match(text: "Zen is a great word", isRelaxed: true) == nil)
		#expect(WakePhrase.match(text: "Then, open Notes", isRelaxed: true) == nil)
		#expect(WakePhrase.match(text: "Zen-like calm is the goal", isRelaxed: true) == nil)
	}

	@Test func aListenBegunByThePhraseSendsTheRest() {
		#expect(WakePhrase.strip(text: "Hey Zen, open Notes.") == "open Notes.")
		// The full transcript can spell the name differently from the short one that woke Zen.
		#expect(WakePhrase.strip(text: "Hey then, open Notes") == "open Notes")
		#expect(WakePhrase.strip(text: "Hi Jen what's the time") == "what's the time")
		#expect(WakePhrase.strip(text: "Zen open notes") == "open notes")
		#expect(WakePhrase.strip(text: "Hazen open notes") == "open notes")
		#expect(WakePhrase.strip(text: "Hey San, what time is it?") == "what time is it?")
		#expect(WakePhrase.strip(text: "Hey Zun, open Notes") == "open Notes")
		#expect(WakePhrase.strip(text: "Hey, can you open Notes") == "Hey, can you open Notes")
		#expect(WakePhrase.strip(text: "Okay, open Safari") == "Okay, open Safari")  // the name got lost: keep it all
		#expect(WakePhrase.strip(text: "Hello world in Python") == "Hello world in Python")
		#expect(WakePhrase.strip(text: "Hey.") == "")
		#expect(WakePhrase.strip(text: "Hey Zen") == "")
		// Begun inside talk: the end of the word before can come first (live, 4 Dec).
		#expect(WakePhrase.strip(afterTalk: "Later, hey Zen, what time is it?") == "what time is it?")
		#expect(WakePhrase.strip(afterTalk: "Today, hey Zen, open my notes.") == "open my notes.")
		#expect(WakePhrase.strip(afterTalk: "Hey then, open Notes") == "open Notes")
		#expect(WakePhrase.strip(afterTalk: "Okay, I will check that") == "Okay, I will check that")
		// Already without it (a listen for the request after "Hey Zen" and a pause).
		#expect(WakePhrase.strip(text: "Open Notes") == "Open Notes")
		#expect(WakePhrase.strip(text: "What time is it?") == "What time is it?")
	}

	// MARK: When to check

	private let chunk = WakeSpotter.chunk

	private func run(_ readings: [Bool], from start: Date = Date(timeIntervalSince1970: 1000)) -> [WakeSpotter.Action] {
		var spotter = WakeSpotter()
		return readings.enumerated().map { index, isSpeech in
			spotter.reading(isSpeech: isSpeech, at: start.addingTimeInterval(Double(index) * chunk))
		}
	}

	@Test func heyZenAndAPauseIsCheckedWhenItEnds() {
		let start = Date(timeIntervalSince1970: 1000)
		let actions = run([true, true, true, false, false], from: start)
		#expect(actions.dropLast().allSatisfy { $0 == .none })
		let from = start.addingTimeInterval(-(chunk + WakeSpotter.preRoll))
		#expect(actions.last == .check(utterance: 1, start: from, isEnded: true))
	}

	@Test func talkingOnIsCheckedAfterASecondAndAQuarterAndAgainAtTheEnd() {
		let actions = run([true, true, true, true, true, true, true, false, false, false])
		#expect(actions[3] == .none)
		guard case .check(let utterance, _, let isEnded) = actions[4] else {
			Issue.record("expected a check at 1.28 s of speech, got \(actions[4])")
			return
		}
		#expect(!isEnded)
		#expect(actions[5...7].allSatisfy { $0 == .none })
		// Short (1.8 s): read again once over, in case the first read cut "Hey Zen" short.
		let from = Date(timeIntervalSince1970: 1000).addingTimeInterval(-(chunk + WakeSpotter.preRoll))
		#expect(actions[8] == .check(utterance: utterance, start: from, isEnded: true))
		#expect(actions[9] == .none)
	}

	@Test func longTalkIsReadAgainEverySecondAndAtItsEnd() {
		// A video talking on: "Hey Zen" said over it comes after its first read (0 of 40 woke Zen before, 4 Dec).
		let start = Date(timeIntervalSince1970: 1000)
		let actions = run(Array(repeating: true, count: 14) + [false, false, false], from: start)
		let at = { (index: Int) in start.addingTimeInterval(Double(index) * chunk) }
		#expect(
			actions[4]
				== .check(utterance: 1, start: at(0).addingTimeInterval(-(chunk + WakeSpotter.preRoll)), isEnded: false)
		)
		#expect(
			actions[8] == .roll(utterance: 1, start: at(8).addingTimeInterval(-WakeSpotter.rollSeconds), isEnded: false)
		)
		#expect(
			actions[12]
				== .roll(utterance: 1, start: at(12).addingTimeInterval(-WakeSpotter.rollSeconds), isEnded: false))
		// Over: its last two seconds and the pause, once more.
		let end = at(15).addingTimeInterval(-(WakeSpotter.rollSeconds + WakeSpotter.endSilence))
		#expect(actions[15] == .roll(utterance: 1, start: end, isEnded: true))
		#expect(actions.enumerated().filter { $0.element != .none }.map(\.offset) == [4, 8, 12, 15])
	}

	@Test func theSecondaryReadFindsTheCallWhereItStartsASentence() {
		let found = { (text: String) in WakePhrase.within(words: text.split(separator: " ").map(String.init)) }
		#expect(found("season. Hey Zen, what time is it?")?.index == 1)
		#expect(found("season. Hey Zen, what time is it?")?.rest == "what time is it?")
		#expect(found("Hey Zen.")?.index == 0)
		#expect(found("Hey Zen.")?.rest == "")
		#expect(found("the storm season. Um, hey Zen.")?.index == 4)
		#expect(found("Good evening. Hazen, open Notes.")?.rest == "open Notes.")
		#expect(found("Okay! Hey San, what time?")?.index == 1)
		// After a comma, with a pause after the name (live reads, 4 Dec).
		#expect(found("Went really well today, hey Zen.")?.index == 4)
		#expect(found("That later, hey Zen, what time?")?.rest == "what time?")
		#expect(found("Hey, hey Zen, open my notes.")?.rest == "open my notes.")
		#expect(found("Okay, I will check that later, hey Zen")?.index == 6)
		#expect(found("So, hey Zen is a funny name.") == nil)
		// Not starting a sentence, or not the phrase.
		#expect(found("So I said hey Zen to it.") == nil)
		#expect(found("the storm season hey Zen") == nil)
		#expect(found("Fine. Okay San Francisco.") == nil)
		#expect(found("We talked about how to stay zen at work.") == nil)
		#expect(found("Hey Jen, how are you?") == nil)
		#expect(found("") == nil)
	}

	@Test func aCoughIsNeverChecked() {
		#expect(run([true, false, false, false]).allSatisfy { $0 == .none })
	}

	@Test func aBreathMidSentenceDoesntEndIt() {
		// One quiet chunk between words: still the same thing said.
		let actions = run([true, true, false, true, false, false])
		#expect(actions[3] == .none)
		guard case .check(let utterance, _, let isEnded) = actions[5] else {
			Issue.record("expected a check at the end, got \(actions[5])")
			return
		}
		#expect(utterance == 1)
		#expect(isEnded)
	}

	@Test func eachThingSaidIsItsOwn() {
		var spotter = WakeSpotter()
		let start = Date(timeIntervalSince1970: 1000)
		var time = start
		func read(_ isSpeech: Bool) -> WakeSpotter.Action {
			defer { time = time.addingTimeInterval(chunk) }
			return spotter.reading(isSpeech: isSpeech, at: time)
		}
		for isSpeech in [true, true, false] { _ = read(isSpeech) }
		guard case .check(let first, _, _) = read(false) else {
			Issue.record("expected the first to be checked")
			return
		}
		for isSpeech in [true, true, false] { _ = read(isSpeech) }
		guard case .check(let second, _, _) = read(false) else {
			Issue.record("expected the second to be checked")
			return
		}
		#expect(second == first + 1)
		// Zen listened in between: a check still running belongs to something gone.
		spotter.reset()
		#expect(spotter.utterance == second + 1)
	}

	// MARK: Which mic

	typealias Device = MicrophoneCheck.Device
	private let builtIn = Device(
		id: 124, uid: "BuiltInMicrophoneDevice", name: "MacBook Air Microphone", isInput: true, isOutput: false,
		transport: kAudioDeviceTransportTypeBuiltIn)
	private let sonyIn = Device(
		id: 135, uid: "80-99-E7-C5-1E-4B:input", name: "WH-1000XM5", isInput: true, isOutput: false,
		transport: kAudioDeviceTransportTypeBluetooth)
	private let usb = Device(
		id: 140, uid: "AppleUSBAudioEngine:Blue:Yeti", name: "Yeti", isInput: true, isOutput: false,
		transport: kAudioDeviceTransportTypeUSB)
	private let teams = Device(
		id: 77, uid: "MSLoopbackDriverDevice_UID", name: "Microsoft Teams Audio", isInput: true, isOutput: true,
		transport: kAudioDeviceTransportTypeVirtual)

	private func choice(
		_ devices: [Device], preferred: String? = nil, defaultInput: AudioDeviceID?, isLidClosed: Bool,
		allowsHeadset: Bool = false
	) -> WakeMic.Choice {
		WakeMic.choice(
			preferred: preferred, devices: devices, defaultInput: defaultInput, isLidClosed: isLidClosed,
			allowsHeadset: allowsHeadset)
	}

	@Test func theMacsOwnMicWithTheLidOpen() {
		#expect(choice([builtIn, teams], defaultInput: builtIn.id, isLidClosed: false) == .use(builtIn.uid))
		// Headphones connected: the Mac's mic still, so they stay in full quality.
		#expect(choice([builtIn, sonyIn], defaultInput: sonyIn.id, isLidClosed: false) == .use(builtIn.uid))
	}

	@Test func lidClosedWithOnlyHeadphonesPauses() {
		// Your usual setup: keeping the earbuds' mic open would hold them in call mode the whole time.
		#expect(
			choice([builtIn, sonyIn, teams], defaultInput: sonyIn.id, isLidClosed: true)
				== .headsetOnly(isChosen: false))
		#expect(
			choice([builtIn, sonyIn], defaultInput: sonyIn.id, isLidClosed: true, allowsHeadset: true)
				== .use(sonyIn.uid))
	}

	@Test func anotherRealMicIsUsedInsteadOfHeadphones() {
		#expect(choice([builtIn, sonyIn, usb], defaultInput: sonyIn.id, isLidClosed: true) == .use(usb.uid))
	}

	@Test func headphonesPickedInSettingsAreNotSwappedOut() {
		#expect(
			choice([builtIn, sonyIn, usb], preferred: sonyIn.uid, defaultInput: sonyIn.id, isLidClosed: false)
				== .headsetOnly(isChosen: true))
	}

	@Test func noMicAtAll() {
		#expect(choice([], defaultInput: nil, isLidClosed: false) == .none)
	}

	// MARK: When it listens

	private var ready: WakeConditions {
		WakeConditions(
			isEnabled: true, isReady: true, hasMicAccess: true, areModelsReady: true, mic: .use(builtIn.uid))
	}

	@Test func listensWhenEverythingIsReady() {
		#expect(ready.status == .listening)
		var off = ready
		off.isEnabled = false
		#expect(off.status == .off)
	}

	@Test func pausesForTheFirstReasonThatMatters() {
		var conditions = ready
		conditions.recordingApp = "zoom.us"
		#expect(conditions.status == .paused(.recording(app: "zoom.us")))
		conditions.isScreenLocked = true  // a locked Mac never acts on voice, whatever else is going on
		#expect(conditions.status == .paused(.screenLocked))
		conditions.isZenPaused = true
		#expect(conditions.status == .paused(.zenPaused))

		var headset = ready
		headset.mic = .headsetOnly(isChosen: false)
		#expect(headset.status == .paused(.headsetOnly(isChosen: false)))
		#expect(headset.status.line == "Paused: the only mic is your Bluetooth headphones")

		var loading = ready
		loading.areModelsReady = false
		#expect(loading.status == .paused(.preparing))
		var trouble = ready
		trouble.isMicFailing = true
		#expect(trouble.status == .paused(.micTrouble))
		trouble.isMicSilent = true  // the chosen mic sends nothing: it says so
		#expect(trouble.status == .paused(.micSilent))
		#expect(WakeStatus.paused(.micSilent).line == "Paused: your chosen mic sends no sound")
		var noAccess = ready
		noAccess.hasMicAccess = false
		#expect(noAccess.status == .paused(.noMicAccess))
		var unlicensed = ready
		unlicensed.isLicenseLocked = true
		unlicensed.isZenPaused = true  // the lock pauses Zen too; the license is the reason to give
		#expect(unlicensed.status.line == "Paused: PixelZen isn't activated")
	}

	// MARK: The lock

	@Test func anUnlockAnnouncedBeforeMacOSSaysSoIsNoticedLater() {
		var lock = ScreenLock()
		lock.announced(isLocked: true)
		lock.announced(isLocked: true)  // "unlocked", and macOS still says locked when asked: it stayed paused
		lock.asked(isLocked: true)
		lock.asked(isLocked: false)
		#expect(lock.isLocked)  // one answer isn't enough: it may be from just before a lock
		lock.asked(isLocked: false)
		#expect(!lock.isLocked)
		lock.asked(isLocked: false)
		#expect(!lock.isLocked)
	}

	@Test func aLockIsTakenAtOnceAndNeverEndsOnAStaleAnswer() {
		var lock = ScreenLock()
		lock.asked(isLocked: false)
		lock.asked(isLocked: false)
		lock.announced(isLocked: true)
		lock.asked(isLocked: false)  // asked just as it locks
		#expect(lock.isLocked)
		lock.asked(isLocked: true)
		lock.asked(isLocked: false)
		#expect(lock.isLocked)
		// Locked without a word.
		var missed = ScreenLock()
		missed.asked(isLocked: true)
		#expect(missed.isLocked)
		missed.announced(isLocked: false)
		#expect(!missed.isLocked)
	}

	// MARK: Other apps recording

	@Test func callsCountButMacOSsOwnListeningDoesnt() {
		let mine: pid_t = 100
		#expect(RecordingApps.counts(bundleID: "us.zoom.xos", pid: 200, ownPID: mine, ownBundleID: "com.pixelzen.app"))
		#expect(
			RecordingApps.counts(
				bundleID: "com.google.Chrome.helper", pid: 201, ownPID: mine, ownBundleID: "com.pixelzen.app"))
		#expect(
			RecordingApps.counts(
				bundleID: "com.apple.FaceTime", pid: 202, ownPID: mine, ownBundleID: "com.pixelzen.app"))
		#expect(
			!RecordingApps.counts(
				bundleID: "com.apple.corespeechd", pid: 203, ownPID: mine, ownBundleID: "com.pixelzen.app"))
		#expect(
			!RecordingApps.counts(bundleID: "com.pixelzen.app", pid: 204, ownPID: mine, ownBundleID: "com.pixelzen.app")
		)
		#expect(
			!RecordingApps.counts(bundleID: "us.zoom.xos", pid: mine, ownPID: mine, ownBundleID: "com.pixelzen.app"))
		#expect(!RecordingApps.counts(bundleID: "", pid: 205, ownPID: mine, ownBundleID: "com.pixelzen.app"))
		#expect(RecordingApps.displayName(pid: 999_999, bundleID: "com.apple.WebKit.GPU") == "Safari")
	}

	/// The call that finds them works on this macOS (it lists Core Audio's clients).
	@Test func findingOtherAppsRecordingDoesntFail() {
		_ = RecordingApps.current()
	}

	// MARK: Settings

	@Test func offUntilTurnedOn() throws {
		let config = try Config.decoded(data: Data("{}".utf8))
		#expect(!config.wake.isEnabled)
		#expect(!config.wake.hasOffered)
		#expect(config.wake.pausesForOtherApps)
		let on = try Config.decoded(data: Data(#"{"wake": {"isEnabled": true}}"#.utf8))
		#expect(on.wake.isEnabled)
		#expect(on.wake.pausesForOtherApps)  // the rest keep their defaults
		#expect(!on.wake.allowsHeadsetMic)
	}
}
