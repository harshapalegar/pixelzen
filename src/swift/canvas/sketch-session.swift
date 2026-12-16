import AppKit
import ApplicationServices

// MARK: - Pure reveal scheduler

/// Decides when each shape in a sketch starts revealing (docs/zen/SKETCH-PLAN.md §S3).
/// Pure and deterministic: takes sentence-start events and monotonic clock readings with no timers of its own.
struct SketchScheduler: Equatable, Sendable {
	struct Entry: Equatable, Sendable {
		let id: String
		let index: Int
		/// 0-based reply sentence index this shape belongs to, or nil to reveal at once.
		let say: Int?
	}

	enum Trigger: Equatable, Sendable {
		case immediate
		case sentence(Int)
		case silent
		case replyEnded
	}

	struct Reveal: Equatable, Sendable {
		let id: String
		let index: Int
		let trigger: Trigger
		let at: TimeInterval
	}

	/// Reading pace between shapes when Zen isn't speaking aloud (silent mode / muted).
	static let silentPace: TimeInterval = 0.6

	private(set) var entries: [Entry]
	private(set) var isSilent: Bool
	private(set) var revealed: Set<String> = []
	private(set) var startedSentences: Set<Int>
	private(set) var revealOrder: [Reveal] = []
	private(set) var isReplyEnded = false
	private var silentBaseTime: TimeInterval
	private var silentQueue: [String]

	init(
		entries: [Entry],
		isSilent: Bool,
		playedSentences: Set<Int> = [],
		startedAt: TimeInterval
	) {
		self.entries = entries
		self.isSilent = isSilent
		self.startedSentences = playedSentences
		self.silentBaseTime = startedAt
		self.silentQueue = Self.orderedForSilent(entries)
	}

	var isAllRevealed: Bool { revealed.count == entries.count }

	private var maxStartedSentence: Int? { startedSentences.max() }

	/// Appends more shapes (`sketch` called with `add: true`), preserving already-revealed items and sentence state.
	mutating func append(entries added: [Entry], at now: TimeInterval) {
		entries.append(contentsOf: added)
		let more = Self.orderedForSilent(added)
		if isSilent {
			let remaining = silentQueue.filter { !revealed.contains($0) }
			silentBaseTime = remaining.isEmpty ? now : silentBaseTime
			silentQueue = remaining.isEmpty ? more : silentQueue + more
		} else {
			silentQueue.append(contentsOf: more)
		}
	}

	/// Shapes that should begin revealing at `now`.
	mutating func due(at now: TimeInterval) -> [Reveal] {
		var result: [Reveal] = []
		if isSilent {
			for (slot, id) in silentQueue.enumerated() where !revealed.contains(id) {
				let scheduled = silentBaseTime + Double(slot) * Self.silentPace
				guard now + 1e-6 >= scheduled, let entry = entries.first(where: { $0.id == id }) else { continue }
				let reveal = Reveal(id: entry.id, index: entry.index, trigger: .silent, at: now)
				revealed.insert(entry.id)
				revealOrder.append(reveal)
				result.append(reveal)
			}
			return result
		}

		let highest = maxStartedSentence
		for entry in entries where !revealed.contains(entry.id) {
			let trigger: Trigger?
			if let sentence = entry.say {
				if startedSentences.contains(sentence) || (highest.map { sentence <= $0 } ?? false) {
					trigger = .sentence(sentence)
				} else if isReplyEnded {
					trigger = .replyEnded
				} else {
					trigger = nil
				}
			} else {
				trigger = .immediate
			}
			if let trigger {
				let reveal = Reveal(id: entry.id, index: entry.index, trigger: trigger, at: now)
				revealed.insert(entry.id)
				revealOrder.append(reveal)
				result.append(reveal)
			}
		}
		return result
	}

	/// Reply sentence `sentence` (0-based) began playing aloud.
	mutating func sentenceStarted(_ sentence: Int, at now: TimeInterval) -> [Reveal] {
		if sentence >= 0 {
			for index in 0...sentence { startedSentences.insert(index) }
		}
		return due(at: now)
	}

	/// Reply will not be spoken (silent mode, muted, or quiet time): pace remaining shapes at `silentPace`.
	mutating func switchToSilent(at now: TimeInterval) -> [Reveal] {
		if !isSilent {
			isSilent = true
			silentBaseTime = now
			let remaining = entries.filter { !revealed.contains($0.id) }
			silentQueue = Self.orderedForSilent(remaining)
		}
		return due(at: now)
	}

	/// The reply finished playing (or displaying). In voice mode, flushes any remaining shapes whose `say` exceeded the
	/// spoken sentences; in silent mode, lets the reading-pace reveals continue.
	mutating func replyEnded(at now: TimeInterval) -> [Reveal] {
		isReplyEnded = true
		return isSilent ? [] : due(at: now)
	}

