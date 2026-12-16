import AppKit
import CoreAudio
import Foundation

/// What happens to other apps' sound while Zen listens or speaks: lower, mute, pause media, or nothing.
///
/// Lowering the Mac's output volume would lower Zen's voice too, so lower and mute tap
/// the audio of every process except Zen's (macOS 14.2+), mute it at the source, and play it back
/// at the chosen level. The tap belongs to this process: if Zen quits or crashes, macOS removes it
/// and the sound is back at full volume, with nothing to restore. Volume keys keep working, since
/// the Mac's own volume still applies on top. Pause media pauses Music, Spotify and VLC and plays
/// them again afterwards.
///
/// The tap also keeps what other apps played for the last few seconds (`played`), so Zen can tell their sound from you
/// (`ComputerSound`). With "pause media" or "nothing", a tap that only follows does that, playing the sound back at full
/// level: one that left it unmuted read only silence (macOS 26.3, 2 Dec 2026).
///
/// Main thread only, apart from the audio callback.
final class AudioDucker {
	/// How long other audio stays down after Zen stops listening or speaking, when nothing else is coming. A reply on its
	/// way keeps it down longer (`setDucked(holdSeconds:)`), rather than pumping it up and back while Zen works.
	static let holdSeconds = 0.8
	/// Headphones whose mic Zen just opened are switching into headset mode: other audio is lowered once their mic has
	/// sent sound for this long (the call link is up), never mid-switch.
	static let headsetSettleSeconds = 0.4
	/// Past this, headphones that never settle are left alone.
	static let headsetWaitSeconds = 8.0

	var behavior = OtherAudioBehavior.lower {
		didSet { if behavior != oldValue, isWanted { switchBehavior() } }
	}
	/// What `lower` goes down to: 0 silences, 1 leaves it alone.
	var level: Float = 0.2 {
		didSet { if isWanted, tap != nil { ramp.target = tapLevel } }
	}

	/// The mic Zen has open, if any.
	var capturingDevice: () -> AudioDeviceID? = { nil }
	/// Since when the open mic has been sending real sound in its current format: nil while it's opening or switching.
	var micLiveSince: () -> Date? = { nil }
	/// Lowering needs System Audio Recording, and it isn't granted: called the first time it's wanted, once a launch.
	var onNeedsPermission: ((SystemAudioAccess.Status) -> Void)?

	/// What other apps played while a tap was up (never Zen's own voice).
	let played = PlayedAudio()
	/// What the tap sent to the speakers (other apps' sound at the level it was lowered to), stamped with when it plays:
	/// what echo cancelling takes out of the mic (`EchoCanceller`).
	let speaker = PlayedAudio(seconds: 8)
	private let ramp = Ramp()
	private var tap: Tap?
	/// Players paused for Zen, to play again afterwards.
	private(set) var pausedPlayers: [MediaPlayer] = []
	private var isPausing = false
	private var isWanted = false
	/// Zen is listening: a tap is up from the listen's first moment, only following other audio until it's lowered (the
	/// island shows a moment later), so echo cancelling knows what the speakers played all along (`LiveEcho`).
	private var isFollowWanted = false
	private var release: DispatchWorkItem?
	private var releaseAt: Date?
	private var outputListener: AudioObjectPropertyListenerBlock?
	/// The output whose rate is watched, and the watch: headphones switching in or out of headset mode change it.
	private var watchedOutput: AudioObjectID?
	private var rateListener: AudioObjectPropertyListenerBlock?
	private var waitingSince: Date?
	private var hasAskedPermission = false

