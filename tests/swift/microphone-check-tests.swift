import CoreAudio
import Foundation
import Testing

@testable import PixelZen

@Suite struct MicrophoneCheckTests {
	typealias Device = MicrophoneCheck.Device
	private let builtIn = Device(
		id: 94, uid: "BuiltInMicrophoneDevice", name: "MacBook Air Microphone", isInput: true, isOutput: false,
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
	private let speaker = Device(
		id: 140, uid: "20-18-5B-BC-CB-07:output", name: "JBL Flip 6", isInput: false, isOutput: true,
		transport: kAudioDeviceTransportTypeBluetooth)

	@Test func withTheLidOpenHeadphonesStayInFullQualityAndTheMacsMicListens() {
		#expect(
			MicrophoneCheck.betterDefault(
				devices: [builtIn, sonyOut, sonyIn], defaultInput: sonyIn.id, isLidClosed: false)
				== builtIn.id)
		#expect(
			MicrophoneCheck.listeningMic(
				devices: [builtIn, sonyOut, sonyIn], defaultInput: sonyIn.id, chosen: nil, isLidClosed: false)
				== builtIn.id)
		// A mic chosen in Settings is still the one used.
		#expect(
			MicrophoneCheck.listeningMic(
				devices: [builtIn, sonyOut, sonyIn], defaultInput: builtIn.id, chosen: sonyIn.id, isLidClosed: false)
				== sonyIn.id)
	}

	@Test func headphonesPlayingSoundWithoutTheirMicAreFound() {
		// What this Mac had: the lid closed, the Sony headphones on sound only, a Teams loopback.
		let trouble = MicrophoneCheck.trouble(
			devices: [builtIn, teams, sonyOut], defaultInput: builtIn.id, chosen: nil, isLidClosed: true,
			hasMic: { _ in true })
		#expect(trouble == .headsetSoundOnly(.init(name: "WH-1000XM5", address: "80-99-E7-C5-1E-4B")))
	}

	@Test func aSpeakerWithoutAMicIsntBlamed() {
		let trouble = MicrophoneCheck.trouble(
			devices: [builtIn, speaker], defaultInput: builtIn.id, chosen: nil, isLidClosed: true,
			hasMic: { $0 != "20-18-5B-BC-CB-07" })
		#expect(trouble == .lidClosed)
	}

	@Test func withTheLidClosedTheHeadphonesMicIsUsedInstead() {
		let devices = [builtIn, teams, sonyOut, sonyIn]
		// Never the Teams loopback: it's an input, but not a microphone.
		#expect(
			MicrophoneCheck.betterDefault(devices: devices, defaultInput: builtIn.id, isLidClosed: true) == sonyIn.id)
		#expect(
			MicrophoneCheck.trouble(
				devices: devices, defaultInput: builtIn.id, chosen: nil, isLidClosed: true, hasMic: { _ in true })
				== nil)
		#expect(
			MicrophoneCheck.betterDefault(devices: [builtIn, teams], defaultInput: builtIn.id, isLidClosed: true) == nil
		)
	}

	@Test func withTheLidOpenTheBuiltInMicIsFine() {
		#expect(
			MicrophoneCheck.betterDefault(devices: [builtIn, sonyIn], defaultInput: builtIn.id, isLidClosed: false)
				== nil)
		#expect(
			MicrophoneCheck.trouble(
				devices: [builtIn, sonyOut], defaultInput: builtIn.id, chosen: nil, isLidClosed: false,
				hasMic: { _ in true }) == nil)
	}

	@Test func aChosenBuiltInMicGivesWayToConnectedHeadphonesWhileTheLidIsClosed() {
		// What this Mac had: the MacBook mic chosen in Settings, the lid closed, the Sony headphones connected with
		// their mic up. Zen asked for a pair of OnePlus Buds instead of listening through the Sonys.
		let oneplus = MicrophoneCheck.SoundOnlyHeadset(name: "OnePlus Buds 3", address: "40-72-18-24-06-59")
		let devices = [builtIn, teams, sonyOut, sonyIn]
		for defaultInput in [sonyIn.id, builtIn.id] {
			#expect(
				MicrophoneCheck.trouble(
					devices: devices, defaultInput: defaultInput, chosen: builtIn.id, isLidClosed: true,
					hasMic: { _ in true }, pairedHeadsets: { [oneplus] }) == nil)
			#expect(
				MicrophoneCheck.listeningMic(
					devices: devices, defaultInput: defaultInput, chosen: builtIn.id, isLidClosed: true) == sonyIn.id)
		}
		// Lid open: the chosen built-in mic is used, headphones or not.
		#expect(
			MicrophoneCheck.listeningMic(
				devices: devices, defaultInput: sonyIn.id, chosen: builtIn.id, isLidClosed: false)
				== builtIn.id)
		// Lid closed and nothing else that hears: still offer the headphones that would.
		#expect(
			MicrophoneCheck.trouble(
				devices: [builtIn, teams], defaultInput: builtIn.id, chosen: builtIn.id, isLidClosed: true,
				hasMic: { _ in true }, pairedHeadsets: { [oneplus] }) == .headsetDisconnected(oneplus))
	}

	@Test func aChosenMicOtherThanTheBuiltInOneIsAlwaysUsed() {
		let usb = Device(
			id: 150, uid: "AppleUSBAudioEngine:Blue:Yeti", name: "Yeti", isInput: true, isOutput: false,
			transport: kAudioDeviceTransportTypeUSB)
		#expect(
			MicrophoneCheck.listeningMic(
				devices: [builtIn, sonyIn, usb], defaultInput: sonyIn.id, chosen: usb.id, isLidClosed: true) == usb.id)
		// A chosen loopback (Krisp, a mixer) is the user's call.
		#expect(
			MicrophoneCheck.listeningMic(
				devices: [builtIn, sonyIn, teams], defaultInput: sonyIn.id, chosen: teams.id, isLidClosed: true)
				== teams.id)
	}

	@Test func pairedHeadphonesThatArentConnectedAreOffered() {
		let airPods = MicrophoneCheck.SoundOnlyHeadset(name: "AirPods", address: "AA-BB-CC-DD-EE-FF")
		let trouble = MicrophoneCheck.trouble(
			devices: [builtIn, teams], defaultInput: builtIn.id, chosen: nil, isLidClosed: true, hasMic: { _ in true },
			pairedHeadsets: { [airPods] })
		#expect(trouble == .headsetDisconnected(airPods))
		// With the lid open the built-in mic hears fine: nothing to offer.
		#expect(
			MicrophoneCheck.trouble(
				devices: [builtIn], defaultInput: builtIn.id, chosen: nil, isLidClosed: false, hasMic: { _ in true },
				pairedHeadsets: { [airPods] }) == nil)
	}

	// MARK: Talking over Zen

	@Test func headphonesWhoseMicIsUpAreKnownWithoutAskingBluetooth() {
		var asked: [String] = []
		func hasMic(_ address: String) -> Bool? {
			asked.append(address)
			return false
		}
		#expect(
			BargeInMic.output(to: sonyOut, devices: [builtIn, sonyOut, sonyIn], hasMic: hasMic) == .bluetoothHeadset)
		let display = Device(
			id: 150, uid: "AppleUSBAudio", name: "Studio Display", isInput: false, isOutput: true,
			transport: kAudioDeviceTransportTypeDisplayPort)
		#expect(BargeInMic.output(to: display, devices: [builtIn, display, sonyIn], hasMic: hasMic) == .other)
		#expect(asked.isEmpty)
		// Playing sound only: Bluetooth knows whether they have one.
		#expect(BargeInMic.output(to: speaker, devices: [builtIn, sonyIn, speaker], hasMic: hasMic) == .other)
		#expect(asked == ["20-18-5B-BC-CB-07"])
		#expect(BargeInMic.output(to: sonyOut, devices: [builtIn, sonyOut]) { _ in true } == .bluetoothHeadset)
		// Not known yet: a Bluetooth speaker would be heard by the Mac's mic, so not this time.
		#expect(BargeInMic.output(to: sonyOut, devices: [builtIn, sonyOut]) { _ in nil } == .other)
	}
}

