import AVFoundation
import CoreAudio
import Testing

@testable import PixelZen

@Suite struct AudioCaptureTests {
	typealias Device = MicrophoneCheck.Device
	private let builtIn = Device(
		id: 124, uid: "BuiltInMicrophoneDevice", name: "MacBook Air Microphone", isInput: true, isOutput: false,
		transport: kAudioDeviceTransportTypeBuiltIn)
	private let speakers = Device(
		id: 117, uid: "BuiltInSpeakerDevice", name: "MacBook Air Speakers", isInput: false, isOutput: true,
		transport: kAudioDeviceTransportTypeBuiltIn)
	private let teams = Device(
		id: 77, uid: "MSLoopbackDriverDevice_UID", name: "Microsoft Teams Audio", isInput: true, isOutput: true,
		transport: kAudioDeviceTransportTypeVirtual)
	private let sonyOut = Device(
		id: 129, uid: "80-99-E7-C5-1E-4B:output", name: "WH-1000XM5", isInput: false, isOutput: true,
		transport: kAudioDeviceTransportTypeBluetooth)
	private let sonyIn = Device(
		id: 135, uid: "80-99-E7-C5-1E-4B:input", name: "WH-1000XM5", isInput: true, isOutput: false,
		transport: kAudioDeviceTransportTypeBluetooth)

	// MARK: The format asked of the mic

	@Test(arguments: [8_000.0, 16_000, 22_050, 44_100, 48_000, 88_200, 96_000, 192_000, 384_000])
	func theClientRateIsAlwaysTheMicsOwn(rate: Double) {
		// 1.0.8 asked a 48 kHz mic for the speakers' 96 kHz and got nothing: the input side can't resample.
		let client = CapturePlan.clientFormat(for: CaptureFormat(sampleRate: rate, channels: 2))
		#expect(client.mSampleRate == rate)
		#expect(client.mChannelsPerFrame == 1)
		#expect(client.mFormatID == kAudioFormatLinearPCM)
		#expect(client.mBitsPerChannel == 32)
		#expect(client.mFormatFlags & kAudioFormatFlagIsFloat != 0)
		#expect(client.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0)
		#expect(client.mBytesPerFrame == 4)
	}

	// MARK: Which mic

