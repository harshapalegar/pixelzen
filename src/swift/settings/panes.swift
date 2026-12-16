import AppKit
import CoreAudio
import ServiceManagement
import SwiftUI

// MARK: - General

struct GeneralPane: View {
	@ObservedObject var model: SettingsModel
	@ObservedObject private var updates = UpdateChecker.shared
	@AppStorage("settingsPane") private var paneRaw = Pane.general.rawValue

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			quickOverview
			TalkingGroup(model: model)
			SettingsGroup(title: "Notch", icon: "menubar.rectangle") {
				SettingsRow("Display", icon: "display", help: "Where the island appears") {
					Select(
						options: NotchDisplay.allCases.map { SelectOption(id: $0.rawValue, title: $0.title) },
						selection: Binding(
							get: { model.config.notchDisplay.rawValue },
							set: { model.config.notchDisplay = NotchDisplay(rawValue: $0) ?? .followPointer }),
						width: 170)
				}
				SettingsRow(
					"Island size", icon: "rectangle.compress.vertical",
					help: "Slim pill while listening; replies always expand"
				) {
					IconSegmented(
						options: [
							.init(
								value: IslandSize.compact, symbol: "rectangle.compress.vertical", label: "Compact",
								help: "Slim pill while you talk"),
							.init(
								value: IslandSize.comfy, symbol: "rectangle.expand.vertical", label: "Comfy",
								help: "Full voice card while you talk"),
						],
						selection: $model.config.islandSize)
				}
				SettingsRow(
					"Peek from notch", icon: "eye",
					help: "Zen's eyes blink out now and then while idle"
				) {
					Toggle("", isOn: $model.config.isNotchPeekEnabled).labelsHidden()
				}
				SettingsRow(
					"Trackpad taps", icon: "hand.tap",
					help: "Light taps when Zen listens, asks, yields or finishes"
				) {
					Toggle("", isOn: $model.config.isHapticsEnabled).labelsHidden()
				}
			}
			PetSettingsGroup(model: model)
			SettingsGroup(title: "App", icon: "app", footer: model.launchError) {
				SettingsRow("Launch at login", icon: "power") {
					Toggle(
						"", isOn: Binding(get: { model.isLaunchingAtLogin }, set: { model.setLaunchAtLogin(isOn: $0) })
					)
					.labelsHidden()
				}
				SettingsRow("Install updates", icon: "arrow.down.circle", help: updateHelp) {
					HStack(spacing: 8) {
						if updates.status == .ready {
							IconActionButton(symbol: "arrow.clockwise", title: "Restart", isProminent: true) {
								updates.install()
							}
						}
						Toggle("", isOn: $model.config.isAutoUpdateEnabled).labelsHidden()
					}
				}
				SettingsRow(
					"Menu bar icon", icon: "menubar.arrow.up.rectangle",
					help: "Optional icon beside the notch"
				) {
					Toggle("", isOn: $model.config.isMenuBarIconShown).labelsHidden()
				}
				SettingsRow("Setup guide", icon: "checklist", help: "Re-run onboarding anytime") {
					IconActionButton(symbol: "arrow.up.forward", title: "Open") { model.onRunSetup?() }
				}
				SettingsRow(
					"First run", icon: "sparkles",
					help: "Practice talking, pointing, showing and dictation"
				) {
					IconActionButton(symbol: "arrow.counterclockwise", title: "Replay the first run") {
						model.replayFirstRun()
					}
				}
			}
		}
		.onAppear { model.refreshLaunchAtLogin() }
		.onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
			model.refreshLaunchAtLogin()
		}
	}

	/// Three calm monochrome overview cards at the top of General.
	private var quickOverview: some View {
		HStack(spacing: 10) {
			VStack(alignment: .leading, spacing: 10) {
				HStack {
					Image(systemName: "mic").font(.system(size: 14, weight: .medium))
						.foregroundStyle(model.config.dictation.holdTalksToZen ? ZenColor.dial : ZenColor.muted)
					Spacer()
					if model.config.dictation.holdTalksToZen {
						KeyCaps(glyphs: model.config.dictation.talkGlyphs, size: 10)
					} else if let shortcut = model.config.shortcuts.talk {
						KeyCaps(glyphs: shortcut.glyphs, size: 10)
					} else {
						StatusPill(text: "Off", tone: .neutral)
					}
				}
				VStack(alignment: .leading, spacing: 2) {
					PixelText("Talk to Zen", size: 17)
					Text(
						model.config.dictation.holdTalksToZen
							? "Hold anywhere"
							: model.config.shortcuts.talk != nil ? "Press shortcut" : "Hold key off"
					)
					.font(.system(size: 11)).foregroundStyle(ZenColor.muted)
				}
			}
			.padding(13)
			.frame(maxWidth: .infinity, alignment: .leading)
			.background(UI.surface, in: RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous))
			.overlay(RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous).strokeBorder(UI.cardBorder))

			Button {
				withAnimation(.easeOut(duration: 0.14)) { paneRaw = Pane.dictation.rawValue }
			} label: {
				VStack(alignment: .leading, spacing: 10) {
					HStack {
						Image(systemName: "text.cursor").font(.system(size: 14, weight: .medium))
							.foregroundStyle(model.config.dictation.isEnabled ? ZenColor.dial : ZenColor.muted)
						Spacer()
						if model.config.dictation.isEnabled {
							KeyCaps(glyphs: model.config.dictation.dictateGlyphs, size: 10)
						} else {
							StatusPill(text: "Off", tone: .neutral)
						}
					}
					VStack(alignment: .leading, spacing: 2) {
						PixelText("Dictation", size: 17)
						Text(model.config.dictation.isEnabled ? "Type anywhere" : "Click to configure")
							.font(.system(size: 11)).foregroundStyle(ZenColor.muted)
					}
				}
				.padding(13)
				.frame(maxWidth: .infinity, alignment: .leading)
				.background(UI.surface, in: RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous))
				.overlay(RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous).strokeBorder(UI.cardBorder))
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.help("Open Dictation settings")

			Button {
				withAnimation(.easeOut(duration: 0.18)) { model.config.pet.enabled.toggle() }
			} label: {
				let isPet = model.config.pet.enabled
				VStack(alignment: .leading, spacing: 10) {
					HStack {
						ZenMascotView(mood: isPet ? .happy : .awake, isAnimating: false).frame(width: 24, height: 24)
						Spacer()
						StatusPill(
							text: isPet ? "Desktop" : "Notch",
							symbol: isPet ? "macwindow.on.rectangle" : "menubar.rectangle",
							tone: isPet ? .live : .neutral)
					}
					VStack(alignment: .leading, spacing: 2) {
						PixelText("Zen Home", size: 17)
						Text(isPet ? "Out on desktop" : "Docked in notch").font(.system(size: 11)).foregroundStyle(
							ZenColor.muted)
					}
				}
				.padding(13)
				.frame(maxWidth: .infinity, alignment: .leading)
				.background(UI.surface, in: RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous))
				.overlay(
					RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
						.strokeBorder(isPet ? ZenColor.sky.opacity(0.45) : UI.cardBorder)
				)
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.help(model.config.pet.enabled ? "Send Zen back to the notch" : "Let Zen out onto your desktop")
		}
	}

	private var updateHelp: String {
		let version = updates.available?.version ?? ""
		switch updates.status {
		case .ready: return "\(version) ready · installs quietly when idle"
		case .downloading: return "Downloading \(version)…"
		case .manual(let why): return why
		case .idle, .checking, .upToDate, .installing: return "Quiet background updates when idle"
		}
	}
}

