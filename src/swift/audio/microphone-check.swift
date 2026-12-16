import CoreAudio
import Foundation
import IOBluetooth
import IOKit

/// Works out, before listening, whether there's a microphone that can actually hear you, and if not, why.
///
/// Two setups used to leave Zen listening to 2.5 s of silence and then blaming the wrong mic:
/// - **Lid closed** (a MacBook on external displays): the built-in mic is switched off by the hardware, yet it stays
///   the system's default input.
/// - **Bluetooth headphones connected for sound only**: macOS publishes a headset's mic as a separate device
///   (`<address>:input`) only once the headset's hands-free profile connects, and sometimes it doesn't (it was
///   connected to a phone first, or came back from sleep with music only). The headphones play sound but have no
///   mic as far as any app can tell. Reconnecting them brings the mic up.
enum MicrophoneCheck {
	struct Device: Equatable {
		let id: AudioDeviceID
		let uid: String
		let name: String
		let isInput: Bool
		let isOutput: Bool
		let transport: UInt32

		var isBuiltIn: Bool { transport == kAudioDeviceTransportTypeBuiltIn }
		var isBluetooth: Bool {
			transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
		}
		/// Loopbacks and drivers (Teams Audio, BlackHole, Zoom): an input, but not a microphone.
		var isVirtual: Bool {
			transport == kAudioDeviceTransportTypeVirtual || transport == kAudioDeviceTransportTypeAggregate
				|| transport == kAudioDeviceTransportTypeAutoAggregate
		}
		/// "80-99-E7-C5-1E-4B" from "80-99-E7-C5-1E-4B:output".
		var bluetoothAddress: String? {
			guard isBluetooth, let colon = uid.lastIndex(of: ":") else { return nil }
			return String(uid[..<colon])
		}
	}

	/// Headphones that are playing sound with no mic published (see above), by name and Bluetooth address.
	struct SoundOnlyHeadset: Equatable {
		let name: String
		let address: String
	}

	enum Trouble: Equatable {
		/// No mic to listen with, but these headphones would have one after a reconnect.
		case headsetSoundOnly(SoundOnlyHeadset)
		/// No mic to listen with; these paired headphones (with a mic) aren't connected. Connecting them fixes it.
		case headsetDisconnected(SoundOnlyHeadset)
		/// The lid is closed, so the built-in mic is off, and there's no other microphone.
		case lidClosed
	}

	// MARK: Deciding (pure, tested)

	/// The mic Zen listens with: the one chosen in Settings, else the system's default (see `betterDefault`). The
	/// built-in mic of a closed MacBook is switched off, so it gives way to a real mic elsewhere even when it was the
	/// one chosen: Zen asked for headphones that weren't connected while the Sonys it could have used were.
	/// Nil: no input at all.
	static func listeningMic(devices: [Device], defaultInput: AudioDeviceID?, chosen: AudioDeviceID?, isLidClosed: Bool)
		-> AudioDeviceID?
	{
		if let chosen, let device = devices.first(where: { $0.id == chosen }), device.isInput {
			guard device.isBuiltIn, isLidClosed else { return chosen }
			return realMic(devices: devices, defaultInput: defaultInput) ?? chosen
		}
		return betterDefault(devices: devices, defaultInput: defaultInput, isLidClosed: isLidClosed) ?? defaultInput
	}

	/// The input to use when none was chosen in Settings: the system's default, with two exceptions. With the lid
	/// closed the built-in mic is off, so a real mic elsewhere (headphones, USB, a display's), never a loopback. With
	/// the lid open and Bluetooth headphones as the default, the Mac's own mic: their mic would switch them into call
	/// mode, a second or two and a drop to phone quality every turn. Nil: no change.
	static func betterDefault(devices: [Device], defaultInput: AudioDeviceID?, isLidClosed: Bool) -> AudioDeviceID? {
		guard let defaultInput, let current = devices.first(where: { $0.id == defaultInput }) else { return nil }
		if !isLidClosed, current.isBluetooth, let builtIn = devices.first(where: { $0.isInput && $0.isBuiltIn }) {
			return builtIn.id
		}
		guard isLidClosed, current.isBuiltIn else { return nil }
		return realMic(devices: devices, defaultInput: nil)
	}

