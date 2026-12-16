import AppKit
import SwiftUI

// MARK: - Dictation Pane (Claude-calm monochrome + Wispr Flow triggers)

struct DictationPane: View {
	@ObservedObject var model: SettingsModel

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			DictationSection(model: model)
			if model.config.dictation.isEnabled {
				DictationSandbox(keys: DictationSection.dictateKeys(settings: model.config.dictation))
			}
			RecentDictations(history: model.dictations)
		}
	}
}

struct DictationSection: View {
	@ObservedObject var model: SettingsModel
	@State private var isGlobeKeyDoingNothing = GlobeKeyAction.isDoingNothing
	@State private var runningApps = DictationApps.running()
	@State private var newWord = ""
	@State private var isAddingWord = false
	@FocusState private var isWordFocused: Bool

	private enum TriggerMode: String, CaseIterable, Identifiable {
		case singleKey, shiftChord, dictateOnly
		var id: String { rawValue }
	}

	private var currentMode: TriggerMode {
		let d = model.config.dictation
		if !d.holdTalksToZen { return .dictateOnly }
		return d.dictationKey != nil ? .singleKey : .shiftChord
	}

	static func dictateKeys(settings: DictationSettings) -> String {
		settings.dictateLabel
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			heroBanner
			if model.config.dictation.isEnabled {
				setupAlerts
				triggerModeSection
				smartFlowSection
				vocabularySection
			}
		}
		.onAppear(perform: refresh)
		.onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
			refresh()
		}
		.onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) {
			_ in refresh()
		}
		.onReceive(
			NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)
		) { _ in refresh() }
	}

	// MARK: Hero Banner

	private var heroBanner: some View {
		let isOn = model.config.dictation.isEnabled
		let isReady = isOn && model.permissions.isGranted(permission: .accessibility)
		return HStack(spacing: 14) {
			ZStack {
				RoundedRectangle(cornerRadius: 11, style: .continuous)
					.fill(Color.white.opacity(0.045))
				RoundedRectangle(cornerRadius: 11, style: .continuous)
					.strokeBorder(UI.cardBorder, lineWidth: 1)
				ZenMascotView(mood: isOn ? .listen : .sleep, isAnimating: false)
					.frame(width: 34, height: 34)
			}
			.frame(width: 46, height: 46)

			VStack(alignment: .leading, spacing: 4) {
				HStack(spacing: 8) {
					PixelText("Dictate Anywhere", size: 21)
					if !isOn {
						StatusPill(text: "Off", symbol: "mic.slash", tone: .neutral)
					} else if isReady {
						StatusPill(text: "Ready", symbol: "checkmark", tone: .ready)
					} else {
						StatusPill(text: "Needs Access", symbol: "exclamationmark.triangle", tone: .warn)
					}
				}
				HStack(spacing: 6) {
					Text("Hold").font(UI.caption).foregroundStyle(ZenColor.muted)
					KeyCaps(glyphs: model.config.dictation.dictateGlyphs, size: 10)
					Text("in any app · release to insert · double-tap for hands-free")
						.font(UI.caption).foregroundStyle(ZenColor.muted).lineLimit(1)
				}
			}
			Spacer(minLength: 8)
			Toggle(
				"",
				isOn: Binding(
					get: { model.config.dictation.isEnabled },
					set: { isOn in withAnimation(.easeOut(duration: 0.18)) { model.config.dictation.isEnabled = isOn } }
				)
			)
			.labelsHidden()
			.toggleStyle(.zen)
		}
		.padding(14)
		.background(UI.surface, in: RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous))
		.overlay(
			RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
				.strokeBorder(UI.cardBorder, lineWidth: 1)
		)
	}

	// MARK: Trigger Mode Cards

	private var triggerModeSection: some View {
		VStack(alignment: .leading, spacing: 10) {
			HStack(spacing: 6) {
				Image(systemName: "keyboard").font(.system(size: 10, weight: .medium)).foregroundStyle(UI.sectionLabel)
				PixelText("Trigger Mode", size: 15, color: UI.sectionLabel, tracking: 0.1)
				Spacer()
				if model.config.dictation.holdTalksToZen {
					HStack(spacing: 8) {
						HStack(spacing: 4) {
							Image(systemName: "mic").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(
								ZenColor.sky)
							KeyCaps(glyphs: model.config.dictation.talkGlyphs, size: 9.5)
						}
						.help("Talk to Zen")
						HStack(spacing: 4) {
							Image(systemName: "text.cursor").font(.system(size: 9.5, weight: .semibold))
								.foregroundStyle(ZenColor.amber)
							KeyCaps(glyphs: model.config.dictation.dictateGlyphs, size: 9.5)
						}
						.help("Dictate into app")
					}
				}
			}
			.padding(.horizontal, 4)

			HStack(spacing: 10) {
				let previewSingleKey =
					model.config.dictation.dictationKey
					?? (model.config.dictation.key == .rightOption ? .fn : .rightOption)
				let previewChordKey: DictationKey =
					model.config.dictation.key == .rightShift ? .option : model.config.dictation.key
				modeCard(
					mode: .singleKey,
					icon: "bolt",
					title: "Single Key",
					subtitle: "One dedicated key",
					glyphs: [previewSingleKey.glyph]
				) {
					withAnimation(.easeOut(duration: 0.15)) {
						model.config.dictation.holdTalksToZen = true
						if model.config.dictation.dictationKey == nil {
							model.config.dictation.dictationKey = previewSingleKey
						}
					}
				}
				modeCard(
					mode: .shiftChord,
					icon: "command",
					title: "Shift + Talk",
					subtitle: "Either key order",
					glyphs: [.shift, previewChordKey.glyph]
				) {
					withAnimation(.easeOut(duration: 0.15)) {
						model.config.dictation.holdTalksToZen = true
						model.config.dictation.dictationKey = nil
						if model.config.dictation.key == .rightShift { model.config.dictation.key = .option }
					}
				}
				modeCard(
					mode: .dictateOnly,
					icon: "text.cursor",
					title: "Dictate Only",
					subtitle: "No hold-to-talk",
					glyphs: [model.config.dictation.key.glyph]
				) {
					withAnimation(.easeOut(duration: 0.15)) {
						model.config.dictation.holdTalksToZen = false
						model.config.dictation.dictationKey = nil
					}
				}
			}

			if currentMode == .singleKey {
				SettingsGroup {
					SettingsRow(
						"Dictation key", icon: "hand.tap",
						help: "Talk key automatically uses \(model.config.dictation.talkLabel)"
					) {
						HStack(spacing: 5) {
							ForEach(DictationKey.dictationPresets) { preset in
								let isPicked = model.config.dictation.dictationKey == preset
								Button {
									model.config.dictation.dictationKey = preset
									if model.config.dictation.key == preset {
										model.config.dictation.key = preset == .rightOption ? .leftOption : .option
									}
								} label: {
									KeyCaps(glyphs: [preset.glyph], size: 10)
										.padding(.horizontal, 6)
										.frame(height: 28)
										.background(
											RoundedRectangle(cornerRadius: 7, style: .continuous)
												.fill(isPicked ? Color.white.opacity(0.11) : ZenColor.buttonDark)
										)
										.overlay(
											RoundedRectangle(cornerRadius: 7, style: .continuous)
												.strokeBorder(
													isPicked ? ZenColor.sky.opacity(0.85) : UI.fieldStroke,
													lineWidth: isPicked ? 1.5 : 1)
										)
								}
								.buttonStyle(.plain)
								.help("Hold \(preset.title) anywhere to dictate")
								.accessibilityLabel(preset.title)
							}
						}
					}
				}
			}
		}
	}

	private func modeCard(
		mode: TriggerMode, icon: String, title: String, subtitle: String, glyphs: [KeyGlyph],
		action: @escaping () -> Void
	) -> some View {
		let isSelected = currentMode == mode
		return Button(action: action) {
			VStack(alignment: .leading, spacing: 10) {
				HStack {
					Image(systemName: icon)
						.font(.system(size: 14, weight: .medium))
						.foregroundStyle(isSelected ? ZenColor.dial : ZenColor.muted)
					Spacer()
					KeyCaps(glyphs: glyphs, size: 10)
				}
				VStack(alignment: .leading, spacing: 2) {
					PixelText(title, size: 18, color: isSelected ? ZenColor.dial : ZenColor.dialDim)
					Text(subtitle).font(.system(size: 11)).foregroundStyle(ZenColor.muted).lineLimit(1)
				}
			}
			.padding(13)
			.frame(maxWidth: .infinity, alignment: .leading)
			.background(
				RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
					.fill(isSelected ? UI.surfaceElevated : UI.surface)
			)
			.overlay(
				RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
					.strokeBorder(
						isSelected ? ZenColor.sky.opacity(0.75) : UI.cardBorder, lineWidth: isSelected ? 1.5 : 1)
			)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.accessibilityAddTraits(isSelected ? .isSelected : [])
	}

	// MARK: Smart Flow Controls

	private var smartFlowSection: some View {
		SettingsGroup(title: "Flow & Polish", icon: "wand.and.stars") {
			SettingsRow(
				"Double-tap lock", icon: "lock.open",
				help: "Hands-free dictation · tap again to insert"
			) {
				Toggle("", isOn: $model.config.dictation.isDoubleTapLockEnabled).labelsHidden()
			}
			SettingsRow(
				"Smart cleanup", icon: "wand.and.stars",
				help: "Strips “um / uh”, tidies spacing & “new line”",
				info: "Runs 100% locally in under 1 ms. Terminals stay single-line."
			) {
				Toggle("", isOn: $model.config.dictation.isSmartCleanupEnabled).labelsHidden()
			}
			SettingsRow(
				"Auto-space", icon: "space",
				help: "Adds a leading space when continuing text"
			) {
				Toggle("", isOn: $model.config.dictation.isAutoSpaceEnabled).labelsHidden()
			}
			SettingsRow(
				"Sound cues", icon: "speaker.wave.1",
				help: "Subtle tick on start and paste"
			) {
				Toggle("", isOn: $model.config.dictation.isSoundEnabled).labelsHidden()
			}
			SettingsRow(
				"Paste last dictation", icon: "doc.on.clipboard",
				help: "Re-paste anywhere"
			) {
				ShortcutRecorder(settings: $model.config.shortcuts, action: .pasteLastDictation)
			}
		}
	}

	// MARK: Custom Vocabulary

	private var vocabularySection: some View {
		SettingsGroup(
			title: "Vocabulary", icon: "text.badge.checkmark",
			footer: "Exact casing for names, acronyms, and terms applied locally after every dictation."
		) {
			VStack(alignment: .leading, spacing: 8) {
				FlowLayout(spacing: 6) {
					ForEach(model.config.dictation.customWords, id: \.self) { word in
						Button {
							model.config.dictation.customWords.removeAll { $0 == word }
						} label: {
							HStack(spacing: 5) {
								Text(word).font(UI.caption).foregroundStyle(ZenColor.dial)
								Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(
									ZenColor.muted)
							}
							.padding(.horizontal, 9).frame(height: 26)
							.background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(ZenColor.buttonDark))
							.overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(UI.fieldStroke))
						}
						.buttonStyle(.plain)
						.help("Remove \(word)")
					}
					if isAddingWord {
						TextField("PixelZen, API…", text: $newWord)
							.textFieldStyle(.plain)
							.font(UI.body)
							.frame(width: 150, height: 26)
							.padding(.horizontal, 9)
							.background(UI.fieldFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
							.overlay(
								RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(
									ZenColor.sky.opacity(0.75))
							)
							.focused($isWordFocused)
							.onSubmit(addWord)
							.onExitCommand { cancelWord() }
							.onChange(of: isWordFocused) { focused in if !focused { addWord() } }
					} else {
						IconActionButton(symbol: "plus", title: "Word", help: "Add custom word") {
							isAddingWord = true
							DispatchQueue.main.async { isWordFocused = true }
						}
					}
				}
			}
			.padding(.vertical, 10)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
	}

	private func addWord() {
		let word = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
		if !word.isEmpty {
			if let index = model.config.dictation.customWords.firstIndex(where: {
				$0.caseInsensitiveCompare(word) == .orderedSame
			}) {
				model.config.dictation.customWords[index] = word
			} else {
				model.config.dictation.customWords.append(word)
			}
		}
		cancelWord()
	}

	private func cancelWord() {
		newWord = ""
		isAddingWord = false
	}

	// MARK: Setup Alerts

	private func refresh() {
		model.refreshPermissions()
		isGlobeKeyDoingNothing = GlobeKeyAction.isDoingNothing
		let apps = DictationApps.running()
		if apps != runningApps { runningApps = apps }
	}

	@ViewBuilder private var setupAlerts: some View {
		let isAccessibilityGranted = model.permissions.isGranted(permission: .accessibility)
		let usesFn =
			model.config.dictation.dictationKey == .fn
			|| (model.config.dictation.dictationKey == nil && model.config.dictation.key == .fn)
		let isGlobeKeyBusy = usesFn && !isGlobeKeyDoingNothing
		if !isAccessibilityGranted || isGlobeKeyBusy || !runningApps.isEmpty {
			SettingsGroup(title: "Attention", icon: "exclamationmark.triangle") {
				if !isAccessibilityGranted {
					SettingsRow(
						MacPermission.accessibility.title, icon: MacPermission.accessibility.icon,
						help: "Required to watch keys and paste across apps"
					) {
						PermissionControl(model: model, permission: .accessibility)
					}
				}
				if isGlobeKeyBusy {
					SettingsRow(
						"Globe key", icon: "globe",
						help: "Set “Press 🌐 key to” → “Do Nothing” in System Settings"
					) {
						IconActionButton(symbol: "gearshape", title: "Keyboard", isProminent: true) {
							NSWorkspace.shared.open(GlobeKeyAction.settingsURL)
						}
					}
				}
				if !runningApps.isEmpty {
					SettingsRow(
						"\(DictationApps.list(apps: runningApps)) running", icon: "exclamationmark.triangle",
						help: "Use a different key so both apps don't paste"
					) {
						StatusPill(text: "Check key", symbol: "keyboard", tone: .warn)
					}
				}
			}
		}
	}
}

