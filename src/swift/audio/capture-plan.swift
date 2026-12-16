import AVFoundation
import CoreAudio
import os

/// What a microphone delivers, as far as capture cares: its rate and how many input channels it has.
struct CaptureFormat: Equatable, CustomStringConvertible {
	let sampleRate: Double
	let channels: UInt32

	var isUsable: Bool { sampleRate > 0 && channels > 0 }
	var description: String { "\(Int(sampleRate)) Hz x\(channels)" }
}

/// The decisions behind capture, kept apart from Core Audio so they can be tested.
enum CapturePlan {
	/// What Zen asks the input unit for: 32-bit float, mono, at the microphone's own rate. The input side of a HAL
	/// unit can't change the sample rate, so a client rate that isn't the mic's own delivers nothing at all. That was
	/// 1.0.8's "I can't hear anything": AVAudioEngine kept the 96 kHz of the speakers on a 48 kHz mic.
	static func clientFormat(for device: CaptureFormat) -> AudioStreamBasicDescription {
		AudioStreamBasicDescription(
			mSampleRate: device.sampleRate, mFormatID: kAudioFormatLinearPCM,
			mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
			mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32,
			mReserved: 0)
	}

	/// The mic to open: the one chosen in Settings while it's connected, else the system's default input, except the
	/// switched-off built-in mic of a closed MacBook, chosen or not (then a real mic elsewhere; see
	/// `MicrophoneCheck.listeningMic`, which the check before listening uses too). `avoiding`: mics found sending only
	/// digital silence (`DeadMics`, by UID), left out as if unplugged.
	static func target(
		choice: String?, devices: [MicrophoneCheck.Device], defaultInput: AudioDeviceID?, isLidClosed: Bool,
		avoiding: Set<String> = []
	) -> AudioDeviceID? {
		let devices = avoiding.isEmpty ? devices : devices.filter { !avoiding.contains($0.uid) }
		let inputs = devices.filter(\.isInput)
		let chosen = choice.flatMap { choice in
			choice == MicrophoneChoice.builtIn ? inputs.first(where: \.isBuiltIn) : inputs.first { $0.uid == choice }
		}
		let systemDefault = inputs.first { $0.id == defaultInput }?.id
		if let mic = MicrophoneCheck.listeningMic(
			devices: devices, defaultInput: systemDefault, chosen: chosen?.id, isLidClosed: isLidClosed)
		{
			return mic
		}
		// No default: a real mic before a loopback, and not the switched-off built-in one.
		let real = inputs.filter { !$0.isVirtual }
		return (real.first { !($0.isBuiltIn && isLidClosed) } ?? real.first ?? inputs.first)?.id
	}

	/// Another mic to listen with when the open one (`dead`, a UID) sends only digital silence (FOUNDATION-PLAN §9):
	/// the one `target` picks with it left out, as if unplugged, if that's a real mic that can hear; else the first
	/// real one that can. Never a loopback (Teams Audio, BlackHole: nothing you say reaches them) and never the
	/// switched-off built-in mic of a closed MacBook. Nil when there's none: then the card says what's wrong.
	static func fallback(
		from dead: String, choice: String?, devices: [MicrophoneCheck.Device], defaultInput: AudioDeviceID?,
		isLidClosed: Bool, avoiding: Set<String> = []
	) -> AudioDeviceID? {
		let avoided = avoiding.union([dead])
		let canHear = devices.filter {
			$0.isInput && !avoided.contains($0.uid) && !$0.isVirtual && !($0.isBuiltIn && isLidClosed)
		}
		let next = target(
			choice: choice, devices: devices, defaultInput: defaultInput, isLidClosed: isLidClosed, avoiding: avoided)
		return (canHear.first { $0.id == next } ?? canHear.first)?.id
	}

	/// What a change to the audio setup means for an open mic.
	enum Response: Equatable {
		/// Nothing that matters to capture changed (another app's device, the speakers).
		case keep
		/// Same mic, new rate or channels (Bluetooth headphones switching into headset mode): set the format again.
		case reformat
		/// Another mic should be used now (the chosen one came back, the default changed, the open one is gone).
		case reopen(AudioDeviceID)
		/// The mic is mid-switch and reports no channels: look again shortly.
		case wait
		/// No microphone is left.
		case lost
	}

