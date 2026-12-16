import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Interactive five-step first run (docs/zen/SHOW-ME-PLAN.md §11): guides the user through talking, pointing,
/// showing Zen something with ⌥⌘, dictating into a practice box, and seeing a confirm card, then leaves the
/// dismissible "Try these" card.
struct FirstRunView: View {
	@ObservedObject var session: FirstRunSession
	var dictation: DictationSettings
	/// Live talk-key feedback while step 1 is open.
	var isTalkKeyDown = false
	/// Called when the user dismisses the "Try these" card (e.g. closes onboarding or the replay window).
	var onDismiss: (() -> Void)? = nil
	/// Deterministic timestamp for off-screen PNG previews (nil during live use).
	var frozenAt: Double? = nil

	var body: some View {
		Group {
			if let step = session.model.currentStep, session.model.isActive {
				activeStepView(step)
			} else {
				TryTheseCardView(
					dictation: dictation,
					summary: session.model.summary,
					completedCount: session.model.completedCount,
					onReplay: { session.replay() },
					onDismiss: {
						session.dismissTryThese()
						onDismiss?()
					},
					frozenAt: frozenAt
				)
			}
		}
		.frame(width: OnboardingView.size.width, height: OnboardingView.size.height, alignment: .topLeading)
		.background(ZenColor.window)
		.environment(\.colorScheme, .dark)
		.animation(NotchMotion.isReduced || frozenAt != nil ? nil : .easeOut(duration: 0.2), value: session.model.phase)
		.animation(
			NotchMotion.isReduced || frozenAt != nil ? nil : .easeOut(duration: 0.2), value: session.model.currentStep)
	}

	private func activeStepView(_ step: FirstRunStep) -> some View {
		VStack(alignment: .leading, spacing: 12) {
			header(for: step)
			VStack(alignment: .leading, spacing: 5) {
				PixelText(step.title, size: 30, tracking: 0.02)
				Text(step.instruction(dictation: dictation))
					.font(ZenFont.ui(13.5))
					.foregroundStyle(ZenColor.dialDim)
					.lineSpacing(2.5)
					.fixedSize(horizontal: false, vertical: true)
			}
			stageCard(for: step)
			checklist
			Spacer(minLength: 0)
			activeFooter
		}
		.padding(.horizontal, 28)
		.padding(.top, 36)
		.padding(.bottom, 22)
	}

	// MARK: Header & Progress

	private func header(for step: FirstRunStep) -> some View {
		HStack(spacing: 14) {
			ZenMascotView(
				mood: mascotMood(for: step),
				isAnimating: frozenAt == nil && !NotchMotion.isReduced,
				frozenAt: frozenAt
			)
			.frame(width: 52, height: 52)
			VStack(alignment: .leading, spacing: 7) {
				HStack(spacing: 6) {
					PixelText(
						"TRY IT · STEP \(step.number) OF \(FirstRunStep.allCases.count)",
						size: 16,
						color: ZenColor.sky,
						tracking: 0.05
					)
					.lineLimit(1)
					.fixedSize()
					Spacer(minLength: 4)
					if let note = session.recentCompletionNote {
						HStack(spacing: 4) {
							Image(systemName: "checkmark")
								.font(.system(size: 9, weight: .bold))
								.foregroundStyle(ZenColor.mint)
							PixelText(note, size: 14, color: ZenColor.mint, tracking: 0.03)
								.lineLimit(1)
								.fixedSize()
						}
					}
				}
				stepProgressBar
			}
		}
	}

	private var stepProgressBar: some View {
		HStack(spacing: 4) {
			ForEach(session.model.steps) { state in
				Rectangle()
					.fill(barColor(for: state.status))
					.frame(height: 6)
			}
		}
		.accessibilityElement()
		.accessibilityLabel("First run progress")
		.accessibilityValue("\(session.model.resolvedCount) of \(session.model.steps.count) steps")
	}

