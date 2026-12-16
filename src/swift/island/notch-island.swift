import AppKit
import Combine
import SwiftUI

// MARK: - Resting island (board 02 · Dormant / Peek / Live activity, board 07 · Virtual notch / Paused)

/// The working pill's measurements, from the band it lives in: the camera housing on a notched Mac (32–38 pt tall,
/// 155–206 pt wide depending on model and scaling), the camera island's capsule grown 2 points upward (33 pt on the
/// 16-inch), or the menu bar on other displays. Everything scales with that height, so the pill reads the same on every
/// Mac and never grows past the band.
struct PillMetrics: Equatable {
	let height: CGFloat
	let isHardware: Bool
	/// The housing's width, or the camera island's capsule's.
	let notchWidth: CGFloat
	/// From a camera island, how far under the screen's top edge the pill floats (nil: flush with the top edge, from a
	/// notch or the menu bar).
	var islandTop: CGFloat?
	/// Room left on each side of the camera for what Apple's island shows beside it (an app's microphone capsule).
	var appleWing: CGFloat = 0

	var isCameraIsland: Bool { islandTop != nil }
	var mascot: CGFloat { min(28, max(18, (height * 0.72).rounded())) }
	var text: CGFloat { min(19, max(15, (height * 0.52).rounded())) }
	var dot: CGFloat { height >= 34 ? 6 : 5 }
	var padding: CGFloat { (height * 0.38).rounded() }
	var corner: CGFloat { min(12, (height * 0.33).rounded()) }
	/// The concave flare where the pill meets the top of the screen (none for a capsule floating under it).
	var shoulder: CGFloat { isCameraIsland ? 0 : (height * 0.22).rounded() }
	/// Kept clear in the middle: the housing or the camera plus a little air (and Apple's capsule, while it's there), or
	/// a small gap on a display without one.
	var gap: CGFloat { isHardware ? notchWidth + 16 + 2 * appleWing : 20 }
	/// The longest a label may be. Beside a notch both wings grow with the longer one, so labels stay shorter there.
	var labelWidth: CGFloat { isHardware ? 170 : 220 }
	/// At rest the pill is the housing itself, shoulders included (or the camera's capsule), and nothing of Zen's shows
	/// beside it: its hidden content is laid out wider and overflows. Until 6 December it took that content's width,
	/// and the black reached about 60 points past each side of the notch into the menu bar.
	var restInnerWidth: CGFloat { isHardware ? max(0, notchWidth - 2 * shoulder) : 0 }
	/// Open, at least Zen and its dot either side of the gap.
	var openMinWidth: CGFloat { gap + 2 * (mascot + 6 + dot) + 2 * padding }

	static func of(geometry: NotchGeometry) -> PillMetrics {
		if let island = geometry.island {
			return PillMetrics(
				height: island.compactHeight, isHardware: true, notchWidth: geometry.rect.width,
				islandTop: island.compactTop)
		}
		return PillMetrics(
			height: geometry.isHardware ? geometry.rect.height : max(24, geometry.rect.height),
			isHardware: geometry.isHardware, notchWidth: geometry.rect.width)
	}

	/// The pill's width with a label of `label` points on the right (Zen and its dot on the left).
	func width(label: CGFloat) -> CGFloat {
		let left = mascot + 6 + dot
		let wing = max(left, min(label, labelWidth + 8 + 18))
		return 2 * wing + gap + 2 * padding
	}
}

/// What the notch shows while nothing else is going on.
private struct RestingIslandView: View {
	@ObservedObject var state: IslandState
	@ObservedObject var model: RestingModel
	@State private var isOverStop = false

	var body: some View {
		let content = label
		let isOpen = model.isHovering || model.isDockTarget || model.isPeeking || content != nil
		let m = model.metrics
		// Two equal wings either side of the housing, so the pill stays centred on the notch and nothing (however
		// long the right-hand label) ever slides behind it.
		NotchWings(gap: m.gap) {
			HStack(spacing: 6) {
				ZenMascotView(mood: mood, isAnimating: isOpen).frame(width: m.mascot, height: m.mascot)
				EngineDot(color: state.engine.color, size: m.dot)
			}
			.opacity(isOpen ? 1 : 0)
			Group {
				if model.isDockTarget {
					PixelText("Drop to dock", size: m.text - 1, color: ZenColor.sky, tracking: 0.06)
				} else if let content {
					content
				} else if model.isHovering {
					PixelText(
						model.isHardware ? "Click me" : "Hold \(model.talkKey)", size: m.text - 1,
						color: ZenColor.dialDim,
						tracking: 0.06)
				}
			}
			.opacity(isOpen ? 1 : 0)
		}
		.padding(.horizontal, m.padding)
		.frame(height: m.height)
		.frame(width: isOpen ? nil : m.restInnerWidth)
		.frame(minWidth: isOpen ? m.openMinWidth : nil)
		.fixedSize()
		// Flush with the top of the screen and flaring into it (the shoulders), like the camera housing itself.
		.padding(.horizontal, m.shoulder)
		.background(RestingOutline(metrics: m, isOpen: isOpen, isGlowing: state.isActingOnScreen))
		.animation(NotchMotion.isReduced ? nil : .spring(response: 0.42, dampingFraction: 0.82), value: isOpen)
		.animation(NotchMotion.isReduced ? nil : .spring(response: 0.42, dampingFraction: 0.82), value: m.gap)
		.animation(NotchMotion.isReduced ? nil : .easeOut(duration: 0.2), value: state.runningTasks)
		.animation(NotchMotion.isReduced ? nil : .easeOut(duration: 0.2), value: state.isActingOnScreen)
		.contentShape(Rectangle())
		.onTapGesture {
			if !isOverStop { model.onTap() }
		}
		.gesture(
			DragGesture(minimumDistance: 6, coordinateSpace: .global)
				.onChanged { drag in
					// Pulled down well clear of the notch: Zen drops out where the pointer is.
					guard !isOverStop, !model.hasDraggedOut, drag.translation.height > 34 else { return }
					model.hasDraggedOut = true
					model.onDragOut(NSEvent.mouseLocation)
				}
				.onEnded { drag in
					if !isOverStop, !model.hasDraggedOut, drag.translation.height < 8 { model.onTap() }
					model.hasDraggedOut = false
				}
		)
		.background(
			GeometryReader { g in Color.clear.preference(key: RestingFrameKey.self, value: g.frame(in: .global)) }
		)
		// From a camera island it floats under the top edge, around the camera.
		.padding(.top, m.islandTop ?? 0)
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
		.environment(\.colorScheme, .dark)
	}

	private var mood: ZenMood {
		if model.isDockTarget { return .happy }
		if state.pausedUntil != nil { return .sleep }
		if state.isActingOnScreen { return .work }
		if state.backgroundWork == "Thinking" { return .think }
		if state.backgroundWork != nil || !state.runningTasks.isEmpty { return .work }
		return (model.isHovering || model.isPeeking) ? .awake : .sleep
	}

	/// The right side: paused, live screen work with inline Stop, background work, walkthrough, or running tasks.
	private var label: AnyView? {
		let m = model.metrics
		if let until = state.pausedUntil {
			return AnyView(
				TimelineView(.everyMinute) { _ in
					PixelText(
						"Paused · \(MenuRest.minutesLeft(until: until)) min", size: m.text - 1, color: ZenColor.dialDim,
						tracking: 0.06)
				})
		}
		if state.isActingOnScreen {
			return AnyView(
				HStack(spacing: 6) {
					PixelText(state.screenWorkLabel, size: m.text, color: ZenColor.dial, isUppercased: false)
						.lineLimit(1).truncationMode(.tail)
						.frame(maxWidth: max(80, m.labelWidth - 26), alignment: .trailing)
					WorkingDots()
					RestingStopButton(onHoverChange: { isOverStop = $0 }) { state.stopScreenWork() }
				})
		}
		if let work = state.backgroundWork {
			return AnyView(
				HStack(spacing: 8) {
					PixelText(work, size: m.text, color: ZenColor.dialDim, isUppercased: false)
						.lineLimit(1).truncationMode(.tail).frame(maxWidth: m.labelWidth, alignment: .trailing)
					WorkingDots()
				})
		}
		if let walk = state.restingWalkthrough {
			let line = walk.status.isFinished ? walk.headline : walk.canContinue ? "Paused" : walk.instruction
			return AnyView(
				HStack(spacing: 6) {
					PixelText(line, size: m.text, isUppercased: false).lineLimit(1).truncationMode(.tail)
						.frame(maxWidth: m.labelWidth - 30, alignment: .trailing)
					if !walk.status.isFinished {
						PixelText("· \(walk.stepIndex)/\(walk.stepTotal)", size: m.text, color: Color(hex: 0x8FD8FF))
					}
				})
		}
		let running = state.runningTasks
		if running.count == 1, let task = running.first {
			return AnyView(
				HStack(spacing: 6) {
					PixelText(task.name, size: m.text, isUppercased: false).lineLimit(1).truncationMode(.tail)
						.frame(maxWidth: m.labelWidth - 30, alignment: .trailing)
					PixelText(task.steps > 0 ? "· \(task.steps)" : "", size: m.text, color: Color(hex: 0x8FD8FF))
					WorkingDots()
				})
		}
		if running.count > 1 {
			return AnyView(
				HStack(spacing: 8) {
					PixelText("\(running.count) tasks", size: m.text, tracking: 0.08)
					WorkingDots()
				})
		}
		return nil
	}
}

