import Foundation

/// Screen target a confirm card aims at (H2): a listed control number or a screenshot click point.
enum ConfirmTarget: Equatable, Sendable {
	case element(Int)
	case coordinate(x: Double, y: Double)
}

/// Runs the bundled brain (Claude Agent SDK) and exchanges JSON lines with it.
/// The protocol mirrors brain/src/protocol.ts.
final class BrainBridge {
	/// `job` is set when the event comes from a background job rather than the conversation.
	enum Event {
		case ready
		case tool(name: String, summary: String, job: String?)
		/// `isDelegated`: the thread's turn only handed the request to a task, so the reply is an acknowledgement.
		/// `unspoken`: set when `speak` sentences went out for it: the part of `text` they didn't cover.
		/// `seq`: the request it answers (the latest, if it answers several); nil answers nothing asked.
		case result(text: String, isError: Bool, job: String?, isDelegated: Bool, unspoken: String?, seq: Int?)
		/// The brain can't run, or stopped: what it was asked isn't answered. `isRestarting`: it's being started again.
		case problem(text: String, isRestarting: Bool)
		/// The engine's command-line tool (Claude Code, Codex) isn't on this Mac: what it was asked isn't answered.
		case engineMissing(EngineID)
		/// The engine took request `seq`, and (`firstText`) began writing its reply.
		case started(seq: Int)
		case firstText(seq: Int)
		/// A finished sentence of request `seq`'s reply, to say while the rest is written.
		case speak(text: String, seq: Int)
		/// The turn stopped by an interrupt has ended; it carries no answer.
		case interrupted
		/// The conversation has nothing left to do, as of request number `seq`.
		case idle(seq: Int)
		/// The brain wants the Mac operated (a click, a screenshot…); answer with `controlResult`. `job`: for a task.
		case control(id: String, action: ControlAction, job: String?)
		case confirm(id: String, question: String, detail: String, target: ConfirmTarget? = nil, job: String? = nil)
		case confirmEnded(id: String)
		/// A task waits for you to do something only you can (FOUNDATION-PLAN §6), or still does (`isReminder`).
		case yourTurn(YourTurnCard)
		/// It doesn't any more: you pressed Done or answered it, it was stopped, or an hour went by.
		case yourTurnEnded(id: String, job: String, reason: String)
		/// How the MCP servers are doing (sent as they connect, when mcp.json changes, or on request).
		case mcpStatus(MCPStatusReport)
		case screen(reason: String, job: String?)
		/// A task started, was messaged, waits for you, finished, stopped or was cut off. `step`: the steps it has done
		/// (nil from an older brain); `steps`, for a cut-off one, the latest of them, which its card lists. `engine`: the
		/// one it runs on (`EngineID`'s raw value, or a newer PixelZen's), which alone can carry it on. `isCarriedOn`: you
		/// told it to go on, so it may use the screen again if you had taken the mouse back from it.
		case task(
			job: String, name: String, status: TaskStatus, step: Int?, steps: [TaskStep], engine: String,
			isCarriedOn: Bool = false)
		/// The skills Zen can use (the user's Claude Code skills, plugins' and projects').
		case skills([Skill])
		/// An MCP server's sign-in page was opened in the browser (`url`), or couldn't be (`error`).
		case mcpSignIn(name: String, url: String?, error: String?)
		/// The sign-in ended: the server's status now (connected, failed, needs-auth when it timed out…).
		case mcpSignInDone(name: String, status: String)
		/// The brain process restarted: running tasks were lost.
		case restarted
	}

	/// A step a task had done: the tool and what with, as its activity line showed it.
	struct TaskStep: Decodable, Equatable {
		let tool: String
		let summary: String
	}

	struct Skill: Decodable, Equatable, Identifiable {
		let name: String
		let description: String
		let argumentHint: String?
		var id: String { name }
	}

	/// Where a task is: it runs on its own, and can be messaged again once it's done. The brain saves it on every change
	/// (tasks.jsonl). `unknown`: a task from before states were saved, or a state this version doesn't know.
	enum TaskStatus: String, Decodable {
		case queued, running, waiting, paused, interrupted, stopped, failed, done, unknown