	@Test func theChosenMicIsUsedWhileItsConnected() {
		let devices = [builtIn, speakers, sonyOut, sonyIn]
		#expect(
			CapturePlan.target(
				choice: sonyIn.uid, devices: devices, defaultInput: builtIn.id, isLidClosed: false) == sonyIn.id)
		#expect(
			CapturePlan.target(
				choice: "BuiltInMicrophoneDevice", devices: devices, defaultInput: sonyIn.id, isLidClosed: false)
				== builtIn.id)
		#expect(
			CapturePlan.target(
				choice: MicrophoneChoice.builtIn, devices: devices, defaultInput: sonyIn.id, isLidClosed: false)
				== builtIn.id)
	}

	@Test func aChosenMicThatsGoneFallsBackToTheDefault() {
		let devices = [builtIn, speakers]
		#expect(
			CapturePlan.target(choice: sonyIn.uid, devices: devices, defaultInput: builtIn.id, isLidClosed: false)
				== builtIn.id)
	}

	@Test func anOutputIsNeverOpenedAsAMic() {
		// The headphones' sound side has the same address as their mic but no input.
		let devices = [builtIn, sonyOut]
		#expect(
			CapturePlan.target(choice: sonyOut.uid, devices: devices, defaultInput: builtIn.id, isLidClosed: false)
				== builtIn.id)
	}

	@Test func withTheLidClosedTheDefaultBuiltInMicGivesWayToARealOne() {
		let devices = [builtIn, teams, sonyOut, sonyIn]
		#expect(
			CapturePlan.target(choice: nil, devices: devices, defaultInput: builtIn.id, isLidClosed: true) == sonyIn.id)
		#expect(
			CapturePlan.target(choice: nil, devices: devices, defaultInput: builtIn.id, isLidClosed: false)
				== builtIn.id)
	}

	@Test func aChosenBuiltInMicIsSkippedWhileTheLidIsClosed() {
		// The MacBook mic chosen in Settings hears nothing with the lid shut: the connected headphones are opened.
		let devices = [builtIn, teams, sonyOut, sonyIn]
		#expect(
			CapturePlan.target(
				choice: MicrophoneChoice.builtIn, devices: devices, defaultInput: sonyIn.id, isLidClosed: true)
				== sonyIn.id)
		#expect(
			CapturePlan.target(
				choice: "BuiltInMicrophoneDevice", devices: devices, defaultInput: builtIn.id, isLidClosed: true)
				== sonyIn.id)
		// The default is a loopback: still the headphones, never Teams.
		#expect(
			CapturePlan.target(
				choice: MicrophoneChoice.builtIn, devices: devices, defaultInput: teams.id, isLidClosed: true)
				== sonyIn.id)
	}

	@Test func withNoDefaultARealMicComesBeforeALoopback() {
		#expect(
			CapturePlan.target(choice: nil, devices: [teams, builtIn], defaultInput: nil, isLidClosed: false)
				== builtIn.id)
		#expect(CapturePlan.target(choice: nil, devices: [speakers], defaultInput: nil, isLidClosed: false) == nil)
	}

	// MARK: A mic that sends only silence (FOUNDATION-PLAN §9)

	private let yeti = Device(
		id: 141, uid: "AppleUSBAudioEngine:Blue:Yeti:1", name: "Yeti Stereo Microphone", isInput: true, isOutput: true,
		transport: kAudioDeviceTransportTypeUSB)

	@Test func aDeadMicIsLeftOutAsIfUnplugged() {
		let devices = [builtIn, speakers, teams, yeti]
		// Teams became the default input and sends nothing: the real mics come first.
		#expect(
			CapturePlan.target(
				choice: nil, devices: devices, defaultInput: teams.id, isLidClosed: false, avoiding: [teams.uid])
				== builtIn.id)
		// The Yeti chosen in Settings, muted: the default instead.
		#expect(
			CapturePlan.target(
				choice: yeti.uid, devices: devices, defaultInput: builtIn.id, isLidClosed: false, avoiding: [yeti.uid])
				== builtIn.id)
		#expect(
			CapturePlan.target(
				choice: nil, devices: [builtIn], defaultInput: builtIn.id, isLidClosed: false,
				avoiding: [builtIn.uid]) == nil)
	}

	@Test func aDeadMicGivesWayToTheNextThatCouldHear() {
		let devices = [builtIn, speakers, teams, yeti]
		#expect(
			CapturePlan.fallback(
				from: teams.uid, choice: nil, devices: devices, defaultInput: teams.id, isLidClosed: false)
				== builtIn.id)
		#expect(
			CapturePlan.fallback(
				from: yeti.uid, choice: yeti.uid, devices: devices, defaultInput: yeti.id, isLidClosed: false)
				== builtIn.id)
		// Two found dead: the third.
		#expect(
			CapturePlan.fallback(
				from: builtIn.uid, choice: nil, devices: devices, defaultInput: teams.id, isLidClosed: false,
				avoiding: [teams.uid]) == yeti.id)
		// Nothing else: the card says what's wrong.
		#expect(
			CapturePlan.fallback(
				from: builtIn.uid, choice: nil, devices: [builtIn, speakers], defaultInput: builtIn.id,
				isLidClosed: false) == nil)
	}

	@Test func aLoopbackIsNeverTheMicYouAreMovedTo() {
		// Nothing you say reaches Teams Audio: the card, not another 2.5 s of silence.
		#expect(
			CapturePlan.fallback(
				from: builtIn.uid, choice: nil, devices: [builtIn, speakers, teams], defaultInput: builtIn.id,
				isLidClosed: false) == nil)
		// The default is a loopback and the Yeti you chose is muted: the Mac's own mic, not the loopback.
		#expect(
			CapturePlan.fallback(
				from: yeti.uid, choice: yeti.uid, devices: [builtIn, teams, yeti], defaultInput: teams.id,
				isLidClosed: false) == builtIn.id)
	}

	@Test func aClosedMacBooksOwnMicIsNoFallback() {
		// It's switched off: moving to it would be another 2.5 s of silence before the card.
		#expect(
			CapturePlan.fallback(
				from: yeti.uid, choice: nil, devices: [builtIn, yeti], defaultInput: yeti.id, isLidClosed: true) == nil)
		#expect(
			CapturePlan.fallback(
				from: yeti.uid, choice: nil, devices: [builtIn, yeti, sonyOut, sonyIn], defaultInput: yeti.id,
				isLidClosed: true) == sonyIn.id)
	}

	@Test func deadMicsAreForgottenAfterHalfAnHourOrWhenYouPickOne() {
		let start = Date(timeIntervalSince1970: 1_000_000)
		var dead = DeadMics()
		dead.mark(uid: teams.uid, at: start)
		dead.mark(uid: yeti.uid, at: start.addingTimeInterval(600))
		#expect(dead.uids(at: start.addingTimeInterval(60)) == [teams.uid, yeti.uid])
		#expect(dead.uids(at: start.addingTimeInterval(DeadMics.forgetAfter + 1)) == [yeti.uid])
		dead.forget()
		#expect(dead.uids(at: start.addingTimeInterval(61)).isEmpty)
	}

	@Test func heyZenLeavesADeadMicOutToo() {
		let devices = [builtIn, speakers, teams, yeti]
		#expect(
			WakeMic.choice(
				preferred: nil, devices: devices, defaultInput: teams.id, isLidClosed: false, allowsHeadset: false,
				avoiding: [teams.uid]) == .use(builtIn.uid))
		#expect(
			WakeMic.choice(
				preferred: nil, devices: devices, defaultInput: teams.id, isLidClosed: false, allowsHeadset: false,
				avoiding: [teams.uid, builtIn.uid]) == .use(yeti.uid))
	}

	// MARK: Following changes
	// MARK: Following changes

	private let fortyEight = CaptureFormat(sampleRate: 48_000, channels: 1)

	@Test func changesToOtherDevicesLeaveTheMicAlone() {
		#expect(
			CapturePlan.response(open: 124, openFormat: fortyEight, target: 124, targetFormat: fortyEight) == .keep)
	}

	@Test func aNewRateOnTheSameMicReformatsIt() {
		// Headphones switching into headset mode as their mic opens.
		let headset = CaptureFormat(sampleRate: 16_000, channels: 1)
		#expect(
			CapturePlan.response(open: 135, openFormat: fortyEight, target: 135, targetFormat: headset) == .reformat)
		#expect(
			CapturePlan.response(
				open: 124, openFormat: fortyEight, target: 124,
				targetFormat: CaptureFormat(sampleRate: 48_000, channels: 2)) == .reformat)
	}

	@Test func aMicMidSwitchIsWaitedFor() {
		let switching = CaptureFormat(sampleRate: 16_000, channels: 0)
		#expect(CapturePlan.response(open: 135, openFormat: fortyEight, target: 135, targetFormat: switching) == .wait)
		#expect(CapturePlan.response(open: 135, openFormat: fortyEight, target: 135, targetFormat: nil) == .wait)
	}

	@Test func anotherMicOrNoneIsFollowed() {
		#expect(
			CapturePlan.response(open: 124, openFormat: fortyEight, target: 135, targetFormat: fortyEight)
				== .reopen(135))
		#expect(CapturePlan.response(open: 124, openFormat: fortyEight, target: nil, targetFormat: nil) == .lost)
		// The open mic died but is still listed for a moment: open it again rather than trust the dead unit.
		#expect(
			CapturePlan.response(
				open: kAudioObjectUnknown, openFormat: fortyEight, target: 124, targetFormat: fortyEight)
				== .reopen(124))
	}

	@Test func aFewSwitchesAreFineButEndlessFlappingIsNot() {
		var limiter = FlapLimiter(limit: 8, window: 10)
		let start = Date()
		let settling = (0..<8).map { limiter.record(at: start + Double($0) * 0.5) }
		#expect(settling.allSatisfy { $0 })
		let ninth = limiter.record(at: start + 4.5)
		#expect(!ninth)
		// Spread out, the same number of changes never trips it.
		var spread = FlapLimiter(limit: 8, window: 10)
		let spaced = (0..<30).map { spread.record(at: start + Double($0) * 2) }
		#expect(spaced.allSatisfy { $0 })
	}

	// MARK: What the mic sends

	private func meter(_ samples: [Float]) -> SignalMeter {
		var meter = SignalMeter()
		samples.withUnsafeBufferPointer { meter.add($0) }
		return meter
	}

	@Test func nothingArrivedIsNotSilence() {
		#expect(SignalMeter().signal == .none)
		#expect(meter([]).signal == .none)
	}

	@Test func exactZerosAreDigitalSilence() {
		#expect(meter([Float](repeating: 0, count: 4800)).signal == .digitalSilence)
		#expect(meter([Float](repeating: 1e-8, count: 4800)).signal == .digitalSilence)
	}

	@Test func aQuietRoomIsAWorkingMic() {
		// Room noise around -80 dBFS: far below what the old check (-75 dBFS RMS) let through as "a working mic".
		let noise = (0..<4800).map { i in Float(i % 2 == 0 ? 1e-4 : -1e-4) }
		let quiet = meter(noise)
		#expect(quiet.signal == .live)
		#expect(quiet.level < 0.01)
	}

	@Test func theLevelRisesAtOnceAndEasesDown() {
		var meter = SignalMeter()
		let loud = (0..<480).map { i in Float(sin(Double(i) * 0.3) * 0.2) }
		loud.withUnsafeBufferPointer { meter.add($0) }
		let peak = meter.level
		#expect(peak > 0.9)
		[Float](repeating: 0, count: 480).withUnsafeBufferPointer { meter.add($0) }
		#expect(meter.level < peak && meter.level > peak * 0.5)
		meter.reset()
		#expect(meter.level == 0 && meter.signal == .none)
	}

	// MARK: From the audio thread to the queue

	@Test func theRingHandsOnEverySampleInOrderAcrossTheWrap() {
		let ring = SampleRing(capacity: 1000)
		var out: [Float] = []
		var next: Float = 0
		var expected: Float = 0
		for _ in 0..<50 {  // 50 × 300 samples through a 1000-sample ring
			let block = (0..<300).map { _ -> Float in
				next += 1
				return next
			}
			let written = block.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: $0.count) }
			#expect(written)
			ring.read(into: &out)
			#expect(out.count == 300)
			for sample in out {
				expected += 1
				#expect(sample == expected)
			}
		}
	}

	@Test func aFullRingDropsTheNewBlockAndCountsIt() {
		let ring = SampleRing(capacity: 1000)
		let block = [Float](repeating: 0.5, count: 400)
		let writes = (0..<3).map { _ in block.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: $0.count) } }
		#expect(writes == [true, true, false])
		ring.noteRenderError()
		var out: [Float] = []
		let counts = ring.read(into: &out)
		#expect(out.count == 800)
		#expect(counts.dropped == 1)
		#expect(counts.renderErrors == 1)
		let again = ring.read(into: &out)
		#expect(again.dropped == 0 && again.renderErrors == 0)
		#expect(out.isEmpty)
	}

	// MARK: To 16 kHz

	// USB interfaces and older mics: 8 to 384 kHz, the 44.1 kHz family too (FOUNDATION-PLAN §9).
	@Test(arguments: [
		8_000.0, 11_025, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000, 352_800,
		384_000,
	])
	func everyMicRateBecomesSixteenKilohertz(rate: Double) throws {
		let resampler = try #require(PCMResampler(sampleRate: rate))
		// One second of a 440 Hz tone at half scale, in 40 ms blocks as the capture queue hands them on.
		let block = Int(rate * 0.04)
		var pcm = Data()
		var frame = 0
		for _ in 0..<25 {
			let samples = (0..<block).map { i in Float(0.5 * sin(2 * Double.pi * 440 * Double(frame + i) / rate)) }
			frame += block
			pcm.append(resampler.convert(samples))
		}
		let out = pcm.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
		// A second in, a second out. The converter holds back some filter history: a few frames, and at 176.4 and
		// 192 kHz up to about 20 ms at a time (it comes out with the next blocks; it doesn't build up).
		#expect(abs(out.count - 16_000) < 400)
		let peak = out.map { abs(Int($0)) }.max() ?? 0
		#expect(peak > 14_000 && peak < 18_000)  // half of 32767, give or take the filter
	}

	@Test func anEmptyBlockConvertsToNothing() throws {
		let resampler = try #require(PCMResampler(sampleRate: 48_000))
		#expect(resampler.convert([]).isEmpty)
		#expect(PCMResampler(sampleRate: 0) == nil)
	}

	// MARK: Ducking

	@Test func onlyTheOutputsOwnMicMeansHeadsetMode() {
		let devices = [builtIn, speakers, sonyOut, sonyIn]
		#expect(AudioDucker.isSameHeadset(input: sonyIn.id, output: sonyOut.id, devices: devices))
		#expect(!AudioDucker.isSameHeadset(input: builtIn.id, output: sonyOut.id, devices: devices))
		#expect(!AudioDucker.isSameHeadset(input: builtIn.id, output: speakers.id, devices: devices))
	}
}