	private func barColor(for status: FirstRunStepStatus) -> Color {
		switch status {
		case .done: return ZenColor.mint
		case .current: return ZenColor.sky
		case .skipped: return ZenColor.faint.opacity(0.7)
		case .pending: return ZenColor.recessLine
		}
	}

	private func mascotMood(for step: FirstRunStep) -> ZenMood {
		if step == .sayHi, isTalkKeyDown { return .listen }
		return step.mood
	}

	// MARK: Stage Card

	@ViewBuilder
	private func stageCard(for step: FirstRunStep) -> some View {
		VStack(spacing: 10) {
			switch step {
			case .sayHi:
				sayHiStage(step)
			case .pointWifi:
				pointWifiStage(step)
			case .showThis:
				showStage(step)
			case .dictate:
				dictateStage(step)
			case .smallJob:
				smallJobStage(step)
			}
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 14)
		.frame(maxWidth: .infinity, minHeight: 194, maxHeight: 194)
		.background(
			RoundedRectangle(cornerRadius: 14, style: .continuous)
				.fill(ZenColor.recess)
				.overlay(
					RoundedRectangle(cornerRadius: 14, style: .continuous)
						.strokeBorder(ZenColor.borderStrong.opacity(0.65), lineWidth: 1)
				)
		)
	}

	private func sayHiStage(_ step: FirstRunStep) -> some View {
		VStack(spacing: 11) {
			FirstRunKeyCap(label: dictation.talkLabel, isDown: isTalkKeyDown, reducedMotion: NotchMotion.isReduced)
			VStack(spacing: 2) {
				if isTalkKeyDown {
					PixelText("Listening... let go when done", size: 20, color: ZenColor.sky)
				} else {
					PixelText(step.cue(dictation: dictation), size: 19, color: ZenColor.dial)
					PixelText("“\(step.promptExample)”", size: 23, color: Color(hex: 0x8FD8FF))
				}
			}
			.multilineTextAlignment(.center)
			statusCue(isTalkKeyDown ? "Key reached Zen" : "Waiting to hear you…")
		}
	}

	private func pointWifiStage(_ step: FirstRunStep) -> some View {
		VStack(spacing: 10) {
			wifiRingVisual
			VStack(spacing: 2) {
				PixelText(step.cue(dictation: dictation), size: 18, color: ZenColor.dial)
				PixelText("“\(step.promptExample)”", size: 21, color: Color(hex: 0x8FD8FF))
			}
			.multilineTextAlignment(.center)
			FinePrint(step.detail, size: 11.5, color: ZenColor.muted)
				.multilineTextAlignment(.center)
		}
	}

	private var wifiRingVisual: some View {
		HStack(spacing: 10) {
			// Miniature Wi-Fi toggle inside a crisp §2b Zen pointer ring (dark outer + sky ring + light inner).
			HStack(spacing: 8) {
				Image(systemName: "wifi")
					.font(.system(size: 13, weight: .semibold))
					.foregroundStyle(ZenColor.sky)
				Text("Wi-Fi")
					.font(ZenFont.ui(12, weight: .medium))
					.foregroundStyle(ZenColor.dial)
				Capsule()
					.fill(ZenColor.sky)
					.frame(width: 24, height: 14)
					.overlay(alignment: .trailing) {
						Circle().fill(ZenColor.dial).frame(width: 10, height: 10).padding(2)
					}
			}
			.padding(.horizontal, 10)
			.padding(.vertical, 6)
			.background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ZenColor.window))
			.padding(4)
			.overlay(
				RoundedRectangle(cornerRadius: 11, style: .continuous)
					.strokeBorder(ZenColor.sky, lineWidth: 2.5)
					.padding(1)
			)
			.overlay(
				RoundedRectangle(cornerRadius: 12, style: .continuous)
					.strokeBorder(ZenColor.island.opacity(0.9), lineWidth: 1)
			)