	/// `paused`: players it holds paused already (tests).
	init(paused: [MediaPlayer] = []) {
		pausedPlayers = paused
		// The tap plays through the output that was current when it was made; follow a switch to headphones or a display.
		let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.outputChanged() }
		var address = Self.defaultOutputAddress
		if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener) == 0
		{
			outputListener = listener
		}
		watchOutputRate()
	}

	private var tapLevel: Float { behavior == .mute ? 0 : level }

	/// Whether other audio should be held back now. Letting it go waits `holdSeconds` (by default `holdSeconds`).
	func setDucked(isDucked: Bool, holdSeconds: TimeInterval = AudioDucker.holdSeconds) {
		guard isDucked != isWanted else {
			if isDucked {
				if tap == nil, waitingSince == nil {
					if behavior == .lower || behavior == .mute { apply() } else { follow() }
				}
			} else if releaseAt != nil {
				// Still down: a reply now on its way keeps it down longer; one that isn't coming after all lets it up.
				scheduleRelease(after: holdSeconds)
			}
			return
		}
		isWanted = isDucked
		if isDucked {
			cancelRelease()
			apply()
			return
		}
		scheduleRelease(after: holdSeconds)
	}

	/// Whether what other apps play should be recorded now (Zen is listening), lowered or not. Never asks for System
	/// Audio Recording: lowering does.
	func setFollowing(_ isFollowing: Bool) {
		guard isFollowing != isFollowWanted else { return }
		isFollowWanted = isFollowing
		if isFollowing {
			if tap == nil, waitingSince == nil { follow() }
		} else if !isWanted, let tap, !tap.lowers {
			dropTap(reason: "")
		}
	}

	private func scheduleRelease(after seconds: TimeInterval) {
		cancelRelease()
		let release = DispatchWorkItem { [weak self] in
			self?.releaseAt = nil
			self?.restore()
		}
		self.release = release
		releaseAt = Date().addingTimeInterval(seconds)
		DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: release)
	}

	private func cancelRelease() {
		release?.cancel()
		release = nil
		releaseAt = nil
	}

	private func apply() {
		switch behavior {
		case .lower, .mute:
			ramp.target = tapLevel
			if let tap {
				// One that only followed lowers from here.
				if !tap.lowers { Log.info(message: "ducking: other audio lowered (followed until now)") }
				tap.lowers = true
				return
			}
			guard SystemAudioAccess.status() == .granted else {
				let status = SystemAudioAccess.status()
				Log.info(
					message:
						"ducking: skipped, System Audio Recording isn't granted (\(status == .denied ? "denied" : "not asked yet"))"
				)
				if !hasAskedPermission {
					hasAskedPermission = true
					onNeedsPermission?(status)
				}
				return
			}
			// Headphones whose mic was just opened are switching into headset mode: a playback device built on them
			// mid-switch reconfigured them, and their mic sent only silence (1.0.7). Once their mic has sent sound
			// for a moment, the call link is up and other audio goes down.
			if isHeadsetInCall, !isHeadsetSettled {
				waitForHeadset()
				return
			}
			waitingSince = nil
			tap = Tap.make(
				ramp: ramp, played: played, speaker: speaker, lowers: true,
				note: isHeadsetInCall ? " (headphones in headset mode)" : "")
		case .pauseMedia:
			pauseMedia()
			follow()
		case .nothing:
			follow()
		}
	}

	/// "Pause media" or "nothing": a tap that only follows other audio, so Zen still knows what it plays (`played`). It
	/// plays it back at full level, so nothing sounds different. Never asks for System Audio Recording (lowering does),
	/// and waits for headphones to settle as lowering does.
	private func follow() {
		guard tap == nil, SystemAudioAccess.status() == .granted else { return }
		if isHeadsetInCall, !isHeadsetSettled {
			waitForHeadset()
			return
		}
		waitingSince = nil
		ramp.target = 1
		tap = Tap.make(ramp: ramp, played: played, speaker: speaker, lowers: false, note: "")
	}

	private var isHeadsetSettled: Bool {
		guard let since = micLiveSince() else { return false }
		return Date().timeIntervalSince(since) >= Self.headsetSettleSeconds
	}

	private func waitForHeadset() {
		let now = Date()
		if waitingSince == nil {
			waitingSince = now
			Log.info(message: "ducking: waiting for the headphones' headset mode")
		}
		guard now.timeIntervalSince(waitingSince ?? now) < Self.headsetWaitSeconds else {
			waitingSince = nil
			Log.info(message: "ducking: skipped, the headphones didn't settle in headset mode")
			return
		}
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
			guard let self, self.isWanted || self.isFollowWanted, self.tap == nil, self.waitingSince != nil else {
				return
			}
			if self.isWanted, self.behavior == .lower || self.behavior == .mute { self.apply() } else { self.follow() }
		}
	}

	/// Zen has the mic of the headphones that are also the output open: they're in headset mode while it is.
	private var isHeadsetInCall: Bool {
		guard let input = capturingDevice(), let output = Tap.defaultOutputID() else { return false }
		return Self.isSameHeadset(input: input, output: output, devices: MicrophoneCheck.devices())
	}

	static func isSameHeadset(input: AudioDeviceID, output: AudioDeviceID, devices: [MicrophoneCheck.Device]) -> Bool {
		guard let outputAddress = devices.first(where: { $0.id == output })?.bluetoothAddress,
			let inputAddress = devices.first(where: { $0.id == input })?.bluetoothAddress
		else { return false }
		return outputAddress == inputAddress
	}

	private func restore() {
		waitingSince = nil
		if let tap {
			if tap.lowers { fadeUp() } else if !isFollowWanted { dropTap(reason: "") }
		}
		resumeMedia()
	}

	/// The setting changed mid-conversation: undo what the old choice did, then apply the new one.
	private func switchBehavior() {
		if let tap {
			// One that lowers is faded back up, then only follows on, at full level (`apply` turns one that follows into
			// one that lowers).
			if tap.lowers, behavior != .lower, behavior != .mute { fadeUp() }
		}
		if behavior != .pauseMedia { resumeMedia() }
		apply()
	}

	private func fadeUp() {
		ramp.target = 1
		let remove = DispatchWorkItem { [weak self] in self?.removeWhenRestored() }
		DispatchQueue.main.asyncAfter(deadline: .now() + Double(Ramp.fadeUpSeconds) + 0.1, execute: remove)
	}

	/// Once other audio is back at full level, hands it back to macOS: the switch is then silent.
	private func removeWhenRestored() {
		guard tap != nil, ramp.target >= 1, !isWanted else { return }
		guard ramp.gain >= 0.999 else {
			fadeUp()  // still on its way up (a slow output); look again shortly
			return
		}
		if isFollowWanted, let tap {
			// Back at full level while Zen listens on (a follow-up): it only follows from here.
			Log.info(message: "ducking: other audio restored, still following\(tap.summary)")
			tap.lowers = false
			return
		}
		dropTap(reason: "restored")
	}

	private func dropTap(reason: String) {
		guard let tap else { return }
		Log.info(
			message: tap.lowers
				? "ducking: other audio \(reason)\(tap.summary)"
				: "ducking: stopped following other audio\(tap.summary)")
		self.tap = nil
		played.end()
		speaker.end()
		// Taken down off the main thread: stopping a device on headphones that are switching modes can wait a while.
		DispatchQueue.global(qos: .userInitiated).async { withExtendedLifetime(tap) {} }
	}

	/// The output changed under the tap: another device became the output, or the same headphones switched in or out of
	/// headset mode (a new rate). The tap was built for the old one and goes. Still wanted: lowered again on the new
	/// one (once headphones settle). Not wanted any more (the conversation is over and Zen let go of their mic): other
	/// audio comes back as the headphones do, at full level.
	private func outputChanged() {
		watchOutputRate()
		guard tap != nil || waitingSince != nil else { return }
		dropTap(reason: isWanted ? "back for a moment, the output changed" : "back with the output's change")
		ramp.reset()
		guard isWanted || isFollowWanted, behavior != .pauseMedia || SystemAudioAccess.status() == .granted else {
			return
		}
		// An output that keeps changing (one the tap itself unsettles) is left alone rather than rebuilt in a loop.
		let now = Date()
		rebuilds = rebuilds.filter { now.timeIntervalSince($0) < 10 } + [now]
		guard rebuilds.count <= 4 else {
			Log.info(message: "ducking: skipped, the output keeps changing")
			waitingSince = nil
			return
		}
		waitingSince = nil
		if isWanted { apply() } else { follow() }
	}
	private var rebuilds: [Date] = []

	/// Watches the default output's sample rate: headphones going into or out of headset mode keep their device but
	/// change it.
	private func watchOutputRate() {
		let output = Tap.defaultOutputID()
		guard output != watchedOutput else { return }
		var address = Self.rateAddress
		if let watchedOutput, let rateListener {
			AudioObjectRemovePropertyListenerBlock(watchedOutput, &address, .main, rateListener)
		}
		watchedOutput = nil
		rateListener = nil
		guard let output else { return }
		let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.outputChanged() }
		if AudioObjectAddPropertyListenerBlock(output, &address, .main, listener) == 0 {
			watchedOutput = output
			rateListener = listener
		}
	}

	private static var defaultOutputAddress = AudioObjectPropertyAddress(
		mSelector: kAudioHardwarePropertyDefaultOutputDevice,
		mScope: kAudioObjectPropertyScopeGlobal,
		mElement: kAudioObjectPropertyElementMain)

	private static var rateAddress = AudioObjectPropertyAddress(
		mSelector: kAudioDevicePropertyNominalSampleRate,
		mScope: kAudioObjectPropertyScopeGlobal,
		mElement: kAudioObjectPropertyElementMain)

	// MARK: Pausing media

	private func pauseMedia() {
		guard !isPausing, pausedPlayers.isEmpty else { return }
		let running = MediaPlayer.running()
		guard !running.isEmpty else { return }
		isPausing = true
		Self.players.async {
			let paused = MediaPlayer.pause(players: running)
			DispatchQueue.main.async { [weak self] in
				guard let self else { return }
				self.isPausing = false
				self.pausedPlayers = paused
				if !paused.isEmpty { Log.info(message: "ducking: paused \(paused.map(\.rawValue))") }
				// Zen finished (or the setting changed) while the players were being paused.
				if !self.isWanted || self.behavior != .pauseMedia { self.resumeMedia() }
			}
		}
	}

	private func resumeMedia() {
		guard !pausedPlayers.isEmpty else { return }
		let players = pausedPlayers
		pausedPlayers = []
		Self.players.async { MediaPlayer.resume(players: players) }
		Log.info(message: "ducking: resumed \(players.map(\.rawValue))")
	}

	/// What a media command means for the players paused for Zen. To you they're playing: "pause" leaves them paused,
	/// and "play" has nothing to do. The play/pause key started them, and they were started again after Zen was done
	/// anyway, so "pause the music" left it playing. Returns whether that was all there was to do.
	func take(_ media: QuickCommand.Media) -> Bool {
		guard !pausedPlayers.isEmpty else { return false }
		switch media {
		case .pause, .playPause:
			Log.info(message: "ducking: \(pausedPlayers.map(\.rawValue)) stay paused (asked)")
			pausedPlayers = []
			return true
		case .play: return true
		case .next, .previous: return false
		}
	}

	#if ZEN_DEV_HOOKS
		/// Dev-only (echo tests): a tap up for `seconds`, other apps at `level` (1: as they are), whatever Zen does.
		func holdForTest(level: Float, seconds: Double) {
			guard tap == nil, SystemAudioAccess.status() == .granted else {
				return Log.info(message: "echo test: no tap (one is up already, or no System Audio Recording)")
			}
			ramp.target = level
			tap = Tap.make(ramp: ramp, played: played, speaker: speaker, lowers: level < 1, note: " (test)")
			DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
				guard let self, !self.isWanted, self.tap != nil else { return }
				self.restore()
			}
		}
	#endif

	/// Zen is quitting: players paused for it play again (it used to leave them paused).
	func quit() {
		guard !pausedPlayers.isEmpty else { return }
		MediaPlayer.resume(players: pausedPlayers, waits: false)
		pausedPlayers = []
	}

	/// Players are paused and started again one after the other, in the order it was asked.
	private static let players = DispatchQueue(label: "zen.media-players", qos: .userInitiated)

	// MARK: Gain

	/// The level the audio callback applies, eased from where it was to `target`. `target` is set
	/// from the main thread; everything else belongs to the audio thread.
	final class Ramp: @unchecked Sendable {
		/// Down in a breath, so your first word and Zen's aren't fighting the music; gently back up.
		static let fadeDownSeconds: Float = 0.3
		static let fadeUpSeconds: Float = 1.2

		var target: Float = 1
		private(set) var gain: Float = 1
		private var from: Float = 1
		private var to: Float = 1
		private var progress: Float = 1
		/// The loudest other audio the tap has had since it was made (0...1), for the log.
		var loudest: Float = 0

		/// A new tap starts from full level, as macOS plays everything until it's tapped.
		func reset() {
			gain = 1
			from = 1
			to = 1
			progress = 1
			loudest = 0
		}

		/// The gain for each of `frames` frames, written to `gains`.
		func advance(frames: Int, sampleRate: Float, gains: UnsafeMutablePointer<Float>) {
			let target = self.target
			if target != to {
				from = gain
				to = target
				progress = 0
			}
			let seconds = to < from ? Self.fadeDownSeconds : Self.fadeUpSeconds
			let step = 1 / (seconds * max(sampleRate, 1))
			for frame in 0..<frames {
				if progress < 1 {
					progress = min(progress + step, 1)
					let eased = progress * progress * (3 - 2 * progress)
					gain = from + (to - from) * eased
				} else {
					gain = to
				}
				gains[frame] = gain
			}
		}
	}

	// MARK: The tap

	/// A tap of every process but Zen, muted at the source, and a private device that plays it
	/// back through the current output. Deinit takes both down.
	private final class Tap {
		private var tapID = AudioObjectID(kAudioObjectUnknown)
		private var deviceID = AudioObjectID(kAudioObjectUnknown)
		private var procID: AudioDeviceIOProcID?

		private var ramp: Ramp?
		private let madeAt = Date()
		/// Lowers other audio, or only follows it (played back at full level). Either way it's muted at the source and
		/// played back at the ramp's gain. Main thread.
		var lowers: Bool

		private init(lowers: Bool) { self.lowers = lowers }

		/// Without System Audio Recording a tap reads silence while still muting everything else: check first.
		static func make(ramp: Ramp, played: PlayedAudio, speaker: PlayedAudio, lowers: Bool, note: String) -> Tap? {
			guard #available(macOS 14.2, *) else { return nil }
			ramp.loudest = 0
			let tap = Tap(lowers: lowers)
			if let error = tap.start(ramp: ramp, played: played, speaker: speaker) {
				Log.info(message: "ducking: couldn't \(lowers ? "lower" : "follow") other audio: \(error)")
				return nil
			}
			tap.ramp = ramp
			Log.info(
				message: lowers
					? "ducking: other audio lowered\(note)" : "ducking: following other audio (left as it is)")
			return tap
		}

		/// How long it was down, and how loud the other audio it lowered was.
		var summary: String {
			let seconds = String(format: "%.1f", Date().timeIntervalSince(madeAt))
			let loudest = ramp?.loudest ?? 0
			let level = loudest > 0 ? String(format: ", loudest %.0f dB", 20 * log10(loudest)) : ", nothing playing"
			return " (after \(seconds) s\(level))"
		}

		@available(macOS 14.2, *)
		private func start(ramp: Ramp, played: PlayedAudio, speaker: PlayedAudio) -> String? {
			guard let zen = Self.processObject(pid: getpid()) else { return "Zen isn't known to Core Audio yet" }
			guard let output = Self.defaultOutput(), let outputUID = Self.uid(device: output) else {
				return "no output device"
			}
			guard Self.isFloatOutput(device: output) else { return "the output doesn't take float samples" }

			let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [zen])
			description.uuid = UUID()
			description.isPrivate = true
			// Muted only while this tap is read: if playback stops, the sound goes back to normal.
			description.muteBehavior = .mutedWhenTapped
			guard AudioHardwareCreateProcessTap(description, &tapID) == 0 else { return "creating the tap failed" }

			let aggregate: [String: Any] = [
				kAudioAggregateDeviceNameKey: "Zen Ducking",
				kAudioAggregateDeviceUIDKey: "com.pixelzen.app.ducking.\(UUID().uuidString)",
				kAudioAggregateDeviceMainSubDeviceKey: outputUID,
				kAudioAggregateDeviceIsPrivateKey: true,
				kAudioAggregateDeviceIsStackedKey: false,
				kAudioAggregateDeviceTapAutoStartKey: true,
				kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
				kAudioAggregateDeviceTapListKey: [
					[kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: description.uuid.uuidString]
				],
			]
			guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID) == 0 else {
				return "creating the playback device failed"
			}

			// The aggregate's inputs list the output device's own inputs (if any) before the tap's.
			let skippedInputs = Self.bufferCount(device: output, scope: kAudioObjectPropertyScopeInput)
			let sampleRate = Float(Self.sampleRate(device: deviceID))
			played.begin(sampleRate: Double(sampleRate))
			speaker.begin(sampleRate: Double(sampleRate))
			let gains = UnsafeMutablePointer<Float>.allocate(capacity: 16_384)
			let status = AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, nil) {
				_, input, inputTime, output, outputTime in
				let isTimed = inputTime.pointee.mFlags.contains(.hostTimeValid)
				let isOutputTimed = outputTime.pointee.mFlags.contains(.hostTimeValid)
				Self.render(
					input: UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)),
					output: UnsafeMutableAudioBufferListPointer(output),
					skippedInputs: skippedInputs, ramp: ramp, sampleRate: sampleRate, gains: gains, played: played,
					speaker: speaker, hostTime: isTimed ? inputTime.pointee.mHostTime : nil,
					outputHostTime: isOutputTimed ? outputTime.pointee.mHostTime : nil)
			}
			// The callback (and with it `gains`) lives as long as the device; it's freed with the tap.
			self.gains = gains
			guard status == 0, let procID else { return "creating the playback callback failed" }
			guard AudioDeviceStart(deviceID, procID) == 0 else { return "starting playback failed" }
			return nil
		}

		private var gains: UnsafeMutablePointer<Float>?

		deinit {
			if let procID {
				AudioDeviceStop(deviceID, procID)
				AudioDeviceDestroyIOProcID(deviceID, procID)
			}
			if deviceID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(deviceID) }
			if #available(macOS 14.2, *), tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
			gains?.deallocate()
		}

		/// Keeps the tapped audio (stereo) in `played`, and copies it to the output at the ramp's gain. On the audio
		/// thread: no locks, no allocation.
		private static func render(
			input: UnsafeMutableAudioBufferListPointer, output: UnsafeMutableAudioBufferListPointer,
			skippedInputs: Int, ramp: Ramp, sampleRate: Float, gains: UnsafeMutablePointer<Float>, played: PlayedAudio,
			speaker: PlayedAudio, hostTime: UInt64?, outputHostTime: UInt64?
		) {
			for buffer in output {
				if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
			}
			// The tap's stereo comes as one interleaved buffer or as one buffer per channel.
			guard input.count > skippedInputs, input[skippedInputs].mData != nil else { return }
			func source(channel: Int) -> (samples: UnsafeMutablePointer<Float>, stride: Int, frames: Int)? {
				var first = 0
				for index in skippedInputs..<input.count {
					let buffer = input[index]
					let channels = max(Int(buffer.mNumberChannels), 1)
					if channel < first + channels, let data = buffer.mData {
						let samples = data.assumingMemoryBound(to: Float.self) + (channel - first)
						return (samples, channels, Int(buffer.mDataByteSize) / (4 * channels))
					}
					first += channels
				}
				return nil
			}
			guard let left = source(channel: 0) else { return }
			let right = source(channel: 1) ?? left

			played.write(
				left: left.samples, leftStride: left.stride, right: right.samples, rightStride: right.stride,
				frames: min(left.frames, right.frames), hostTime: hostTime)
			var frames = min(left.frames, right.frames, 16_384)
			for buffer in output {
				let channels = max(Int(buffer.mNumberChannels), 1)
				frames = min(frames, Int(buffer.mDataByteSize) / (4 * channels))
			}
			ramp.advance(frames: frames, sampleRate: sampleRate, gains: gains)
			// What goes to the speakers, from when it plays.
			speaker.write(
				left: left.samples, leftStride: left.stride, right: right.samples, rightStride: right.stride,
				frames: frames, hostTime: outputHostTime, gains: gains)
			var peak = ramp.loudest
			for frame in stride(from: 0, to: frames, by: 4) { peak = max(peak, abs(left.samples[frame * left.stride])) }
			ramp.loudest = peak

			// Left and right go to the output's first two channels, whichever buffers hold them.
			var channel = 0
			for buffer in output {
				guard let data = buffer.mData else { continue }
				let channels = max(Int(buffer.mNumberChannels), 1)
				let target = data.assumingMemoryBound(to: Float.self)
				for offset in 0..<channels where channel + offset < 2 {
					let from = channel + offset == 0 ? left : right
					for frame in 0..<frames {
						target[frame * channels + offset] = from.samples[frame * from.stride] * gains[frame]
					}
				}
				channel += channels
				if channel >= 2 { break }
			}
		}

		// MARK: Core Audio lookups

		private static func read<T>(object: AudioObjectID, address: AudioObjectPropertyAddress, initial: T) -> T? {
			var address = address
			var value = initial
			var size = UInt32(MemoryLayout<T>.size)
			return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == 0 ? value : nil
		}

		static func defaultOutputID() -> AudioObjectID? { defaultOutput() }

		private static func defaultOutput() -> AudioObjectID? {
			read(
				object: AudioObjectID(kAudioObjectSystemObject), address: AudioDucker.defaultOutputAddress,
				initial: AudioObjectID(0)
			)
			.flatMap { $0 == kAudioObjectUnknown ? nil : $0 }
		}

		private static func processObject(pid: pid_t) -> AudioObjectID? {
			var address = AudioObjectPropertyAddress(
				mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
				mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
			var pid = pid
			var object = AudioObjectID(kAudioObjectUnknown)
			var size = UInt32(MemoryLayout<AudioObjectID>.size)
			let status = AudioObjectGetPropertyData(
				AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size,
				&object)
			return status == 0 && object != kAudioObjectUnknown ? object : nil
		}

		private static func uid(device: AudioObjectID) -> String? {
			let address = AudioObjectPropertyAddress(
				mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal,
				mElement: kAudioObjectPropertyElementMain)
			return read(object: device, address: address, initial: "" as CFString).map { $0 as String }
		}

		private static func sampleRate(device: AudioObjectID) -> Double {
			let address = AudioObjectPropertyAddress(
				mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal,
				mElement: kAudioObjectPropertyElementMain)
			return read(object: device, address: address, initial: Float64(48_000)) ?? 48_000
		}

		private static func bufferCount(device: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
			var address = AudioObjectPropertyAddress(
				mSelector: kAudioDevicePropertyStreamConfiguration, mScope: scope,
				mElement: kAudioObjectPropertyElementMain)
			var size: UInt32 = 0
			guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == 0, size > 0 else { return 0 }
			let list = AudioBufferList.allocate(maximumBuffers: Int(size) / MemoryLayout<AudioBuffer>.size + 1)
			defer { free(list.unsafeMutablePointer) }
			guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, list.unsafeMutablePointer) == 0 else {
				return 0
			}
			return list.count
		}

		/// The callback writes 32-bit floats, which is what every current Mac output takes.
		private static func isFloatOutput(device: AudioObjectID) -> Bool {
			var address = AudioObjectPropertyAddress(
				mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput,
				mElement: kAudioObjectPropertyElementMain)
			var size: UInt32 = 0
			guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == 0, size > 0 else { return false }
			var streams = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
			guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &streams) == 0 else { return false }
			let formatAddress = AudioObjectPropertyAddress(
				mSelector: kAudioStreamPropertyVirtualFormat, mScope: kAudioObjectPropertyScopeGlobal,
				mElement: kAudioObjectPropertyElementMain)
			return streams.allSatisfy { stream in
				guard let format = read(object: stream, address: formatAddress, initial: AudioStreamBasicDescription())
				else { return false }
				return format.mFormatID == kAudioFormatLinearPCM && format.mBitsPerChannel == 32
					&& format.mFormatFlags & kAudioFormatFlagIsFloat != 0
			}
		}
	}
}

