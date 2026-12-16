import AppKit
import SwiftUI

// Walkthrough island card (docs/zen/SHOW-ME-PLAN.md §6b).
// Pure `WalkthroughCardState` value type aligned with §6a's `Walkthrough` / `WalkthroughProgress`, SwiftUI card view
// with a thin pixel progress bar and hover/touch Back · Next · Stop controls, VoiceOver announcements, and an
// off-screen PNG preview renderer in light and dark themes.

/// Visual theme for `WalkthroughCardView` (PixelZen's dark island chrome and a high-contrast light variant for light
/// surfaces and review boards).
enum WalkthroughCardTheme: String, Equatable, Sendable, CaseIterable {
	case dark
	case light
}

/// Pure, testable value type for the walkthrough island card (step n of m, title, current instruction, per-step
/// done/skipped/waiting/failed states, and transitions 6b.1–6b.6).
struct WalkthroughCardState: Equatable, Sendable {
	/// How long the finished confirmation ("All 6 steps done") stays on screen before clearing.
	static let finishedDisplayDuration: TimeInterval = 3.0

	enum StepStatus: String, Equatable, Sendable {
		case pending
		case current
		case waiting
		case done
		case skipped
		case failed

		init(_ status: Walkthrough.Step.Status, isWaiting: Bool = false) {
			switch status {
			case .pending: self = .pending
			case .current: self = isWaiting ? .waiting : .current
			case .done: self = .done
			case .skipped: self = .skipped
			case .failed: self = .failed
			}
		}
	}

	struct Step: Equatable, Sendable {
		var caption: String
		var status: StepStatus

		init(caption: String, status: StepStatus = .pending) {
			self.caption = caption
			self.status = status
		}
	}

	enum Status: Equatable, Sendable {
		case running
		case waiting
		case paused
		case failed(prompt: String)
		case finished(done: Int, skipped: Int, stopped: Bool)

		var isFinished: Bool {
			if case .finished = self { return true }
			return false
		}

		var isFailed: Bool {
			if case .failed = self { return true }
			return false
		}
	}

	/// Walkthrough goal / title (e.g. "Turn on FileVault").
	var title: String
	/// One-based index of the current step (`1...stepTotal`).
	var stepIndex: Int
	/// Total number of steps (`>= 1`).
	var stepTotal: Int
	/// Current step instruction (e.g. "Click Security").
	var instruction: String
	/// Optional secondary hint or failure prompt.
	var detail: String?
	/// Per-step statuses powering the thin pixel progress bar.
	var steps: [Step]
	/// Overall lifecycle status of the card.
	var status: Status

	init(
		title: String,
		stepIndex: Int,
		stepTotal: Int,
		instruction: String,
		detail: String? = nil,
		steps: [Step]? = nil,
		status: Status = .running
	) {
		let clampedTotal = max(1, stepTotal)
		let clampedIndex = min(max(1, stepIndex), clampedTotal)
		self.title = title
		self.stepIndex = clampedIndex
		self.stepTotal = clampedTotal
		self.instruction = instruction
		self.detail = detail
		self.status = status
		if let steps, steps.count == clampedTotal {
			self.steps = steps
		} else {
			self.steps = Self.synthesisedSteps(
				total: clampedTotal, currentIndex: clampedIndex, currentCaption: instruction, status: status)
		}
	}

	/// Builds a card state directly from §6a's `Walkthrough` model.
	init(walkthrough: Walkthrough, isWaiting: Bool = false) {
		let total = max(1, walkthrough.steps.count)
		let index = min(max(1, walkthrough.index), total)
		let currentStep = walkthrough.current
		let doneCount = walkthrough.steps.count(where: { $0.status == .done })
		let skippedCount = walkthrough.steps.count(where: { $0.status == .skipped })
		let stoppedEarly = walkthrough.phase == .finished && (doneCount + skippedCount) < total

		let cardStatus: Status
		let cardDetail: String?
		switch walkthrough.phase {
		case .running:
			if currentStep.status == .failed {
				cardStatus = .failed(prompt: Walkthrough.failurePrompt)
				cardDetail = Walkthrough.failurePrompt
			} else if isWaiting {
				cardStatus = .waiting
				cardDetail = nil
			} else {
				cardStatus = .running
				cardDetail = nil
			}
		case .paused:
			cardStatus = .paused
			cardDetail = nil
		case .finished:
			cardStatus = .finished(done: doneCount, skipped: skippedCount, stopped: stoppedEarly)
			cardDetail = nil
		}

		let mappedSteps = walkthrough.steps.enumerated().map { offset, step in
			let activeWaiting = isWaiting && walkthrough.phase == .running && (offset + 1) == index
			return Step(caption: step.instruction.caption, status: StepStatus(step.status, isWaiting: activeWaiting))
		}

		self.title = walkthrough.goal
		self.stepIndex = index
		self.stepTotal = total
		self.instruction = currentStep.instruction.caption
		self.detail = cardDetail
		self.steps = mappedSteps
		self.status = cardStatus
	}

