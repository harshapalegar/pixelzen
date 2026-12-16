import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Sees and operates the Mac for the brain: screenshots, pointer, keyboard, clipboard, apps.
///
/// Runs in the app because the app holds the Accessibility and Screen Recording grants. Actions
/// run one at a time on their own queue (they sleep between events); results come back on main.
final class ComputerControl {
	/// Returned when the user took the mouse or keyboard back; the model stops using the screen until the next request.
	static let yieldRefusal =
		"The user took the mouse back. Stop using the screen, say in a few words what's left, and wait."

	/// Called on main around a capture, so Zen's own voice bar can stay out of the picture.
	var onCapturing: ((Bool) -> Void)?
	/// Called on main around key presses Zen sends, so its own hotkeys (Esc, ⌘J) don't catch them.
	var onSendingKeys: ((Bool) -> Void)?
	/// Called on main as each action that looks at or acts on the screen starts, with the display it's on (by name) and
	/// who it's for (a task's id, or "" for your own request): the glow around that screen shows while Zen works on it,
	/// and Esc stops whoever it is.
	var onActing: ((_ display: String, _ owner: String) -> Void)?
	/// Zen's own pointer overlay, replaced by a fake in tests.
	var pointer: ZenPointerShowing = ZenPointer.shared
	/// Configured glide pace, read on the main thread before each pointer move.
	var pointerPace: () -> PointerPace
	/// The controls listed lately: press and type_into take their numbers.
	private var lists = ControlLists()

	private let queue = DispatchQueue(label: "zen.control", qos: .userInitiated)
	/// What each conversation points by. A task and the conversation can use the screen at the same time: with one
	/// screenshot between them, your "what's this window?" moved where the task's next click landed.
	private struct View {
		/// What its latest screenshot showed; click coordinates are relative to it.
		var mapping: ScreenMapping?
		/// The display it chose with `switch_display`, or nil to follow the frontmost window.
		var pinnedDisplayName: String?
		/// The latest display screenshot of this request, redacted and without marks, for a sketch's replay. Kept as an
		/// image and encoded only if a sketch is saved, so screenshots cost no extra encode.
		var latestRedactedDisplay: (image: CGImage, frame: CGRect)?
	}
	private var views: [String: View] = [:]

	/// One call from the brain.
	private struct Request {
		/// Who it's for: the conversation (""), or a task's id.
		var owner = ""
		/// How often everything, and this owner, had been stopped when it came in.
		var stops = 0
		var ownerStops = 0
		/// How often this owner had yielded to the user when it came in.
		var ownerYields = 0
		/// When the brain gives up on it.
		var deadline = Date.distantFuture
	}
	/// The call being carried out (on `queue`).
	private var current = Request()
	private var stops = 0
	private var ownerStops: [String: Int] = [:]
	private var ownerYields: [String: Int] = [:]
	/// Owners that yielded to the user's hand on the mouse or keyboard, refused until `startsOver(owner:)` (under `stopLock`).
	private var yieldedOwners: Set<String> = []
	/// Who was stopped: what they ask for after the stop is refused until they're carried on (under `stopLock`).
	private var gate = ControlGate()
	private let stopLock = NSLock()
	/// Nesting depth of acting steps currently showing Zen's pointer (on `queue`), so batches call `begin`/`rest` once.
	private var pointerDepth = 0
	/// Who holds the left button down.
	private var leftButtonOwner: String?
	/// Longer than this and the brain has told the model that the Mac didn't respond (120 s in control.ts): what's left
	/// of the call is dropped, rather than carried out on top of the model's next try.
	private let patience: TimeInterval
	/// Where each conversation was working, so that its keys go there (on `queue`).
	private var target = TypingTarget()
	/// The app whose controls the action under way reads or presses (on `queue`).
	private var worked: NSRunningApplication?
	/// How events reach the Mac, and whether they may; tests have their own (and what each conversation saw last).
	private let post: (CGEvent) -> Void
	private let isTrusted: () -> Bool
	/// What's in front and when the Mac last moved to another Space (both asked on main), when you last pressed something
	/// yourself, whether a window is on screen, and whether the screen is locked.
	private let front: () -> Front?
	private let spaceAt: () -> Date
	private let handsOnAt: () -> Date
	private let isShown: (CGWindowID) -> Bool
	private let isLocked: () -> Bool
	private let reduceMotion: () -> Bool
	private let readCursor: () -> CGPoint
	private let pauseFor: (TimeInterval) -> Void
	/// The clipboard (a test's own in tests), and what it held before Zen's copies and writes (on main).
	private let pasteboard: NSPasteboard
	private var clipboard = ClipboardKeep()

