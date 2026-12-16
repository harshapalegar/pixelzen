import AppKit
import SwiftUI

// MARK: - Model

/// What the voice bar is showing.
enum HUDPhase: String, Equatable {
	case listening  // fn held (or the talk shortcut); waiting for / hearing speech
	case followUp  // listening right after a reply, no key needed
	case dictating  // the dictation key is held (or locked); the text is pasted when it ends
	case transcribing  // batch speech-to-text upload
	case thinking  // the agent is working
	case looking  // the agent is taking a screenshot
	case speaking  // reading the reply aloud
	case replied  // reply on screen, done speaking (or silent mode)
	case notice  // short info toast ("Stopped", "Silent mode on"…)
	case error
	case dropZone  // files are being dragged while the bar was hidden: it shows itself as a drop target
	case confirm  // Zen wants your OK before something risky (Skip / Allow)
	case moment  // a card with a label, a sentence and one or two choices (task done, engine limit, update…)

	/// Shown inside the open conversation card instead of as a second window beside it. Thinking, looking,
	/// speaking and replies are left out: the conversation already shows the steps and the reply.
	var showsInConversation: Bool {
		switch self {
		case .listening, .followUp, .dictating, .transcribing, .notice, .error, .dropZone, .confirm, .moment:
			return true
		case .thinking, .looking, .speaking, .replied: return false
		}
	}

	/// Replies, notices and errors hide on their own timer.
	var isSelfDismissing: Bool {
		switch self {
		case .replied, .notice, .error: return true
		case .listening, .followUp, .dictating, .transcribing, .thinking, .looking, .speaking, .dropZone, .confirm,
			.moment:
			return false
		}
	}
}

/// The one fix an error or notice offers ("Open Settings", "Turn on"…).
struct HUDAction {
	let title: String
	let perform: () -> Void
}

/// Board 07 / 09 moments: "TASK DONE", "CLAUDE LIMIT REACHED", "GETTING MY BETTER EARS · 62%"…
struct HUDMoment {
	var label: String
	var labelColor = ZenColor.dial
	/// A dot before the label (the engine's colour), if any.
	var dot: Color? = nil
	/// Right side of the header ("4:51", "RESETS 14:00", "1 QUEUED").
	var trailing = ""
	var text = ""
	var detail = ""
	/// 0…1 shows a pixel progress bar (model downloads).
	var progress: Double? = nil
	var primary: HUDAction? = nil
	var secondary: HUDAction? = nil
	/// Names a moment that updates itself (download progress), so its updates never land on another card.
	var key: String? = nil
}

final class HUDModel: ObservableObject {
	@Published var isPetBubble = false
	/// The conversation card is open, so the bar draws inside it (`HUDInlineView`) and its own window stays hidden.
	@Published var isInline = false
	/// Beside Zen or inside the conversation: no notch band, no mascot of its own.
	var isBubble: Bool { isPetBubble || isInline }
	@Published var phase: HUDPhase = .listening
	/// Short status label ("Listening", "Thinking"…).
	@Published var status = ""
	/// Main text: transcript, prompt, reply, action or detail.
	@Published var text = ""
	/// Secondary context: what you asked (above a reply) or the previous reply (follow-up).
	@Published var context = ""
	/// While listening: the mic sent no sound and Zen moved to another (said until you start talking).
	@Published var micNote = ""
	/// Current agent step, with an SF Symbol.
	@Published var activity = ""
	@Published var activityIcon = "sparkle"
	@Published var steps = 0
	@Published var startedAt = Date()
	/// Countdown (follow-up window, toast auto-dismiss).
	@Published var deadline: Date?
	@Published var deadlineTotal: TimeInterval = 1
	@Published var noticeIcon = "checkmark"
	@Published var isVisible = false {
		didSet { if isVisible != oldValue { onVisibilityChange?(isVisible) } }
	}
	/// Off while a card opens: what it says now is drawn as it is, not cross-faded from what the card said the last time
	/// it was up (or, the first time, from the listening bar it starts as), which showed through it as it grew out of
	/// the notch. Back on once it's open, so changes on an open card still animate.
	@Published var animatesChanges = true
	/// Fired when the bar appears or goes away (the controller captures Esc while it's up).
	var onVisibilityChange: ((Bool) -> Void)?
	@Published var isHovering = false
	@Published var isSilent = false
	/// Zen is actively looking at or acting on the screen (drives the live working glow on the notch).
	@Published var isActingOnScreen = false
	/// Incrementing pops the HUD mascot at once on talk-key release and wake-word trigger (S1).
	@Published var mascotPop = 0
	/// Settings → General → Island size: compact shows the slim pill while you talk, comfy the full card.
	@Published var prefersCompact = false
	/// Dictation keeps listening after the key is let go (double-tapped).
	@Published var isDictationLocked = false
	/// Dictation just ended and is running final transcription inside the compact pill (no jump to full card).
	@Published var isDictationFinishing = false
	/// The talk key is being held (push-to-talk): letting go sends.
	@Published var isHoldingTalkKey = false
	/// The dictation key, for hints ("⇧ ⌥", "right ⌥", "fn"…).
	@Published var dictationKey = DictationKey.option.glyph
	@Published var dictationKeyLabel = DictationKey.option.label
	/// The talk key, for hints ("⌥", "left ⌥", "fn"…).
	@Published var talkKeyLabel = DictationKey.option.label
	/// The engine's dot beside Zen: amber for Claude, mint for ChatGPT.
	@Published var engineColor = ZenColor.amber
	/// Steps finished so far in this request, newest last ("Found 14 files", "Created folder"…).
	@Published var history: [String] = []
	/// The fix an error offers, shown as a button in the pill.
	@Published var action: HUDAction?
	/// "I didn't catch that": Zen looks confused rather than broken.
	@Published var isConfused = false
	/// What a `.moment` card shows.
	@Published var moment: HUDMoment?
	/// A second fix on the one-line pill ("Later" beside "Restart").
	@Published var secondaryAction: HUDAction?
	/// Under a reply with buttons (a muted Mac): why it wasn't said ("Your Mac is muted").
	@Published var replyNote = ""
	/// Files dropped on the bar, sent with the next request.
	@Published var attachments: [URL] = []
	/// Files are being dragged somewhere on screen (the bar can take them).
	@Published var isDragActive = false
	/// The drag is over the bar.
	@Published var isDropTargeted = false

	/// Pulled every animation frame (not published, to avoid SwiftUI churn).
	var inputLevel: () -> Float = { 0 }
	var outputLevel: () -> Float = { 0 }
	var onClose: () -> Void = {}
	/// Checkmark button on the locked hands-free dictation card: finish & paste now.
	var onFinishDictation: () -> Void = {}
	/// The camera housing on the island's display (0 without one): content starts below it.
	@Published var notchInset: CGFloat = 0
	@Published var notchKeepOut: CGFloat = 0
	/// From a camera island, how the bar hangs from it (nil from a notch or the menu bar).
	@Published var island: IslandChrome?
	/// Beside the desktop Zen, the bubble can be dragged (by its header, or anywhere on a one-line pill).
	var onMoveChanged: () -> Void = {}
	var onMoveEnded: () -> Void = {}
	/// Clicking Zen in the island pulls down the expanded view (the conversation, tasks and a composer).
	var onOpenIsland: () -> Void = {}
	/// Skip (false) or Allow (true) on a confirm card.
	var onConfirm: (Bool) -> Void = { _ in }
	/// Return answers the confirm card (see `ReturnKey`): the Allow button says so.
	@Published var returnAllows = false
	/// Files dropped on the bar.
	var onDrop: ([URL]) -> Void = { _ in }
}

// MARK: - Look (Paper board 02 · Notch states)

private var isReducingMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

/// The island's measurements, straight from the Paper file.
private enum Island {
	static let width: CGFloat = 460
	static let padding: CGFloat = 18
	static let headerHeight: CGFloat = 52
	static let mascot: CGFloat = 44
	static let radius: CGFloat = 22
	/// One-line moments (errors, notices, dictation): a slimmer pill.
	static let compactHeight: CGFloat = 44
	static let compactMascot: CGFloat = 30
	static let compactRadius: CGFloat = 16
	/// The concave flare where the island meets the top of the screen.
	static let shoulder: CGFloat = 12
	static let compactPadding: CGFloat = 14
	/// Text sizes (VT323 px).
	static let main: CGFloat = 23
	static let secondary: CGFloat = 19
	static let listeningLabel = Color(hex: 0x8FD8FF)
}

extension HUDPhase {
	/// One-line pill instead of the full card.
	fileprivate func isCompact(model: HUDModel) -> Bool {
		switch self {
		case .notice, .error: return true
		case .dictating: return !model.isDictationLocked
		// Compact island: the slim pill while you talk, and while dictation finishes transcribing.
		case .listening: return model.prefersCompact
		case .transcribing: return model.prefersCompact || model.isDictationFinishing
		case .followUp, .thinking, .looking, .speaking, .replied, .confirm, .moment, .dropZone:
			return false
		}
	}
}

// MARK: - Root view

struct HUDView: View {
	/// How the notch glow behaves for the current HUD phase (LIVE-SCREEN-PLAN N2).
	struct NotchGlowState: Equatable {
		let isGlowing: Bool
		let intensity: Double
		let usesVoiceLevel: Bool
	}

	static func glow(for model: HUDModel) -> NotchGlowState {
		switch model.phase {
		case .listening, .followUp, .dictating:
			return NotchGlowState(isGlowing: true, intensity: 1.0, usesVoiceLevel: true)
		case .looking:
			return NotchGlowState(isGlowing: true, intensity: 0.45, usesVoiceLevel: false)
		case .thinking where model.steps > 0 || model.isActingOnScreen:
			return NotchGlowState(isGlowing: true, intensity: 0.35, usesVoiceLevel: false)
		case .transcribing, .thinking, .speaking, .replied, .notice, .error, .dropZone, .confirm, .moment:
			return NotchGlowState(isGlowing: false, intensity: 0, usesVoiceLevel: false)
		}
	}

	@ObservedObject var model: HUDModel
	/// Space between the bar and the bottom of the canvas. The live panel passes `HUD.shadowRoom`; previews 16.
	var bottomInset: CGFloat = 16

	var body: some View {
		let glow = Self.glow(for: model)
		// A transparent canvas pinned to the top of the screen; the island hangs from the notch and grows out of it
		// (a top-anchored scale from roughly notch size) with a spring.
		VStack(spacing: 0) {
			if model.isPetBubble {
				// Beside the desktop Zen: a bubble that pops out of Zen's side.
				Bar(model: model)
					.modifier(NotchShadow(isShown: model.isVisible, depth: 0.7))
					.scaleEffect(model.isVisible ? 1 : 0.6, anchor: .topLeading)
					.opacity(model.isVisible ? 1 : 0)
					.animation(model.isVisible ? NotchMotion.open : NotchMotion.close, value: model.isVisible)
			} else if let island = model.island {
				// From a camera island: it floats just under the top edge and grows out of the camera.
				Bar(model: model)
					.modifier(
						IslandReveal(
							isShown: model.isVisible, island: island,
							radius: model.phase.isCompact(model: model) ? Island.compactRadius : Island.radius)
					)
					.modifier(
						NotchShadow(
							isShown: model.isVisible,
							isGlowing: glow.isGlowing,
							glowIntensity: glow.intensity,
							level: glow.usesVoiceLevel ? model.inputLevel : nil)
					)
					.animation(model.isVisible ? NotchMotion.open : NotchMotion.close, value: model.isVisible)
					.padding(.top, island.surfaceTop)
			} else {
				// From the notch: the island pours out of the camera housing, outline first.
				let notchWidth = model.notchKeepOut > 0 ? model.notchKeepOut - 16 : NotchGeometry.virtualWidth * 0.6
				Bar(model: model)
					.modifier(
						NotchReveal(
							isShown: model.isVisible,
							collapsed: CGSize(
								width: notchWidth + 2 * Island.shoulder, height: max(model.notchInset, 24)),
							shoulder: Island.shoulder, bottomRadius: Island.radius,
							isOverHardware: model.notchKeepOut > 0)
					)
					.modifier(
						NotchShadow(
							isShown: model.isVisible,
							isGlowing: glow.isGlowing,
							glowIntensity: glow.intensity,
							level: glow.usesVoiceLevel ? model.inputLevel : nil)
					)
					.animation(model.isVisible ? NotchMotion.open : NotchMotion.close, value: model.isVisible)
			}
			Spacer(minLength: 0)
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
		.padding(.bottom, bottomInset)
		.environment(\.colorScheme, .dark)
	}
}

/// The bar drawn inside the open conversation card (above its composer), for what Zen has to say while you're in
/// it: listening, a mic warning, a question. One window instead of a second card floating beside the first.
struct HUDInlineView: View {
	@ObservedObject var model: HUDModel

