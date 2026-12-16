import CoreAudio
import Foundation

/// The Mac's sound, as far as hearing Zen goes (FOUNDATION-PLAN §11). Muted, or turned all the way down, nothing Zen
/// says is heard: its reply stays on screen with Turn sound up and Copy instead of being said to nobody.
enum SoundOutput {
	/// The output Zen speaks through (the Mac's default) is muted or at zero. One that can't tell (no mute or volume of
	/// its own, as HDMI and some USB speakers) counts as heard.
	static var isMuted: Bool {
		#if ZEN_DEV_HOOKS
			if let fakeMuted { return fakeMuted }
		#endif
		guard let device = defaultOutput() else { return false }
		return isSilent(mute: mute(device: device), volume: volume(device: device))
	}

	#if ZEN_DEV_HOOKS
		/// Dev hook `fakeMuted`: a muted Mac for the test scripts, without muting yours. nil: the real one.
		static var fakeMuted: Bool?
	#endif

	/// What an output's mute and volume (0…1; nil when it has none) mean for hearing Zen.
	static func isSilent(mute: Bool?, volume: Float?) -> Bool {
		if mute == true { return true }
		guard let volume else { return false }
		return volume < minimumVolume
	}

	/// Below this the volume is all the way down (the menu bar's lowest step is 1/16).
	static let minimumVolume: Float = 0.01

	/// Turn sound up: the output unmuted, and up to `level` from zero (a volume you turned down but not off stays).
	/// False when the output can't be changed.
	@discardableResult
	static func turnUp(to level: Float = 0.5) -> Bool {
		#if ZEN_DEV_HOOKS
			if fakeMuted == true {
				fakeMuted = false
				return true
			}
		#endif
		guard let device = defaultOutput() else { return false }
		var isDone = true
		if mute(device: device) == true { isDone = set(mute: false, device: device) && isDone }
		if let volume = volume(device: device), volume < minimumVolume {
			isDone = set(volume: level, device: device) && isDone
		}
		return isDone && !isMuted
	}

	// MARK: Core Audio

	/// The whole output first (element 0), else its left and right channels.
	private static let elements: [AudioObjectPropertyElement] = [kAudioObjectPropertyElementMain, 1, 2]

	private static func outputAddress(_ selector: AudioObjectPropertySelector, _ element: AudioObjectPropertyElement)
		-> AudioObjectPropertyAddress
	{
		AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
	}

	private static func defaultOutput() -> AudioDeviceID? {
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal,
			mElement: kAudioObjectPropertyElementMain)
		var device = AudioDeviceID(kAudioObjectUnknown)
		var size = UInt32(MemoryLayout<AudioDeviceID>.size)
		let status = AudioObjectGetPropertyData(
			AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
		return status == noErr && device != kAudioObjectUnknown ? device : nil
	}

	/// Muted: the whole output, or every channel that has a mute. nil when it has none.
	private static func mute(device: AudioDeviceID) -> Bool? {
		let found = elements.compactMap { element -> (AudioObjectPropertyElement, Bool)? in
			var address = outputAddress(kAudioDevicePropertyMute, element)
			var muted: UInt32 = 0
			var size = UInt32(MemoryLayout<UInt32>.size)
			guard AudioObjectHasProperty(device, &address),
				AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted) == noErr
			else { return nil }
			return (element, muted != 0)
		}
		if let main = found.first(where: { $0.0 == kAudioObjectPropertyElementMain }) { return main.1 }
		return found.isEmpty ? nil : found.allSatisfy(\.1)
	}

	/// The whole output's volume, or its loudest channel's. nil when it has none.
	private static func volume(device: AudioDeviceID) -> Float? {
		let found = elements.compactMap { element -> (AudioObjectPropertyElement, Float)? in
			var address = outputAddress(kAudioDevicePropertyVolumeScalar, element)
			var volume: Float32 = 0
			var size = UInt32(MemoryLayout<Float32>.size)
			guard AudioObjectHasProperty(device, &address),
				AudioObjectGetPropertyData(device, &address, 0, nil, &size, &volume) == noErr
			else { return nil }
			return (element, volume)
		}
		if let main = found.first(where: { $0.0 == kAudioObjectPropertyElementMain }) { return main.1 }
		return found.map(\.1).max()
	}

	private static func set(mute: Bool, device: AudioDeviceID) -> Bool {
		var value: UInt32 = mute ? 1 : 0
		return setEach(kAudioDevicePropertyMute, device: device, size: UInt32(MemoryLayout<UInt32>.size), &value)
	}

	private static func set(volume: Float, device: AudioDeviceID) -> Bool {
		var value = Float32(volume)
		return setEach(
			kAudioDevicePropertyVolumeScalar, device: device, size: UInt32(MemoryLayout<Float32>.size), &value)
	}

	/// Sets the whole output's property, or else each channel's that can be set.
	private static func setEach(
		_ selector: AudioObjectPropertySelector, device: AudioDeviceID, size: UInt32, _ value: UnsafeRawPointer
	) -> Bool {
		var isSet = false
		for element in elements {
			var address = outputAddress(selector, element)
			var isSettable: DarwinBoolean = false
			guard AudioObjectHasProperty(device, &address),
				AudioObjectIsPropertySettable(device, &address, &isSettable) == noErr, isSettable.boolValue
			else { continue }
			isSet = AudioObjectSetPropertyData(device, &address, 0, nil, size, value) == noErr || isSet
			if element == kAudioObjectPropertyElementMain, isSet { return true }
		}
		return isSet
	}
}