	/// When the next timed reveal is due in silent mode, or nil when waiting on voice / all revealed.
	func nextDueTime() -> TimeInterval? {
		guard isSilent else { return nil }
		for (slot, id) in silentQueue.enumerated() where !revealed.contains(id) {
			return silentBaseTime + Double(slot) * Self.silentPace
		}
		return nil
	}

	private static func orderedForSilent(_ items: [Entry]) -> [String] {
		items.sorted { lhs, rhs in
			let l = lhs.say ?? Int.min
			let r = rhs.say ?? Int.min
			return l != r ? l < r : lhs.index < rhs.index
		}.map(\.id)
	}
}

// MARK: - Pure lifetime decisions

/// Why a sketch went away, matching `sketch: ended (…)`.
enum SketchEnding: String, Equatable, Sendable {
	case escape
	case timeout
	case thanks
	case replaced
	case clicked
	case newRequest = "new request"
	case gone
}

/// Pure lifetime rules for a sketch (mirrors `PointLifetime` / `TrackDecision`).
struct SketchLifetime: Equatable, Sendable {
	/// Drawings linger this long after the reply ends (and all shapes have revealed).
	static let lingerSeconds: TimeInterval = 4.0
	/// Brief grace after the pointer leaves a drawing that kept it alive past `lingerSeconds`.
	static let hoverGraceSeconds: TimeInterval = 0.5
	/// Fade-out duration per shape (300 ms, last-drawn first).
	static let fadeSeconds: TimeInterval = 0.3
	/// Small stagger between shapes when fading last-drawn first.
	static let fadeStaggerSeconds: TimeInterval = 0.04
	/// Safety fallback if a sketch is started outside a normal reply lifecycle and never ends.
	static let fallbackIdleSeconds: TimeInterval = 60.0

	enum Event: Equatable {
		case escape
		case newRequest
		case replaced
		case utterance(String)
		case click(CGPoint, onAnchorWindow: Bool, drawings: [CGRect])
		case hover(CGPoint?, drawings: [CGRect], at: TimeInterval)
		case replyFinished(allRevealed: Bool, at: TimeInterval)
		case allRevealed(at: TimeInterval)
		case activity(at: TimeInterval)
		case allAnchorsGone
	}

	enum Change: Equatable {
		case pinned
		case ended(SketchEnding)
	}

	private(set) var isPinned = false
	private(set) var isReplyEnded = false
	private(set) var areAllRevealed = false
	private(set) var deadline: TimeInterval?
	private(set) var lastActivityAt: TimeInterval
	private(set) var ending: SketchEnding?

	init(at time: TimeInterval) {
		self.lastActivityAt = time
	}

	mutating func receive(_ event: Event) -> Change? {
		guard ending == nil else { return nil }
		switch event {
		case .escape:
			return end(.escape)
		case .replaced:
			return end(.replaced)
		case .allAnchorsGone:
			return end(.gone)
		case .newRequest:
			guard !isPinned else { return nil }
			return end(.newRequest)
		case .utterance(let text):
			if Self.isKeepUp(text) {
				isPinned = true
				deadline = nil
				return .pinned
			}
			guard !isPinned, Self.isAcknowledgement(text) else { return nil }
			return end(.thanks)
		case .click(let point, let onAnchorWindow, let drawings):
			guard !isPinned, onAnchorWindow, !Self.isPointerOver(point, drawings: drawings) else { return nil }
			return end(.clicked)
		case .replyFinished(let allRevealed, let time):
			isReplyEnded = true
			if allRevealed {
				areAllRevealed = true
				if !isPinned, deadline == nil { deadline = time + Self.lingerSeconds }
			}
			return nil
		case .allRevealed(let time):
			areAllRevealed = true
			lastActivityAt = time
			if isReplyEnded, !isPinned, deadline == nil { deadline = time + Self.lingerSeconds }
			return nil
		case .activity(let time):
			lastActivityAt = time
			return nil
		case .hover(let pointer, let drawings, let time):
			guard !isPinned else { return nil }
			let isOver = pointer.map { Self.isPointerOver($0, drawings: drawings) } ?? false
			if isOver {
				lastActivityAt = time
				if let current = deadline {
					deadline = max(current, time + Self.hoverGraceSeconds)
				}
				return nil
			}
			if let deadline, time >= deadline {
				return end(.timeout)
			}
			if !isReplyEnded, time - lastActivityAt >= Self.fallbackIdleSeconds {
				return end(.timeout)
			}
			return nil
		}
	}

	/// "Thanks", "got it", "okay": dismisses an unpinned sketch (mirrors `PointLifetime.isAcknowledgement`).
	static func isAcknowledgement(_ text: String) -> Bool {
		PointLifetime.isAcknowledgement(text)
	}

	/// "Leave it up", "keep it up": pins the sketch until Esc.
	static func isKeepUp(_ text: String) -> Bool {
		let said = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
		return [
			"leave it up", "leave that up", "leave them up", "leave this up",
			"keep it up", "keep that up", "keep them up", "keep this up",
		].contains(said)
	}

