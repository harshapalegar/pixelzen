import AppKit
import ApplicationServices

/// Decides when a pointer sample should trigger an Accessibility hit-test versus reusing the last reading:
/// probes on the first sample, after moving past `moveThreshold` once `minInterval` has elapsed, or once when the
/// pointer settles at a new spot (`settleInterval` within `settleRadius`).
struct PointerHitThrottle: Equatable, Sendable {
	static let moveThreshold: CGFloat = 6
	static let minInterval: TimeInterval = 0.10
	static let settleRadius: CGFloat = 2
	static let settleInterval: TimeInterval = 0.10
	static let settleEpsilon: CGFloat = 0.5
	private static let timeEpsilon: TimeInterval = 1e-9

	private struct Mark: Equatable, Sendable {
		let point: CGPoint
		let at: TimeInterval
	}

	private var lastProbed: Mark?
	private var settleAnchor: Mark?

	mutating func shouldHitTest(point: CGPoint, at time: TimeInterval) -> Bool {
		guard let probed = lastProbed else {
			markProbed(point: point, at: time)
			return true
		}

		let movedFromProbe = hypot(point.x - probed.point.x, point.y - probed.point.y)
		if movedFromProbe <= Self.settleEpsilon {
			settleAnchor = nil
			return false
		}

		if let anchor = settleAnchor {
			if hypot(point.x - anchor.point.x, point.y - anchor.point.y) > Self.settleRadius {
				settleAnchor = Mark(point: point, at: time)
			}
		} else {
			settleAnchor = Mark(point: point, at: time)
		}

		let elapsed = time - probed.at
		guard elapsed + Self.timeEpsilon >= Self.minInterval else { return false }

		if movedFromProbe > Self.moveThreshold {
			markProbed(point: point, at: time)
			return true
		}

		if let anchor = settleAnchor, (time - anchor.at) + Self.timeEpsilon >= Self.settleInterval {
			markProbed(point: point, at: time)
			return true
		}

		return false
	}

	private mutating func markProbed(point: CGPoint, at time: TimeInterval) {
		lastProbed = Mark(point: point, at: time)
		settleAnchor = nil
	}
}

/// Owns the timer and live trail for one show. Accessibility reads run off the main thread and never queue up.
@MainActor final class PointerSampler {
	typealias Read = (CGPoint) -> PointerTrail.Observation

	@MainActor final class Session {
		fileprivate let read: Read
		fileprivate var trail = PointerTrail()
		fileprivate var throttle = PointerHitThrottle()
		fileprivate var lastPointer: CGPoint?
		fileprivate var lastObservation: PointerTrail.Observation?
		fileprivate var isReading = false
		nonisolated(unsafe) fileprivate(set) var timer: Timer?
		fileprivate(set) var lastChange: PointerTrail.PointChange?
		var sampleCount: Int { trail.sampleCount }

		fileprivate init(read: @escaping Read) { self.read = read }

		deinit {
			guard let timer else { return }
			if Thread.isMainThread {
				timer.invalidate()
			} else {
				DispatchQueue.main.async { timer.invalidate() }
			}
		}
	}

	private let pointer: () -> CGPoint?
	private let makeRead: () -> Read
	private let now: () -> TimeInterval
	private let worker = DispatchQueue(label: "zen.show.pointer", qos: .userInitiated)
	private(set) var session: Session?

	init(
		pointer: @escaping () -> CGPoint? = { CGEvent(source: nil)?.location },
		makeRead: (() -> Read)? = nil,
		now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
	) {
		self.pointer = pointer
		self.now = now
		self.makeRead =
			makeRead ?? {
				let probe = AXPointerProbe()
				return probe.read
			}
	}

	func start(onPointer: @escaping (CGPoint) -> Void, onPoint: @escaping (PointerTrail.PointChange) -> Void) {
		stop()
		let session = Session(read: makeRead())
		self.session = session
		let timer = Timer(timeInterval: PointerTrail.samplingInterval, repeats: true) { [weak self, weak session] _ in
			MainActor.assumeIsolated {
				guard let self, let session else { return }
				self.tick(session, onPointer: onPointer, onPoint: onPoint)
			}
		}
		session.timer = timer
		RunLoop.main.add(timer, forMode: .common)
		tick(session, onPointer: onPointer, onPoint: onPoint)
	}

	func stop() {
		session?.timer?.invalidate()
		session?.timer = nil
		session = nil
	}

