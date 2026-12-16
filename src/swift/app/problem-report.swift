import Foundation

/// Report a problem (FOUNDATION-PLAN §8): a text file with versions, timings and recent errors, shown to you in full
/// before it goes anywhere, then attached to a draft in your own Mail. What you said and Zen's replies only if you
/// tick it, a screenshot only if you tick it, no audio (Zen keeps none), and no upload service.
///
/// Pure: `text(facts:log:…)` builds it from what `gather` read; tests feed it fixture log lines.
enum ProblemReport {
	static let address = "hello@pixelzen.app"
	static let folder = Constants.zenDirectory.appendingPathComponent("reports")

	/// What's true of this Mac and of Zen as the report is written.
	struct Facts: Equatable {
		/// "1.0.19 (156)".
		var app = ""
		var macOS = ""
		/// "Mac15,6 · Apple M3 Pro · 18 GB memory".
		var mac = ""
		var freeDisk: Int64?
		/// "Claude (Claude Code 2.1.337, signed in)".
		var engines: [String] = []
		/// "Hearing: Parakeet · ready".
		var voice: [String] = []
		/// "Microphone: on".
		var permissions: [String] = []
		/// "Hey Zen: on".
		var settings: [String] = []
	}

	/// How far back the log is read, and how much of it goes in.
	static let logHours: TimeInterval = 48
	static let recentLines = 150
	static let errorLines = 40
	static let turnLines = 20

	static func text(
		facts: Facts, log: [String], includesWords: Bool, hasScreenshot: Bool = false, now: Date = Date(),
		home: String = NSHomeDirectory()
	) -> String {
		let recent = lines(log, since: now.addingTimeInterval(-logHours * 3600))
		var leftOut = 0
		var kept: [String] = []
		for line in recent {
			if let line = self.kept(line: line, includesWords: includesWords, home: home) {
				kept.append(line)
			} else if !isDevNoise(line: line) {
				leftOut += 1
			}
		}
		let errors = kept.filter(isError(line:)).suffix(errorLines)
		let turns = kept.filter { message(of: $0).hasPrefix("turn ") }
		var out: [String] = []
		out.append("PixelZen problem report")
		out.append("Written \(stamp(now)). Read it all before you send it: this is everything that's attached.")
		out.append("")
		out.append("What went wrong (write it in the email): ")
		out.append("")
		out.append("## This Mac")
		out.append("PixelZen \(facts.app)")
		out.append("macOS \(facts.macOS)")
		out.append(facts.mac)
		out.append("Free disk: \(facts.freeDisk.map(Problem.gigabytes) ?? "unknown")")
		out.append("")
		out.append("## Zen")
		out += facts.engines
		out += facts.voice
		out.append("Permissions: " + facts.permissions.joined(separator: " · "))
		out.append("Settings: " + facts.settings.joined(separator: " · "))
		out.append("")
		out.append("## Timings (\(turns.count) turns in the last \(Int(logHours)) hours)")
		out += timings(turns: turns)
		out += turns.suffix(turnLines)
		out.append("")
		out.append("## Recent errors")
		out += errors.isEmpty ? ["None in the last \(Int(logHours)) hours."] : Array(errors)
		out.append("")
		let words =
			includesWords ? "what you said and Zen's replies included" : "what you said and Zen's replies left out"
		out.append("## Recent log (the last \(min(kept.count, recentLines)) lines; \(words))")
		out += kept.suffix(recentLines)
		if leftOut > 0 {
			out.append(
				"(\(leftOut) more line\(leftOut == 1 ? "" : "s") left out: \(includesWords ? "" : "your words, ")other details)"
			)
		}
		out.append("")
		out.append("## Attached")
		out.append("This report\(hasScreenshot ? ", and a screenshot of your screen" : ""). No audio: Zen keeps none.")
		// What it says of the Mac too: a voice model's failure can name a file in your home folder.
		return withoutPersonal(line: out.joined(separator: "\n"), home: home) + "\n"
	}