/// Zen starts to speak on the main thread: it never waits there for Bluetooth, which can ask you first.
@Suite struct HeadsetMicsTests {
	/// Stands in for Bluetooth: answers once it's let.
	private final class SlowBluetooth: @unchecked Sendable {
		private let gate = DispatchSemaphore(value: 0)
		private let lock = NSLock()
		private var mics: Set<String>
		private var questions: [String] = []

		init(mics: Set<String> = []) {
			self.mics = mics
		}

		var asked: [String] { lock.withLock { questions } }

		func add(mic address: String) { lock.withLock { _ = mics.insert(address) } }

		func answer() { gate.signal() }

		func hasMic(address: String) -> Bool {
			lock.withLock { questions.append(address) }
			_ = gate.wait(timeout: .now() + 3)
			return lock.withLock { mics.contains(address) }
		}
	}

	private func until(_ isDone: () -> Bool) async throws {
		for _ in 0..<400 where !isDone() { try await Task.sleep(for: .milliseconds(5)) }
		#expect(isDone())
	}

	@Test func nobodyWaitsForBluetooth() async throws {
		let bluetooth = SlowBluetooth(mics: ["sony"])
		let mics = HeadsetMics(ask: bluetooth.hasMic(address:))
		let start = ContinuousClock.now
		#expect(mics.hasMic(address: "sony") == nil)
		#expect(mics.hasMic(address: "sony") == nil)
		#expect(ContinuousClock.now - start < .seconds(1))
		bluetooth.answer()
		try await until { mics.hasMic(address: "sony") == true }
		#expect(bluetooth.asked == ["sony"])  // once, however often it was wanted meanwhile
		// A mic doesn't go away. Were it asked about again, that would come before the next question.
		#expect(mics.hasMic(address: "sony", now: .now + 3600) == true)
		bluetooth.answer()
		#expect(mics.hasMic(address: "jbl") == nil)
		try await until { mics.hasMic(address: "jbl") == false }
		#expect(bluetooth.asked == ["sony", "jbl"])
	}