/// Compact inline Stop (■) button in the resting notch strip while Zen acts on your screen (N1).
private struct RestingStopButton: View {
	let onHoverChange: (Bool) -> Void
	let action: () -> Void
	@State private var isHovering = false

	var body: some View {
		Button(action: action) {
			RoundedRectangle(cornerRadius: 1.5).fill(ZenColor.dial).frame(width: 7, height: 7)
				.frame(width: 20, height: 20)
				.background(Circle().fill(isHovering ? ZenColor.borderStrong : ZenColor.buttonDark))
				.contentShape(Circle())
		}
		.buttonStyle(.plain)
		.onHover { hovering in
			isHovering = hovering
			onHoverChange(hovering)
		}
		.onDisappear {
			isHovering = false
			onHoverChange(false)
		}
		.help("Stop (Esc)")
		.accessibilityLabel("Stop")
	}
}

/// The resting pill's black. From a notch it's the notch's own outline, flaring into the top of the screen. From a camera
/// island it's a capsule around the camera, as Apple's island grows to show something beside it, and nothing at rest:
/// macOS draws the camera's own capsule there, in a window above Zen's.
private struct RestingOutline: View {
	let metrics: PillMetrics
	let isOpen: Bool
	var isGlowing = false

	var body: some View {
		Group {
			if metrics.isCameraIsland {
				Capsule(style: .continuous).fill(ZenColor.island).opacity(isOpen ? 1 : 0)
			} else {
				NotchShape(shoulder: metrics.shoulder, bottomRadius: metrics.corner).fill(ZenColor.island)
					.opacity(isOpen || metrics.isHardware ? 1 : 0)
			}
		}
		// Lifted off the page while it shows something; the bare camera housing casts none.
		.shadow(color: .black.opacity(isOpen ? 0.3 : 0), radius: 1.5, x: 0, y: 1)
		.shadow(color: .black.opacity(isOpen ? 0.42 : 0), radius: 9, x: 0, y: 4)
		.shadow(color: ZenColor.sky.opacity(isOpen && isGlowing ? 0.28 : 0), radius: 10, x: 0, y: 3)
	}
}

/// Three pixels in Zen's colours lighting up in turn: Zen is working on something.
struct WorkingDots: View {
	private static let colors = [ZenColor.sky, ZenColor.lilac, ZenColor.blush]
	@State private var isOnScreen = true

	var body: some View {
		TimelineView(
			.animation(
				minimumInterval: 1.0 / 12,
				paused: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !isOnScreen)
		) {
			context in
			let t = context.date.timeIntervalSinceReferenceDate
			HStack(spacing: 3) {
				ForEach(0..<3, id: \.self) { i in
					let phase = (t * 2.2 - Double(i) * 0.33).truncatingRemainder(dividingBy: 1)
					Rectangle().fill(Self.colors[i]).frame(width: 4, height: 4)
						.opacity(0.35 + 0.65 * max(0, sin(phase * .pi)))
						.offset(y: -2 * max(0, sin(phase * .pi)))
				}
			}
			.frame(height: 10)
		}
		.readsOnScreen($isOnScreen)
		.accessibilityLabel("Working")
	}
}

/// Lays out [left, right] as two wings of equal width around a fixed gap (the notch). Each wing is as wide as the
/// wider of the two, so the gap stays exactly centred: the left content hugs the left edge, the right the right.
struct NotchWings: Layout {
	let gap: CGFloat

	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
		let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
		let wing = sizes.map(\.width).max() ?? 0
		return CGSize(width: 2 * wing + gap, height: sizes.map(\.height).max() ?? 0)
	}

	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		guard subviews.count == 2 else { return }
		let wing = (bounds.width - gap) / 2
		let left = subviews[0].sizeThatFits(.unspecified)
		let right = subviews[1].sizeThatFits(.unspecified)
		subviews[0].place(
			at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
			proposal: ProposedViewSize(width: min(left.width, wing), height: left.height))
		subviews[1].place(
			at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
			proposal: ProposedViewSize(width: min(right.width, wing), height: right.height))
	}

	/// Where the content of each wing may go, given the pill's width: everything outside the centred gap.
	static func gapRange(width: CGFloat, gap: CGFloat) -> ClosedRange<CGFloat> {
		let wing = (width - gap) / 2
		return wing...(wing + gap)
	}
}

/// A column never taller than `maxHeight`: what doesn't fit comes off the children that scroll (`givesHeight`). The
/// composer is at the bottom of it; with tasks, a long reply and a question up at once, it was below the screen's edge.
struct ScreenColumn: Layout {
	let maxHeight: CGFloat
	/// A child that gives is left at least this.
	static let least: CGFloat = 72

	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
		let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
		return CGSize(width: width, height: heights(width: width, subviews: subviews).reduce(0, +))
	}

	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		var y = bounds.minY
		for (subview, height) in zip(subviews, heights(width: bounds.width, subviews: subviews)) {
			subview.place(
				at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
				proposal: ProposedViewSize(width: bounds.width, height: height))
			y += height
		}
	}

	private func heights(width: CGFloat, subviews: Subviews) -> [CGFloat] {
		let ideal = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
		return Self.fitted(ideal: ideal, gives: subviews.map { $0[GivesHeight.self] }, maxHeight: maxHeight)
	}

	/// The children's heights once those that give have made room.
	static func fitted(ideal: [CGFloat], gives: [Bool], maxHeight: CGFloat) -> [CGFloat] {
		var heights = ideal
		var over = ideal.reduce(0, +) - maxHeight
		for i in heights.indices where gives[i] && over > 0 {
			let given = min(over, max(0, heights[i] - least))
			heights[i] -= given
			over -= given
		}
		return heights
	}
}

private struct GivesHeight: LayoutValueKey {
	static let defaultValue = false
}

extension View {
	/// In a `ScreenColumn` that would be too tall, this scrolls instead.
	fileprivate func givesHeight() -> some View { layoutValue(key: GivesHeight.self, value: true) }
}

private struct ExpandedSizeKey: PreferenceKey {
	static var defaultValue: CGSize = .zero
	static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
		let next = nextValue()
		value = CGSize(width: max(value.width, next.width), height: max(value.height, next.height))
	}
}

private struct RestingFrameKey: PreferenceKey {
	static var defaultValue: CGRect = .zero
	static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = value.mergingFrame(nextValue()) }
}

private final class RestingModel: ObservableObject {
	@Published var isHovering = false
	/// Desktop Zen is dragged over the top dock zone: opens the pill as a drop target.
	@Published var isDockTarget = false
	/// Brief opt-in dormant eye-peek from the notch (`config.isNotchPeekEnabled`).
	@Published var isPeeking = false
	/// Click: pull the island down. Drag down out of the notch: Zen comes out onto the desktop (board 08 · P1).
	var onTap: () -> Void = {}
	var onDragOut: (CGPoint) -> Void = { _ in }
	/// A drag that has already let Zen out (it fires once per drag).
	var hasDraggedOut = false
	@Published var notchWidth: CGFloat = 186
	@Published var height: CGFloat = 32
	@Published var isHardware = true
	/// From a camera island: how far under the top edge the pill floats, and the room kept for Apple's capsule.
	@Published var islandTop: CGFloat?
	@Published var appleWing: CGFloat = 0

	var metrics: PillMetrics {
		PillMetrics(
			height: height, isHardware: isHardware, notchWidth: notchWidth, islandTop: islandTop,
			appleWing: islandTop == nil ? 0 : appleWing)
	}
	@Published var talkKey = "fn"
}

// MARK: - Expanded view (board 03 · "Pull Zen down to talk")

struct IslandActions {
	var send: (String) -> Void = { _ in }
	var setEngine: (EngineID) -> Void = { _ in }
	var popOut: () -> Void = {}
	/// Zen is out on the desktop: send it back up into the notch.
	var goHome: () -> Void = {}
	var close: () -> Void = {}
	var messageTask: (String, String) -> Void = { _, _ in }
	/// Dragging the floating card (beside the desktop Zen) by its top bar.
	var moveChanged: () -> Void = {}
	var moveEnded: () -> Void = {}
	var stopTask: (String) -> Void = { _ in }
	/// A cut-off task's Continue (it picks up where it stopped) and Discard (it's put away).
	var continueTask: (String) -> Void = { _ in }
	var discardTask: (String) -> Void = { _ in }
	/// Open and Done on a task that waits for you (FOUNDATION-PLAN §6).
	var openYourTurn: (String) -> Void = { _ in }
	var finishYourTurn: (String) -> Void = { _ in }
	var talkKey: () -> String = { "fn" }
}