		/// A value from a newer brain is `.unknown`: it used to fail the whole event, and the task was never shown.
		init(from decoder: Decoder) throws {
			self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
		}

		/// It ended, one way or another: done, failed, stopped, interrupted, or nobody knows.
		var isFinished: Bool {
			switch self {
			case .queued, .running, .waiting, .paused: return false
			case .interrupted, .stopped, .failed, .done, .unknown: return true
			}
		}

		/// A brain has to be running it: when the brain stops, it's cut off (paused isn't, nor a finished one).
		var needsTheBrain: Bool { self == .queued || self == .running || self == .waiting }
	}

	/// The settings the brain reads at startup; changing any of them restarts it.
	private struct LaunchSettings: Equatable {
		let workingDirectory: String
		let claudeModel: ClaudeModel
		let claudeEffort: ClaudeEffort
		let isChromeEnabled: Bool
		let screenAccess: ScreenAccess
		let engine: EngineID
		let codexModel: String
		let codexEffort: String
		let trust: TrustSettings

		init(config: Config) {
			engine = config.engine
			codexModel = config.codexModel
			codexEffort = config.codexEffort
			trust = config.trust
			workingDirectory = config.workingDirectory ?? Constants.workspaceDirectory.path
			claudeModel = config.claudeModel
			claudeEffort = config.claudeEffort
			isChromeEnabled = config.isChromeEnabled
			screenAccess = config.screenAccess
		}

		func environment(claude: URL?) -> [String: String] {
			var env = Shell.environment
			if let claude { env["ZEN_CLAUDE_PATH"] = claude.path }
			env["ZEN_ENGINE"] = engine.rawValue
			env["ZEN_TRUST"] = trust.level.rawValue
			env["ZEN_TRUST_ASK"] = trust.alwaysAsk.map(\.rawValue).joined(separator: ",")
			env["ZEN_TRUST_CUSTOM"] = (try? JSONEncoder().encode(trust.custom)).map {
				String(decoding: $0, as: UTF8.self)
			}
			env["ZEN_NEVER_LOOK_AT"] = trust.neverLookAt.joined(separator: ",")
			env["ZEN_CODEX_MODEL"] = codexModel
			env["ZEN_CODEX_EFFORT"] = codexEffort
			if let codex = CodexCLI.executable { env["ZEN_CODEX_PATH"] = codex.path }
			env["ZEN_CWD"] = workingDirectory
			env["ZEN_MODEL"] = claudeModel.rawValue
			env["ZEN_EFFORT"] = claudeEffort.rawValue
			env["ZEN_CHROME"] = isChromeEnabled ? "1" : "0"
			env["ZEN_SCREEN"] = screenAccess.rawValue
			// The SDK must use the subscription login, not a stray API key.
			env.removeValue(forKey: "ANTHROPIC_API_KEY")
			if engine == .chatgpt {
				env.removeValue(forKey: "OPENAI_API_KEY")
				env.removeValue(forKey: "CODEX_API_KEY")
			}
			return env
		}
	}

	private static let encoder = JSONEncoder()
	private static let decoder = JSONDecoder()

	var onEvent: ((Event) -> Void)?
	private var settings: LaunchSettings
	private var process: Process?
	private var stdin: FileHandle?
	private var buffer = Data()
	/// Times in a row the brain has stopped by itself soon after starting.
	private var restartCount = 0
	private var startedAt = Date.distantPast
	/// Zen is up (a brain is wanted, whether or not one runs right now).
	private var isWanted = false
	/// Why a request can't be answered, on its way (`tell`).
	private var isTelling = false
	/// Dev only (`ZEN_DEV_HOOKS`, Scripts/problems-test.sh): the engine's command-line tool counts as not installed.
	var isEngineMissingForTest = false

	init(config: Config) { settings = LaunchSettings(config: config) }