	var body: some View {
		VStack(spacing: 0) {
			if model.isInline, model.isVisible, model.phase.showsInConversation {
				Bar(model: model)
					.padding(.bottom, 12)
					.transition(
						isReducingMotion
							? .opacity
							: .opacity.combined(with: .move(edge: .bottom)).combined(with: .scale(scale: 0.97)))
			}
		}
		.animation(
			isReducingMotion ? .easeOut(duration: 0.15) : .spring(response: 0.34, dampingFraction: 0.86),
			value: model.isVisible && model.phase.showsInConversation)
	}
}

/// The bar's frame in the panel. Siblings that don't set it (the Spacer under the bar) report the default, so
/// `reduce` keeps the frame that was set: taking the last value made it .zero, and the panel then let every
/// click through to the app below.
struct BarFrameKey: PreferenceKey {
	static var defaultValue: CGRect = .zero
	static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = value.mergingFrame(nextValue()) }
}

extension CGRect {
	/// Combines two measured frames, ignoring an unset (empty) one.
	func mergingFrame(_ other: CGRect) -> CGRect {
		if other.isEmpty { return self }
		if isEmpty { return other }
		return union(other)
	}
}

private struct Bar: View {
	@ObservedObject var model: HUDModel
	static let maxWidth: CGFloat = 520

	var body: some View {
		let isCompact = model.phase.isCompact(model: model)
		if model.isBubble {
			bar(isCompact: isCompact)
		} else if model.island != nil {
			// From a camera island: a card with rounded corners all round, its content under the camera's floor.
			let shape = RoundedRectangle(
				cornerRadius: isCompact ? Island.compactRadius : Island.radius, style: .continuous)
			content(isCompact: isCompact)
				.padding(.top, model.notchInset)
				.frame(minWidth: model.notchKeepOut + 2 * Island.compactMascot)
				.background(shape.fill(ZenColor.island))
				.overlay(alignment: .bottom) { DismissProgress(model: model) }
				.overlay { DropOverlay(model: model, shape: shape) }
				.clipShape(shape)
				.modifier(BarChrome(model: model))
		} else {
			// Hanging from the notch: the island's own outline, flaring into the top of the screen.
			let shape = NotchShape(
				shoulder: Island.shoulder, bottomRadius: isCompact ? Island.compactRadius : Island.radius)
			content(isCompact: isCompact)
				.padding(.top, model.notchInset)
				.frame(minWidth: model.notchKeepOut + 2 * Island.compactMascot)
				.padding(.horizontal, Island.shoulder)
				.background(shape.fill(ZenColor.island))
				.overlay(alignment: .bottom) { DismissProgress(model: model).padding(.horizontal, Island.shoulder) }
				.overlay { DropOverlay(model: model, shape: shape) }
				.clipShape(shape)
				.modifier(BarChrome(model: model))
		}
	}

	@ViewBuilder private func content(isCompact: Bool) -> some View {
		if isCompact { CompactBar(model: model) } else { CardBar(model: model) }
	}

	/// Beside Zen, or inside the conversation card.
	private func bar(isCompact: Bool) -> some View {
		let shape = UnevenRoundedRectangle(
			cornerRadii: .init(
				topLeading: model.isInline ? 14 : model.isPetBubble ? 16 : 0,
				bottomLeading: model.isInline
					? 14 : model.isPetBubble ? 4 : (isCompact ? Island.compactRadius : Island.radius),
				bottomTrailing: model.isInline
					? 14 : model.isPetBubble || isCompact ? Island.compactRadius : Island.radius,
				topTrailing: model.isInline ? 14 : model.isPetBubble ? 16 : 0),
			style: .continuous)
		return content(isCompact: isCompact)
			// Inside the conversation card it's a raised panel of its own, so it doesn't melt into the card.
			.background(shape.fill(model.isInline ? Color(hex: 0x161616) : ZenColor.island))
			.overlay { if model.isInline { shape.strokeBorder(Color.white.opacity(0.08), lineWidth: 1) } }
			.overlay(alignment: .bottom) { DismissProgress(model: model) }
			.overlay { DropOverlay(model: model, shape: shape) }
			.clipShape(shape)
			.modifier(BarChrome(model: model))
	}
}

/// What every form of the bar shares: drops, its measured frame, and its animations.
private struct BarChrome: ViewModifier {
	@ObservedObject var model: HUDModel

	func body(content: Content) -> some View {
		content
			.modifier(DropTarget(model: model))
			.background(
				GeometryReader { g in Color.clear.preference(key: BarFrameKey.self, value: g.frame(in: .global)) }
			)
			.animation(
				isReducingMotion || !model.animatesChanges ? nil : .spring(response: 0.36, dampingFraction: 0.86),
				value: model.phase
			)
			.animation(model.animatesChanges ? .easeOut(duration: 0.16) : nil, value: model.text)
			.animation(model.animatesChanges ? .easeOut(duration: 0.2) : nil, value: model.activity)
			.animation(model.animatesChanges ? .easeOut(duration: 0.2) : nil, value: model.context)
	}
}

// MARK: - The card (listening, working, confirm, reply, hands-free, drop)

private struct CardBar: View {
	@ObservedObject var model: HUDModel

	var body: some View {
		VStack(alignment: .leading, spacing: 0) {
			HStack(spacing: 6) {
				if !model.isBubble { ZenFace(model: model, size: Island.mascot) }
				EngineDot(color: model.moment?.dot ?? model.engineColor, size: 6)
				HeaderLabel(model: model).padding(.leading, 4)
				Spacer(minLength: 12)
				HeaderTrailing(model: model)
			}
			.frame(height: model.isBubble ? 36 : Island.headerHeight)
			.contentShape(Rectangle())
			.modifier(BubbleDrag(model: model))
			CardBody(model: model)
				.id(model.phase)
				.transition(isReducingMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
		}
		.padding(.horizontal, Island.padding)
		.modifier(CardWidth(model: model))
		// A card with one thing to do (Open Settings on the mic warning) does it wherever you click it: clicking
		// its text did nothing, which read as a broken window. Buttons inside still take their own clicks.
		.contentShape(Rectangle())
		.onTapGesture {
			if model.phase == .moment, let moment = model.moment, moment.secondary == nil {
				moment.primary?.perform()
			}
		}
	}
}

/// The card's width: the island's in the notch, a bubble's beside Zen, the whole row inside the conversation.
private struct CardWidth: ViewModifier {
	@ObservedObject var model: HUDModel
	func body(content: Content) -> some View {
		if model.isInline {
			content.frame(maxWidth: .infinity, alignment: .leading)
		} else {
			content.frame(
				width: model.isPetBubble
					? ([.listening, .thinking, .looking].contains(model.phase) ? 250 : 360) : Island.width,
				alignment: .leading)
		}
	}
}

/// Beside the desktop Zen, dragging moves the bubble (it then stays put relative to Zen). In the notch, nothing.
private struct BubbleDrag: ViewModifier {
	@ObservedObject var model: HUDModel
	func body(content: Content) -> some View {
		if model.isPetBubble, !model.isInline {
			content.gesture(
				DragGesture(minimumDistance: 3)
					.onChanged { _ in model.onMoveChanged() }
					.onEnded { _ in model.onMoveEnded() })
		} else {
			content
		}
	}
}

/// Mode marker right after Zen in the header so Listening (Zen AI) and Dictating (typing into an app)
/// are unmistakable at a glance.
private struct HeaderLabel: View {
	@ObservedObject var model: HUDModel
	var body: some View {
		switch model.phase {
		case .listening:
			VoiceModeMarker(kind: .listening)
		case .followUp:
			VoiceModeMarker(kind: .followUp)
		case .dictating:
			VoiceModeMarker(kind: .dictating(app: model.context, isLocked: model.isDictationLocked))
		case .dropZone:
			PixelText("Drop it on me", size: 20, tracking: 0.04)
		case .moment:
			if let moment = model.moment {
				PixelText(moment.label, size: 20, color: moment.labelColor, tracking: 0.04).lineLimit(1)
			}
		case .transcribing, .thinking, .looking, .speaking, .replied, .confirm, .notice, .error:
			EmptyView()
		}
	}
}

/// Crisp pill marker separating Talk-to-Zen (Sky mic) from Dictation-into-App (Terracotta cursor).
private struct VoiceModeMarker: View {
	enum Kind {
		case listening
		case followUp
		case dictating(app: String, isLocked: Bool)
	}

	let kind: Kind
	var isCompact = false

	var body: some View {
		HStack(spacing: 5) {
			Image(systemName: symbol)
				.font(.system(size: isCompact ? 9.5 : 10.5, weight: .bold))
			PixelText(label, size: isCompact ? 15 : 17, color: tint, tracking: 0.05)
				.lineLimit(1)
		}
		.foregroundStyle(tint)
		.padding(.horizontal, isCompact ? 7 : 8)
		.frame(height: isCompact ? 20 : 23)
		.background(Capsule().fill(tint.opacity(0.15)))
		.overlay(Capsule().strokeBorder(tint.opacity(0.32), lineWidth: 1))
		.fixedSize(horizontal: isCompact, vertical: true)
	}

	private var symbol: String {
		switch kind {
		case .listening, .followUp: return "mic.fill"
		case .dictating: return "text.cursor"
		}
	}

	private var label: String {
		switch kind {
		case .listening: return "Listen"
		case .followUp: return "Follow-up"
		case .dictating(let app, let isLocked):
			if isCompact { return "Dictate" }
			if isLocked { return app.isEmpty ? "Dictate · Free" : "Dictate · \(app)" }
			return app.isEmpty ? "Dictate" : "Dictate · \(app)"
		}
	}

	private var tint: Color {
		switch kind {
		case .listening, .followUp: return ZenColor.sky
		case .dictating: return ZenColor.amber
		}
	}
}

/// The right side of the header: what's going on, at a glance.
private struct HeaderTrailing: View {
	@ObservedObject var model: HUDModel

	var body: some View {
		ZStack(alignment: .trailing) {
			glance.opacity(model.isHovering && isHoverable ? 0 : 1)
			if isHoverable { HoverControls(model: model).opacity(model.isHovering ? 1 : 0) }
		}
		.animation(.easeOut(duration: 0.15), value: model.isHovering)
	}

	private var isHoverable: Bool { [.speaking, .replied, .followUp].contains(model.phase) }

