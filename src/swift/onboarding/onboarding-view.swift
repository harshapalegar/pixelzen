import SwiftUI

/// Paper board 04 · Onboarding: one small dark window (416 × 600), Zen at the top, a pixel title, SF fine print,
/// the step's rows, then step dots and the buttons. Board 12 adds the live moments (sign-in, fn test, all set).
struct OnboardingView: View {
	@ObservedObject var model: OnboardingModel
	@ObservedObject var settings: SettingsModel
	@ObservedObject var voices = VoiceModels.shared

	static let size = CGSize(width: 416, height: 600)

	var body: some View {
		Group {
			if model.step == .welcome {
				welcome
			} else if model.step == .firstTask {
				firstRun
			} else {
				step
			}
		}
		.frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
		.background(ZenColor.window)
		.overlay { if model.isAllSet { AllSetView(model: model).transition(.opacity) } }
		.environment(\.colorScheme, .dark)
		.animation(NotchMotion.isReduced ? nil : .easeOut(duration: 0.2), value: model.step)
		.animation(NotchMotion.isReduced ? nil : .easeOut(duration: 0.25), value: model.isAllSet)
	}

	/// The interactive five-step first run and its "Try these" card at the end of setup.
	private var firstRun: some View {
		FirstRunView(
			session: model.firstRun,
			dictation: settings.config.dictation,
			isTalkKeyDown: model.isTalkKeyDown,
			onDismiss: { model.finish() }
		)
		.onChange(of: model.firstRun.model.settingsSnapshot) { _, snapshot in
			if settings.config.firstRun != snapshot {
				settings.config.firstRun = snapshot
			}
		}
	}

	private var step: some View {
		VStack(alignment: .leading, spacing: 18) {
			ZenMascotView(mood: mood).frame(width: 72, height: 72)
			VStack(alignment: .leading, spacing: 8) {
				PixelText(title, size: 30, tracking: 0.02)
				Text(subtitle).font(ZenFont.ui(14)).foregroundStyle(ZenColor.dialDim)
					.lineSpacing(3).fixedSize(horizontal: false, vertical: true)
			}
			content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
			footer
		}
		.padding(.horizontal, 28).padding(.top, 48).padding(.bottom, 24)
	}

	/// The first screen: the stage acts out what Zen does, the title types itself in, the rest rises into place.
	private var welcome: some View {
		VStack(alignment: .leading, spacing: 0) {
			ZenStage(talkKey: model.talkKey.label)
			VStack(alignment: .leading, spacing: 14) {
				VStack(alignment: .leading, spacing: 8) {
					TypedPixelText(text: title, size: 30)
					Text(subtitle).font(ZenFont.ui(14)).foregroundStyle(ZenColor.dialDim)
						.lineSpacing(3).fixedSize(horizontal: false, vertical: true)
						.modifier(Staggered(index: 0))
				}
				content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
				footer.modifier(Staggered(index: 5))
			}
			.padding(.horizontal, 28).padding(.top, 2).padding(.bottom, 24)
		}
	}

	private var mood: ZenMood {
		if model.step == .engine, model.engines.values.contains(.signingIn) { return .think }
		if model.step == .firstTask, model.isTalkKeyDown { return .listen }
		return model.step.mood
	}

	private var title: String {
		if model.step == .engine, model.engines.values.contains(.signingIn) {
			return "Finish signing in in your browser…"
		}
		return model.step.title
	}

	private var subtitle: String {
		switch model.step {
		case .welcome:
			return
				"I live in your notch. Hold \(model.talkKey.label), tell me what you need, and I'll do it on your Mac. Your voice never leaves it."
		case .engine:
			if let signing = EngineID.allCases.first(where: { model.engines[$0] == .signingIn }) {
				return
					"The \(signing.title) sign-in page opened. Zen notices as soon as it's done, and never sees your password."
			}
			return "Zen uses the plan you already pay for. No API keys. You can switch any time."
		case .permissions:
			return
				"macOS asks you once for each one. Your voice stays on this Mac; your screen is seen by the assistant you picked, when a request needs it."
		case .fnKey:
			return model.isTalkKeyFree
				? "Got it. Holding \(model.talkKey.label) wakes Zen now."
				: "Right now the Globe key \(globeNow). Set it to “Do Nothing” so holding fn wakes Zen instead."
		case .voice:
			return
				"Speech models that run on this Mac. Offline, private, and never a bill. About 1 GB, downloading in the background."
		case .firstTask:
			return "Hold \(model.talkKey.label), talk, and let go. Zen pops out of the notch and does the rest."
		}
	}

