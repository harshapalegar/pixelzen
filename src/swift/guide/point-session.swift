import AppKit

/// The lifetime of one target. Times are monotonic, and the click is tested against the control's own frame.
struct PointLifetime {
	enum Event {
		case click(CGPoint)
		case escape
		case utterance(String)
		case tracking(TrackDecision.Reading, at: TimeInterval)
		case newRequest

		static func sample(_ geometry: PointTarget.Geometry?, at time: TimeInterval) -> Self {
			.tracking(geometry.map { .frame($0) } ?? .destroyed, at: time)
		}
	}

	enum Change: Equatable {
		case moved(PointTarget.Geometry)
		case hidden(TrackDecision.Hidden)
		case ended(RingEnding)
	}

	private(set) var track: TrackDecision
	var geometry: PointTarget.Geometry { track.geometry }
	private(set) var ending: RingEnding?
	private var movedAt: TimeInterval
	static let idleLimit: TimeInterval = 60

	init(geometry: PointTarget.Geometry, at time: TimeInterval, waitsForWindow: Bool = false) {
		track = TrackDecision(geometry: geometry, waitsForWindow: waitsForWindow)
		movedAt = time
	}

	mutating func receive(_ event: Event) -> Change? {
		guard ending == nil else { return nil }
		switch event {
		case .click(let point):
			guard track.hidden == nil, geometry.placement == .onscreen, geometry.frame.contains(point) else {
				return nil
			}
			return end(.clicked)
		case .escape:
			return end(.escape)
		case .utterance(let text):
			guard Self.isAcknowledgement(text) else { return nil }
			return end(.thanks)
		case .newRequest:
			return end(.replaced)
		case .tracking(let reading, let time):
			let next = TrackDecision.next(track, reading)
			if next.state.geometry.frame != geometry.frame { movedAt = time }
			track = next.state
			if case .end(let reason) = next.action { return end(reason) }
			if time - movedAt >= Self.idleLimit { return end(.timeout) }
			switch next.action {
			case .move(let geometry): return .moved(geometry)
			case .hide(let reason): return .hidden(reason)
			case .stay, .reread, .end: return nil
			}
		}
	}

	static func isAcknowledgement(_ text: String) -> Bool {
		let said = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
		return ["thanks", "thank you", "got it", "ok", "okay"].contains(said)
	}

	private mutating func end(_ reason: RingEnding) -> Change {
		ending = reason
		return .ended(reason)
	}
}

/// Shows one target and feeds the lifetime decisions from the Mac while it is up.
@MainActor final class PointSession {
	static let shared = PointSession(display: UnconnectedRingDisplay(), observesMac: true)

	var display: RingDisplay {
		willSet {
			if display !== newValue { receive(.newRequest) }
		}
	}
	var onSay: ((String) -> Void)?
	var onShowingChanged: (() -> Void)?
	var onWalkthroughClick: ((UUID, CGPoint, CGRect) -> Void)?
	var onWalkthroughEnd: ((UUID, RingEnding) -> Void)?
	var isShowing: Bool { active != nil }
	var isInMenu: Bool { active?.target.anchor?.isInMenu == true }

	private struct Active {
		let id = UUID()
		let target: PointTarget
		let speaks: Bool
		let walkthroughAttempt: UUID?
		var lifetime: PointLifetime
	}

	private var active: Active?
	private let observesMac: Bool
	private var tracker: RingTracker?
	private var monitors: [Any] = []

	init(display: RingDisplay, observesMac: Bool = false) {
		self.display = display
		self.observesMac = observesMac
	}

	func show(
		_ target: PointTarget, speaks: Bool = true, walkthroughAttempt: UUID? = nil,
		at time: TimeInterval = ProcessInfo.processInfo.systemUptime
	) {
		receive(.newRequest)
		let active = Active(
			target: target, speaks: speaks, walkthroughAttempt: walkthroughAttempt,
			lifetime: PointLifetime(geometry: target.geometry, at: time, waitsForWindow: observesMac))
		self.active = active
		if !observesMac { present(active, movedFrom: nil) }
		Log.info(message: target.logLine)
		if display is UnconnectedRingDisplay {
			self.active = nil
			return
		}
		if observesMac { observe(active) }
		onShowingChanged?()
		if speaks, let say = target.say { onSay?(say) }
	}