	/// Builds a card state from §6a's lightweight `WalkthroughProgress` update.
	init(progress: WalkthroughProgress, title: String = "", isWaiting: Bool = false) {
		let total = max(1, progress.total)
		let index = min(max(1, progress.index), total)
		let status: Status =
			switch progress.phase {
			case .running:
				progress.isFailed
					? .failed(prompt: Walkthrough.failurePrompt) : isWaiting ? .waiting : .running
			case .paused: .paused
			case .finished: .finished(done: total, skipped: 0, stopped: false)
			}
		self.init(
			title: title, stepIndex: index, stepTotal: total, instruction: progress.caption, detail: nil,
			steps: nil, status: status)
	}

	// MARK: - Formatted display strings (§6b)

	/// Primary headline shown on the island card.
	var headline: String {
		switch status {
		case .running, .waiting, .failed:
			let clean = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
			return clean.isEmpty
				? "Step \(stepIndex) of \(stepTotal)"
				: "Step \(stepIndex) of \(stepTotal): \(clean)"
		case .paused:
			return "Paused at step \(stepIndex) of \(stepTotal) · Continue"
		case .finished(let done, let skipped, let stopped):
			if stopped {
				return "Stopped at step \(stepIndex) of \(stepTotal)"
			}
			if skipped == 0 && done == stepTotal {
				return stepTotal == 1 ? "1 step done" : "All \(stepTotal) steps done"
			}
			return "\(done) done, \(skipped) skipped"
		}
	}

	/// Short status badge shown on the trailing edge of the header.
	var statusBadge: String {
		switch status {
		case .running: return "\(stepIndex)/\(stepTotal)"
		case .waiting: return "Waiting..."
		case .paused: return "Paused"
		case .failed: return "Needs a hand"
		case .finished(_, _, let stopped): return stopped ? "Stopped" : "Done"
		}
	}

	/// Announcement string read aloud by VoiceOver whenever the step or state changes.
	var voiceOverAnnouncement: String {
		switch status {
		case .running:
			return headline
		case .waiting:
			return "\(headline). Waiting for page to load."
		case .paused:
			return "Paused at step \(stepIndex) of \(stepTotal). Choose Continue to resume."
		case .failed(let prompt):
			return "\(headline). \(prompt)"
		case .finished:
			return headline
		}
	}

	/// Counts of completed and skipped steps.
	var doneCount: Int { steps.count(where: { $0.status == .done }) }
	var skippedCount: Int { steps.count(where: { $0.status == .skipped }) }

	/// Completion fraction (`0...1`) for accessibility and compact progress displays.
	var progressFraction: Double {
		guard stepTotal > 0 else { return 0 }
		if case .finished(let done, let skipped, let stopped) = status, !stopped {
			return min(1, Double(done + skipped) / Double(stepTotal))
		}
		return min(1, Double(doneCount + skippedCount) / Double(stepTotal))
	}

	// MARK: - Action availability

	var canGoBack: Bool {
		guard stepIndex > 1 else { return false }
		switch status {
		case .running, .failed: return true
		case .waiting, .paused, .finished: return false
		}
	}

	var canGoNext: Bool {
		status == .running
	}

	var canSkip: Bool {
		status == .running || status.isFailed
	}

	var canContinue: Bool {
		status == .paused
	}

	var canRetry: Bool {
		status.isFailed
	}

	var canStop: Bool {
		!status.isFinished
	}

	// MARK: - Pure state transitions (6b.1–6b.6)