/// The expanded island's outline and how it comes and goes. From the notch it's the notch's own outline (flaring
/// into the top of the screen) and it pours out of the camera housing; from a camera island it's a card with Apple's
/// rounded corners that grows out of the camera; beside the desktop Zen it's a rounded card that pops out of Zen's side.
private struct ExpandedChrome: ViewModifier {
	@ObservedObject var state: IslandState
	static let shoulder: CGFloat = 14
	/// From a camera island, all four corners (Apple's open island has 32-point ones).
	static let islandRadius: CGFloat = 30

	func body(content: Content) -> some View {
		if state.isFloating {
			content
				.background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(ZenColor.island))
				.scaleEffect(state.isShown ? 1 : 0.94)
				.opacity(state.isShown ? 1 : 0)
				.blur(radius: state.isShown ? 0 : 3)
				.animation(state.isShown ? NotchMotion.open : NotchMotion.close, value: state.isShown)
		} else if let island = state.cameraIsland {
			let shape = RoundedRectangle(cornerRadius: Self.islandRadius, style: .continuous)
			content
				.background(shape.fill(ZenColor.island))
				.clipShape(shape)
				.modifier(IslandReveal(isShown: state.isShown, island: island, radius: Self.islandRadius))
				.animation(state.isShown ? NotchMotion.open : NotchMotion.close, value: state.isShown)
		} else {
			content
				.notchBackground(ZenColor.island, shoulder: Self.shoulder, bottomRadius: 30)
				.modifier(
					NotchReveal(
						isShown: state.isShown,
						collapsed: CGSize(
							width: state.notchWidth + 2 * Self.shoulder, height: max(state.notchInset, 24)),
						shoulder: Self.shoulder, bottomRadius: 30, isOverHardware: state.isHardwareNotch)
				)
				.animation(state.isShown ? NotchMotion.open : NotchMotion.close, value: state.isShown)
		}
	}
}

/// Which face Zen wears in the expanded card's header: live inline voice activity first, then pause/background work.
enum ExpandedMood {
	@MainActor static func resolve(state: IslandState, hud: HUDModel?) -> ZenMood {
		if let hud, hud.isInline, hud.isVisible {
			return ZenFace.mood(for: hud)
		}
		if state.pausedUntil != nil { return .sleep }
		if state.isActingOnScreen { return .work }
		if state.backgroundWork == "Thinking" { return .think }
		if state.backgroundWork != nil || !state.runningTasks.isEmpty { return .work }
		return .awake
	}
}

private struct ExpandedVoiceFace: View {
	@ObservedObject var state: IslandState
	@ObservedObject var hud: HUDModel

	var body: some View {
		ZenMascotView(
			mood: ExpandedMood.resolve(state: state, hud: hud),
			level: hud.phase == .speaking ? hud.outputLevel : hud.inputLevel,
			isAnimating: state.isShown,
			squashTrigger: hud.mascotPop)
	}
}

struct ExpandedIslandView: View {
	@ObservedObject var state: IslandState
	let actions: IslandActions
	/// The voice bar's model: while this card is open, what Zen has to say (listening, a mic warning, a question)
	/// shows here above the composer instead of in a second window.
	var hud: HUDModel?
	@State private var text = ""
	@FocusState private var isFocused: Bool
	private static let bottomPadding: CGFloat = 22

	/// The task opened from its card (board 09 · Task detail); messages go to it while it's open.
	private var openTask: IslandState.Task? { state.openTaskID.flatMap { id in state.tasks.first { $0.id == id } } }

	var body: some View {
		ScreenColumn(maxHeight: state.maxHeight - Self.bottomPadding) {
			Color.clear.frame(height: state.notchInset)  // nothing behind the camera housing
			topBar
			if let task = openTask {
				TaskDetail(
					task: task, engine: state.engine, back: { state.openTaskID = nil }, message: { isFocused = true },
					stop: {
						actions.stopTask(task.id)
					},
					continueTask: { actions.continueTask(task.id) },
					discard: {
						state.openTaskID = nil
						actions.discardTask(task.id)
					},
					openYourTurn: { actions.openYourTurn(task.id) },
					finishYourTurn: { actions.finishYourTurn(task.id) }
				)
				.padding(.top, 6).padding(.bottom, 18)
				.givesHeight()
			} else {
				if let walk = state.walkthrough {
					WalkthroughCardView(state: walk, actions: state.walkthroughActions).padding(.top, 6)
				}
				if !state.tasks.isEmpty { tasks }
				thread.givesHeight()
			}
			if let hud { HUDInlineView(model: hud) }
			composer
		}
		.padding(.horizontal, 22).padding(.bottom, Self.bottomPadding)
		.frame(width: 600)
		.modifier(ExpandedChrome(state: state))
		.environment(\.colorScheme, .dark)
		.onAppear { isFocused = true }
		.onExitCommand { actions.close() }
	}

	private var topBar: some View {
		HStack(spacing: 12) {
			if state.isFloating {
				// Beside the desktop Zen, this card is moved by its top bar.
				Image(systemName: "line.3.horizontal").font(.system(size: 11, weight: .bold))
					.foregroundStyle(ZenColor.faint).help("Drag to move")
			}
			Group {
				if let hud {
					ExpandedVoiceFace(state: state, hud: hud)
				} else {
					ZenMascotView(mood: ExpandedMood.resolve(state: state, hud: nil), isAnimating: state.isShown)
				}
			}
			.frame(width: 52, height: 52)
			VStack(alignment: .leading, spacing: 0) {
				PixelText("Zen", size: 24, tracking: 0.08)
				PixelText(subtitle, size: 17, color: ZenColor.dialDim, isUppercased: false).lineLimit(1)
			}
			.layoutPriority(-1)
			Spacer()
			HStack(spacing: 0) {
				ForEach(EngineID.allCases) { engine in
					let isOn = state.engine == engine
					Button {
						actions.setEngine(engine)
					} label: {
						HStack(spacing: 6) {
							BrandLogo.engine(
								engine, size: 13,
								color: isOn
									? (engine == .claude ? BrandLogo.claudeBrandColor : ZenColor.dial) : ZenColor.muted)
							PixelText(engine.title, size: 19, color: isOn ? ZenColor.dial : ZenColor.muted)
								.fixedSize()  // engine names never truncate ("CLAU…"); the subtitle gives way instead
						}
						.padding(.horizontal, 11).frame(height: 28)
						.background(RoundedRectangle(cornerRadius: 7).fill(isOn ? Color(hex: 0x2C2C29) : .clear))
						.contentShape(Rectangle())
					}
					.buttonStyle(.plain)
				}
			}
			.padding(3)
			.background(RoundedRectangle(cornerRadius: 10).fill(Color(hex: 0x1A1A1A)))
			IconChip(symbol: "chevron.up", help: "Fold away (Esc)", action: actions.close)
			// Zen already out on the desktop: offer the way back as an icon chip, not "Pop out" again.
			if state.isFloating {
				IconChip(
					symbol: "arrow.up.to.line", label: "Notch", help: "Send Zen back up into the notch",
					action: actions.goHome)
			} else {
				IconChip(
					symbol: "macwindow.on.rectangle", label: "Pop out", help: "Let Zen out onto the desktop",
					action: actions.popOut)
			}
		}
		.frame(height: 64)
		.contentShape(Rectangle())
		.gesture(
			DragGesture(minimumDistance: 3)
				.onChanged { _ in if state.isFloating { actions.moveChanged() } }
				.onEnded { _ in if state.isFloating { actions.moveEnded() } })
	}

	private var subtitle: String {
		let running = state.runningTasks.count
		if running > 0 { return "\(running) task\(running == 1 ? "" : "s") running" }
		return "Ready when you are"
	}