	@ViewBuilder private var glance: some View {
		switch model.phase {
		case .listening, .followUp:
			Waveform(level: model.inputLevel, isPaused: !model.isVisible)
		case .dictating:
			HStack(spacing: 6) {
				HStack(spacing: 4) {
					Image(systemName: "lock.fill").font(.system(size: 9, weight: .bold))
					Waveform(
						level: model.inputLevel, isPaused: !model.isVisible, isWhite: true, bars: 6, maxHeight: 14)
				}
				.foregroundStyle(ZenColor.amber)
				.padding(.horizontal, 8).frame(height: 24)
				.background(RoundedRectangle(cornerRadius: 7).fill(ZenColor.amber.opacity(0.15)))
				HUDIconAction(symbol: "checkmark", tint: ZenColor.ink, fill: ZenColor.dial, help: "Finish and paste") {
					model.onFinishDictation()
				}
				.accessibilityLabel("Paste")
				HUDIconAction(symbol: "xmark", tint: ZenColor.dialDim, fill: ZenColor.buttonDark, help: "Cancel (Esc)")
				{
					model.onClose()
				}
				.accessibilityLabel("Cancel")
			}
		case .transcribing, .thinking, .looking:
			HStack(spacing: 10) {
				StepClock(model: model)
				StopButton { model.onClose() }
			}
		case .speaking, .replied:
			if !model.context.isEmpty {
				Text(model.context)
					.font(ZenFont.pixel(Island.secondary)).foregroundStyle(ZenColor.dialDim)
					.lineLimit(1).truncationMode(.tail).frame(maxWidth: 270, alignment: .trailing)
			}
		case .confirm:
			PixelText(model.status, size: Island.secondary, tracking: 0.1)
		case .moment:
			if let trailing = model.moment?.trailing, !trailing.isEmpty {
				PixelText(trailing, size: Island.secondary, color: ZenColor.dialDim, tracking: 0.06)
			}
		case .dropZone, .notice, .error:
			EmptyView()
		}
	}
}

private struct CardBody: View {
	@ObservedObject var model: HUDModel

	var body: some View {
		switch model.phase {
		case .listening:
			VStack(alignment: .leading, spacing: 0) {
				transcript(
					placeholder: !model.micNote.isEmpty
						? model.micNote
						: model.attachments.isEmpty ? "Go ahead, I'm listening" : "Say what to do with it"
				)
				.padding(.top, 6).padding(.bottom, 4)
				attachments
				Footer(
					label: nil,
					hint: model.isHoldingTalkKey ? "Release to send" : "Pause to send · Esc cancels")
			}
		case .followUp:
			VStack(alignment: .leading, spacing: 4) {
				if model.text.isEmpty, !model.context.isEmpty {
					secondary(model.context, lines: 3)
				}
				transcript(placeholder: "Keep talking to follow up").padding(.bottom, 4)
				Footer(
					label: nil, hint: model.text.isEmpty ? "Esc to finish" : "Pause to send",
					deadline: model.text.isEmpty ? model.deadline : nil, total: model.deadlineTotal)
			}
			.padding(.top, 6)
		case .dictating:
			VStack(alignment: .leading, spacing: 0) {
				transcript(placeholder: "Speak freely…").padding(.top, 6).padding(.bottom, 4)
				HStack(spacing: 8) {
					HStack(spacing: 5) {
						KeyCap(label: model.dictationKeyLabel)
						Image(systemName: "arrow.down.doc").font(.system(size: 10, weight: .semibold))
					}
					.foregroundStyle(ZenColor.dialDim)
					.help("Press \(model.dictationKeyLabel) to paste")
					Spacer(minLength: 8)
					HStack(spacing: 4) {
						KeyCap(label: "esc")
						Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
					}
					.foregroundStyle(ZenColor.faint)
					.help("Press Esc to cancel")
				}
				.padding(.top, 6).padding(.bottom, 14)
			}
		case .transcribing, .thinking, .looking:
			VStack(alignment: .leading, spacing: 4) {
				main(model.activity.isEmpty ? model.text : model.activity, lines: 2)
				let past = model.history.dropLast(model.activity.isEmpty ? 0 : 1).suffix(2)
				if !past.isEmpty {
					secondary(past.joined(separator: " · "), lines: 1)
				} else if !model.activity.isEmpty, !model.text.isEmpty {
					secondary("“\(model.text)”", lines: 1)
				} else {
					secondary(model.status, lines: 1)
				}
				attachments
			}
			.padding(.top, 6).padding(.bottom, 16)
		case .speaking, .replied:
			let actions = model.phase == .replied ? model.action : nil
			ReplyBody(text: model.text, maxHeight: ReplyBody.maxHeight)
				.padding(.top, 6).padding(.bottom, actions == nil ? 16 : 8)
			if let actions {
				ReplyActions(note: model.replyNote, action: actions, secondary: model.secondaryAction)
			}
		case .confirm:
			VStack(alignment: .leading, spacing: 4) {
				main(model.text, lines: 6)
				if !model.context.isEmpty {
					// All of it, scrolling if need be: what a command does last can be the worst of it.
					Scrolling(maxHeight: 126) {
						Text(verbatim: model.context)
							.font(ZenFont.pixel(Island.secondary)).foregroundStyle(ZenColor.dialDim)
							.fixedSize(horizontal: false, vertical: true)
							.frame(maxWidth: .infinity, alignment: .leading)
							.textSelection(.enabled)
					}
				}
				let buttons = HUD.confirmButtonTitles(returnAllows: model.returnAllows)
				HStack(spacing: 8) {
					Button(buttons.skip) { model.onConfirm(false) }.buttonStyle(IslandButtonStyle(isPrimary: false))
					Button(buttons.allow) { model.onConfirm(true) }
						.buttonStyle(IslandButtonStyle(isPrimary: true))
				}
				.padding(.top, 10).padding(.bottom, 16)
			}
			.padding(.top, 6)
		case .dropZone:
			DropZoneBox(model: model).padding(.bottom, 16)
		case .moment:
			if let moment = model.moment {
				VStack(alignment: .leading, spacing: 4) {
					if !moment.text.isEmpty { main(moment.text, lines: 4) }
					if let progress = moment.progress {
						SegmentedProgress(fraction: progress, segments: 10, color: ZenColor.sky, height: 6, spacing: 3)
							.padding(.vertical, 6)
					}
					if !moment.detail.isEmpty { secondary(moment.detail, lines: 3) }
					if moment.primary != nil || moment.secondary != nil {
						HStack(spacing: 8) {
							if let primary = moment.primary {
								Button(primary.title) { primary.perform() }.buttonStyle(
									IslandButtonStyle(isPrimary: true))
							}
							if let secondary = moment.secondary {
								Button(secondary.title) { secondary.perform() }
									.buttonStyle(IslandButtonStyle(isPrimary: false))
							}
						}
						.padding(.top, 10)
					}
				}
				.padding(.top, 6).padding(.bottom, 16)
			}
		case .notice, .error:
			EmptyView()
		}
	}

	/// Live transcript: newest words stay in view (older text slides off the top).
	@ViewBuilder private func transcript(placeholder: String) -> some View {
		if model.text.isEmpty {
			Text(PixelText.drawable(placeholder)).font(ZenFont.pixel(Island.main)).foregroundStyle(ZenColor.dialDim)
		} else {
			Text(PixelText.drawable(model.text))
				.font(ZenFont.pixel(Island.main)).foregroundStyle(ZenColor.dial)
				.lineSpacing(1).lineLimit(3).truncationMode(.head)
				.fixedSize(horizontal: false, vertical: true)
		}
	}

	private func main(_ text: String, lines: Int) -> some View {
		Text(PixelText.drawable(text))
			.font(ZenFont.pixel(Island.main)).foregroundStyle(ZenColor.dial)
			.lineSpacing(1).lineLimit(lines).truncationMode(.tail)
			.fixedSize(horizontal: false, vertical: true)
	}

	private func secondary(_ text: String, lines: Int) -> some View {
		Text(PixelText.drawable(text))
			.font(ZenFont.pixel(Island.secondary)).foregroundStyle(ZenColor.dialDim)
			.lineLimit(lines).truncationMode(.tail)
			.fixedSize(horizontal: false, vertical: true)
	}

	@ViewBuilder private var attachments: some View {
		if !model.attachments.isEmpty {
			AttachmentChips(urls: model.attachments).padding(.vertical, 4)
				.transition(.opacity.combined(with: .move(edge: .bottom)))
		}
	}
}

/// LISTENING ……… Release to send
private struct Footer: View {
	let label: String?
	let hint: String
	var deadline: Date? = nil
	var total: TimeInterval = 1
	var isHintLeading = false

	var body: some View {
		HStack(spacing: 8) {
			if let label {
				PixelText(label, size: Island.secondary, color: Island.listeningLabel, tracking: 0.1)
			}
			if let deadline { CountdownRing(deadline: deadline, total: total, color: Island.listeningLabel) }
			if !isHintLeading { Spacer(minLength: 8) }
			Text(hint).font(ZenFont.pixel(Island.secondary)).foregroundStyle(ZenColor.dialDim).lineLimit(1)
			if isHintLeading { Spacer(minLength: 0) }
		}
		.padding(.top, 6).padding(.bottom, 14)
	}
}

/// Under a reply that wasn't heard (a muted Mac): why, then what to do about it (Copy, Turn sound up).
private struct ReplyActions: View {
	let note: String
	let action: HUDAction
	let secondary: HUDAction?

	var body: some View {
		HStack(spacing: 6) {
			if !note.isEmpty {
				PixelText(note, size: Island.secondary, color: ZenColor.dialDim, tracking: 0.06).lineLimit(1)
			}
			Spacer(minLength: 8)
			if let secondary { Button(secondary.title) { secondary.perform() }.buttonStyle(.zen(.chip)) }
			Button(action.title) { action.perform() }.buttonStyle(.zen(.chipPrimary))
		}
		.padding(.bottom, 14)
	}
}

/// STEP 3 · 0:06
private struct StepClock: View {
	@ObservedObject var model: HUDModel
	@State private var isOnScreen = true

	var body: some View {
		Group {
			if model.isVisible, isOnScreen {
				TimelineView(.periodic(from: model.startedAt, by: 1)) { label(at: $0.date) }
			} else {
				label(at: Date())
			}
		}
		.readsOnScreen($isOnScreen)
	}

	private func label(at time: Date) -> some View {
		let s = max(0, Int(time.timeIntervalSince(model.startedAt)))
		let clock = String(format: "%d:%02d", s / 60, s % 60)
		let text: String
		switch model.phase {
		case .transcribing: text = "Hearing · \(clock)"
		case .looking: text = "Looking · \(clock)"
		default: text = model.steps > 0 ? "Step \(model.steps) · \(clock)" : "Thinking · \(clock)"
		}
		return PixelText(text, size: Island.secondary, color: ZenColor.dialDim, tracking: 0.1).monospacedDigit()
	}
}

/// The round stop button: a light square in a dark circle.
private struct StopButton: View {
	let action: () -> Void
	@State private var isPointerOver = false
	var body: some View {
		Button(action: action) {
			RoundedRectangle(cornerRadius: 2).fill(ZenColor.dial).frame(width: 8, height: 8)
				.frame(width: 22, height: 22)
				.background(Circle().fill(isPointerOver ? ZenColor.borderStrong : ZenColor.buttonDark))
				.contentShape(Circle())
		}
		.buttonStyle(.plain)
		.onHover { isPointerOver = $0 }
		.help("Stop (Esc)")
		.accessibilityLabel("Stop")
	}
}

/// Skip / Allow: full-width pills inside the island.
private struct IslandButtonStyle: ButtonStyle {
	var isPrimary: Bool
	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.font(ZenFont.pixel(21)).tracking(21 * 0.04)
			.foregroundStyle(isPrimary ? ZenColor.ink : ZenColor.dial)
			.frame(maxWidth: .infinity).frame(height: 36)
			.background(RoundedRectangle(cornerRadius: 10).fill(isPrimary ? ZenColor.dial : ZenColor.buttonDark))
			.contentShape(Rectangle())
			.opacity(configuration.isPressed ? 0.8 : 1)
	}
}

// MARK: - The pill (errors, notices, dictation)

private struct CompactBar: View {
	@ObservedObject var model: HUDModel

