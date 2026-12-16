import AppKit

/// Zen's short sounds (a request going out, "Hey Zen" heard, a task done, dictation ticks). Starting one waits for the
/// Mac's sound output: about 0.1 s when it's been idle, longer while headphones change modes. On the main thread that
/// held up the very request it was for.
enum Chime {
	/// Your request is on its way.
	case sent
	/// "Hey Zen" was heard.
	case awake
	/// Something you asked for earlier is done.
	case done
	/// Subtle start tick for Wispr Flow-style dictation.
	case dictateStart
	/// Subtle confirm tick when dictated text is pasted.
	case dictateDone
	/// Soft cue when you take the pointer back from Zen.
	case yielded

	var soundName: String {
		switch self {
		case .sent, .dictateDone: return "Pop"
		case .awake, .dictateStart, .yielded: return "Tink"
		case .done: return "Glass"
		}
	}

	var rawValue: String { soundName }

	var volume: Float {
		switch self {
		case .yielded: return 0.22
		case .dictateStart: return 0.35
		case .dictateDone: return 0.30
		case .sent: return 0.65
		case .awake, .done: return 1.0
		}
	}

	private static let queue = DispatchQueue(label: "zen.chime", qos: .userInitiated)

	func play(with start: @escaping (Chime) -> Void = Chime.start) {
		Self.queue.async { start(self) }
	}

	/// The sounds are shared and last over a second, most of it silence: one still playing wouldn't start again.
	private static func start(_ chime: Chime) {
		guard let sound = NSSound(named: chime.soundName) else { return }
		if sound.isPlaying { sound.stop() }
		sound.volume = chime.volume
		sound.play()
	}
}