	private var tasks: some View {
		HStack(spacing: 8) {
			ForEach(state.shownTasks) { task in
				Button {
					state.openTaskID = task.id
				} label: {
					VStack(alignment: .leading, spacing: 8) {
						HStack {
							// The engine it runs on, as the header shows Zen's: Claude amber, ChatGPT mint.
							EngineDot(color: engineColor(task.engine), size: 6)
								.help("Runs on \(task.engineTitle)").accessibilityLabel("Runs on \(task.engineTitle)")
							PixelText(task.name, size: 20, isUppercased: false).lineLimit(1)
							Spacer()
							if task.isDone {
								PixelText(
									task.outcomeTitle, size: 18,
									color: task.isDoneWell ? ZenColor.mint : ZenColor.warn)
							} else {
								PixelText("\(task.steps)", size: 18, color: Color(hex: 0x8FD8FF))
							}
						}
						SegmentedProgress(
							fraction: task.isDoneWell ? 1 : min(0.9, Double(task.steps) / 10 + 0.1), segments: 5,
							color: task.isDone ? (task.isDoneWell ? ZenColor.mint : ZenColor.warn) : nil, height: 6,
							spacing: 3)
						PixelText(task.footnote(now: Date()), size: 17, color: ZenColor.dialDim, isUppercased: false)
					}
					.padding(.horizontal, 14).padding(.vertical, 12)
					.frame(maxWidth: .infinity, alignment: .leading)
					.background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(hex: 0x141414)))
					.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
			}
		}
		.padding(.top, 6).padding(.bottom, 14)
	}

	private var thread: some View {
		ScrollViewReader { proxy in
			ScrollView {
				VStack(alignment: .leading, spacing: 16) {
					if state.exchanges.isEmpty {
						VStack(spacing: 8) {
							ZenMascotView(mood: .happy).frame(width: 40, height: 40)
							PixelText("What can I do for you?", size: 21)
							FinePrint("Type below, or hold \(actions.talkKey()) and talk.")
						}
						.frame(maxWidth: .infinity).padding(.vertical, 24)
					} else if let first = state.exchanges.first {
						PixelText(
							"Today · \(Format.time(date: first.date))", size: 16, color: UI.sectionLabel, tracking: 0.1
						)
						.frame(maxWidth: .infinity)
					}
					ForEach(state.exchanges) { exchange in
						if !exchange.prompt.isEmpty {
							HStack {
								Spacer(minLength: 60)
								Text(PixelText.drawable(exchange.prompt)).font(ZenFont.pixel(21)).foregroundStyle(
									ZenColor.dial
								)
								.padding(.horizontal, 14).padding(.vertical, 10)
								.background(
									UnevenRoundedRectangle(
										cornerRadii: .init(
											topLeading: 14, bottomLeading: 14, bottomTrailing: 4, topTrailing: 14)
									)
									.fill(ZenColor.buttonDark)
								)
								.frame(maxWidth: 400, alignment: .trailing)
							}
						}
						if !exchange.steps.isEmpty {
							// Stopped, or folded into the request after it: neither still at it nor answered.
							let isWorking = exchange.reply == nil && exchange.seq == state.workingSeq
							HStack(spacing: 10) {
								Image(
									systemName: exchange.reply != nil
										? "checkmark" : isWorking ? "ellipsis" : "minus"
								)
								.font(.system(size: 10, weight: .bold))
								.foregroundStyle(
									exchange.reply != nil ? ZenColor.mint : isWorking ? ZenColor.sky : ZenColor.faint
								)
								.frame(width: 20)
								PixelText(
									exchange.steps.suffix(3).joined(separator: " · "), size: 18,
									color: ZenColor.dialDim,
									isUppercased: false
								)
								.lineLimit(1)
							}
						}
						if let reply = exchange.reply {
							HStack(alignment: .top, spacing: 10) {
								ZenMascotView(mood: .awake, isAnimating: false).frame(width: 28, height: 28)
								Text(ReplyFormat.card(text: reply)).font(ZenFont.pixel(21)).foregroundStyle(
									ZenColor.dial
								)
								.frame(maxWidth: 470, alignment: .leading)
								.textSelection(.enabled)
							}
						}
					}
					Color.clear.frame(height: 1).id("end")
				}
				.padding(.vertical, 16)
			}
			.frame(maxHeight: 380)
			.overlay(alignment: .top) { Rectangle().fill(Color(hex: 0x222222)).frame(height: 1) }
			.onAppear { proxy.scrollTo("end", anchor: .bottom) }
			.onChange(of: state.exchanges) { _ in withAnimation { proxy.scrollTo("end", anchor: .bottom) } }
		}
		.padding(.bottom, 18)
	}

	private var composer: some View {
		HStack(spacing: 10) {
			Image(systemName: "plus").font(.system(size: 13, weight: .bold)).foregroundStyle(ZenColor.muted)
			TextField(PixelText.drawable(placeholder), text: $text)
				.textFieldStyle(.plain).font(ZenFont.pixel(21)).foregroundStyle(ZenColor.dial)
				.focused($isFocused)
				.onSubmit(send)
			if text.isEmpty {
				HStack(spacing: 5) {
					Image(systemName: "mic.fill").font(.system(size: 10, weight: .semibold)).foregroundStyle(
						ZenColor.sky)
					KeyCap(label: actions.talkKey())
				}
				.help("Hold \(actions.talkKey()) anywhere to talk")
			}
			Button(action: send) {
				Image(systemName: "arrow.up").font(.system(size: 13, weight: .heavy)).foregroundStyle(ZenColor.ink)
					.frame(width: 36, height: 36)
					.background(
						RoundedRectangle(cornerRadius: 10).fill(text.isEmpty ? ZenColor.dialDim : ZenColor.dial))
			}
			.buttonStyle(.plain).accessibilityLabel("Send")
		}
		.padding(.leading, 16).padding(.trailing, 8)
		.frame(height: 52)
		.background(
			RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(hex: 0x141414))
				.overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(ZenColor.recessLine)))
	}

	private var placeholder: String {
		guard let task = openTask else { return "Ask Zen anything…" }
		if (task.isCutOff && task.canContinue) || task.isPaused { return "Tell \(task.name) how to carry on…" }
		return task.isDone ? "Pick up \(task.name) again…" : "Message \(task.name)…"
	}

	private func send() {
		let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !message.isEmpty else { return }
		text = ""
		// A finished one too, as in the Threads window: it's picked up again. It used to go to the conversation instead.
		if let task = openTask {
			actions.messageTask(task.id, message)
		} else {
			actions.send(message)
		}
	}
}

/// The dot for the engine a task runs on (grey for one this build doesn't know).
private func engineColor(_ engine: String) -> Color { EngineID(rawValue: engine)?.color ?? ZenColor.dialDim }

/// Board 09 · Task detail: the task's plan so far, with Message task and Stop; a cut-off one says how far it got,
/// with Continue and Discard (Discard alone, and how to carry it on, when it ran on the other engine).
private struct TaskDetail: View {
	let task: IslandState.Task
	/// The engine Zen runs on now: a task carries on only on the one it ran on.
	let engine: EngineID
	let back: () -> Void
	let message: () -> Void
	let stop: () -> Void
	let continueTask: () -> Void
	let discard: () -> Void
	let openYourTurn: () -> Void
	let finishYourTurn: () -> Void

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			HStack(spacing: 10) {
				Button(action: back) {
					Image(systemName: "chevron.left").font(.system(size: 11, weight: .bold)).foregroundStyle(
						ZenColor.dial
					)
					.frame(width: 26, height: 26).background(
						RoundedRectangle(cornerRadius: 7).fill(Color(hex: 0x1A1A1A)))
				}
				.buttonStyle(.plain).help("All tasks").accessibilityLabel("All tasks")
				PixelText(task.name, size: 22, tracking: 0.04).lineLimit(1)
				HStack(spacing: 5) {
					EngineDot(color: engineColor(task.engine), size: 6)
					PixelText(task.engineTitle, size: 16, color: ZenColor.dialDim).fixedSize()
				}
				.accessibilityElement(children: .combine).help("Runs on \(task.engineTitle)")
				Spacer()
				if let end = task.finishedAt, task.isDone {
					PixelText(
						"\(task.outcomeTitle) · \(time(until: end))", size: 18,
						color: task.isDoneWell ? ZenColor.mint : ZenColor.warn)
				} else {
					TimelineView(.periodic(from: task.startedAt, by: 1)) { context in
						PixelText(
							"\(task.steps) · \(time(until: context.date))", size: 18, color: Color(hex: 0x8FD8FF))
					}
				}
			}
			// A long result scrolls: it pushed the composer off the screen.
			ScrollView {
				steps.padding(.horizontal, 14).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
			}
			.frame(maxHeight: 400)
			.background(ZenColor.recess)
			.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
			if !task.isDone, let wait = task.yourTurn {
				// Your turn: what it needs, where you do it, and Done once you have (or Stop).
				VStack(alignment: .leading, spacing: 6) {
					PixelText("Your turn", size: 16, color: ZenColor.amber, tracking: 0.1)
					Text(PixelText.drawable(wait.what)).font(ZenFont.pixel(20)).foregroundStyle(ZenColor.dial)
						.fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
				}
				.frame(maxWidth: .infinity, alignment: .leading)
				HStack(spacing: 8) {
					if let destination = wait.destination {
						Button(action: openYourTurn) {
							Label(destination.title, systemImage: "arrow.up.forward.square")
						}
						.buttonStyle(.zen(.secondary, wide: true))
					}
					Button(action: finishYourTurn) { Label("Done", systemImage: "checkmark") }
						.buttonStyle(.zen(.primary, wide: true))
					Button(action: stop) { Label("Stop", systemImage: "stop.fill") }
						.buttonStyle(.zen(.danger, wide: true))
				}
			} else if task.isPaused {
				// You took the mouse back: Continue gives it the screen again.
				HStack(spacing: 8) {
					if task.engine == engine.rawValue {
						Button(action: continueTask) { Label("Continue", systemImage: "play.fill") }
							.buttonStyle(.zen(.primary, wide: true))
					}
					Button(action: stop) { Label("Stop", systemImage: "stop.fill") }
						.buttonStyle(.zen(.danger, wide: true))
				}
				if task.engine != engine.rawValue {
					FinePrint("It ran on \(task.engineTitle): switch to \(task.engineTitle) to carry it on.")
				}
			} else if !task.isDone {
				HStack(spacing: 8) {
					Button(action: message) { Label("Message", systemImage: "bubble.left.fill") }
						.buttonStyle(.zen(.secondary, wide: true))
					Button(action: stop) { Label("Stop", systemImage: "stop.fill") }
						.buttonStyle(.zen(.danger, wide: true))
				}
			} else if task.isCutOff, task.canContinue {
				if task.engine == engine.rawValue {
					HStack(spacing: 8) {
						Button(action: continueTask) { Label("Continue", systemImage: "play.fill") }
							.buttonStyle(.zen(.primary, wide: true))
						Button(action: discard) { Label("Discard", systemImage: "trash") }
							.buttonStyle(.zen(.secondary, wide: true))
					}
				} else {
					FinePrint("It ran on \(task.engineTitle): switch to \(task.engineTitle) to carry it on.")
					Button(action: discard) { Label("Discard", systemImage: "trash") }
						.buttonStyle(.zen(.secondary, wide: true))
				}
			}
		}
	}

	private func time(until end: Date) -> String {
		let seconds = max(0, Int(end.timeIntervalSince(task.startedAt)))
		return "\(seconds / 60):\(String(format: "%02d", seconds % 60))"
	}

	private var steps: some View {
		VStack(alignment: .leading, spacing: 0) {
			if task.labels.isEmpty, !task.isDone {
				PixelText("Getting started…", size: 18, color: ZenColor.dialDim).padding(.vertical, 8)
			}
			ForEach(Array(task.labels.suffix(8).enumerated()), id: \.offset) { index, label in
				let isCurrent = !task.isDone && index == task.labels.suffix(8).count - 1
				HStack(spacing: 12) {
					Image(systemName: isCurrent ? "chevron.right" : "checkmark")
						.font(.system(size: 10, weight: .bold))
						.foregroundStyle(isCurrent ? ZenColor.sky : ZenColor.mint)
						.frame(width: 14)
					PixelText(label, size: 18, color: isCurrent ? ZenColor.dial : ZenColor.dialDim).lineLimit(1)
				}
				.frame(height: 32)
			}
			if task.isCutOff, task.canContinue {
				// Where Zen's brain stopped: the step after these may or may not have happened.
				HStack(spacing: 12) {
					Image(systemName: "exclamationmark.circle").font(.system(size: 10, weight: .bold))
						.foregroundStyle(ZenColor.warn).frame(width: 14)
					PixelText(task.cutOffTitle, size: 18, color: ZenColor.warn).lineLimit(1)
				}
				.frame(height: 32)
			} else if let result = task.result, task.isDone {
				Text(ReplyFormat.card(text: result)).font(ZenFont.pixel(19)).foregroundStyle(ZenColor.dial)
					.padding(.vertical, 8).textSelection(.enabled)
			} else if task.labels.isEmpty, task.isDone {
				PixelText(task.outcomeTitle, size: 18, color: ZenColor.dialDim).padding(.vertical, 8)
			}
		}
	}
}