	@discardableResult func receive(_ event: PointLifetime.Event) -> RingEnding? {
		guard var current = active else { return nil }
		let old = current.lifetime.track.hidden == nil ? current.lifetime.geometry.placement : nil
		let event: PointLifetime.Event =
			if case .escape = event, isInMenu {
				.tracking(.menuClosed, at: ProcessInfo.processInfo.systemUptime)
			} else { event }
		let change = current.lifetime.receive(event)
		active = current
		switch change {
		case .moved:
			present(current, movedFrom: old)
			return nil
		case .hidden(let reason):
			display.hide()
			Log.info(message: "guide: ring hidden (\(reason.rawValue))")
			return nil
		case .ended(let reason):
			active = nil
			stopObserving()
			display.end(reason)
			Log.info(message: "guide: ring ended (\(reason.rawValue))")
			onShowingChanged?()
			if let attempt = current.walkthroughAttempt {
				if case .click(let point) = event, reason == .clicked {
					onWalkthroughClick?(attempt, point, current.lifetime.geometry.frame)
				}
				onWalkthroughEnd?(attempt, reason)
			} else if reason == .gone, current.speaks {
				onSay?("It's gone. Ask me again.")
			}
			return reason
		case .none:
			return nil
		}
	}

	func dismiss(walkthroughAttempt: UUID) {
		guard active?.walkthroughAttempt == walkthroughAttempt else { return }
		receive(.newRequest)
	}

	private func present(_ current: Active, movedFrom old: PointTarget.Placement?) {
		let target = current.target
		let geometry = current.lifetime.geometry
		switch geometry.placement {
		case .onscreen:
			if old == .onscreen {
				display.move(to: geometry.ringFrame)
			} else {
				display.show(
					RingSpec(
						frame: geometry.ringFrame, caption: target.caption, shape: .forKind(target.kind),
						step: target.step.map { ($0.index, $0.total) }, isInMenu: target.anchor?.isInMenu ?? false))
			}
		case .offscreen(let edge, let windowFrame):
			// Once as it goes out of view: the arrow follows the window, many times a second while it scrolls.
			if old == nil || old == .onscreen { Log.info(message: "guide: ring hidden (offscreen)") }
			display.showOffscreen(edge: edge, windowFrame: windowFrame, caption: PointTarget.scrollCaption(edge))
		}
	}

	private func observe(_ current: Active) {
		let id = current.id
		let reader = RingFrameReader(target: current.target)
		tracker = RingTracker(
			anchor: current.target.anchor,
			patch: reader.patch,
			read: reader.read,
			verifyClick: reader.verifyClick,
			update: { [weak self] reading, time, click in
				guard let self, self.active?.id == id else { return }
				self.receive(.tracking(reading, at: time))
				if let click, case .frame = reading, self.active?.id == id { self.receive(.click(click)) }
			})

		let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
		if let global = NSEvent.addGlobalMonitorForEvents(
			matching: clicks,
			handler: { [weak self] event in
				MainActor.assumeIsolated { self?.clicked(event, during: id) }
			})
		{
			monitors.append(global)
		}
		if let local = NSEvent.addLocalMonitorForEvents(
			matching: clicks,
			handler: { [weak self] event in
				MainActor.assumeIsolated { self?.clicked(event, during: id) }
				return event
			})
		{
			monitors.append(local)
		}
	}

	private func clicked(_ event: NSEvent, during id: UUID) {
		guard active?.id == id, let cgEvent = event.cgEvent,
			cgEvent.getIntegerValueField(.eventSourceUnixProcessID) != Int64(ProcessInfo.processInfo.processIdentifier)
		else { return }
		let point = cgEvent.location
		let routedWindow = cgEvent.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)
		let underPointer = cgEvent.getIntegerValueField(.mouseEventWindowUnderMousePointer)
		let window = CGWindowID(exactly: routedWindow > 0 ? routedWindow : underPointer).flatMap { $0 == 0 ? nil : $0 }
		tracker?.click(RingTracker.Click(point: point, window: window))
	}

	private func stopObserving() {
		tracker?.stop()
		tracker = nil
		monitors.forEach(NSEvent.removeMonitor)
		monitors.removeAll()
	}
}

@MainActor private final class UnconnectedRingDisplay: RingDisplay {
	var shownFrame: CGRect? { nil }
	func show(_ ring: RingSpec) { Log.info(message: "guide: ring display is not connected") }
	func showOffscreen(edge: RingEdge, windowFrame: CGRect, caption: String) {
		Log.info(message: "guide: ring display is not connected")
	}
	func move(to frame: CGRect) {}
	func hide() {}
	func end(_ reason: RingEnding) {}
}
