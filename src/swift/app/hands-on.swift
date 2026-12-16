import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics

/// What you do with your own hands: when you last pressed a key or a mouse button, in any app.
///
/// The system's own count takes in the keys and clicks Zen sends too (a task at work, a paste): they're HID events like
/// yours. So right after one of its steps it said you had pressed something: Return didn't answer a card, and keys that
/// brought another app forward were taken for your switch (FOUNDATION-PLAN §7, "Found later"). `HandsOnWatch` sees each
/// press go by and tells Zen's from yours. Until it can (no Accessibility yet), and while keys pass it unseen (a password
/// field has the keyboard: secure input), every press counts as yours, Zen's too: the safe side.
enum HandsOn {
	/// When you last pressed a key or a mouse button, in any app. Zen's own presses aren't yours.
	static func lastAt(now: Date = Date()) -> Date {
		let uptime = ProcessInfo.processInfo.systemUptime
		let at = HandsOnWatch.shared.seen.lastAt(any: uptime - secondsSinceAnyPress(), isHidden: isKeyboardHidden())
		return at.isFinite ? now.addingTimeInterval(at - uptime) : .distantPast
	}

	/// What counts as a press: a key, or any mouse button.
	static let presses: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]

	/// Pointer motion and scrolling watched only while Zen's pointer is active (takeover detection).
	static let moves: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .scrollWheel]

	/// Seconds since anything pressed a key or a mouse button, as the system counts them: Zen's presses too.
	static func secondsSinceAnyPress() -> TimeInterval {
		presses.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0
	}

	/// Zen's own keys and clicks: an event Zen sends carries its process (the keyboard's and the mouse's carry none).
	static func isZens(event: CGEvent) -> Bool {
		event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid())
	}

	/// Whether keys go by unseen: a password field has the keyboard (secure input, in any app). Asked on the main thread,
	/// the only one the call is safe on.
	static func isKeyboardHidden() -> Bool {
		Thread.isMainThread ? IsSecureEventInputEnabled() : DispatchQueue.main.sync { IsSecureEventInputEnabled() }
	}
}

/// Sees every key and mouse-button press go by, and whose it is: yours, or Zen's own. A Quartz event tap on a thread of its
/// own, like the dictation key's (`DictationKeyMonitor`): it needs Accessibility, which Zen asks for to control the Mac,
/// and never blocks or changes an event.
final class HandsOnWatch {
	static let shared = HandsOnWatch()

	/// How far Zen's press can be from the system's count of it, in seconds: the tap sees it a moment after.
	static let slack: TimeInterval = 0.02

	/// What has gone by. Times are seconds since the Mac started (`ProcessInfo.systemUptime`): the clock the system's own
	/// count keeps, and one that doesn't jump when the Mac sets its time.
	struct Seen: Equatable {
		var isWatching = false
		/// Your last press seen, or when one may have gone by unseen.
		var yoursAt = -TimeInterval.infinity
		/// Zen's last one.
		var zensAt = -TimeInterval.infinity

		mutating func pressed(isZens: Bool, at time: TimeInterval) {
			if isZens { zensAt = max(zensAt, time) } else { yoursAt = max(yoursAt, time) }
		}

		/// When you last pressed something. `any`: the system's count, Zen's presses in it; `isHidden`: keys go by unseen.
		func lastAt(any: TimeInterval, isHidden: Bool = false) -> TimeInterval {
			guard isWatching, !isHidden else { return any }
			// The last press was Zen's: yours came before it. Otherwise it was yours, seen or not.
			return any <= zensAt + HandsOnWatch.slack ? min(yoursAt, any) : any
		}
	}

	var seen: Seen { lock.withLock { state } }

	/// Called on the tap thread for your input and Zen's while armed. Keep it quick.
	var onSample: ((InputSample) -> Void)? {
		get { lock.withLock { observer } }
		set { lock.withLock { observer = newValue } }
	}

	/// Main thread. Whether the on-demand move/drag/scroll tap is currently running.
	var isWatchingMoves: Bool { moveTap != nil }