	/// True when `point` sits over (or within `padding` points of) any visible drawing's bounds.
	static func isPointerOver(_ point: CGPoint, drawings: [CGRect], padding: CGFloat = 6) -> Bool {
		drawings.contains { rect in
			!rect.isNull && !rect.isEmpty && rect.insetBy(dx: -padding, dy: -padding).contains(point)
		}
	}

	/// Last-drawn-first fade schedule: the most recently revealed shape begins fading at delay 0.
	static func fadeOrder(
		revealOrder: [String], stagger: TimeInterval = fadeStaggerSeconds
	) -> [(id: String, delay: TimeInterval)] {
		revealOrder.reversed().enumerated().map { offset, id in
			(id: id, delay: Double(offset) * stagger)
		}
	}

	private mutating func end(_ reason: SketchEnding) -> Change {
		ending = reason
		return .ended(reason)
	}
}

// MARK: - Dev hook JSON helper

/// Encodes `ScreenCanvas.shown` for the `canvasFrames` dev hook (`#if ZEN_DEV_HOOKS`).
enum SketchCanvasFrames {
	struct Box: Encodable, Equatable {
		let x: Double
		let y: Double
		let width: Double
		let height: Double

		init(_ rect: CGRect) {
			x = Double(rect.origin.x)
			y = Double(rect.origin.y)
			width = Double(rect.size.width)
			height = Double(rect.size.height)
		}
	}

	static func encode(_ shown: [String: CGRect]) -> String {
		let boxes = shown.mapValues(Box.init)
		let encoder = JSONEncoder()
		encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
		guard let data = try? encoder.encode(boxes), let text = String(data: data, encoding: .utf8) else {
			return "{}"
		}
		return text
	}
}

// MARK: - SketchSession

/// Runs one explanation sketch on `ScreenCanvas`: reveals shapes in time with Zen's spoken sentences (or at a reading
/// pace in silent mode), flies Zen as the pen via `GuideFlight`, follows anchors with `RingTracker`, and enforces the
/// lifetime rules (4 s post-reply linger, hover hold, click outside, Esc, "thanks", "leave it up").
@MainActor final class SketchSession {
	static let shared = SketchSession(observesMac: true)

	/// Redacted thread replay context handed in when a sketch begins (S4).
	struct ArchiveContext: Sendable {
		let sessionId: String
		let screenshotJPEG: Data
		let createdAt: Date
		let root: URL

		init(
			sessionId: String, screenshotJPEG: Data, createdAt: Date = Date(),
			root: URL = Constants.threadsDirectory
		) {
			self.sessionId = sessionId
			self.screenshotJPEG = screenshotJPEG
			self.createdAt = createdAt
			self.root = root
		}
	}

	/// Snapshot handed to persistence hooks (S4) when a sketch begins and once reveal timings settle.
	struct RecordSnapshot: Sendable {
		struct Step: Sendable {
			let drawing: CanvasDrawing
			let say: Int?
			let revealOffset: Double
		}

		let id: String
		let caption: String?
		let summary: String
		let displayFrame: CGRect
		let steps: [Step]
	}

	var canvas: CanvasDrawingSurface?
	var flight: GuideFlying?
	var isSilent: () -> Bool = { false }
	var isReducedMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
	var onShowingChanged: (() -> Void)?
	/// Notified when a sketch starts and when reveal timings update (wired to `SketchStore` in S4).
	var onSnapshot: ((RecordSnapshot) -> Void)?

	var isShowing: Bool { active != nil }
	var isPinned: Bool { active?.lifetime.isPinned == true }

	private struct TrackedShape {
		let id: String
		let index: Int
		var shape: SketchShape
		var targetFrame: CGRect
		var toFrame: CGRect?
		let targetAnchor: SketchTarget.Anchor
		let toAnchor: SketchTarget.Anchor?
		let targetLabel: String
		let toLabel: String?
		let say: Int?
		let style: CanvasStyle
		let colour: CanvasColour
		let seed: UInt64
		let displayFrame: CGRect
		let accessibilityLabel: String
		let description: String
		var drawing: CanvasDrawing
		var targetTrack: TrackDecision
		var toTrack: TrackDecision?
		let windowIDs: [CGWindowID]
		var isRevealed = false
		var isOnCanvas = false
		var isHidden = false
		var isGone = false
	}

	private struct Active {
		let id = UUID()
		let recordID = UUID().uuidString
		var caption: String?
		let displayFrame: CGRect
		var shapes: [TrackedShape]
		var scheduler: SketchScheduler
		var lifetime: SketchLifetime
		var anchorWindowIDs: Set<CGWindowID>
		var hasFlownOut = false
		var archive: ArchiveContext?
		var hasSavedScreenshot = false
	}

	private var active: Active?
	private var sessionCounter = 0
	private var trackers: [String: RingTracker] = [:]
	private var revealTimer: DispatchSourceTimer?
	private var hoverTimer: DispatchSourceTimer?
	private var monitors: [Any] = []
	private var fadeTasks: [Task<Void, Never>] = []
	/// Sentence indices already playing for the currently active spoken reply (cleared when the reply ends).
	private var isSpeakingReply = false
	private var speakingSeq: Int?
	private var playedSentencesForTurn: Set<Int> = []

