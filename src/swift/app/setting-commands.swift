import Foundation

/// Zen's own settings, changed by voice with no AI (FOUNDATION-PLAN §11): "talk slower", "turn on Hey Zen", "be quiet
/// for an hour", "pause for 30 minutes". Only a whole match counts, as with `QuickCommand`. "Use ChatGPT" is the engine
/// switch (`Intent.engineSwitch`), and "be quiet" or "stop talking" alone still stop Zen (`Intent.isStopCommand`).
enum SettingCommand: Equatable {
	enum Pace: Equatable { case slower, faster, usual }

	case pace(Pace)
	/// "Hey Zen" on or off.
	case wake(Bool)
	/// Silent mode on (replies on screen, not spoken): for that many minutes, or until it's turned off (nil).
	case quiet(minutes: Double?)
	/// Silent mode off.
	case talkAgain
	/// Zen's Pause, as in the menu: the talk key ignored and the mic off for that many minutes.
	case pause(minutes: Double)

	// MARK: Hearing one (pure)

	/// The command in what you said, or nil. `isAnswering`: Zen just asked something, so a lone "faster" answers it.
	static func parse(text: String, isAnswering: Bool = false) -> SettingCommand? {
		let said = QuickCommand.core(of: text)
		guard !said.isEmpty else { return nil }
		if let pace = pace(said, isAnswering: isAnswering) { return .pace(pace) }
		if let isOn = wake(said) { return .wake(isOn) }
		if let minutes = capture(said, "(\(quietWords))( for| for the next) (?<d>.+)").flatMap(minutes(in:)) {
			return .quiet(minutes: minutes)
		}
		if QuickCommand.matches(said, quietUntilOff) { return .quiet(minutes: nil) }
		if QuickCommand.matches(said, talkAgainWords) { return .talkAgain }
		if let minutes = capture(said, "(\(pauseWords))( zen| yourself)?( for| for the next) (?<d>.+)").flatMap(
			minutes(in:))
		{
			return .pause(minutes: minutes)
		}
		return nil
	}

	private static func pace(_ said: String, isAnswering: Bool) -> Pace? {
		let more = "( a (bit|little|little bit|tad|lot))?( more)?"
		let them = "(youre|you are) (talking|speaking|going) (too|a bit too|way too|so)"
		// "Slower", "even slower", "a bit faster", "too fast" alone are about Zen's voice, unless Zen just asked something.
		let lone = { (words: String) in isAnswering ? "" : "|\(words)" }
		let little = "(even |much |a (bit|little|little bit|tad|lot) )?"
		let slower = "(talk|speak|go|read)\(more) (slower|more slowly|slowly)|slow (it )?down\(more)|\(them) fast"
		let loneSlower = "\(little)(slower|more slowly)( still)?|(still |way |much )?too fast"
		if QuickCommand.matches(said, slower + lone(loneSlower)) { return .slower }
		let faster =
			"(talk|speak|go|read)\(more) (faster|quicker|more quickly|quickly)|speed (it )?up\(more)|\(them) slow(ly)?"
		let loneFaster = "\(little)(faster|quicker|more quickly)( still)?|(still |way |much )?too slow"
		if QuickCommand.matches(said, faster + lone(loneFaster)) { return .faster }
		let usual =
			"(talk|speak|go)( at)?( your| a| the)? (normal|usual|regular|default) (speed|pace)|(talk|speak) normally|"
			+ "(normal|usual|regular|default) (talking |speaking |voice )?(speed|pace)|"
			+ "back to (your )?(normal|usual|regular) (speed|pace)|reset (your |the )?(voice |talking )?speed"
		return QuickCommand.matches(said, usual) ? .usual : nil
	}

	/// "Hey Zen" as heard: the trailing "Zen" is gone by now (`QuickCommand.core`), and Parakeet often hears "Hey Zan".
	private static let wakeName =
		"(the )?(hey( (zen|zan|san|sen|xen))?|wake word|wake up word|wakeword)( wake word)?( feature)?"

