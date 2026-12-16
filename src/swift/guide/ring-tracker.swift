import AppKit
@preconcurrency import ApplicationServices

struct TrackDecision: Equatable {
	enum Hidden: String, Equatable {
		case covered, space
	}

	enum Reading: Equatable {
		case frame(PointTarget.Geometry, covered: Bool = false)
		case unavailable
		case failed
		case destroyed
		case patchLost
		case menuClosed
		case displayChanged
	}

	enum Action: Equatable {
		case stay
		case move(PointTarget.Geometry)
		case hide(Hidden)
		case end(RingEnding)
		case reread
	}

	private(set) var geometry: PointTarget.Geometry
	private(set) var hidden: Hidden?
	private var failures = 0
	private var displayChanged = false

	init(geometry: PointTarget.Geometry, waitsForWindow: Bool = false) {
		self.geometry = geometry
		if waitsForWindow { hidden = .space }
	}

	static func next(_ previous: Self, _ reading: Reading) -> (state: Self, action: Action) {
		var state = previous
		switch reading {
		case .failed:
			state.failures += 1
			return (state, state.failures >= 3 ? .end(.gone) : .stay)
		case .destroyed:
			return (state, .end(.gone))
		case .patchLost:
			return (state, .end(.moved))
		case .menuClosed:
			return (state, .end(.menuClosed))
		case .displayChanged:
			state.displayChanged = true
			return (state, .reread)
		case .unavailable:
			state.failures = 0
			state.hidden = .space
		case .frame(let geometry, let covered):
			state.failures = 0
			state.displayChanged = false
			state.geometry = geometry
			state.hidden = covered ? .covered : nil
		}
		if let hidden = state.hidden {
			return (state, hidden == previous.hidden ? .stay : .hide(hidden))
		}
		if previous.hidden != nil || previous.displayChanged || previous.geometry.placement != state.geometry.placement
			|| (state.geometry.placement == .onscreen && previous.geometry != state.geometry)
		{
			return (state, .move(state.geometry))
		}
		return (state, .stay)
	}
}

/// Owns the AX subscriptions and background reads for one ring.
@MainActor final class RingTracker {
	struct Click {
		let point: CGPoint
		let window: CGWindowID?
	}

	typealias Reader = ([CGRect]) -> TrackDecision.Reading
	typealias Update = (TrackDecision.Reading, TimeInterval, CGPoint?) -> Void

	private let queue = DispatchQueue(label: "zen.guide.ring", qos: .userInitiated)
	private let read: Reader
	private let verifyClick: (Click) -> Bool
	private let update: Update
	private let resources = Resources()
	private var displays: [CGRect]
	private var reading = false
	private var pendingRead = false
	/// Polling is full rate (67 ms) for a while after anything changed, then reschedules to `settledIntervalMs`
	/// (268 ms with 40 ms leeway) so the main runloop isn't woken 15 times a second while the ring is still.
	private var isSettledSchedule = false
	private var lastReading: TrackDecision.Reading?
	private var lastChange = ProcessInfo.processInfo.systemUptime
	static let settleSeconds: TimeInterval = 1.5
	static let activeIntervalMs = 67
	static let settledIntervalMs = 268
	private var clicks: [Click] = []

	private final class Resources {
		var timer: DispatchSourceTimer?
		var observer: AXObserver?
		var displayObserver: NSObjectProtocol?
		var patch: PatchTracker?

		func stop() {
			patch?.stop()
			patch = nil
			timer?.cancel()
			timer = nil
			if let observer {
				CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
				self.observer = nil
			}
			if let displayObserver {
				NotificationCenter.default.removeObserver(displayObserver)
				self.displayObserver = nil
			}
		}

		deinit { stop() }
	}

	var observerSource: CFRunLoopSource? { resources.observer.map(AXObserverGetRunLoopSource) }

	init(
		anchor: PointTarget.Anchor?, patch: PatchTracker? = nil,
		read: @escaping Reader, verifyClick: @escaping (Click) -> Bool = { _ in false },
		update: @escaping Update
	) {
		self.read = read
		self.verifyClick = verifyClick
		self.update = update
		displays = Self.displayFrames()
		resources.patch = patch

		let timer = DispatchSource.makeTimerSource(queue: .main)
		timer.schedule(deadline: .now(), repeating: .milliseconds(Self.activeIntervalMs), leeway: .milliseconds(5))
		timer.setEventHandler { [weak self] in self?.tick() }
		resources.timer = timer
		timer.resume()
		resources.displayObserver = NotificationCenter.default.addObserver(
			forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated { self?.displayChanged() }
		}
		if let anchor { observe(anchor) }
	}

	func stop() {
		resources.stop()
		clicks.removeAll()
	}