	private let observesMac: Bool
	private let clock: () -> TimeInterval
	private let pointer: () -> CGPoint?

	/// Hover polling interval while drawings are up (4 times a second, stopped as soon as drawings clear or pin).
	static let hoverPollIntervalMs = 250

	init(
		canvas: CanvasDrawingSurface? = nil,
		flight: GuideFlying? = nil,
		observesMac: Bool = false,
		isSilent: @escaping () -> Bool = { false },
		isReducedMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
		clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
		pointer: @escaping () -> CGPoint? = { CGEvent(source: nil)?.location }
	) {
		self.canvas = canvas
		self.flight = flight
		self.observesMac = observesMac
		self.isSilent = isSilent
		self.isReducedMotion = isReducedMotion
		self.clock = clock
		self.pointer = pointer
	}

	// MARK: - Starting / adding shapes

	func show(_ resolved: SketchTarget.ResolvedSketch, archive: ArchiveContext? = nil, at time: TimeInterval? = nil) {
		let now = time ?? clock()
		Log.info(message: resolved.logLine)

		if resolved.add, var existing = active {
			let baseIndex = existing.shapes.count
			let newTracked = makeTrackedShapes(from: resolved.shapes, baseIndex: baseIndex, sessionNum: sessionCounter)
			existing.shapes.append(contentsOf: newTracked)
			if let caption = resolved.caption { existing.caption = caption }
			if existing.archive == nil, let archive { existing.archive = archive }
			existing.anchorWindowIDs.formUnion(collectAnchorWindowIDs(for: newTracked))
			existing.scheduler.append(
				entries: newTracked.map { SketchScheduler.Entry(id: $0.id, index: $0.index, say: $0.say) },
				at: now)
			_ = existing.lifetime.receive(.activity(at: now))
			active = existing
			if observesMac { startTrackers(for: newTracked, sessionID: existing.id) }
			let due = existing.scheduler.due(at: now)
			applyReveals(due, at: now)
			scheduleNextSilentReveal()
			emitSnapshot()
			return
		}

		if active != nil { end(.replaced, fadeImmediately: true) }
		for task in fadeTasks { task.cancel() }
		fadeTasks.removeAll()

		sessionCounter += 1
		let tracked = makeTrackedShapes(from: resolved.shapes, baseIndex: 0, sessionNum: sessionCounter)
		let entries = tracked.map { SketchScheduler.Entry(id: $0.id, index: $0.index, say: $0.say) }
		let played = isSpeakingReply ? playedSentencesForTurn : []
		let scheduler = SketchScheduler(entries: entries, isSilent: isSilent(), playedSentences: played, startedAt: now)
		let windowIDs = collectAnchorWindowIDs(for: tracked)

		let newActive = Active(
			caption: resolved.caption,
			displayFrame: resolved.displayFrame,
			shapes: tracked,
			scheduler: scheduler,
			lifetime: SketchLifetime(at: now),
			anchorWindowIDs: windowIDs,
			archive: archive)
		active = newActive

		if observesMac {
			startTrackers(for: tracked, sessionID: newActive.id)
			startClickMonitors(sessionID: newActive.id)
			startHoverTimer(sessionID: newActive.id)
		}

		onShowingChanged?()
		let due = active?.scheduler.due(at: now) ?? []
		applyReveals(due, at: now)
		scheduleNextSilentReveal()
		emitSnapshot()
	}

	// MARK: - Voice & reply lifecycle

	/// A reply began speaking aloud for request `seq`.
	func replySpeakingStarted(seq: Int?) {
		if !isSpeakingReply || speakingSeq != seq {
			isSpeakingReply = true
			speakingSeq = seq
			playedSentencesForTurn = []
		}
	}

	/// Reply sentence `sentence` (0-based) began playing through `Speaker`.
	func sentenceStarted(_ sentence: Int, at time: TimeInterval? = nil) {
		let now = time ?? clock()
		if sentence >= 0 {
			for index in 0...sentence { playedSentencesForTurn.insert(index) }
		}
		guard active != nil else { return }
		let due = active?.scheduler.sentenceStarted(sentence, at: now) ?? []
		applyReveals(due, at: now)
		if !due.isEmpty { emitSnapshot() }
	}

	/// Reply is silent / muted / quiet: pace any unrevealed shapes at reading speed.
	func switchToSilent(at time: TimeInterval? = nil) {
		let now = time ?? clock()
		guard active != nil else { return }
		let due = active?.scheduler.switchToSilent(at: now) ?? []
		applyReveals(due, at: now)
		scheduleNextSilentReveal()
		if !due.isEmpty { emitSnapshot() }
	}