	/// Starts a new walkthrough card at step 1 of `instructions.count` (6b.1).
	static func start(title: String, instructions: [String]) -> WalkthroughCardState? {
		guard !instructions.isEmpty else { return nil }
		let clipped = Array(instructions.prefix(Walkthrough.stepLimit))
		var steps = clipped.map { Step(caption: $0, status: .pending) }
		steps[0].status = .current
		return WalkthroughCardState(
			title: title, stepIndex: 1, stepTotal: steps.count, instruction: steps[0].caption,
			detail: nil, steps: steps, status: .running)
	}

	/// Advances the current step as done, finishing after the last step (6b.2 & 6b.6).
	func advancingNext() -> WalkthroughCardState {
		guard status == .running || status == .waiting else { return self }
		return advance(marking: .done)
	}

	/// Marks the current step skipped and moves on, finishing after the last step.
	func skipping() -> WalkthroughCardState {
		guard status == .running || status.isFailed else { return self }
		return advance(marking: .skipped)
	}

	/// Steps back to the previous step, returning the abandoned step to pending (6b.3).
	func goingBack() -> WalkthroughCardState {
		guard canGoBack else { return self }
		var copy = self
		let currentIdx = copy.stepIndex - 1
		if copy.steps[currentIdx].status == .current || copy.steps[currentIdx].status == .waiting {
			copy.steps[currentIdx].status = .pending
		}
		copy.stepIndex -= 1
		let prevIdx = copy.stepIndex - 1
		copy.instruction = copy.steps[prevIdx].caption
		if copy.steps[prevIdx].status == .failed {
			copy.status = .failed(prompt: Walkthrough.failurePrompt)
			copy.detail = Walkthrough.failurePrompt
		} else {
			copy.steps[prevIdx].status = .current
			copy.status = .running
			copy.detail = nil
		}
		return copy
	}

	/// Enters the waiting state (e.g. waiting for a slow page or evidence check).
	func waiting() -> WalkthroughCardState {
		guard status == .running else { return self }
		var copy = self
		copy.status = .waiting
		copy.steps[copy.stepIndex - 1].status = .waiting
		copy.detail = nil
		return copy
	}

	/// Pauses the walkthrough at the current step (6b.4).
	func pausing() -> WalkthroughCardState {
		guard status == .running || status == .waiting else { return self }
		var copy = self
		copy.status = .paused
		if copy.steps[copy.stepIndex - 1].status == .waiting {
			copy.steps[copy.stepIndex - 1].status = .current
		}
		copy.detail = nil
		return copy
	}

	/// Resumes a paused walkthrough at the same step (6b.5).
	func resuming() -> WalkthroughCardState {
		guard status == .paused else { return self }
		var copy = self
		if copy.steps[copy.stepIndex - 1].status == .failed {
			copy.status = .failed(prompt: Walkthrough.failurePrompt)
			copy.detail = Walkthrough.failurePrompt
		} else {
			copy.steps[copy.stepIndex - 1].status = .current
			copy.status = .running
			copy.detail = nil
		}
		return copy
	}

	/// Marks the current step failed with `prompt` (never silently retried).
	func failing(prompt: String = Walkthrough.failurePrompt) -> WalkthroughCardState {
		guard status == .running || status == .waiting else { return self }
		var copy = self
		copy.steps[copy.stepIndex - 1].status = .failed
		copy.status = .failed(prompt: prompt)
		copy.detail = prompt
		return copy
	}

	/// Retries a failed step after the person chooses "Try again".
	func retrying() -> WalkthroughCardState {
		guard status.isFailed else { return self }
		var copy = self
		copy.steps[copy.stepIndex - 1].status = .current
		copy.status = .running
		copy.detail = nil
		return copy
	}

	/// Stops the walkthrough early.
	func stopping() -> WalkthroughCardState {
		guard !status.isFinished else { return self }
		var copy = self
		let idx = copy.stepIndex - 1
		if copy.steps[idx].status == .current || copy.steps[idx].status == .waiting {
			copy.steps[idx].status = .pending
		}
		copy.status = .finished(done: copy.doneCount, skipped: copy.skippedCount, stopped: true)
		copy.detail = nil
		return copy
	}