	/// A mic that hears with the lid closed: the system's default input if it is one, else the first headphones',
	/// USB or display mic. Never the built-in mic, never a loopback.
	static func realMic(devices: [Device], defaultInput: AudioDeviceID?) -> AudioDeviceID? {
		let real = devices.filter { $0.isInput && !$0.isBuiltIn && !$0.isVirtual }
		return (real.first { $0.id == defaultInput } ?? real.first)?.id
	}

	/// Headphones playing sound whose mic isn't published.
	static func soundOnlyHeadsets(devices: [Device]) -> [SoundOnlyHeadset] {
		let inputs = Set(devices.filter(\.isInput).compactMap(\.bluetoothAddress))
		return devices.filter { $0.isOutput && $0.isBluetooth }
			.compactMap { device in
				guard let address = device.bluetoothAddress, !inputs.contains(address) else { return nil }
				return SoundOnlyHeadset(name: device.name, address: address)
			}
	}

	/// Why nothing can hear you, or nil when some mic can. `hasMic` says whether a Bluetooth device has a microphone
	/// at all (a speaker doesn't); it's only asked about headphones that are playing sound without one.
	static func trouble(
		devices: [Device], defaultInput: AudioDeviceID?, chosen: AudioDeviceID?, isLidClosed: Bool,
		hasMic: (String) -> Bool, pairedHeadsets: () -> [SoundOnlyHeadset] = { [] }
	) -> Trouble? {
		let listening = listeningMic(
			devices: devices, defaultInput: defaultInput, chosen: chosen, isLidClosed: isLidClosed)
		let device = devices.first { $0.id == listening }
		let canHear: Bool
		if let device, device.isInput {
			canHear = !(device.isBuiltIn && isLidClosed) && !device.isVirtual
		} else {
			canHear = false
		}
		guard !canHear else { return nil }
		if let headset = soundOnlyHeadsets(devices: devices).first(where: { hasMic($0.address) }) {
			return .headsetSoundOnly(headset)
		}
		guard isLidClosed && (device?.isBuiltIn ?? true) else { return nil }
		if let headset = pairedHeadsets().first { return .headsetDisconnected(headset) }
		return .lidClosed
	}

	// MARK: Reading the Mac