private struct TalkingGroup: View {
	@ObservedObject var model: SettingsModel

	private var wakeEnabled: Binding<Bool> {
		Binding(
			get: { model.config.wake.isEnabled },
			set: { isOn in
				withAnimation(.easeOut(duration: 0.18)) {
					model.config.wake.isEnabled = isOn
					model.config.wake.hasOffered = true
				}
			})
	}

	var body: some View {
		SettingsGroup(title: "Talking", icon: "waveform") {
			SettingsRow("Talk key", icon: "keyboard", help: "Hold anywhere and speak; release to send") {
				Select(
					options: DictationKey.allCases.map {
						SelectOption(
							id: $0.rawValue, title: $0.title,
							subtitle: $0 == .fn ? "The Globe key on Apple keyboards" : "Held on its own")
					},
					selection: Binding(
						get: { model.config.dictation.key.rawValue },
						set: {
							let picked = DictationKey(rawValue: $0) ?? .option
							model.config.dictation.key = picked
							if model.config.dictation.dictationKey == picked {
								model.config.dictation.dictationKey = picked == .rightOption ? .fn : .rightOption
							} else if picked == .rightShift, model.config.dictation.holdTalksToZen,
								model.config.dictation.dictationKey == nil
							{
								model.config.dictation.dictationKey = .rightOption
							}
						}),
					width: 170)
			}
			SettingsRow(
				"Hands-free lock", icon: "lock.open",
				help: "Double-tap key to keep talking · tap again to send"
			) {
				Toggle("", isOn: $model.config.dictation.isDoubleTapLockEnabled).labelsHidden()
			}
			SettingsRow(
				"“Hey Zen”", icon: "waveform.and.person.filled",
				help: "Wake by voice, completely on-device",
				info:
					"Doesn't hear over loud video/music yet: hold \(model.config.dictation.talkLabel) then. Keeps the mic open locally (macOS shows the orange dot)."
			) {
				Toggle("", isOn: wakeEnabled).labelsHidden()
			}
			if model.config.wake.isEnabled {
				SubSettings {
					SettingsRow("Status", icon: "dot.radiowaves.left.and.right", help: model.wakeStatus.line) {
						StatusPill(
							text: model.wakeStatus.isListening ? "Listening" : "Paused",
							symbol: model.wakeStatus.isListening ? "waveform" : "pause",
							tone: model.wakeStatus.isListening ? .ready : .warn)
					}
					SettingsRow(
						"“Zen, ...” works too", icon: "text.bubble",
						help: "Name alone with a pause · may trigger more easily"
					) {
						Toggle("", isOn: $model.config.wake.isRelaxed).labelsHidden()
					}
					SettingsRow("Pause during calls", icon: "phone", help: "Steps aside while another app uses the mic")
					{
						Toggle("", isOn: $model.config.wake.pausesForOtherApps).labelsHidden()
					}
					SettingsRow(
						"Headset mic", icon: "headphones",
						help: "Fallback when Bluetooth is the only mic",
						info: "Keeps Bluetooth headphones in call mode while waiting."
					) {
						Toggle("", isOn: $model.config.wake.allowsHeadsetMic).labelsHidden()
					}
				}
			}
			SettingsRow(
				"Follow-up window", icon: "bubble.left.and.bubble.right",
				help: "Keep listening after replies · say “thanks” to finish"
			) {
				Select(
					options: FollowUpMode.allCases.map {
						SelectOption(id: $0.rawValue, title: $0.title, subtitle: $0.subtitle)
					},
					selection: Binding(
						get: { model.config.followUp.rawValue },
						set: { model.config.followUp = FollowUpMode(rawValue: $0) ?? .always }),
					width: 170)
			}
			SettingsRow(
				"Pause before send", icon: "timer",
				help: "Silence length before hands-free sends",
				info:
					"Waits longer if you stop mid-sentence or trail off on “and…”. Holding the key always sends on release."
			) {
				IconSegmented(
					options: [
						.init(value: 0.6, symbol: "hare", label: "Quick", help: "0.6 s pause"),
						.init(value: 0.8, symbol: "gauge.medium", label: "Normal", help: "0.8 s pause"),
						.init(value: 1.5, symbol: "tortoise", label: "Relaxed", help: "1.5 s pause"),
					],
					selection: $model.config.pauseBeforeSending)
			}
			SettingsRow(
				"Interrupt by voice", icon: "hand.raised",
				help: "Talk over Zen to stop and redirect",
				info: "With headphones, uses the Mac's mic (or headset mic with the lid closed)."
			) {
				Toggle("", isOn: $model.config.isInterruptByVoiceEnabled).labelsHidden()
			}
		}
	}
}