	var body: some View {
		HStack(spacing: 9) {
			if !model.isBubble { ZenFace(model: model, size: Island.compactMascot) }
			if model.phase == .dictating || (model.phase == .transcribing && model.isDictationFinishing) {
				VoiceModeMarker(kind: .dictating(app: model.context, isLocked: false), isCompact: true)
			} else if model.phase == .listening {
				VoiceModeMarker(kind: .listening, isCompact: true)
			}
			VStack(alignment: .leading, spacing: 1) {
				let isLiveWords =
					(model.phase == .dictating || model.phase == .listening || model.phase == .transcribing)
					&& !model.text.isEmpty
				Text(PixelText.drawable(title))
					.font(ZenFont.pixel(Island.secondary))
					.tracking(model.phase == .dictating && !isLiveWords ? 19 * 0.06 : 0)
					.foregroundStyle(isLiveWords ? ZenColor.dial : ZenColor.dialDim)
					.lineLimit(1)
					.truncationMode(isLiveWords ? .head : .tail)
				if !detail.isEmpty {
					// A long request echoed back ("On it" + what you said) keeps to two lines; Threads has it all.
					// While you talk, the newest words are the ones to see.
					Text(PixelText.drawable(detail)).font(ZenFont.pixel(17)).foregroundStyle(ZenColor.dialDim)
						.lineLimit(2).truncationMode(isHearing ? .head : .tail)
						.fixedSize(horizontal: false, vertical: true)
				}
			}
			Spacer(minLength: 12)
			trailing
		}
		.padding(.horizontal, Island.compactPadding)
		.padding(.vertical, detail.isEmpty ? 0 : 10)
		.frame(minHeight: Island.compactHeight)
		.modifier(CompactWidth(hasDetail: !detail.isEmpty, isInline: model.isInline))
		.contentShape(Rectangle())
		.modifier(BubbleDrag(model: model))
	}

	private var title: String {
		switch model.phase {
		case .dictating:
			if !model.text.isEmpty { return model.text }
			return model.context.isEmpty ? "SPEAK NOW..." : model.context.uppercased()
		case .transcribing:
			return model.text.isEmpty ? model.status : model.text
		case .listening:
			return model.text.isEmpty ? (model.status == "Listening" ? "ASK ZEN..." : model.status) : model.text
		default: return model.status
		}
	}

	private var detail: String {
		if model.phase == .dictating || model.phase == .listening || model.phase == .transcribing || model.isConfused {
			return ""
		}
		return model.text
	}

	private var isHearing: Bool { model.phase == .listening || model.phase == .transcribing }

	@ViewBuilder private var trailing: some View {
		if model.isConfused, !model.text.isEmpty {
			PixelText(model.text, size: 17, color: ZenColor.dialDim, tracking: 0.04)
		} else if model.phase == .dictating {
			Waveform(level: model.inputLevel, isPaused: !model.isVisible, isWhite: true, bars: 7, maxHeight: 16)
		} else if model.phase == .transcribing {
			WorkingDots()
		} else if model.phase == .listening {
			Waveform(level: model.inputLevel, isPaused: !model.isVisible, isWhite: false, bars: 7, maxHeight: 16)
		} else if let action = model.action {
			HStack(spacing: 6) {
				Button(action.title) { action.perform() }.buttonStyle(.zen(.chipPrimary))
				if let second = model.secondaryAction {
					Button(second.title) { second.perform() }.buttonStyle(.zen(.chip))
				}
			}
		} else if model.phase == .error {
			CircleClose { model.onClose() }
		}
	}
}

/// A one-liner hugs its text (320…480 pt). With a second line it takes the island's width and grows down,
/// so the text wraps at the width it's drawn at (sizing to the longest line clipped long requests).
private struct CompactWidth: ViewModifier {
	let hasDetail: Bool
	var isInline = false
	func body(content: Content) -> some View {
		if isInline {
			content.frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
		} else if hasDetail {
			content.frame(width: Island.width, alignment: .leading).fixedSize(horizontal: false, vertical: true)
		} else {
			content.frame(minWidth: 320, maxWidth: 480, alignment: .leading).fixedSize(
				horizontal: true, vertical: false)
		}
	}
}

private struct CircleClose: View {
	let action: () -> Void
	var body: some View {
		Button(action: action) {
			Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(ZenColor.dialDim)
				.frame(width: 22, height: 22).background(Circle().fill(ZenColor.buttonDark)).contentShape(Circle())
		}
		.buttonStyle(.plain).help("Dismiss").accessibilityLabel("Dismiss")
	}
}

// MARK: - Zen and the engine dot

struct ZenFace: View {
	@ObservedObject var model: HUDModel
	let size: CGFloat
	/// The waiting card Zen has settled on (see `waitingCard`).
	@State private var restingCard: String?

	/// How long Zen stays lively on a card that waits for you (about as long as saying it takes) before it rests. Each
	/// breath redraws the bar, and a card can wait for hours: about 8 % of the CPU for as long as it's up.
	static let livelyOnCard: TimeInterval = 10

	var body: some View {
		let card = Self.waitingCard(model)
		let extra = Self.extra(for: model)
		ZenMascotView(
			mood: Self.mood(for: model), level: model.phase == .speaking ? model.outputLevel : model.inputLevel,
			isAnimating: model.isVisible && !isReducingMotion && (card == nil || card != restingCard),
			isPerched: Self.usesPerchedMotion(phase: model.phase, extra: extra),
			extra: extra,
			squashTrigger: model.mascotPop
		)
		.frame(width: size, height: size)
		.contentShape(Rectangle())
		.onTapGesture { model.onOpenIsland() }
		.help("Open Zen")
		.task(id: card) {
			restingCard = nil
			guard let card else { return }
			try? await Task.sleep(nanoseconds: UInt64(Self.livelyOnCard * 1_000_000_000))
			if !Task.isCancelled { restingCard = card }
		}
	}

	/// Calm waiting cards (notices like "Zen is using your screen", replies, confirms, plain moments) run perched
	/// Core Animation breathing/blinks instead of 30 fps SwiftUI Canvas redraws.
	static func usesPerchedMotion(phase: HUDPhase, extra: ZenPropExtra) -> Bool {
		guard extra == .none else { return false }
		switch phase {
		case .notice, .replied, .confirm, .moment: return true
		case .listening, .followUp, .dictating, .transcribing, .thinking, .looking, .speaking, .dropZone, .error:
			return false
		}
	}

	/// The card on screen that waits for you (a moment, a question, a reply, a notice), named by what it says, so a
	/// new one (or the same one shown again) wakes Zen for a while; nil while Zen listens, works or talks.
	static func waitingCard(_ model: HUDModel) -> String? {
		guard model.isVisible else { return nil }
		switch model.phase {
		case .moment, .confirm, .replied, .notice, .error:
			return "\(model.phase.rawValue)|\(model.status)|\(model.text)"
		case .listening, .followUp, .dictating, .transcribing, .thinking, .looking, .speaking, .dropZone:
			return nil
		}
	}

	/// Which face Zen wears for each phase of the island.
	static func mood(for model: HUDModel) -> ZenMood {
		switch model.phase {
		case .listening, .followUp, .dictating: return .listen
		case .transcribing: return .think
		case .thinking:
			if model.activityIcon == "eye" { return .looking }
			return model.activity.isEmpty ? .think : .work
		case .looking: return .looking
		case .speaking: return .speak
		case .replied: return .awake
		case .confirm: return .curious
		case .moment:
			if model.moment?.labelColor == ZenColor.mint { return .happy }
			if model.moment?.labelColor == ZenColor.amber { return .curious }
			return .awake
		case .notice: return .happy
		case .error: return model.isConfused ? .confused : .error
		case .dropZone: return .happy
		}
	}

	/// Celebratory pixel confetti on a "Task done" card.
	static func extra(for model: HUDModel) -> ZenPropExtra {
		model.phase == .moment && model.moment?.labelColor == ZenColor.mint ? .confetti : .none
	}
}

// MARK: - Waveform

/// Fourteen thin bars in Zen's gradient that follow the voice (white while dictating).
private struct Waveform: View {
	let level: () -> Float
	let isPaused: Bool
	var isWhite = false
	var bars = 14
	var maxHeight: CGFloat = 24
	@State private var anim = WaveAnimator()
	@State private var isOnScreen = true

	var body: some View {
		TimelineView(.animation(minimumInterval: 1.0 / 60, paused: isPaused || isReducingMotion || !isOnScreen)) {
			ctx in
			Canvas { gc, size in
				let heights = anim.step(
					t: ctx.date.timeIntervalSinceReferenceDate, level: CGFloat(level()), count: bars)
				let w: CGFloat = 3
				let gap: CGFloat = 3
				var x = size.width - CGFloat(bars) * w - CGFloat(bars - 1) * gap
				for (i, h) in heights.enumerated() {
					let bh = max(4, h * maxHeight)
					let r = CGRect(x: x, y: (size.height - bh) / 2, width: w, height: bh)
					let color = isWhite ? ZenColor.dial : Self.color(at: Double(i) / Double(max(1, bars - 1)))
					gc.fill(Path(roundedRect: r, cornerRadius: 1.5), with: .color(color))
					x += w + gap
				}
			}
		}
		.frame(width: CGFloat(bars) * 6 - 3, height: maxHeight)
		.readsOnScreen($isOnScreen)
		.accessibilityHidden(true)
	}

	/// Sky → lilac → blush, sampled along the bars (as in the Paper file).
	static func color(at p: Double) -> Color {
		let stops: [(Double, Double, Double)] = [(0x5C, 0xCC, 0xF9), (0xA8, 0xA6, 0xF3), (0xFF, 0x76, 0xBA)]
		let scaled = p * Double(stops.count - 1)
		let i = min(stops.count - 2, Int(scaled))
		let f = scaled - Double(i)
		let a = stops[i]
		let b = stops[i + 1]
		return Color(
			.sRGB, red: (a.0 + (b.0 - a.0) * f) / 255, green: (a.1 + (b.1 - a.1) * f) / 255,
			blue: (a.2 + (b.2 - a.2) * f) / 255)
	}
}

private final class WaveAnimator {
	/// The resting silhouette from the Paper waveform (heights out of 24).
	private static let shape: [CGFloat] = [6, 12, 20, 14, 24, 10, 18, 8, 22, 12, 6, 16, 10, 4].map { $0 / 24 }
	private var h: [CGFloat] = []

	func step(t: Double, level: CGFloat, count: Int) -> [CGFloat] {
		if h.count != count { h = (0..<count).map { Self.shape[$0 % Self.shape.count] * 0.4 } }
		let l = min(1, level * 1.8)
		for i in 0..<count {
			let base = Self.shape[(i * Self.shape.count / count) % Self.shape.count]
			let wobble = CGFloat((sin(t * (5.3 + Double(i) * 0.7) + Double(i) * 1.7) + 1) / 2)
			let breath = CGFloat((sin(t * 2.2 + Double(i) * 0.5) + 1) / 2)
			let target = 0.14 + base * (0.25 + 0.75 * l) * (0.55 + 0.45 * wobble) + (1 - l) * 0.08 * breath
			h[i] += (target - h[i]) * (target > h[i] ? 0.45 : 0.14)
		}
		return h
	}
}

// MARK: - Replies

/// As tall as its content, up to `maxHeight`: then it scrolls (nothing is cut off).
private struct Scrolling<Content: View>: View {
	let maxHeight: CGFloat
	@ViewBuilder let content: () -> Content
	@State private var contentHeight: CGFloat = 0

	var body: some View {
		let isScrolling = contentHeight > maxHeight + 0.5
		// The hidden copy sizes the bar (hugging short text); the scroll view shows the text.
		CappedHeight(maxHeight: maxHeight) {
			content()
				.hidden()
				.background(
					GeometryReader { g in Color.clear.preference(key: ScrollingHeightKey.self, value: g.size.height) })
			if isScrolling {
				ScrollView(.vertical, showsIndicators: true) { content().padding(.bottom, 14) }
					.mask(
						VStack(spacing: 0) {
							Color.black
							LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
								.frame(height: 18)
						})
			} else {
				content()
			}
		}
		.clipped()
		.onPreferenceChange(ScrollingHeightKey.self) { contentHeight = $0 }
	}
}

/// A reply: paragraphs and list items on their own lines, inline Markdown rendered.
private struct ReplyBody: View {
	static let maxHeight: CGFloat = 320
	let text: String
	let maxHeight: CGFloat
	var fontSize: CGFloat = Island.main
	var color = ZenColor.dial

	var body: some View {
		let paragraphs = ReplyFormat.paragraphs(display: ReplyFormat.display(text: text))
		Scrolling(maxHeight: maxHeight) { content(paragraphs: paragraphs) }
	}