private struct IconChip: View {
	let symbol: String
	var label: String? = nil
	let help: String
	let action: () -> Void
	@State private var isHovering = false

	var body: some View {
		Button(action: action) {
			Image(systemName: symbol).font(.system(size: 12, weight: .bold))
				.foregroundStyle(isHovering ? ZenColor.sky : ZenColor.dial)
				.frame(width: 34, height: 34)
				.background(
					RoundedRectangle(cornerRadius: 10, style: .continuous)
						.fill(isHovering ? Color(hex: 0x242424) : Color(hex: 0x1A1A1A))
				)
				.overlay(
					RoundedRectangle(cornerRadius: 10, style: .continuous)
						.strokeBorder(Color.white.opacity(isHovering ? 0.14 : 0.05), lineWidth: 1)
				)
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.animation(.easeOut(duration: 0.1), value: isHovering)
		.help(help)
		.accessibilityLabel(label ?? help)
	}
}

private struct IslandChipStyle: ButtonStyle {
	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.font(ZenFont.pixel(18)).textCase(.uppercase).foregroundStyle(ZenColor.dial)
			.padding(.horizontal, 10).frame(height: 34)
			.background(
				RoundedRectangle(cornerRadius: 10).fill(Color(hex: configuration.isPressed ? 0x2C2C2C : 0x1A1A1A)))
	}
}

// MARK: - Panels

/// A notch panel that can take the keyboard (for the composer).
private final class KeyPanel: NSPanel {
	override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
	override var canBecomeKey: Bool { true }
	override var canBecomeMain: Bool { false }
}

/// Pure eligibility and timing rules for the opt-in dormant notch eye-peek (`config.isNotchPeekEnabled`).
enum NotchPeekSchedule {
	static let minInterval: TimeInterval = 50
	static let maxInterval: TimeInterval = 95
	static let peekDuration: TimeInterval = 1.8

	static func canPeek(
		isEnabled: Bool, isHardware: Bool, isIdle: Bool, isPaused: Bool, isPetOut: Bool, isReducedMotion: Bool
	) -> Bool {
		isEnabled && isHardware && isIdle && !isPaused && !isPetOut && !isReducedMotion
	}

	static func nextDelay(randomUnit: Double) -> TimeInterval {
		let clamped = max(0, min(1, randomUnit))
		return minInterval + clamped * (maxInterval - minInterval)
	}
}

/// The notch while nothing else is showing, and the expanded island you pull down from it.
@MainActor final class NotchIsland: NSObject, NSWindowDelegate {
	let state = IslandState.shared
	var actions = IslandActions()
	/// Right-clicking the notch opens the same menu as the menu bar icon.
	var menu: () -> NSMenu? = { nil }
	/// Whether the big island (listening, replies…) is up: the resting pill steps aside.
	var isHUDVisible: () -> Bool = { false }
	/// The voice bar's model, drawn inside the expanded card while it's open (set before the first `expand`).
	var hudModel: HUDModel?
	/// The expanded card opened (true) or started folding (false).
	var onOpenChange: (Bool) -> Void = { _ in }

	private let resting = RestingModel()
	private let restingPanel: NotchPanel
	private var expandedPanel: KeyPanel?
	private var restingRect: CGRect = .zero
	private var tracker: Timer?
	private var config = Config()
	private var isStarted = false
	private var subscriptions: Set<AnyCancellable> = []
	private var clickMonitor: Any?
	private var peekTimer: DispatchWorkItem?
	private var peekEndWork: DispatchWorkItem?
	private var dockDisplay: CGDirectDisplayID?

	/// Highlights the resting notch pill while Desktop Zen is dragged into the top dock zone.
	func setDockTarget(_ screen: NSScreen?) {
		guard dockDisplay != screen?.displayID else { return }
		dockDisplay = screen?.displayID
		resting.isDockTarget = screen != nil
		if screen != nil { cancelPeek() }
		place()
		track()
	}

	static let canvas = NSSize(width: 760, height: 60)

	override init() {
		restingPanel = NotchPanel(
			contentRect: NSRect(origin: .zero, size: Self.canvas), styleMask: [.nonactivatingPanel, .borderless],
			backing: .buffered, defer: true)
		super.init()
		restingPanel.isFloatingPanel = true
		restingPanel.level = .notch
		restingPanel.backgroundColor = .clear
		restingPanel.isOpaque = false
		restingPanel.hasShadow = false
		restingPanel.ignoresMouseEvents = true
		restingPanel.hidesOnDeactivate = false
		restingPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
		let host = FirstClickHostingView(
			rootView: RestingIslandView(state: state, model: resting)
				.onPreferenceChange(RestingFrameKey.self) { [weak self] r in self?.restingRect = r })
		host.frame = NSRect(origin: .zero, size: Self.canvas)
		restingPanel.contentView = host
	}

	/// Dragged out of the notch: where the pointer let Zen out (screen coordinates).
	var onDragOut: (CGPoint) -> Void = { _ in }