	private var globeNow: String {
		switch model.fnUsage {
		case .showEmoji: return "opens emoji"
		case .startDictation: return "starts Apple's dictation"
		case .changeInputSource: return "changes the input source"
		case .doNothing, .unknown: return "does something else"
		}
	}

	// MARK: Steps

	@ViewBuilder private var content: some View {
		switch model.step {
		case .welcome: WelcomeStep(model: model)
		case .engine: EngineStep(model: model)
		case .permissions: PermissionsStep(model: model, settings: settings)
		case .fnKey: FnKeyStep(model: model)
		case .voice: VoiceStep(model: model, settings: settings, voices: voices)
		case .firstTask: FirstTaskStep(model: model)
		}
	}

	// MARK: Footer

	private var footer: some View {
		HStack {
			StepDots(count: OnboardingStep.allCases.count, current: model.step.rawValue)
			Spacer()
			HStack(spacing: 8) {
				switch model.step {
				case .welcome:
					Button("Let's go") { model.goForward() }
						.buttonStyle(.zen()).disabled(!model.isStepComplete).opacity(model.isStepComplete ? 1 : 0.4)
						.keyboardShortcut(.defaultAction)
				case .engine where model.engines.values.contains(.signingIn):
					Button("Cancel") {
						EngineID.allCases.filter { model.engines[$0] == .signingIn }.forEach(model.cancelSignIn)
					}
					.buttonStyle(.zen(.secondary))
				case .fnKey where !model.isTalkKeyFree:
					Button("Back") { model.goBack() }.buttonStyle(.zen(.secondary))
					Button("Open Settings") { FnKeyUsage.openKeyboardSettings() }.buttonStyle(.zen())
						.keyboardShortcut(.defaultAction)
				case .firstTask:
					Button("Skip") { model.finish() }.buttonStyle(.zen(.secondary))
					Button("Done") { model.finish() }.buttonStyle(.zen()).keyboardShortcut(.defaultAction)
				default:
					Button("Back") { model.goBack() }.buttonStyle(.zen(.secondary))
					Button("Continue") { model.goForward() }
						.buttonStyle(.zen()).disabled(!model.isStepComplete).opacity(model.isStepComplete ? 1 : 0.4)
						.keyboardShortcut(.defaultAction)
				}
			}
		}
	}
}

// MARK: - 01 Welcome

private struct WelcomeStep: View {
	@ObservedObject var model: OnboardingModel

	var body: some View {
		VStack(alignment: .leading, spacing: 10) {
			PixelText("> Set up takes about 2 minutes", size: 20, color: Color(hex: 0x8FD8FF))
				.modifier(Staggered(index: 1))
			PixelText("> You bring Claude or ChatGPT", size: 20, color: ZenColor.muted)
				.modifier(Staggered(index: 2))
			PixelText("> I bring the hands", size: 20, color: ZenColor.muted)
				.modifier(Staggered(index: 3))
			Spacer()
			Toggle(isOn: $model.isAgreeingToTerms) {
				HStack(spacing: 3) {
					Text("I agree to the").foregroundStyle(ZenColor.muted)
					Link("Terms", destination: Constants.termsURL)
					Text("and").foregroundStyle(ZenColor.muted)
					Link("Privacy Policy", destination: Constants.privacyURL)
				}
				.font(ZenFont.ui(12))
				.tint(ZenColor.sky)
			}
			.toggleStyle(.checkbox)
			.modifier(Staggered(index: 4))
		}
		.padding(.top, 2)
	}
}

// MARK: - 02 Engine

private struct EngineStep: View {
	@ObservedObject var model: OnboardingModel

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			ForEach(EngineID.allCases) { engine in
				let check = model.engines[engine] ?? .checking
				ZenRow(
					title: engine.title, subtitle: check.detail(engine: engine),
					isSelected: model.chosenEngine == engine && check.isReady,
					leading: { EngineDot(color: engine.color) },
					trailing: { trailing(engine: engine, check: check) }
				)
				.contentShape(Rectangle())
				.onTapGesture { model.choose(engine: engine) }
			}
			FinePrint("Install both and say “ask ChatGPT” to switch mid-thread.")
				.padding(.horizontal, 4).padding(.vertical, 2)
		}
	}

	@ViewBuilder private func trailing(engine: EngineID, check: EngineCheck) -> some View {
		switch check {
		case .checking, .signingIn:
			ProgressView().controlSize(.small)
		case .installing:
			// The installer may have failed or been closed: a spinner alone left nothing to press.
			HStack(spacing: 8) {
				ProgressView().controlSize(.small)
				Button("Retry") { model.install(engine: engine) }.buttonStyle(.zen(.chip))
			}
		case .missing:
			Button("Install") { model.install(engine: engine) }.buttonStyle(.zen(.chip))
		case .signedOut:
			Button("Sign in") { model.signIn(engine: engine) }.buttonStyle(.zen(.chipPrimary))
		case .ready:
			ZenRadio(isOn: model.chosenEngine == engine)
		}
	}
}

