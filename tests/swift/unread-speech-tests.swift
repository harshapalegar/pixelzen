import Foundation
import Testing

@testable import PixelZen

@Suite struct UnreadSpeechTests {
	private final class Said {}
	private typealias Unread = UnreadSpeech<Said>
	private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
	private func later(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

	@Test func whatWasReadIsActedOnOnce() {
		var unread = Unread()
		let said = Said()
		unread.add(said)
		#expect(!unread.isEmpty)
		#expect(unread.contains(said))
		let early = unread.next(at: start)
		#expect(early == nil)  // still being read
		unread.read(said, as: "open Safari", at: start)
		let next = unread.next(at: start)
		#expect(next?.utterance === said)
		#expect(next?.text == "open Safari")
		#expect(unread.isEmpty)
		let again = unread.next(at: start)
		#expect(again == nil)
	}

	/// Two dictations in quick succession: a long one, then a short one that's read first.
	@Test func inTheOrderItWasSaid() {
		var unread = Unread()
		let (long, short) = (Said(), Said())
		unread.add(long)
		unread.add(short)
		unread.read(short, as: "thanks", at: start)
		let early = unread.next(at: later(0.1))
		#expect(early == nil)
		#expect(unread.isHeldUp)
		unread.read(long, as: "Dear all", at: later(0.5))
		let first = unread.next(at: later(0.5))
		let second = unread.next(at: later(0.5))
		#expect(first?.text == "Dear all")
		#expect(second?.text == "thanks")
		#expect(unread.isEmpty)
		#expect(!unread.isHeldUp)
	}

	/// A speech model that's stuck doesn't keep what's said after it.
	@Test func whatTakesLongHoldsUpTheNextOnlyAWhile() {
		var unread = Unread()
		let (stuck, next) = (Said(), Said())
		unread.add(stuck)
		unread.add(next)
		unread.read(next, as: "what time is it", at: start)
		let early = unread.next(at: later(Unread.patience - 0.1))
		#expect(early == nil)
		let passed = unread.next(at: later(Unread.patience))
		#expect(passed?.utterance === next)
		#expect(!unread.isHeldUp)
		// And is acted on itself, when it has been read after all.
		#expect(unread.contains(stuck))
		unread.read(stuck, as: "open Notes", at: later(9))
		let late = unread.next(at: later(9))
		#expect(late?.utterance === stuck)
	}

	@Test func whatWasTakenBackStaysTakenBack() {
		var unread = Unread()
		let (request, dictation) = (Said(), Said())
		unread.add(request)
		unread.add(dictation)
		let taken = unread.remove { $0 === request }
		#expect(taken.count == 1)
		#expect(taken.first === request)
		unread.read(request, as: "delete it", at: start)  // it was being read when Esc was pressed
		#expect(!unread.contains(request))
		let gone = unread.next(at: start)
		#expect(gone == nil)
		// The rest goes on, with nothing before it now.
		unread.read(dictation, as: "Hello", at: start)
		let rest = unread.next(at: start)
		#expect(rest?.utterance === dictation)
		unread.add(request)
		unread.add(dictation)
		let all = unread.remove()
		#expect(all.count == 2)
		#expect(unread.isEmpty)
	}

	@Test func addedTwiceIsThereOnce() {
		var unread = Unread()
		let said = Said()
		unread.add(said)
		unread.read(said, as: "yes", at: start)
		unread.add(said)  // it was being read while you began the next: its words are kept
		#expect(unread.utterances.count == 1)
		let once = unread.next(at: start)
		let twice = unread.next(at: start)
		#expect(once?.text == "yes")
		#expect(twice == nil)
	}
}

@Suite struct LastWordTests {
	/// The mic's last moment is waited for only when there may be a word in it.
	@Test func theMicStaysOpenForTheWordYouLetGoOn() {
		#expect(LastWord.tailSeconds(isTalking: true, isBluetooth: false, isOnMic: true) == LastWord.seconds)
		#expect(LastWord.tailSeconds(isTalking: true, isBluetooth: true, isOnMic: true) == LastWord.bluetoothSeconds)
		// After a pause, what you said goes out at once.
		#expect(LastWord.tailSeconds(isTalking: false, isBluetooth: false, isOnMic: true) == 0)
		#expect(LastWord.tailSeconds(isTalking: false, isBluetooth: true, isOnMic: true) == 0)
		// Nothing more comes from a file, or a mic that isn't open.
		#expect(LastWord.tailSeconds(isTalking: true, isBluetooth: true, isOnMic: false) == 0)
		// Longer than the mic takes to hand its sound on (40 ms), and over Bluetooth than a headset's delay.
		#expect(LastWord.seconds >= 0.08)
		#expect(LastWord.bluetoothSeconds >= 0.2)
		#expect(LastWord.bluetoothSeconds <= 0.3)
	}
}