	func displayChanged() {
		guard resources.timer != nil else { return }
		displays = Self.displayFrames()
		update(.displayChanged, ProcessInfo.processInfo.systemUptime, nil)
		requestRead(urgent: true)
	}

	func click(_ click: Click) {
		guard resources.timer != nil else { return }
		clicks.append(click)
		requestRead(urgent: true)
	}

	private func tick() {
		let settled = ProcessInfo.processInfo.systemUptime - lastChange > Self.settleSeconds
		setTimerSettled(settled)
		requestRead()
	}

	private func setTimerSettled(_ settled: Bool) {
		guard settled != isSettledSchedule, let timer = resources.timer else { return }
		isSettledSchedule = settled
		if settled {
			timer.schedule(
				deadline: .now() + .milliseconds(Self.settledIntervalMs),
				repeating: .milliseconds(Self.settledIntervalMs), leeway: .milliseconds(40))
		} else {
			timer.schedule(
				deadline: .now() + .milliseconds(Self.activeIntervalMs),
				repeating: .milliseconds(Self.activeIntervalMs), leeway: .milliseconds(5))
		}
	}

	private func requestRead(urgent: Bool = false) {
		guard resources.timer != nil else { return }
		if urgent {
			lastChange = ProcessInfo.processInfo.systemUptime
			setTimerSettled(false)
		}
		if reading {
			pendingRead = pendingRead || urgent
			return
		}
		reading = true
		let displays = displays
		let read = read
		let verifyClick = verifyClick
		let click = clicks.isEmpty ? nil : clicks.removeFirst()
		queue.async { [weak self] in
			let result = read(displays)
			let confirmed = click.flatMap { verifyClick($0) ? $0.point : nil }
			let time = ProcessInfo.processInfo.systemUptime
			DispatchQueue.main.async { [weak self] in
				guard let self, self.resources.timer != nil else { return }
				self.reading = false
				if result != self.lastReading {
					self.lastReading = result
					self.lastChange = time
					self.setTimerSettled(false)
				}
				if self.displays == displays {
					self.update(result, time, confirmed)
				} else if let click {
					self.clicks.insert(click, at: 0)
				}
				if self.pendingRead || !self.clicks.isEmpty {
					self.pendingRead = false
					self.requestRead()
				}
			}
		}
	}

	private func observe(_ anchor: PointTarget.Anchor) {
		var pid: pid_t = 0
		guard AXUIElementGetPid(anchor.ref, &pid) == .success else { return }
		let context = UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque())
		var observer: AXObserver?
		let status = AXObserverCreate(
			pid,
			{ _, _, notification, context in
				guard let context else { return }
				let tracker = Unmanaged<RingTracker>.fromOpaque(context).takeUnretainedValue()
				MainActor.assumeIsolated { tracker.notified(notification as String) }
			}, &observer)
		guard status == .success, let observer else { return }
		let app = AXUIElementCreateApplication(pid)
		let registrations: [(AXUIElement, String)] = [
			(app, kAXFocusedWindowChangedNotification),
			(anchor.ref, kAXMovedNotification), (anchor.ref, kAXResizedNotification),
			(anchor.ref, kAXUIElementDestroyedNotification),
		]
		let windowRegistrations: [(AXUIElement, String)] =
			anchor.window.map { window in
				[
					(window, kAXMovedNotification), (window, kAXResizedNotification),
					(window, kAXUIElementDestroyedNotification), (window, kAXWindowMiniaturizedNotification),
					(window, kAXWindowDeminiaturizedNotification),
				]
			} ?? []
		let menuRegistrations = anchor.menu?.menus.map { ($0, kAXMenuClosedNotification as String) } ?? []
		DispatchQueue.global(qos: .userInitiated).async { [weak self] in
			for (element, name) in registrations + windowRegistrations + menuRegistrations {
				AXObserverAddNotification(
					observer, element, name as CFString, UnsafeMutableRawPointer(bitPattern: context))
			}
			DispatchQueue.main.async { [weak self] in
				guard let self, self.resources.timer != nil else { return }
				self.resources.observer = observer
				CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
			}
		}
	}

	private func notified(_ notification: String) {
		let time = ProcessInfo.processInfo.systemUptime
		switch notification {
		case kAXUIElementDestroyedNotification: update(.destroyed, time, nil)
		case kAXMenuClosedNotification: update(.menuClosed, time, nil)
		default: requestRead(urgent: true)
		}
	}

	private static func displayFrames() -> [CGRect] {
		let height = NSScreen.screens.first?.frame.height ?? 0
		return NSScreen.screens.map { screen in
			let frame = screen.frame
			return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
		}
	}
}