// MARK: - 03 Permissions

private struct PermissionsStep: View {
	@ObservedObject var model: OnboardingModel
	@ObservedObject var settings: SettingsModel

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			ForEach(OnboardingModel.permissionRows) { permission in
				ZenRow(title: permission.title, subtitle: purpose(permission)) {
					if settings.permissions.isGranted(permission: permission) {
						StatusWord(text: "Ready")
					} else {
						Button("Grant") { model.grant(permission: permission) }
							.buttonStyle(.zen(isFirstMissing(permission) ? .chipPrimary : .chip))
					}
				}
			}
			ZenRow(title: "Automation", subtitle: "Asked per app, the first time it's used") {
				StatusWord(text: "Later", tone: .neutral)
			}
		}
	}

	private func purpose(_ permission: MacPermission) -> String {
		switch permission {
		case .microphone: return "Hears you while \(model.talkKey.label) is held"
		case .accessibility: return "Click, type and read the \(model.talkKey.label) key"
		case .screenRecording: return "Only when a request needs your screen"
		default: return permission.purpose
		}
	}

	private func isFirstMissing(_ permission: MacPermission) -> Bool {
		OnboardingModel.permissionRows.first { !settings.permissions.isGranted(permission: $0) } == permission
	}
}

// MARK: - 04 The fn key

private struct FnKeyStep: View {
	@ObservedObject var model: OnboardingModel

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			HStack(spacing: 16) {
				GlobeKeyCap(isLit: model.isTalkKeyFree)
				VStack(alignment: .leading, spacing: 4) {
					PixelText("Press Globe key to", size: 20)
					PixelText(
						"Now: \(model.fnUsage.title)", size: 20,
						color: model.isTalkKeyFree ? ZenColor.mint : ZenColor.warn)
					PixelText("Needs: Do nothing", size: 20, color: ZenColor.mint)
				}
			}
			.padding(16)
			.frame(maxWidth: .infinity, alignment: .leading)
			.background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ZenColor.recess))
			FinePrint(
				"System Settings → Keyboard → Press 🌐 key to. No fn key on your keyboard? Pick right ⌘ instead. Zen checks this live and moves on by itself."
			)
			.padding(.horizontal, 4).padding(.vertical, 2)
			Button("> Use right ⌘ instead") { model.useRightCommandInstead() }
				.buttonStyle(.plain).font(ZenFont.pixel(18)).foregroundStyle(Color(hex: 0x8FD8FF))
				.padding(.horizontal, 4)
		}
	}
}

private struct GlobeKeyCap: View {
	var isLit: Bool
	var body: some View {
		VStack(alignment: .leading) {
			Text("fn").font(ZenFont.pixel(20)).foregroundStyle(isLit ? ZenColor.ink : ZenColor.dial)
			Spacer()
			Image(systemName: "globe").font(.system(size: 13)).foregroundStyle(isLit ? ZenColor.ink : ZenColor.dialDim)
		}
		.padding(8)
		.frame(width: 64, height: 64, alignment: .leading)
		.background(
			RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isLit ? ZenColor.sky : ZenColor.chip)
				.overlay(alignment: .bottom) {
					Rectangle().fill(isLit ? ZenColor.sky.opacity(0.6) : ZenColor.borderStrong).frame(height: 4)
				}
				.clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous)))
	}
}

// MARK: - 05 Voice

private struct VoiceStep: View {
	@ObservedObject var model: OnboardingModel
	@ObservedObject var settings: SettingsModel
	@ObservedObject var voices: VoiceModels

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			ForEach(VoiceModels.Model.allCases) { item in
				ZenRow(title: item.title, subtitle: voices.detail(item)) {
					switch voices.state(item) {
					case .ready: StatusWord(text: "Ready")
					case .failed:
						Button("Retry") { voices.startAll() }.buttonStyle(.zen(.chip))
					case .preparing: StatusWord(text: "Getting ready", tone: .neutral)
					case .waiting, .downloading:
						SegmentedProgress(
							fraction: voices.state(item).fraction,
							color: item == .speaking ? ZenColor.blush : ZenColor.sky
						)
						.frame(width: 110)
					}
				}
			}
			SectionLabel("Pick my voice").padding(.top, 6).padding(.horizontal, 2)
			HStack(spacing: 6) {
				ForEach(KokoroTextToSpeech.zenVoices, id: \.id) { voice in
					let isOn = settings.config.textToSpeech.kokoro.voice == voice.id
					Button("> \(voice.name)") {
						settings.config.textToSpeech.provider = .kokoro
						settings.config.textToSpeech.kokoro.voice = voice.id
						settings.toggleSample(text: "Hi, I'm Zen. This is how I'll sound.")
					}
					.buttonStyle(.zen(isOn ? .chipPrimary : .chip))
				}
			}
		}
	}
}