	static func devices() -> [Device] {
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
			mElement: kAudioObjectPropertyElementMain)
		var size: UInt32 = 0
		guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr
		else { return [] }
		var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
		guard
			AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
		else { return [] }
		return ids.compactMap { id in
			guard let uid = AudioCapture.uid(of: id) else { return nil }
			return Device(
				id: id, uid: uid, name: AudioCapture.name(of: id) ?? uid,
				isInput: AudioCapture.channels(of: id, scope: kAudioDevicePropertyScopeInput) > 0,
				isOutput: AudioCapture.channels(of: id, scope: kAudioDevicePropertyScopeOutput) > 0,
				transport: AudioCapture.transport(of: id))
		}
	}

	/// The MacBook's lid is shut (clamshell mode on an external display): its built-in mic hears nothing.
	static var isLidClosed: Bool {
		let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
		guard service != 0 else { return false }
		defer { IOObjectRelease(service) }
		let value = IORegistryEntryCreateCFProperty(
			service, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
		return (value?.takeRetainedValue() as? Bool) ?? false
	}

	/// The input is muted, or its volume is all the way down (System Settings → Sound → Input): it sends pure
	/// silence, which looks exactly like a broken mic.
	static func isTurnedDown(device: AudioDeviceID) -> Bool {
		var muted: UInt32 = 0
		var size = UInt32(MemoryLayout<UInt32>.size)
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeInput,
			mElement: kAudioObjectPropertyElementMain)
		if AudioObjectHasProperty(device, &address),
			AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted) == noErr, muted != 0
		{
			return true
		}
		var volume: Float32 = 1
		size = UInt32(MemoryLayout<Float32>.size)
		address.mSelector = kAudioDevicePropertyVolumeScalar
		if AudioObjectHasProperty(device, &address),
			AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume) == noErr, volume < 0.01
		{
			return true
		}
		return false
	}

	/// The same question answered from Core Audio alone, which never prompts or blocks: safe on the main thread.
	/// Headphones it can't tell apart from speakers aren't blamed here; `current` (off the main thread) knows.
	static func quick(chosen: AudioDeviceID?) -> Trouble? {
		trouble(
			devices: devices(), defaultInput: AudioCapture.defaultInputDevice(), chosen: chosen,
			isLidClosed: isLidClosed, hasMic: { _ in false })
	}

	/// What's wrong right now, for a listen about to start with `chosen` (Settings → Voice) or the default. Asks
	/// Bluetooth, whose first question waits on macOS's permission prompt: never call it on the main thread (it froze
	/// Zen until the prompt was answered).
	static func current(chosen: AudioDeviceID?) -> Trouble? {
		trouble(
			devices: devices(), defaultInput: AudioCapture.defaultInputDevice(), chosen: chosen,
			isLidClosed: isLidClosed, hasMic: BluetoothHeadset.hasMicrophone(address:),
			pairedHeadsets: BluetoothHeadset.disconnectedWithMicrophone)
	}

	/// The input Zen listens with right now, given the mic chosen in Settings: see `listeningMic`.
	static func listeningMicNow(chosen: AudioDeviceID?) -> AudioDeviceID? {
		listeningMic(
			devices: devices(), defaultInput: AudioCapture.defaultInputDevice(), chosen: chosen,
			isLidClosed: isLidClosed)
	}
}

/// Reconnects Bluetooth headphones so macOS brings their mic up (the hands-free profile connects on a fresh
/// connection). Only touched when headphones are playing sound without a mic, so the Bluetooth permission is asked
/// for right when it helps.
@MainActor enum BluetoothHeadset {
	/// Whether the device has a mic: it offers the hands-free profile, or calls itself a headset.
	nonisolated static func hasMicrophone(address: String) -> Bool {
		guard let device = IOBluetoothDevice(addressString: address) else { return false }
		if device.getServiceRecord(for: IOBluetoothSDPUUID(uuid16: 0x111E)) != nil { return true }  // Hands-Free
		guard device.deviceClassMajor == BluetoothDeviceClassMajor(kBluetoothDeviceClassMajorAudio) else {
			return false
		}
		let minor = Int(device.deviceClassMinor)
		return [
			kBluetoothDeviceClassMinorAudioHeadset, kBluetoothDeviceClassMinorAudioHandsFree,
			kBluetoothDeviceClassMinorAudioMicrophone,
		].map { Int($0) }.contains(minor)
	}

	/// Paired headphones with a mic that aren't connected, most recently used first.
	nonisolated static func disconnectedWithMicrophone() -> [MicrophoneCheck.SoundOnlyHeadset] {
		let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
		return
			paired
			.filter { !$0.isConnected() && $0.addressString != nil && hasMicrophone(address: $0.addressString) }
			.sorted { ($0.recentAccessDate() ?? .distantPast) > ($1.recentAccessDate() ?? .distantPast) }
			.map { MicrophoneCheck.SoundOnlyHeadset(name: $0.name ?? "Your headphones", address: $0.addressString) }
	}

	/// What connecting the headphones came to.
	enum Outcome: Equatable {
		/// Their mic is up.
		case micUp
		/// Connected, but for sound only still.
		case soundOnly
		/// They didn't connect: off, out of range, or busy with another device.
		case notConnected
	}