	private let lock = NSLock()
	private var state = Seen()
	private var observer: ((InputSample) -> Void)?
	/// Main thread.
	private var isInstalled = false
	private var retry: Timer?
	/// Set before the tap's thread starts, then read there.
	private var tap: CFMachPort?
	/// Main thread. Second listen-only tap for moves/drags/scrolls; created only while armed.
	private var moveTap: MoveTap?

	/// Main thread. Starts watching as soon as Accessibility is granted, and looks again every few seconds until then.
	func start() {
		guard !isInstalled, retry == nil else { return }
		if install() { return }
		Log.info(message: "hands on: waits for Accessibility")
		let timer = Timer(timeInterval: 3, repeats: true) { [weak self] timer in
			guard let self, self.install() else { return }
			timer.invalidate()
			self.retry = nil
		}
		RunLoop.main.add(timer, forMode: .common)
		retry = timer
	}

	private func install() -> Bool {
		guard !isInstalled, AXIsProcessTrusted() else { return isInstalled }
		let mask = HandsOn.presses.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
		let callback: CGEventTapCallBack = { _, type, event, info in
			if let info {
				Unmanaged<HandsOnWatch>.fromOpaque(info).takeUnretainedValue().handle(type: type, event: event)
			}
			return Unmanaged.passUnretained(event)
		}
		// The watch lives as long as the app (it's shared), so an unretained pointer is safe.
		guard
			let tap = CGEvent.tapCreate(
				tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
				callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()),
			let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
		else {
			Log.info(message: "hands on: couldn't create the tap")
			return false
		}
		self.tap = tap
		isInstalled = true
		began(anyAt: ProcessInfo.processInfo.systemUptime - HandsOn.secondsSinceAnyPress())
		let thread = Thread {
			CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
			CGEvent.tapEnable(tap: tap, enable: true)
			CFRunLoopRun()
		}
		thread.name = "zen.hands-on"
		thread.qualityOfService = .userInteractive
		thread.start()
		Log.info(message: "hands on: telling your keys and clicks from Zen's")
		return true
	}

	/// Main thread. Arms or tears down the listen-only tap for pointer moves, drags and scroll wheel.
	/// Exists only while armed so Zen keeps idle CPU at zero when it isn't acting.
	func setWatchingMoves(_ isWatching: Bool) {
		if isWatching {
			guard moveTap == nil else { return }
			moveTap = MoveTap.start(owner: self)
		} else {
			moveTap?.stop()
			moveTap = nil
		}
	}

	/// Watching begins: every press before it counts as yours.
	func began(anyAt time: TimeInterval) {
		lock.withLock {
			state.isWatching = true
			state.pressed(isZens: false, at: time)
		}
	}