	/// `isAsked`: for a request, so one that can't be answered says why. Getting ready ahead of one doesn't.
	func start(isAsked: Bool = true) {
		isWanted = true
		guard process == nil else { return }
		func fail(_ text: String, log: String) {
			Log.info(message: "brain: \(log)")
			if isAsked { tell(.problem(text: text, isRestarting: false)) }
		}
		guard let executable = BrainBundle.brainExecutable else {
			return fail(
				"My brain is missing from the app. Reinstall Zen.", log: "zen-brain not found in the app bundle")
		}
		let claude = settings.engine == .claude ? ClaudeCode.executable : nil
		if isEngineMissingForTest || (settings.engine == .chatgpt ? CodexCLI.executable == nil : claude == nil) {
			Log.info(message: "brain: \(settings.engine.cliName) not installed")
			if isAsked { tell(.engineMissing(settings.engine)) }
			return
		}
		let process = Process()
		process.executableURL = executable
		process.currentDirectoryURL = executable.deletingLastPathComponent()
		process.environment = settings.environment(claude: claude)

		let inPipe = Pipe()
		let outPipe = Pipe()
		let errPipe = Pipe()
		process.standardInput = inPipe
		process.standardOutput = outPipe
		process.standardError = errPipe
		// At end of file the handler is called again and again with no data, so it must remove itself.
		outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
			let data = handle.availableData
			guard !data.isEmpty else {
				handle.readabilityHandler = nil
				return
			}
			DispatchQueue.main.async { [weak process] in
				guard let self, let process, self.process === process else { return }
				self.consume(data: data)
			}
		}
		errPipe.fileHandleForReading.readabilityHandler = { handle in
			let data = handle.availableData
			guard !data.isEmpty else {
				handle.readabilityHandler = nil
				return
			}
			Log.info(
				message:
					"brain stderr: \(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))"
			)
		}
		process.terminationHandler = { [weak self] stopped in
			DispatchQueue.main.async { self?.processExited(process: stopped) }
		}
		buffer.removeAll()  // a partial line from a previous brain
		do {
			try process.run()
			self.process = process
			startedAt = Date()
			stdin = inPipe.fileHandleForWriting
			Log.info(message: "brain: started \(executable.path)")
		} catch {
			// Said: a request that went nowhere left Zen "working" on it for good.
			outPipe.fileHandleForReading.readabilityHandler = nil
			errPipe.fileHandleForReading.readabilityHandler = nil
			fail(
				"My brain couldn't start: \(error.localizedDescription) Reinstall PixelZen if it keeps happening.",
				log: "failed to start \(error)")
		}
	}

	/// Applies new settings; restarts the brain (resuming the same session) if they changed.
	/// Returns whether it restarted.
	func update(config: Config) -> Bool {
		let newSettings = LaunchSettings(config: config)
		guard newSettings != settings else { return false }
		settings = newSettings
		// Even with none running (it keeps stopping, its engine isn't installed): the new settings may be the fix.
		// "Use ChatGPT" on the card that said so used to change the setting and nothing else.
		guard isWanted else { return false }
		Log.info(message: "brain: settings changed, restarting")
		restartCount = 0
		restart()
		return true
	}

	/// Says why a request can't be answered once the request that found out has gone out: it's sent from inside
	/// `say`, before the app has set up what waits for its answer, and said there it was undone at once (Zen showed
	/// "thinking" for good). Once for requests sent together.
	private func tell(_ event: Event) {
		guard !isTelling else { return }
		isTelling = true
		DispatchQueue.main.async { [weak self] in
			self?.isTelling = false
			self?.onEvent?(event)
		}
	}

	func restart() {
		stop()
		start()
		onEvent?(.restarted)
	}

	func stop() {
		let running = process
		isWanted = false
		process = nil  // first, so its termination isn't treated as a crash
		try? stdin?.close()
		stdin = nil
		running?.terminate()
	}

	/// `seq` numbers the request, so a late `idle` for an earlier one can be told apart. `interrupted`: you cut Zen
	/// off mid-reply; what you'd heard and hadn't, so the answer comes back with your change.
	func say(text: String, seq: Int, interrupted: Speaker.Progress? = nil, sent: [SentItem] = []) {
		send(command: .say(text: text, seq: seq, interrupted: interrupted, sent: sent))
	}
	/// More for the request being worked on: added to it (a new request if none is running).
	func steer(text: String, seq: Int, sent: [SentItem] = []) {
		send(command: .steer(text: text, seq: seq, sent: sent))
	}
	/// You're about to talk: the engine gets ready if it isn't.
	func warm() { send(command: .warm) }
	/// Something Zen did on its own (a quick command): the thread hears of it with its next request.
	func note(text: String) { send(command: .note(text: text)) }
	/// A follow-up for a task (from the Threads window); a finished task picks up its session again.
	func message(task job: String, text: String) { send(command: .messageTask(job: job, text: text)) }
	func stop(task job: String) { send(command: .stopTask(job: job)) }
	/// Continue on a cut-off task: it picks up its session where it stopped, checking what it had already done.
	func continueTask(job: String) { send(command: .continueTask(job: job)) }
	/// Discard on a cut-off task: it's saved as stopped.
	func discardTask(job: String) { send(command: .discardTask(job: job)) }
	/// Starts an MCP server's sign-in; the brain opens its page in the browser.
	func signIn(server name: String) { send(command: .mcpSignIn(name: name)) }
	/// The user deleted this thread: the brain lets go of it and its tasks (a new one starts if it was current).
	func forget(thread sessionId: String) { send(command: .forgetThread(sessionId: sessionId)) }
	/// A walkthrough moved on (SHOW-ME-PLAN §6a): the brain keeps its plan in step and, when `event.reread` is set, asks
	/// the engine to point at the next step as request `seq`.
	func walkthrough(event: WalkthroughEvent, seq: Int?) { send(command: .walkthroughEvent(event: event, seq: seq)) }
	/// Asks for an `mcpStatus` event.
	func requestMCPStatus() { send(command: .mcpStatus) }
	/// What the brain asked for. With none running, nobody is waiting for it: it used to start one, just for that.
	func controlResult(id: String, result: ControlResult) {
		let isSent =
			process != nil
			&& send(
				command: .controlResult(
					id: id, text: result.text, isError: result.isError, images: result.imagePaths, sent: result.sent,
					isYielded: result.isYielded))
		if !isSent { ScreenshotFile.remove(result.imagePaths) }
	}
	func confirm(id: String, allowed: Bool) {
		guard process != nil else { return }
		send(command: .confirmResult(id: id, allowed: allowed))
	}
	/// Done on a task's Your turn card: it carries on.
	func yourTurnDone(job: String) {
		guard process != nil else { return }
		send(command: .yourTurnDone(job: job))
	}
	/// Stops everything asked so far and what Claude does on its own, or (`upTo`) only what answers requests up to that
	/// number. With no brain running there's nothing to stop.
	func interrupt(upTo seq: Int? = nil) {
		guard process != nil else { return }
		send(command: .interrupt(upTo: seq))
	}
	func reset() { send(command: .reset) }
	/// Makes an earlier thread the conversation again.
	func continueConversation(sessionId: String) { send(command: .continueSession(sessionId: sessionId)) }

	// MARK: Protocol

	/// Every command the app sends to the brain. (Not private: the tests verify what each encodes to.)
	enum Command: Encodable {
		case say(text: String, seq: Int, interrupted: Speaker.Progress? = nil, sent: [SentItem] = [])
		case steer(text: String, seq: Int, sent: [SentItem] = [])
		case warm
		case note(text: String)
		case messageTask(job: String, text: String)
		case stopTask(job: String)
		case continueTask(job: String)
		case discardTask(job: String)
		case mcpSignIn(name: String)
		case forgetThread(sessionId: String)
		case interrupt(upTo: Int?)
		case reset
		case continueSession(sessionId: String)
		case confirmResult(id: String, allowed: Bool)
		case controlResult(
			id: String, text: String, isError: Bool, images: [String], sent: [SentItem] = [], isYielded: Bool = false)
		case mcpStatus
		case yourTurnDone(job: String)
		case walkthroughEvent(event: WalkthroughEvent, seq: Int?)

		/// Something you asked: it's told when the brain can't run.
		var isRequest: Bool {
			switch self {
			case .say, .steer, .messageTask, .continueTask: return true
			case .walkthroughEvent(let event, _): return event.reread
			case .warm, .note, .stopTask, .discardTask, .mcpSignIn, .forgetThread, .interrupt, .reset,
				.continueSession, .confirmResult, .controlResult, .mcpStatus, .yourTurnDone:
				return false
			}
		}

		private enum Key: String, CodingKey {
			case type, text, job, seq, id, isAllowed, isError, images, sent, sessionId, name, interrupted, upTo, event
			case isYielded
		}
		private enum InterruptedKey: String, CodingKey {
			case heard, unheard
		}

		func encode(to encoder: Encoder) throws {
			var container = encoder.container(keyedBy: Key.self)
			switch self {
			case .say(let text, let seq, let interrupted, let sent):
				try container.encode("say", forKey: .type)
				try container.encode(text, forKey: .text)
				try container.encode(seq, forKey: .seq)
				if let interrupted {
					var nested = container.nestedContainer(keyedBy: InterruptedKey.self, forKey: .interrupted)
					try nested.encode(interrupted.heard, forKey: .heard)
					try nested.encode(interrupted.unheard, forKey: .unheard)
				}
				if !sent.isEmpty { try container.encode(sent, forKey: .sent) }
			case .steer(let text, let seq, let sent):
				try container.encode("steer", forKey: .type)
				try container.encode(text, forKey: .text)
				try container.encode(seq, forKey: .seq)
				if !sent.isEmpty { try container.encode(sent, forKey: .sent) }
			case .warm:
				try container.encode("warm", forKey: .type)
			case .note(let text):
				try container.encode("note", forKey: .type)
				try container.encode(text, forKey: .text)
			case .messageTask(let job, let text):
				try container.encode("messageTask", forKey: .type)
				try container.encode(job, forKey: .job)
				try container.encode(text, forKey: .text)
			case .stopTask(let job):
				try container.encode("stopTask", forKey: .type)
				try container.encode(job, forKey: .job)
			case .continueTask(let job):
				try container.encode("continueTask", forKey: .type)
				try container.encode(job, forKey: .job)
			case .discardTask(let job):
				try container.encode("discardTask", forKey: .type)
				try container.encode(job, forKey: .job)
			case .mcpSignIn(let name):
				try container.encode("mcpSignIn", forKey: .type)
				try container.encode(name, forKey: .name)
			case .forgetThread(let sessionId):
				try container.encode("forgetThread", forKey: .type)
				try container.encode(sessionId, forKey: .sessionId)
			case .interrupt(let upTo):
				try container.encode("interrupt", forKey: .type)
				try container.encodeIfPresent(upTo, forKey: .upTo)
			case .reset:
				try container.encode("reset", forKey: .type)
			case .continueSession(let sessionId):
				try container.encode("continue", forKey: .type)
				try container.encode(sessionId, forKey: .sessionId)
			case .mcpStatus:
				try container.encode("mcpStatus", forKey: .type)
			case .walkthroughEvent(let event, let seq):
				try container.encode("walkthroughEvent", forKey: .type)
				try container.encode(event, forKey: .event)
				try container.encodeIfPresent(seq, forKey: .seq)
			case .confirmResult(let id, let allowed):
				try container.encode("confirmResult", forKey: .type)
				try container.encode(id, forKey: .id)
				try container.encode(allowed, forKey: .isAllowed)
			case .controlResult(let id, let text, let isError, let images, let sent, let isYielded):
				try container.encode("controlResult", forKey: .type)
				try container.encode(id, forKey: .id)
				try container.encode(text, forKey: .text)
				try container.encode(isError, forKey: .isError)
				try container.encode(images, forKey: .images)
				if !sent.isEmpty { try container.encode(sent, forKey: .sent) }
				if isYielded { try container.encode(true, forKey: .isYielded) }
			case .yourTurnDone(let job):
				try container.encode("yourTurnDone", forKey: .type)
				try container.encode(job, forKey: .job)
			}
		}
	}

	/// Every message the brain sends. Decoding fails on unknown types or missing fields. (Not private: the tests read
	/// what each decodes to.)
	enum Message: Decodable {
		case ready
		case tool(name: String, summary: String, job: String?)
		case text(String)
		case result(text: String, isError: Bool, job: String?, isDelegated: Bool, unspoken: String?, seq: Int?)
		case started(seq: Int)
		case firstText(seq: Int)
		case speak(text: String, seq: Int)
		case interrupted
		case idle(seq: Int)
		case control(id: String, action: ControlAction, job: String?)
		case confirm(id: String, question: String, detail: String, target: ConfirmTarget? = nil, job: String? = nil)
		case confirmEnded(id: String)
		case yourTurn(YourTurnCard)
		case yourTurnEnded(id: String, job: String, reason: String)
		case mcpStatus(MCPStatusReport)
		case screen(reason: String, job: String?)
		case task(
			job: String, name: String, status: TaskStatus, step: Int?, steps: [TaskStep], engine: String,
			isCarriedOn: Bool = false)
		case skills([Skill])
		case mcpSignIn(name: String, url: String?, error: String?)
		case mcpSignInDone(name: String, status: String)
		case log(String)

		private enum Kind: String, Decodable {
			case ready, tool, text, result, idle, confirm, confirmEnded, control, mcpStatus, screen, task, skills,
				mcpSignIn,
				mcpSignInDone, log, started, firstText, speak, yourTurn, yourTurnEnded
		}
		private enum Key: String, CodingKey {
			case type, name, summary, text, isError, isInterrupted, isDelegated, id, reason, msg, job, seq,
				action, servers, question, detail, target,
				problems, status, skills, url, error, unspoken, step, steps, engine, what, open, isReminder, minutes,
				isCarriedOn
		}
		/// A confirm card's optional screen target (`{element}` or `{coordinate: [x, y]}`).
		private struct RawConfirmTarget: Decodable {
			let element: Int?
			let coordinate: [Double]?

			var parsed: ConfirmTarget? {
				if let element, element > 0 { return .element(element) }
				if let coordinate, coordinate.count == 2, coordinate[0].isFinite, coordinate[1].isFinite {
					return .coordinate(x: coordinate[0], y: coordinate[1])
				}
				return nil
			}
		}
		/// A Your turn card's `open`: `{kind: "page", url, site}` or `{kind: "app", name}`.
		private struct Open: Decodable {
			let kind: String
			let url: String?
			let name: String?
		}

		init(from decoder: Decoder) throws {
			let c = try decoder.container(keyedBy: Key.self)
			let job = try c.decodeIfPresent(String.self, forKey: .job)
			switch try c.decode(Kind.self, forKey: .type) {
			case .ready: self = .ready
			case .tool:
				self = .tool(
					name: try c.decode(String.self, forKey: .name),
					summary: try c.decode(String.self, forKey: .summary),
					job: job)
			case .text: self = .text(try c.decode(String.self, forKey: .text))
			case .result where try c.decodeIfPresent(Bool.self, forKey: .isInterrupted) == true:
				self = .interrupted
			case .result:
				self = .result(
					text: try c.decode(String.self, forKey: .text), isError: try c.decode(Bool.self, forKey: .isError),
					job: job, isDelegated: try c.decodeIfPresent(Bool.self, forKey: .isDelegated) ?? false,
					unspoken: try c.decodeIfPresent(String.self, forKey: .unspoken),
					seq: try c.decodeIfPresent(Int.self, forKey: .seq))
			case .started: self = .started(seq: try c.decode(Int.self, forKey: .seq))
			case .firstText: self = .firstText(seq: try c.decode(Int.self, forKey: .seq))
			case .speak:
				self = .speak(text: try c.decode(String.self, forKey: .text), seq: try c.decode(Int.self, forKey: .seq))
			case .idle: self = .idle(seq: try c.decode(Int.self, forKey: .seq))
			case .mcpStatus:
				self = .mcpStatus(
					MCPStatusReport(
						servers: try c.decode([MCPStatusReport.Server].self, forKey: .servers),
						problems: try c.decode([MCPStatusReport.Problem].self, forKey: .problems)))
			case .confirm:
				let target = (try? c.decodeIfPresent(RawConfirmTarget.self, forKey: .target))?.parsed
				self = .confirm(
					id: try c.decode(String.self, forKey: .id), question: try c.decode(String.self, forKey: .question),
					detail: try c.decode(String.self, forKey: .detail), target: target, job: job)
			case .confirmEnded: self = .confirmEnded(id: try c.decode(String.self, forKey: .id))
			case .yourTurn:
				// An Open that doesn't read (or isn't a web page or an app) is left out, not the card.
				let open = try? c.decodeIfPresent(Open.self, forKey: .open)
				self = .yourTurn(
					YourTurnCard(
						id: try c.decode(String.self, forKey: .id), job: try c.decode(String.self, forKey: .job),
						name: try c.decode(String.self, forKey: .name), what: try c.decode(String.self, forKey: .what),
						destination: open.flatMap {
							YourTurnDestination.from(kind: $0.kind, url: $0.url, name: $0.name)
						},
						isReminder: (try? c.decodeIfPresent(Bool.self, forKey: .isReminder)) ?? false,
						minutes: (try? c.decodeIfPresent(Int.self, forKey: .minutes)) ?? 0))
			case .yourTurnEnded:
				self = .yourTurnEnded(
					id: try c.decode(String.self, forKey: .id), job: try c.decode(String.self, forKey: .job),
					reason: try c.decode(String.self, forKey: .reason))
			case .control:
				self = .control(
					id: try c.decode(String.self, forKey: .id),
					action: try c.decode(ControlAction.self, forKey: .action), job: job)
			case .screen: self = .screen(reason: try c.decode(String.self, forKey: .reason), job: job)
			case .task:
				// A step list that doesn't read is left out, not the whole event: the card still shows.
				self = .task(
					job: try c.decode(String.self, forKey: .job), name: try c.decode(String.self, forKey: .name),
					status: try c.decode(TaskStatus.self, forKey: .status),
					step: try? c.decodeIfPresent(Int.self, forKey: .step),
					steps: (try? c.decodeIfPresent([TaskStep].self, forKey: .steps)) ?? [],
					// Every task ran on Claude before tasks said their engine.
					engine: (try? c.decodeIfPresent(String.self, forKey: .engine)) ?? EngineID.claude.rawValue,
					isCarriedOn: (try? c.decodeIfPresent(Bool.self, forKey: .isCarriedOn)) ?? false)
			case .skills: self = .skills(try c.decode([Skill].self, forKey: .skills))
			case .mcpSignIn:
				self = .mcpSignIn(
					name: try c.decode(String.self, forKey: .name),
					url: try c.decodeIfPresent(String.self, forKey: .url),
					error: try c.decodeIfPresent(String.self, forKey: .error))
			case .mcpSignInDone:
				self = .mcpSignInDone(
					name: try c.decode(String.self, forKey: .name), status: try c.decode(String.self, forKey: .status))
			case .log: self = .log(try c.decode(String.self, forKey: .msg))
			}
		}
	}

	/// Whether it went out.
	@discardableResult private func send(command: Command) -> Bool {
		if process == nil { start(isAsked: command.isRequest) }
		guard let stdin, var data = try? Self.encoder.encode(command) else { return false }
		data.append(0x0A)
		// The brain can die a moment before this (its exit not yet reported): the old `write(_:)` raised an
		// exception on the closed pipe and took the whole app down. The exit handler restarts it.
		do {
			try stdin.write(contentsOf: data)
			return true
		} catch {
			Log.info(message: "brain: couldn't send (\(error.localizedDescription)); it has stopped")
			return false
		}
	}

	private func consume(data: Data) {
		buffer.append(data)
		while let newline = buffer.firstIndex(of: 0x0A) {
			let line = buffer.subdata(in: buffer.startIndex..<newline)
			buffer.removeSubrange(buffer.startIndex...newline)
			do {
				handle(message: try Self.decoder.decode(Message.self, from: line))
			} catch {
				Log.info(message: "brain: bad message \(String(decoding: line.prefix(200), as: UTF8.self)): \(error)")
			}
		}
	}

	private func handle(message: Message) {
		switch message {
		case .ready: onEvent?(.ready)
		case .tool(let name, let summary, let job): onEvent?(.tool(name: name, summary: summary, job: job))
		case .text: break  // interim narration; only the final result is spoken
		case .result(let text, let isError, let job, let isDelegated, let unspoken, let seq):
			onEvent?(
				.result(
					text: text, isError: isError, job: job, isDelegated: isDelegated, unspoken: unspoken, seq: seq))
		case .started(let seq): onEvent?(.started(seq: seq))
		case .firstText(let seq): onEvent?(.firstText(seq: seq))
		case .speak(let text, let seq): onEvent?(.speak(text: text, seq: seq))
		case .interrupted: onEvent?(.interrupted)
		case .idle(let seq): onEvent?(.idle(seq: seq))
		case .control(let id, let action, let job): onEvent?(.control(id: id, action: action, job: job))
		case .confirm(let id, let question, let detail, let target, let job):
			onEvent?(.confirm(id: id, question: question, detail: detail, target: target, job: job))
		case .confirmEnded(let id): onEvent?(.confirmEnded(id: id))
		case .yourTurn(let card): onEvent?(.yourTurn(card))
		case .yourTurnEnded(let id, let job, let reason): onEvent?(.yourTurnEnded(id: id, job: job, reason: reason))
		case .mcpStatus(let report): onEvent?(.mcpStatus(report))
		case .task(let job, let name, let status, let step, let steps, let engine, let isCarriedOn):
			onEvent?(
				.task(
					job: job, name: name, status: status, step: step, steps: steps, engine: engine,
					isCarriedOn: isCarriedOn))
		case .skills(let skills): onEvent?(.skills(skills))
		case .mcpSignIn(let name, let url, let error): onEvent?(.mcpSignIn(name: name, url: url, error: error))
		case .mcpSignInDone(let name, let status): onEvent?(.mcpSignInDone(name: name, status: status))
		case .screen(let reason, let job): onEvent?(.screen(reason: reason, job: job))
		case .log(let message): Log.info(message: "brain: \(message)")
		}
	}

	/// How many times in a row the brain has now stopped by itself: one that had run a while starts the count again.
	/// Being ready isn't enough: every brain is, a moment after it starts, so one that crashed right after that was
	/// restarted (and said so) for ever.
	static func restarts(before: Int, ranFor seconds: TimeInterval) -> Int {
		(seconds >= Constants.brainSteadySeconds ? 0 : before) + 1
	}

	private func processExited(process stopped: Process) {
		guard process === stopped else { return }  // stopped on purpose
		Log.info(message: "brain: exited with \(stopped.terminationStatus)")
		process = nil
		stdin = nil
		restartCount = Self.restarts(before: restartCount, ranFor: Date().timeIntervalSince(startedAt))
		guard restartCount < Constants.maxBrainRestarts else {
			// It crashes as soon as it starts: say so for good, instead of going quiet with "Restarting it" as
			// the last word. The next request starts it once more (`send`).
			Log.info(message: "brain: stopped \(restartCount) times in a row; waiting for the next request")
			onEvent?(
				.problem(
					text:
						"My brain keeps stopping, so I've paused it. Ask me again to retry. If it keeps happening, quit and reopen PixelZen.",
					isRestarting: false))
			onEvent?(.restarted)
			return
		}
		onEvent?(.problem(text: "My brain process stopped. Restarting it.", isRestarting: true))
		onEvent?(.restarted)
		// Back off a little more each time, so a crash loop doesn't spin.
		let delay = Double(restartCount)
		DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.start(isAsked: false) }
	}
}