	private func content(paragraphs: [String]) -> some View {
		VStack(alignment: .leading, spacing: 9) {
			ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
				VStack(alignment: .leading, spacing: 4) {
					ForEach(Array(ReplyFormat.blocks(paragraph: paragraph).enumerated()), id: \.offset) { _, block in
						switch block {
						case .text(let text):
							line(text: text)
						case .item(let marker, let text, let level):
							// Hanging indent: wrapped lines of an item line up after its bullet.
							HStack(alignment: .firstTextBaseline, spacing: 6) {
								Text(marker)
									.font(ZenFont.pixel(fontSize).monospacedDigit())
									.foregroundStyle(ZenColor.dialDim)
									.frame(minWidth: 12, alignment: .leading)
								line(text: text)
							}
							.padding(.leading, CGFloat(level) * 16)
						}
					}
				}
			}
		}
		.textSelection(.enabled)
	}

	private func line(text: String) -> some View {
		Text(ReplyFormat.attributed(paragraph: PixelText.drawable(text)))
			.font(ZenFont.pixel(fontSize)).foregroundStyle(color)
			.lineSpacing(1)
			.fixedSize(horizontal: false, vertical: true)
	}
}

/// Sizes itself to its first subview (measured at the proposed width) up to `maxHeight`, and gives the
/// second (a scroll view) exactly that size.
private struct CappedHeight: Layout {
	let maxHeight: CGFloat
	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
		guard let measure = subviews.first else { return .zero }
		let size = measure.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
		return CGSize(width: size.width, height: min(size.height, maxHeight))
	}
	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		subviews.first?.place(
			at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
		subviews.dropFirst().first?.place(
			at: bounds.origin, anchor: .topLeading,
			proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
	}
}