struct OtherAudioGroup: View {
	@ObservedObject var model: SettingsModel

	var body: some View {
		let behavior = model.config.otherAudio
		let needsGrant =
			(behavior == .lower || behavior == .mute) && !model.permissions.isGranted(permission: .systemAudio)
		SettingsGroup(title: "Other apps' sound", icon: "speaker.wave.2") {
			SettingsRow("During voice", icon: "music.note", help: "Music and videos while you or Zen speak") {
				Select(
					options: OtherAudioBehavior.allCases.map {
						SelectOption(id: $0.rawValue, title: $0.title, subtitle: $0.subtitle)
					},
					selection: Binding(
						get: { model.config.otherAudio.rawValue },
						set: { model.config.otherAudio = OtherAudioBehavior(rawValue: $0) ?? .lower }),
					width: 170)
			}
			if behavior == .lower {
				SettingsRow("Duck level", icon: "speaker.wave.1") {
					ValueSlider(value: $model.config.otherAudioLevel, range: 0.05...0.8, step: 0.05) {
						"\(Int(($0 * 100).rounded()))%"
					}
				}
			}
			if needsGrant {
				SettingsRow(
					MacPermission.systemAudio.title, icon: MacPermission.systemAudio.icon,
					help: "Required by macOS to lower other apps' audio"
				) {
					PermissionControl(model: model, permission: .systemAudio)
				}
			}
		}
	}
}

// MARK: - AI (Official Claude starburst & OpenAI hexagonal blossom logos)

struct AIPane: View {
	@ObservedObject var model: SettingsModel
	@State private var checks: [EngineID: EngineCheck] = [.claude: .checking, .chatgpt: .checking]

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			ForEach(EngineID.allCases) { engine in
				EngineCard(model: model, engine: engine, check: checks[engine] ?? .checking) { refresh() }
			}
			SettingsGroup(title: "Switching", icon: "arrow.triangle.2.circlepath") {
				SettingsRow("Switch by voice", icon: "mic", help: "Say “ask ChatGPT” or “ask Claude” mid-thread") {
					Toggle("", isOn: $model.config.isVoiceSwitchEnabled).labelsHidden()
				}
				SettingsRow(
					"Auto fallback", icon: "arrow.triangle.branch", help: "Offer the other engine on plan limit"
				) {
					Toggle("", isOn: $model.config.isEngineFallbackEnabled).labelsHidden()
				}
			}
			if model.config.engine == .claude { UsageCard(model: model) }
			FoldedGroup(title: "Advanced", icon: "wrench.and.screwdriver", detail: "Instructions, MCP & skills") {
				InstructionsEditor(model: model)
				MCPServersSection(model: model)
				SkillsSection(model: model)
			}
		}
		.onAppear { refresh() }
		.onReceive(Timer.publish(every: 4, on: .main, in: .common).autoconnect()) { _ in
			refresh(onlyNotReady: true)
		}
	}

	private func refresh(onlyNotReady: Bool = false) {
		for engine in EngineID.allCases where !onlyNotReady || checks[engine]?.isReady != true {
			Task { @MainActor in
				let check = await Engines.check(engine: engine)
				if checks[engine] != check { checks[engine] = check }
			}
		}
	}
}

private struct EngineCard: View {
	@ObservedObject var model: SettingsModel
	let engine: EngineID
	let check: EngineCheck
	let refresh: () -> Void

	@State private var models: [CodexCLI.Model] = []
	@State private var modelLoadFailed = false
	private var selectedModel: CodexCLI.Model? { models.first { $0.id == model.config.codexModel } }
	private var isDefault: Bool { model.config.engine == engine }