	func start(config: Config) {
		resting.onTap = { [weak self] in MainActor.assumeIsolated { self?.expand() } }
		resting.onDragOut = { [weak self] point in MainActor.assumeIsolated { self?.onDragOut(point) } }
		touchTarget.onOpen = { [weak self] in MainActor.assumeIsolated { self?.expand() } }
		touchTarget.onDragOut = { [weak self] point in MainActor.assumeIsolated { self?.onDragOut(point) } }
		touchTarget.onMenu = { [weak self] in
			MainActor.assumeIsolated {
				if let menu = self?.menu() { menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }
			}
		}
		apply(config: config)
		guard !isStarted else { return }
		isStarted = true
		place()
		restingPanel.orderFrontRegardless()
		let tracker = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] tracker in
			MainActor.assumeIsolated {
				guard let self else { return tracker.invalidate() }
				self.track()
			}
		}
		RunLoop.main.add(tracker, forMode: .common)
		self.tracker = tracker
		NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
			.sink { [weak self] _ in MainActor.assumeIsolated { self?.place() } }
			.store(in: &subscriptions)
		NSWorkspace.shared.notificationCenter.publisher(
			for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
		)
		.receive(on: DispatchQueue.main)
		.sink { [weak self] _ in
			MainActor.assumeIsolated {
				if NotchMotion.isReduced { self?.cancelPeek() } else { self?.scheduleNextPeek() }
			}
		}
		.store(in: &subscriptions)
	}

	func apply(config: Config) {
		let old = self.config
		self.config = config
		if state.engine != config.engine { state.engine = config.engine }
		if resting.talkKey != config.dictation.talkLabel { resting.talkKey = config.dictation.talkLabel }
		// Only a change of display or size moves the island: Settings changes arrive many times a second (a slider).
		if isStarted, old.notchDisplay != config.notchDisplay { place() }
		if isStarted, old.isNotchPeekEnabled != config.isNotchPeekEnabled {
			if config.isNotchPeekEnabled { scheduleNextPeek() } else { cancelPeek() }
		}
	}

	private func cancelPeek() {
		peekTimer?.cancel()
		peekTimer = nil
		peekEndWork?.cancel()
		peekEndWork = nil
		if resting.isPeeking { resting.isPeeking = false }
	}

	private func scheduleNextPeek() {
		guard peekTimer == nil, peekEndWork == nil, config.isNotchPeekEnabled, resting.isHardware,
			!resting.isDockTarget, !NotchMotion.isReduced
		else { return }
		let delay = NotchPeekSchedule.nextDelay(randomUnit: Double.random(in: 0...1))
		let work = DispatchWorkItem { [weak self] in
			MainActor.assumeIsolated { self?.runPeek() }
		}
		peekTimer = work
		DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
	}

	private func runPeek() {
		peekTimer = nil
		let isWorking = state.backgroundWork != nil || state.isActingOnScreen || !state.runningTasks.isEmpty
		let isIdle =
			!isWorking && !isHUDVisible() && expandedPanel?.isVisible != true && !resting.isHovering
			&& !resting.isDockTarget && restingPanel.occlusionState.contains(.visible)
		guard
			NotchPeekSchedule.canPeek(
				isEnabled: config.isNotchPeekEnabled,
				isHardware: resting.isHardware,
				isIdle: isIdle,
				isPaused: state.pausedUntil != nil,
				isPetOut: petFrame() != nil,
				isReducedMotion: NotchMotion.isReduced)
		else {
			scheduleNextPeek()
			return
		}
		resting.isPeeking = true
		let end = DispatchWorkItem { [weak self] in
			MainActor.assumeIsolated {
				guard let self else { return }
				self.peekEndWork = nil
				self.resting.isPeeking = false
				self.scheduleNextPeek()
			}
		}
		peekEndWork = end
		DispatchQueue.main.asyncAfter(deadline: .now() + NotchPeekSchedule.peekDuration, execute: end)
	}

	// MARK: Resting

	/// The screen the island lives on (Settings → General → Display).
	private var screen: NSScreen? {
		switch config.notchDisplay {
		case .followPointer: return NotchGeometry.activeScreen()
		case .main: return NSScreen.screens.first
		case .builtIn: return NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first
		}
	}

	private func place() {
		let dockScreen = NSScreen.screens.first { $0.displayID == dockDisplay }
		if dockScreen == nil, dockDisplay != nil {
			dockDisplay = nil
			resting.isDockTarget = false
		}
		guard let screen = dockScreen ?? screen else {
			cancelPeek()
			return
		}
		let notch = NotchGeometry.of(screen: screen)
		let metrics = PillMetrics.of(geometry: notch)
		resting.notchWidth = metrics.notchWidth
		resting.height = metrics.height
		resting.isHardware = metrics.isHardware
		if resting.islandTop != metrics.islandTop { resting.islandTop = metrics.islandTop }
		takesTouch = CameraIsland.takesTouch(screen)
		restingPanel.setFrame(
			NSRect(
				x: notch.rect.midX - Self.canvas.width / 2, y: screen.frame.maxY - Self.canvas.height,
				width: Self.canvas.width, height: Self.canvas.height), display: true)
		// What Zen makes of each screen, once: the first thing to read on a Mac it hasn't been tried on.
		let line = CameraIsland.describe(screen: screen)
		if describedScreens.insert(line).inserted { Log.info(message: "island: \(line)") }
		AppleIslandStandIn.shared.place(
			pill: CameraIsland.simulation != nil && notch.kind == .cameraIsland ? notch.rect : nil)
		if metrics.isHardware { scheduleNextPeek() } else { cancelPeek() }
	}

	/// The screens described in the log so far.
	private var describedScreens: Set<String> = []
	/// Whether a finger can reach the pill on its screen (`IslandTouchTarget`).
	private var takesTouch = false
	private let touchTarget = IslandTouchTarget()
	/// When Apple's island was last looked at for an app's capsule beside the camera.
	private var appleCheckedAt = Date.distantPast

	/// Places the island again (the dev hook `cameraIsland` changed what the screens report).
	func replace() {
		appleCheckedAt = .distantPast
		place()
	}

	/// Hover to peek, click to expand, right-click for the menu. Clicks elsewhere pass straight through.
	private func track() {
		// The resting pill only ever lives inside a real notch, and steps aside while Zen is out on the desktop:
		// PixelZen never draws a notch of its own on screens that don't have one.
		// While Zen works (a request in the background, or tasks), its working pill shows at the top of the screen, with
		// the step and the animated dots. With nothing going on, nothing is drawn there: no pill of its own on screens
		// without a notch. While Zen is out on the desktop, the work shows beside it instead.
		let isWorking = state.backgroundWork != nil || state.isActingOnScreen || !state.runningTasks.isEmpty
		let isHidden =
			!resting.isDockTarget
			&& (isHUDVisible() || expandedPanel?.isVisible == true || petFrame() != nil
				|| (!resting.isHardware && !isWorking))
		// 15 times a second: only touch the window when something changed (each write costs the window server work).
		let alpha: CGFloat = isHidden ? 0 : 1
		if restingPanel.alphaValue != alpha { restingPanel.alphaValue = alpha }
		if !resting.isDockTarget, config.notchDisplay == .followPointer, let screen,
			!restingPanel.frame.intersects(screen.frame)
		{
			place()
		}
		if resting.isPeeking, isHidden || isWorking || state.pausedUntil != nil {
			cancelPeek()
			scheduleNextPeek()
		}
		guard !isHidden, !resting.isDockTarget, restingRect != .zero else {
			if resting.isHovering { resting.isHovering = false }
			if !restingPanel.ignoresMouseEvents { restingPanel.ignoresMouseEvents = true }
			if let monitor = clickMonitor {
				NSEvent.removeMonitor(monitor)
				clickMonitor = nil
			}
			touchTarget.show(over: nil)
			return
		}
		let f = restingPanel.frame
		let pill = NSRect(
			x: f.minX + restingRect.minX, y: f.maxY - restingRect.maxY, width: restingRect.width,
			height: restingRect.height)
		let rect = pill.insetBy(dx: -6, dy: -4)
		// Mid-drag (pulling Zen out), the pill keeps the mouse even once the pointer has left it.
		if NSEvent.pressedMouseButtons & 1 != 0, !restingPanel.ignoresMouseEvents { return }
		let inside = rect.contains(NSEvent.mouseLocation)
		if resting.isHovering != inside { resting.isHovering = inside }
		if inside, resting.isPeeking {
			cancelPeek()
			scheduleNextPeek()
		}
		if restingPanel.ignoresMouseEvents == inside { restingPanel.ignoresMouseEvents = !inside }
		let isShowing = inside || isWorking || state.pausedUntil != nil
		trackAppleIsland(isShowing: isShowing)
		touchTarget.show(over: takesTouch && isShowing ? pill : nil)
		if inside, clickMonitor == nil {
			// Right-click opens the menu; clicks and drags are the pill's own gestures.
			clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseUp]) { [weak self] event in
				guard let self, event.window === self.restingPanel else { return event }
				MainActor.assumeIsolated {
					if let menu = self.menu() { menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil) }
				}
				return nil
			}
		} else if !inside, let monitor = clickMonitor {
			NSEvent.removeMonitor(monitor)
			clickMonitor = nil
		}
	}

	/// From a camera island, while the pill shows something: whether Apple's island has an app's capsule beside the
	/// camera (an app has the microphone open), looked at every 2 seconds. The pill makes room for it.
	private func trackAppleIsland(isShowing: Bool) {
		guard resting.islandTop != nil, isShowing, Date().timeIntervalSince(appleCheckedAt) >= 2 else { return }
		appleCheckedAt = Date()
		let wing = CameraIsland.isAppleBusy() ? CameraIsland.appleWing : 0
		guard resting.appleWing != wing else { return }
		resting.appleWing = wing
		let line = wing > 0 ? "room for Apple's capsule beside the camera" : "Apple's capsule is gone"
		Log.info(message: "island: \(line)")
	}

	/// Dev hook `islandFrames`: where the island's windows are (screen coordinates), for Scripts/island-test.sh.
	func describeFrames() -> String {
		func text(_ rect: CGRect?) -> String {
			guard let r = rect else { return "none" }
			let values = [r.minX, r.minY, r.width, r.height].map { String(format: "%.1f", $0) }
			return "\(values[0]),\(values[1]) \(values[2])x\(values[3])"
		}
		let open = isExpanded ? expandedPanel?.frame : nil
		return
			"resting \(text(restingFrame)) · open \(text(open)) · touch \(text(touchTarget.frame)) · stand-in \(text(AppleIslandStandIn.shared.frame)) · gap \(String(format: "%.1f", resting.metrics.gap)) · screen \(text(screen?.frame)) · inset \(String(format: "%.1f", state.notchInset))"
	}

	/// The resting pill on screen (AppKit coordinates) while it shows, else nil.
	var restingFrame: CGRect? {
		guard restingPanel.isVisible, restingPanel.alphaValue > 0, restingRect != .zero else { return nil }
		let f = restingPanel.frame
		return NSRect(
			x: f.minX + restingRect.minX, y: f.maxY - restingRect.maxY, width: restingRect.width,
			height: restingRect.height)
	}

	// MARK: Expanded

	/// Open, or opening: not while it's on its way back in (a click then opens it again).
	var isExpanded: Bool { expandedPanel?.isVisible == true && closeWork == nil }

	func toggleExpanded() {
		if isExpanded { collapse() } else { expand() }
	}

	/// The desktop Zen's frame while it's out (nil when Zen is in the notch).
	var petFrame: () -> CGRect? = { nil }
	/// How far you've dragged the floating card from where it opens by itself (its top left corner: its height changes).
	private var floatingOffset = CGSize.zero
	private var floatingAuto = CGPoint.zero
	private var floatingDrag: (pointer: CGPoint, origin: CGPoint)?
	/// Where the floating card hangs from: where it opened, or where you dragged it.
	private var floatingTop: CGFloat = 0

	/// The bottom of a floating card: it hangs from `top`, moved up rather than past the bottom of its screen.
	static func floatingY(top: CGFloat, height: CGFloat, safe: CGRect) -> CGFloat {
		max(top - height, min(safe.minY, safe.maxY - height))
	}

	/// The part of a screen the floating card keeps to.
	private static func floatingArea(of screen: NSScreen) -> CGRect { screen.visibleFrame.insetBy(dx: 8, dy: 8) }

	private func moveFloating() {
		guard let panel = expandedPanel, state.isFloating else { return }
		let pointer = NSEvent.mouseLocation
		if floatingDrag == nil { floatingDrag = (pointer, panel.frame.origin) }
		guard let start = floatingDrag else { return }
		panel.setFrameOrigin(
			CGPoint(x: start.origin.x + pointer.x - start.pointer.x, y: start.origin.y + pointer.y - start.pointer.y))
	}

	private func endFloatingMove() {
		guard let panel = expandedPanel, floatingDrag != nil else { return }
		floatingDrag = nil
		floatingTop = panel.frame.maxY
		floatingOffset = CGSize(width: panel.frame.minX - floatingAuto.x, height: panel.frame.maxY - floatingAuto.y)
	}

	/// Opens the expanded island on one task's detail.
	func show(task id: String) {
		state.openTaskID = id
		expand()
	}

	/// No plan: Zen stays in the notch, and a click (or the shortcut, or the desktop Zen) shows the sign-in card
	/// rather than opening the conversation.
	var isOpeningBlocked: () -> Bool = { false }
	var onBlockedOpen: () -> Void = {}

	func expand() {
		if isOpeningBlocked() {
			Log.info(message: "island: open refused (no plan)")
			onBlockedOpen()
			return
		}
		Log.info(message: "island: open\(petFrame() != nil ? " beside Zen" : "")")
		let panel = expandedPanel ?? makeExpandedPanel()
		expandedPanel = panel
		closeWork?.cancel()
		closeWork = nil
		var size = NSSize(width: 600, height: expandedHeight)
		if let pet = petFrame(), let petScreen = NSScreen.screens.first(where: { $0.frame.intersects(pet) }) {
			// Zen is out: the conversation opens as a card beside it (where you last dragged it, if you did).
			state.isFloating = true
			state.cameraIsland = nil
			state.notchInset = 0
			let safe = Self.floatingArea(of: petScreen)
			state.maxHeight = safe.height
			size.height = min(size.height, safe.height)
			let x = pet.maxX + 8 + size.width <= safe.maxX ? pet.maxX + 8 : pet.minX - 8 - size.width
			var corner = CGPoint(x: x, y: min(safe.maxY, pet.maxY + size.height * 0.5))
			corner.x += floatingOffset.width
			corner.y += floatingOffset.height
			corner.x = min(max(corner.x, safe.minX), safe.maxX - size.width)
			corner.y = min(max(corner.y, safe.minY + size.height), safe.maxY)
			floatingAuto = CGPoint(x: corner.x - floatingOffset.width, y: corner.y - floatingOffset.height)
			floatingTop = corner.y
			panel.setFrame(
				NSRect(origin: CGPoint(x: corner.x, y: corner.y - size.height), size: size), display: true)
		} else {
			guard let screen else { return }
			let notch = NotchGeometry.of(screen: screen)
			state.isFloating = false
			state.cameraIsland = notch.island
			state.notchInset = notch.contentInset
			state.notchWidth = notch.rect.width
			state.isHardwareNotch = notch.isHardware
			// From the top (or just under it, from a camera island) to above the Dock.
			let top = screen.frame.maxY - notch.surfaceTop
			state.maxHeight = top - screen.visibleFrame.minY - 8
			size.height = min(size.height, state.maxHeight)
			if notch.island == nil { size.width += 2 * ExpandedChrome.shoulder }  // the shoulders flare out either side
			panel.setFrame(
				NSRect(
					x: notch.rect.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height),
				display: true)
		}
		// The window itself appears at once; the island inside grows out of the notch (or pops out beside Zen).
		// The window's own shadow follows the island's outline, from the notch and beside Zen alike. It's measured
		// from what's drawn, so it's refreshed once the island has grown out (and again as it settles).
		panel.hasShadow = true
		panel.alphaValue = 1
		openedAt = Date()
		onOpenChange(true)
		NSApp.activate(ignoringOtherApps: true)
		panel.makeKeyAndOrderFront(nil)
		var shown = panel
		OverlayPanel.keepOnActiveSpace(&shown, name: "island") {
			KeyPanel(contentRect: $0, styleMask: $1, backing: .buffered, defer: true)
		}
		expandedPanel = shown
		let opened = shown
		DispatchQueue.main.async { [weak self] in
			guard let self, self.closeWork == nil else { return }
			self.state.isShown = true
			for delay in [0.25, 0.5, 0.9] {
				DispatchQueue.main.asyncAfter(deadline: .now() + delay) { opened.invalidateShadow() }
			}
		}
	}

	/// Puts the window away once the island has gone back in (cancelled if it's opened again meanwhile).
	private var closeWork: DispatchWorkItem?

	func collapse() {
		guard let panel = expandedPanel, panel.isVisible else { return }
		guard closeWork == nil else { return }
		Log.info(message: "island: fold")
		onOpenChange(false)
		state.isShown = false
		// A shadow measured from the open island would hang in the air while it folds away.
		panel.hasShadow = false
		let work = DispatchWorkItem { [weak self] in
			guard let self, !self.state.isShown else { return }
			panel.orderOut(nil)
			self.closeWork = nil
		}
		closeWork = work
		DispatchQueue.main.asyncAfter(deadline: .now() + NotchMotion.closeDuration, execute: work)
	}

	private func makeExpandedPanel() -> KeyPanel {
		let panel = KeyPanel(
			contentRect: NSRect(x: 0, y: 0, width: 600 + 2 * ExpandedChrome.shoulder, height: 720),
			styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
		panel.isFloatingPanel = true
		panel.level = .notch
		panel.backgroundColor = .clear
		panel.isOpaque = false
		panel.hasShadow = true
		panel.hidesOnDeactivate = false
		panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
		panel.delegate = self
		// Each action looks up the current one when it runs: the panel is built once, and actions set later
		// (or swapped by the click self-test) must still reach it.
		var actions = IslandActions()
		actions.send = { [weak self] text in MainActor.assumeIsolated { self?.actions.send(text) } }
		actions.setEngine = { [weak self] engine in MainActor.assumeIsolated { self?.actions.setEngine(engine) } }
		actions.messageTask = { [weak self] id, text in
			MainActor.assumeIsolated { self?.actions.messageTask(id, text) }
		}
		actions.stopTask = { [weak self] id in MainActor.assumeIsolated { self?.actions.stopTask(id) } }
		actions.continueTask = { [weak self] id in MainActor.assumeIsolated { self?.actions.continueTask(id) } }
		actions.discardTask = { [weak self] id in MainActor.assumeIsolated { self?.actions.discardTask(id) } }
		actions.openYourTurn = { [weak self] id in MainActor.assumeIsolated { self?.actions.openYourTurn(id) } }
		actions.finishYourTurn = { [weak self] id in MainActor.assumeIsolated { self?.actions.finishYourTurn(id) } }
		actions.talkKey = { [weak self] in MainActor.assumeIsolated { self?.actions.talkKey() ?? "fn" } }
		let popOut: () -> Void = { [weak self] in MainActor.assumeIsolated { self?.actions.popOut() } }
		actions.moveChanged = { [weak self] in MainActor.assumeIsolated { self?.moveFloating() } }
		actions.moveEnded = { [weak self] in MainActor.assumeIsolated { self?.endFloatingMove() } }
		let close: () -> Void = { [weak self] in MainActor.assumeIsolated { self?.collapse() } }
		actions.close = close
		actions.popOut = {
			close()
			popOut()
		}
		actions.goHome = { [weak self] in
			close()
			MainActor.assumeIsolated { self?.actions.goHome() }
		}
		// The panel hugs the island: a bigger transparent canvas would swallow clicks meant for the apps below.
		let view = ExpandedIslandView(state: state, actions: actions, hud: hudModel)
			.fixedSize(horizontal: false, vertical: true)
			.background(GeometryReader { g in Color.clear.preference(key: ExpandedSizeKey.self, value: g.size) })
			.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
			.onPreferenceChange(ExpandedSizeKey.self) { [weak self] size in
				MainActor.assumeIsolated { self?.fit(height: size.height) }
			}
		panel.contentView = FirstClickHostingView(rootView: view)
		return panel
	}

	/// Keeps the expanded panel exactly as tall as the island, hanging from the top of the screen.
	/// The island's last measured height, so it opens at the right size.
	private var expandedHeight: CGFloat = 560

	private func fit(height: CGFloat) {
		guard height > 0 else { return }
		expandedHeight = height
		guard let panel = expandedPanel, abs(panel.frame.height - height) > 0.5 else { return }
		var y = panel.frame.maxY - height
		if state.isFloating, floatingDrag == nil, let screen = panel.screen {
			y = Self.floatingY(top: floatingTop, height: height, safe: Self.floatingArea(of: screen))
		}
		panel.setFrame(
			NSRect(x: panel.frame.minX, y: y, width: panel.frame.width, height: height), display: true)
		if panel.hasShadow { panel.invalidateShadow() }
	}

	/// When the island last opened.
	private var openedAt = Date.distantPast

	/// Click outside (the panel loses the keyboard) and it folds back into the notch. Losing the keyboard in the
	/// first moment after opening isn't a click outside: the app you were in takes focus back as Zen activates,
	/// and the island used to snap shut by itself. Then it takes the keyboard back instead.
	func windowDidResignKey(_ notification: Notification) {
		guard Date().timeIntervalSince(openedAt) > 1, NSEvent.pressedMouseButtons == 0 || !isPointerInside
		else {
			if let panel = expandedPanel, panel.isVisible {
				NSApp.activate(ignoringOtherApps: true)
				panel.makeKey()
			}
			return
		}
		collapse()
	}

	private var isPointerInside: Bool {
		expandedPanel.map { $0.frame.contains(NSEvent.mouseLocation) } ?? false
	}
}

