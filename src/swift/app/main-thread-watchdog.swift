import Foundation

/// Watches the main thread from a queue of its own, so a freeze can't leave Zen stuck on screen.
///
/// With the main thread blocked, nothing moves: the island stays on its last frame (a follow-up that never ends,
/// a reply drawn twice mid-fade), Esc and the talk key do nothing, and only a force quit got Zen back. 1.0.8 froze
/// like this inside AVAudioEngine whenever Bluetooth headphones switched into call mode. This watchdog makes
/// any freeze, including ones nobody has found yet, cost a few seconds: it saves a sample of every thread to
/// ~/.pixelzen/hangs (the report a bug fix needs, kept on this Mac) and starts a fresh Zen in place of the stuck one.
final class MainThreadWatchdog: @unchecked Sendable {
	static let shared = MainThreadWatchdog()

	/// How often the main thread is asked to answer.
	static let interval = 0.5
	/// Folder for the samples taken when the main thread froze.
	static let hangsDirectory = Constants.zenDirectory.appendingPathComponent("hangs")
	/// Samples kept; the oldest go first.
	static let keptSamples = 5
	/// The longest a frozen Zen waits for its sample before starting again.
	static let sampleWait: TimeInterval = 5

	private let queue = DispatchQueue(label: "zen.watchdog", qos: .userInteractive)
	private var timer: DispatchSourceTimer?
	// The watchdog queue's own state.
	private var judge = StallJudge()
	private var isHandlingFreeze = false

	/// Starts watching (once). Only the app does: tests and debug renders run without it.
	func start() {
		let environment = ProcessInfo.processInfo.environment
		guard Bundle.main.bundleURL.pathExtension == "app", environment["ZEN_WATCHDOG"] != "0" else { return }
		// Checking the watchdog itself: `ZEN_WATCHDOG_TEST_FREEZE=12` blocks the main thread that long, once Zen has
		// settled after launch. (A copy opened again by the watchdog doesn't inherit it.)
		if let seconds = environment["ZEN_WATCHDOG_TEST_FREEZE"].flatMap(Double.init) {
			DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
				Log.info(message: "watchdog: test freeze of the main thread for \(seconds) s")
				Thread.sleep(forTimeInterval: seconds)
			}
		}
		queue.async { [self] in
			guard timer == nil else { return }
			let timer = DispatchSource.makeTimerSource(queue: queue)
			timer.schedule(deadline: .now() + Self.interval, repeating: Self.interval, leeway: .milliseconds(50))
			timer.setEventHandler { [weak self] in self?.tick() }
			self.timer = timer
			timer.resume()
		}
	}

	private func tick() {
		guard !isHandlingFreeze else { return }
		let now = ProcessInfo.processInfo.systemUptime  // stands still while the Mac sleeps
		switch judge.tick(at: now) {
		case .ask:
			Self.ask { [weak self] in
				let answeredAt = ProcessInfo.processInfo.systemUptime
				self?.queue.async { self?.answered(at: answeredAt) }
			}
		case .waiting:
			break
		case .slow(let seconds):
			Log.info(message: "watchdog: the main thread hasn't answered for \(Self.format(seconds)) s")
		case .frozen(let seconds):
			isHandlingFreeze = true
			recover(stuckFor: seconds)
		}
	}

	/// Has the main thread run `answer`, whatever its run loop is doing. Not through the main queue: an alert or a menu
	/// opened from one of its blocks (a hotkey's, a task's) keeps the queue until it's closed. Its own loop runs all that
	/// time, so Zen isn't stuck, but 8 s with the alert open and it was taken for a freeze and started again.
	static func ask(_ answer: @escaping () -> Void) {
		CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue, answer)
		CFRunLoopWakeUp(CFRunLoopGetMain())
	}

	private func answered(at time: TimeInterval) {
		guard let stall = judge.answered(at: time) else { return }
		Log.info(message: "watchdog: the main thread answered again after \(Self.format(stall)) s")
	}

	/// The main thread is stuck for good: keep a sample for the fix, then start a fresh Zen and leave.
	private func recover(stuckFor seconds: TimeInterval) {
		let budget = RelaunchBudget.load(from: Self.budgetFile)
		let now = Date()
		let relaunch = budget.allows(at: now)
		Log.info(
			message: "watchdog: the main thread has been stuck for \(Self.format(seconds)) s; "
				+ (relaunch ? "saving a sample and starting Zen again" : "it keeps freezing, so Zen quits"))
		if let sample = Self.takeSample() { Log.info(message: "watchdog: sample saved to \(sample.path)") }
		if relaunch {
			budget.recording(now).save(to: Self.budgetFile)
			Self.relaunch()
		}
		Log.flush()  // the log's own queue, not the main thread: safe while main is stuck
		// `_exit`, not `exit`: exit's handlers can need the very lock the main thread is stuck on. Core Audio
		// drops Zen's ducking tap and its mic with the process, and the brain quits when its input closes.
		_exit(relaunch ? 0 : 1)
	}

	/// Every thread's stack, from `/usr/bin/sample` (a second's worth), to ~/.pixelzen/hangs.
	///
	/// A sample is done in about 2 s (1 s sampling, then symbols, which need this process alive). The wait is capped
	/// at `sampleWait`, since getting Zen back matters more than the report. (`-mayDie` would let `sample` finish
	/// after Zen is gone, but its sampling then took 6.5 s.)
	private static func takeSample() -> URL? {
		let manager = FileManager.default
		try? manager.createDirectory(at: hangsDirectory, withIntermediateDirectories: true)
		pruneSamples()
		let stamp = ISO8601DateFormatter.string(
			from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime, .withColonSeparatorInTime])
		let file = hangsDirectory.appendingPathComponent("hang-\(stamp.replacingOccurrences(of: ":", with: "")).txt")
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
		process.arguments = [String(getpid()), "1", "-file", file.path]
		process.standardOutput = FileHandle.nullDevice
		process.standardError = FileHandle.nullDevice
		guard (try? process.run()) != nil else { return nil }
		let deadline = Date().addingTimeInterval(sampleWait)
		while process.isRunning, Date() < deadline { usleep(50_000) }
		guard !process.isRunning else {
			process.terminate()
			return nil
		}
		return manager.fileExists(atPath: file.path) ? file : nil
	}

	private static func pruneSamples() {
		let manager = FileManager.default
		let files =
			(try? manager.contentsOfDirectory(at: hangsDirectory, includingPropertiesForKeys: nil))?
			.filter { $0.lastPathComponent.hasPrefix("hang-") }
			.sorted { $0.lastPathComponent > $1.lastPathComponent } ?? []
		for old in files.dropFirst(keptSamples - 1) { try? manager.removeItem(at: old) }  // room for the new one
	}

	/// Opens this copy of Zen again a moment after this process is gone (`open -n`: Launch Services may still
	/// count the stuck copy as running, and would only bring it forward).
	private static func relaunch() {
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/bin/sh")
		process.arguments = ["-c", "sleep 1; exec /usr/bin/open -n \"$0\"", Bundle.main.bundleURL.path]
		// `open` hands its environment to the app: a test freeze must not follow Zen into the fresh copy.
		var environment = ProcessInfo.processInfo.environment
		environment["ZEN_WATCHDOG_TEST_FREEZE"] = nil
		process.environment = environment
		process.standardInput = FileHandle.nullDevice
		process.standardOutput = FileHandle.nullDevice
		process.standardError = FileHandle.nullDevice
		try? process.run()
	}

	private static var budgetFile: URL { hangsDirectory.appendingPathComponent("relaunches.json") }

	private static func format(_ seconds: TimeInterval) -> String { String(format: "%.1f", seconds) }
}