	// MARK: The log

	/// Lines that carry nothing of what you said, heard or did, kept as they are.
	private static let plainKinds = [
		"state:", "audio:", "brain:", "ducking:", "wake:", "wake mic", "pet:", "tts:", "island:", "dictation:", "echo:",
		"kokoro:", "zen:", "turn ", "parakeet:", "shell:", "silero:", "follow-up:", "skills:", "system:",
		"system audio",
		"listening:", "mcp:", "update:", "update check", "watchdog:", "apple speech:", "stt:", "stt error:", "auth:",
		"esc:", "signer changed:", "permissions:", "license:", "card:", "config:", "launch:", "bar:", "glow:",
		"problem:", "health:", "sent with", "heard another", "reply (error):", "report:", "installed ", "signed in to ",
		"voice:", "speech:", "data folder:", "terminal:", "hotkey:", "shortcut", "control ", "task ", "tasks cut off:",
		"tasks lost", "your turn:", "signed out",
	]
	/// Lines that are what you said, or what Zen said back (or heard from the Mac): only when you tick it.
	private static let wordKinds = [
		"heard [", "heard:", "reply:", "reply (spoken", "reply (handed", "task reply", "early start", "quick:",
		"closer",
		"barge-in:", "pause read:", "apple probe:", "said:",
	]
	/// The tests' and harnesses' own lines: never part of a report.
	private static let devKinds = [
		"dev ", "dev:", "clicktest:", "wakedebug:", "mictest:", "hear test:", "echo test:", "echo lab:", "TEMP",
	]

	/// The line as it goes in the report, or nil when it stays out.
	static func kept(line: String, includesWords: Bool, home: String = NSHomeDirectory()) -> String? {
		let message = message(of: line)
		if devKinds.contains(where: message.hasPrefix) { return nil }
		var line = line
		if wordKinds.contains(where: message.hasPrefix) {
			guard includesWords else { return nil }
		} else if plainKinds.contains(where: message.hasPrefix) {
			if !includesWords { line = withoutWords(line: line) }
		} else {
			return nil  // a kind nobody checked: left out rather than risk your words
		}
		return withoutPersonal(line: line, home: home)
	}