	private static func wake(_ said: String) -> Bool? {
		let on =
			"(turn on|switch on|enable|activate|start|use) \(wakeName)|turn \(wakeName) on|"
			+ "(start )?(listening|listen) for \(wakeName)( again)?"
		if QuickCommand.matches(said, on) { return true }
		let off =
			"(turn off|switch off|disable|deactivate|stop) \(wakeName)|turn \(wakeName) off|"
			+ "(stop|quit) listening for \(wakeName)|dont listen for \(wakeName)|no more \(wakeName)"
		return QuickCommand.matches(said, off) ? false : nil
	}

	/// Being quiet, said with a time: "be quiet for an hour", "silent mode for 30 minutes".
	private static let quietWords =
		"(be|stay|go|keep|remain) (quiet|silent)|quiet( mode)?|silent( mode)?|hush|shush|(stop|no) (talking|speaking)|"
		+ "dont (talk|speak)( out loud)?|(turn on|switch on|enable|use|go into|put on) silent mode|mute yourself"

	/// Being quiet with no time: until it's turned off. Not "be quiet", "quiet" or "stop talking": those stop Zen now.
	private static let quietUntilOff =
		"(go|stay|keep|be|remain) silent|(go|stay|keep|remain) quiet|silent mode( on)?|quiet mode( on)?|"
		+ "(turn on|switch on|enable|use|go into|put on) (silent|quiet) mode|mute yourself|"
		+ "dont (talk|speak) out loud|(stop|no) (talking|speaking) out loud|"
		+ "(\(quietWords)) (until|till|til) (i say so|i tell you( otherwise)?|further notice)"

	private static let talkAgainWords =
		"(you can )?(talk|speak|start talking|start speaking) (again|out loud)|you can (talk|speak)( now)?( again)?|"
		+ "(turn off|switch off|disable|end|exit|leave) (silent|quiet) mode|(silent|quiet) mode off|unmute yourself|"
		+ "(stop being|no more being|no longer be) (quiet|silent)|(talk|speak) to me again"

	private static let pauseWords = "pause|take a break|stop listening|turn off|switch off"