	private var logoColor: Color {
		guard isDefault else { return ZenColor.dialDim }
		return engine == .claude ? BrandLogo.claudeBrandColor : ZenColor.dial
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 12) {
			HStack(spacing: 12) {
				ZStack {
					RoundedRectangle(cornerRadius: 9, style: .continuous)
						.fill(Color.white.opacity(isDefault ? 0.08 : 0.04))
					RoundedRectangle(cornerRadius: 9, style: .continuous)
						.strokeBorder(Color.white.opacity(isDefault ? 0.14 : 0.07), lineWidth: 1)
					BrandLogo.engine(engine, size: 20, color: logoColor)
				}
				.frame(width: 36, height: 36)

				VStack(alignment: .leading, spacing: 2) {
					PixelText(engine.title, size: 21)
					Text(check.detail(engine: engine)).font(UI.caption).foregroundStyle(ZenColor.muted)
				}
				Spacer()
				if isDefault {
					StatusPill(text: "Default", symbol: "checkmark", tone: .live)
				} else if check.isReady {
					IconActionButton(symbol: "checkmark", title: "Use Default") { model.config.engine = engine }
				}
			}

			switch check {
			case .missing:
				IconActionButton(symbol: "arrow.down.circle", title: "Install \(engine.cliName)", isProminent: true) {
					Terminal.run(command: Engines.installCommand(engine: engine))
				}
			case .signedOut:
				IconActionButton(symbol: "person.badge.key", title: "Sign in", isProminent: true) {
					Terminal.run(command: Engines.signInCommand(engine: engine))
				}
			case .checking, .installing, .signingIn:
				EmptyView()
			case .ready:
				Rectangle().fill(UI.hairline).frame(height: 1)
				HStack(spacing: 10) {
					Image(systemName: "cpu").font(.system(size: 12, weight: .medium)).foregroundStyle(ZenColor.muted)
					modelPicker
					Spacer()
					Image(systemName: "gauge.with.needle").font(.system(size: 12, weight: .medium))
						.foregroundStyle(ZenColor.muted).help("Reasoning effort")
					if engine == .claude {
						IconSegmented(
							options: [
								.init(value: ClaudeEffort.medium, symbol: "bolt", label: "Med", help: "Medium effort"),
								.init(value: ClaudeEffort.high, symbol: "flame", label: "High", help: "High effort"),
								.init(value: ClaudeEffort.max, symbol: "sparkles", label: "Max", help: "Max effort"),
							],
							selection: $model.config.claudeEffort)
					} else if let selectedModel, !selectedModel.supportedReasoningLevels.isEmpty {
						Select(
							options: selectedModel.supportedReasoningLevels.map {
								SelectOption(id: $0.effort, title: $0.effort)
							},
							selection: $model.config.codexEffort, width: 94)
					} else {
						StatusPill(text: "Auto", tone: .neutral)
					}
				}
				if engine == .chatgpt, modelLoadFailed {
					IconActionButton(symbol: "arrow.clockwise", title: "Reload models") { Task { await loadModels() } }
				}
			}
		}
		.padding(15)
		.background(
			RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
				.fill(isDefault ? UI.surfaceElevated : UI.surface)
		)
		.overlay(
			RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
				.strokeBorder(
					isDefault ? Color.white.opacity(0.20) : UI.cardBorder, lineWidth: isDefault ? 1.2 : 1)
		)
		.task(id: check.isReady) { if engine == .chatgpt, check.isReady { await loadModels() } }
	}

	@ViewBuilder private var modelPicker: some View {
		switch engine {
		case .claude:
			Select(
				options: ClaudeModel.allCases.map {
					SelectOption(id: $0.rawValue, title: $0.title.replacingOccurrences(of: "Claude ", with: ""))
				},
				selection: Binding(
					get: { model.config.claudeModel.rawValue },
					set: { model.config.claudeModel = ClaudeModel(rawValue: $0) ?? .opus }),
				width: 145)
		case .chatgpt:
			Select(
				options: [SelectOption(id: "", title: "Codex default")]
					+ models.map { SelectOption(id: $0.id, title: $0.displayName) },
				selection: Binding(get: { model.config.codexModel }, set: { selectModel($0) }), width: 165)
		}
	}

	@MainActor private func loadModels() async {
		let choices = await CodexCLI.models()
		guard !Task.isCancelled else { return }
		modelLoadFailed = choices.isEmpty
		guard !choices.isEmpty else { return }
		models = choices
		selectModel(selectedModel?.id ?? "")
	}

	private func selectModel(_ id: String) {
		var config = model.config
		config.codexModel = id
		if let choice = models.first(where: { $0.id == id }),
			!choice.supportedReasoningLevels.contains(where: { $0.effort == config.codexEffort })
		{
			config.codexEffort = choice.defaultReasoningLevel ?? ""
		}
		if model.config != config { model.config = config }
	}
}

// MARK: - Voice

struct VoicePane: View {
	@ObservedObject var model: SettingsModel
	@ObservedObject private var voices = VoiceModels.shared
	@ObservedObject private var inputs = InputDeviceList.shared
	@State private var modelsSize = ""

	private static let systemVoice = SelectOption(
		id: "system", title: "macOS voice", subtitle: "The system voice, no download", icon: "apple.logo")

	private var microphone: Binding<String> {
		Binding(get: { model.config.microphone ?? "" }, set: { model.config.microphone = $0.isEmpty ? nil : $0 })
	}