	private func advance(marking outcome: StepStatus) -> WalkthroughCardState {
		var copy = self
		copy.steps[copy.stepIndex - 1].status = outcome
		if copy.stepIndex >= copy.stepTotal {
			copy.status = .finished(done: copy.doneCount, skipped: copy.skippedCount, stopped: false)
			copy.detail = nil
			return copy
		}
		copy.stepIndex += 1
		let nextIdx = copy.stepIndex - 1
		copy.instruction = copy.steps[nextIdx].caption
		if copy.steps[nextIdx].status == .failed {
			copy.status = .failed(prompt: Walkthrough.failurePrompt)
			copy.detail = Walkthrough.failurePrompt
		} else {
			copy.steps[nextIdx].status = .current
			copy.status = .running
			copy.detail = nil
		}
		return copy
	}

	private static func synthesisedSteps(
		total: Int, currentIndex: Int, currentCaption: String, status: Status
	) -> [Step] {
		(1...total).map { i in
			let caption = i == currentIndex ? currentCaption : "Step \(i)"
			switch status {
			case .finished(_, _, let stopped):
				if !stopped { return Step(caption: caption, status: .done) }
				return Step(caption: caption, status: i < currentIndex ? .done : .pending)
			case .failed:
				if i < currentIndex { return Step(caption: caption, status: .done) }
				if i == currentIndex { return Step(caption: caption, status: .failed) }
				return Step(caption: caption, status: .pending)
			case .waiting:
				if i < currentIndex { return Step(caption: caption, status: .done) }
				if i == currentIndex { return Step(caption: caption, status: .waiting) }
				return Step(caption: caption, status: .pending)
			case .running, .paused:
				if i < currentIndex { return Step(caption: caption, status: .done) }
				if i == currentIndex { return Step(caption: caption, status: .current) }
				return Step(caption: caption, status: .pending)
			}
		}
	}
}

/// Actions wired by the integrator (`IslandState` / `WalkthroughSession`) into `WalkthroughCardView`.
struct WalkthroughCardActions {
	var back: () -> Void = {}
	var next: () -> Void = {}
	var skip: () -> Void = {}
	var stop: () -> Void = {}
	var resume: () -> Void = {}
	var retry: () -> Void = {}
}

/// Posts VoiceOver announcements for walkthrough step changes, deduplicating consecutive identical announcements.
@MainActor enum WalkthroughCardAnnouncement {
	private static var lastPosted: String?

	static func post(for state: WalkthroughCardState) {
		let message = state.voiceOverAnnouncement.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !message.isEmpty, message != lastPosted else { return }
		lastPosted = message
		guard let app = NSApp else { return }
		NSAccessibility.post(
			element: app, notification: .announcementRequested,
			userInfo: [
				.announcement: message,
				.priority: NSAccessibilityPriorityLevel.high.rawValue,
			])
	}

	static func reset() {
		lastPosted = nil
	}
}

// MARK: - SwiftUI Card View

/// Thin per-step pixel progress bar: each step is a crisp square-edged pixel segment coloured by its status.
struct WalkthroughProgressBar: View {
	let steps: [WalkthroughCardState.Step]
	var theme: WalkthroughCardTheme = .dark
	var height: CGFloat = 5
	var spacing: CGFloat = 3

	var body: some View {
		HStack(spacing: spacing) {
			ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
				Rectangle()
					.fill(color(for: step.status))
					.frame(height: height)
			}
		}
		.accessibilityElement()
		.accessibilityLabel("Walkthrough progress")
		.accessibilityValue(
			"\(steps.count(where: { $0.status == .done })) of \(steps.count) done"
		)
	}

	private func color(for status: WalkthroughCardState.StepStatus) -> Color {
		switch status {
		case .done:
			return theme == .dark ? ZenColor.mint : Color(hex: 0x1FA872)
		case .current:
			return theme == .dark ? ZenColor.sky : Color(hex: 0x0B84C6)
		case .waiting:
			return theme == .dark ? ZenColor.lilac : Color(hex: 0x6F5CE0)
		case .skipped:
			return theme == .dark ? ZenColor.amber.opacity(0.85) : Color(hex: 0xC96747)
		case .failed:
			return ZenColor.warn
		case .pending:
			return theme == .dark ? ZenColor.recessLine : Color(hex: 0xD6D6D1)
		}
	}
}