// MARK: - 06 First task

private struct FirstTaskStep: View {
	@ObservedObject var model: OnboardingModel

	var body: some View {
		VStack(spacing: 14) {
			BigKeyCap(label: model.talkKey.label, isDown: model.isTalkKeyDown)
			VStack(spacing: 2) {
				if model.isTalkKeyDown {
					PixelText("Got it! Let go…", size: 22, color: Color(hex: 0x8FD8FF))
					FinePrint("Live check that the key reaches Zen", color: ZenColor.muted)
				} else {
					PixelText("Hold \(model.talkKey.label) and say", size: 22)
					PixelText("“What's on my calendar today?”", size: 22, color: Color(hex: 0x8FD8FF))
				}
			}
			.multilineTextAlignment(.center)
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity)
		.background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ZenColor.recess))
	}
}

private struct BigKeyCap: View {
	let label: String
	var isDown: Bool
	var body: some View {
		Text(label)
			.font(ZenFont.pixel(30)).foregroundStyle(ZenColor.ink)
			.padding(10)
			.frame(width: 84, height: 84, alignment: .bottomLeading)
			.background(
				RoundedRectangle(cornerRadius: 12, style: .continuous).fill(isDown ? ZenColor.sky : ZenColor.dial)
					.overlay(alignment: .bottom) {
						Rectangle().fill(ZenColor.sky).frame(height: isDown ? 2 : 6)
					}
					.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
			)
			.offset(y: isDown ? 4 : 0)
			.animation(.spring(response: 0.18, dampingFraction: 0.6), value: isDown)
	}
}

// MARK: - All set (board 12)

private struct AllSetView: View {
	@ObservedObject var model: OnboardingModel

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			Spacer()
			ZenMascotView(mood: .happy).frame(width: 72, height: 72)
			PixelText("You're all set.", size: 30, tracking: 0.02)
			VStack(alignment: .leading, spacing: 4) {
				summary(
					"\(model.chosenEngine.title) · voice · \(model.talkKey.label)")
				summary(model.permissionSummary)
			}
			Spacer()
			Text("Hold \(model.talkKey.label) and say hi")
				.font(ZenFont.pixel(20)).textCase(.uppercase).foregroundStyle(ZenColor.ink)
				.frame(maxWidth: .infinity).frame(height: 38)
				.background(RoundedRectangle(cornerRadius: 10).fill(ZenColor.dial))
		}
		.padding(28)
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
		.background(ZenColor.window)
		.overlay { PixelConfetti() }
	}

	private func summary(_ text: String) -> some View {
		HStack(spacing: 6) {
			Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(ZenColor.mint)
			PixelText(text, size: 17, color: ZenColor.dialDim)
		}
	}
}

/// A burst of square pixels in Zen's colours.
struct PixelConfetti: View {
	@State private var start = Date()
	/// Every pixel has faded. The window closes soon after, but it's kept: they went on being drawn, unseen, 30 times a
	/// second until Zen was next started.
	@State private var isOver = false
	@State private var isOnScreen = true
	private static let seconds = 3.0
	private static let colors = [ZenColor.sky, ZenColor.lilac, ZenColor.blush, ZenColor.amber, ZenColor.mint]

	var body: some View {
		if !NotchMotion.isReduced {
			TimelineView(.animation(minimumInterval: 1.0 / 30, paused: isOver || !isOnScreen)) { ctx in
				Canvas { gc, size in
					guard !isOver else { return }
					let t = ctx.date.timeIntervalSince(start)
					for i in 0..<28 {
						let seed = Double(i) * 12.9898
						let x = (sin(seed) * 0.5 + 0.5) * size.width
						let speed = 40 + (cos(seed * 1.7) * 0.5 + 0.5) * 70
						let y = -10 + t * speed + (sin(seed * 2.3) * 0.5 + 0.5) * size.height * 0.35
						guard y < size.height * 0.6 else { continue }
						let s: CGFloat = i % 3 == 0 ? 6 : 4
						gc.fill(
							Path(CGRect(x: x, y: y, width: s, height: s)),
							with: .color(Self.colors[i % Self.colors.count].opacity(max(0, 1 - t / Self.seconds))))
					}
				}
			}
			.readsOnScreen($isOnScreen)
			.task {
				try? await Task.sleep(for: .seconds(Self.seconds))
				isOver = true
			}
			.allowsHitTesting(false)
			.accessibilityHidden(true)
		}
	}
}
