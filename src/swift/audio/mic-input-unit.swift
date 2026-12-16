import AudioToolbox
import CoreAudio
import Foundation

/// One microphone, opened through a HAL input unit (AUHAL) with nothing else attached.
///
/// The device is chosen before the unit starts and the output side is switched off, so the speakers' format never
/// enters into it (AVAudioEngine bound the default input *and output* first, then kept their rate). The format is the
/// mic's own, read from the unit after the device is set. Samples go to a `SampleRing` from the audio thread.
///
/// Not thread-safe: open, reformat and close it from one queue.
final class MicInputUnit {
	let device: AudioDeviceID
	/// The mic's format when it was (re)configured, as `MicInputUnit.format(of:)` reads it: what a later change is
	/// compared with.
	private(set) var format: CaptureFormat
	/// The rate samples arrive at: always the mic's own (the unit's device-side rate).
	private(set) var sampleRate: Double = 0
	private var unit: AudioUnit?
	private let io: IOContext

	struct Failure: LocalizedError {
		let step: String
		let status: OSStatus
		var errorDescription: String? { "\(step) failed (\(MicInputUnit.describe(status: status)))" }
	}

	init(device: AudioDeviceID, ring: SampleRing) throws {
		self.device = device
		io = IOContext(ring: ring)
		format = Self.format(of: device)
		var description = AudioComponentDescription(
			componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
			componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
		guard let component = AudioComponentFindNext(nil, &description) else {
			throw Failure(step: "Finding the input unit", status: kAudioUnitErr_InvalidElement)
		}
		var instance: AudioUnit?
		try Self.check(AudioComponentInstanceNew(component, &instance), "Creating the input unit")
		guard let instance else { throw Failure(step: "Creating the input unit", status: -1) }
		unit = instance
		do {
			try set(instance, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(1), "Enabling input")
			try set(
				instance, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(0), "Disabling output")
			try set(
				instance, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, device, "Choosing the mic")
			let callback = AURenderCallbackStruct(
				inputProc: micInputCallback, inputProcRefCon: Unmanaged.passUnretained(io).toOpaque())
			try set(
				instance, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, callback, "Callback")
			try configureAndStart(instance)
		} catch {
			close()
			throw error
		}
	}

	deinit { close() }

	/// The mic's rate or channels changed (Bluetooth headphones switch into headset mode once their mic opens): stop,
	/// take the new format, start again. The unit and the device stay; nothing else is torn down.
	func reformat() throws {
		guard let unit else { throw Failure(step: "Reformatting", status: kAudioUnitErr_Uninitialized) }
		AudioOutputUnitStop(unit)
		AudioUnitUninitialize(unit)
		try configureAndStart(unit)
	}

	func close() {
		guard let unit else { return }
		self.unit = nil
		AudioOutputUnitStop(unit)  // returns once the audio thread has left the callback
		io.unit = nil
		AudioUnitUninitialize(unit)
		AudioComponentInstanceDispose(unit)
	}

	private func configureAndStart(_ unit: AudioUnit) throws {
		// The device side of the input element: what the mic delivers now.
		var hardware = AudioStreamBasicDescription()
		var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
		try Self.check(
			AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hardware, &size),
			"Reading the mic's format")
		let now = Self.format(of: device)
		let rate = hardware.mSampleRate > 0 ? hardware.mSampleRate : now.sampleRate
		guard rate > 0, hardware.mChannelsPerFrame > 0 || now.channels > 0 else {
			throw Failure(step: "Reading the mic's format", status: kAudioUnitErr_FormatNotSupported)
		}
		try set(
			unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1,
			CapturePlan.clientFormat(for: CaptureFormat(sampleRate: rate, channels: 1)), "Setting the format")
		// Multi-channel interfaces: the first input is the mic.
		let map: [Int32] = [0]
		_ = map.withUnsafeBufferPointer {
			AudioUnitSetProperty(
				unit, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, 1, $0.baseAddress!,
				UInt32(MemoryLayout<Int32>.size))
		}
		try Self.check(AudioUnitInitialize(unit), "Initializing the input unit")
		var maxFrames: UInt32 = 0
		size = UInt32(MemoryLayout<UInt32>.size)
		AudioUnitGetProperty(
			unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxFrames, &size)
		io.prepare(frames: Int(max(maxFrames, 4096)), sampleRate: rate)
		io.unit = unit
		try Self.check(AudioOutputUnitStart(unit), "Starting the mic")
		sampleRate = rate
		format = now.isUsable ? now : CaptureFormat(sampleRate: rate, channels: hardware.mChannelsPerFrame)
	}