			// Matching pixel caption pill beside the ring.
			PixelText("WI-FI", size: 15, color: ZenColor.dial, tracking: 0.05)
				.padding(.horizontal, 8)
				.padding(.vertical, 4)
				.background(
					RoundedRectangle(cornerRadius: 6, style: .continuous)
						.fill(ZenColor.island)
						.overlay(
							RoundedRectangle(cornerRadius: 6, style: .continuous)
								.strokeBorder(ZenColor.sky.opacity(0.6), lineWidth: 1)
						)
				)
		}
	}

	private func showStage(_ step: FirstRunStep) -> some View {
		VStack(spacing: 9) {
			HStack(spacing: 16) {
				showRingVisual
				VStack(alignment: .leading, spacing: 5) {
					KeyCaps(glyphs: dictation.showGlyphs, style: .onDark, size: 12)
					PixelText("HOLD OVER WI-FI", size: 15, color: ZenColor.sky, tracking: 0.04)
				}
			}
			VStack(spacing: 2) {
				PixelText("Ask while holding \(dictation.showLabel)", size: 18, color: ZenColor.dial)
				PixelText("“\(step.promptExample)”", size: 22, color: ZenColor.sky)
			}
			.multilineTextAlignment(.center)
			FinePrint("A ring snaps to the icon, and Zen takes it from there", size: 11.5, color: ZenColor.muted)
				.multilineTextAlignment(.center)
		}
	}

	private var showRingVisual: some View {
		ZStack {
			// The plain ring Show Zen draws (SHOW-ME-PLAN §9b), in Zen's accent.
			Circle()
				.strokeBorder(ZenColor.sky, lineWidth: 2)
				.frame(width: 52, height: 52)
			RoundedRectangle(cornerRadius: 8, style: .continuous)
				.fill(ZenColor.window)
				.frame(width: 30, height: 30)
				.overlay(
					Image(systemName: "wifi")
						.font(.system(size: 14, weight: .semibold))
						.foregroundStyle(ZenColor.dial)
				)
		}
		.frame(width: 60, height: 60)
		.accessibilityHidden(true)
	}

	private func dictateStage(_ step: FirstRunStep) -> some View {
		VStack(alignment: .leading, spacing: 8) {
			HStack(spacing: 8) {
				KeyCaps(glyphs: dictation.dictateGlyphs, style: .onDark, size: 11)
				PixelText("HOLD & SPEAK INTO THE BOX", size: 16, color: ZenColor.dial, tracking: 0.04)
				Spacer()
			}
			ZStack(alignment: .topLeading) {
				RoundedRectangle(cornerRadius: 10, style: .continuous)
					.fill(ZenColor.window)
					.overlay(
						RoundedRectangle(cornerRadius: 10, style: .continuous)
							.strokeBorder(ZenColor.sky.opacity(0.5), lineWidth: 1)
					)
				if frozenAt != nil {
					Text(
						session.practiceText.isEmpty
							? "Click here, hold \(dictation.dictateLabel), and say “\(step.promptExample)”"
							: session.practiceText
					)
					.font(ZenFont.ui(13))
					.foregroundStyle(session.practiceText.isEmpty ? ZenColor.faint : ZenColor.dial)
					.padding(10)
				} else {
					TextEditor(text: $session.practiceText)
						.font(ZenFont.ui(13))
						.foregroundStyle(ZenColor.dial)
						.scrollContentBackground(.hidden)
						.padding(.horizontal, 6)
						.padding(.vertical, 6)
						.accessibilityLabel("Practice dictation box")
					if session.practiceText.isEmpty {
						Text("Click here, hold \(dictation.dictateLabel), and say “\(step.promptExample)”")
							.font(ZenFont.ui(12.5))
							.foregroundStyle(ZenColor.faint)
							.padding(.horizontal, 11)
							.padding(.vertical, 9)
							.allowsHitTesting(false)
					}
				}
			}
			.frame(maxWidth: .infinity, minHeight: 92, maxHeight: 92)
			FinePrint(step.detail, size: 11.5, color: ZenColor.muted)
		}
	}

	private func smallJobStage(_ step: FirstRunStep) -> some View {
		VStack(spacing: 10) {
			confirmPreviewVisual
			VStack(spacing: 2) {
				PixelText(step.cue(dictation: dictation), size: 18, color: ZenColor.dial)
				PixelText("“\(step.promptExample)”", size: 18, color: Color(hex: 0x8FD8FF))
			}
			.multilineTextAlignment(.center)
			FinePrint(step.detail, size: 11.5, color: ZenColor.muted)
				.multilineTextAlignment(.center)
		}
	}

	private var confirmPreviewVisual: some View {
		HStack(spacing: 10) {
			Image(systemName: "folder.badge.plus")
				.font(.system(size: 14, weight: .semibold))
				.foregroundStyle(ZenColor.amber)
			VStack(alignment: .leading, spacing: 1) {
				PixelText("CREATE FOLDER “TEST”?", size: 15, color: ZenColor.dial, tracking: 0.03)
				Text("Desktop · asks before acting")
					.font(ZenFont.ui(10.5))
					.foregroundStyle(ZenColor.muted)
			}
			Spacer(minLength: 4)
			HStack(spacing: 5) {
				PixelText("DENY", size: 13, color: ZenColor.muted)
					.padding(.horizontal, 7)
					.padding(.vertical, 3)
					.background(RoundedRectangle(cornerRadius: 5).fill(ZenColor.buttonDark))
				PixelText("ALLOW", size: 13, color: ZenColor.ink)
					.padding(.horizontal, 7)
					.padding(.vertical, 3)
					.background(RoundedRectangle(cornerRadius: 5).fill(ZenColor.dial))
			}
		}
		.padding(.horizontal, 12)
		.padding(.vertical, 9)
		.background(
			RoundedRectangle(cornerRadius: 10, style: .continuous)
				.fill(ZenColor.island)
				.overlay(
					RoundedRectangle(cornerRadius: 10, style: .continuous)
						.strokeBorder(ZenColor.amber.opacity(0.45), lineWidth: 1)
				)
		)
	}

	private func statusCue(_ label: String) -> some View {
		HStack(spacing: 6) {
			HStack(spacing: 3) {
				Rectangle().fill(ZenColor.sky).frame(width: 4, height: 4)
				Rectangle().fill(ZenColor.lilac).frame(width: 4, height: 4).opacity(0.8)
				Rectangle().fill(ZenColor.blush).frame(width: 4, height: 4).opacity(0.6)
			}
			FinePrint(label, size: 11.5, color: ZenColor.muted)
		}
	}

	// MARK: Checklist

	private var checklist: some View {
		VStack(spacing: 4) {
			ForEach(session.model.steps) { state in
				let isCurrent = state.status == .current
				HStack(spacing: 9) {
					stepIcon(for: state.status)
						.frame(width: 14, alignment: .center)
					PixelText(
						"\(state.step.number). \(state.step.shortLabel)",
						size: 16,
						color: stepLabelColor(for: state.status),
						tracking: 0.02
					)
					Spacer()
					PixelText(
						stepStatusWord(for: state.status),
						size: 14,
						color: stepStatusColor(for: state.status),
						tracking: 0.04
					)
				}
				.padding(.horizontal, 10)
				.padding(.vertical, 4)
				.background(
					RoundedRectangle(cornerRadius: 7, style: .continuous)
						.fill(isCurrent ? ZenColor.recess : Color.clear)
				)
			}
		}
	}

	@ViewBuilder
	private func stepIcon(for status: FirstRunStepStatus) -> some View {
		switch status {
		case .done:
			Image(systemName: "checkmark")
				.font(.system(size: 10, weight: .bold))
				.foregroundStyle(ZenColor.mint)
		case .current:
			Rectangle()
				.fill(ZenColor.sky)
				.frame(width: 6, height: 6)
		case .skipped:
			Rectangle()
				.fill(ZenColor.faint)
				.frame(width: 6, height: 2)
		case .pending:
			Rectangle()
				.fill(ZenColor.borderStrong)
				.frame(width: 4, height: 4)
		}
	}

	private func stepLabelColor(for status: FirstRunStepStatus) -> Color {
		switch status {
		case .done: return ZenColor.dialDim
		case .current: return ZenColor.dial
		case .skipped: return ZenColor.faint
		case .pending: return ZenColor.muted
		}
	}

	private func stepStatusWord(for status: FirstRunStepStatus) -> String {
		switch status {
		case .done: return "DONE"
		case .current: return "NOW"
		case .skipped: return "SKIPPED"
		case .pending: return ""
		}
	}

	private func stepStatusColor(for status: FirstRunStepStatus) -> Color {
		switch status {
		case .done: return ZenColor.mint
		case .current: return ZenColor.sky
		case .skipped: return ZenColor.faint
		case .pending: return ZenColor.faint
		}
	}

	// MARK: Footer

	private var activeFooter: some View {
		HStack {
			Button {
				session.skipAll()
			} label: {
				PixelText("Skip all", size: 18, color: ZenColor.muted, tracking: 0.03)
			}
			.buttonStyle(.plain)
			Spacer()
			Button("Skip") { session.skip() }
				.buttonStyle(.zen(.secondary))
		}
	}
}