/// Interactive test pad right inside Settings → Dictation.
private struct DictationSandbox: View {
	let keys: String
	@State private var text = ""
	@State private var hasCopied = false
	@FocusState private var isFocused: Bool

	var body: some View {
		SettingsGroup(
			title: "Try It Live", icon: "text.cursor",
			trailing: AnyView(
				HStack(spacing: 4) {
					if !text.isEmpty {
						IconButton(
							symbol: hasCopied ? "checkmark" : "doc.on.doc",
							help: hasCopied ? "Copied" : "Copy text",
							tint: hasCopied ? ZenColor.mint : nil
						) {
							Paster.copy(text: text)
							hasCopied = true
							DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { hasCopied = false }
						}
						IconButton(symbol: "trash", help: "Clear test box", tint: ZenColor.warn) { text = "" }
					}
				}
			)
		) {
			ZStack(alignment: .topLeading) {
				if text.isEmpty {
					Text("Click here, hold \(keys), and speak to test dictation live…")
						.font(UI.body)
						.foregroundStyle(ZenColor.faint)
						.padding(.horizontal, 12)
						.padding(.vertical, 10)
						.allowsHitTesting(false)
				}
				TextEditor(text: $text)
					.font(UI.body)
					.foregroundStyle(ZenColor.dial)
					.scrollContentBackground(.hidden)
					.focused($isFocused)
					.padding(.horizontal, 8)
					.padding(.vertical, 6)
			}
			.frame(height: 84)
			.background(UI.fieldFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
			.overlay(
				RoundedRectangle(cornerRadius: 8, style: .continuous)
					.strokeBorder(
						isFocused ? ZenColor.sky.opacity(0.75) : UI.fieldStroke, lineWidth: isFocused ? 1.5 : 1)
			)
			.padding(.vertical, 10)
		}
	}
}

/// The week's dictations, newest first.
struct RecentDictations: View {
	@ObservedObject var history: DictationHistory
	private static let shownCount = 8