	/// Stops the live sampler at once. The caller owns the returned value only until final word timings arrive.
	/// Get one final reading at the release point so the previous timer tick can't send a stale control.
	func finish(at now: Date = Date(), then done: @escaping (PointerTrail) -> Void) {
		guard let session else { return done(PointerTrail()) }
		let read = session.read
		let saved = session.trail
		let finalPoint = pointer()
		stop()
		guard let finalPoint else { return done(saved) }
		worker.async {
			let observation = read(finalPoint)
			DispatchQueue.main.async {
				var trail = saved
				trail.record(observation, point: finalPoint, at: now)
				done(trail)
			}
		}
	}

	private func tick(
		_ session: Session, onPointer: (CGPoint) -> Void, onPoint: @escaping (PointerTrail.PointChange) -> Void
	) {
		guard self.session === session, let point = pointer() else { return }
		let at = Date()
		if session.lastPointer != point {
			session.lastPointer = point
			onPointer(point)
		}
		guard self.session === session, !session.isReading else { return }
		if session.throttle.shouldHitTest(point: point, at: now()) {
			session.isReading = true
			worker.async { [weak self, weak session, read = session.read] in
				let observation = read(point)
				DispatchQueue.main.async { [weak self, weak session] in
					guard let self, let session, self.session === session else { return }
					session.isReading = false
					session.lastObservation = observation
					if let change = session.trail.record(observation, point: point, at: at) {
						session.lastChange = change
						onPoint(change)
					}
				}
			}
		} else if let cached = session.lastObservation {
			let observation: PointerTrail.Observation
			if case .control(let control) = cached, let frame = control.frame, !frame.contains(point) {
				observation = .area
			} else {
				observation = cached
			}
			if let change = session.trail.record(observation, point: point, at: at) {
				session.lastChange = change
				onPoint(change)
			}
		}
	}
}

/// One per show, accessed only on the sampler's serial worker.
private final class AXPointerProbe {
	private struct ElementKey: Hashable {
		let ref: AXUIElement

		func hash(into hasher: inout Hasher) { hasher.combine(CFHash(ref)) }
		static func == (a: Self, b: Self) -> Bool { CFEqual(a.ref, b.ref) }
	}

	private struct Ancestor {
		let ref: AXUIElement
		let role: String
	}

	private struct CachedHit {
		let element: AXUIElement
		let observation: PointerTrail.Observation
		let cachedAt: TimeInterval
		let selectionFrame: CGRect?
		let hasSelection: Bool
	}

	private static let timeout: Float = 0.05
	private static let walkBudget: TimeInterval = 0.15
	private static let maxAncestryDepth = 64
	private static let cacheTTL: TimeInterval = 0.5
	private lazy var system = AXUIElementCreateSystemWide()
	private var identities: [ElementKey: (id: Int, latest: Int)] = [:]
	private var sequence = 0
	private var lastHit: CachedHit?

	func read(_ point: CGPoint) -> PointerTrail.Observation {
		guard let hit = hitTest(point) else {
			lastHit = nil
			return offIfBlockedWindow(at: point) ?? .area
		}
		let now = ProcessInfo.processInfo.systemUptime
		if let cached = lastHit, CFEqual(hit, cached.element), now - cached.cachedAt < Self.cacheTTL,
			!cached.hasSelection || cached.selectionFrame?.contains(point) == true
		{
			return cached.observation
		}
		var pid: pid_t = 0
		guard AXUIElementGetPid(hit, &pid) == .success, pid != ProcessInfo.processInfo.processIdentifier else {
			lastHit = nil
			return offIfBlockedWindow(at: point) ?? .area
		}
		let app = NSRunningApplication(processIdentifier: pid)
		let name = app?.localizedName ?? "the app"
		let owner = app?.executableURL?.lastPathComponent ?? name
		let probeWindow = Redaction.Window(frame: .zero, owner: owner, bundleID: app?.bundleIdentifier, pid: pid)
		if NeverLookAt.contains(bundleID: app?.bundleIdentifier)
			|| Redaction.isBlocked(probeWindow, neverLookAt: NeverLookAt.added)
		{
			let blockedName = app?.bundleIdentifier.flatMap { Redaction.passwordManagers[$0] } ?? name
			let observation: PointerTrail.Observation = .off(reason: "Zen doesn't look at \(blockedName)")
			cache(hit: hit, observation: observation, at: now)
			return observation
		}

		var ancestry: [Ancestor] = []
		var current: AXUIElement? = hit
		let deadline = now + Self.walkBudget
		while let ref = current, ancestry.count < Self.maxAncestryDepth {
			guard ProcessInfo.processInfo.systemUptime < deadline, let node = ancestryAttributes(ref) else {
				return .off(reason: Redaction.refusal)
			}
			if DictationText.isSecure(role: node.role, subrole: node.subrole) {
				let observation: PointerTrail.Observation = .off(reason: "Zen doesn't look at passwords")
				cache(hit: hit, observation: observation, at: now)
				return observation
			}
			ancestry.append(Ancestor(ref: ref, role: node.role))
			if node.role == kAXWindowRole || node.role == kAXApplicationRole { break }
			current = node.parent
		}
		if ancestry.count == Self.maxAncestryDepth, current != nil { return .off(reason: Redaction.refusal) }
		let observation = describe(ancestry, hit: hit, point: point, app: app, name: name, deadline: deadline)
		cache(hit: hit, observation: observation, at: now)
		return observation
	}