/// Tactile pixel key cap used in step 1 (`.sayHi`).
private struct FirstRunKeyCap: View {
	let label: String
	var isDown: Bool
	var reducedMotion: Bool

	var body: some View {
		Text(label)
			.font(ZenFont.pixel(28))
			.foregroundStyle(ZenColor.ink)
			.padding(.horizontal, 12)
			.padding(.vertical, 8)
			.frame(minWidth: 68, minHeight: 64, alignment: .bottomLeading)
			.background(
				RoundedRectangle(cornerRadius: 11, style: .continuous)
					.fill(isDown ? ZenColor.sky : ZenColor.dial)
					.overlay(alignment: .bottom) {
						Rectangle().fill(ZenColor.sky).frame(height: isDown ? 2 : 5)
					}
					.clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
			)
			.offset(y: isDown && !reducedMotion ? 3 : 0)
			.animation(reducedMotion ? nil : .spring(response: 0.18, dampingFraction: 0.65), value: isDown)
	}
}

// MARK: - Try these card

/// Post-onboarding "Try these" card with six concrete ideas, replayable or dismissible.
/// Can be displayed inside the onboarding / replay window or hosted standalone anywhere in Zen.
struct TryTheseCardView: View {
	var dictation: DictationSettings = DictationSettings()
	var summary: String = "All 5 done"
	var completedCount: Int = FirstRunStep.allCases.count
	var onReplay: (() -> Void)? = nil
	var onDismiss: () -> Void
	var frozenAt: Double? = nil