	/// What a plain line may still hold of yours: a task's name (what you asked, in a few words), what a card read out,
	/// or what a control step was given.
	static func withoutWords(line: String) -> String {
		var line = line
		let message = message(of: line)
		// "task t1a2b3 [Book the flight]: running" → "task t1a2b3 […]: running"
		if message.hasPrefix("task ") {
			line = replace(#"^(\[[^\]]*\] task \S+) \[[^\]]*\]"#, in: line, with: "$1 […]")
		}
		// "tasks cut off: said · Zen restarted … [Continue, Not now]" and "your turn: task t1 said · Sign in … [OK]"
		if message.hasPrefix("tasks cut off:") || message.hasPrefix("your turn:") {
			line = replace(#" · .*?( \[[^\]]*\])?$"#, in: line, with: " · …$1")
		}
		if message.hasPrefix("tasks lost") { line = replace(#": .*$"#, in: line, with: ": …") }
		// A control step's reason past its first sentence can name what's on the screen; quoted, what was typed.
		if message.hasPrefix("control ") {
			line = replace(#"^(.*?(failed|refused): [^.]*\.).*$"#, in: line, with: "$1")
			line = replace(#""[^"]*"|“[^”]*”"#, in: line, with: "\"…\"")
		}
		return line
	}

	/// Your home folder as ~, and any email address hidden.
	static func withoutPersonal(line: String, home: String) -> String {
		var line = home.isEmpty ? line : line.replacingOccurrences(of: home, with: "~")
		line = replace(#"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, in: line, with: "…@…", isCaseless: true)
		return line
	}

	static func isDevNoise(line: String) -> Bool {
		let message = message(of: line)
		return devKinds.contains(where: message.hasPrefix)
	}

	/// What Zen logs when something went wrong.
	static func isError(line: String) -> Bool {
		let message = message(of: line)
		if message.hasPrefix("problem:") || message.hasPrefix("reply (error)") || message.hasPrefix("stt error") {
			return true
		}
		return message.range(
			of:
				#"\b(error|failed|fails|couldn't|can't|cannot|not installed|crash(ed)?|exited|stopped \d+ times|stuck|timed out|out of space|no space|1107)\b"#,
			options: [.regularExpression, .caseInsensitive]) != nil
	}

	/// Medians and 90th percentiles of the stages Zen times on each turn, per engine.
	static func timings(turns: [String]) -> [String] {
		var values: [String: [String: [Double]]] = [:]  // engine → stage → seconds
		for line in turns {
			let message = message(of: line)
			guard let open = message.firstIndex(of: "["), let close = message.firstIndex(of: "]") else { continue }
			let engine =
				message[message.index(after: open)..<close].split(separator: "·").first.map {
					$0.trimmingCharacters(in: .whitespaces)
				} ?? "?"
			let stages = message[message.index(after: close)...].drop { $0 == ":" || $0 == " " }
			for stage in stages.components(separatedBy: " · ") {
				let parts = stage.split(separator: " ")
				guard let last = parts.last, let seconds = Double(last), parts.count >= 2 else { continue }
				let name = parts.dropLast().joined(separator: " ")
				values[engine, default: [:]][name, default: []].append(seconds)
			}
		}
		var out: [String] = []
		for engine in values.keys.sorted() {
			guard let stages = values[engine] else { continue }
			let summary = ["first word", "reply", "total"].compactMap { name -> String? in
				guard let all = stages[name], !all.isEmpty else { return nil }
				return "\(name) \(format(percentile(all, 0.5)))/\(format(percentile(all, 0.9))) s"
			}
			if !summary.isEmpty { out.append("\(engine), median/90th: " + summary.joined(separator: " · ")) }
		}
		return out
	}

	static func percentile(_ values: [Double], _ p: Double) -> Double {
		let sorted = values.sorted()
		guard !sorted.isEmpty else { return 0 }
		let index = Int((Double(sorted.count - 1) * p).rounded())
		return sorted[min(sorted.count - 1, max(0, index))]
	}

	/// The lines written since `since` ("[2026-12-05 16:41:20.369] …"); lines without a stamp go with the one before.
	static func lines(_ log: [String], since: Date) -> [String] {
		var out: [String] = []
		var isRecent = false
		for line in log {
			if let date = date(of: line) {
				isRecent = date >= since
				if isRecent { out.append(line) }
			} else if isRecent, !line.isEmpty, let last = out.popLast() {
				out.append(last + " " + line)  // a message that ran over a line break
			}
		}
		return out
	}

	// MARK: Helpers

	private static let stampFormatter: DateFormatter = {
		let formatter = DateFormatter()
		formatter.locale = Locale(identifier: "en_US_POSIX")
		formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
		return formatter
	}()

	static func date(of line: String) -> Date? {
		guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return nil }
		return stampFormatter.date(from: String(line[line.index(after: line.startIndex)..<close]))
	}

	/// The part after the time stamp.
	static func message(of line: String) -> String {
		guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { return line }
		return String(line[line.index(after: close)...]).trimmingCharacters(in: .whitespaces)
	}

	static func stamp(_ date: Date) -> String {
		let formatter = DateFormatter()
		formatter.locale = Locale(identifier: "en_US_POSIX")
		formatter.dateFormat = "yyyy-MM-dd HH:mm"
		return formatter.string(from: date)
	}

	private static func format(_ seconds: Double) -> String { String(format: "%.1f", seconds) }

	private static func replace(_ pattern: String, in text: String, with template: String, isCaseless: Bool = false)
		-> String
	{
		guard
			let regex = try? NSRegularExpression(
				pattern: pattern, options: isCaseless ? [.caseInsensitive] : [])
		else { return text }
		return regex.stringByReplacingMatches(
			in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
	}
}