	/// A test that gives `front` gives the rest of the Mac too: no Space moves, and every window it names on screen.
	init(
		patience: TimeInterval = 110, post: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) },
		isTrusted: @escaping () -> Bool = { AXIsProcessTrusted() }, mappings: [String: ScreenMapping] = [:],
		front: (() -> Front?)? = nil, spaceAt: (() -> Date)? = nil,
		handsOnAt: @escaping () -> Date = { HandsOn.lastAt() },
		isShown: ((CGWindowID) -> Bool)? = nil,
		isLocked: @escaping () -> Bool = { WakeEnvironment.isScreenLockedNow() || LockScreen.isInFront() },
		pasteboard: NSPasteboard = .general,
		pointer: ZenPointerShowing = ZenPointer.shared,
		pointerPace: (() -> PointerPace)? = nil,
		reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
		cursor: @escaping () -> CGPoint = { CGEvent(source: nil)?.location ?? .zero },
		sleep: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
	) {
		self.patience = patience
		self.post = post
		self.isTrusted = isTrusted
		self.handsOnAt = handsOnAt
		self.isLocked = isLocked
		self.pasteboard = pasteboard
		self.pointer = pointer
		self.reduceMotion = reduceMotion
		self.readCursor = cursor
		self.pauseFor = sleep
		if let front {
			self.front = front
			self.spaceAt = spaceAt ?? { .distantPast }
			self.isShown = isShown ?? { _ in true }
			self.pointerPace = pointerPace ?? { .instant }
		} else {
			let watch = FrontWatch.shared
			self.front = { watch.now() }
			self.spaceAt = spaceAt ?? { watch.spaceAt }
			self.isShown = isShown ?? { Front.isShown(window: $0) }
			self.pointerPace = pointerPace ?? { ZenPointer.shared.pace }
		}
		views = mappings.mapValues { View(mapping: $0) }
	}

	/// You asked `owner` (a task, or nil for the conversation) for something new: stopped, it's carried on.
	func startsOver(owner: String?) {
		carryOn(owner: owner)
		queue.async {
			let key = owner ?? ""
			self.target.startsOver(key)
			self.views[key]?.latestRedactedDisplay = nil
		}
	}

	/// `owner` may act again after a stop (`ControlGate`) or takeover yield, with nothing else changed.
	func carryOn(owner: String?) {
		let key = owner ?? ""
		stopLock.withLock {
			gate.carryOn(key)
			yieldedOwners.remove(key)
		}
	}

	/// You told task `owner` to go on after taking the mouse back from it (through the conversation, or a message). Only
	/// the takeover is lifted: one you stopped stays stopped.
	func resumeAfterYield(owner: String) {
		let hadYielded = stopLock.withLock { yieldedOwners.remove(owner) != nil }
		guard hadYielded else { return }
		Log.info(message: "control: task \(owner) has the screen again")
		queue.async {
			self.target.startsOver(owner)
			self.views[owner]?.latestRedactedDisplay = nil
		}
	}

	/// What the brain says of task `job`: whether it's going. Its word that a stopped task runs again opens the gate.
	func brainSays(job: String, isGoing: Bool) { stopLock.withLock { gate.brainSays(job: job, isGoing: isGoing) } }

	/// The brain restarted: nothing of the old one's is still on its way.
	func brainRestarted() { stopLock.withLock { gate.brainRestarted() } }

	/// Whether what `owner` asks for is done now, or refused because it was stopped or yielded.
	func allows(owner: String?) -> Bool {
		let key = owner ?? ""
		return stopLock.withLock { gate.allows(key) && !yieldedOwners.contains(key) }
	}

	/// The user took the mouse or keyboard back: stop `owner`'s in-flight step at the next `keepGoing()` and refuse
	/// further steps for `owner` until `startsOver(owner:)`.
	func yield(owner: String?) {
		let key = owner ?? ""
		stopLock.lock()
		yieldedOwners.insert(key)
		ownerYields[key, default: 0] += 1
		stopLock.unlock()
		queue.async {
			guard let holder = self.leftButtonOwner, holder == key else { return }
			self.leftButtonOwner = nil
			self.postMouse(type: .leftMouseUp, at: self.cursorLocation)
		}
	}

	/// `owner` used a tool that isn't one of these: a command or a script can open apps as well.
	func usedAnotherTool(owner: String?) { queue.async { self.target.usedAnotherTool(owner ?? "") } }

	/// You had Zen itself open something.
	func youSwitched() { queue.async { self.target.youSwitched() } }

	/// `owner`: the task it's for, or nil for the conversation. Refused, not done, once `owner` was stopped or yielded.
	func perform(action: ControlAction, owner: String? = nil, completion: @escaping (ControlResult) -> Void) {
		let request: Request
		switch makeRequest(owner: owner ?? "") {
		case .allowed(let made):
			request = made
		case .stopped:
			let who = owner.flatMap { $0.isEmpty ? nil : "task \($0)" } ?? "your request"
			Log.info(message: "control \(action.name.rawValue) refused: \(who) was stopped")
			DispatchQueue.main.async { completion(ControlResult(text: ControlGate.refusal, isError: true)) }
			return
		case .yielded:
			let who = owner.flatMap { $0.isEmpty ? nil : "task \($0)" } ?? "your request"
			Log.info(message: "control \(action.name.rawValue) refused: \(who) yielded to the user")
			DispatchQueue.main.async { completion(ControlResult(text: Self.yieldRefusal, isError: true)) }
			return
		}
		queue.async {
			self.current = request
			var result: ControlResult
			do {
				result = try self.run(action: action)
			} catch let error as ControlError {
				result = ControlResult(text: error.message, isError: true, needs: error.needs)
			} catch {
				result = ControlResult(text: "\(error)", isError: true)
			}
			DispatchQueue.main.async { completion(result) }
		}
	}

	/// The user pressed stop, or stopped one task (`owner`): nothing further is clicked or typed for it, the rest of
	/// what's being typed included, and a key or button held for it is let go. What it asks for after this is refused
	/// until it's carried on; a stop of everything ends what every task is doing now, and refuses your request's.
	func cancel(owner: String? = nil) {
		stopLock.lock()
		if let owner { ownerStops[owner, default: 0] += 1 } else { stops += 1 }
		gate.stop(owner ?? "")
		stopLock.unlock()
		queue.async {
			guard let holder = self.leftButtonOwner, owner == nil || owner == holder else { return }
			self.leftButtonOwner = nil
			self.postMouse(type: .leftMouseUp, at: self.cursorLocation)
		}
	}

	/// The app is quitting: what's held is let go first, or the Mac is left with a key or the button stuck down.
	func shutDown() {
		cancel()
		pointer.end()
		let isDone = DispatchSemaphore(value: 0)
		queue.async { isDone.signal() }
		_ = isDone.wait(timeout: .now() + 0.5)
	}

	private enum RequestCheck {
		case allowed(Request)
		case stopped
		case yielded
	}

	/// The call as it comes in, or why `owner` was refused.
	private func makeRequest(owner: String) -> RequestCheck {
		stopLock.lock()
		defer { stopLock.unlock() }
		guard gate.allows(owner) else { return .stopped }
		guard !yieldedOwners.contains(owner) else { return .yielded }
		return .allowed(
			Request(
				owner: owner, stops: stops, ownerStops: ownerStops[owner] ?? 0,
				ownerYields: ownerYields[owner] ?? 0, deadline: Date().addingTimeInterval(patience)))
	}

	/// The user stopped the call being carried out.
	private var isStopped: Bool {
		stopLock.lock()
		defer { stopLock.unlock() }
		return stops != current.stops || (ownerStops[current.owner] ?? 0) != current.ownerStops
	}

	/// The user took the mouse or keyboard back while this call was in flight.
	private var isYielded: Bool {
		stopLock.lock()
		defer { stopLock.unlock() }
		return (ownerYields[current.owner] ?? 0) != current.ownerYields
	}

	/// Throws once the user took over or stopped the call, or the brain has given up on it. Checked before each action,
	/// and within those that take a while.
	private func keepGoing() throws {
		if isYielded { throw ControlError(message: Self.yieldRefusal) }
		if isStopped { throw ControlError(message: "Stopped by the user.") }
		guard Date() < current.deadline else {
			throw ControlError(message: "This took too long, so it was stopped here.")
		}
	}

	private var mapping: ScreenMapping? {
		get { views[current.owner]?.mapping }
		set { views[current.owner, default: View()].mapping = newValue }
	}

	private var pinnedDisplayName: String? {
		get { views[current.owner]?.pinnedDisplayName }
		set { views[current.owner, default: View()].pinnedDisplayName = newValue }
	}

	// MARK: Actions

	private func run(action: ControlAction) throws -> ControlResult {
		try keepGoing()
		if action.name.sendsEvents { try requireUnlocked() }
		if action.name.isOnScreen {
			let display = targetDisplay().name
			let owner = current.owner
			DispatchQueue.main.async { self.onActing?(display, owner) }
		}
		let showsPointer = action.usesPointer && isTrusted()
		if showsPointer {
			if pointerDepth == 0 { pointer.begin(owner: current.owner) }
			pointerDepth += 1
		}
		defer {
			if showsPointer {
				pointerDepth -= 1
				if pointerDepth == 0, !isStopped, !isYielded { pointer.rest() }
			}
		}
		let started = Date()
		let before = action.name.sendsKeys || action.name == .press ? onMain(front) : nil
		worked = nil
		let result = try carryOut(action)
		notePlace(after: action.name, before: before, started: started)
		return result
	}

	/// Where the conversation works now (`TypingTarget`).
	private func notePlace(after name: ControlAction.Name, before: Front?, started: Date) {
		if name == .wait { return target.waited(current.owner) }
		guard name.isLook || name.isAct else { return }
		let now = onMain(front)
		if now?.pid == ProcessInfo.processInfo.processIdentifier {
			// Zen's own window: it isn't known which app the conversation means.
			return target.was(current.owner, at: nil, isAct: name.isAct)
		}
		// Another app came to the front: you switched as the keys were sent, or that was what they did.
		let youPressed = handsOnAt() > started
		if let worked, worked.processIdentifier != now?.pid {
			guard name.isAct else { return }  // read in the background: that says nothing about what's in front
			let wasInFront = name == .typeInto || before?.pid == worked.processIdentifier
			if youPressed || !wasInFront { return target.worksBehind(current.owner, app: worked) }
		} else if name.sendsKeys, youPressed, let before, before.pid != now?.pid {
			return target.was(current.owner, at: before, isAct: true, now: started)
		}
		target.was(current.owner, at: now, isAct: name.isAct)
	}

	private func carryOut(_ action: ControlAction) throws -> ControlResult {
		switch action.name {
		case .guideSteps:
			guard let id = action.walkthroughID, let steps = action.steps else {
				throw ControlError(message: "guide_steps needs a plan.")
			}
			let job = current.owner.isEmpty ? nil : current.owner
			return try onMain {
				try MainActor.assumeIsolated {
					ControlResult(text: try WalkthroughSession.shared.start(id: id, instructions: steps, job: job))
				}
			}
		case .pointAt:
			let job = current.owner.isEmpty ? nil : current.owner
			if let step = action.step {
				try onMain {
					try MainActor.assumeIsolated {
						try WalkthroughSession.shared.checkPoint(step, id: action.walkthroughID, job: job)
					}
				}
			}
			let selection = try PointTarget.Selection(element: action.element, coordinate: action.coordinate)
			if case .element = selection { try requireAccessibility() }
			guard let caption = action.caption else { throw ControlError(message: "point_at needs a caption.") }
			let result = try PointTarget.resolve(
				selection, caption: caption, say: action.say, step: action.step,
				lists: lists, mapping: mapping, displays: displays().map(\.frame), hasAccessibility: isTrusted())
			let reader =
				result.step == nil
				? nil
				: onMain {
					MainActor.assumeIsolated { WalkthroughSession.shared.makeReader(for: result) }
				}
			let before = reader?.read()
			try keepGoing()
			try onMain {
				try MainActor.assumeIsolated {
					if result.step != nil {
						try WalkthroughSession.shared.show(
							result, id: action.walkthroughID, job: job, reader: reader, before: before)
					} else {
						PointSession.shared.show(result, speaks: job == nil)
					}
				}
			}
			return ControlResult(text: result.answer)
		case .sketch:
			return try sketch(action: action)
		case .uiElements:
			try requireAccessibility()
			let (app, window) = try appWindow(named: action.app)
			let scope = UIElements.Scope(rawValue: action.scope ?? "auto") ?? .auto
			return ControlResult(text: describe(makeList(app: app, window: window, filter: action.text, scope: scope)))
		case .openSettingsPane:
			try requireAccessibility()
			guard let pane = action.pane.flatMap(SettingsPane.lookup) else {
				let options = SettingsPane.all.map(\.name).joined(separator: ", ")
				throw ControlError(message: "Choose a System Settings pane from \(options).")
			}
			guard !NeverLookAt.contains(bundleID: SettingsPaneNavigation.bundleID) else {
				throw ControlError(message: "PixelZen is set never to look at System Settings.")
			}
			guard let (app, window) = try SettingsPaneNavigation.open(pane, check: keepGoing) else {
				throw ControlError(message: "Zen couldn't open \(pane.name) in System Settings.")
			}
			try keepGoing()
			worked = app
			Log.info(message: "guide: settings pane \(pane.name)")
			return ControlResult(text: describe(makeList(app: app, window: window, filter: nil, scope: .auto)))
		case .press:
			try requireAccessibility()
			let (list, element) = try listedElement(action.element, isApproved: action.approved == true)
			worked = list.app
			let name = "[\(action.element ?? 0)] \(element.kind) \"\(element.label)\""
			// Zen's pointer gets there first, so the press lands as it arrives.
			if let reachFrame = onScreenFrame(of: element) { try reach(reachFrame, kind: .press) }
			let report: String
			switch UIElements.press(element) {
			case .done:
				report = "Pressed \(name)."
			case .noAnswer:
				report =
					"Pressed \(name). The app hasn't answered yet: a menu or a dialog it opened may be waiting, or it's "
					+ "busy. Look at what's there now before pressing it again."
			case .unsupported:
				try click(element: element, app: list.app)
				report = "Clicked \(name)."
			}
			return ControlResult(text: afterAction(report, in: list, acted: element, settle: true))
		case .typeInto:
			try requireAccessibility()
			let number = action.element ?? 0
			let (list, element) = try listedElement(action.element, isApproved: action.approved == true)
			worked = list.app
			guard let text = action.text, !text.isEmpty else { throw ControlError(message: "type_into needs text.") }
			let isBrought = try bringForward(app: list.app, window: list.window)
			if let reachFrame = onScreenFrame(of: element) { try reach(reachFrame, kind: .type) }
			let focused = UIElements.focus(element)
			if !focused, UIElements.press(element) == .unsupported {
				try click(element: element, app: list.app)
			}
			pause(seconds: (!isBrought && focused) ? 0.04 : 0.15)
			// A window it brought from another Space is still on its way for a moment.
			_ = try type(text: text, settlesUntil: isBrought ? Date().addingTimeInterval(1) : .distantPast)
			var report = "Typed into [\(number)] \(element.kind) \"\(element.label)\"."
			// Read it back: the words should be in the field now (unless Return sent them on, or it's a password).
			let typed = text.trimmingCharacters(in: .newlines)
			if element.kind != "password field", !text.hasSuffix("\n"), let now = UIElements.currentValue(element) {
				report +=
					now.contains(typed)
					? " It now reads \"\(UIElements.cleaned(now, limit: 120) ?? "")\"."
					: " Check it: the field reads \"\(UIElements.cleaned(now, limit: 120) ?? "")\"."
			}
			return ControlResult(text: afterAction(report, in: list, settle: text.hasSuffix("\n")))
		case .readText:
			try requireAccessibility()
			let (_, window) = try appWindow(named: action.app)
			let text = UIElements.text(window: window)
			return ControlResult(
				text: text.isEmpty ? "No text Accessibility can read there. Take a screenshot instead." : text)
		case .readDocument:
			return try DocumentReader.perform(
				path: action.path, section: action.section, hasAccessibility: isTrusted())
		case .macControl:
			guard let command = ControlAction.quickCommand(action.command, value: action.text) else {
				throw ControlError(
					message: "mac_control couldn't do \(action.command ?? "that") with \"\(action.text ?? "")\".")
			}
			guard let reply = command.run() else { throw ControlError(message: "That didn't work on this Mac.") }
			return ControlResult(text: reply.isEmpty ? "Done." : reply)
		case .frontWindow:
			try requireScreenRecording()
			guard let window = frontWindow(),
				let bounds = window[kCGWindowBounds] as? [String: Any],
				let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
				let id = window[kCGWindowNumber] as? CGWindowID,
				let pid = window[kCGWindowOwnerPID] as? pid_t
			else { throw ControlError(message: "The frontmost app has no visible window to capture.") }
			let name = window[kCGWindowOwnerName] as? String ?? "Front window"
			let owner = NSRunningApplication(processIdentifier: pid)
			let label = try Redaction.captureLabel(
				bundleID: owner?.bundleIdentifier, name: name, alternateName: owner?.localizedName
			) { window[kCGWindowName] as? String ?? "" }
			return try screenshot(frame: frame, name: label, windowID: id, appName: owner?.localizedName ?? name)
		case .screenshot:
			return try action.marks == true ? markedScreenshot() : screenshot()
		case .zoom:
			return try zoom(region: action.region)
		case .leftClick:
			return try click(action: action, button: .left, count: 1, label: "Left-clicked")
		case .rightClick:
			return try click(action: action, button: .right, count: 1, label: "Right-clicked")
		case .middleClick:
			return try click(action: action, button: .center, count: 1, label: "Middle-clicked")
		case .doubleClick:
			return try click(action: action, button: .left, count: 2, label: "Double-clicked")
		case .tripleClick:
			return try click(action: action, button: .left, count: 3, label: "Triple-clicked")
		case .leftClickDrag:
			return try drag(action: action)
		case .leftMouseDown:
			try requireAccessibility()
			guard leftButtonOwner == nil else { throw ControlError(message: "The left button is already held.") }
			try requireSameScreen()
			let point = cursorLocation
			postMouse(type: .leftMouseDown, at: point)
			pointer.pressed(at: point)
			leftButtonOwner = current.owner
			return ControlResult(text: "Left button pressed and held.")
		case .leftMouseUp:
			try requireAccessibility()
			postMouse(type: .leftMouseUp, at: cursorLocation)
			leftButtonOwner = nil
			return ControlResult(text: "Left button released.")
		case .mouseMove:
			try requireAccessibility()
			let point = try screenPoint(coordinate: action.coordinate)
			try movePointer(to: point, isDragging: leftButtonOwner != nil)
			pause(seconds: 0.04)
			return ControlResult(text: "Moved the pointer to \(describe(coordinate: action.coordinate)).")
		case .scroll:
			return try scroll(action: action)
		case .type:
			try leaveZen()
			try requireSameFront()
			return try type(text: action.text)
		case .key:
			try leaveZen()
			try requireSameFront()
			return try key(action: action)
		case .holdKey:
			try leaveZen()
			try requireSameFront()
			return try holdKey(action: action)
		case .cursorPosition:
			let point = currentMapping().imagePoint(screen: cursorLocation)
			return ControlResult(text: "The pointer is at (\(Int(point.x)), \(Int(point.y))).")
		case .openApplication:
			return try openApplication(name: action.app)
		case .readClipboard:
			return ControlResult(text: onMain { ClipboardText.read(pasteboard) })
		case .writeClipboard:
			guard let text = action.text else { throw ControlError(message: "write_clipboard needs text.") }
			let said = onMain { clipboard.write(text, to: pasteboard) }
			forgetClipboardLater()
			return ControlResult(text: said)
		case .wait:
			let seconds = min(max(action.duration ?? 1, 0), 30)
			let end = Date().addingTimeInterval(seconds)
			while Date() < end {
				try keepGoing()
				pause(seconds: min(0.1, max(0, end.timeIntervalSinceNow)))
			}
			return ControlResult(text: "Waited \(String(format: "%.1f", seconds)) seconds.")
		case .switchDisplay:
			return try switchDisplay(name: action.display)
		case .batch:
			return try batch(actions: action.actions)
		}
	}

	private func batch(actions: [ControlAction]?) throws -> ControlResult {
		guard let actions, !actions.isEmpty else { throw ControlError(message: "computer_batch needs actions.") }
		var combined = ControlResult(text: "")
		var lines: [String] = []
		for (index, action) in actions.enumerated() {
			do {
				let result = try run(action: action)
				lines.append("\(index + 1). \(result.text)")
				combined.imagePaths += result.imagePaths
				combined.sent += result.sent
			} catch {
				// Like a person would: stop at the first thing that goes wrong.
				let message = (error as? ControlError)?.message ?? "\(error)"
				lines.append("\(index + 1). \(action.name.rawValue) failed: \(message)")
				lines.append("Stopped: the remaining \(actions.count - index - 1) action(s) were not run.")
				combined.isError = true
				break
			}
		}
		combined.text = lines.joined(separator: "\n")
		return combined
	}

	// MARK: Sketch

	private func sketch(action: ControlAction) throws -> ControlResult {
		guard let shapes = action.shapes, !shapes.isEmpty else {
			throw ControlError(message: "sketch needs 1 to \(SketchTarget.maxShapes) shapes.")
		}
		if SketchTarget.needsAccessibility(shapes) { try requireAccessibility() }
		let reduced = onMain { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
		let resolved = try SketchTarget.resolve(
			shapes: shapes,
			caption: action.caption,
			add: action.add ?? false,
			lists: lists,
			mapping: mapping,
			displays: displays().map(\.frame),
			hasAccessibility: isTrusted(),
			reduceMotion: reduced)
		try keepGoing()
		let archive = sketchArchiveContext(displayFrame: resolved.displayFrame)
		onMain { MainActor.assumeIsolated { SketchSession.shared.show(resolved, archive: archive) } }
		return ControlResult(text: resolved.answer)
	}

	/// Builds the redacted background screenshot for thread replay (S4): reuses this request's latest display
	/// screenshot when present, else captures via the same redacted `capture(...)` path. Never unredacted; never sent.
	private func sketchArchiveContext(displayFrame: CGRect) -> SketchSession.ArchiveContext? {
		let job = current.owner.isEmpty ? nil : current.owner
		guard let sessionId = SketchStore.currentSessionId(job: job) else { return nil }
		if let cached = views[current.owner]?.latestRedactedDisplay, cached.frame == displayFrame,
			let jpeg = Self.encodeJPEG(cached.image)
		{
			return SketchSession.ArchiveContext(sessionId: sessionId, screenshotJPEG: jpeg)
		}
		guard CGPreflightScreenCaptureAccess() else { return nil }
		do {
			let captured = try capture(rect: displayFrame, maxEdge: ScreenMapping.maxImageEdge)
			ScreenshotFile.remove([captured.path])
			views[current.owner, default: View()].latestRedactedDisplay = (captured.redacted, displayFrame)
			guard let jpeg = Self.encodeJPEG(captured.redacted) else { return nil }
			return SketchSession.ArchiveContext(sessionId: sessionId, screenshotJPEG: jpeg)
		} catch {
			Log.info(message: "sketch: replay capture skipped (\(error))")
			return nil
		}
	}

	// MARK: Seeing

	private func screenshot() throws -> ControlResult {
		try requireScreenRecording()
		let display = targetDisplay()
		return try screenshot(frame: display.frame, name: display.name)
	}

	/// A screenshot of the front window's display with a numbered box on each visible control, and the list: look,
	/// then press or type_into by number, with no coordinates (docs/zen/SCREEN-CONTROL-PLAN.md §6).
	private func markedScreenshot() throws -> ControlResult {
		try requireScreenRecording()
		try requireAccessibility()
		let (app, window) = try appWindow(named: nil)
		let list = makeList(app: app, window: window, filter: nil, scope: .auto)
		let marks = zip(list.numbers, list.listing.elements).compactMap { number, element in
			element.isVisible ? element.frame.map { (number, $0) } : nil
		}
		let display = targetDisplay()
		var result = try screenshot(frame: display.frame, name: display.name, marks: marks, appName: app.localizedName)
		result.text += "\n\(UIElements.marksIntro)\n" + describe(list)
		return result
	}

	private func screenshot(
		frame: CGRect, name: String, windowID: CGWindowID? = nil, marks: [(Int, CGRect)] = [],
		appName: String? = nil
	) throws -> ControlResult {
		let planned = ScreenMapping(frame: frame, displayName: name)
		let image = try capture(
			rect: frame, maxEdge: max(planned.imageSize.width, planned.imageSize.height), windowID: windowID,
			marks: marks)
		mapping = ScreenMapping(frame: frame, scale: image.size.width / frame.width, displayName: name)
		if windowID == nil {
			views[current.owner, default: View()].latestRedactedDisplay = (image.redacted, frame)
		}
		var text = "Screenshot of \(name), \(Int(image.size.width))x\(Int(image.size.height)) pixels. "
		text += "Coordinates for clicks are pixels in this image."
		let frontApp = onMain { UIElements.frontApp()?.localizedName }
		if let frontApp {
			text += " Frontmost app: \(frontApp)."
		}
		let others = displays().map(\.name).filter { $0 != name }
		if !others.isEmpty { text += " Other displays: \(others.joined(separator: ", "))." }
		let item = SentItem.from(
			kind: windowID == nil ? .screenshot : .window,
			plan: image.plan,
			app: appName ?? frontApp,
			detail: image.drewMarks ? "marks on" : nil)
		return ControlResult(text: text, imagePaths: [image.path], sent: [item])
	}

	private func zoom(region: [Double]?) throws -> ControlResult {
		try requireScreenRecording()
		guard let region, region.count == 4 else {
			throw ControlError(message: "zoom needs region [x0, y0, x1, y1] in screenshot pixels.")
		}
		let mapping = currentMapping()
		let a = mapping.screenPoint(imageX: min(region[0], region[2]), imageY: min(region[1], region[3]))
		let b = mapping.screenPoint(imageX: max(region[0], region[2]), imageY: max(region[1], region[3]))
		let rect = CGRect(x: a.x, y: a.y, width: max(b.x - a.x, 8), height: max(b.y - a.y, 8))
		let image = try capture(rect: rect, maxEdge: ScreenMapping.maxImageEdge)
		let app = appUnder(rect: rect) ?? onMain { UIElements.frontApp()?.localizedName }
		let item = SentItem.from(kind: .zoom, plan: image.plan, app: app)
		return ControlResult(
			text: "Zoomed view of that region. Click coordinates still refer to the full screenshot, not this image.",
			imagePaths: [image.path], sent: [item])
	}

	/// What was shown with ⌥⌘ where there was no control (SHOW-ME-PLAN §9a): a picture of the area through the
	/// screenshot path, so it's redacted (§7) and Zen's own windows stay out. Blocks: call it off the main thread.
	func captureShown(rect: CGRect) throws -> (path: String, sent: SentItem) {
		try requireScreenRecording()
		let image = try capture(rect: rect, maxEdge: 640)
		let app = appUnder(rect: rect) ?? onMain { UIElements.frontApp()?.localizedName }
		return (image.path, SentItem.from(kind: .crop, plan: image.plan, app: app))
	}

	/// The visible app under the centre of `rect` (or intersecting it), skipping Zen and blocked apps.
	private func appUnder(rect: CGRect) -> String? {
		let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
		guard let infos = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
		let me = ProcessInfo.processInfo.processIdentifier
		let neverLookAt = NeverLookAt.added
		let center = CGPoint(x: rect.midX, y: rect.midY)
		var fallback: String?
		for info in infos {
			guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != me,
				(info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
				let layer = info[kCGWindowLayer as String] as? Int, layer >= 0, layer < RingWindow.dockLevel,
				let bounds = info[kCGWindowBounds as String] as? NSDictionary,
				let frame = CGRect(dictionaryRepresentation: bounds), !frame.isEmpty
			else { continue }
			let owner = info[kCGWindowOwnerName as String] as? String ?? ""
			let app = NSRunningApplication(processIdentifier: pid)
			if NeverLookAt.contains(bundleID: app?.bundleIdentifier, owner: owner, added: neverLookAt) { continue }
			let name = (app?.localizedName ?? owner).trimmingCharacters(in: .whitespacesAndNewlines)
			guard !name.isEmpty else { continue }
			if frame.contains(center) { return name }
			if fallback == nil, frame.intersects(rect) { fallback = name }
		}
		return fallback
	}

	/// Captures a rectangle (global points) as a JPEG whose longer edge is at most `maxEdge` pixels.
	private func capture(
		rect: CGRect, maxEdge: CGFloat, windowID: CGWindowID? = nil, marks: [(Int, CGRect)] = []
	) throws -> (
		path: String, size: CGSize, plan: Redaction.Plan, drewMarks: Bool, redacted: CGImage
	) {
		onMain { self.onCapturing?(true) }
		defer { onMain { self.onCapturing?(false) } }
		// Control actions run on a serial worker queue. Keep the main run loop available for ScreenCaptureKit.
		let finished = DispatchSemaphore(value: 0)
		var captured: Result<(CGImage, Redaction.Plan, CGRect), Error>?
		Task {
			defer { finished.signal() }
			do {
				guard AXIsProcessTrusted() else { throw ControlError(message: Redaction.refusal) }
				let neverLookAt = NeverLookAt.added
				let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
				let filter: SCContentFilter
				let source: CGRect
				let config = SCStreamConfiguration()
				if let windowID {
					guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
						throw ControlError(message: "The front window closed before it could be captured.")
					}
					guard let owner = window.owningApplication, window.frame == rect else {
						throw ControlError(message: Redaction.refusal)
					}
					try Redaction.requireCaptureOwner(bundleID: owner.bundleIdentifier, name: owner.applicationName)
					filter = SCContentFilter(desktopIndependentWindow: window)
					config.ignoreShadowsSingleWindow = true
					source = rect
				} else {
					guard
						let display = content.displays.max(by: {
							rect.intersection($0.frame).area < rect.intersection($1.frame).area
						}), display.frame.intersects(rect)
					else {
						throw ControlError(message: "The display is no longer available.")
					}
					// Zen's own windows (the island, the desktop Zen, its bubbles) are left out of every screenshot, so
					// they never have to hide (the desktop Zen used to vanish for each one, flickering through tasks).
					let excluded = content.applications.filter {
						$0.processID == ProcessInfo.processInfo.processIdentifier
							|| NeverLookAt.contains(
								bundleID: $0.bundleIdentifier, owner: $0.applicationName, added: neverLookAt)
					}
					filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
					source = rect.intersection(display.frame)
					config.sourceRect = source.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
				}
				let scale = min(CGFloat(filter.pointPixelScale), maxEdge / max(source.width, source.height))
				config.width = max(1, Int((source.width * scale).rounded()))
				config.height = max(1, Int((source.height * scale).rounded()))
				config.showsCursor = false
				let started = ProcessInfo.processInfo.systemUptime
				guard let windows = Redaction.onScreenWindows(in: source, windowID: windowID, neverLookAt: neverLookAt),
					let before = Redaction.inspect(windows, neverLookAt: neverLookAt, budget: Redaction.fieldBudget),
					Redaction.onScreenWindows(in: source, windowID: windowID, neverLookAt: neverLookAt) == windows
				else { throw ControlError(message: Redaction.refusal) }
				let remaining = Redaction.fieldBudget - (ProcessInfo.processInfo.systemUptime - started)
				guard remaining > 0 else { throw ControlError(message: Redaction.refusal) }
				let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
				guard
					let afterWindows = Redaction.onScreenWindows(
						in: source, windowID: windowID, neverLookAt: neverLookAt),
					windows == afterWindows, NeverLookAt.added == neverLookAt,
					let after = Redaction.inspect(
						afterWindows, neverLookAt: neverLookAt, budget: remaining, previous: before),
					Redaction.onScreenWindows(in: source, windowID: windowID, neverLookAt: neverLookAt) == afterWindows,
					let privacy = Redaction.plan(
						windows: windows, afterWindows: afterWindows, before: before, after: after, captured: source)
				else { throw ControlError(message: Redaction.refusal) }
				captured = .success((image, privacy, source))
			} catch {
				captured = .failure(error)
			}
		}
		guard finished.wait(timeout: .now() + 12) == .success, let captured else {
			throw ControlError(message: "Screen capture timed out.")
		}
		var (image, privacy, source): (CGImage, Redaction.Plan, CGRect)
		do {
			(image, privacy, source) = try captured.get()
		} catch let error as ControlError {
			if error.message == Redaction.refusal {
				Log.info(message: "privacy: screenshot refused after password check")
			}
			throw error
		} catch {
			try requireScreenRecording()
			throw ControlError(message: "Couldn't capture this view: \(error.localizedDescription)")
		}
		if !privacy.isEmpty {
			guard let redacted = Redaction.apply(privacy.rects, to: image, captured: source) else {
				throw ControlError(message: Redaction.refusal)
			}
			image = redacted
			Log.info(message: privacy.logLine)
		}
		let redacted = image
		var drewMarks = false
		if !marks.isEmpty, let marked = ScreenMarks.draw(marks, on: image, capturedRect: source) {
			image = marked
			drewMarks = true
		}
		guard let fileData = Self.encodeJPEG(image) else {
			throw ControlError(message: "Couldn't save the screenshot.")
		}
		let output = ScreenshotFile.new()
		do {
			try fileData.write(to: output, options: .atomic)
		} catch {
			throw ControlError(message: "Couldn't save the screenshot.")
		}
		return (output.path, CGSize(width: image.width, height: image.height), privacy, drewMarks, redacted)
	}

	private static func encodeJPEG(_ image: CGImage) -> Data? {
		let data = NSMutableData()
		guard
			let destination = CGImageDestinationCreateWithData(
				data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
		else { return nil }
		CGImageDestinationAddImage(
			destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
		guard CGImageDestinationFinalize(destination) else { return nil }
		return data as Data
	}

	// MARK: Pointer

	/// Moves the pointer to `point`, gliding along a minimum-jerk arc at the configured pace (Reduce Motion → instant)
	/// and checking `keepGoing()` before every posted step.
	private func movePointer(to point: CGPoint, isDragging: Bool = false) throws {
		let type: CGEventType = isDragging ? .leftMouseDragged : .mouseMoved
		let (configuredPace, isReducedMotion) = onMain { (self.pointerPace(), self.reduceMotion()) }
		let pace = CursorGlide.effectivePace(configuredPace, reduceMotion: isReducedMotion)
		let from = cursorLocation
		let bounds = displays().map(\.frame).first { $0.contains(point) } ?? .infinite
		let steps = CursorGlide.path(from: from, to: point, pace: pace, bounds: bounds)
		try CursorGlide.run(
			steps: steps,
			isDragging: isDragging,
			post: { step in
				self.postMouse(type: type, at: step)
				self.pointer.moved(to: step)
			},
			keepGoing: { try self.keepGoing() },
			sleep: { self.pause(seconds: $0) })
	}

	/// Zen's pointer goes to an Accessibility target on its own (the real pointer stays put) and the step waits until
	/// it's there, at most 0.6 s.
	private func reach(_ frame: CGRect, kind: ZenPointerReach) throws {
		let wait = min(0.6, pointer.travelTime(toReach: frame))
		pointer.reach(frame: frame, kind: kind)
		if wait > 0 { pause(seconds: wait) }
		try keepGoing()
	}

	/// The element's current on-screen frame, or nil when empty or off every attached display.
	private func onScreenFrame(of element: UIElements.Element) -> CGRect? {
		Self.onScreenFrame(UIElements.currentFrame(element) ?? element.frame, in: displays().map(\.frame))
	}

	static func onScreenFrame(_ frame: CGRect?, in screens: [CGRect]) -> CGRect? {
		guard let frame, !frame.isNull, !frame.isEmpty,
			frame.origin.x.isFinite, frame.origin.y.isFinite, frame.width.isFinite, frame.height.isFinite,
			frame.width > 0, frame.height > 0
		else { return nil }
		guard screens.contains(where: { $0.intersects(frame) }) else { return nil }
		return frame
	}

	private func click(action: ControlAction, button: CGMouseButton, count: Int, label: String) throws -> ControlResult
	{
		try requireAccessibility()
		try requireSameScreen()
		let point = try screenPoint(coordinate: action.coordinate)
		var held = KeyCombo(keyCode: nil, modifiers: [])
		if let text = action.text, !text.isEmpty {
			guard let combo = KeyCombo.parse(text: text), combo.keyCode == nil else {
				throw ControlError(
					message: "Click modifiers must be keys like shift, cmd, ctrl or alt, got \"\(text)\".")
			}
			held = combo
		}
		let (down, up): (CGEventType, CGEventType)
		switch button {
		case .left: (down, up) = (.leftMouseDown, .leftMouseUp)
		case .right: (down, up) = (.rightMouseDown, .rightMouseUp)
		case .center: (down, up) = (.otherMouseDown, .otherMouseUp)
		@unknown default: (down, up) = (.leftMouseDown, .leftMouseUp)
		}
		try movePointer(to: point)
		pause(seconds: 0.04)
		try keepGoing()
		var modifiersHeld = false
		if !held.modifiers.isEmpty {
			press(modifiers: held.modifiers, isDown: true)
			modifiersHeld = true
		}
		defer {
			if modifiersHeld { press(modifiers: held.modifiers, isDown: false) }
		}
		for state in 1...count {
			try keepGoing()
			postMouse(type: down, at: point, button: button, clickState: state, flags: held.flags)
			pointer.pressed(at: point)
			pause(seconds: 0.02)
			postMouse(type: up, at: point, button: button, clickState: state, flags: held.flags)
			pause(seconds: 0.05)
		}
		if modifiersHeld {
			press(modifiers: held.modifiers, isDown: false)
			modifiersHeld = false
		}
		pause(seconds: 0.07)  // let the app react before the next action or screenshot
		return ControlResult(text: "\(label) at \(describe(coordinate: action.coordinate)).")
	}

	private func drag(action: ControlAction) throws -> ControlResult {
		try requireAccessibility()
		try requireSameScreen()
		let end = try screenPoint(coordinate: action.coordinate)
		let start = try action.startCoordinate.map { try screenPoint(coordinate: $0) } ?? cursorLocation
		try movePointer(to: start)
		pause(seconds: 0.05)
		try keepGoing()
		postMouse(type: .leftMouseDown, at: start)
		pointer.pressed(at: start)
		leftButtonOwner = current.owner
		var lastPoint = start
		var isReleased = false
		defer {
			if !isReleased {
				postMouse(type: .leftMouseUp, at: lastPoint)
				leftButtonOwner = nil
			}
		}
		pause(seconds: 0.08)
		let steps = 12
		for step in 1...steps {
			try keepGoing()
			let t = CGFloat(step) / CGFloat(steps)
			let point = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
			postMouse(type: .leftMouseDragged, at: point)
			pointer.moved(to: point)
			lastPoint = point
			pause(seconds: 0.015)
		}
		pause(seconds: 0.08)
		postMouse(type: .leftMouseUp, at: end)
		leftButtonOwner = nil
		isReleased = true
		pause(seconds: 0.07)
		return ControlResult(text: "Dragged to \(describe(coordinate: action.coordinate)).")
	}

	private func scroll(action: ControlAction) throws -> ControlResult {
		try requireAccessibility()
		let point = try screenPoint(coordinate: action.coordinate)
		let amount = Int32(min(max(action.scrollAmount ?? 3, 1), 100))
		var vertical: Int32 = 0
		var horizontal: Int32 = 0
		switch action.scrollDirection {
		case "up": vertical = amount
		case "down": vertical = -amount
		case "left": horizontal = amount
		case "right": horizontal = -amount
		default: throw ControlError(message: "scroll_direction must be up, down, left or right.")
		}
		try movePointer(to: point)
		pause(seconds: 0.04)
		// One wheel notch at a time, as a mouse would send them.
		for _ in 0..<Int(amount) {
			try keepGoing()
			let event = CGEvent(
				scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: vertical.signum() * 3,
				wheel2: horizontal.signum() * 3, wheel3: 0)
			if let event { post(event) }
			pause(seconds: 0.012)
		}
		pause(seconds: 0.07)
		return ControlResult(
			text: "Scrolled \(action.scrollDirection ?? "") by \(amount) at \(describe(coordinate: action.coordinate))."
		)
	}

	private func postMouse(
		type: CGEventType, at point: CGPoint, button: CGMouseButton = .left, clickState: Int = 1,
		flags: CGEventFlags = []
	) {
		guard
			let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button)
		else { return }
		event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
		event.flags = flags
		post(event)
	}

	/// The pointer's position in global screen points (origin top left).
	private var cursorLocation: CGPoint { readCursor() }

	// MARK: Keyboard

	/// `settlesUntil`: until then, what it brought forward may still be coming from another Space, so where the keys go
	/// is read again, and a Space move is its own.
	private func type(text: String?, settlesUntil: Date = .distantPast) throws -> ControlResult {
		try requireAccessibility()
		guard let text, !text.isEmpty else { throw ControlError(message: "type needs text.") }
		pointer.typing()
		var start = onMain(front)
		let started = Date()
		var checkedAt = started
		var typed = 0
		for stroke in Keystroke.of(text: text) {
			try keepGoing()
			let now = Date()
			// A window that closes hands the keys to the next one at once: that's asked before every piece (cheaply,
			// off the main thread), the rest every `checkSeconds`.
			let isGone = typed > 0 && now > settlesUntil && start?.window.map { !isShown($0) } == true
			if typed > 0, isGone || now.timeIntervalSince(checkedAt) >= Self.checkSeconds {
				checkedAt = now
				if now <= settlesUntil, let ahead = onMain(front), ahead.pid == start?.pid { start = ahead }
				try requireStill(
					start, since: started, after: "typing \(typed) of \(text.count) characters", isText: true,
					ownMovesUntil: settlesUntil)
			}
			switch stroke {
			case .key(let keyCode):
				tap(keyCode: keyCode, flags: [])
				typed += 1
			case .text(let piece):
				typed += piece.count
				let units = Array(piece.utf16)
				for isDown in [true, false] {
					let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: isDown)
					event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
					if let event { post(event) }
				}
				pause(seconds: 0.008)
			}
		}
		pause(seconds: 0.08)
		return ControlResult(text: "Typed \(text.count) characters.")
	}

	private func key(action: ControlAction) throws -> ControlResult {
		try requireAccessibility()
		let combo = try keyCombo(text: action.text)
		pointer.typing()
		let times = min(max(action.repeat ?? 1, 1), 100)
		// ⌘C or ⌘X: what the clipboard holds is kept first, so that it can go back (`ClipboardKeep`).
		var copyCount: Int?
		if combo.copies {
			copyCount = onMain { () -> Int in
				clipboard.willChange(pasteboard)
				return pasteboard.changeCount
			}
		}
		onMain { self.onSendingKeys?(true) }
		defer { onMain { self.onSendingKeys?(false) } }
		let start = times > 1 ? onMain(front) : nil
		let started = Date()
		var checkedAt = started
		var lost: Error?
		press(modifiers: combo.modifiers, isDown: true)
		for count in 0..<times where !isStopped && !isYielded {
			if count > 0, Date().timeIntervalSince(checkedAt) >= Self.checkSeconds {
				checkedAt = Date()
				do { try requireStill(start, since: started, after: "pressing it \(count) of \(times) times") } catch {
					lost = error
					break
				}
			}
			if let keyCode = combo.keyCode { tap(keyCode: keyCode, flags: combo.flags) }
			pause(seconds: 0.03)
		}
		press(modifiers: combo.modifiers, isDown: false)
		pause(seconds: 0.1)
		if let copyCount { waitForCopy(since: copyCount) }
		try keepGoing()
		if let lost { throw lost }
		return ControlResult(text: "Pressed \(action.text ?? "")\(times > 1 ? " \(times) times" : "").")
	}

	/// After ⌘C or ⌘X the app copies in its own time: waited for a little (read_clipboard straight after reads the copy),
	/// and what the clipboard holds then is Zen's doing.
	private func waitForCopy(since count: Int) {
		let end = Date().addingTimeInterval(0.5)
		while Date() < end, !isStopped, !isYielded, onMain({ pasteboard.changeCount }) == count {
			pause(seconds: 0.02)
		}
		onMain { clipboard.didChange(pasteboard) }
		forgetClipboardLater()
	}

	/// What the clipboard held is let go of once it's old (`ClipboardKeep.keepSeconds`).
	private func forgetClipboardLater() {
		DispatchQueue.main.asyncAfter(deadline: .now() + ClipboardKeep.keepSeconds + 1) { [weak self] in
			self?.clipboard.expire()
		}
	}

	private func holdKey(action: ControlAction) throws -> ControlResult {
		try requireAccessibility()
		let combo = try keyCombo(text: action.text)
		pointer.typing()
		let seconds = min(max(action.duration ?? 1, 0), 30)
		onMain { self.onSendingKeys?(true) }
		press(modifiers: combo.modifiers, isDown: true)
		if let keyCode = combo.keyCode { postKey(keyCode: keyCode, isDown: true, flags: combo.flags) }
		pause(seconds: 0.05)
		// It's down: Zen's own shortcuts work again while it's held. They were off for all of it, Esc to stop included.
		onMain { self.onSendingKeys?(false) }
		let end = Date().addingTimeInterval(seconds)
		while Date() < end, !isStopped, !isYielded { pause(seconds: min(0.05, max(0, end.timeIntervalSinceNow))) }
		if let keyCode = combo.keyCode { postKey(keyCode: keyCode, isDown: false, flags: combo.flags) }
		press(modifiers: combo.modifiers, isDown: false)
		try keepGoing()
		return ControlResult(text: "Held \(action.text ?? "") for \(String(format: "%.1f", seconds)) seconds.")
	}

	private func keyCombo(text: String?) throws -> KeyCombo {
		guard let text, let combo = KeyCombo.parse(text: text) else {
			throw ControlError(
				message:
					"Unknown key \"\(text ?? "")\". Use names like return, escape, tab, space, up, f5, cmd+a, ctrl+shift+tab."
			)
		}
		return combo
	}

	/// Modifier keys go down and up as real key events, so system shortcuts see them too.
	private func press(modifiers: [KeyCombo.Modifier], isDown: Bool) {
		var flags = CGEventFlags()
		for modifier in isDown ? modifiers : modifiers.reversed() {
			if isDown { flags.insert(modifier.flag) }
			postKey(keyCode: modifier.keyCode, isDown: isDown, flags: isDown ? flags : [])
			pause(seconds: 0.01)
		}
	}

	private func tap(keyCode: CGKeyCode, flags: CGEventFlags) {
		postKey(keyCode: keyCode, isDown: true, flags: flags)
		postKey(keyCode: keyCode, isDown: false, flags: flags)
	}

	private func postKey(keyCode: CGKeyCode, isDown: Bool, flags: CGEventFlags) {
		guard let event = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: isDown) else { return }
		event.flags = flags
		post(event)
	}

	// MARK: Apps and displays

	private func openApplication(name: String?) throws -> ControlResult {
		guard let name, !name.isEmpty else { throw ControlError(message: "open_application needs an app name.") }
		let (wasRunning, frontBefore) = onMain {
			(
				NSWorkspace.shared.runningApplications.contains { $0.goes(by: name) },
				NSWorkspace.shared.frontmostApplication?.processIdentifier
			)
		}
		for flag in ["-a", "-b"] {  // by name, then by bundle identifier
			let process = Process()
			process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
			process.arguments = [flag, name]
			process.standardError = FileHandle.nullDevice
			guard (try? process.run()) != nil else { continue }
			process.waitUntilExit()
			if process.terminationStatus == 0 {
				let waited = try waitForward(name: name, isNew: !wasRunning, frontBefore: frontBefore)
				return ControlResult(
					text: "Opened \(name)." + (waited >= 3 ? " It took \(Int(waited)) s to open." : ""))
			}
		}
		throw ControlError(message: "Couldn't find an app called \"\(name)\".")
	}

	/// Until the app that was opened is in front, with its window if it's new (`OpenedApp`); how long that took.
	private func waitForward(name: String, isNew: Bool, frontBefore: pid_t?) throws -> TimeInterval {
		let opened = Date()
		let mine = ProcessInfo.processInfo.processIdentifier
		while true {
			try keepGoing()
			let (app, state) = onMain {
				let frontmost = NSWorkspace.shared.frontmostApplication
				let front = frontmost.flatMap { $0.goes(by: name) ? $0 : nil }
				let app = front ?? NSWorkspace.shared.runningApplications.first { $0.goes(by: name) }
				// Another app of yours, not macOS asking about the one opened (its agents aren't regular apps).
				let isOtherApp = frontmost.map {
					$0.processIdentifier != frontBefore && $0.processIdentifier != mine
						&& $0.activationPolicy == .regular
				}
				let state = OpenedApp.State(
					isInFront: front != nil, isReady: front?.isFinishedLaunching ?? app?.isFinishedLaunching ?? false,
					comesForward: app?.activationPolicy == .regular, isRunning: app != nil, isNew: isNew,
					hasWindow: front.map { isNew && Front.hasWindow(pid: $0.processIdentifier) } ?? false,
					hasFrontChanged: isOtherApp ?? false)
				return (app, state)
			}
			let waited = Date().timeIntervalSince(opened)
			let seconds = Int(waited.rounded())
			switch OpenedApp.next(state, waited: waited) {
			case .wait:
				pause(seconds: 0.1)
			case .ready:
				pause(seconds: 0.3)  // for its window
				return waited
			case .noWindow:
				target.was(current.owner, at: onMain(front), isAct: true)
				throw ControlError(
					message: "Opened \(name), but after \(seconds) s it still shows no window, so keys would go to its "
						+ "menus. Look at the screen before you type.")
			case .notStarted:
				throw ControlError(
					message:
						"\(name) hasn't started after \(seconds) s. Look at the screen before you type: macOS may be "
						+ "asking about it (it checks an app from the internet the first time it opens).")
			case .behind:
				if let app { target.worksBehind(current.owner, app: app) }
				let other = onMain(front)?.app ?? "another app"
				throw ControlError(
					message: "Opened \(name), but \(other) is still in front, and keys would go there. "
						+ "Look at the screen before you type.")
			}
		}
	}

	private func switchDisplay(name: String?) throws -> ControlResult {
		guard let name, !name.isEmpty else {
			throw ControlError(message: "switch_display needs a display name or \"auto\".")
		}
		if name.lowercased() == "auto" {
			pinnedDisplayName = nil
			return ControlResult(text: "Following the frontmost window's display again. Take a screenshot to see it.")
		}
		let all = displays()
		guard let match = all.first(where: { $0.name.lowercased() == name.lowercased() }) else {
			throw ControlError(
				message: "No display called \"\(name)\". Attached: \(all.map(\.name).joined(separator: ", ")).")
		}
		pinnedDisplayName = match.name
		return ControlResult(text: "Switched to \(match.name). Take a screenshot to see it.")
	}

	/// Attached displays, with frames in global points (origin at the primary display's top left).
	private func displays() -> [(name: String, frame: CGRect)] {
		onMain {
			let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
			return NSScreen.screens.map { screen in
				let frame = screen.frame
				return (
					screen.localizedName,
					CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
				)
			}
		}
	}

	/// The pinned display, else the one showing the frontmost app's window, else the primary one.
	private func targetDisplay() -> (name: String, frame: CGRect) {
		let all = displays()
		if let pinnedDisplayName, let pinned = all.first(where: { $0.name == pinnedDisplayName }) { return pinned }
		let fallback = all.first ?? ("Display", CGRect(x: 0, y: 0, width: 1440, height: 900))
		guard let bounds = frontWindow()?[kCGWindowBounds] as? [String: Any],
			let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
		else { return fallback }
		return all.first(where: { $0.frame.contains(CGPoint(x: rect.midX, y: rect.midY)) }) ?? fallback
	}

	private func frontWindow() -> [CFString: Any]? {
		guard let pid = onMain({ UIElements.frontApp()?.processIdentifier }),
			let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
				as? [[CFString: Any]]
		else { return nil }
		return windows.first { ($0[kCGWindowOwnerPID] as? pid_t) == pid && ($0[kCGWindowLayer] as? Int) == 0 }
	}

	/// The latest screenshot's mapping, or the one a screenshot taken now would have.
	private func currentMapping() -> ScreenMapping {
		if let mapping { return mapping }
		let display = targetDisplay()
		return ScreenMapping(frame: display.frame, displayName: display.name)
	}

	private func screenPoint(coordinate: [Double]?) throws -> CGPoint {
		guard let coordinate, coordinate.count == 2 else {
			throw ControlError(message: "This action needs coordinate [x, y] in screenshot pixels.")
		}
		return currentMapping().screenPoint(imageX: coordinate[0], imageY: coordinate[1])
	}

	private func describe(coordinate: [Double]?) -> String {
		guard let coordinate, coordinate.count == 2 else { return "the pointer" }
		// Not Int(_:): it traps on a number out of its range, and a model can send any.
		return String(format: "(%.0f, %.0f)", coordinate[0], coordinate[1])
	}

	// MARK: Controls (Accessibility)

	/// The app (by name, else the one the user is in) and its front window.
	private func appWindow(named name: String?) throws -> (NSRunningApplication, AXUIElement) {
		guard let app = onMain({ UIElements.app(named: name) }) else {
			throw ControlError(
				message: name.map { "No running app called \"\($0)\"." } ?? "No app is in front to read.")
		}
		if NeverLookAt.contains(bundleID: app.bundleIdentifier, owner: app.localizedName) {
			throw ControlError(message: "PixelZen is set never to look at \(app.localizedName ?? "that app").")
		}
		guard let window = UIElements.frontWindow(of: app) else {
			throw ControlError(message: "\(app.localizedName ?? "That app") has no window open.")
		}
		worked = app
		return (app, window)
	}

	/// Reads the window's controls and keeps them as a numbered list.
	private func makeList(
		app: NSRunningApplication, window: AXUIElement, filter: String?, scope: UIElements.Scope
	) -> ControlLists.List {
		let isBrowser = UIElements.isBrowser(app)
		let screens = displays().map(\.frame)
		var listing =
			scope == .menu
			? UIElements.menu(
				of: app, filter: filter,
				isFront: onMain { NSWorkspace.shared.frontmostApplication?.processIdentifier } == app.processIdentifier)
			: UIElements.list(window: window, filter: filter, scope: scope, isBrowser: isBrowser, screens: screens)
		if scope != .menu, listing.elements.count < 3 || (isBrowser && !listing.elements.contains { $0.place == .page })
		{
			// A browser builds its page's tree a moment after it's first asked for.
			pause(seconds: 0.5)
			listing = UIElements.list(
				window: window, filter: filter, scope: scope, isBrowser: isBrowser, screens: screens)
		}
		return lists.add(listing, app: app, window: window)
	}

	private func describe(_ list: ControlLists.List) -> String {
		UIElements.describe(list.listing, app: list.app.localizedName ?? "The app", first: list.first)
	}

	/// After press or type_into (on a control of `list`): what the window looks like now, as a fresh list (the next step
	/// needs no extra call). `settle` waits for the window to change first (a page loading, a dialog opening), up to
	/// about a second.
	private func afterAction(
		_ report: String, in list: ControlLists.List, acted: UIElements.Element? = nil, settle: Bool
	) -> String {
		let app = list.app
		guard !NeverLookAt.contains(bundleID: app.bundleIdentifier, owner: app.localizedName) else { return report }
		// What changed is told from how the app was listed last, which can be after `list`.
		let previous = lists.latest(of: app) ?? list
		let before = UIElements.read(previous.window)?.title
		let focusBefore = UIElements.focused(in: app)
		if settle {
			// A new title or window means a new page or view; a new focus (a dialog took it) a moment later.
			let start = Date()
			pause(seconds: 0.2)
			while Date().timeIntervalSince(start) < 1.0 {
				let window = UIElements.frontWindow(of: app)
				let isNewWindow = window.map { !CFEqual($0, previous.window) } ?? true
				if isNewWindow || window.flatMap({ UIElements.read($0)?.title }) != before { break }
				if let acted, UIElements.shownValue(acted) != acted.value { break }  // a checkbox, a tab, a switch
				let focus = UIElements.focused(in: app)
				let isNewFocus = focus.map { f in focusBefore.map { !CFEqual(f, $0) } ?? true } ?? false
				if isNewFocus, Date().timeIntervalSince(start) > 0.4 { break }
				pause(seconds: 0.1)
			}
			pause(seconds: 0.2)  // let what changed finish drawing
		}
		guard let window = UIElements.frontWindow(of: app) else {
			return report + " The window closed."
		}
		guard !NeverLookAt.contains(bundleID: app.bundleIdentifier, owner: app.localizedName) else { return report }
		let now = makeList(app: app, window: window, filter: nil, scope: .auto)
		let changed = UIElements.changes(before: previous.listing, after: now.listing, acted: acted)
		return report + (changed.isEmpty ? "" : " " + changed) + "\n\(UIElements.windowIntro)\n" + describe(now)
	}

	/// Clicks a listed control at its centre, after scrolling it into view and checking nothing covers it there.
	private func click(element: UIElements.Element, app: NSRunningApplication) throws {
		guard UIElements.exists(element) else { throw staleElement() }
		var frame = UIElements.currentFrame(element) ?? element.frame
		if let shown = frame, !UIElements.isHit(element, at: CGPoint(x: shown.midX, y: shown.midY), app: app) {
			UIElements.scrollIntoView(element)
			pause(seconds: 0.3)
			frame = UIElements.currentFrame(element) ?? frame
		}
		guard let frame, frame.width > 0, frame.height > 0 else {
			throw ControlError(message: "That \(element.kind) can't be pressed. Take a screenshot and click it.")
		}
		let point = CGPoint(x: frame.midX, y: frame.midY)
		if !UIElements.isHit(element, at: point, app: app) {
			throw ControlError(
				message: "That \(element.kind) is covered or out of view, so it wasn't clicked. "
					+ "Take a screenshot to see what's in the way.")
		}
		try clickAt(point: point)
	}

	private func staleElement() -> ControlError {
		ControlError(message: "That control is gone: the window changed since the list. Call ui_elements again.")
	}

	/// Brings an app's window to the front, so typing goes there and not into whatever app is in front; whether it had to.
	@discardableResult private func bringForward(app: NSRunningApplication, window: AXUIElement?) throws -> Bool {
		if onMain({ NSWorkspace.shared.frontmostApplication?.processIdentifier }) == app.processIdentifier {
			return false
		}
		let axApp = UIElements.application(app)
		AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
		if let window { AXUIElementPerformAction(window, kAXRaiseAction as CFString) }
		let end = Date().addingTimeInterval(1.5)
		while Date() < end {
			if onMain({ NSWorkspace.shared.frontmostApplication?.processIdentifier }) == app.processIdentifier {
				pause(seconds: 0.1)
				return true
			}
			if Date().addingTimeInterval(1.0) > end { onMain { _ = app.activate() } }
			pause(seconds: 0.05)
		}
		throw ControlError(
			message: "Couldn't bring \(app.localizedName ?? "the app") to the front, so nothing was typed.")
	}

	/// How often what's in front is looked at while keys are sent.
	private static let checkSeconds: TimeInterval = 0.1

	/// Keys go to whatever is in front: not when that has changed under the conversation (`TypingTarget`).
	private func requireSameFront() throws {
		let (now, spaceMovedAt) = onMain { (front(), spaceAt()) }
		guard let now,
			let lost = target.lost(
				current.owner, front: now, handsOnAt: handsOnAt(), spaceAt: spaceMovedAt, isShown: isShown)
		else { return }
		throw ControlError(message: "No keys were sent. " + Self.explain(lost, now: now, isClick: false))
	}

	/// A click lands on whatever is at that point now: not on an app that came to the front since the conversation last
	/// looked or acted, unless that was its own doing (`TypingTarget`).
	private func requireSameScreen() throws {
		let (now, spaceMovedAt) = onMain { (front(), spaceAt()) }
		guard let now,
			let lost = target.lost(
				current.owner, front: now, handsOnAt: handsOnAt(), spaceAt: spaceMovedAt, isClick: true,
				isShown: isShown)
		else { return }
		throw ControlError(message: "Nothing was clicked. " + Self.explain(lost, now: now, isClick: true))
	}

	/// What the model is told when its keys or click would have gone somewhere it didn't mean.
	static func explain(_ lost: Lost, now: Front, isClick: Bool) -> String {
		let was = lost.was
		let inFront =
			now.pid == was.pid
			? "another window of \(now.app) than the one you were working in"
			: "\(now.app), and you were working in \(was.app)"
		let next =
			isClick
			? "Take a new screenshot before clicking: what you saw has moved."
			: "Look at the screen first."
				+ (now.pid == was.pid || lost.reason == .closed
					? "" : " To go on in \(was.app), bring it to the front with open_application.")
		switch lost.reason {
		case .switched:
			return "The user or another task may have switched: in front now is \(inFront). \(next)"
		case .space:
			return "The Mac moved to another Space (desktop) since you last looked: in front now is \(inFront). \(next)"
		case .closed:
			return "The window you were working in (in \(was.app)) is gone from the screen: closed, minimized or hidden"
				+ (isClick ? ". " : ", so keys would go to whatever is left. ") + next
		}
	}

	/// Partway through: the rest would go to another app, or for text (`isText`), to another Space's window or past a
	/// closed one. Where it was sent is still where the conversation works, and until it looks again it's told so.
	/// `ownMovesUntil`: a Space move until then is its own (a window it brought forward).
	private func requireStill(
		_ start: Front?, since started: Date, after done: String, isText: Bool = false,
		ownMovesUntil: Date = .distantPast
	) throws {
		if isLocked() { throw ControlError(message: "Stopped after \(done): the screen was locked.") }
		let (now, spaceMovedAt) = onMain { (front(), spaceAt()) }
		guard let start, let now else { return }
		if now.pid != start.pid {
			target.was(current.owner, at: start, isAct: true, now: started)
			throw ControlError(
				message: "Stopped after \(done): \(now.app) came to the front, where the rest would have gone. "
					+ "Look at the screen first.")
		}
		guard isText, let window = start.window else { return }
		// Typing moves no Space. It can close a window (a Return in the text presses a dialog's button), but the rest
		// was meant for that window, not for whatever is left.
		if spaceMovedAt > max(started, ownMovesUntil), now.window != window {
			target.was(current.owner, at: start, isAct: false, now: started)
			throw ControlError(
				message: "Stopped after \(done): the Mac moved to another Space, where the rest would have gone. Look "
					+ "at the screen first.")
		}
		if !isShown(window) {
			target.was(current.owner, at: start, isAct: false, now: started)
			throw ControlError(
				message: "Stopped after \(done): the window it went to is gone from the screen (closed, minimized or "
					+ "hidden), and the rest would have gone to whatever is left. Look at the screen first.")
		}
	}

	/// What's typed or clicked on a locked screen goes to its password field.
	private func requireUnlocked() throws {
		guard isLocked() else { return }
		throw ControlError(
			message:
				"The Mac's screen is locked, so nothing was typed or clicked. What needs the screen waits until the "
				+ "user unlocks it: say so.")
	}

	/// Keys and text go to the frontmost app: if that's Zen itself (its window took a click), the user's app first.
	private func leaveZen() throws {
		let mine = ProcessInfo.processInfo.processIdentifier
		guard onMain({ NSWorkspace.shared.frontmostApplication?.processIdentifier }) == mine,
			let app = onMain({ UIElements.frontApp() })
		else { return }
		try bringForward(app: app, window: UIElements.frontWindow(of: app))
	}

	// MARK: Permissions and helpers

	private func requireAccessibility() throws {
		guard isTrusted() else {
			throw ControlError(
				message: "Zen can't control the pointer or keyboard yet: it needs Accessibility permission. "
					+ "Tell the user to enable Zen in System Settings, Privacy & Security, Accessibility.",
				needs: .accessibility)
		}
	}

	private func requireScreenRecording() throws {
		guard CGPreflightScreenCaptureAccess() else {
			throw ControlError(
				message: "Zen can't see the screen yet: it needs Screen Recording permission. "
					+ "Tell the user to enable Zen in System Settings, Privacy & Security, Screen & System Audio Recording.",
				needs: .screenRecording)
		}
	}

	private func pause(seconds: TimeInterval) {
		pauseFor(seconds)
	}

	/// A listed control, by its number, and the list it's in. `isApproved`: the user allowed this step on a card, so it's
	/// checked again (`ControlLists.problem`).
	private func listedElement(_ number: Int?, isApproved: Bool) throws -> (
		list: ControlLists.List, element: UIElements.Element
	) {
		guard let number, let (list, element) = lists.find(number) else {
			throw ControlError(
				message: lists.isEmpty
					? "Call ui_elements first, then use a number from its list."
					: "There's no [\(number ?? 0)] in the latest lists. Call ui_elements, then use a number from its list."
			)
		}
		if NeverLookAt.contains(bundleID: list.app.bundleIdentifier, owner: list.app.localizedName) {
			throw ControlError(message: "PixelZen is set never to look at \(list.app.localizedName ?? "that app").")
		}
		guard UIElements.exists(element) else { throw staleElement() }
		if let problem = ControlLists.problem(
			number: number, listed: element.label, isLatestList: lists.isLatest(list), isApproved: isApproved,
			label: { UIElements.currentLabel(element) }, hasWindow: { UIElements.isAlive(list.window) })
		{
			throw ControlError(message: problem)
		}
		return (list, element)
	}

	/// A left click at a global screen point (top-left origin).
	private func clickAt(point: CGPoint) throws {
		try requireAccessibility()
		try requireUnlocked()
		try movePointer(to: point)
		pause(seconds: 0.04)
		try keepGoing()
		postMouse(type: .leftMouseDown, at: point)
		pointer.pressed(at: point)
		postMouse(type: .leftMouseUp, at: point)
		pause(seconds: 0.08)
	}

	/// AppKit state (screens, pasteboard, frontmost app) is read on the main thread.
	private func onMain<T>(_ work: () throws -> T) rethrows -> T {
		try Thread.isMainThread ? work() : DispatchQueue.main.sync(execute: work)
	}

	/// Read-only lookup of a confirm card's target (listed control or screenshot point) in global top-left screen
	/// points, delivered asynchronously on the main thread so it never blocks or deadlocks `queue` (H2).
	func confirmTargetFrame(
		_ target: ConfirmTarget, owner: String? = nil, completion: @escaping @Sendable (CGRect?) -> Void
	) {
		queue.async {
			let rect: CGRect?
			switch target {
			case .element(let number):
				if let (_, element) = self.lists.find(number) {
					let candidate = UIElements.currentFrame(element) ?? element.frame
					rect = candidate.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
				} else {
					rect = nil
				}
			case .coordinate(let x, let y):
				if let mapping = self.views[owner ?? ""]?.mapping {
					let point = mapping.screenPoint(imageX: x, imageY: y)
					let size: CGFloat = 28
					rect = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
				} else {
					rect = nil
				}
			}
			DispatchQueue.main.async { completion(rect) }
		}
	}
}

extension CGRect {
	fileprivate var area: CGFloat { isNull ? 0 : width * height }
}