	@Test func noMicIsAskedAgainAfterAWhile() async throws {
		let bluetooth = SlowBluetooth()
		let mics = HeadsetMics(ask: bluetooth.hasMic(address:))
		let start = Date()
		bluetooth.answer()
		try await until { mics.hasMic(address: "sony", now: start) == false }
		#expect(mics.hasMic(address: "sony", now: start + HeadsetMics.staleSeconds - 1) == false)
		#expect(bluetooth.asked == ["sony"])
		// Bluetooth was allowed meanwhile. What was known stands until the new answer is there.
		bluetooth.add(mic: "sony")
		let later = start + HeadsetMics.staleSeconds + 1
		#expect(mics.hasMic(address: "sony", now: later) == false)
		bluetooth.answer()
		try await until { mics.hasMic(address: "sony", now: later) == true }
		#expect(bluetooth.asked == ["sony", "sony"])
	}

	@Test func eachDeviceIsItsOwn() async throws {
		let bluetooth = SlowBluetooth(mics: ["sony"])
		let mics = HeadsetMics(ask: bluetooth.hasMic(address:))
		#expect(mics.hasMic(address: "jbl") == nil)
		#expect(mics.hasMic(address: "sony") == nil)
		bluetooth.answer()
		bluetooth.answer()
		try await until { mics.hasMic(address: "sony") == true }
		#expect(mics.hasMic(address: "jbl") == false)
	}
}