	var body: some View {
		SettingsGroup(
			title: "Recent", icon: "clock",
			footer: "Kept \(DictationHistory.keepDays) days, on this Mac only.",
			trailing: history.records.isEmpty
				? nil
				: AnyView(
					IconButton(symbol: "trash", help: "Clear recent dictations", tint: ZenColor.warn) {
						history.clear()
					})
		) {
			if history.records.isEmpty {
				HStack(spacing: 10) {
					Image(systemName: "mic").font(.system(size: 14)).foregroundStyle(ZenColor.faint)
					Text("Nothing dictated yet").font(UI.body).foregroundStyle(ZenColor.muted)
					Spacer()
				}
				.padding(.vertical, 16)
			}
			ForEach(history.records.prefix(Self.shownCount)) { record in
				DictationRow(record: record)
			}
		}
	}
}

private struct DictationRow: View {
	let record: DictationRecord
	@State private var isHovering = false
	@State private var hasCopied = false

	var body: some View {
		HStack(alignment: .center, spacing: 12) {
			VStack(alignment: .leading, spacing: 4) {
				Text(record.text).font(UI.body).foregroundStyle(ZenColor.dial).lineLimit(2).truncationMode(.tail)
					.frame(maxWidth: .infinity, alignment: .leading)
				HStack(spacing: 6) {
					if let app = record.app {
						HStack(spacing: 4) {
							Image(systemName: "app").font(.system(size: 9))
							Text(app).font(.system(size: 11, weight: .medium))
						}
						.foregroundStyle(ZenColor.dialDim)
						.padding(.horizontal, 6).padding(.vertical, 2)
						.background(
							Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
					}
					Text(Format.relative(date: record.at, now: Date())).font(.system(size: 11)).foregroundStyle(
						ZenColor.faint)
				}
			}
			IconButton(
				symbol: hasCopied ? "checkmark" : "doc.on.doc",
				help: hasCopied ? "Copied" : "Copy dictation",
				tint: hasCopied ? ZenColor.mint : nil
			) {
				Paster.copy(text: record.text)
				hasCopied = true
				DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { hasCopied = false }
			}
			.opacity(isHovering || hasCopied ? 1 : 0.45)
		}
		.padding(.vertical, 10)
		.contentShape(Rectangle())
		.onHover { isHovering = $0 }
	}
}