private struct ScrollingHeightKey: PreferenceKey {
	static var defaultValue: CGFloat = 0
	static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: - Files

/// Files dropped on the bar, waiting to go out with the next request.
private struct AttachmentChips: View {
	let urls: [URL]
	var body: some View {
		HStack(spacing: 6) {
			ForEach(Array(urls.prefix(3).enumerated()), id: \.offset) { _, url in
				HStack(spacing: 5) {
					Image(systemName: url.hasDirectoryPath ? "folder" : "doc").font(.system(size: 10))
					Text(url.lastPathComponent.uppercased()).font(ZenFont.pixel(17))
						.lineLimit(1).truncationMode(.middle)
				}
				.foregroundStyle(ZenColor.dial)
				.padding(.horizontal, 8).frame(height: 24)
				.background(RoundedRectangle(cornerRadius: 6).strokeBorder(ZenColor.borderStrong))
				.frame(maxWidth: 200, alignment: .leading)
			}
			if urls.count > 3 {
				PixelText("+\(urls.count - 3)", size: 17, color: ZenColor.dialDim)
			}
		}
	}
}

/// "RELEASE TO ATTACH 2 FILES": the dashed sky box of the drop moment.
private struct DropZoneBox: View {
	@ObservedObject var model: HUDModel
	var body: some View {
		VStack(spacing: 6) {
			Image(systemName: model.isDropTargeted ? "arrow.down.doc.fill" : "arrow.down.doc")
				.font(.system(size: 16, weight: .semibold)).foregroundStyle(ZenColor.sky)
			PixelText(
				model.isDropTargeted ? "Release to attach" : "Drag files here", size: 20, color: ZenColor.sky,
				tracking: 0.06)
			FinePrint("Hold \(model.talkKeyLabel) to tell Zen what to do with them", color: ZenColor.dialDim)
		}
		.frame(maxWidth: .infinity).frame(height: 82)
		.background(
			RoundedRectangle(cornerRadius: 10)
				.fill(ZenColor.sky.opacity(model.isDropTargeted ? 0.12 : 0.06))
				.overlay(
					RoundedRectangle(cornerRadius: 10)
						.strokeBorder(ZenColor.sky, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
		)
		.animation(.easeOut(duration: 0.15), value: model.isDropTargeted)
	}
}

/// While files are dragged over a reply or a request, the island says what a drop does.
private struct DropOverlay<S: InsettableShape>: View {
	@ObservedObject var model: HUDModel
	let shape: S

	var body: some View {
		if model.isDragActive || model.isDropTargeted, model.phase != .dropZone {
			ZStack {
				shape.fill(Color.black.opacity(model.isDropTargeted ? 0.78 : 0.6))
				PixelText(
					model.isDropTargeted ? "Release to attach" : "Drop it on me", size: 20, color: ZenColor.sky,
					tracking: 0.06)
				shape.strokeBorder(ZenColor.sky, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
					.padding(4)
			}
			.allowsHitTesting(false)
			.transition(.opacity)
			.animation(.easeOut(duration: 0.15), value: model.isDropTargeted)
		}
	}
}

/// Lets files be dropped on the island. Skipped in PNG previews: a drop target is backed by an AppKit view that
/// ImageRenderer can't draw (it paints a yellow placeholder behind the island's rounded corners).
private struct DropTarget: ViewModifier {
	@ObservedObject var model: HUDModel
	func body(content: Content) -> some View {
		if HUDPreview.isRendering {
			content
		} else {
			content.onDrop(of: [.fileURL], isTargeted: $model.isDropTargeted) { providers in
				FileDrop.load(providers: providers) { urls in
					if !urls.isEmpty { model.onDrop(urls) }
				}
				return true
			}
		}
	}
}

/// Reads file URLs out of a drop.
enum FileDrop {
	/// In the order they were dropped, however long each takes to read ("compare the first with the second").
	static func load(providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
		let files = providers.filter { $0.hasItemConformingToTypeIdentifier("public.file-url") }
		var urls = [URL?](repeating: nil, count: files.count)
		let group = DispatchGroup()
		let lock = NSLock()
		for (index, provider) in files.enumerated() {
			group.enter()
			_ = provider.loadObject(ofClass: URL.self) { url, _ in
				if let url, url.isFileURL {
					lock.lock()
					urls[index] = url
					lock.unlock()
				}
				group.leave()
			}
		}
		group.notify(queue: .main) { completion(urls.compactMap { $0 }) }
	}
}

// MARK: - Small parts

/// Icon-first copy & close/stop controls, shown in place of the header glance while the pointer is on a reply.
private struct HoverControls: View {
	@ObservedObject var model: HUDModel
	@State private var hasCopied = false

	var body: some View {
		HStack(spacing: 6) {
			if !model.text.isEmpty {
				HUDIconAction(
					symbol: hasCopied ? "checkmark" : "doc.on.doc",
					tint: hasCopied ? ZenColor.mint : ZenColor.dial,
					fill: hasCopied ? ZenColor.mint.opacity(0.16) : ZenColor.chip,
					help: hasCopied ? "Copied" : "Copy reply"
				) {
					NSPasteboard.general.clearContents()
					NSPasteboard.general.setString(ReplyFormat.plain(text: model.text), forType: .string)
					hasCopied = true
					DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { hasCopied = false }
				}
				.accessibilityLabel(hasCopied ? "Copied" : "Copy")
			}
			let isReplied = model.phase == .replied
			HUDIconAction(
				symbol: isReplied ? "xmark" : "stop.fill",
				tint: ZenColor.dial,
				fill: ZenColor.chip,
				help: isReplied ? "Close" : "Stop"
			) { model.onClose() }
			.accessibilityLabel(isReplied ? "Close" : "Stop")
		}
	}
}

/// Compact tactile icon button inside the HUD bar.
private struct HUDIconAction: View {
	let symbol: String
	var tint: Color = ZenColor.dial
	var fill: Color = ZenColor.buttonDark
	var help: String = ""
	let action: () -> Void
	@State private var isHovering = false

	var body: some View {
		Button(action: action) {
			Image(systemName: symbol)
				.font(.system(size: 11, weight: .bold))
				.foregroundStyle(tint)
				.frame(width: 26, height: 24)
				.background(
					RoundedRectangle(cornerRadius: 7, style: .continuous)
						.fill(fill.opacity(isHovering ? 1 : 0.85))
				)
				.overlay(
					RoundedRectangle(cornerRadius: 7, style: .continuous)
						.strokeBorder(Color.white.opacity(isHovering ? 0.14 : 0.05), lineWidth: 1)
				)
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.animation(.easeOut(duration: 0.1), value: isHovering)
		.help(help)
	}
}

/// Redraws `content` with the fraction of time left until `deadline`, 30 times a second, and stops once it runs
/// out. A timeline left running behind a bar that had folded away kept Zen at 5% CPU while idle.
private struct Draining<Content: View>: View {
	let deadline: Date
	let total: TimeInterval
	@ViewBuilder let content: (Double) -> Content
	/// The deadline that has run out: its timeline is paused.
	@State private var endedAt: Date?
	@State private var isOnScreen = true

	var body: some View {
		let isOver = endedAt == deadline
		TimelineView(.animation(minimumInterval: 1.0 / 30, paused: isOver || !isOnScreen)) { ctx in
			content(isOver ? 0 : Self.fraction(deadline: deadline, total: total, at: ctx.date))
		}
		.readsOnScreen($isOnScreen)
		.task(id: deadline) {
			let wait = deadline.timeIntervalSinceNow
			if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
			guard !Task.isCancelled else { return }
			endedAt = deadline
		}
	}

	static func fraction(deadline: Date, total: TimeInterval, at date: Date) -> Double {
		max(0, min(1, deadline.timeIntervalSince(date) / max(0.1, total)))
	}
}

private struct CountdownRing: View {
	let deadline: Date
	let total: TimeInterval
	let color: Color
	var body: some View {
		Draining(deadline: deadline, total: total) { remaining in
			ZStack {
				Circle().stroke(ZenColor.recessLine, lineWidth: 2)
				Circle().trim(from: 0, to: remaining)
					.stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .butt))
					.rotationEffect(.degrees(-90))
			}
			.frame(width: 12, height: 12)
		}
	}
}

/// A thin line along the bottom that drains while a moment waits to fold away, driven by Core Animation so it
/// causes zero per-frame SwiftUI layout passes.
private struct DismissProgress: View {
	@ObservedObject var model: HUDModel
	var body: some View {
		if let deadline = model.deadline, [.notice, .error, .replied].contains(model.phase), !model.isHovering {
			DrainBarView(deadline: deadline, total: model.deadlineTotal)
				.frame(height: 2)
				.padding(.horizontal, 22)
				.padding(.bottom, 1)
		}
	}
}

private struct DrainBarView: NSViewRepresentable {
	let deadline: Date
	let total: TimeInterval

	func makeNSView(context: Context) -> DrainBarNSView {
		let view = DrainBarNSView()
		view.configure(deadline: deadline, total: total)
		return view
	}

	func updateNSView(_ nsView: DrainBarNSView, context: Context) {
		nsView.configure(deadline: deadline, total: total)
	}
}

@MainActor private final class DrainBarNSView: NSView {
	private static let drainKey = "zen.hud.drain"
	private let barLayer = CALayer()
	private var deadline: Date?
	private var total: TimeInterval = 1
	private var isSeen = false
	private var occlusionObserver: NSObjectProtocol?
	private var alphaObservation: NSKeyValueObservation?

	override init(frame: NSRect) {
		super.init(frame: frame)
		wantsLayer = true
		layer?.backgroundColor = .clear
		barLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
		barLayer.backgroundColor = NSColor(ZenColor.recessLine).cgColor
		layer?.addSublayer(barLayer)
	}

	required init?(coder: NSCoder) { nil }

	deinit {
		if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
	}

	func configure(deadline: Date, total: TimeInterval) {
		let changed = self.deadline != deadline || self.total != total
		self.deadline = deadline
		self.total = max(0.1, total)
		if changed { syncAnimation() }
	}

	override func layout() {
		super.layout()
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		barLayer.bounds = CGRect(origin: .zero, size: bounds.size)
		barLayer.position = CGPoint(x: 0, y: bounds.midY)
		CATransaction.commit()
	}

	override func viewDidMoveToWindow() {
		super.viewDidMoveToWindow()
		if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
		occlusionObserver = nil
		alphaObservation = nil
		guard let window else {
			isSeen = false
			barLayer.removeAnimation(forKey: Self.drainKey)
			return
		}
		occlusionObserver = NotificationCenter.default.addObserver(
			forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated { self?.checkVisibility() }
		}
		alphaObservation = window.observe(\.alphaValue) { [weak self] _, _ in
			DispatchQueue.main.async { self?.checkVisibility() }
		}
		checkVisibility()
	}

	private func checkVisibility() {
		let next =
			window.map {
				OnScreen.isSeen(
					isVisible: $0.isVisible, alpha: $0.alphaValue, isUncovered: $0.occlusionState.contains(.visible))
			} ?? false
		if next != isSeen {
			isSeen = next
			syncAnimation()
		}
	}

	private func syncAnimation() {
		barLayer.removeAnimation(forKey: Self.drainKey)
		guard isSeen, let deadline else { return }
		let now = Date()
		let remaining = deadline.timeIntervalSince(now)
		let fraction = Draining<EmptyView>.fraction(deadline: deadline, total: total, at: now)
		CATransaction.begin()
		CATransaction.setDisableActions(true)
		if remaining <= 0 || fraction <= 0 {
			barLayer.transform = CATransform3DMakeScale(0, 1, 1)
			CATransaction.commit()
			return
		}
		if isReducingMotion {
			barLayer.transform = CATransform3DMakeScale(CGFloat(fraction), 1, 1)
			CATransaction.commit()
			return
		}
		barLayer.transform = CATransform3DMakeScale(0, 1, 1)
		CATransaction.commit()
		let anim = CABasicAnimation(keyPath: "transform.scale.x")
		anim.fromValue = fraction
		anim.toValue = 0.0
		anim.duration = remaining
		anim.timingFunction = CAMediaTimingFunction(name: .linear)
		barLayer.add(anim, forKey: Self.drainKey)
	}
}

// MARK: - Panel controller

/// Floating, non-activating voice bar at the bottom of the screen you're on.
/// The panel is a large transparent canvas; only the bar itself takes mouse events.
final class HUD {
	let model = HUDModel()
	private var panel: NSPanel
	private var hideWork: DispatchWorkItem?
	/// When what's showing hides by itself, if it does.
	private var hideAt: Date?
	private var orderOutWork: DispatchWorkItem?
	private var tracker: Timer?
	private var barRect: CGRect = .zero  // SwiftUI global coords (top-left origin)
	private var petAnchor: CGRect?
	/// Where you dragged the bubble, relative to where it sits beside Zen by itself. Kept until you move it again.
	private var bubbleOffset = CGSize.zero
	/// The drag in progress: the pointer and the panel's origin when it began.
	private var moveStart: (pointer: CGPoint, origin: CGPoint)?
	/// Watches for files being dragged anywhere, so the bar can offer itself as a drop target.
	private var dragMonitor: Any?
	/// The drag pasteboard's change count when the last drag ended; a new value means a new drag.
	private var dragChangeCount = NSPasteboard(name: .drag).changeCount
	private var isWatchingDrag = false
	/// What showed when the drop zone took its place, to go back to if the files are dropped elsewhere.
	private struct Covered {
		let phase: HUDPhase
		let status: String
		let text: String
		let context: String
		let action: HUDAction?
		let secondaryAction: HUDAction?
		let replyNote: String
		let isConfused: Bool
		let hideAt: Date?
	}
	private var covered: Covered?
	/// When what a drag interrupted would have hidden.
	private var dragHideAt: Date?
	/// Transparent room around the bar inside the panel. The bar's shadow (radius 22, y 10, plus the 14 pt
	/// drop of the show/hide animation) must fade out before the panel's edge, or the edge slices it into a
	/// grey band with a hard line (it was 16 pt below the bar).
	static let shadowRoom: CGFloat = 80
	/// Gap between the bar's bottom edge and the bottom of the usable screen area (Dock / screen edge).
	private static let barBottomGap: CGFloat = 22
	/// Room for the tallest bar (a reply at its scrolling height, with attachments) plus the shadow above it.
	private static let canvas = NSSize(width: Bar.maxWidth + 2 * shadowRoom, height: 520 + shadowRoom)

	init() {
		panel = NotchPanel(
			contentRect: NSRect(origin: .zero, size: Self.canvas),
			styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
		panel.isFloatingPanel = true
		panel.level = .notch
		panel.backgroundColor = .clear
		panel.isOpaque = false
		panel.hasShadow = false  // the bar draws its own shadow
		panel.ignoresMouseEvents = true
		panel.hidesOnDeactivate = false
		panel.becomesKeyOnlyIfNeeded = true
		panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
		panel.sharingType = .readOnly  // isVisible in screenshots and screen recordings
		let host = FirstClickHostingView(
			rootView: HUDView(model: model, bottomInset: Self.shadowRoom)
				.onPreferenceChange(BarFrameKey.self) { [weak self] rect in
					guard let self, self.barRect != rect else { return }
					self.barRect = rect
					if self.petAnchor != nil, self.panel.isVisible { self.position() }
				})
		host.frame = NSRect(origin: .zero, size: Self.canvas)
		host.autoresizingMask = [.width, .height]
		panel.contentView = host
		model.onMoveChanged = { [weak self] in self?.moveBubble() }
		model.onMoveEnded = { [weak self] in self?.endBubbleMove() }
		startDragMonitor()
	}

	deinit {
		if let dragMonitor { NSEvent.removeMonitor(dragMonitor) }
	}

	// MARK: Phases

	func listening(status: String = "Listening") {
		set(phase: .listening, status: status, text: "", context: "")
		model.deadline = nil
	}

	/// Listening right after a reply; `isAnswer`: the reply asked you something.
	func followUp(previousReply: String, seconds: TimeInterval, isAnswer: Bool = false) {
		let status = isAnswer ? "Listening for your answer" : "Listening for a follow-up"
		set(phase: .followUp, status: status, text: "", context: previousReply)
		countdown(seconds: seconds)
	}

	/// Live transcript while listening.
	func transcript(text: String) {
		guard !isConfirming else { return }
		if ![.listening, .followUp, .dictating].contains(model.phase) {
			set(phase: .listening, status: "Listening", text: "", context: "")
		}
		model.text = text
		if !text.isEmpty { model.deadline = nil }
	}

	/// The words as they're read once you've stopped talking.
	func heard(text: String) {
		guard !isConfirming, model.phase == .transcribing || model.phase == .thinking else { return }
		model.text = text
	}

	/// Dictating into `app` (the app in front), live transcript to follow.
	func dictating(app: String?, isLocked: Bool) {
		model.isDictationLocked = isLocked
		set(phase: .dictating, status: "Dictating", text: "", context: app ?? "")
		model.deadline = nil
	}

	/// Double-tapped: dictation carries on without holding the key.
	func lockDictation() {
		guard model.phase == .dictating else { return }
		model.isDictationLocked = true
	}

	/// Pops Zen's notch mascot immediately on talk-key release or wake word (S1).
	func popMascot() {
		model.mascotPop += 1
	}

	/// Speech-to-text is finishing; keeps live words captured in the current listen instead of blanking (S1).
	func transcribing(text: String = "") {
		model.isDictationFinishing = false
		let kept: String
		if !text.isEmpty {
			kept = text
		} else if [.listening, .followUp].contains(model.phase), !model.text.isEmpty, model.text != "…" {
			kept = model.text
		} else {
			kept = ""
		}
		set(phase: .transcribing, status: kept.isEmpty ? "Transcribing" : "Got it", text: kept, context: "")
		resetWork()
	}

	/// Dictation ended and is running final local transcription — keeps the compact dictation pill without jumping to a card.
	func transcribingDictation(text: String, app: String?) {
		model.isDictationFinishing = true
		set(phase: .transcribing, status: "Pasting…", text: text, context: app ?? "")
		resetWork()
	}

	/// `isResumed`: back to work that was shown before; its steps and clock go on.
	func thinking(prompt: String, isAddedToTask: Bool = false, isResumed: Bool = false) {
		let kept: String
		if !prompt.isEmpty {
			kept = prompt
		} else if [.listening, .followUp, .transcribing].contains(model.phase), !model.text.isEmpty, model.text != "…" {
			kept = model.text
		} else {
			kept = ""
		}
		let status = isAddedToTask ? "Added to the current task" : "Thinking"
		set(phase: .thinking, status: isResumed && model.steps > 0 ? "Working" : status, text: kept, context: "")
		if !isResumed { resetWork() }
	}

	/// The agent started a step (tool call).
	func activity(tool: String, summary: String) {
		let (icon, label) = Self.describe(tool: tool, summary: summary)
		if model.phase == .looking {
			model.phase = .thinking
			model.status = "Working"
		}
		if model.phase == .thinking { model.status = "Working" }
		if !model.activity.isEmpty, model.history.last != model.activity { model.history.append(model.activity) }
		model.activityIcon = icon
		model.activity = label
		model.steps += 1
	}

	func looking(reason: String) {
		guard !isConfirming else { return }
		model.phase = .looking
		model.status = "Looking at your screen"
		model.activityIcon = "eye"
		model.activity = reason.isEmpty ? "Taking a screenshot" : reason
		model.steps += 1
		present()
	}

	func speaking(reply: String, prompt: String) {
		set(phase: .speaking, status: "Zen", text: reply, context: prompt)
		model.deadline = nil
	}

	/// Streams a finished reply sentence into the notch card without TTS or an auto-dismiss timer (T1).
	/// `replied(...)` finalizes it in place with the full text and dismiss timer when `.result` lands.
	func streamingReply(text: String, prompt: String) {
		guard !isConfirming else { return }
		hideWork?.cancel()
		hideWork = nil
		hideAt = nil
		set(phase: .replied, status: "Zen", text: text, context: prompt)
		model.deadline = nil
	}

	/// Reply stays on screen (after speaking, or in silent mode).
	func replied(reply: String, prompt: String, hideAfter: TimeInterval) {
		set(phase: .replied, status: "Zen", text: reply, context: prompt)
		hide(after: hideAfter)
	}

	/// A reply with why it wasn't said and what to do about it, under it (a muted Mac: Copy, Turn sound up).
	func replied(
		reply: String, prompt: String, hideAfter: TimeInterval, note: String, action: HUDAction, secondary: HUDAction?
	) {
		replied(reply: reply, prompt: prompt, hideAfter: hideAfter)
		model.replyNote = note
		model.action = action
		model.secondaryAction = secondary
	}

	func notice(
		title: String, detail: String = "", icon: String = "checkmark", action: HUDAction? = nil,
		secondary: HUDAction? = nil, hideAfter: TimeInterval = 1.6
	) {
		model.noticeIcon = icon
		set(phase: .notice, status: title, text: detail, context: "")
		model.action = action
		model.secondaryAction = secondary
		hide(after: hideAfter)
	}

	func error(
		title: String, detail: String = "", action: HUDAction? = nil, isConfused: Bool = false,
		hideAfter: TimeInterval = 8
	) {
		guard !isConfirming else { return }
		model.action = action
		model.isConfused = isConfused
		set(phase: .error, status: title, text: detail, context: "")
		hide(after: hideAfter)
	}

	/// Keycap hints for the confirm card's Skip and Allow buttons, respecting whether Return currently allows (H2).
	static func confirmButtonTitles(returnAllows: Bool) -> (skip: String, allow: String) {
		("Skip · Esc", returnAllows ? "Allow ↵" : "Allow")
	}

	/// Before something risky: Skip or Allow (Esc skips; Enter allows while `returnAllows`). `answer` is called once.
	private(set) var isConfirming = false

	func confirm(question: String, detail: String, answer: @escaping (Bool) -> Void) {
		isConfirming = true
		var isAnswered = false
		model.onConfirm = { [weak self] allowed in
			guard !isAnswered else { return }
			isAnswered = true
			self?.endConfirmation()
			answer(allowed)
		}
		set(phase: .confirm, status: "Needs your OK", text: question, context: detail)
	}

	/// A card for one of Zen's moments. Self-dismisses after `hideAfter` (0 keeps it until a choice is made).
	func moment(_ moment: HUDMoment, hideAfter: TimeInterval = 0) {
		guard !isConfirming else { return }
		model.moment = moment
		set(phase: .moment, status: moment.label, text: moment.text, context: moment.detail)
		if hideAfter > 0 { hide(after: hideAfter) }
	}

	/// Updates a showing moment in place (download progress), without restarting its timer.
	/// Only the moment named `key` is changed: a mic warning shown meanwhile used to turn into download progress
	/// and lose its buttons. Returns false once that moment is gone (stop updating it).
	@discardableResult func updateMoment(key: String, _ change: (inout HUDMoment) -> Void) -> Bool {
		guard model.phase == .moment, var moment = model.moment, moment.key == key else { return false }
		change(&moment)
		moment.key = key
		model.moment = moment
		return true
	}

	func endConfirmation() {
		isConfirming = false
		model.returnAllows = false
		model.onConfirm = { _ in }
	}

	/// What was said wasn't a yes or a no: the card stays, and says what it understands.
	func confirmNotUnderstood() {
		guard isConfirming, model.phase == .confirm else { return }
		model.status = "Say “yes” or “no”"
	}

	/// Dev-only (defaults ZenDevHooks, `com.pixelzen.app.previewHUD`): show the bar in `phase` with `text`
	/// for `seconds`, then hide it. For visual checks only: no brain call, no speech, no mic.
	func preview(
		phase: HUDPhase, text: String, context: String = "", step: String = "", status: String? = nil,
		seconds: TimeInterval
	) {
		switch phase {
		case .listening:
			listening()
			if !text.isEmpty { transcript(text: text) }
		case .followUp: followUp(previousReply: text, seconds: seconds)
		case .dictating:
			dictating(app: context.isEmpty ? nil : context, isLocked: false)
			if !text.isEmpty { transcript(text: text) }
		case .transcribing: transcribing()
		case .thinking:
			thinking(prompt: text)
			if !step.isEmpty { activity(tool: "", summary: step) }
		case .looking:
			thinking(prompt: text)
			looking(reason: step)
		case .speaking: speaking(reply: text, prompt: context)
		case .replied: replied(reply: text, prompt: context, hideAfter: seconds)
		case .notice: notice(title: status ?? "Notice", detail: text, hideAfter: seconds)
		case .error: error(title: status ?? "Something went wrong", detail: text, hideAfter: seconds)
		case .dropZone: set(phase: .dropZone, status: "Zen", text: "", context: "")
		case .confirm: confirm(question: text, detail: context) { _ in }
		case .moment: moment(HUDMoment(label: status ?? "Moment", text: text, detail: context), hideAfter: seconds)
		}
		if let status { model.status = status }
		hide(after: seconds)
	}

	// MARK: Show / hide

	private func set(phase: HUDPhase, status: String, text: String, context: String) {
		guard !isConfirming || phase == .confirm else { return }
		if !model.isVisible { model.animatesChanges = false }
		if phase != .error {
			model.action = nil
			model.secondaryAction = nil
			model.isConfused = false
		}
		model.replyNote = ""
		if phase != .moment { model.moment = nil }
		if phase != .transcribing { model.isDictationFinishing = false }
		if phase != .dropZone { covered = nil }
		model.micNote = ""
		dragHideAt = nil
		model.phase = phase
		model.status = status
		model.text = text
		model.context = context
		present()
	}

	private func resetWork() {
		model.activity = ""
		model.history = []
		model.steps = 0
		model.startedAt = Date()
		model.deadline = nil
	}

	private func countdown(seconds: TimeInterval) {
		model.deadlineTotal = seconds
		model.deadline = Date().addingTimeInterval(seconds)
	}

	private func present() {
		hideWork?.cancel()
		hideWork = nil
		hideAt = nil
		orderOutWork?.cancel()
		orderOutWork = nil
		switch model.phase {
		case .followUp, .notice, .error, .replied: break  // these keep their countdown
		case .listening, .dictating, .transcribing, .thinking, .looking, .speaking, .dropZone, .confirm, .moment:
			model.deadline = nil
		}
		defer { animateChangesOnceOpen() }
		if model.isInline {
			// The conversation card is open: the bar draws inside it, never as a second window beside it.
			putPanelAway()
			model.isVisible = true
			return
		}
		if !panel.isVisible {
			position()
			panel.orderFrontRegardless()
			OverlayPanel.keepOnActiveSpace(&panel, name: "bar") {
				NotchPanel(contentRect: $0, styleMask: $1, backing: .buffered, defer: true)
			}
			DispatchQueue.main.async {
				// The conversation opened in between: it shows there.
				if self.model.isInline { self.putPanelAway() }
				self.model.isVisible = true
			}
		} else {
			model.isVisible = true
		}
		startTracking()
	}

	/// Once the card has opened with its content drawn as it is (`animatesChanges`), later changes animate again.
	private func animateChangesOnceOpen() {
		guard !model.animatesChanges else { return }
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
			guard let self, self.model.isVisible else { return }
			self.model.animatesChanges = true
		}
	}

	/// Keeps the voice bar out of screenshots Zen takes to operate the Mac (it stays visible to you).
	func setHiddenFromCapture(isHidden: Bool) {
		panel.sharingType = isHidden ? .none : .readOnly
	}

	func hide(after delay: TimeInterval = 0) {
		guard !isConfirming else { return }
		hideWork?.cancel()
		hideAt = Date().addingTimeInterval(delay)
		if delay > 0 {
			model.deadlineTotal = delay
			model.deadline = hideAt
		}
		let w = DispatchWorkItem { [weak self] in self?.dismiss() }
		hideWork = w
		DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
	}

	private func dismiss() {
		// Don't yank the bar away while the pointer is on it (e.g. reading or copying).
		if model.isHovering, model.phase.isSelfDismissing {
			hide(after: 1.5)
			return
		}
		model.isVisible = false
		hideAt = nil
		let w = DispatchWorkItem { [weak self] in
			guard let self, !self.model.isVisible else { return }
			self.putPanelAway()
			self.model.deadline = nil  // nothing left to count down once it's gone
		}
		orderOutWork = w
		DispatchQueue.main.asyncAfter(deadline: .now() + NotchMotion.closeDuration, execute: w)
	}

	/// Top-centre of the screen with the pointer, flush with its top edge: the island hangs from the notch (or the
	/// virtual notch on displays without one). The rest of the canvas is transparent and click-through.
	func setPetAnchor(_ frame: CGRect?) {
		guard petAnchor != frame else { return }
		petAnchor = frame
		if model.isPetBubble != (frame != nil) { model.isPetBubble = frame != nil }
		if panel.isVisible { position() }
	}

	/// The conversation card opened (true) or closed (false). While it's open, whatever the bar shows moves inside
	/// it; when it closes, anything still going on (listening, a warning with buttons) comes back as its own window.
	func setInline(_ value: Bool) {
		guard model.isInline != value else { return }
		model.isInline = value
		guard model.isVisible else { return }
		if value {
			putPanelAway()
		} else {
			// What was about to hide still does: a notice or a reply stayed on screen for good.
			let due = hideAt
			present()
			if let due { hide(after: max(0.6, due.timeIntervalSinceNow)) }
		}
	}

	/// The bar has no window of its own now (it's gone, or it draws inside the conversation).
	private func putPanelAway() {
		if panel.isVisible { panel.orderOut(nil) }
		stopTracking()
	}

	/// Follows the pointer while you drag the bubble beside the desktop Zen.
	private func moveBubble() {
		guard petAnchor != nil else { return }
		let pointer = NSEvent.mouseLocation
		if moveStart == nil { moveStart = (pointer, panel.frame.origin) }
		guard let start = moveStart else { return }
		let origin = CGPoint(
			x: start.origin.x + pointer.x - start.pointer.x, y: start.origin.y + pointer.y - start.pointer.y)
		panel.setFrameOrigin(origin)
	}

	private func endBubbleMove() {
		guard let start = moveStart else { return }
		moveStart = nil
		let auto = bubbleOrigin()
		if let auto {
			bubbleOffset = CGSize(width: panel.frame.minX - auto.x, height: panel.frame.minY - auto.y)
		}
		_ = start
	}

	/// Where the bubble sits beside Zen by itself (before any offset you dragged it by).
	private func bubbleOrigin() -> CGPoint? {
		guard let anchor = petAnchor, let screen = NSScreen.screens.first(where: { $0.frame.intersects(anchor) })
		else { return nil }
		let safe = screen.visibleFrame.insetBy(dx: 8, dy: 8)
		let width = barRect.width > 0 ? barRect.width : 360
		let left = anchor.maxX + width <= safe.maxX ? anchor.maxX : anchor.minX - width
		let x = min(max(left, safe.minX), safe.maxX - width) + width / 2
		let top = min(safe.maxY, max(anchor.maxY, safe.minY + barRect.height))
		return CGPoint(x: x - Self.canvas.width / 2, y: top - Self.canvas.height)
	}

	private func position() {
		if moveStart != nil { return }  // you're dragging it
		if let origin = bubbleOrigin() {
			panel.setFrameOrigin(CGPoint(x: origin.x + bubbleOffset.width, y: origin.y + bubbleOffset.height))
			return
		}
		guard let screen = NotchGeometry.activeScreen() else { return }
		let notch = NotchGeometry.of(screen: screen)
		if model.notchInset != notch.contentInset { model.notchInset = notch.contentInset }
		if model.notchKeepOut != notch.keepOutWidth { model.notchKeepOut = notch.keepOutWidth }
		if model.island != notch.island { model.island = notch.island }
		panel.setFrame(
			NSRect(
				x: notch.rect.midX - Self.canvas.width / 2, y: screen.frame.maxY - Self.canvas.height,
				width: Self.canvas.width, height: Self.canvas.height), display: false)
	}

	// MARK: Dragging files onto the bar

	/// Files dragged anywhere on screen bring the bar up as a drop target (if it isn't showing already);
	/// it goes away again if they're dropped elsewhere. Mouse events need no extra permission to watch.
	private func startDragMonitor() {
		dragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) {
			[weak self] event in
			DispatchQueue.main.async { self?.handleDrag(event: event) }
		}
	}

	private func handleDrag(event: NSEvent) {
		let board = NSPasteboard(name: .drag)
		switch event.type {
		case .leftMouseDragged:
			guard !isWatchingDrag, board.changeCount != dragChangeCount else { return }
			dragChangeCount = board.changeCount
			let hasFiles =
				board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
			guard hasFiles else { return }
			isWatchingDrag = true
			model.isDragActive = true
			dragBegan()
		case .leftMouseUp:
			dragChangeCount = board.changeCount
			guard isWatchingDrag else { return }
			isWatchingDrag = false
			// Give a drop on the bar a moment to land before deciding it went elsewhere.
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.endDrag() }
		default:
			break
		}
	}