// MARK: - Preview

/// Dev aid: `PixelZen --render-island <dir>` renders the expanded island and the resting pills to PNGs.
enum IslandPreview {
	@MainActor static func render(to directory: String) {
		HUDPreview.isRendering = true
		try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
		let state = IslandState.shared
		state.asked(prompt: "Make a 5-slide Keynote from the Q4 numbers in this spreadsheet", seq: 1)
		state.started(seq: 1)
		state.step(label: "Read Q4.xlsx")
		state.step(label: "Opened Keynote")
		state.step(label: "Started a task")
		state.replied(
			text:
				"On it. I'll build it in the background and tell you when it's ready. Revenue's up 18%, so I'm leading with that.",
			seq: 1)
		state.asked(prompt: "Also use our brand colours", seq: 2)
		state.replied(text: "Got it, I passed that to the Keynote task.", seq: 2)
		state.taskStarted(id: "1", name: "Q4 Keynote deck")
		for label in ["Title slide", "Revenue summary", "Revenue chart"] { state.taskStep(id: "1", label: label) }
		state.taskStarted(id: "2", name: "Expense report")
		state.taskFinished(id: "2")
		state.notchInset = 32
		state.notchWidth = 186
		state.isHardwareNotch = true
		state.isShown = true
		write(ExpandedIslandView(state: state, actions: IslandActions()), name: "expanded", to: directory)
		// Partway out of the notch, to check the reveal's outline.
		state.isShown = false
		write(ExpandedIslandView(state: state, actions: IslandActions()), name: "expanded-closed", to: directory)
		state.isShown = true

		let model = RestingModel()
		model.notchWidth = 186
		model.height = 32
		model.isHovering = true
		write(
			RestingIslandView(state: state, model: model).frame(width: 600, height: 40), name: "resting-tasks",
			to: directory)
		state.taskFinished(id: "1")
		state.taskStarted(id: "3", name: "Q4 Keynote deck")
		for label in ["Title slide", "Revenue summary", "Revenue chart"] { state.taskStep(id: "3", label: label) }
		write(
			RestingIslandView(state: state, model: model).frame(width: 600, height: 40), name: "resting-live",
			to: directory)
		state.taskFinished(id: "3")
		state.setBackgroundWork("Reading your Gmail inbox")
		for (name, height, isHardware, notch) in [
			("resting-working-32", CGFloat(32), true, CGFloat(185)), ("resting-working-38", 38, true, 206),
			("resting-working-menubar", 25, false, 200),
		] {
			let sized = RestingModel()
			sized.height = height
			sized.isHardware = isHardware
			sized.notchWidth = notch
			write(
				RestingIslandView(state: state, model: sized).frame(width: 760, height: 44), name: name, to: directory)
		}
		state.setBackgroundWork(nil)
		state.pausedUntil = Date().addingTimeInterval(52 * 60)
		write(
			RestingIslandView(state: state, model: model).frame(width: 600, height: 40), name: "resting-paused",
			to: directory)
		state.pausedUntil = nil
		// At rest over a notch: only the housing's own black, the housing outlined in red.
		let still = RestingModel()
		still.notchWidth = 185
		still.height = 32
		write(
			ZStack(alignment: .top) {
				RestingIslandView(state: state, model: still)
				UnevenRoundedRectangle(cornerRadii: .init(bottomLeading: 8, bottomTrailing: 8))
					.stroke(Color.red, lineWidth: 1)
					.frame(width: 185, height: 32)
			}
			.frame(width: 600, height: 40), name: "resting-rest-notch", to: directory)
		renderCameraIsland(state: state, to: directory)
		print("rendered the island to \(directory)")
	}