	static func response(
		open: AudioDeviceID, openFormat: CaptureFormat, target: AudioDeviceID?, targetFormat: CaptureFormat?
	) -> Response {
		guard let target else { return .lost }
		guard target == open else { return .reopen(target) }
		guard let targetFormat, targetFormat.isUsable else { return .wait }
		return targetFormat == openFormat ? .keep : .reformat
	}
}

/// Counts events in a sliding window, to tell a device settling (a switch or two) from one that never settles.
struct FlapLimiter {
	let limit: Int
	let window: TimeInterval
	private(set) var times: [Date] = []

	init(limit: Int, window: TimeInterval) {
		self.limit = limit
		self.window = window
	}

	/// Records one event; false once there have been more than `limit` within `window`.
	mutating func record(at now: Date = Date()) -> Bool {
		times = times.filter { now.timeIntervalSince($0) < window } + [now]
		return times.count <= limit
	}

	mutating func reset() { times = [] }
}

/// Mics found sending only digital silence (a muted USB mic, a loopback nothing plays into, a headset's mic that never
/// came up): left out, as if unplugged, so the next listen doesn't wait on one again. For half an hour (a mute switch
/// gets flipped back), or until you pick a mic in Settings.
struct DeadMics {
	static let forgetAfter: TimeInterval = 30 * 60
	private var marks: [String: Date] = [:]

	mutating func mark(uid: String, at now: Date = Date()) { marks[uid] = now }

	/// The UIDs to leave out now.
	func uids(at now: Date = Date()) -> Set<String> {
		Set(marks.filter { now.timeIntervalSince($0.value) < Self.forgetAfter }.keys)
	}

	mutating func forget() { marks = [:] }
}

/// What the mic has sent since it last (re)opened. Tells "nothing arrived" (the device isn't running for Zen) from
/// "exact digital silence" (muted, switched off, a closed lid, a headset not yet in headset mode) from a working mic.
/// A quiet room is a working mic: a real mic's noise floor is far above `silenceFloor`.
struct SignalMeter {
	enum Signal: Equatable {
		/// No audio has arrived yet.
		case none
		/// Audio arrives, but every sample is (practically) zero.
		case digitalSilence
		/// Real sound, however quiet.
		case live
	}

	/// About -120 dBFS: below the noise floor of any real microphone.
	static let silenceFloor: Float = 1e-6

	private(set) var frames = 0
	private(set) var peak: Float = 0
	/// Loudness 0...1 for the meter and speech detection: up at once, eased down.
	private(set) var level: Float = 0

	var signal: Signal { frames == 0 ? .none : peak < Self.silenceFloor ? .digitalSilence : .live }

	mutating func reset() { self = SignalMeter() }

	/// One block's numbers, worked out outside the lock that guards the meter.
	struct Block: Sendable {
		let frames: Int
		let peak: Float
		let rms: Float

		init(_ samples: UnsafeBufferPointer<Float>) {
			var sum: Float = 0
			var top: Float = 0
			for sample in samples where sample.isFinite {
				sum += sample * sample
				top = max(top, abs(sample))
			}
			frames = samples.count
			peak = top
			rms = samples.isEmpty ? 0 : sqrt(sum / Float(samples.count))
		}
	}

	mutating func add(_ block: Block) {
		guard block.frames > 0 else { return }
		frames += block.frames
		peak = max(peak, block.peak)
		level = max(min(1, block.rms * 12), level * 0.7)
	}

	mutating func add(_ samples: UnsafeBufferPointer<Float>) { add(Block(samples)) }
}

/// Float samples from the audio thread to the capture queue. The audio thread never waits: if the reader holds the
/// lock (a few microseconds) or the ring is full, that block is dropped and counted.
final class SampleRing: @unchecked Sendable {
	let capacity: Int
	/// Samples to spare when `read` makes room (about a tenth of a second).
	private static let headroom = 4800
	private let storage: UnsafeMutablePointer<Float>
	private let lock: UnsafeMutablePointer<os_unfair_lock>
	private var readIndex = 0
	private var count = 0
	private var droppedBlocks = 0
	private var renderErrors = 0
	/// When the newest sample was captured, just after it (host clock, seconds); 0 until a block says.
	private var endHostSeconds: Double = 0

	init(capacity: Int) {
		self.capacity = max(capacity, 1)
		storage = .allocate(capacity: self.capacity)
		lock = .allocate(capacity: 1)
		lock.initialize(to: os_unfair_lock())
	}

	deinit {
		storage.deallocate()
		lock.deinitialize(count: 1)
		lock.deallocate()
	}