	/// Connects (or, when they're connected for sound only, reconnects), then waits for the mic to show up.
	///
	/// Headphones that were just dropped don't always answer the first call back: a WH-1000XM5 missed it (page
	/// timeout) and Zen left it disconnected. So the link is let go fully first, each call waits longer than the
	/// default ~5 s, and there are three of them.
	static func reconnect(address: String) async -> Outcome {
		guard let device = IOBluetoothDevice(addressString: address) else { return .notConnected }
		let name = device.name ?? address
		if device.isConnected() {
			Log.info(message: "audio: reconnecting \(name) to bring its mic up")
			device.closeConnection()
			// The headset confirms the drop, which took ~5 s on the XM5.
			for _ in 0..<40 where device.isConnected() { try? await Task.sleep(nanoseconds: 250_000_000) }
			try? await Task.sleep(nanoseconds: 1_500_000_000)
		} else {
			Log.info(message: "audio: connecting \(name)")
		}
		let target = ConnectionTarget()
		for attempt in 1...3 {
			target.status = nil
			// With a target the call returns at once; `connectionComplete` reports how the page went.
			let status = device.openConnection(target, withPageTimeout: pageTimeout, authenticationRequired: false)
			if status != kIOReturnSuccess { Log.info(message: "audio: calling \(name) failed (\(status))") }
			for _ in 0..<60 {  // up to 15 s: the page, then the profiles coming up
				try? await Task.sleep(nanoseconds: 250_000_000)
				if hasInput(address: address) {
					Log.info(message: "audio: \(name) mic is up")
					return .micUp
				}
				if let status = target.status, status != kIOReturnSuccess { break }  // no answer: call again
			}
			if device.isConnected() { break }  // connected, mic or not: calling again won't add it
			Log.info(message: "audio: \(name) didn't answer (try \(attempt) of 3, \(target.status ?? 0))")
		}
		let isConnected = device.isConnected()
		Log.info(message: "audio: \(name) has no mic after connecting (connected: \(isConnected))")
		return isConnected ? .soundOnly : .notConnected
	}

	/// How long a call waits for the headphones to answer: 16,000 slots of 0.625 ms, 10 s.
	private static let pageTimeout: BluetoothHCIPageTimeout = 16_000

	private static func hasInput(address: String) -> Bool {
		MicrophoneCheck.devices().contains { $0.isInput && $0.bluetoothAddress == address }
	}

	private final class ConnectionTarget: NSObject {
		/// Set on the main thread once the page is over: success, or why not.
		var status: IOReturn?

		@objc func connectionComplete(_ device: IOBluetoothDevice, status: IOReturn) { self.status = status }
	}
}

/// Listening while Zen speaks, so you can talk over it (Settings → General → Interrupt by voice). Only when Zen's voice goes
/// into headphones and the Mac's own mic can listen: the mic doesn't hear Zen then, and Bluetooth headphones stay
/// in full quality (their own mic would switch them into call mode). Speakers need echo cancellation first.
enum BargeInMic {
	enum Output: Equatable {
		case builtInHeadphones
		/// Bluetooth headphones with a mic of their own (worn ones; a Bluetooth speaker would be heard by the mic).
		case bluetoothHeadset
		case other
	}

	/// Whether to listen while speaking, given where the voice goes and whether the built-in mic can hear.
	static func isUsable(output: Output, hasBuiltInMic: Bool, isLidClosed: Bool) -> Bool {
		output != .other && hasBuiltInMic && !isLidClosed
	}