	/// The spoken (or silent) reply finished: Zen flies home, any leftover shapes flush, and the 4 s linger starts.
	func replyEnded(at time: TimeInterval? = nil) {
		let now = time ?? clock()
		isSpeakingReply = false
		speakingSeq = nil
		playedSentencesForTurn = []
		guard active != nil else { return }

		if active?.hasFlownOut == true {
			active?.hasFlownOut = false
			flight?.flyHome(completion: nil)
		}
		let due = active?.scheduler.replyEnded(at: now) ?? []
		applyReveals(due, at: now)
		if !due.isEmpty { emitSnapshot() }

		let allRevealed = active?.scheduler.isAllRevealed ?? true
		if let change = active?.lifetime.receive(.replyFinished(allRevealed: allRevealed, at: now)) {
			applyLifetimeChange(change)
		}
	}

	// MARK: - User & lifetime events

	@discardableResult func receive(_ event: SketchLifetime.Event) -> SketchLifetime.Change? {
		if case .newRequest = event {
			isSpeakingReply = false
			speakingSeq = nil
			playedSentencesForTurn = []
		}
		guard active != nil else { return nil }
		guard let change = active?.lifetime.receive(event) else { return nil }
		applyLifetimeChange(change)
		return change
	}

	/// Polls silent-mode pacing and hover/timeout once (called by timers, and directly in unit tests).
	func tick(at time: TimeInterval? = nil) {
		let now = time ?? clock()
		guard let current = active else { return }
		let due = active?.scheduler.due(at: now) ?? []
		if !due.isEmpty {
			applyReveals(due, at: now)
			scheduleNextSilentReveal()
			emitSnapshot()
		}
		guard active?.id == current.id else { return }
		let visible = visibleDrawingBounds()
		if let change = active?.lifetime.receive(.hover(pointer(), drawings: visible, at: now)) {
			applyLifetimeChange(change)
		}
	}

	/// Applies a tracker reading for one shape endpoint (called by `RingTracker` and directly in unit tests).
	func applyTrackReading(
		_ reading: TrackDecision.Reading, shapeID: String, isTo: Bool = false, at time: TimeInterval? = nil
	) {
		let now = time ?? clock()
		guard var current = active,
			let idx = current.shapes.firstIndex(where: { $0.id == shapeID }),
			!current.shapes[idx].isGone
		else { return }

		var item = current.shapes[idx]
		let previousDecision = isTo ? (item.toTrack ?? item.targetTrack) : item.targetTrack
		let next = TrackDecision.next(previousDecision, reading)
		if isTo { item.toTrack = next.state } else { item.targetTrack = next.state }

		switch next.action {
		case .end:
			item.isGone = true
			current.shapes[idx] = item
			active = current
			stopTrackers(forShapeID: shapeID)
			if item.isRevealed { canvas?.remove(id: shapeID, fade: SketchLifetime.fadeSeconds) }
			if current.shapes.allSatisfy(\.isGone) {
				if let change = active?.lifetime.receive(.allAnchorsGone) { applyLifetimeChange(change) }
			}
			return

		case .hide:
			item.isHidden = true
			current.shapes[idx] = item
			active = current
			if item.isRevealed { canvas?.hide(id: shapeID) }
			return

		case .move(let geometry):
			let previousFrame = isTo ? (item.toFrame ?? geometry.frame) : item.targetFrame
			if isTo {
				item.toFrame = geometry.frame
			} else {
				item.targetFrame = geometry.frame
				if case .path(let points) = item.shape {
					let dx = geometry.frame.origin.x - previousFrame.origin.x
					let dy = geometry.frame.origin.y - previousFrame.origin.y
					item.shape = .path(points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) })
				}
			}
			let endpointHidden =
				item.targetTrack.hidden != nil || (item.toTrack?.hidden != nil)
				|| item.targetTrack.geometry.placement != .onscreen
				|| (item.toTrack.map { $0.geometry.placement != .onscreen } ?? false)
			item.isHidden = endpointHidden
			current.shapes[idx] = item
			active = current

			if endpointHidden {
				if item.isRevealed { canvas?.hide(id: shapeID) }
				return
			}
			let relaid = layoutDrawing(for: idx, in: current)
			active?.shapes[idx].drawing = relaid
			_ = active?.lifetime.receive(.activity(at: now))
			if item.isRevealed {
				if item.isOnCanvas {
					canvas?.move(id: shapeID, to: relaid)
				} else {
					active?.shapes[idx].isOnCanvas = true
					canvas?.put(relaid, id: shapeID, layer: .sketch)
				}
			}

