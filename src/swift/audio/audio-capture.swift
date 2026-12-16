import AVFoundation
import CoreAudio
import os

/// Microphone capture, converted to 16 kHz mono PCM for speech-to-text. The mic is only open while Zen is listening.
///
/// The mic is opened directly (`MicInputUnit`), never through AVAudioEngine: the engine bound the default input and
/// output together, then kept the speakers' rate after switching to the chosen mic, and delivered nothing at all.
/// Opening happens on a queue of its own, so the talk key answers at once even when Bluetooth takes a second.
///
/// While it's open, capture watches the mic itself: a new rate or channel count (headphones switching into headset
/// mode) reformats the same unit in place; the mic disappearing, the chosen one coming back or the default changing
/// opens the right one. Each of these is a single quick step: nothing is rebuilt that another step then undoes.
///
/// The properties below are for the main thread; `onPCM16k` is called on the capture queue.
final class AudioCapture {
	/// Why capture stopped by itself.
	enum Failure: Equatable {
		/// The mic couldn't be opened at all.
		case couldNotOpen(name: String, reason: String)
		/// The mic opened but sent no audio, even after reopening it.
		case noAudio(name: String)
		/// The mic kept changing (a Bluetooth headset that can't settle).
		case unstable(name: String)
		/// No microphone is left.
		case lost
	}

	/// 16 kHz PCM on the capture queue, with when its last sample was captured (just after it, host clock seconds; 0
	/// when the mic didn't say).
	var onPCM16k: ((Data, Double) -> Void)?
	/// The input to use: a Core Audio device UID, `MicrophoneChoice.builtIn`, or nil for the system default.
	var preferredInput: String?
	/// Mics found sending only digital silence (`DeadMics`, by UID): left out as if unplugged. Change it with `avoid`
	/// while capturing, so the open mic gives way at once.
	private(set) var avoiding: Set<String> = []
	/// Capture gave up (main thread). It's already stopped.
	var onFailure: ((Failure) -> Void)?

	/// Open, or opening.
	private(set) var isRunning = false
	/// The mic being captured ("MacBook Air Microphone", "AirPods Pro"…), once started.
	private(set) var inputName: String?
	/// The device being captured, while running.
	private(set) var device: AudioDeviceID?
	/// The device last opened, still known after capture failed (the mic to leave out next time).
	private(set) var lastDevice: AudioDeviceID?
	/// When the mic last (re)opened or changed format: silence is judged from here, not from when you began talking.
	private(set) var lastStartedAt = Date.distantPast
	/// The mic is Bluetooth headphones: they take a moment to switch into headset mode before sound comes through.
	private(set) var isBluetoothInput = false

	/// Rolling input level 0...1.
	var level: Float { meter.withLock { $0.level } }
	/// What the mic has sent since it last (re)opened.
	var signal: SignalMeter.Signal { meter.withLock { $0.signal } }

	private let meter = OSAllocatedUnfairLock(initialState: SignalMeter())
	/// Bumped by every start and stop; work queued for an older one is dropped.
	private var generation = 0

	// The capture queue's own state.
	private let queue = DispatchQueue(label: "zen.audio.capture", qos: .userInteractive)
	/// Core Audio's notices land here and are passed to `queue`, so removing a listener on `queue` never waits on
	/// a notice that is itself waiting for `queue`.
	private let notices = DispatchQueue(label: "zen.audio.capture.notices")
	/// The start this queue is serving (a copy of `generation`).
	private var session = 0
	private var unit: MicInputUnit?
	private var ring: SampleRing?
	private var resampler: PCMResampler?
	private var drainTimer: DispatchSourceTimer?
	private var scratch: [Float] = []
	private var choice: String?
	private var avoided: Set<String> = []
	private var lastAudioAt = Date.distantPast
	/// The open mic is Bluetooth (it gets longer to start sending).
	private var isOpenBluetooth = false
	private var reopensForNoAudio = 0
	private var changes = FlapLimiter(limit: 8, window: 10)
	private var pendingCheck: DispatchWorkItem?
	private var waits = 0
	private var listeners: [Listener] = []

	private struct Listener {
		let object: AudioObjectID
		var address: AudioObjectPropertyAddress
		let block: AudioObjectPropertyListenerBlock
	}

	/// How often captured audio is converted and handed on.
	private static let drainInterval = 0.04
	/// No audio at all for this long after opening means the device isn't running for Zen.
	private static let noAudioSeconds = 1.5
	private static let bluetoothNoAudioSeconds = 3.5