/// Decides, tick by tick, whether the main thread is keeping up. Pure, for tests.
struct StallJudge {
	/// Unanswered this long is worth a line in the log.
	var slowAfter: TimeInterval = 2
	/// Unanswered this long is a freeze: the main thread isn't coming back.
	var frozenAfter: TimeInterval = 8
	/// Before its first answer, Zen is still launching: at login, with every other app starting too, that can take a
	/// while. Starting it again only made it start over, and after three times it quit.
	var frozenAfterAtLaunch: TimeInterval = 30
	/// Ticks further apart than this mean the whole process was paused (the Mac slept, a debugger stopped it):
	/// the main thread wasn't stuck, so the wait starts over.
	var pauseGap: TimeInterval = 3

	enum Verdict: Equatable {
		/// Post a question to the main thread.
		case ask
		/// A question is out; nothing to report yet.
		case waiting
		/// Unanswered for this long (reported once per stall).
		case slow(TimeInterval)
		/// Unanswered for this long: stuck.
		case frozen(TimeInterval)
	}

	/// When the unanswered question went out, if one is out.
	private(set) var askedAt: TimeInterval?
	private var lastTick: TimeInterval?
	private var reportedSlow = false
	private var hasLaunched = false

	mutating func tick(at now: TimeInterval) -> Verdict {
		defer { lastTick = now }
		if let lastTick, now - lastTick > pauseGap, askedAt != nil {
			askedAt = now  // paused, not stuck: wait afresh
			return .waiting
		}
		guard let askedAt else {
			askedAt = now
			return .ask
		}
		let waited = now - askedAt
		if waited >= (hasLaunched ? frozenAfter : frozenAfterAtLaunch) { return .frozen(waited) }
		if waited >= slowAfter, !reportedSlow {
			reportedSlow = true
			return .slow(waited)
		}
		return .waiting
	}

	/// The main thread answered. Returns how long it was out when the stall was long enough to report.
	mutating func answered(at time: TimeInterval) -> TimeInterval? {
		guard let askedAt else { return nil }
		self.askedAt = nil
		hasLaunched = true
		defer { reportedSlow = false }
		return reportedSlow ? max(0, time - askedAt) : nil
	}
}

/// How often a frozen Zen may start itself again: a freeze that comes straight back (one at launch, say) must not
/// restart Zen forever.
struct RelaunchBudget: Codable, Equatable {
	static let limit = 3
	static let window: TimeInterval = 10 * 60

	var relaunches: [Date] = []

	func allows(at now: Date) -> Bool {
		relaunches.filter { now.timeIntervalSince($0) < Self.window }.count < Self.limit
	}

	func recording(_ now: Date) -> RelaunchBudget {
		RelaunchBudget(relaunches: relaunches.filter { now.timeIntervalSince($0) < Self.window } + [now])
	}

	static func load(from file: URL) -> RelaunchBudget {
		guard let data = try? Data(contentsOf: file) else { return RelaunchBudget() }
		return (try? JSONDecoder().decode(RelaunchBudget.self, from: data)) ?? RelaunchBudget()
	}

	func save(to file: URL) {
		try? FileManager.default.createDirectory(
			at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
		try? JSONEncoder().encode(self).write(to: file, options: .atomic)
	}
}