	/// Files are on their way. What's showing takes them (inside the conversation too: listening, or a card with
	/// buttons, was replaced by the drop zone there); otherwise the drop zone comes up.
	func dragBegan() {
		let isShowing = model.isVisible && (model.isInline ? model.phase.showsInConversation : panel.isVisible)
		if isShowing, !model.phase.isSelfDismissing || model.phase == .replied {
			dragHideAt = hideAt
			present()  // keeps a reply from timing out mid-drag, and tracks the pointer
			return
		}
		let before =
			model.isVisible && model.phase != .dropZone
			? Covered(
				phase: model.phase, status: model.status, text: model.text, context: model.context,
				action: model.action, secondaryAction: model.secondaryAction, replyNote: model.replyNote,
				isConfused: model.isConfused, hideAt: hideAt) : nil
		set(phase: .dropZone, status: "Zen", text: "", context: "")
		covered = before
	}

	/// The drag ended. A drop on the bar has already moved it on; otherwise it goes back to how it was.
	func endDrag() {
		model.isDragActive = false
		model.isDropTargeted = false
		let due = dragHideAt
		dragHideAt = nil
		if model.phase == .dropZone {
			guard let before = covered, model.isVisible else {
				covered = nil
				return dismiss()
			}
			set(phase: before.phase, status: before.status, text: before.text, context: before.context)
			model.action = before.action
			model.secondaryAction = before.secondaryAction
			model.replyNote = before.replyNote
			model.isConfused = before.isConfused
			if let due = before.hideAt { hide(after: max(2, due.timeIntervalSinceNow)) }
		} else if model.phase.isSelfDismissing {
			hide(after: 4)
		} else if let due, hideAt == nil {
			hide(after: max(4, due.timeIntervalSinceNow))  // a card that goes by itself still does
		}
	}