	private var silentHelp: String {
		let help = "Show replies visually without speaking"
		guard model.config.isSilentMode, let until = model.config.silentModeUntil, until > Date() else { return help }
		return help + " · until \(until.formatted(date: .omitted, time: .shortened))"
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			voiceStudioCard
			SettingsGroup(title: "Hearing", icon: "ear") {
				SettingsRow("Speech to text", icon: "waveform", help: "Parakeet TDT v3 · 0.5 GB · on-device") {
					Select(
						options: SpeechToTextProviders.all.map {
							SelectOption(id: $0.id.rawValue, title: $0.title, icon: $0.icon)
						},
						selection: $model.config.speechToText.provider.rawValue, width: 185)
				}
				SettingsRow("Microphone", icon: "mic", help: "Built-in keeps Bluetooth headphones in full quality") {
					Select(
						options: MicrophoneOptions.with(chosen: model.config.microphone, in: inputs.options),
						selection: microphone, width: 185)
				}
				SettingsRow("Silence detection", icon: "waveform.path.ecg", help: "Silero VAD · ends hands-free turns")
				{
					modelStatus(.silence)
				}
			}
			OtherAudioGroup(model: model)
			HStack(spacing: 10) {
				RowIcon(symbol: "internaldrive")
				PixelText(
					modelsSize.isEmpty ? "Local voice models" : "Models use \(modelsSize) on this Mac",
					size: 16, color: ZenColor.muted, tracking: 0.04)
				Spacer()
				IconActionButton(symbol: "folder", title: "Finder", help: "Reveal local voice models in Finder") {
					let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
					NSWorkspace.shared.open(support.appendingPathComponent("FluidAudio/Models"))
				}
			}
			.padding(.horizontal, 16)
			.padding(.vertical, 10)
			.background(UI.surface, in: RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous))
			.overlay(RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous).strokeBorder(UI.cardBorder))
			if let note = model.sampleNote {
				HStack(spacing: 6) {
					Image(systemName: "info.circle").font(.system(size: 11)).foregroundStyle(ZenColor.amber)
					Text(note).font(UI.caption).foregroundStyle(ZenColor.amber)
				}
				.padding(.horizontal, 4)
			}
		}
		.onAppear {
			voices.startAll()
			Task.detached {
				let bytes = VoiceModels.bytesOnDisk()
				let text = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
				await MainActor.run { modelsSize = text }
			}
		}
	}

	private var voiceStudioCard: some View {
		SettingsGroup(title: "Speaking", icon: "speaker.wave.3") {
			SettingsRow("Zen's voice", icon: "person.wave.2", help: "Kokoro-82M · 0.4 GB · local") {
				HStack(spacing: 8) {
					Button {
						model.toggleSample(text: "Hi, I'm Zen. What can I do for you today?")
					} label: {
						Image(systemName: model.sample.isBusy ? "stop.fill" : "play.fill")
							.font(.system(size: 10.5, weight: .bold))
							.foregroundStyle(model.sample.isBusy ? ZenColor.ink : ZenColor.dial)
							.frame(width: 28, height: 28)
							.background(
								Circle().fill(model.sample.isBusy ? ZenColor.sky : ZenColor.buttonDark)
							)
							.overlay(
								Circle().strokeBorder(
									model.sample.isBusy ? .clear : UI.fieldStroke, lineWidth: 1)
							)
							.contentShape(Circle())
					}
					.buttonStyle(.plain)
					.help(model.sample.isBusy ? "Stop voice preview" : "Preview voice")
					.accessibilityLabel(model.sample.isBusy ? "Stop preview" : "Play preview")

					Select(
						options: KokoroTextToSpeech.voices.map {
							SelectOption(id: $0.id, title: $0.name, subtitle: $0.detail, icon: "person.wave.2")
						} + [Self.systemVoice],
						selection: Binding(
							get: {
								model.config.textToSpeech.provider == .system
									? Self.systemVoice.id : model.config.textToSpeech.kokoro.voice
							},
							set: { choice in
								if choice == Self.systemVoice.id {
									model.config.textToSpeech.provider = .system
								} else {
									model.config.textToSpeech.provider = .kokoro
									model.config.textToSpeech.kokoro.voice = choice
								}
							}),
						width: 140)
				}
			}
			SettingsRow("Speed", icon: "gauge.medium", help: "Speaking rate") {
				ValueSlider(value: $model.config.textToSpeech.speed, range: VoiceSpeed.range, step: 0.05) {
					VoiceSpeed.label($0)
				}
			}
			SettingsRow("Silent mode", icon: "speaker.slash", help: silentHelp) {
				Toggle("", isOn: $model.config.isSilentMode).labelsHidden()
			}
		}
	}

	@ViewBuilder private func modelStatus(_ item: VoiceModels.Model) -> some View {
		switch voices.state(item) {
		case .ready: StatusPill(text: "Ready", symbol: "checkmark", tone: .ready)
		case .failed:
			IconActionButton(symbol: "arrow.clockwise", title: "Retry", tint: ZenColor.amber) { voices.startAll() }
		case .preparing: StatusPill(text: "Loading", tone: .neutral, isSpinning: true)
		case .waiting, .downloading: SegmentedProgress(fraction: voices.state(item).fraction).frame(width: 90)
		}
	}
}

@MainActor final class InputDeviceList: ObservableObject {
	static let shared = InputDeviceList()
	@Published private(set) var options = MicrophoneOptions.all()

	private init() {
		var address = AudioObjectPropertyAddress(
			mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
			mElement: kAudioObjectPropertyElementMain)
		AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) {
			[weak self] _, _ in
			MainActor.assumeIsolated { self?.refresh() }
		}
	}

	func refresh() {
		let fresh = MicrophoneOptions.all()
		if fresh != options { options = fresh }
	}
}

enum MicrophoneOptions {
	static func all() -> [SelectOption] {
		var options = [
			SelectOption(id: "", title: "System default", subtitle: "Whatever macOS uses for input", icon: "mic"),
			SelectOption(
				id: MicrophoneChoice.builtIn, title: "Built-in", subtitle: "Recommended with Bluetooth",
				icon: "laptopcomputer"),
		]
		for device in AudioCapture.inputDevices() where !device.isBuiltIn {
			options.append(
				SelectOption(
					id: device.uid, title: device.name, subtitle: device.isBluetooth ? "Bluetooth" : "",
					icon: device.isBluetooth ? "headphones" : "mic"))
		}
		return options
	}

	static func with(chosen uid: String?, in options: [SelectOption]) -> [SelectOption] {
		guard let uid, !uid.isEmpty, !options.contains(where: { $0.id == uid }) else { return options }
		return options + [
			SelectOption(id: uid, title: "Not connected", subtitle: "The mic you chose", icon: "mic.slash")
		]
	}
}