	/// The device `start()` would open for a choice (a UID, `MicrophoneChoice.builtIn`, or nil for the default).
	static func target(choice: String?, avoiding: Set<String> = []) -> AudioDeviceID? {
		CapturePlan.target(
			choice: choice, devices: MicrophoneCheck.devices(), defaultInput: defaultInputDevice(),
			isLidClosed: MicrophoneCheck.isLidClosed, avoiding: avoiding)
	}

	/// Leaves these mics out from now on (`DeadMics`): an open one among them gives way to the next, as when a mic is
	/// unplugged ("audio: switching from … to …").
	func avoid(_ uids: Set<String>) {
		guard uids != avoiding else { return }
		avoiding = uids
		let generation = generation
		queue.async { [self] in
			avoided = uids
			guard session == generation, unit != nil else { return }
			scheduleCheck(after: 0)
		}
	}

	/// Opens the mic (asynchronously). Throws at once only when there's no microphone at all.
	func start() throws {
		// Choosing the device is a few quick Core Audio reads: done here, so the ducker and the log know it now.
		guard let target = Self.target(choice: preferredInput, avoiding: avoiding) else {
			throw NSError(domain: "Zen", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone connected"])
		}
		generation += 1
		isRunning = true
		meter.withLock { $0.reset() }
		describe(device: target)
		let generation = generation
		let choice = preferredInput
		let avoiding = avoiding
		queue.async { [self] in
			session = generation
			self.choice = choice
			avoided = avoiding
			changes.reset()
			reopensForNoAudio = 0
			waits = 0  // this start's own: a headset that ran out of them last time gets them again
			open(device: target)
		}
	}

	func stop() {
		guard isRunning else { return }
		generation += 1
		isRunning = false
		device = nil
		meter.withLock { $0.reset() }
		queue.async { [self] in close() }
	}

	// MARK: The capture queue

	private func open(device target: AudioDeviceID) {
		close()
		let name = Self.displayName(Self.name(of: target)) ?? "Your microphone"
		do {
			// Two seconds at the highest rate a Mac mic runs at: room for the queue to fall behind a little.
			let ring = SampleRing(capacity: 384_000)
			let unit = try MicInputUnit(device: target, ring: ring)
			guard let resampler = PCMResampler(sampleRate: unit.sampleRate) else {
				unit.close()
				throw MicInputUnit.Failure(step: "Converting \(unit.sampleRate) Hz", status: -1)
			}
			self.unit = unit
			self.ring = ring
			self.resampler = resampler
			lastAudioAt = Date()
			isOpenBluetooth = Self.isBluetooth(target)
			watch(device: target)
			startDraining()
			let rate = unit.sampleRate == unit.format.sampleRate ? "" : " (delivered at \(Int(unit.sampleRate)) Hz)"
			Log.info(message: "audio: capturing \(unit.format) from \(name)\(rate)")
			onMain { $0.opened(device: target) }
		} catch {
			Log.info(message: "audio: couldn't open \(name): \(error.localizedDescription)")
			close()
			onMain { $0.fail(.couldNotOpen(name: name, reason: error.localizedDescription)) }
		}
	}

	private func close() {
		pendingCheck?.cancel()
		pendingCheck = nil
		drainTimer?.cancel()
		drainTimer = nil
		unwatch()
		unit?.close()
		unit = nil
		drain()  // hand on what arrived before closing
		ring = nil
		resampler = nil
	}

	private func startDraining() {
		let timer = DispatchSource.makeTimerSource(queue: queue)
		timer.schedule(deadline: .now() + Self.drainInterval, repeating: Self.drainInterval)
		timer.setEventHandler { [weak self] in
			guard let self else { return }
			self.drain()
			self.checkForAudio()
		}
		drainTimer = timer
		timer.resume()
	}

	private func drain() {
		guard let ring, let resampler else { return }
		let (dropped, renderErrors, endHostSeconds) = ring.read(into: &scratch)
		if dropped > 0 { Log.info(message: "audio: \(dropped) blocks dropped (capture fell behind)") }
		// Rendering fails when the mic's format moved under the unit: look at it (once; not on every failure).
		if renderErrors > 0, scratch.isEmpty, pendingCheck == nil { scheduleCheck(after: 0.05) }
		guard !scratch.isEmpty else { return }
		lastAudioAt = Date()
		let block = scratch.withUnsafeBufferPointer(SignalMeter.Block.init)
		meter.withLock { $0.add(block) }
		let pcm = resampler.convert(scratch)
		if !pcm.isEmpty { onPCM16k?(pcm, endHostSeconds) }
	}

	/// The unit is running but no audio has come: reopen once, then give up and say so.
	private func checkForAudio() {
		guard let unit else { return }
		let limit = isOpenBluetooth ? Self.bluetoothNoAudioSeconds : Self.noAudioSeconds
		guard Date().timeIntervalSince(lastAudioAt) > limit else { return }
		let name = Self.displayName(Self.name(of: unit.device)) ?? "Your microphone"
		if reopensForNoAudio < 1 {
			reopensForNoAudio += 1
			Log.info(message: "audio: no audio from \(name) for \(limit) s; reopening it")
			open(device: unit.device)
			return
		}
		Log.info(message: "audio: \(name) sent no audio; stopped capturing")
		close()
		onMain { $0.fail(.noAudio(name: name)) }
	}

	// MARK: Following the mic

	/// Listens to the open mic (its rate, its channels, whether it's still there) and to the Mac's list of devices
	/// and default input (a chosen mic coming back, the default changing).
	private func watch(device: AudioDeviceID) {
		let system = AudioObjectID(kAudioObjectSystemObject)
		let watched: [(AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope)] = [
			(device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
			(device, kAudioDevicePropertyStreamConfiguration, kAudioDevicePropertyScopeInput),
			(device, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal),
			(system, kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal),
			(system, kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal),
		]
		let session = session
		for (object, selector, scope) in watched {
			var address = AudioObjectPropertyAddress(
				mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
			let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
				guard let self else { return }
				self.queue.async {
					guard self.session == session, self.unit != nil else { return }
					self.scheduleCheck(after: 0.12)
				}
			}
			if AudioObjectAddPropertyListenerBlock(object, &address, notices, block) == noErr {
				listeners.append(Listener(object: object, address: address, block: block))
			}
		}
	}

	private func unwatch() {
		for var listener in listeners {
			AudioObjectRemovePropertyListenerBlock(listener.object, &listener.address, notices, listener.block)
		}
		listeners = []
	}

	/// Notices come in bursts (a Bluetooth switch sends several): act once they've settled.
	private func scheduleCheck(after delay: TimeInterval) {
		pendingCheck?.cancel()
		let check = DispatchWorkItem { [weak self] in
			self?.pendingCheck = nil
			self?.checkDevice()
		}
		pendingCheck = check
		queue.asyncAfter(deadline: .now() + delay, execute: check)
	}

	private func checkDevice() {
		guard let unit else { return }
		let target = CapturePlan.target(
			choice: choice, devices: MicrophoneCheck.devices(), defaultInput: Self.defaultInputDevice(),
			isLidClosed: MicrophoneCheck.isLidClosed, avoiding: avoided)
		let response = CapturePlan.response(
			open: MicInputUnit.isAlive(unit.device) ? unit.device : kAudioObjectUnknown, openFormat: unit.format,
			target: target, targetFormat: target.map(MicInputUnit.format(of:)))
		let name = Self.displayName(Self.name(of: unit.device)) ?? "Your microphone"
		if response != .wait { waits = 0 }
		switch response {
		case .keep:
			break
		case .wait:
			waits += 1
			if waits <= 8 { scheduleCheck(after: 0.25) }  // then the no-audio check takes over
		case .lost:
			Log.info(message: "audio: \(name) is gone and there's no other microphone")
			close()
			onMain { $0.fail(.lost) }
		case .reformat:
			guard changes.record() else { return giveUp(name: name) }
			drain()  // what came in at the old rate
			do {
				try unit.reformat()
				resampler = PCMResampler(sampleRate: unit.sampleRate)
				lastAudioAt = Date()
				meter.withLock { $0.reset() }
				Log.info(message: "audio: \(name) changed to \(unit.format); carrying on")
				onMain { $0.restarted() }
			} catch {
				Log.info(message: "audio: \(name) changed and couldn't be set up again: \(error.localizedDescription)")
				open(device: unit.device)
			}
		case .reopen(let next):
			guard changes.record() else { return giveUp(name: name) }
			let nextName = Self.displayName(Self.name(of: next)) ?? "another microphone"
			Log.info(message: "audio: switching from \(name) to \(nextName)")
			meter.withLock { $0.reset() }
			open(device: next)
		}
	}

	private func giveUp(name: String) {
		Log.info(message: "audio: \(name) keeps changing; stopped capturing")
		close()
		onMain { $0.fail(.unstable(name: name)) }
	}

	/// Runs `work` on the main thread, unless capture was started or stopped again since this session began.
	private func onMain(_ work: @escaping (AudioCapture) -> Void) {
		let session = session
		DispatchQueue.main.async { [weak self] in
			guard let self, self.generation == session, self.isRunning else { return }
			work(self)
		}
	}

	// MARK: Main thread

	private func describe(device: AudioDeviceID) {
		self.device = device
		lastDevice = device
		inputName = Self.displayName(Self.name(of: device))
		isBluetoothInput = Self.isBluetooth(device)
		lastStartedAt = Date()
	}

	private func opened(device: AudioDeviceID) {
		if device != self.device { describe(device: device) }
		lastStartedAt = Date()
	}

	private func restarted() { lastStartedAt = Date() }

	private func fail(_ failure: Failure) {
		generation += 1
		isRunning = false
		device = nil
		meter.withLock { $0.reset() }
		onFailure?(failure)
	}

	// MARK: Input devices

	/// The Mac has a default input device with at least one input channel.
	static var hasInputDevice: Bool {
		guard let device = defaultInputDevice() else { return false }
		return channels(of: device, scope: kAudioDevicePropertyScopeInput) > 0
	}

	struct InputDevice: Identifiable, Equatable {
		let id: AudioDeviceID
		let uid: String
		let name: String
		let isBuiltIn: Bool
		let isBluetooth: Bool
	}

	/// Every device with at least one input channel.
	static func inputDevices() -> [InputDevice] {
		MicrophoneCheck.devices().filter(\.isInput).map {
			InputDevice(id: $0.id, uid: $0.uid, name: $0.name, isBuiltIn: $0.isBuiltIn, isBluetooth: $0.isBluetooth)
		}
	}

	/// The device for a stored choice, or nil for the system default (also when the device is gone).
	static func resolve(choice: String?) -> AudioDeviceID? {
		guard let choice else { return nil }
		let devices = inputDevices()
		if choice == MicrophoneChoice.builtIn { return devices.first { $0.isBuiltIn }?.id }
		return devices.first { $0.uid == choice }?.id
	}

	/// A readable name: macOS reports the system default input as an internal aggregate device
	/// ("CADefaultDeviceAggregate-…"), so that's shown as the default input's own name.
	static func displayName(_ name: String?) -> String? {
		guard let name, name.hasPrefix("CADefaultDeviceAggregate") else { return name }
		return Self.name(of: defaultInputDevice()) ?? "Your microphone"
	}

	static func defaultInputDevice() -> AudioDeviceID? {
		var device = AudioObjectID(kAudioObjectUnknown)
		var size = UInt32(MemoryLayout<AudioObjectID>.size)
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
			mElement: kAudioObjectPropertyElementMain)
		guard
			AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
				== noErr, device != kAudioObjectUnknown
		else { return nil }
		return device
	}

	static func name(of id: AudioDeviceID?) -> String? {
		guard let id else { return nil }
		return string(id, kAudioObjectPropertyName)
	}

	static func uid(of id: AudioDeviceID) -> String? { string(id, kAudioDevicePropertyDeviceUID) }

	static func transport(of id: AudioDeviceID) -> UInt32 {
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal,
			mElement: kAudioObjectPropertyElementMain)
		var value: UInt32 = 0
		var size = UInt32(MemoryLayout<UInt32>.size)
		return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr ? value : 0
	}

	static func isBluetooth(_ id: AudioDeviceID) -> Bool {
		let transport = transport(of: id)
		return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
	}

	static func channels(of id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Int {
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioDevicePropertyStreamConfiguration, mScope: scope,
			mElement: kAudioObjectPropertyElementMain)
		var size: UInt32 = 0
		guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
		let list = UnsafeMutableRawPointer.allocate(
			byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
		defer { list.deallocate() }
		guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, list) == noErr else { return 0 }
		return UnsafeMutableAudioBufferListPointer(list.assumingMemoryBound(to: AudioBufferList.self))
			.reduce(0) { $0 + Int($1.mNumberChannels) }
	}

	private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
		var address = AudioObjectPropertyAddress(
			mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
		var value: Unmanaged<CFString>?
		var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
		guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
		return value.takeRetainedValue() as String
	}
}

/// Which microphone Zen listens with (Settings → Voice). Stored as a string in `Config.microphone`.
enum MicrophoneChoice {
	/// The Mac's own microphone, even with Bluetooth headphones connected (keeps their audio in high quality).
	static let builtIn = "builtin"
}