	var body: some View {
		let ideas = TryTheseIdea.defaults(dictation: dictation)
		VStack(alignment: .leading, spacing: 14) {
			HStack(spacing: 12) {
				ZenMascotView(
					mood: .happy,
					isAnimating: frozenAt == nil && !NotchMotion.isReduced,
					frozenAt: frozenAt
				)
				.frame(width: 48, height: 48)
				VStack(alignment: .leading, spacing: 3) {
					PixelText("Try these next.", size: 28, tracking: 0.02)
					HStack(spacing: 6) {
						PixelText(
							summary,
							size: 15,
							color: completedCount > 0 ? ZenColor.mint : ZenColor.muted,
							tracking: 0.04
						)
						Text("·")
							.font(ZenFont.ui(12))
							.foregroundStyle(ZenColor.faint)
						FinePrint("6 ideas to try anytime", size: 12, color: ZenColor.muted)
					}
				}
			}

			VStack(spacing: 8) {
				ForEach(ideas) { idea in
					ideaRow(idea)
				}
			}

			Spacer(minLength: 0)

			HStack(spacing: 8) {
				if let onReplay {
					Button("Replay") { onReplay() }
						.buttonStyle(.zen(.secondary))
				}
				Spacer()
				Button("Got it") { onDismiss() }
					.buttonStyle(.zen(.primary))
					.keyboardShortcut(.defaultAction)
			}
		}
		.padding(.horizontal, 28)
		.padding(.top, 36)
		.padding(.bottom, 22)
		.frame(width: OnboardingView.size.width, height: OnboardingView.size.height, alignment: .topLeading)
		.background(ZenColor.window)
		.environment(\.colorScheme, .dark)
	}