	private func cache(hit: AXUIElement, observation: PointerTrail.Observation, at time: TimeInterval) {
		var selectionFrame: CGRect?
		var hasSelection = false
		if case .control(let control) = observation, control.selection != nil {
			hasSelection = true
			selectionFrame = control.frame
		}
		lastHit = CachedHit(
			element: hit, observation: observation, cachedAt: time,
			selectionFrame: selectionFrame, hasSelection: hasSelection)
	}

	private func hitTest(_ point: CGPoint) -> AXUIElement? {
		// The system-wide object's timeout applies to the process. Restore it immediately after the hit test.
		AXUIElementSetMessagingTimeout(system, Self.timeout)
		defer { AXUIElementSetMessagingTimeout(system, 0) }
		var element: AXUIElement?
		guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success else {
			return nil
		}
		return element
	}

	private func ancestryAttributes(_ ref: AXUIElement) -> (role: String, subrole: String?, parent: AXUIElement?)? {
		AXUIElementSetMessagingTimeout(ref, Self.timeout)
		let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXParentAttribute]
		var values: CFArray?
		if AXUIElementCopyMultipleAttributeValues(ref, attributes as CFArray, [], &values) == .success,
			let list = values as? [AnyObject], list.count == attributes.count, let role = list[0] as? String
		{
			return (role, list[1] as? String, element(from: list[2]))
		}
		guard let role: String = UIElements.attribute(ref, kAXRoleAttribute) else { return nil }
		return (role, UIElements.attribute(ref, kAXSubroleAttribute), UIElements.attribute(ref, kAXParentAttribute))
	}

	private func element(from value: CFTypeRef) -> AXUIElement? {
		guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
		return (value as! AXUIElement)
	}

	private func describe(
		_ ancestry: [Ancestor], hit: AXUIElement, point: CGPoint, app: NSRunningApplication?, name: String,
		deadline: TimeInterval
	) -> PointerTrail.Observation {
		let place = ancestry.contains(where: { $0.role == kAXToolbarRole }) ? "toolbar" : nil
		for ancestor in ancestry {
			guard ProcessInfo.processInfo.systemUptime < deadline else { break }
			guard
				UIElements.fieldKinds.contains(UIElements.kinds[ancestor.role] ?? "")
					|| ["AXStaticText", "AXWebArea", "AXDocument"].contains(ancestor.role),
				let selection = selection(at: point, in: ancestor.ref)
			else { continue }
			return .control(
				PointerTrail.Control(
					id: identity(of: ancestor.ref), kind: "selected text", label: "", app: name, frame: selection.frame,
					window: windowTitle(in: ancestry, hit: hit), place: place, selection: selection.text))
		}

		guard let nearest = ancestry.first(where: { UIElements.kinds[$0.role] != nil }),
			let mappedKind = UIElements.kinds[nearest.role], let node = UIElements.read(nearest.ref)
		else { return .area }
		let kind = (nearest.role == "AXCheckBox" && node.subrole == "AXSwitch") ? "switch" : mappedKind
		let directLabels = [node.title, node.description, node.help, node.placeholder]
		let hitText: String? =
			if let first = ancestry.first, first.role == kAXStaticTextRole {
				UIElements.attribute(first.ref, kAXValueAttribute)
			} else {
				nil
			}
		let label =
			(directLabels + [hitText]).compactMap { $0.flatMap { UIElements.cleaned($0) } }.first
			?? UIElements.label(of: node)
		var value: String?
		if kind == "checkbox", let state = node.rawValue as? NSNumber {
			value = state.intValue == 0 ? "unchecked" : (state.intValue == 1 ? "checked" : "mixed")
		} else if kind == "switch", let state = node.rawValue as? NSNumber {
			value = state.intValue == 0 ? "off" : "on"
		} else if UIElements.fieldKinds.contains(kind), let text = node.value {
			value = ContextPack.cut(text, around: nil, limit: ContextPack.textLimit)
		}
		var address: String?
		if kind == "link", let app, UIElements.isBrowser(app) {
			let url: URL? = UIElements.attribute(nearest.ref, kAXURLAttribute)
			let text: String? = UIElements.attribute(nearest.ref, kAXURLAttribute)
			address = (url?.absoluteString ?? text).flatMap(ContextPack.address)
		}
		return .control(
			PointerTrail.Control(
				id: identity(of: nearest.ref), kind: kind, label: label, app: name, frame: node.frame,
				window: windowTitle(in: ancestry, hit: hit), place: place, value: value, address: address))
	}

	private func windowTitle(in ancestry: [Ancestor], hit: AXUIElement) -> String? {
		let window: AXUIElement? =
			ancestry.first(where: { $0.role == kAXWindowRole })?.ref
			?? UIElements.attribute(hit, kAXWindowAttribute)
		guard let window else { return nil }
		let title: String? = UIElements.attribute(window, kAXTitleAttribute)
		return title.flatMap { UIElements.cleaned($0) }
	}

	private func selection(at point: CGPoint, in ref: AXUIElement) -> (text: String, frame: CGRect)? {
		guard let selected: AXValue = UIElements.attribute(ref, kAXSelectedTextRangeAttribute) else { return nil }
		var range = CFRange()
		guard AXValueGetValue(selected, .cfRange, &range), range.location >= 0, range.length > 0 else { return nil }
		var rawBounds: CFTypeRef?
		guard
			AXUIElementCopyParameterizedAttributeValue(
				ref, kAXBoundsForRangeParameterizedAttribute as CFString, selected, &rawBounds) == .success,
			let rawBounds, CFGetTypeID(rawBounds) == AXValueGetTypeID()
		else { return nil }
		var frame = CGRect.zero
		guard AXValueGetValue(rawBounds as! AXValue, .cgRect, &frame), let frame = UIElements.sane(frame),
			frame.contains(point)
		else { return nil }

		var position = point
		if let location = AXValueCreate(.cgPoint, &position) {
			var rawRange: CFTypeRef?
			if AXUIElementCopyParameterizedAttributeValue(
				ref, kAXRangeForPositionParameterizedAttribute as CFString, location, &rawRange) == .success,
				let rawRange, CFGetTypeID(rawRange) == AXValueGetTypeID()
			{
				var atPointer = CFRange()
				guard AXValueGetValue(rawRange as! AXValue, .cfRange, &atPointer), atPointer.location >= range.location,
					atPointer.location - range.location < range.length
				else { return nil }
			}
		}
		guard let text: String = UIElements.attribute(ref, kAXSelectedTextAttribute), !text.isEmpty else { return nil }
		return (ContextPack.cut(text, around: nil, limit: ContextPack.selectionLimit), frame)
	}

	private func identity(of ref: AXUIElement) -> Int {
		let key = ElementKey(ref: ref)
		sequence += 1
		if let existing = identities[key] {
			identities[key] = (existing.id, sequence)
			return existing.id
		}
		if identities.count >= PointerTrail.sampleLimit,
			let oldest = identities.min(by: { $0.value.latest < $1.value.latest })
		{
			identities.removeValue(forKey: oldest.key)
		}
		identities[key] = (sequence, sequence)
		return sequence
	}

	private func offIfBlockedWindow(at point: CGPoint) -> PointerTrail.Observation? {
		let ownPID = ProcessInfo.processInfo.processIdentifier
		guard
			let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
				as? [NSDictionary]
		else { return nil }
		for window in windows {
			guard let pidNumber = window[kCGWindowOwnerPID] as? NSNumber else { continue }
			let pid = pidNumber.int32Value
			guard pid != ownPID else { continue }
			if let alpha = window[kCGWindowAlpha] as? NSNumber, alpha.doubleValue <= 0 { continue }
			guard let bounds = window[kCGWindowBounds] as? NSDictionary,
				let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
				frame.width > 1, frame.height > 1, frame.contains(point)
			else { continue }
			let owner = window[kCGWindowOwnerName] as? String ?? "this app"
			let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
			let target = Redaction.Window(frame: frame, owner: owner, bundleID: bundleID, pid: pid)
			if Redaction.isBlocked(target, neverLookAt: NeverLookAt.added) {
				return .off(reason: "Zen doesn't look at \(Redaction.name(of: target))")
			}
			if (window[kCGWindowLayer] as? NSNumber)?.intValue == 0 { return nil }
		}
		return nil
	}
}