	/// The tap's thread (and tests). `time`: when it went by.
	func handle(type: CGEventType, event: CGEvent, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
		let kind: InputSample.Kind
		switch type {
		case .tapDisabledByTimeout, .tapDisabledByUserInput:
			if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
			// Presses went by unseen while it was off: you may have pressed something.
			lock.withLock { state.pressed(isZens: false, at: time) }
			return
		case .keyDown: kind = .key
		case .leftMouseDown, .rightMouseDown, .otherMouseDown: kind = .pressed
		case .mouseMoved: kind = .moved
		case .leftMouseDragged, .rightMouseDragged: kind = .dragged
		case .scrollWheel: kind = .scrolled
		default: return
		}
		let isZens = HandsOn.isZens(event: event)
		let notify = lock.withLock {
			if kind == .key || kind == .pressed { state.pressed(isZens: isZens, at: time) }
			return observer
		}
		// Bare Esc is Zen's hard-stop hotkey; don't also fire soft mouse/keyboard takeover on top of it.
		if type == .keyDown, !isZens,
			event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_Escape),
			event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty
		{
			return
		}
		notify?(InputSample(kind: kind, location: event.location, at: time, isZens: isZens))
	}

	/// A listen-only event tap for pointer moves, drags and scrolling that lives on its own thread only while armed.
	private final class MoveTap {
		private final class Context {
			let watch: HandsOnWatch
			let moveTap: MoveTap

			init(watch: HandsOnWatch, moveTap: MoveTap) {
				self.watch = watch
				self.moveTap = moveTap
			}

			func handle(type: CGEventType, event: CGEvent) {
				if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
					moveTap.reEnableIfActive()
					return
				}
				guard !moveTap.isStopped else { return }
				watch.handle(type: type, event: event)
			}
		}

		private let lock = NSLock()
		private var stopped = false
		private var tap: CFMachPort?
		private var runLoop: CFRunLoop?

		var isStopped: Bool { lock.withLock { stopped } }

		static func start(owner: HandsOnWatch) -> MoveTap? {
			guard AXIsProcessTrusted() else { return nil }
			let mask = HandsOn.moves.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
			let moveTap = MoveTap()
			let context = Unmanaged.passRetained(Context(watch: owner, moveTap: moveTap))
			let callback: CGEventTapCallBack = { _, type, event, info in
				if let info {
					Unmanaged<Context>.fromOpaque(info).takeUnretainedValue().handle(type: type, event: event)
				}
				return Unmanaged.passUnretained(event)
			}
			guard
				let tap = CGEvent.tapCreate(
					tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
					eventsOfInterest: mask, callback: callback, userInfo: context.toOpaque()),
				let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
			else {
				context.release()
				Log.info(message: "hands on: couldn't create the move tap")
				return nil
			}
			moveTap.lock.withLock { moveTap.tap = tap }
			let thread = Thread {
				let loop = CFRunLoopGetCurrent()
				let shouldRun = moveTap.lock.withLock { () -> Bool in
					if moveTap.stopped { return false }
					moveTap.runLoop = loop
					return true
				}
				if shouldRun {
					CFRunLoopAddSource(loop, source, .commonModes)
					CGEvent.tapEnable(tap: tap, enable: true)
					CFRunLoopRun()
				}
				CGEvent.tapEnable(tap: tap, enable: false)
				CFRunLoopRemoveSource(loop, source, .commonModes)
				CFMachPortInvalidate(tap)
				moveTap.lock.withLock {
					moveTap.runLoop = nil
					moveTap.tap = nil
				}
				context.release()
			}
			thread.name = "zen.hands-on.moves"
			thread.qualityOfService = .userInteractive
			thread.start()
			return moveTap
		}

		func stop() {
			let (activeTap, loop) = lock.withLock { () -> (CFMachPort?, CFRunLoop?) in
				guard !stopped else { return (nil, nil) }
				stopped = true
				return (self.tap, self.runLoop)
			}
			if let activeTap {
				CGEvent.tapEnable(tap: activeTap, enable: false)
				CFMachPortInvalidate(activeTap)
			}
			if let loop {
				CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { CFRunLoopStop(loop) }
				CFRunLoopWakeUp(loop)
				CFRunLoopStop(loop)
			}
		}

		private func reEnableIfActive() {
			let activeTap = lock.withLock { stopped ? nil : tap }
			if let activeTap { CGEvent.tapEnable(tap: activeTap, enable: true) }
		}
	}

	/// For the dev hook `handsOn`: "you 12.30 s ago · Zen 0.41 s ago · any press 0.40 s ago · watching".
	func describe() -> String {
		let uptime = ProcessInfo.processInfo.systemUptime
		let seen = self.seen
		let any = uptime - HandsOn.secondsSinceAnyPress()
		let isHidden = HandsOn.isKeyboardHidden()
		func ago(_ time: TimeInterval) -> String {
			time.isFinite ? String(format: "%.2f s ago", uptime - time) : "never"
		}
		let watching = seen.isWatching ? "watching" : "not watching"
		return "you \(ago(seen.lastAt(any: any, isHidden: isHidden))) · Zen \(ago(seen.zensAt)) · any press \(ago(any))"
			+ " · \(watching)\(isHidden ? " · keys hidden (secure input)" : "")"
	}
}