	private func ideaRow(_ idea: TryTheseIdea) -> some View {
		HStack(spacing: 10) {
			ZStack {
				RoundedRectangle(cornerRadius: 7, style: .continuous)
					.fill(Color.white.opacity(0.05))
					.overlay(
						RoundedRectangle(cornerRadius: 7, style: .continuous)
							.strokeBorder(ZenColor.border, lineWidth: 1)
					)
				Image(systemName: idea.icon)
					.font(.system(size: 12, weight: .medium))
					.foregroundStyle(idea.id == "show-zen" ? ZenColor.amber : ZenColor.sky)
			}
			.frame(width: 28, height: 28)
			.accessibilityHidden(true)

			VStack(alignment: .leading, spacing: 1) {
				Text(idea.prompt)
					.font(ZenFont.ui(12.5, weight: .medium))
					.foregroundStyle(ZenColor.dial)
					.lineLimit(2)
					.fixedSize(horizontal: false, vertical: true)
				Text(idea.detail)
					.font(ZenFont.ui(11))
					.foregroundStyle(ZenColor.muted)
					.lineLimit(1)
			}
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		.padding(.horizontal, 12)
		.padding(.vertical, 9.5)
		.background(
			RoundedRectangle(cornerRadius: 11, style: .continuous)
				.fill(ZenColor.recess)
				.overlay(
					RoundedRectangle(cornerRadius: 11, style: .continuous)
						.strokeBorder(ZenColor.border.opacity(0.8), lineWidth: 1)
				)
		)
	}
}

// MARK: - Standalone replay / Try-these window

/// Opens the five interactive first-run steps (or the "Try these" card) in a small dark window,
/// used when replaying from Settings → General → "Replay the first run".
@MainActor final class FirstRunWindowController: NSObject, NSWindowDelegate {
	let session: FirstRunSession
	let settings: SettingsModel
	private var window: NSWindow?

	init(session: FirstRunSession = .shared, settings: SettingsModel) {
		self.session = session
		self.settings = settings
	}

	/// Resets the first-run state machine and brings the practice window to the front.
	func replay() {
		session.replay()
		show()
	}

	/// Shows the current phase (active steps or the "Try these" card).
	func show() {
		let window = self.window ?? makeWindow()
		self.window = window
		AppPresence.show(window: window)
	}

	func close() {
		window?.close()
	}

	private func makeWindow() -> NSWindow {
		let window = NSWindow(
			contentRect: NSRect(origin: .zero, size: OnboardingView.size),
			styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
			backing: .buffered,
			defer: false
		)
		window.title = "Try Zen"
		window.titlebarAppearsTransparent = true
		window.titleVisibility = .hidden
		window.isMovableByWindowBackground = true
		window.isReleasedWhenClosed = false
		window.backgroundColor = NSColor(ZenColor.window)
		window.appearance = NSAppearance(named: .darkAqua)
		window.delegate = self
		window.contentView = NSHostingView(
			rootView: FirstRunWindowHost(session: session, settings: settings) { [weak self] in
				self?.close()
			}
		)
		window.center()
		return window
	}

