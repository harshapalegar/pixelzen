import AVFoundation

/// Dev aid: `PixelZen --route-test "<text>" release[@seconds]|flap|hold` checks that Zen finishes a reply when the sound output
/// changes under it (docs/zen/CUT-OFF-PLAN.md, round 2). Run it with Bluetooth headphones as the Mac's mic and output.
///
/// It opens the default mic first, as a lid-closed turn does (the headset goes into call mode), lets the headset
/// settle, warms the speaker up on that output, then speaks `text` through Zen's own `Speaker`:
/// - `release`: lets go of the mic as the reply starts, as 1.0.14 did once listening while speaking was off. The
///   headset switches back to music mode mid-reply, and the output changes under the speaker. `release@6`: 6 s in.
/// - `flap`: lets go as the reply starts and opens the mic again 4 s in: the output changes twice.
/// - `hold`: keeps the mic open until the reply ends, as the app does now.
///
/// It prints how long the reply took and how many seconds of it were actually heard (the speaker's output level),
/// next to the length of its audio (the speaker's own `tts:` line). A reply cut short has far fewer.
enum RouteTest {
	static func run(text: String, mode: String) {
		Task { @MainActor in
			do {
				try await KokoroEngine.shared.prepare()
				let config = try Config.decoded(data: Data("{}".utf8))
				start(text: text, changes: changes(mode: mode), config: config)
			} catch {
				print("route test: \(error)")
				exit(1)
			}
		}
	}

	@MainActor
	/// When the mic is let go (false) or opened again (true), in seconds into the reply.
	private static func changes(mode: String) -> [(Double, Bool)] {
		switch mode {
		case "hold": return []
		case "flap": return [(0, false), (4, true)]
		default:
			// "release", or "release@6": 6 s into the reply.
			let at = mode.split(separator: "@").dropFirst().first.flatMap { Double($0) } ?? 0
			return [(at, false)]
		}
	}

	/// Prints the output's progress every quarter second (`ZEN_ROUTE_TRACE=1`).
	private static let isTraced = ProcessInfo.processInfo.environment["ZEN_ROUTE_TRACE"] == "1"
	/// How long the headset gets to go into call mode before the reply (`ZEN_ROUTE_SETTLE`, seconds).
	private static let settleSeconds = Double(ProcessInfo.processInfo.environment["ZEN_ROUTE_SETTLE"] ?? "") ?? 3
	/// Kept for the whole run, as the app keeps its own: an engine torn down while a headset changes mode can hold the
	/// main thread for a long while (seen with the WH-1000XM5).
	nonisolated(unsafe) private static var speaker: Speaker?

	private static func start(text: String, changes: [(Double, Bool)], config: Config) {
		let audio = AudioCapture()
		do {
			try audio.start()
		} catch {
			print("route test: no mic (\(error))")
			exit(1)
		}
		print("mic: \(audio.inputName ?? "?")\(audio.isBluetoothInput ? " (Bluetooth)" : "")")
		let speaker = Speaker()
		Self.speaker = speaker
		// A Bluetooth headset takes a second or two to go into call mode.
		DispatchQueue.main.asyncAfter(deadline: .now() + settleSeconds) {
			speaker.warmUp()
			DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
				let started = Date()
				// One mark per quarter second: "#" while the speaker puts out sound, "." while it's quiet. Sound is the
				// output rendering (its render count moving) with the voice's level up.
				var timeline = ""
				var ticks = 0
				var loudest: Float = 0
				var lastRenders = speaker.renders
				var lastState = ""
				// Not on the main thread: asking the engine can wait on it while the headset changes mode, and a wait there
				// held up the mic's changes and the reply's end, which is what's being measured.
				let queue = DispatchQueue(label: "zen.route-test", qos: .userInteractive)
				let meter = DispatchSource.makeTimerSource(queue: queue)
				meter.schedule(deadline: .now(), repeating: 0.05)
				meter.setEventHandler {
					let state = speaker.outputState
					if state != lastState {
						lastState = state
						print(String(format: "%5.2f s: %@", Date().timeIntervalSince(started), state))
					}
					loudest = max(loudest, speaker.level)
					ticks += 1
					guard ticks == 5 else { return }
					if isTraced {
						print(
							String(
								format: "%5.2f s: renders %d, player at %.2f s, level %.3f",
								Date().timeIntervalSince(started),
								speaker.renders, speaker.playerSeconds, speaker.level))
					}
					timeline += speaker.renders != lastRenders && loudest > 0.02 ? "#" : "."
					lastRenders = speaker.renders
					ticks = 0
					loudest = 0
				}
				meter.resume()
				speaker.speak(text: text, config: config) {
					let seconds = Date().timeIntervalSince(started)
					meter.cancel()
					queue.async {
						let heard = Double(timeline.filter { $0 == "#" }.count) / 4
						print(String(format: "reply took %.1f s, with sound for %.1f s", seconds, heard))
						print("sound: \(timeline)")
						fflush(stdout)
						exit(0)
					}
				}
				for (seconds, isOpen) in changes {
					DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
						if isOpen { try? audio.start() } else { audio.stop() }
						print(
							String(
								format: "%5.2f s: mic %@", Date().timeIntervalSince(started),
								isOpen ? "opened" : "released"))
					}
				}
			}
		}
	}
}
