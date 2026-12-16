import AppKit
import IOKit.ps

/// Mac commands Zen does itself, with no AI: done in a fraction of a second, offline, with nothing spent from your
/// plan ("turn the volume up" took 24 s through ChatGPT). Only an exact match counts; anything else, "play the F1
/// song" or "turn the volume up and message Priya", goes to the engine as before (docs/zen/SPEED-PLAN.md, Phase 6).
enum QuickCommand: Equatable {
	enum Volume: Equatable {
		case up, down, mute, unmute
		case to(Int)
	}
	enum Media: Equatable {
		case play, pause, next, previous
		/// The play/pause key: whichever of the two it isn't doing now.
		case playPause
	}

	case volume(Volume)
	case media(Media)
	case darkMode(Bool)
	/// An app by the name you said, as installed.
	case openApp(name: String, url: URL)
	case openSite(name: String, url: URL)
	case time, date, battery
	case lockScreen

	// MARK: Hearing one (pure)

	/// The command in what you said, or nil. `isAnswering`: Zen just asked something or is still on a request, so "skip"
	/// or "the next one" is for it, not for the music. `isHandsFree`: a wake-word or follow-up turn (not a held ⌥), so
	/// bare media words need a noun ("skip this song", "pause the music"). `findApp` looks an app up by name.
	static func parse(
		text: String, isAnswering: Bool = false, isHandsFree: Bool = false,
		findApp: (String) -> URL? = AppIndex.find(name:)
	) -> QuickCommand? {
		let said = core(of: text)
		guard !said.isEmpty else { return nil }
		if let volume = volume(said) { return .volume(volume) }
		if let media = media(said, isAnswering: isAnswering, isHandsFree: isHandsFree) { return .media(media) }
		if let dark = darkMode(said) { return .darkMode(dark) }
		if matches(said, "(what time is it|whats the time|what is the time|tell me the time)( now| right now)?") {
			return .time
		}
		let date = "(whats|what is) (the date|todays date|the date today|the day today)|what day is it( today)?"
		if matches(said, date) { return .date }
		let battery =
			"((whats|what is|how much is|how much|hows|check) )?(my |the )?battery( level| left| life| percentage)?"
			+ "( do i have( left)?| have i got( left)?| is left| left| at)?"
		if matches(said, battery) {
			return .battery
		}
		if matches(said, "lock (the |my )?(screen|mac|computer|laptop)") { return .lockScreen }
		if let name = capture(said, "(open|launch|start|bring up|switch to) (?<n>.+)", name: "n") {
			let name = name.replacingOccurrences(of: #"^(the |my )"#, with: "", options: .regularExpression)
				.replacingOccurrences(of: #" (app|application)$"#, with: "", options: .regularExpression)
			if let site = sites[name] { return .openSite(name: site.name, url: site.url) }
			if let url = findApp(name) {
				return .openApp(name: url.deletingPathExtension().lastPathComponent, url: url)
			}
		}
		return nil
	}

	/// What you said without the politeness around it: "Zen, can you please turn the volume up a bit?" → "turn the
	/// volume up a bit".
	static func core(of text: String) -> String {
		var said = text.lowercased()
			.replacingOccurrences(of: "’", with: "'")
			.replacingOccurrences(of: "'", with: "")
			.components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted).joined(separator: " ")
			.split(separator: " ").joined(separator: " ")
		let lead =
			#"^((hey|ok|okay|so|um|uh|please|zen|hi|now|and|just|can you|could you|would you|will you|i want you to|"#
			+ #"go ahead and|lets|let us) )+"#
		let trail = #"( (please|thanks|thank you|zen|for me|now|right now|real quick))+$"#
		said = said.replacingOccurrences(of: lead, with: "", options: .regularExpression)
		said = said.replacingOccurrences(of: trail, with: "", options: .regularExpression)
		return said
	}

	private static func volume(_ said: String) -> Volume? {
		let level = "(set |change |put |turn )?(the |my )?volume (to |at )?(?<n>[0-9]{1,3})( percent| %)?"
		if let level = capture(said, level, name: "n") {
			return Int(level).map { .to(min(100, $0)) }
		}
		let up =
			"((turn|crank|bring|put) (the |my )?(volume|sound) up|(turn|crank) up the (volume|sound)|volume up|louder|"
			+ "(increase|raise|boost) (the |my )?(volume|sound))( a (bit|little|little bit|notch|tad))?( more)?|"
			+ "(make it |a bit |a little )?louder( please)?"
		if matches(said, up) { return .up }
		let down =
			"((turn|bring|put) (the |my )?(volume|sound) down|turn down the (volume|sound)|volume down|quieter|"
			+ "(decrease|lower|reduce) (the |my )?(volume|sound))( a (bit|little|little bit|notch|tad))?( more)?|"
			+ "(make it |a bit |a little )?(quieter|softer)"
		if matches(said, down) { return .down }
		if matches(said, "mute( the| my)?( sound| volume| audio| mac| computer)?") { return .mute }
		if matches(said, "unmute( the| my)?( sound| volume| audio| mac| computer)?") { return .unmute }
		return nil
	}

	/// "Pause", "next one" and "skip" alone are for the music when you held ⌥, except as an answer ("Should I skip it?"
	/// "Skip" went to the next song, and the question was never answered) or on a hands-free turn (wake word, follow-up),
	/// where a stray word must not jump a track. "Go back" and "last" alone never are (a page, or a choice).
	private static func media(_ said: String, isAnswering: Bool, isHandsFree: Bool) -> Media? {
		let needsNoun = isAnswering || isHandsFree
		let isNamed = needsNoun ? "" : "?"
		let thing = "( the| my)?( music| song| track| video| playback| media| audio)\(isNamed)"
		if matches(said, "pause\(thing)|stop the music") { return .pause }
		if matches(said, "(resume|play)\(thing)") { return .play }
		if matches(said, "play pause\(thing)") { return .playPause }
		let one = needsNoun ? "( song| track| video)" : "( song| track| one| video)?"
		if matches(said, "(next|skip)( this| the)?\(one)|play the next\(one)") { return .next }
		if matches(said, "previous\(one)|play the previous\(one)|(last|go back( a| one)?) (song|track|video)") {
			return .previous
		}
		return nil
	}

	private static func darkMode(_ said: String) -> Bool? {
		if matches(said, "(turn on|enable|switch to|use|go) dark mode|dark mode( on)?|turn dark mode on") {
			return true
		}
		if matches(
			said,
			"(turn off|disable) dark mode|dark mode off|turn dark mode off|(switch to|use|go) light mode|light mode")
		{
			return false
		}
		return nil
	}

	/// Websites by the name people say.
	static let sites: [String: (name: String, url: URL)] = [
		"youtube": ("YouTube", URL(string: "https://www.youtube.com")!),
		"gmail": ("Gmail", URL(string: "https://mail.google.com")!),
		"google": ("Google", URL(string: "https://www.google.com")!),
		"github": ("GitHub", URL(string: "https://github.com")!),
		"twitter": ("X", URL(string: "https://x.com")!),
		"x": ("X", URL(string: "https://x.com")!),
		"linkedin": ("LinkedIn", URL(string: "https://www.linkedin.com")!),
		"reddit": ("Reddit", URL(string: "https://www.reddit.com")!),
		"netflix": ("Netflix", URL(string: "https://www.netflix.com")!),
		"google calendar": ("Google Calendar", URL(string: "https://calendar.google.com")!),
		"google drive": ("Google Drive", URL(string: "https://drive.google.com")!),
	]

	static func matches(_ said: String, _ pattern: String) -> Bool {
		said.range(of: "^(\(pattern))$", options: .regularExpression) != nil
	}

	/// The named group of a whole-string match.
	static func capture(_ said: String, _ pattern: String, name: String) -> String? {
		guard let regex = try? NSRegularExpression(pattern: "^\(pattern)$"),
			let match = regex.firstMatch(in: said, range: NSRange(said.startIndex..., in: said))
		else { return nil }
		let range = match.range(withName: name)
		guard range.location != NSNotFound, let swiftRange = Range(range, in: said) else { return nil }
		return String(said[swiftRange])
	}

	// MARK: Doing it

	/// What a media command means for players Zen has paused to listen or speak ("Pause media"); true when that's all
	/// there is to do, and no key is pressed. Set by the app; called off the main thread.
	nonisolated(unsafe) static var heldPlayers: ((Media) -> Bool)?

	/// Does it and returns what Zen says back, or nil when it couldn't (the engine then gets the request instead).
	/// `mayBePlaying`: whether something may be playing (`NowPlaying`).
	func run(
		pressing press: (Media) -> Bool = QuickCommand.press(media:),
		mayBePlaying: () -> Bool = NowPlaying.mayBePlaying
	) -> String? {
		switch self {
		case .volume(let change): return Self.setVolume(change)
		case .media(let media):
			if Self.heldPlayers?(media) != true {
				// The key plays what it pauses: with nothing playing, "pause" opened Music and played it.
				if media == .pause, !mayBePlaying() { return "Nothing's playing." }
				guard press(media) else { return nil }
			}
			switch media {
			case .play, .pause, .playPause: return "Done."
			case .next: return "Next one."
			case .previous: return "Going back."
			}
		case .darkMode(let isDark):
			let script =
				"tell application \"System Events\" to tell appearance preferences to set dark mode to \(isDark)"
			guard Self.run(script: script) != nil else { return nil }
			return isDark ? "Dark mode's on." : "Light mode's on."
		case .openApp(let name, let url):
			// Moved or deleted since the apps were listed: "Opening Figma", and nothing opened.
			guard FileManager.default.fileExists(atPath: url.path) else { return nil }
			NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
			return "Opening \(name)."
		case .openSite(let name, let url):
			guard NSWorkspace.shared.open(url) else { return nil }
			return "Opening \(name)."
		case .time:
			let formatter = DateFormatter()
			formatter.timeStyle = .short
			return "It's \(formatter.string(from: Date()))."
		case .date:
			let formatter = DateFormatter()
			formatter.setLocalizedDateFormatFromTemplate("EEEE MMMM d")
			return "It's \(formatter.string(from: Date()))."
		case .battery: return Self.batteryReport()
		case .lockScreen:
			// The system's own shortcut, ⌃⌘Q. Without Accessibility macOS drops it: the Mac you walked away from stayed
			// open, and Zen said nothing.
			guard AXIsProcessTrusted() else { return nil }
			let source = CGEventSource(stateID: .hidSystemState)
			for isDown in [true, false] {
				let event = CGEvent(keyboardEventSource: source, virtualKey: 0x0C, keyDown: isDown)
				event?.flags = [.maskControl, .maskCommand]
				event?.post(tap: .cghidEventTap)
			}
			return ""
		}
	}

	/// What Zen tells the engine afterwards, so the conversation knows.
	func note(said: String, reply: String) -> String { OwnReply.note(said: said, reply: reply) }

	private static func setVolume(_ change: Volume) -> String? {
		let current = Int(run(script: "output volume of (get volume settings)")?.int32Value ?? -1)
		switch change {
		case .mute:
			guard run(script: "set volume with output muted") != nil else { return nil }
			return "Muted."
		case .unmute:
			guard run(script: "set volume without output muted") != nil else { return nil }
			return "Sound's back on."
		case .up, .down, .to:
			guard current >= 0 else { return nil }  // no output that takes a volume (or the script failed)
			let target: Int
			switch change {
			case .up: target = min(100, current + 10)
			case .down: target = max(0, current - 10)
			case .to(let level): target = level
			case .mute, .unmute: target = current
			}
			guard run(script: "set volume output volume \(target) without output muted") != nil else { return nil }
			return "Volume's at \(target)."
		}
	}

	/// Play/pause, next and previous, as the keyboard's media keys send them (any player answers). False: macOS drops
	/// them, without Accessibility ("Done.", and the music played on).
	static func press(media: Media) -> Bool {
		guard AXIsProcessTrusted() else { return false }
		let key: Int
		switch media {
		case .play, .pause, .playPause: key = 16  // NX_KEYTYPE_PLAY
		case .next: key = 17  // NX_KEYTYPE_NEXT
		case .previous: key = 18  // NX_KEYTYPE_PREVIOUS
		}
		for isDown in [true, false] {
			let flags = NSEvent.ModifierFlags(rawValue: isDown ? 0xA00 : 0xB00)
			let data1 = (key << 16) | ((isDown ? 0xA : 0xB) << 8)
			NSEvent.otherEvent(
				with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
				context: nil, subtype: 8, data1: data1, data2: -1)?
				.cgEvent?.post(tap: .cghidEventTap)
		}
		return true
	}

	private static func batteryReport() -> String {
		guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
			let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
			let source = sources.first,
			let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
			let level = description[kIOPSCurrentCapacityKey] as? Int
		else { return "This Mac doesn't have a battery." }
		let isCharging = description[kIOPSIsChargingKey] as? Bool ?? false
		let isPlugged = (description[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
		let state = isCharging ? ", charging" : isPlugged ? ", plugged in" : ""
		return "Battery's at \(level) percent\(state)."
	}

	/// Scripts run one at a time: AppleScript isn't made for two threads at once, and one you said ("louder") could meet
	/// one of a task's (`mac_control`). Never on the main thread: a first script to another app waits for your answer.
	private static let scripts = DispatchQueue(label: "zen.applescript", qos: .userInitiated)

	/// Standard Additions run in Zen itself; anything addressed to another app asks for Automation the first time.
	@discardableResult
	private static func run(script: String) -> NSAppleEventDescriptor? {
		scripts.sync {
			var error: NSDictionary?
			let result = NSAppleScript(source: script)?.executeAndReturnError(&error)
			if let error { Log.info(message: "quick: script failed: \(error)") }
			return error == nil ? result : nil
		}
	}
}

/// Whether anything may be playing, for the play/pause key: it starts something when nothing is.
enum NowPlaying {
	/// Apps that can play on other speakers (AirPlay, Spotify Connect, a cast), where the Mac doesn't hear them.
	static let playElsewhere: Set<String> = [
		"com.apple.Music", "com.apple.TV", "com.apple.podcasts", "com.apple.Safari", "com.apple.QuickTimePlayerX",
		"com.spotify.client", "org.videolan.vlc", "com.colliderli.iina", "com.tidal.desktop", "com.amazon.music",
		"com.deezer.deezer-desktop", "com.qobuz.QobuzDesktop", "com.apple.iBooksX", "com.apple.Home",
	]

	/// Only ever false when that's certain (pure, tested). `isSoundGoingOut`: another app has sound going out, or nil
	/// when that can't be told; `openApps`: the bundle identifiers of the apps that are open.
	static func mayBePlaying(isSoundGoingOut: Bool?, openApps: Set<String>) -> Bool {
		isSoundGoingOut != false || !openApps.isDisjoint(with: playElsewhere)
	}

	/// Off the main thread.
	static func mayBePlaying() -> Bool {
		let openApps = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
		return mayBePlaying(isSoundGoingOut: RecordingApps.isSoundGoingOut(), openApps: openApps)
	}
}

/// What becomes of what Zen did on its own ("louder", small talk) once it's done: it can take a moment, and a first
/// "dark mode" waits for your answer to macOS's question.
enum OwnReply: Equatable {
	/// Zen couldn't: the engine gets the request.
	case askEngine
	case say(String)
	/// In the bar only.
	case show(String)
	/// It would be said to nobody (the Mac is muted): on screen with Turn sound up and Copy instead.
	case muted(String)
	case nothing

	/// `wasStopped`: you said stop, paused Zen or its license ended meanwhile. Nothing is said or asked after that: a
	/// command that then didn't work used to start a request, on a Zen that was paused.
	/// `isFree`: you're not talking to Zen, and it isn't talking to you. `isMuted`: `SoundOutput.isMuted`.
	static func after(
		_ reply: String?, wasStopped: Bool, isFree: Bool, isSilentMode: Bool, isMuted: Bool = false
	) -> OwnReply {
		if wasStopped { return .nothing }
		guard let reply else { return .askEngine }
		if reply.isEmpty { return .nothing }
		if isSilentMode || !isFree { return .show(reply) }
		return isMuted ? .muted(reply) : .say(reply)
	}

	/// What the AI is told after Zen did something itself, so the conversation knows.
	static func note(said: String, reply: String) -> String {
		"[Zen did this on its own, without you: the user said \"\(said)\" and Zen answered \"\(reply)\".]"
	}
}

/// The apps on this Mac by name, read once: "open notes" finds Notes.app.
enum AppIndex {
	private static let folders = [
		"/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
		NSHomeDirectory() + "/Applications",
	]
	private static let index: [String: URL] = {
		var apps: [String: URL] = [:]
		for folder in folders {
			let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
			for name in names where name.hasSuffix(".app") {
				let key = QuickCommand.core(of: String(name.dropLast(4)))
				if apps[key] == nil { apps[key] = URL(fileURLWithPath: folder).appendingPathComponent(name) }
			}
		}
		return apps
	}()

	static func find(name: String) -> URL? {
		let key = QuickCommand.core(of: name)
		if let url = index[key] { return url }
		// "chrome" for Google Chrome, "vs code" is too loose to guess: only a unique word match counts.
		let matches = index.filter { $0.key.split(separator: " ").contains(Substring(key)) }
		return matches.count == 1 ? matches.first?.value : nil
	}

	/// Warms the index off the main thread, so the first "open …" is instant.
	static func prepare() {
		DispatchQueue.global(qos: .utility).async { _ = index.count }
	}
}