// MARK: - Privacy

struct PrivacyPane: View {
	@ObservedObject var model: SettingsModel

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			PermissionsBanner(model: model)
			TrustSection(model: model)
			SettingsGroup(title: "Capabilities", icon: "hand.point.up.left") {
				SettingsRow(
					"Mac control", icon: "cursorarrow.click.2",
					help: "Read apps, move Zen's pointer, click and type. Move your mouse any time to take over.",
					info: "Shell commands and AppleScript always follow the trust level above."
				) {
					HStack(spacing: 8) {
						if model.config.screenAccess != .off, !model.permissions.isGranted(permission: .accessibility) {
							PermissionControl(model: model, permission: .accessibility)
						}
						Toggle(
							"",
							isOn: Binding(
								get: { model.config.screenAccess != .off },
								set: { model.config.screenAccess = $0 ? .auto : .off })
						)
						.labelsHidden()
					}
				}
				SettingsRow(
					"Pointer pace", icon: "cursorarrow.motionlines",
					help: "How fast Zen's pointer glides to what it clicks"
				) {
					IconSegmented(
						options: [
							.init(
								value: PointerPace.slow, symbol: "tortoise", label: PointerPace.slow.title,
								help: "Easy to follow"),
							.init(
								value: PointerPace.normal, symbol: "gauge.medium", label: PointerPace.normal.title,
								help: "Smooth glide"),
							.init(
								value: PointerPace.instant, symbol: "bolt", label: PointerPace.instant.title,
								help: "Jump straight there"),
						],
						selection: $model.config.pointerPace)
				}
				// Official monochrome Chrome wheel mark!
				SettingsRow(
					"Chrome", help: "Use your real Chrome with its logins",
					leading: { BrandLogo.Chrome(size: 16, color: ZenColor.dialDim).frame(width: 20, height: 20) }
				) {
					Toggle("", isOn: $model.config.isChromeEnabled).labelsHidden()
				}
				SettingsRow(
					"Screen vision", icon: "rectangle.dashed.badge.record",
					help: "Only captures when you refer to your screen"
				) {
					PermissionControl(model: model, permission: .screenRecording)
				}
			}
			PermissionsSection(model: model)
		}
	}
}

/// Apps Zen never looks at (docs/zen/SHOW-ME-PLAN.md §7): password managers always, plus the ones added here. Their
/// windows are blacked out in Zen's screenshots, and Zen can't list, read or point into them.
private struct NeverLookAtSection: View {
	@ObservedObject var model: SettingsModel

	var body: some View {
		VStack(alignment: .leading, spacing: 10) {
			HStack(spacing: 6) {
				Image(systemName: "eye.slash").font(.system(size: 10, weight: .medium)).foregroundStyle(UI.sectionLabel)
				PixelText("Never Look At", size: 15, color: UI.sectionLabel, tracking: 0.1)
			}
			.padding(.horizontal, 4)
			FlowLayout(spacing: 6) {
				chip(title: "Password managers", removable: nil)
				ForEach(model.config.trust.neverLookAt, id: \.self) { id in
					chip(title: Self.name(of: id), removable: id)
				}
				IconActionButton(symbol: "plus", title: "App", help: "Choose an app Zen never looks at") { addApp() }
			}
			Text("Blacked out in Zen's screenshots. Zen can't read, list or point into them.")
				.font(UI.caption).foregroundStyle(ZenColor.muted)
				.padding(.horizontal, 4)
		}
	}

	private func chip(title: String, removable id: String?) -> some View {
		Button {
			if let id { model.config.trust.neverLookAt.removeAll { $0 == id } }
		} label: {
			HStack(spacing: 5) {
				PixelText(title, size: 16, color: ZenColor.dial)
				if id != nil {
					Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(ZenColor.muted)
				} else {
					Image(systemName: "lock").font(.system(size: 8, weight: .bold)).foregroundStyle(ZenColor.muted)
				}
			}
			.padding(.horizontal, 10).frame(height: 28)
			.background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ZenColor.chip))
			.overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(UI.fieldStroke))
		}
		.buttonStyle(.plain)
		.disabled(id == nil)
		.help(id == nil ? "Always on" : "Remove \(title)")
	}

	/// An app's name from its bundle id, or the id when it isn't installed.
	static func name(of id: String) -> String {
		guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return id }
		return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
	}

	private func addApp() {
		let panel = NSOpenPanel()
		panel.title = "Choose an app Zen never looks at"
		panel.directoryURL = URL(fileURLWithPath: "/Applications")
		panel.allowedContentTypes = [.applicationBundle]
		panel.allowsMultipleSelection = true
		guard panel.runModal() == .OK else { return }
		for url in panel.urls {
			guard let id = Bundle(url: url)?.bundleIdentifier, !model.config.trust.neverLookAt.contains(id) else {
				continue
			}
			model.config.trust.neverLookAt.append(id)
		}
	}
}