	private func set<T: BitwiseCopyable>(
		_ unit: AudioUnit, _ property: AudioUnitPropertyID, _ scope: AudioUnitScope, _ element: AudioUnitElement,
		_ value: T, _ step: String
	) throws {
		var value = value
		try Self.check(
			AudioUnitSetProperty(unit, property, scope, element, &value, UInt32(MemoryLayout<T>.size)), step)
	}

	private static func check(_ status: OSStatus, _ step: String) throws {
		guard status == noErr else { throw Failure(step: step, status: status) }
	}

	// MARK: Reading the device

	/// The device's nominal rate and input channel count, straight from Core Audio (cheap; any thread).
	static func format(of device: AudioDeviceID) -> CaptureFormat {
		var rate: Float64 = 0
		var size = UInt32(MemoryLayout<Float64>.size)
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal,
			mElement: kAudioObjectPropertyElementMain)
		if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) != noErr { rate = 0 }
		let channels = AudioCapture.channels(of: device, scope: kAudioDevicePropertyScopeInput)
		return CaptureFormat(sampleRate: rate, channels: UInt32(channels))
	}

	/// Whether the device still exists and works (unplugged and switched-off devices aren't alive).
	static func isAlive(_ device: AudioDeviceID) -> Bool {
		var alive: UInt32 = 0
		var size = UInt32(MemoryLayout<UInt32>.size)
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioDevicePropertyDeviceIsAlive, mScope: kAudioObjectPropertyScopeGlobal,
			mElement: kAudioObjectPropertyElementMain)
		return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &alive) == noErr && alive != 0
	}

	/// "-10868" as Core Audio's four letters when it has them ('!dat'), for the log.
	static func describe(status: OSStatus) -> String {
		let bytes = withUnsafeBytes(of: UInt32(bitPattern: status).bigEndian, Array.init)
		guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return "\(status)" }
		return "'\(String(decoding: bytes, as: UTF8.self))' \(status)"
	}

	// MARK: The audio thread

	/// What the input callback touches. The buffer is allocated before the unit starts; the callback doesn't allocate.
	final class IOContext: @unchecked Sendable {
		let ring: SampleRing
		var unit: AudioUnit?
		private var samples: UnsafeMutablePointer<Float>?
		private var capacity = 0
		private let list = AudioBufferList.allocate(maximumBuffers: 1)

		init(ring: SampleRing) { self.ring = ring }

		deinit {
			samples?.deallocate()
			free(list.unsafeMutablePointer)
		}

		/// Seconds per frame at the mic's rate: when each block's last sample was captured goes with it.
		private var secondsPerFrame = 1.0 / 48_000

		/// Only while the unit is stopped.
		func prepare(frames: Int, sampleRate: Double) {
			_ = HostClock.now()  // its clock rate is looked up here, not on the audio thread
			if sampleRate > 0 { secondsPerFrame = 1 / sampleRate }
			guard frames > capacity else { return }
			samples?.deallocate()
			samples = .allocate(capacity: frames)
			capacity = frames
		}

		func render(
			flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, timeStamp: UnsafePointer<AudioTimeStamp>,
			bus: UInt32, frames: UInt32
		) -> OSStatus {
			guard let unit else { return noErr }
			let count = Int(frames)
			list[0].mNumberChannels = 1
			list[0].mDataByteSize = UInt32(count * MemoryLayout<Float>.size)
			// A bigger slice than announced: let the unit supply the memory.
			list[0].mData = count <= capacity ? UnsafeMutableRawPointer(samples) : nil
			let status = AudioUnitRender(unit, flags, timeStamp, bus, frames, list.unsafeMutablePointer)
			guard status == noErr, let data = list[0].mData else {
				ring.noteRenderError()
				return status
			}
			let rendered = min(Int(list[0].mDataByteSize) / MemoryLayout<Float>.size, count)
			// The time stamp is when the block's first sample was captured.
			let end =
				timeStamp.pointee.mFlags.contains(.hostTimeValid)
				? HostClock.seconds(ticks: timeStamp.pointee.mHostTime) + Double(rendered) * secondsPerFrame : nil
			ring.write(data.assumingMemoryBound(to: Float.self), count: rendered, endHostSeconds: end)
			return noErr
		}
	}
}

private let micInputCallback: AURenderCallback = { refCon, flags, timeStamp, bus, frames, _ in
	Unmanaged<MicInputUnit.IOContext>.fromOpaque(refCon).takeUnretainedValue()
		.render(flags: flags, timeStamp: timeStamp, bus: bus, frames: frames)
}