	/// "an hour", "half an hour", "the next 30 minutes", "two hours", "an hour and a half", "90 minutes": in minutes,
	/// at most 12 hours. nil when it isn't a length of time.
	static func minutes(in said: String) -> Double? {
		let words = said.replacingOccurrences(of: "^(the next |another )", with: "", options: .regularExpression)
		if QuickCommand.matches(words, "half an hour|half hour|a half hour") { return 30 }
		if let fuzzy = ["a while": 60.0, "a little while": 30, "a bit": 15, "a little bit": 15][words] { return fuzzy }
		let number = "[0-9]{1,3}|" + numbers.keys.sorted { $0.count > $1.count }.joined(separator: "|")
		let unit = "hours?|hrs?|minutes?|mins?"
		// "the next hour": one, unsaid. "For hours" isn't a time.
		let pattern = "((?<n>\(number))(?<h1> and a half)? )?(?<u>\(unit))(?<h2> and a half)?"
		guard let regex = try? NSRegularExpression(pattern: "^(\(pattern))$"),
			let match = regex.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)),
			let u = Range(match.range(withName: "u"), in: words).map({ String(words[$0]) })
		else { return nil }
		let count: Double?
		if let n = Range(match.range(withName: "n"), in: words).map({ String(words[$0]) }) {
			count = Double(n) ?? numbers[n]
		} else {
			count = u.hasSuffix("s") ? nil : 1
		}
		guard let count else { return nil }
		let isHalf = [match.range(withName: "h1"), match.range(withName: "h2")].contains { $0.location != NSNotFound }
		let minutes = (count + (isHalf ? 0.5 : 0)) * (u.hasPrefix("h") ? 60 : 1)
		guard minutes > 0 else { return nil }
		return min(minutes, 12 * 60)
	}

	private static let numbers: [String: Double] = [
		"a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
		"nine": 9,
		"ten": 10, "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20, "twenty five": 25, "thirty": 30,
		"forty": 40, "forty five": 45, "fifty": 50, "sixty": 60, "ninety": 90, "a couple of": 2, "a couple": 2,
		"a few": 3,
	]

	private static func capture(_ said: String, _ pattern: String) -> String? {
		QuickCommand.capture(said, pattern, name: "d")
	}

	// MARK: Doing it (pure)

	/// The config after it, and what Zen says (or, quiet, shows) back. The controller saves the config, so Settings
	/// shows it too, and does the pause itself.
	func applied(to config: Config, now: Date = Date()) -> (config: Config, reply: String) {
		var changed = config
		switch self {
		case .pace(let pace):
			let speed = VoiceSpeed.clamped(config.textToSpeech.speed)
			switch pace {
			case .slower:
				guard let next = VoiceSpeed.slower(than: speed) else { return (config, "This is as slow as I go.") }
				changed.textToSpeech.speed = next
				return (changed, "Okay, slower.")
			case .faster:
				guard let next = VoiceSpeed.faster(than: speed) else { return (config, "This is as fast as I go.") }
				changed.textToSpeech.speed = next
				return (changed, "Okay, faster.")
			case .usual:
				guard speed != VoiceSpeed.normal else { return (config, "This is my usual pace.") }
				changed.textToSpeech.speed = VoiceSpeed.normal
				return (changed, "Back to my usual pace.")
			}
		case .wake(let isOn):
			guard config.wake.isEnabled != isOn else {
				return (config, isOn ? "Hey Zen's already on." : "Hey Zen's already off.")
			}
			changed.wake.isEnabled = isOn
			changed.wake.hasOffered = true  // no offer card for what you've just turned on or off
			return (changed, isOn ? "Hey Zen's on." : "Hey Zen's off.")
		case .quiet(let minutes):
			changed.isSilentMode = true
			changed.silentModeUntil = minutes.map { now.addingTimeInterval($0 * 60) }
			if let until = changed.silentModeUntil {
				return (changed, "Quiet until \(Self.clock.string(from: until)).")
			}
			let wasOn = config.isSilentMode && config.silentModeUntil == nil
			return (changed, wasOn ? "Silent mode's already on." : "Silent mode's on.")
		case .talkAgain:
			guard config.isSilentMode else { return (config, "Silent mode's already off.") }
			changed.isSilentMode = false
			changed.silentModeUntil = nil
			return (changed, "Okay, I'll talk again.")
		case .pause:
			return (config, "")
		}
	}

	/// What the island shows with the reply.
	var icon: String {
		switch self {
		case .pace: return "gauge.with.dots.needle.50percent"
		case .wake: return "waveform"
		case .quiet: return "speaker.slash.fill"
		case .talkAgain: return "speaker.wave.2.fill"
		case .pause: return "pause"
		}
	}

	private static let clock: DateFormatter = {
		let formatter = DateFormatter()
		formatter.timeStyle = .short
		formatter.dateStyle = .none
		return formatter
	}()
}

/// As the log has it: "pace slower", "wake on", "quiet 60 min", "quiet until turned off", "talk again", "pause 15 min".
extension SettingCommand: CustomStringConvertible {
	var description: String {
		switch self {
		case .pace(let pace): return "pace \(pace)"
		case .wake(let isOn): return isOn ? "wake on" : "wake off"
		case .quiet(let minutes): return minutes.map { "quiet \(Self.label(minutes: $0))" } ?? "quiet until turned off"
		case .talkAgain: return "talk again"
		case .pause(let minutes): return "pause \(Self.label(minutes: minutes))"
		}
	}

	private static func label(minutes: Double) -> String { String(format: "%g min", minutes) }
}