private struct TrustSection: View {
	@ObservedObject var model: SettingsModel
	@State private var newPhrase = ""
	@State private var isAdding = false
	@FocusState private var isPhraseFocused: Bool

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			VStack(alignment: .leading, spacing: 8) {
				HStack(spacing: 6) {
					Image(systemName: "shield").font(.system(size: 10, weight: .medium)).foregroundStyle(
						UI.sectionLabel)
					PixelText("Autonomy", size: 15, color: UI.sectionLabel, tracking: 0.1)
				}
				.padding(.horizontal, 4)

				HStack(spacing: 10) {
					ForEach(TrustLevel.allCases) { level in levelCard(level: level) }
				}
			}
			if model.config.trust.level == .askForRisky {
				VStack(alignment: .leading, spacing: 10) {
					HStack(spacing: 6) {
						Image(systemName: "exclamationmark.shield").font(.system(size: 10, weight: .medium))
							.foregroundStyle(UI.sectionLabel)
						PixelText("Always Ask Before", size: 15, color: UI.sectionLabel, tracking: 0.1)
					}
					.padding(.horizontal, 4)

					FlowLayout(spacing: 6) {
						ForEach(RiskyAction.allCases) { action in
							let isOn = model.config.trust.alwaysAsk.contains(action)
							Button {
								toggle(action)
							} label: {
								HStack(spacing: 6) {
									Image(systemName: Self.icon(for: action))
										.font(.system(size: 10.5, weight: .medium))
										.foregroundStyle(isOn ? ZenColor.dial : ZenColor.faint)
									PixelText(action.title, size: 16, color: isOn ? ZenColor.dial : ZenColor.muted)
								}
								.padding(.horizontal, 10).frame(height: 28)
								.background(
									RoundedRectangle(cornerRadius: 8, style: .continuous)
										.fill(isOn ? Color.white.opacity(0.09) : ZenColor.buttonDark)
								)
								.overlay(
									RoundedRectangle(cornerRadius: 8, style: .continuous)
										.strokeBorder(isOn ? Color.white.opacity(0.20) : UI.fieldStroke, lineWidth: 1)
								)
							}
							.buttonStyle(.plain)
							.help(isOn ? "Zen asks first · click to disable" : "Click to require confirmation")
						}
						ForEach(model.config.trust.custom, id: \.self) { phrase in
							Button {
								model.config.trust.custom.removeAll { $0 == phrase }
							} label: {
								HStack(spacing: 5) {
									PixelText(phrase, size: 16, color: ZenColor.dial)
									Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(
										ZenColor.muted)
								}
								.padding(.horizontal, 10).frame(height: 28)
								.background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ZenColor.chip))
								.overlay(
									RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(UI.fieldStroke))
							}
							.buttonStyle(.plain)
							.help("Remove \(phrase)")
						}
						if isAdding {
							TextField("word or phrase", text: $newPhrase)
								.textFieldStyle(.plain).font(ZenFont.pixel(17)).frame(width: 146, height: 28)
								.padding(.horizontal, 9)
								.background(RoundedRectangle(cornerRadius: 8).fill(UI.fieldFill))
								.overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(ZenColor.sky.opacity(0.75)))
								.focused($isPhraseFocused)
								.onSubmit(addPhrase)
								.onExitCommand { cancelAdding() }
								.onChange(of: isPhraseFocused) { isFocused in if !isFocused { addPhrase() } }
						} else {
							IconActionButton(symbol: "plus", title: "Rule", help: "Add custom confirmation rule") {
								isAdding = true
								DispatchQueue.main.async { isPhraseFocused = true }
							}
						}
					}
					SettingsGroup {
						SettingsRow("Answer by voice", icon: "mic", help: "Say “yes” or “no” to confirm cards") {
							Toggle("", isOn: $model.config.trust.isAnswerByVoiceEnabled).labelsHidden()
						}
					}
				}
				.transition(.opacity.combined(with: .move(edge: .top)))
			}
			NeverLookAtSection(model: model)
			HStack(spacing: 6) {
				Image(systemName: "trash.slash").font(.system(size: 10.5)).foregroundStyle(ZenColor.muted)
				Text("Deleted files always go to Trash so you can recover them.")
					.font(UI.caption).foregroundStyle(ZenColor.muted)
			}
			.padding(.horizontal, 4)
		}
	}

	private func levelCard(level: TrustLevel) -> some View {
		let isOn = model.config.trust.level == level
		let symbol: String = {
			switch level {
			case .full: return "bolt.shield"
			case .askForRisky: return "checkmark.shield"
			case .readOnly: return "eye"
			}
		}()
		return Button {
			withAnimation(.easeOut(duration: 0.16)) { model.config.trust.level = level }
		} label: {
			VStack(alignment: .leading, spacing: 10) {
				HStack {
					Image(systemName: symbol)
						.font(.system(size: 15, weight: .medium))
						.foregroundStyle(isOn ? ZenColor.dial : ZenColor.muted)
					Spacer()
					ZenRadio(isOn: isOn)
				}
				VStack(alignment: .leading, spacing: 3) {
					PixelText(level.title, size: 18, color: isOn ? ZenColor.dial : ZenColor.dialDim)
					Text(shortDescription(for: level))
						.font(.system(size: 11)).foregroundStyle(ZenColor.muted)
						.fixedSize(horizontal: false, vertical: true)
				}
			}
			.padding(13)
			.frame(maxWidth: .infinity, minHeight: 98, alignment: .topLeading)
			.background(
				RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
					.fill(isOn ? UI.surfaceElevated : UI.surface)
			)
			.overlay(
				RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
					.strokeBorder(isOn ? ZenColor.sky.opacity(0.75) : UI.cardBorder, lineWidth: isOn ? 1.5 : 1)
			)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.help(level.subtitle)
		.accessibilityAddTraits(isOn ? .isSelected : [])
	}

	private func shortDescription(for level: TrustLevel) -> String {
		switch level {
		case .full: return "Acts immediately without asking."
		case .askForRisky: return "Confirms sensitive steps in the notch."
		case .readOnly: return level.subtitle
		}
	}

	private static func icon(for action: RiskyAction) -> String {
		switch action {
		case .moveToTrash: return "trash"
		case .sendMessages: return "message"
		case .email: return "envelope"
		case .payments: return "creditcard"
		case .sudo: return "terminal"
		case .gitPush: return "arrow.up.circle"
		}
	}

	private func toggle(_ action: RiskyAction) {
		if let i = model.config.trust.alwaysAsk.firstIndex(of: action) {
			model.config.trust.alwaysAsk.remove(at: i)
		} else {
			model.config.trust.alwaysAsk.append(action)
		}
	}

	private func addPhrase() {
		let phrase = newPhrase.trimmingCharacters(in: .whitespaces)
		if !phrase.isEmpty, !model.config.trust.custom.contains(phrase) { model.config.trust.custom.append(phrase) }
		cancelAdding()
	}

	private func cancelAdding() {
		newPhrase = ""
		isAdding = false
	}
}