/// The island walkthrough card (§6b): shows "Step 3 of 6: Click Security" with a thin pixel progress bar,
/// Back / Next / Stop on hover (or touch on the camera island), "Paused at step 3 of 6 · Continue" when paused,
/// and "All 6 steps done" when finished.
struct WalkthroughCardView: View {
	let state: WalkthroughCardState
	var actions = WalkthroughCardActions()
	var theme: WalkthroughCardTheme = .dark
	/// Forces hover/touch controls visible (used on camera-island touch reveal and PNG review boards).
	var showsControlsOnRest = false
	/// Frozen mascot timestamp for deterministic PNG previews (nil = live).
	var frozenAt: Double? = nil
	/// Posts VoiceOver announcements automatically when the step changes.
	var announcesVoiceOver = true

	@State private var isHovering = false

	private var showsActionRow: Bool {
		if state.status.isFinished { return false }
		if state.canContinue || state.canRetry { return true }
		return isHovering || showsControlsOnRest
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 10) {
			headerRow
			WalkthroughProgressBar(steps: state.steps, theme: theme, height: 5, spacing: 3)
			if let detail = state.detail, !detail.isEmpty {
				Text(detail)
					.font(ZenFont.ui(12, weight: .medium))
					.foregroundStyle(state.status.isFailed ? ZenColor.warn : secondaryText)
					.fixedSize(horizontal: false, vertical: true)
			}
			if showsActionRow {
				actionRow
					.transition(.opacity.combined(with: .move(edge: .top)))
			}
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 13)
		.background(
			RoundedRectangle(cornerRadius: 16, style: .continuous)
				.fill(cardBackground)
				.overlay(
					RoundedRectangle(cornerRadius: 16, style: .continuous)
						.strokeBorder(cardBorder, lineWidth: 1)
				)
		)
		.shadow(color: Color.black.opacity(theme == .dark ? 0.36 : 0.12), radius: 12, x: 0, y: 4)
		.contentShape(Rectangle())
		.onHover { hovering in
			if NotchMotion.isReduced {
				isHovering = hovering
			} else {
				withAnimation(.easeOut(duration: 0.16)) { isHovering = hovering }
			}
		}
		.onChange(of: state.voiceOverAnnouncement, initial: true) { _, _ in
			if announcesVoiceOver {
				WalkthroughCardAnnouncement.post(for: state)
			}
		}
		.accessibilityElement(children: .contain)
		.accessibilityLabel(state.voiceOverAnnouncement)
		.environment(\.colorScheme, theme == .dark ? .dark : .light)
	}

	private var headerRow: some View {
		HStack(alignment: .center, spacing: 10) {
			leadingBadge
			VStack(alignment: .leading, spacing: 1) {
				if !state.title.isEmpty {
					PixelText(
						state.title, size: 15, color: secondaryText, tracking: 0.08, isUppercased: true
					)
					.lineLimit(1)
					.truncationMode(.tail)
				}
				PixelText(
					state.headline, size: 21, color: primaryText, tracking: 0.01, isUppercased: false
				)
				.lineLimit(2)
				.fixedSize(horizontal: false, vertical: true)
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			trailingStatus
		}
	}

	private var leadingBadge: some View {
		Group {
			if state.status.isFinished {
				ZStack {
					RoundedRectangle(cornerRadius: 8, style: .continuous)
						.fill(finishedTint.opacity(0.16))
					Image(systemName: isStoppedEarly ? "stop.fill" : "checkmark")
						.font(.system(size: 12, weight: .bold))
						.foregroundStyle(finishedTint)
				}
				.frame(width: 28, height: 28)
			} else {
				ZenMascotView(
					mood: mascotMood,
					isAnimating: frozenAt == nil && state.status != .paused,
					isPerched: state.status == .waiting,
					seed: 62,
					frozenAt: frozenAt,
					frozenMoodElapsed: 1.5
				)
				.frame(width: 30, height: 30)
			}
		}
	}

	private var trailingStatus: some View {
		HStack(spacing: 6) {
			if state.status == .waiting {
				if frozenAt != nil {
					staticWaitingDots
				} else {
					WorkingDots()
				}
			}
			PixelText(state.statusBadge, size: 17, color: badgeColor, tracking: 0.04, isUppercased: true)
				.fixedSize()
		}
	}

	private var staticWaitingDots: some View {
		HStack(spacing: 3) {
			Rectangle().fill(ZenColor.sky).frame(width: 4, height: 4).opacity(0.95)
			Rectangle().fill(ZenColor.lilac).frame(width: 4, height: 4).opacity(0.75)
			Rectangle().fill(ZenColor.blush).frame(width: 4, height: 4).opacity(0.45)
		}
	}

	private var actionRow: some View {
		HStack(spacing: 8) {
			if state.canContinue {
				cardButton("Continue", tone: .accent, action: actions.resume)
			} else if state.canRetry {
				cardButton("Try again", tone: .accent, action: actions.retry)
				cardButton("Skip", tone: .neutral, action: actions.skip)
			} else {
				cardButton("Back", tone: .neutral, disabled: !state.canGoBack, action: actions.back)
				cardButton("Next", tone: .accent, disabled: !state.canGoNext, action: actions.next)
			}
			Spacer(minLength: 4)
			if state.canStop {
				cardButton("Stop", tone: .danger, action: actions.stop)
			}
		}
		.padding(.top, 2)
	}

	private enum ChipTone { case accent, neutral, danger }

	private func cardButton(
		_ label: String, tone: ChipTone, disabled: Bool = false, action: @escaping () -> Void
	) -> some View {
		Button(action: action) {
			PixelText(label, size: 17, color: chipForeground(tone: tone, disabled: disabled), tracking: 0.05)
				.padding(.horizontal, 11)
				.frame(height: 26)
				.background(
					RoundedRectangle(cornerRadius: 7, style: .continuous)
						.fill(chipBackground(tone: tone, disabled: disabled))
				)
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.disabled(disabled)
		.opacity(disabled ? 0.45 : 1)
	}

	private var mascotMood: ZenMood {
		switch state.status {
		case .running: return .looking
		case .waiting: return .think
		case .paused: return .sleep
		case .failed: return .think
		case .finished: return .happy
		}
	}

	private var isStoppedEarly: Bool {
		if case .finished(_, _, let stopped) = state.status { return stopped }
		return false
	}

	private var finishedTint: Color {
		if isStoppedEarly { return secondaryText }
		return theme == .dark ? ZenColor.mint : Color(hex: 0x1FA872)
	}

	private var cardBackground: Color {
		theme == .dark ? ZenColor.island : Color(hex: 0xF7F7F4)
	}

	private var cardBorder: Color {
		switch state.status {
		case .failed:
			return ZenColor.warn.opacity(0.65)
		case .finished(_, _, false):
			return finishedTint.opacity(0.55)
		default:
			return theme == .dark ? ZenColor.border : Color(hex: 0xD8D8D2)
		}
	}

	private var primaryText: Color {
		theme == .dark ? ZenColor.dial : ZenColor.ink
	}

	private var secondaryText: Color {
		theme == .dark ? ZenColor.dialDim : Color(hex: 0x5E5D59)
	}

	private var badgeColor: Color {
		switch state.status {
		case .running: return theme == .dark ? ZenColor.sky : Color(hex: 0x0B84C6)
		case .waiting: return theme == .dark ? ZenColor.lilac : Color(hex: 0x6F5CE0)
		case .paused: return theme == .dark ? ZenColor.amber : Color(hex: 0xB8593B)
		case .failed: return ZenColor.warn
		case .finished(_, _, let stopped): return stopped ? secondaryText : finishedTint
		}
	}

	private func chipForeground(tone: ChipTone, disabled: Bool) -> Color {
		if disabled { return secondaryText }
		switch tone {
		case .accent: return theme == .dark ? ZenColor.ink : Color.white
		case .neutral: return primaryText
		case .danger: return ZenColor.warn
		}
	}

	private func chipBackground(tone: ChipTone, disabled: Bool) -> Color {
		if disabled { return theme == .dark ? ZenColor.recess : Color(hex: 0xE7E7E2) }
		switch tone {
		case .accent: return theme == .dark ? ZenColor.dial : ZenColor.ink
		case .neutral: return theme == .dark ? ZenColor.chip : Color(hex: 0xE4E4DF)
		case .danger: return theme == .dark ? ZenColor.buttonDark : Color(hex: 0xFBE9E6)
		}
	}
}

// MARK: - Off-screen PNG Preview Renderer

/// Renders `WalkthroughCardView` states to PNGs in dark and light themes for visual review boards (§6b).
enum WalkthroughCardPreview {
	@MainActor static func render(
		state: WalkthroughCardState,
		theme: WalkthroughCardTheme,
		showsControls: Bool = false,
		cardWidth: CGFloat = 420,
		scale: CGFloat = 2
	) -> CGImage? {
		Pixel.registerFonts()
		let backdrop: Color = theme == .dark ? Color(hex: 0x161922) : Color(hex: 0xE5E9F0)
		let view = ZStack {
			backdrop
			WalkthroughCardView(
				state: state,
				theme: theme,
				showsControlsOnRest: showsControls,
				frozenAt: 1.35,
				announcesVoiceOver: false
			)
			.frame(width: cardWidth)
			.padding(24)
		}
		.fixedSize()
		let renderer = ImageRenderer(content: view)
		renderer.scale = scale
		return renderer.cgImage
	}

	/// Writes all key walkthrough card states (running, hover controls, waiting, skipped, paused, failed, finished all
	/// done, finished with skipped) in both dark and light themes to `directory`.
	@MainActor @discardableResult
	static func renderGallery(to directory: URL) -> [URL] {
		var written: [URL] = []
		let goal = "Turn on FileVault"
		let sixSteps = [
			"Open System Settings",
			"Scroll to Privacy & Security",
			"Click Security",
			"Click Turn On beside FileVault",
			"Choose iCloud recovery",
			"Confirm with your password",
		]

		let running = WalkthroughCardState(
			title: goal, stepIndex: 3, stepTotal: 6, instruction: sixSteps[2],
			steps: [
				.init(caption: sixSteps[0], status: .done),
				.init(caption: sixSteps[1], status: .done),
				.init(caption: sixSteps[2], status: .current),
				.init(caption: sixSteps[3], status: .pending),
				.init(caption: sixSteps[4], status: .pending),
				.init(caption: sixSteps[5], status: .pending),
			],
			status: .running)

		let withSkipped = WalkthroughCardState(
			title: goal, stepIndex: 4, stepTotal: 6, instruction: sixSteps[3],
			steps: [
				.init(caption: sixSteps[0], status: .done),
				.init(caption: sixSteps[1], status: .skipped),
				.init(caption: sixSteps[2], status: .done),
				.init(caption: sixSteps[3], status: .current),
				.init(caption: sixSteps[4], status: .pending),
				.init(caption: sixSteps[5], status: .pending),
			],
			status: .running)

		let waiting = running.waiting()
		let paused = running.pausing()
		let failed = running.failing()
		let finishedAll = WalkthroughCardState(
			title: goal, stepIndex: 6, stepTotal: 6, instruction: sixSteps[5],
			steps: sixSteps.map { .init(caption: $0, status: .done) },
			status: .finished(done: 6, skipped: 0, stopped: false))
		let finishedSkipped = WalkthroughCardState(
			title: goal, stepIndex: 6, stepTotal: 6, instruction: sixSteps[5],
			steps: [
				.init(caption: sixSteps[0], status: .done),
				.init(caption: sixSteps[1], status: .skipped),
				.init(caption: sixSteps[2], status: .done),
				.init(caption: sixSteps[3], status: .done),
				.init(caption: sixSteps[4], status: .done),
				.init(caption: sixSteps[5], status: .done),
			],
			status: .finished(done: 5, skipped: 1, stopped: false))

		let cases: [(name: String, state: WalkthroughCardState, controls: Bool)] = [
			("01-running", running, false),
			("02-running-hover", running, true),
			("03-waiting", waiting, false),
			("04-with-skipped", withSkipped, true),
			("05-paused", paused, false),
			("06-failed", failed, false),
			("07-finished-all-done", finishedAll, false),
			("08-finished-skipped", finishedSkipped, false),
		]

		for theme in WalkthroughCardTheme.allCases {
			for item in cases {
				if let image = render(state: item.state, theme: theme, showsControls: item.controls) {
					let url = directory.appendingPathComponent("\(item.name)-\(theme.rawValue).png")
					if RingPreview.writePNG(image, to: url) {
						written.append(url)
					}
				}
			}
		}
		return written
	}
}