	/// From the audio thread. False when the block was dropped. `endHostSeconds`: when the block's last sample was
	/// captured, just after it (host clock), if the mic said.
	@discardableResult func write(_ samples: UnsafePointer<Float>, count frames: Int, endHostSeconds: Double? = nil)
		-> Bool
	{
		guard frames > 0, os_unfair_lock_trylock(lock) else { return false }
		defer { os_unfair_lock_unlock(lock) }
		guard count + frames <= capacity else {
			droppedBlocks += 1
			return false
		}
		if let endHostSeconds { self.endHostSeconds = endHostSeconds }
		var writeIndex = (readIndex + count) % capacity
		var left = frames
		var source = samples
		while left > 0 {
			let run = min(left, capacity - writeIndex)
			(storage + writeIndex).update(from: source, count: run)
			source += run
			left -= run
			writeIndex = (writeIndex + run) % capacity
		}
		count += frames
		return true
	}

	/// From the audio thread: rendering the input failed this cycle.
	func noteRenderError() {
		guard os_unfair_lock_trylock(lock) else { return }
		renderErrors += 1
		os_unfair_lock_unlock(lock)
	}

	/// Moves everything buffered into `out` (replacing what it held), and returns the render errors since last time and
	/// when the newest sample in `out` was captured (just after it, host clock seconds; 0 if unknown).
	@discardableResult func read(into out: inout [Float]) -> (dropped: Int, renderErrors: Int, endHostSeconds: Double) {
		// Room is made before taking the lock: the audio thread drops its block if it finds the lock held, and allocating
		// memory can take far longer than copying it.
		out.removeAll(keepingCapacity: true)
		os_unfair_lock_lock(lock)
		var waiting = count
		while out.capacity < waiting {
			os_unfair_lock_unlock(lock)
			out.reserveCapacity(waiting + Self.headroom)  // what arrives meanwhile fits too
			os_unfair_lock_lock(lock)
			waiting = count
		}
		defer { os_unfair_lock_unlock(lock) }
		var left = count
		while left > 0 {
			let run = min(left, capacity - readIndex)
			out.append(contentsOf: UnsafeBufferPointer(start: storage + readIndex, count: run))
			readIndex = (readIndex + run) % capacity
			left -= run
		}
		count = 0
		let counts = (droppedBlocks, renderErrors, endHostSeconds)
		droppedBlocks = 0
		renderErrors = 0
		return counts
	}
}

/// Mono float audio at the mic's rate in, 16 kHz mono signed 16-bit PCM out (what speech-to-text takes). Streams:
/// the converter keeps its state between blocks, so block edges don't click.
final class PCMResampler {
	let sampleRate: Double
	private let input: AVAudioFormat
	private let output = PCM.int16Format(sampleRate: Constants.micSampleRate)
	private let converter: AVAudioConverter

	init?(sampleRate: Double) {
		guard sampleRate > 0,
			let input = AVAudioFormat(
				commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
			let converter = AVAudioConverter(from: input, to: output)
		else { return nil }
		// Above 96 kHz (USB interfaces run at 176.4 to 384 kHz) the default filter loses level: 1.6 dB at 176.4 kHz,
		// 2.3 dB at 192 kHz, 7 dB at 384 kHz. Minimum phase at its best quality keeps it within 0.04 dB at every rate
		// and holds nothing back, for about 2 ms of work per second of sound. Up to 96 kHz the default is as good.
		if sampleRate > 96_000 {
			converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_MinimumPhase
			converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
		}
		self.sampleRate = sampleRate
		self.input = input
		self.converter = converter
	}

	func convert(_ samples: [Float]) -> Data {
		guard !samples.isEmpty,
			let buffer = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(samples.count)),
			let channel = buffer.floatChannelData?[0]
		else { return Data() }
		buffer.frameLength = AVAudioFrameCount(samples.count)
		samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
		let capacity = AVAudioFrameCount(Double(samples.count) * output.sampleRate / sampleRate) + 64
		guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return Data() }
		var isFed = false
		var error: NSError?
		converter.convert(to: out, error: &error) { _, status in
			if isFed {
				status.pointee = .noDataNow
				return nil
			}
			isFed = true
			status.pointee = .haveData
			return buffer
		}
		guard error == nil, out.frameLength > 0, let pcm = out.int16ChannelData?[0] else { return Data() }
		return Data(bytes: pcm, count: Int(out.frameLength) * 2)
	}
}