struct FlowLayout: Layout {
	var spacing: CGFloat = 6

	func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
		let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
		let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
		let width = rows.map(\.width).max() ?? 0
		return CGSize(width: proposal.width ?? width, height: height)
	}

	func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
		var y = bounds.minY
		for row in arrange(width: bounds.width, subviews: subviews) {
			var x = bounds.minX
			for index in row.indices {
				let size = subviews[index].sizeThatFits(.unspecified)
				subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
				x += size.width + spacing
			}
			y += row.height + spacing
		}
	}

	private func arrange(width: CGFloat, subviews: Subviews) -> [(indices: [Int], width: CGFloat, height: CGFloat)] {
		var rows: [(indices: [Int], width: CGFloat, height: CGFloat)] = []
		var current: (indices: [Int], width: CGFloat, height: CGFloat) = ([], 0, 0)
		for index in subviews.indices {
			let size = subviews[index].sizeThatFits(.unspecified)
			let extra = current.indices.isEmpty ? size.width : current.width + spacing + size.width
			if extra > width, !current.indices.isEmpty {
				rows.append(current)
				current = ([index], size.width, size.height)
			} else {
				current = (current.indices + [index], extra, max(current.height, size.height))
			}
		}
		if !current.indices.isEmpty { rows.append(current) }
		return rows
	}
}

// MARK: - Account

private struct UpdateResultLine: View {
	@ObservedObject var updates: UpdateChecker

	var body: some View {
		Group {
			if updates.isCheckingManually {
				HStack(spacing: 6) {
					ProgressView().controlSize(.small)
					Text("Checking pixelzen.app…")
				}
			} else if let result = updates.manualResult {
				HStack(spacing: 8) {
					Text(result).fixedSize(horizontal: false, vertical: true)
					if case .manual = updates.status, updates.available != nil {
						IconActionButton(symbol: "arrow.down.circle", title: "Download") { updates.openDownload() }
					}
				}
			}
		}
		.font(UI.caption).foregroundStyle(ZenColor.muted)
		.animation(.easeOut(duration: 0.15), value: updates.manualResult)
		.animation(.easeOut(duration: 0.15), value: updates.isCheckingManually)
	}
}

struct AccountPane: View {
	@ObservedObject var model: SettingsModel
	@ObservedObject private var updates = UpdateChecker.shared

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			HStack(alignment: .center, spacing: 16) {
				Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
				VStack(alignment: .leading, spacing: 6) {
					HStack(spacing: 8) {
						PixelText("PixelZen \(UpdateChecker.currentVersion)", size: 25)
						StatusPill(text: "macOS", symbol: "apple.logo", tone: .neutral)
					}
					Text(
						"Made for the Mac. Your voice never leaves it. © 2026 Harsha Palegar · free software, AGPL-3.0."
					)
					.font(UI.caption).foregroundStyle(ZenColor.muted)
					HStack(spacing: 6) {
						IconActionButton(
							symbol: updates.status == .ready ? "arrow.down.circle" : "arrow.clockwise",
							title: updates.status == .ready
								? "Restart to Update" : updates.isCheckingManually ? "Checking" : "Check Updates",
							isProminent: true, isSpinning: updates.isCheckingManually
						) {
							updates.status == .ready ? updates.install() : updates.checkNow()
						}
						IconActionButton(symbol: "lifepreserver", title: "Support") {
							NSWorkspace.shared.open(Constants.supportURL)
						}
						IconActionButton(
							symbol: "chevron.left.forwardslash.chevron.right", title: "Source",
							help: "The source code of this version, on GitHub"
						) {
							NSWorkspace.shared.open(Constants.sourceURL(version: UpdateChecker.currentVersion))
						}
						IconActionButton(symbol: "doc.text", title: "Licenses", help: "Acknowledgements") {
							if let url = Bundle.main.url(
								forResource: "ACKNOWLEDGEMENTS", withExtension: "md", subdirectory: "Licenses")
							{
								NSWorkspace.shared.open(url)
							}
						}
					}
					.padding(.top, 2)
					UpdateResultLine(updates: updates)
				}
				Spacer(minLength: 0)
			}
			.padding(16)
			.background(UI.surface, in: RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous))
			.overlay(RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous).strokeBorder(UI.cardBorder))

			LicensePane(model: model, license: .shared)

			SettingsGroup(title: "Local Files", icon: "folder") {
				fileRow("Settings", icon: "gearshape", url: Constants.configFile)
				fileRow("Memory", icon: "brain", url: Constants.memoryDirectory)
				fileRow("Log", icon: "doc.plaintext", url: Constants.logFile)
			}
		}
	}

	private func fileRow(_ label: String, icon: String, url: URL) -> some View {
		SettingsRow(label, icon: icon, help: url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) {
			IconActionButton(symbol: "arrow.up.forward.square", help: "Reveal \(label) in Finder") {
				NSWorkspace.shared.activateFileViewerSelecting([url])
			}
		}
	}
}