	/// The 16-inch camera island at its default resolution (FOUNDATION-PLAN §12), with Apple's capsule drawn over the
	/// camera as macOS does, above everything of Zen's.
	@MainActor private static func renderCameraIsland(state: IslandState, to directory: String) {
		let geometry = NotchGeometry.compute(
			frame: CGRect(x: 0, y: 0, width: 1736, height: 1133),
			visibleFrame: CGRect(x: 0, y: 0, width: 1736, height: 1092), safeTop: 41, leftAuxWidth: 838.5,
			rightAuxWidth: 838.5)
		guard let chrome = geometry.island else { return }
		let metrics = PillMetrics.of(geometry: geometry)
		func camera(width: CGFloat) -> some View {
			Capsule(style: .continuous).fill(Color.black)
				.frame(width: chrome.pill.width, height: chrome.pill.height)
				.padding(.top, chrome.pillTop)
				.frame(width: width, alignment: .top)
		}
		func resting(_ name: String, hovering: Bool = false, appleWing: CGFloat = 0) {
			let model = RestingModel()
			model.notchWidth = metrics.notchWidth
			model.height = metrics.height
			model.islandTop = metrics.islandTop
			model.isHovering = hovering
			model.appleWing = appleWing
			write(
				ZStack(alignment: .top) {
					RestingIslandView(state: state, model: model)
					camera(width: 600)
				}
				.frame(width: 600, height: 52), name: name, to: directory)
		}
		resting("island-resting-rest")
		resting("island-resting-hover", hovering: true)
		state.setBackgroundWork("Reading your Gmail inbox")
		resting("island-resting-working")
		// An app has the microphone open: Apple's capsule takes the camera's sides (drawn here at the room left for it).
		resting("island-resting-working-apple", appleWing: CameraIsland.appleWing)
		state.setBackgroundWork(nil)
		state.cameraIsland = chrome
		state.notchInset = geometry.contentInset
		state.notchWidth = geometry.rect.width
		state.isHardwareNotch = true
		state.isShown = true
		write(
			ZStack(alignment: .top) {
				ExpandedIslandView(state: state, actions: IslandActions()).padding(.top, chrome.surfaceTop)
				camera(width: 600)
			}, name: "island-expanded", to: directory)
		state.isShown = false
		write(
			ZStack(alignment: .top) {
				ExpandedIslandView(state: state, actions: IslandActions()).padding(.top, chrome.surfaceTop)
				camera(width: 600)
			}, name: "island-expanded-closed", to: directory)
		state.cameraIsland = nil
		state.isShown = true
	}

	@MainActor private static func write<V: View>(_ view: V, name: String, to directory: String) {
		let renderer = ImageRenderer(content: view.background(Color(hex: 0xD6D8DE)))
		renderer.scale = 2
		guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
			let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
		else { return }
		try? png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
	}
}
