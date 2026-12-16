import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Watches the talk & dictation keys in every app with a Quartz event tap. The tap needs Accessibility (which
/// Zen already asks for to control the Mac) and never blocks or changes an event. It runs on its own
/// thread so typing elsewhere never waits on Zen's main thread; routing is pure inside `DictationKeyRouter`
/// and only actual gesture transitions dispatch to main.
final class DictationKeyMonitor {
	/// Main thread.
	var onEvent: ((DictationKeyRouter.Event) -> Void)?
	/// Main thread: the Show Zen chord was held past the 0.3 s shortcut window with no other key.
	var onShowReveal: (() -> Void)?
	/// Main thread: a Show Zen hold ended as `.discard` before reveal (e.g. a shortcut or quick tap).
	var onShowDiscard: ((ShowCancellation) -> Void)?

	/// Main thread, while set: another key or a click came (the key was part of a chord like ⌥←, not a press of its
	/// own). The controller sets it only while it holds a press with no plan, so typing doesn't otherwise reach main.
	var onOtherInput: (() -> Void)? {
		get { lock.withLock { otherInput } }
		set { lock.withLock { otherInput = newValue } }
	}
	private var otherInput: (() -> Void)?

	/// Off in tests, which send their own keys: what you type during a run isn't theirs.
	private let watchesKeyboard: Bool
	private var isInstalled = false
	private var retry: Timer?

	private enum PendingReveal: Equatable {
		case show(Date)
		case brush(Date)

		var deadline: Date {
			switch self {
			case .show(let deadline), .brush(let deadline): return deadline
			}
		}
	}

	/// Guards the router, generation and pending reveal, used by the tap thread and main.
	private let lock = NSLock()
	private var router = DictationKeyRouter()
	private var generation: UInt64 = 0
	private let revealQueue = DispatchQueue(label: "zen.chord.reveal", qos: .userInteractive)
	private var revealTimer: DispatchSourceTimer?
	private var pendingReveal: PendingReveal?

	/// Set before its thread starts, then only read.
	private var tap: CFMachPort?
	private var tapOwner: TapOwner?

	/// What the tap holds on to: the monitor can go while a key is on its way. (It was an unretained pointer, and the
	/// tests, which make many monitors, crashed when someone typed during a run.)
	private final class TapOwner {
		weak var monitor: DictationKeyMonitor?
		private let lock = NSLock()
		private var runLoop: CFRunLoop?

		init(_ monitor: DictationKeyMonitor) { self.monitor = monitor }

		/// The tap's thread, before its run loop starts.
		func runs(on loop: CFRunLoop) { lock.withLock { runLoop = loop } }

		/// The tap is invalid by now: a thread that hasn't begun finds nothing to wait for, and ends by itself.
		func stop() {
			guard let loop = lock.withLock({ runLoop }) else { return }
			CFRunLoopStop(loop)
			CFRunLoopWakeUp(loop)
		}
	}

	init(watchesKeyboard: Bool = true) { self.watchesKeyboard = watchesKeyboard }

	deinit {
		lock.withLock { cancelRevealTimerLocked() }
		retry?.invalidate()
		if let tap {
			CGEvent.tapEnable(tap: tap, enable: false)
			CFMachPortInvalidate(tap)
		}
		tapOwner?.stop()
	}

	/// Main thread. Installs the tap the first time talk-key or dictation is on (retrying until Accessibility is granted).
	func update(settings: DictationSettings, isShowEnabled: Bool = true) {
		let isWatching = lock.withLock { () -> Bool in
			let prev = router.settings
			let prevShow = router.isShowEnabled
			let wasBrushing = router.isBrushActive
			let keyChanged =
				prev.key != settings.key || prev.dictationKey != settings.dictationKey
				|| prev.holdTalksToZen != settings.holdTalksToZen || prev.isEnabled != settings.isEnabled
				|| prevShow != isShowEnabled
			router.update(settings: settings, isShowEnabled: isShowEnabled)
			if !router.isWatching || keyChanged {
				generation &+= 1
				cancelRevealTimerLocked()
			}
			if wasBrushing, !router.isBrushActive {
				syncRevealTimerLocked(now: Date())
				dispatchLocked(.brush(.cancel))
			}
			return router.isWatching
		}
		if isWatching, watchesKeyboard, !isInstalled, retry == nil { installOrRetry() }
	}

	/// Main thread.
	func reset() {
		lock.withLock {
			let wasBrushing = router.isBrushActive
			router.reset()
			generation &+= 1
			cancelRevealTimerLocked()
			if wasBrushing { dispatchLocked(.brush(.cancel)) }
		}
	}

	/// Record recognized speech from the current held Talk session before offering a brush upgrade.
	func noteTalkWords() {
		lock.withLock { router.noteTalkWords() }
	}

	private func installOrRetry() {
		if install() {
			retry?.invalidate()
			retry = nil
			return
		}
		guard retry == nil else { return }
		Log.info(message: "dictation: key monitor waits for Accessibility")
		let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in self?.installOrRetry() }
		RunLoop.main.add(timer, forMode: .common)
		retry = timer
	}

	private func install() -> Bool {
		guard !isInstalled, AXIsProcessTrusted() else { return isInstalled }
		let types: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
		let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
		let callback: CGEventTapCallBack = { _, type, event, info in
			if let info {
				Unmanaged<TapOwner>.fromOpaque(info).takeUnretainedValue().monitor?.handle(type: type, event: event)
			}
			return Unmanaged.passUnretained(event)
		}
		let owner = TapOwner(self)
		let info = Unmanaged.passRetained(owner)  // released by the thread, once nothing more can come
		guard
			let tap = CGEvent.tapCreate(
				tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
				callback: callback, userInfo: info.toOpaque()),
			let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
		else {
			info.release()
			Log.info(message: "dictation: couldn't create the key tap")
			return false
		}
		self.tap = tap
		tapOwner = owner
		isInstalled = true
		let thread = Thread {
			owner.runs(on: CFRunLoopGetCurrent())
			if CFMachPortIsValid(tap) {
				CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
				CGEvent.tapEnable(tap: tap, enable: true)
				CFRunLoopRun()
			}
			info.release()
		}
		thread.name = "zen.dictation-keys"
		thread.qualityOfService = .userInteractive
		thread.start()
		Log.info(message: "dictation: watching the key")
		return true
	}

	/// Tap thread. Only actual gesture transitions dispatch to main.
	private func handle(type: CGEventType, event: CGEvent) {
		switch type {
		case .tapDisabledByTimeout, .tapDisabledByUserInput:
			if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
			return
		default:
			break
		}
		guard !Self.isZens(event: event) else { return }
		receive(type: type, keyCode: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags)
	}

	/// One key, modifier or click, as the tap saw it (tests send them here too).
	func receive(type: CGEventType, keyCode: Int64, flags: CGEventFlags = [], at now: Date = Date()) {
		if type != .flagsChanged { reportOtherInput() }
		route(at: now) { router, at in
			switch type {
			case .flagsChanged: router.flagsChanged(keyCode: keyCode, flags: flags, at: at)
			case .keyDown: router.keyDown(keyCode: keyCode, at: at)
			case .leftMouseDown, .rightMouseDown, .otherMouseDown: router.mouseDown(at: at)
			default: nil
			}
		}
	}

	/// Any thread: tells `onOtherInput`, if set, on main.
	func reportOtherInput() {
		guard let report = onOtherInput else { return }
		DispatchQueue.main.async { report() }
	}

	/// Runs one router step under the monitor lock, updates the pending chord reveal timer, and dispatches
	/// events to the main thread. Internal so unit tests can exercise the reveal timer without an event tap.
	func route(at now: Date = Date(), _ step: (inout DictationKeyRouter, Date) -> DictationKeyRouter.Event?) {
		lock.withLock {
			let routedEvent = step(&router, now)
			syncRevealTimerLocked(now: now)
			if let routedEvent { dispatchLocked(routedEvent, showDiscard: router.showDiscardReason) }
		}
	}

	/// Enqueue under the lock so a timer reveal and the following key or release are delivered in order.
	private func dispatchLocked(_ event: DictationKeyRouter.Event, showDiscard: ShowCancellation? = nil) {
		let gen = generation
		DispatchQueue.main.async { [weak self] in
			guard let self, self.lock.withLock({ self.generation == gen }) else { return }
			if event == .discard, let showDiscard { self.onShowDiscard?(showDiscard) }
			self.onEvent?(event)
		}
	}

	var hasPendingShowReveal: Bool { lock.withLock { router.showRevealDeadline != nil } }
	var hasPendingBrushReveal: Bool { lock.withLock { router.brushRevealDeadline != nil } }

	private func syncRevealTimerLocked(now: Date) {
		let pending =
			router.showRevealDeadline.map(PendingReveal.show) ?? router.brushRevealDeadline.map(PendingReveal.brush)
		guard pending != pendingReveal else { return }
		cancelRevealTimerLocked()
		guard let pending else { return }
		pendingReveal = pending
		let gen = generation
		let delay = max(0, pending.deadline.timeIntervalSince(now))
		let timer = DispatchSource.makeTimerSource(queue: revealQueue)
		timer.schedule(deadline: .now() + delay, leeway: .milliseconds(5))
		timer.setEventHandler { [weak self] in self?.fireReveal(for: gen, expected: pending) }
		revealTimer = timer
		timer.resume()
	}

	private func cancelRevealTimerLocked() {
		revealTimer?.cancel()
		revealTimer = nil
		pendingReveal = nil
	}

	private func fireReveal(for gen: UInt64, expected: PendingReveal) {
		lock.withLock {
			guard generation == gen, pendingReveal == expected else { return }
			cancelRevealTimerLocked()
			guard router.isWatching else { return }
			let now = max(Date(), expected.deadline)
			switch expected {
			case .show:
				guard router.revealShow(at: now) else { return }
				DispatchQueue.main.async { [weak self] in
					guard let self, self.lock.withLock({ self.generation == gen }) else { return }
					self.onShowReveal?()
				}
			case .brush:
				if let event = router.revealBrush(at: now) { dispatchLocked(event) }
			}
		}
	}

	/// Zen's own keys and clicks (a task at work, a paste). One within a tap of pressing the key read as a shortcut, so
	/// while Zen typed, holding the key to talk to it ("wait, stop") was dropped each time.
	static func isZens(event: CGEvent) -> Bool { HandsOn.isZens(event: event) }
}

/// How macOS's own fn / 🌐 key action is set: anything but "Do Nothing" also fires when you dictate with fn.
enum GlobeKeyAction {
	/// System Settings → Keyboard → "Press 🌐 key to" is "Do Nothing".
	static var isDoingNothing: Bool {
		let value = CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString)
		return (value as? Int) == 0
	}

	static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!
}
