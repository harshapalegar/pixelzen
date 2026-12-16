import Foundation

/// Where one spoken request's time went, from the moment you stopped talking to Zen's first sound. Logged as one
/// line per turn (`turn 7 [chatgpt · follow-up]: …`), which `Scripts/latency-report.sh` turns into p50 / p90.
struct TurnTiming {
	enum Mark: String, CaseIterable {
		/// You stopped talking: the key came up, or (hands-free) the last speech Zen heard.
		case spoke
		/// Zen decided the turn was over and finished transcribing from here.
		case ended
		case transcribed
		case sent
		/// The engine took the request.
		case started
		/// The model began writing.
		case firstText
		/// The first finished sentence arrived (only when the reply streamed).
		case firstSentence
		case reply
		case firstSound
	}

	let seq: Int
	let engine: String
	let mode: String
	private(set) var marks: [Mark: Date] = [:]
	/// The engine's steps (tool calls), and how many of them were screenshots: what a turn cost in images. A
	/// computer_batch that ends in one isn't counted (it doesn't say).
	private(set) var steps = 0
	private(set) var screenshots = 0
	/// How long the note on what was on screen that went with the request was, in characters (FOUNDATION-PLAN §10).
	var screenNote: Int?

	init(seq: Int, engine: String, mode: String) {
		self.seq = seq
		self.engine = engine
		self.mode = mode
	}

	/// Records the first time a mark is reached; later ones are ignored.
	mutating func mark(_ mark: Mark, at date: Date = Date()) {
		if marks[mark] == nil { marks[mark] = date }
	}

	/// A step the engine took for this turn.
	mutating func noteTool(_ name: String) {
		steps += 1
		if Self.isScreenshot(tool: name) { screenshots += 1 }
	}

	/// The tools that send the engine a picture of the screen (Claude's names start "mcp__zen__"; ChatGPT's don't).
	static func isScreenshot(tool: String) -> Bool {
		["screenshot", "zoom", "look_at_screen", "front_window"].contains(
			tool.replacingOccurrences(of: "mcp__zen__", with: ""))
	}

	private func seconds(_ from: Mark, _ to: Mark) -> Double? {
		guard let start = marks[from], let end = marks[to] else { return nil }
		return end.timeIntervalSince(start)
	}

	/// One line for the log: each stage's own duration, then the total from speech end to first sound.
	var summary: String {
		let stages: [(String, Double?)] = [
			("pause", seconds(.spoke, .ended)),
			("stt", seconds(.ended, .transcribed)),
			("send", seconds(.transcribed, .sent)),
			("engine", seconds(.sent, .started)),
			("first word", seconds(.started, .firstText)),
			("first sentence", seconds(.firstText, .firstSentence)),
			("reply", seconds(.sent, .reply)),
			("voice", seconds(marks[.firstSentence] != nil ? .firstSentence : .reply, .firstSound)),
			("total", seconds(.spoke, .firstSound) ?? seconds(.spoke, .reply)),
		]
		let parts = stages.compactMap { name, value in value.map { "\(name) \(String(format: "%.2f", $0))" } }
		let note = screenNote.map { " · note \($0)" } ?? ""
		let counts = steps > 0 ? " · steps \(steps) · screenshots \(screenshots)" : ""
		return "turn \(seq) [\(engine) · \(mode)]: " + parts.joined(separator: " · ") + note + counts
	}
}