	/// Right now, from Core Audio and what Bluetooth has said before. Asked on the main thread whenever Zen starts to
	/// speak, so it never waits for Bluetooth (`HeadsetMics`).
	static func isUsableNow() -> Bool {
		let devices = MicrophoneCheck.devices()
		let hasBuiltInMic = devices.contains { $0.isInput && $0.isBuiltIn }
		let isLidClosed = MicrophoneCheck.isLidClosed
		guard hasBuiltInMic, !isLidClosed else { return false }  // the headphones don't matter then
		return isUsable(
			output: currentOutput(devices: devices), hasBuiltInMic: hasBuiltInMic, isLidClosed: isLidClosed)
	}

	private static func currentOutput(devices: [MicrophoneCheck.Device]) -> Output {
		var id = AudioObjectID(kAudioObjectUnknown)
		var size = UInt32(MemoryLayout<AudioObjectID>.size)
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
			mElement: kAudioObjectPropertyElementMain)
		guard
			AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
			let device = devices.first(where: { $0.id == id })
		else { return .other }
		if device.isBuiltIn {
			// The built-in output's data source says whether headphones are plugged into the jack.
			var source: UInt32 = 0
			var sourceSize = UInt32(MemoryLayout<UInt32>.size)
			var sourceAddress = AudioObjectPropertyAddress(
				mSelector: kAudioDevicePropertyDataSource, mScope: kAudioDevicePropertyScopeOutput,
				mElement: kAudioObjectPropertyElementMain)
			let isHeadphones =
				AudioObjectGetPropertyData(id, &sourceAddress, 0, nil, &sourceSize, &source) == noErr
				&& source == 0x6864_706E  // 'hdpn'
			return isHeadphones ? .builtInHeadphones : .other
		}
		return output(to: device, devices: devices) { HeadsetMics.shared.hasMic(address: $0) }
	}

	/// Where the voice goes when it isn't the Mac's own output. `hasMic` is only asked about headphones whose mic
	/// isn't up as a device of its own (nil: not known yet).
	static func output(
		to device: MicrophoneCheck.Device, devices: [MicrophoneCheck.Device], hasMic: (String) -> Bool?
	) -> Output {
		guard device.isBluetooth else { return .other }
		let address = device.bluetoothAddress ?? device.uid
		if devices.contains(where: { $0.isInput && $0.bluetoothAddress == address }) { return .bluetoothHeadset }
		return hasMic(address) == true ? .bluetoothHeadset : .other
	}
}

/// Which Bluetooth headphones have a mic, without the main thread waiting for Bluetooth. Its first answer after a launch
/// takes about 3 s, and when macOS still has to ask you about Bluetooth it waits for that: Zen's first reply came that
/// much later, with everything frozen meanwhile (2 Dec 18:13), and past 8 s the watchdog started Zen again.
final class HeadsetMics: @unchecked Sendable {
	static let shared = HeadsetMics(ask: BluetoothHeadset.hasMicrophone(address:))

	/// "No mic" is asked again after this long: Bluetooth may have been allowed since, or know more by now.
	static let staleSeconds: TimeInterval = 10 * 60

	private let ask: (String) -> Bool
	private let queue = DispatchQueue(label: "zen.bluetooth", qos: .utility)
	private let lock = NSLock()
	private var answers: [String: (hasMic: Bool, at: Date)] = [:]
	private var asking: Set<String> = []

	init(ask: @escaping (String) -> Bool) {
		self.ask = ask
	}

	/// At once, from what's known. Nil: nothing yet; it's asked in the background, for the next time.
	func hasMic(address: String, now: Date = Date()) -> Bool? {
		let (known, isAsked) = lock.withLock { () -> (Bool?, Bool) in
			let answer = answers[address]
			if let answer, answer.hasMic || now.timeIntervalSince(answer.at) < Self.staleSeconds {
				return (answer.hasMic, false)
			}
			return (answer?.hasMic, asking.insert(address).inserted)
		}
		if isAsked {
			queue.async { [self] in
				let hasMic = ask(address)
				lock.withLock {
					answers[address] = (hasMic, now)
					asking.remove(address)
				}
			}
		}
		return known
	}
}