struct RingWindow {
	let id: CGWindowID
	let pid: pid_t
	let frame: CGRect
	let layer: Int
	var owner = "the app"

	static func onScreen() -> [RingWindow]? {
		let ownPID = ProcessInfo.processInfo.processIdentifier
		guard
			let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
				as? [NSDictionary]
		else { return nil }
		var result: [RingWindow] = []
		result.reserveCapacity(windows.count)
		for window in windows {
			guard let pidNumber = window[kCGWindowOwnerPID] as? NSNumber else { continue }
			let pid = pidNumber.int32Value
			guard pid != ownPID else { continue }
			if let alpha = window[kCGWindowAlpha] as? NSNumber, alpha.doubleValue <= 0 { continue }
			guard let idNumber = window[kCGWindowNumber] as? NSNumber,
				let bounds = window[kCGWindowBounds] as? NSDictionary,
				let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
			else { continue }
			let layer = (window[kCGWindowLayer] as? NSNumber)?.intValue ?? 0
			let owner = window[kCGWindowOwnerName] as? String ?? "the app"
			result.append(RingWindow(id: idNumber.uint32Value, pid: pid, frame: frame, layer: layer, owner: owner))
		}
		return result
	}

	static func windowID(for frame: CGRect, pid: pid_t, from windows: [Self]) -> CGWindowID? {
		let matches = windows.filter {
			$0.pid == pid && $0.layer == 0
				&& abs($0.frame.minX - frame.minX) <= 2 && abs($0.frame.minY - frame.minY) <= 2
				&& abs($0.frame.width - frame.width) <= 2 && abs($0.frame.height - frame.height) <= 2
		}
		return matches.count == 1 ? matches.first?.id : nil
	}

	static func reading(
		_ geometry: PointTarget.Geometry, windowID: CGWindowID, pid: pid_t, windows: [Self]
	) -> TrackDecision.Reading {
		guard windows.contains(where: { $0.id == windowID && $0.pid == pid }) else { return .unavailable }
		let center = CGPoint(x: geometry.frame.midX, y: geometry.frame.midY)
		// Only app windows and panels can cover a control. The Dock keeps a see-through full-screen window at the dock
		// level (with Stage Manager on, and on some Macs without it), and the menu bar and its items sit above too.
		let top = windows.first { $0.layer < Self.dockLevel && $0.frame.contains(center) }
		return .frame(geometry, covered: geometry.placement == .onscreen && top?.id != windowID)
	}

	static let dockLevel = Int(CGWindowLevelForKey(.dockWindow))

	static func acceptsClick(target: CGWindowID?, clicked: CGWindowID?) -> Bool {
		guard let target, let clicked else { return false }
		return target == clicked
	}
}

/// The reader is used only on the tracker's serial queue. AX gives the window's frame even when it is on another
/// Space, so its current visibility comes from the window server.
final class RingFrameReader {
	let patch: PatchTracker?
	private let target: PointTarget
	private let pid: pid_t
	private var windowID: CGWindowID?
	private var axWindow: AXUIElement?
	private var clips: [AXUIElement]?

	init(target: PointTarget) {
		self.target = target
		var pid = target.coordinateWindow?.pid ?? 0
		if let anchor = target.anchor { AXUIElementGetPid(anchor.ref, &pid) }
		self.pid = pid
		windowID = target.coordinateWindow?.id
		patch =
			target.anchor == nil
			? target.coordinateWindow.map { PatchTracker(window: $0, geometry: target.geometry) }
			: nil
	}