	// MARK: Pointer tracking (clicks outside the bar pass through to apps below)

	/// For the click self-test: where the bar is and whether the panel takes the mouse right now.
	var clickDebug: String {
		"panel \(panel.frame) visible \(panel.isVisible) ignores \(panel.ignoresMouseEvents) bar \(barRect) "
			+ "mouse \(NSEvent.mouseLocation) key \(panel.isKeyWindow) level \(panel.level.rawValue)"
	}

	private func startTracking() {
		guard tracker == nil else { return }
		let tracker = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in self?.trackPointer() }
		RunLoop.main.add(tracker, forMode: .common)
		self.tracker = tracker
	}

	private func stopTracking() {
		tracker?.invalidate()
		tracker = nil
		panel.ignoresMouseEvents = true
		// Nothing follows the pointer now: left on, a notice thought it was being read, and never went away.
		if model.isHovering { model.isHovering = false }
	}

	private var hasWarnedNoFrame = false

	private func trackPointer() {
		guard panel.isVisible else { return }
		guard barRect != .zero else {
			// Without the bar's frame the panel can't tell clicks on it from clicks beside it, and lets them all
			// through: say so in the log rather than fail silently.
			if !hasWarnedNoFrame, model.isVisible {
				hasWarnedNoFrame = true
				Log.info(message: "hud: the bar's frame is unknown; clicks pass through")
			}
			return
		}
		let p = NSEvent.mouseLocation
		let f = panel.frame
		// SwiftUI global rect (top-left origin) → screen coordinates (bottom-left origin).
		let r = NSRect(x: f.minX + barRect.minX, y: f.maxY - barRect.maxY, width: barRect.width, height: barRect.height)
		let inside = r.insetBy(dx: -2, dy: -2).contains(p)
		if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
		if model.isHovering != inside { model.isHovering = inside }
	}

	// MARK: Tool descriptions

	static func describe(tool: String, summary: String) -> (icon: String, label: String) {
		let s = summary.trimmingCharacters(in: .whitespacesAndNewlines)
		func pretty(name: String) -> String {
			name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").capitalized
		}
		if tool.hasPrefix("mcp__claude-in-chrome__") || tool.hasPrefix("mcp__claude_in_chrome__") {
			let action = String(tool.split(separator: "_").last ?? "")
			return ("globe", s.isEmpty ? "Chrome · \(pretty(name: action))" : s)
		}
		if tool.hasPrefix("mcp__zen__") {
			let name = String(tool.dropFirst("mcp__zen__".count))
			return describeZenTool(name: name, summary: s) ?? ("sparkle", s.isEmpty ? pretty(name: name) : s)
		}
		if tool.hasPrefix("mcp__") {
			let parts = tool.split(separator: "_").filter { !$0.isEmpty }
			return ("puzzlepiece.extension", s.isEmpty ? pretty(name: String(parts.last ?? "tool")) : s)
		}
		if let zen = describeZenTool(name: tool, summary: s) { return zen }
		switch tool {
		case "Bash", "commandExecution", "exec_command":
			return ("terminal", s.isEmpty ? "Running a command" : s)
		case "Read": return ("doc.text", s.isEmpty ? "Reading a file" : "Reading \(s)")
		case "Write": return ("square.and.pencil", s.isEmpty ? "Writing a file" : "Writing \(s)")
		case "Edit", "MultiEdit", "fileChange": return ("pencil", s.isEmpty ? "Editing a file" : "Editing \(s)")
		case "Glob", "Grep": return ("doc.text.magnifyingglass", s.isEmpty ? "Searching files" : "Searching for \(s)")
		case "WebSearch", "webSearch":
			return ("magnifyingglass", s.isEmpty ? "Searching the web" : "Searching “\(s)”")
		case "WebFetch": return ("globe", s.isEmpty ? "Opening a page" : "Opening \(s)")
		case "Task", "Agent": return ("person.2", s.isEmpty ? "Delegating to a helper" : s)
		case "TodoWrite": return ("checklist", "Planning steps")
		default: return ("sparkle", s.isEmpty ? pretty(name: tool) : s)
		}
	}

	/// Icon and short label for Zen's own tools and computer actions (screen.ts, control.ts, memory.ts, tasks.ts,
	/// needs-user.ts). Only real clicks say "Clicking".
	private static func describeZenTool(name: String, summary s: String) -> (icon: String, label: String)? {
		switch name {
		case "look_at_screen": return ("eye", s.isEmpty ? "Looking at your screen" : s)
		case "screenshot", "zoom", "front_window": return ("eye", "Looking at your screen")
		case "ui_elements": return ("list.bullet.rectangle", s.isEmpty ? "Reading controls" : "Reading \(s)")
		case "read_text": return ("doc.text", s.isEmpty ? "Reading text" : "Reading \(s)")
		case "read_document": return ("doc.text", s.isEmpty ? "Reading document" : "Reading \(s)")
		case "press": return ("hand.tap", s.isEmpty ? "Pressing a control" : "Pressing \(s)")
		case "type_into": return ("keyboard", s.isEmpty ? "Typing" : "Typing into \(s)")
		case "type": return ("keyboard", "Typing")
		case "key", "hold_key":
			let key = formatKeySummary(s)
			return ("keyboard", key.isEmpty ? "Pressing keys" : "Pressing \(key)")
		case "left_click", "click": return ("cursorarrow.click", "Clicking")
		case "right_click": return ("cursorarrow.click", "Right-clicking")
		case "middle_click": return ("cursorarrow.click", "Middle-clicking")
		case "double_click": return ("cursorarrow.click.2", "Double-clicking")
		case "triple_click": return ("cursorarrow.click.2", "Triple-clicking")
		case "left_click_drag": return ("hand.draw", "Dragging")
		case "left_mouse_down": return ("cursorarrow.click", "Holding mouse button")
		case "left_mouse_up": return ("cursorarrow", "Releasing mouse button")
		case "mouse_move": return ("cursorarrow.motionlines", "Moving pointer")
		case "cursor_position": return ("cursorarrow", "Checking pointer")
		case "scroll": return ("arrow.up.and.down", "Scrolling")
		case "point_at": return ("scope", s.isEmpty ? "Pointing on screen" : "Pointing at \(s)")
		case "sketch": return ("scribble.variable", s.isEmpty ? "Drawing on screen" : "Drawing \(s)")
		case "guide_steps": return ("list.number", "Planning walkthrough")
		case "open_application": return ("macwindow", s.isEmpty ? "Opening an app" : "Opening \(s)")
		case "open_settings_pane":
			if s.isEmpty { return ("gearshape", "Opening Settings") }
			let label = s.lowercased().hasSuffix("settings") ? "Opening \(s)" : "Opening \(s) settings"
			return ("gearshape", label)
		case "mac_control": return ("slider.horizontal.3", formatMacControlSummary(s))
		case "switch_display": return ("display", s.isEmpty ? "Switching display" : "Switching to \(s)")
		case "read_clipboard": return ("doc.on.clipboard", "Reading clipboard")
		case "write_clipboard": return ("doc.on.clipboard", "Copying to clipboard")
		case "wait": return ("hourglass", "Waiting")
		case "wait_for_screen": return ("hourglass", "Waiting for the screen")
		case "computer_batch": return ("cursorarrow.click.2", s.isEmpty ? "Operating your Mac" : s)
		case "start_task": return ("square.stack.3d.up", "Starting a task")
		case "message_task": return ("square.stack.3d.up", "Messaging a task")
		case "list_tasks": return ("square.stack.3d.up", "Checking on tasks")
		case "stop_task": return ("stop", "Stopping a task")
		case "remember": return ("bookmark", "Remembering")
		case "forget": return ("bookmark.slash", "Forgetting")
		case "answer_style": return ("text.bubble", "Saving answer style")
		case "sign_in_to_server": return ("person.badge.key", "Signing in")
		case "needs_user": return ("person.crop.circle.badge.exclamationmark", "Waiting for you")
		default: return nil
		}
	}

	private static func formatMacControlSummary(_ summary: String) -> String {
		switch summary {
		case "": return "Controlling your Mac"
		case "volume_up": return "Turning volume up"
		case "volume_down": return "Turning volume down"
		case "set_volume": return "Setting volume"
		case "mute": return "Muting audio"
		case "unmute": return "Unmuting audio"
		case "play_pause": return "Toggling playback"
		case "next_track": return "Next track"
		case "previous_track": return "Previous track"
		case "dark_mode": return "Turning on dark mode"
		case "light_mode": return "Turning on light mode"
		case "open_app": return "Opening an app"
		case "open_url": return "Opening a page"
		default: return summary
		}
	}

	/// Formats a raw shortcut like "cmd+c" as "⌘C"; already-formatted summaries ("⌘C", "Return") pass through.
	private static func formatKeySummary(_ summary: String) -> String {
		guard !summary.isEmpty else { return "" }
		let specialKeys: [String: String] = [
			"return": "Return", "enter": "Return", "escape": "Esc", "esc": "Esc", "tab": "Tab",
			"space": "Space", "spacebar": "Space", "delete": "Delete", "backspace": "Delete",
			"forwarddelete": "Forward Delete", "del": "Forward Delete",
			"up": "↑", "arrowup": "↑", "down": "↓", "arrowdown": "↓",
			"left": "←", "arrowleft": "←", "right": "→", "arrowright": "→",
			"home": "Home", "end": "End", "pageup": "Page Up", "page_up": "Page Up",
			"pagedown": "Page Down", "page_down": "Page Down",
			"f1": "F1", "f2": "F2", "f3": "F3", "f4": "F4", "f5": "F5", "f6": "F6",
			"f7": "F7", "f8": "F8", "f9": "F9", "f10": "F10", "f11": "F11", "f12": "F12",
		]
		let lower = summary.lowercased()
		if let special = specialKeys[lower] { return special }
		guard summary.contains("+") else { return summary }
		var parts = lower.split(separator: "+", omittingEmptySubsequences: false).map {
			$0.trimmingCharacters(in: .whitespaces)
		}
		if parts.count >= 2, parts.suffix(2).allSatisfy(\.isEmpty) { parts = parts.dropLast(2) + ["plus"] }
		guard !parts.isEmpty, !parts.contains(where: \.isEmpty) else { return summary }
		let modifiers: [String: (rank: Int, symbol: String)] = [
			"ctrl": (0, "⌃"), "control": (0, "⌃"),
			"alt": (1, "⌥"), "option": (1, "⌥"), "opt": (1, "⌥"),
			"shift": (2, "⇧"),
			"cmd": (3, "⌘"), "command": (3, "⌘"), "super": (3, "⌘"), "meta": (3, "⌘"), "win": (3, "⌘"),
			"fn": (4, "fn"), "function": (4, "fn"), "globe": (4, "fn"),
		]
		var seen: [Int: String] = [:]
		var key: String?
		for part in parts {
			if let mod = modifiers[part] {
				seen[mod.rank] = mod.symbol
			} else if key == nil {
				key = part
			} else {
				return summary
			}
		}
		guard !seen.isEmpty else { return summary }
		let prefix = seen.keys.sorted().compactMap { seen[$0] }.joined()
		guard let key else { return prefix }
		if let special = specialKeys[key] { return prefix + special }
		let symbols: [String: String] = [
			"plus": "+", "minus": "-", "equal": "=", "comma": ",", "period": ".",
			"slash": "/", "backslash": "\\", "semicolon": ";", "quote": "'", "grave": "`",
		]
		if let symbol = symbols[key] { return prefix + symbol }
		return prefix + (key.count == 1 ? key.uppercased() : key)
	}
}