	func windowWillClose(_ notification: Notification) {
		AppPresence.windowClosed()
	}
}

/// Observes `SettingsModel` so key labels inside the replay window update live if shortcuts change.
private struct FirstRunWindowHost: View {
	@ObservedObject var session: FirstRunSession
	@ObservedObject var settings: SettingsModel
	var onClose: () -> Void

	var body: some View {
		FirstRunView(
			session: session,
			dictation: settings.config.dictation,
			onDismiss: onClose
		)
	}
}

// MARK: - Off-screen PNG Preview Renderer

/// Renders each interactive first-run step and the "Try these" card to PNGs for visual review.
enum FirstRunPreview {
	@MainActor static func render(
		model: FirstRunModel,
		dictation: DictationSettings = DictationSettings(),
		isTalkKeyDown: Bool = false,
		practiceText: String = "",
		note: String? = nil,
		scale: CGFloat = 2
	) -> CGImage? {
		Pixel.registerFonts()
		let session = FirstRunSession(model: model)
		session.setPreviewState(model, practiceText: practiceText, note: note)
		let view = FirstRunView(
			session: session,
			dictation: dictation,
			isTalkKeyDown: isTalkKeyDown,
			frozenAt: 1.2
		)
		let renderer = ImageRenderer(content: view)
		renderer.scale = scale
		return renderer.cgImage
	}

	@discardableResult
	static func writePNG(_ image: CGImage, to url: URL) -> Bool {
		let directory = url.deletingLastPathComponent()
		try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		guard
			let destination = CGImageDestinationCreateWithURL(
				url as CFURL, UTType.png.identifier as CFString, 1, nil)
		else { return false }
		CGImageDestinationAddImage(destination, image, nil)
		return CGImageDestinationFinalize(destination)
	}

	/// Renders every step (1–5) plus the "Try these" card (finished and skipped) into `directory`.
	@MainActor @discardableResult
	static func renderGallery(to directory: URL, dictation: DictationSettings = DictationSettings()) -> [URL] {
		var written: [URL] = []
		func save(
			_ name: String, model: FirstRunModel, isTalkKeyDown: Bool = false, text: String = "",
			note: String? = nil
		) {
			guard
				let image = render(
					model: model, dictation: dictation, isTalkKeyDown: isTalkKeyDown, practiceText: text, note: note)
			else { return }
			let url = directory.appendingPathComponent("\(name).png")
			if writePNG(image, to: url) { written.append(url) }
		}

		// Step 1: Say hi
		var m = FirstRunModel()
		save("1-say-hi", model: m)
		save("1b-say-hi-held", model: m, isTalkKeyDown: true)

		// Step 2: Point at Wi-Fi
		m.receive(.heardSpeech)
		save("2-point-wifi", model: m, note: FirstRunStep.sayHi.doneNote)

		// Step 3: Show Zen something
		m.receive(.pointed)
		save("3-show-this", model: m, note: FirstRunStep.pointWifi.doneNote)

		// Step 4: Dictate into practice box
		m.receive(.showSent)
		save("4-dictate", model: m, note: FirstRunStep.showThis.doneNote)
		save(
			"4b-dictate-filled", model: m, text: "Testing dictation in PixelZen.",
			note: FirstRunStep.showThis.doneNote)

		// Step 5: Small job & confirm card
		m.receive(.dictated("Testing dictation in PixelZen."))
		save("5-small-job", model: m, note: FirstRunStep.dictate.doneNote)

		// Try these card (all 5 done)
		m.receive(.confirmShown)
		save("6-try-these-done", model: m)

		// Try these card (skipped after 2 steps)
		var skipped = FirstRunModel()
		skipped.receive(.heardSpeech)
		skipped.skip()
		skipped.skipAll()
		save("6b-try-these-skipped", model: skipped)

		return written
	}
}