/// The players Zen pauses: the ones that answer AppleScript's play and pause.
enum MediaPlayer: String, CaseIterable {
	case music = "Music"
	case spotify = "Spotify"
	case vlc = "VLC"

	private var bundleID: String {
		switch self {
		case .music: return "com.apple.Music"
		case .spotify: return "com.spotify.client"
		case .vlc: return "org.videolan.vlc"
		}
	}

	/// Only running players are asked: a script that names a closed one would launch it.
	static func running() -> [MediaPlayer] {
		let ids = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
		return allCases.filter { ids.contains($0.bundleID) }
	}

	/// Pauses those that are playing; returns them. Blocks on AppleScript, so not on the main thread.
	static func pause(players: [MediaPlayer]) -> [MediaPlayer] {
		let script = players.map { player in
			let playing = player == .vlc ? "playing" : "player state is playing"
			return """
				try
				  if application "\(player.rawValue)" is running then
				    tell application "\(player.rawValue)"
				      if \(playing) then
				        pause
				        set end of pausedPlayers to "\(player.rawValue)"
				      end if
				    end tell
				  end if
				end try
				"""
		}
		let output = run(script: "set pausedPlayers to {}\n" + script.joined() + "return pausedPlayers")
		return output.split(separator: ",").compactMap {
			MediaPlayer(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines))
		}
	}

	/// `waits`: until they've been told (not when quitting: the script carries on without Zen).
	static func resume(players: [MediaPlayer], waits: Bool = true) {
		let running = Set(Self.running())
		let script = players.filter(running.contains).map { player in
			"try\n  if application \"\(player.rawValue)\" is running then tell application \"\(player.rawValue)\" to play\nend try"
		}
		if !script.isEmpty { _ = run(script: script.joined(separator: "\n"), waits: waits) }
	}

	private static func run(script: String, waits: Bool = true) -> String {
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
		process.arguments = ["-e", script]
		let pipe = Pipe()
		process.standardOutput = waits ? pipe : FileHandle.nullDevice
		process.standardError = FileHandle.nullDevice
		do { try process.run() } catch { return "" }
		guard waits else { return "" }
		let data = pipe.fileHandleForReading.readDataToEndOfFile()
		process.waitUntilExit()
		return String(data: data, encoding: .utf8) ?? ""
	}
}