		case .stay, .reread:
			current.shapes[idx] = item
			active = current
		}
	}

	// MARK: - Internals

	private func applyReveals(_ reveals: [SketchScheduler.Reveal], at now: TimeInterval) {
		guard !reveals.isEmpty else { return }
		for reveal in reveals {
			guard let current = active, let idx = current.shapes.firstIndex(where: { $0.id == reveal.id }),
				!current.shapes[idx].isGone
			else { continue }
			active?.shapes[idx].isRevealed = true
			let item = current.shapes[idx]
			let drawing = layoutDrawing(for: idx, in: current)
			active?.shapes[idx].drawing = drawing

			switch reveal.trigger {
			case .sentence(let k):
				Log.info(message: "sketch: shape \(reveal.index) revealed on sentence \(k)")
			case .immediate:
				Log.info(message: "sketch: shape \(reveal.index) revealed immediately")
			case .silent:
				Log.info(message: "sketch: shape \(reveal.index) revealed (silent)")
			case .replyEnded:
				Log.info(message: "sketch: shape \(reveal.index) revealed (reply ended)")
			}

			if !item.isHidden {
				flyPen(for: idx, in: current)
				active?.shapes[idx].isOnCanvas = true
				canvas?.put(drawing, id: item.id, layer: .sketch)
			}
			_ = active?.lifetime.receive(.activity(at: now))
		}
		if active?.scheduler.isAllRevealed == true {
			if let change = active?.lifetime.receive(.allRevealed(at: now)) {
				applyLifetimeChange(change)
			}
		}
	}

	private func flyPen(for idx: Int, in current: Active) {
		guard !isReducedMotion(), let flight else { return }
		let item = current.shapes[idx]
		let placement = placement(for: idx, in: current)
		let start = SketchLayout.penStart(for: item.shape, at: placement)
		let penBox = CGRect(x: start.x - 8, y: start.y - 8, width: 16, height: 16)
		let target = FlightTarget(ring: penBox, control: item.targetFrame, caption: nil)
		if current.hasFlownOut {
			flight.retarget(to: target, captionSide: nil)
		} else {
			active?.hasFlownOut = true
			flight.fly(to: target, captionSide: nil)
		}
	}

	private func placement(for idx: Int, in current: Active) -> SketchPlacement {
		let item = current.shapes[idx]
		var avoid: [CGRect] = []
		for (otherIdx, other) in current.shapes.enumerated() where otherIdx != idx && !other.isGone {
			avoid.append(other.targetFrame)
			if let toFrame = other.toFrame { avoid.append(toFrame) }
		}
		return SketchPlacement(
			target: item.targetFrame,
			to: item.toFrame,
			screen: item.displayFrame,
			avoid: avoid,
			style: item.style,
			colour: item.colour,
			seed: item.seed,
			reduceMotion: isReducedMotion())
	}

	private func layoutDrawing(for idx: Int, in current: Active) -> CanvasDrawing {
		let item = current.shapes[idx]
		var drawing = SketchLayout.drawing(for: item.shape, at: placement(for: idx, in: current))
		drawing.accessibilityLabel = item.accessibilityLabel
		return drawing
	}

	private func applyLifetimeChange(_ change: SketchLifetime.Change) {
		switch change {
		case .pinned:
			stopHoverTimer()
			Log.info(message: "sketch: pinned (leave it up)")
		case .ended(let reason):
			end(reason, fadeImmediately: reason == .replaced)
		}
	}

	private func end(_ reason: SketchEnding, fadeImmediately: Bool) {
		guard let current = active else { return }
		active = nil
		stopObserving()
		if current.hasFlownOut { flight?.flyHome(completion: nil) }

		let activeOnCanvas = Set(current.shapes.filter { $0.isOnCanvas && !$0.isGone }.map(\.id))
		let revealedIDs = current.scheduler.revealOrder.map(\.id).filter { activeOnCanvas.contains($0) }
		if fadeImmediately {
			for id in revealedIDs { canvas?.remove(id: id, fade: 0) }
		} else {
			let plan = SketchLifetime.fadeOrder(revealOrder: revealedIDs)
			for step in plan {
				if step.delay <= 0 {
					canvas?.remove(id: step.id, fade: SketchLifetime.fadeSeconds)
				} else {
					let canvas = self.canvas
					let task = Task { @MainActor in
						do { try await Task.sleep(for: .seconds(step.delay)) } catch { return }
						canvas?.remove(id: step.id, fade: SketchLifetime.fadeSeconds)
					}
					fadeTasks.append(task)
				}
			}
		}
		Log.info(message: "sketch: ended (\(reason.rawValue))")
		onShowingChanged?()
	}

	private func visibleDrawingBounds() -> [CGRect] {
		guard let current = active else { return [] }
		return current.shapes.compactMap { shape in
			guard shape.isRevealed, !shape.isHidden, !shape.isGone else { return nil }
			return shape.drawing.bounds
		}
	}

	private func emitSnapshot() {
		guard let current = active, onSnapshot != nil || current.archive != nil else { return }
		let revealTimes = Dictionary(
			current.scheduler.revealOrder.map { ($0.id, $0.at) }, uniquingKeysWith: { first, _ in first })
		let firstTime = current.scheduler.revealOrder.first?.at
		let ordered: [TrackedShape]
		if !current.scheduler.revealOrder.isEmpty {
			let revealedLookup = Dictionary(
				current.scheduler.revealOrder.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
			ordered = current.shapes.sorted { lhs, rhs in
				let l = revealedLookup[lhs.id] ?? (current.shapes.count + lhs.index)
				let r = revealedLookup[rhs.id] ?? (current.shapes.count + rhs.index)
				return l < r
			}
		} else {
			ordered = current.shapes.sorted { lhs, rhs in
				let l = lhs.say ?? Int.min
				let r = rhs.say ?? Int.min
				return l != r ? l < r : lhs.index < rhs.index
			}
		}

		var steps: [RecordSnapshot.Step] = []
		steps.reserveCapacity(ordered.count)
		for (slot, item) in ordered.enumerated() {
			let offset: Double
			if let revealedAt = revealTimes[item.id], let base = firstTime {
				offset = max(0, revealedAt - base)
			} else {
				offset = Double(slot) * SketchScheduler.silentPace
			}
			steps.append(RecordSnapshot.Step(drawing: item.drawing, say: item.say, revealOffset: offset))
		}
		let summary = current.shapes.map(\.description).joined(separator: ", ")
		let snapshot = RecordSnapshot(
			id: current.recordID,
			caption: current.caption,
			summary: summary,
			displayFrame: current.displayFrame,
			steps: steps)
		onSnapshot?(snapshot)

		if let archive = current.archive {
			let saved = SavedSketch(
				id: snapshot.id,
				sessionId: archive.sessionId,
				createdAt: archive.createdAt,
				caption: snapshot.caption,
				summary: snapshot.summary,
				displayFrame: snapshot.displayFrame,
				screenshotFilename: "\(snapshot.id).jpg",
				steps: snapshot.steps.map {
					SavedSketch.Step(drawing: $0.drawing, say: $0.say, revealOffset: $0.revealOffset)
				})
			let jpeg = current.hasSavedScreenshot ? nil : archive.screenshotJPEG
			active?.hasSavedScreenshot = true
			SketchStore.saveAsync(saved, screenshotJPEG: jpeg, root: archive.root)
		}
	}

	private func makeTrackedShapes(
		from resolved: [SketchTarget.ResolvedShape], baseIndex: Int, sessionNum: Int
	) -> [TrackedShape] {
		resolved.enumerated().map { offset, item in
			let shapeIndex = baseIndex + offset
			let id = "sketch.\(sessionNum).\(shapeIndex)"
			let targetTrack = TrackDecision(geometry: PointTarget.Geometry(frame: item.target.frame))
			let toTrack = item.to.map { TrackDecision(geometry: PointTarget.Geometry(frame: $0.frame)) }
			let windowIDs = [item.target.windowID, item.to?.windowID].compactMap { $0 }
			return TrackedShape(
				id: id,
				index: shapeIndex,
				shape: item.shape,
				targetFrame: item.target.frame,
				toFrame: item.to?.frame,
				targetAnchor: item.target.anchor,
				toAnchor: item.to?.anchor,
				targetLabel: item.target.label,
				toLabel: item.to?.label,
				say: item.say,
				style: item.style,
				colour: item.colour,
				seed: item.seed,
				displayFrame: item.target.displayFrame,
				accessibilityLabel: item.drawing.accessibilityLabel,
				description: item.description,
				drawing: item.drawing,
				targetTrack: targetTrack,
				toTrack: toTrack,
				windowIDs: windowIDs)
		}
	}

	// MARK: - Live trackers, hover timer and click monitors

	private func startTrackers(for shapes: [TrackedShape], sessionID: UUID) {
		for item in shapes {
			if let tracker = makeTracker(for: item.targetAnchor, shapeID: item.id, isTo: false, sessionID: sessionID) {
				trackers["\(item.id).from"] = tracker
			}
			if let toAnchor = item.toAnchor,
				let tracker = makeTracker(for: toAnchor, shapeID: item.id, isTo: true, sessionID: sessionID)
			{
				trackers["\(item.id).to"] = tracker
			}
		}
	}

	private func makeTracker(
		for anchor: SketchTarget.Anchor, shapeID: String, isTo: Bool, sessionID: UUID
	) -> RingTracker? {
		let update: RingTracker.Update = { [weak self] reading, time, _ in
			guard let self, self.active?.id == sessionID else { return }
			self.applyTrackReading(reading, shapeID: shapeID, isTo: isTo, at: time)
		}
		switch anchor {
		case .element(let pointTarget), .coordinate(let pointTarget):
			guard pointTarget.anchor != nil || pointTarget.coordinateWindow != nil else { return nil }
			let reader = RingFrameReader(target: pointTarget)
			return RingTracker(
				anchor: pointTarget.anchor,
				patch: reader.patch,
				read: reader.read,
				verifyClick: reader.verifyClick,
				update: update)

		case .region(let rect, let window):
			guard let window else { return nil }
			return RingTracker(
				anchor: nil,
				read: { displays in Self.readWindowBound(originalRect: rect, window: window, displays: displays) },
				verifyClick: { RingWindow.acceptsClick(target: window.id, clicked: $0.window) },
				update: update)

		case .path(let points, let window):
			guard let window, !points.isEmpty else { return nil }
			var rect = CGRect.null
			for pt in points { rect = rect.union(CGRect(origin: pt, size: .zero)) }
			let box = CGRect(
				x: rect.minX, y: rect.minY,
				width: max(SketchTarget.coordinateBoxSize, rect.width),
				height: max(SketchTarget.coordinateBoxSize, rect.height))
			return RingTracker(
				anchor: nil,
				read: { displays in Self.readWindowBound(originalRect: box, window: window, displays: displays) },
				verifyClick: { RingWindow.acceptsClick(target: window.id, clicked: $0.window) },
				update: update)
		}
	}

	private nonisolated static func readWindowBound(
		originalRect: CGRect, window: RingWindow, displays: [CGRect]
	) -> TrackDecision.Reading {
		guard let onScreen = RingWindow.onScreen() else { return .unavailable }
		if let current = onScreen.first(where: { $0.id == window.id && $0.pid == window.pid }) {
			let moved = originalRect.offsetBy(
				dx: current.frame.minX - window.frame.minX,
				dy: current.frame.minY - window.frame.minY)
			let geometry = PointTarget.Geometry(frame: moved, visibleArea: current.frame, displays: displays)
			return RingWindow.reading(geometry, windowID: window.id, pid: window.pid, windows: onScreen)
		}
		// Distinguish closed window (destroyed) from another Space / minimized (unavailable).
		let existing =
			CGWindowListCopyWindowInfo([.optionIncludingWindow], window.id) as? [[CFString: Any]] ?? []
		return existing.isEmpty ? .destroyed : .unavailable
	}

	private func collectAnchorWindowIDs(for shapes: [TrackedShape]) -> Set<CGWindowID> {
		Set(shapes.flatMap(\.windowIDs))
	}

	private func scheduleNextSilentReveal() {
		revealTimer?.cancel()
		revealTimer = nil
		guard observesMac, let current = active, let nextAt = current.scheduler.nextDueTime() else { return }
		let sessionID = current.id
		let delay = max(0.01, nextAt - clock())
		let timer = DispatchSource.makeTimerSource(queue: .main)
		timer.schedule(deadline: .now() + delay)
		timer.setEventHandler { [weak self] in
			guard let self, self.active?.id == sessionID else { return }
			self.tick()
		}
		revealTimer = timer
		timer.resume()
	}

	private func startHoverTimer(sessionID: UUID) {
		stopHoverTimer()
		let timer = DispatchSource.makeTimerSource(queue: .main)
		timer.schedule(
			deadline: .now() + .milliseconds(Self.hoverPollIntervalMs),
			repeating: .milliseconds(Self.hoverPollIntervalMs),
			leeway: .milliseconds(40))
		timer.setEventHandler { [weak self] in
			guard let self, self.active?.id == sessionID else { return }
			self.tick()
		}
		hoverTimer = timer
		timer.resume()
	}

	private func stopHoverTimer() {
		hoverTimer?.cancel()
		hoverTimer = nil
	}

	private func startClickMonitors(sessionID: UUID) {
		stopClickMonitors()
		let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
		if let global = NSEvent.addGlobalMonitorForEvents(
			matching: clicks,
			handler: { [weak self] event in
				MainActor.assumeIsolated { self?.clicked(event, during: sessionID) }
			})
		{
			monitors.append(global)
		}
		if let local = NSEvent.addLocalMonitorForEvents(
			matching: clicks,
			handler: { [weak self] event in
				MainActor.assumeIsolated { self?.clicked(event, during: sessionID) }
				return event
			})
		{
			monitors.append(local)
		}
	}

	private func stopClickMonitors() {
		monitors.forEach(NSEvent.removeMonitor)
		monitors.removeAll()
	}

	private func clicked(_ event: NSEvent, during sessionID: UUID) {
		guard let current = active, current.id == sessionID, let cgEvent = event.cgEvent,
			cgEvent.getIntegerValueField(.eventSourceUnixProcessID) != Int64(ProcessInfo.processInfo.processIdentifier)
		else { return }
		let point = cgEvent.location
		let routedWindow = cgEvent.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)
		let underPointer = cgEvent.getIntegerValueField(.mouseEventWindowUnderMousePointer)
		let clickedWindow = CGWindowID(exactly: routedWindow > 0 ? routedWindow : underPointer)
			.flatMap { $0 == 0 ? nil : $0 }
		let onAnchorWindow = clickedWindow.map { current.anchorWindowIDs.contains($0) } ?? false
		let visible = visibleDrawingBounds()
		if let change = active?.lifetime.receive(.click(point, onAnchorWindow: onAnchorWindow, drawings: visible)) {
			applyLifetimeChange(change)
		}
	}

	private func stopTrackers(forShapeID shapeID: String) {
		for suffix in [".from", ".to"] {
			let key = shapeID + suffix
			trackers.removeValue(forKey: key)?.stop()
		}
	}

	private func stopObserving() {
		revealTimer?.cancel()
		revealTimer = nil
		stopHoverTimer()
		stopClickMonitors()
		for tracker in trackers.values { tracker.stop() }
		trackers.removeAll()
	}
}