	func read(displays: [CGRect]) -> TrackDecision.Reading {
		guard let onScreen = RingWindow.onScreen() else {
			patch?.suspend()
			return .unavailable
		}
		guard let anchor = target.anchor else {
			return readCoordinate(displays: displays, windows: onScreen)
		}
		if axWindow == nil, !anchor.isInMenu {
			axWindow = UIElements.attribute(anchor.ref, kAXWindowAttribute) ?? anchor.window
		}
		let window = axWindow
		if let window, UIElements.attribute(window, kAXMinimizedAttribute) == true { return .unavailable }
		let windowFrame = window.flatMap(PointTarget.frame)
		if window != nil, windowFrame == nil { return .failed }
		guard let frame = PointTarget.frame(of: anchor.ref) else {
			if let menu = anchor.menu?.menus.first, PointTarget.frame(of: menu) == nil { return .menuClosed }
			return .failed
		}
		if clips == nil {
			clips = anchor.isInMenu ? [] : PointTarget.clippingAreas(anchor.ref, window: window)
		}
		let geometry = PointTarget.geometry(
			frame: frame, windowFrame: windowFrame, clips: clips ?? [], displays: displays)
		if anchor.isInMenu {
			let point = CGPoint(x: frame.midX, y: frame.midY)
			if windowID == nil {
				windowID = onScreen.first { $0.pid == pid && $0.layer > 0 && $0.frame.contains(point) }?.id
			}
			// A menu that just opened fades in: its window isn't listed (alpha 0) for the first reads, while AX already
			// gives the item's frame. Until the window has been seen, wait; once seen, its going away means closed.
			guard let windowID else { return .unavailable }
			guard onScreen.contains(where: { $0.id == windowID && $0.pid == pid }) else { return .menuClosed }
		} else if windowID == nil, let window, let windowFrame {
			let number: CGWindowID? = UIElements.attribute(window, "AXWindowNumber")
			if let number, onScreen.contains(where: { $0.id == number && $0.pid == pid }) {
				windowID = number
			} else {
				windowID = RingWindow.windowID(for: windowFrame, pid: pid, from: onScreen)
			}
			if windowID == nil {
				windowID = Self.windowAtCenter(of: geometry, matching: window, pid: pid, windows: onScreen)
			}
		} else if windowID == nil, window == nil, geometry.placement == .onscreen {
			// No AX window at all: the app's own window under the control, so the ring still shows and can be covered.
			let centre = CGPoint(x: frame.midX, y: frame.midY)
			windowID = onScreen.first { $0.layer < RingWindow.dockLevel && $0.frame.contains(centre) }
				.flatMap { $0.pid == pid && $0.layer == 0 ? $0.id : nil }
		}
		guard let windowID else {
			noteWaiting(window: window, windowFrame: windowFrame, onScreen: onScreen)
			return .unavailable
		}
		return RingWindow.reading(geometry, windowID: windowID, pid: pid, windows: onScreen)
	}

	func verifyClick(_ click: RingTracker.Click) -> Bool {
		RingWindow.acceptsClick(target: windowID, clicked: click.window)
	}

	private func readCoordinate(displays: [CGRect], windows: [RingWindow]) -> TrackDecision.Reading {
		guard let patch, let windowID else { return .frame(target.geometry) }
		guard let window = windows.first(where: { $0.id == windowID && $0.pid == pid }) else {
			patch.suspend()
			return .unavailable
		}
		let geometry = patch.geometry(in: window.frame, displays: displays)
		let reading = RingWindow.reading(geometry, windowID: windowID, pid: pid, windows: windows)
		// Start on the first visible reading. An established patch can still move out from behind a covering window.
		guard case .frame(_, let covered) = reading, !covered || patch.hasReference else {
			patch.suspend()
			return reading
		}
		if patch.update(windowSize: window.frame.size) { return .patchLost }
		let updated = patch.geometry(in: window.frame, displays: displays)
		if updated == geometry { return reading }
		return RingWindow.reading(updated, windowID: windowID, pid: pid, windows: windows)
	}

	/// A ring that can't find its window waits unseen (it may be on another Space). Say so once, a second in, so a ring
	/// that never shows is explained in the log.
	private var waitingSince: TimeInterval?
	private var saidWaiting = false
	private func noteWaiting(window: AXUIElement?, windowFrame: CGRect?, onScreen: [RingWindow]) {
		let now = ProcessInfo.processInfo.systemUptime
		guard !saidWaiting else { return }
		guard let since = waitingSince else {
			waitingSince = now
			return
		}
		guard now - since >= 1 else { return }
		saidWaiting = true
		let mine = onScreen.filter { $0.pid == pid }.map {
			"\($0.id)@\(Int($0.frame.minX)),\(Int($0.frame.minY)) L\($0.layer)"
		}
		let why =
			window == nil
			? "no AX window"
			: windowFrame.map { "AX window at \(Int($0.minX)),\(Int($0.minY))" } ?? "AX window, no frame"
		Log.info(
			message:
				"guide: ring waiting for its window (\(why); app's windows on screen: \(mine.joined(separator: " ")))")
	}

	/// Two same-app windows can have identical bounds. Confirm the top window's AX identity before binding to its ID.
	private static func windowAtCenter(
		of geometry: PointTarget.Geometry, matching window: AXUIElement, pid: pid_t, windows: [RingWindow]
	) -> CGWindowID? {
		guard geometry.placement == .onscreen else { return nil }
		let point = CGPoint(x: geometry.frame.midX, y: geometry.frame.midY)
		guard let top = windows.first(where: { $0.frame.contains(point) }), top.pid == pid, top.layer == 0 else {
			return nil
		}
		var element: AXUIElement?
		guard
			AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element)
				== .success,
			let element
		else { return nil }
		let hitWindow: AXUIElement = UIElements.attribute(element, kAXWindowAttribute) ?? element
		return CFEqual(hitWindow, window) ? top.id : nil
	}
}
