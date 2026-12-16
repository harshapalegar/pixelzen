import SwiftUI

// MARK: - Shortcuts (Claude-calm monochrome)

struct KeyboardPane: View {
	@ObservedObject var model: SettingsModel
	@AppStorage("settingsPane") private var paneRaw = Pane.keyboard.rawValue

	private var isCustomized: Bool { model.config.shortcuts != ShortcutSettings() }

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			SettingsGroup(title: "Hold Triggers", icon: "hand.tap") {
				SettingsRow(
					"Hold to talk", icon: "mic",
					help: model.config.dictation.holdTalksToZen ? "Configured in General" : "Off in Dictate Only mode"
				) {
					HStack(spacing: 8) {
						if model.config.dictation.holdTalksToZen {
							KeyCaps(glyphs: model.config.dictation.talkGlyphs)
						} else {
							StatusPill(text: "Off", tone: .neutral)
						}
						IconButton(
							symbol: "arrow.right.circle",
							help: model.config.dictation.holdTalksToZen ? "Change in General" : "Change in Dictation"
						) {
							withAnimation(.easeOut(duration: 0.14)) {
								paneRaw =
									model.config.dictation.holdTalksToZen
									? Pane.general.rawValue : Pane.dictation.rawValue
							}
						}
					}
				}
				SettingsRow(
					"Hold to dictate", icon: "text.cursor",
					help: model.config.dictation.isEnabled ? "Type anywhere with your voice" : "Currently turned off"
				) {
					HStack(spacing: 8) {
						if model.config.dictation.isEnabled {
							KeyCaps(glyphs: model.config.dictation.dictateGlyphs)
						} else {
							StatusPill(text: "Off", tone: .neutral)
						}
						IconButton(symbol: "arrow.right.circle", help: "Configure in Dictation") {
							withAnimation(.easeOut(duration: 0.14)) { paneRaw = Pane.dictation.rawValue }
						}
					}
				}
				SettingsRow(
					"Show Zen with \(model.config.dictation.showLabel)", icon: "scope",
					help: model.config.screenAccess == .off
						? "Needs screen access (Privacy)" : "Hold, point at something, and talk about it"
				) {
					HStack(spacing: 8) {
						KeyCaps(glyphs: model.config.dictation.showGlyphs)
						Toggle("", isOn: $model.config.show.isEnabled).labelsHidden()
					}
				}
			}

			brushSection

			SettingsGroup(
				title: "Global Shortcuts", icon: "command",
				footer: "Click any recorder and press keys · ⌫ clears · Esc cancels.",
				trailing: isCustomized
					? AnyView(
						IconButton(symbol: "arrow.counterclockwise", help: "Reset all shortcuts to defaults") {
							model.config.shortcuts = ShortcutSettings()
						})
					: nil
			) {
				ForEach(ShortcutAction.allCases) { action in
					SettingsRow(action.title, icon: action.icon, help: help(action: action)) {
						ShortcutRecorder(settings: $model.config.shortcuts, action: action)
					}
				}
			}

			SettingsGroup(
				title: "Voice Bar", icon: "menubar.rectangle",
				footer: "Active only while Zen is listening, working, or speaking."
			) {
				SettingsRow("Send now", icon: "arrow.up.circle", help: "While Zen listens") {
					KeyCaps(glyphs: [.returnKey])
				}
				SettingsRow("Stop / Close", icon: "stop.circle", help: "Silences Zen, press again to dismiss") {
					KeyCaps(glyphs: [.escape])
				}
			}

			SettingsGroup(title: "Zen Window", icon: "macwindow") {
				SettingsRow("Switch thread", icon: "arrow.up.arrow.down") {
					HStack(spacing: 8) {
						KeyCaps(glyphs: [.command, .shift, KeyGlyph(label: "[")])
						KeyCaps(glyphs: [.command, .shift, KeyGlyph(label: "]")])
					}
				}
				SettingsRow("Search threads", icon: "magnifyingglass") {
					KeyCaps(glyphs: [.command, KeyGlyph(label: "F")])
				}
			}
		}
	}

	private var brushSection: some View {
		SettingsGroup(title: "Brush", icon: "paintbrush") {
			SettingsRow(
				"Brush with \(model.config.dictation.brushLabel)", icon: "hand.tap",
				help: model.config.dictation.holdTalksToZen ? nil : "Available when Hold to Talk is on"
			) {
				HStack(spacing: 8) {
					KeyCaps(glyphs: model.config.dictation.brushGlyphs)
					Toggle("", isOn: $model.config.dictation.brush.isEnabled).labelsHidden()
				}
			}
			SettingsRow("Style", icon: "pencil.tip") {
				Picker("Style", selection: $model.config.dictation.brush.style) {
					ForEach(CanvasStyle.allCases, id: \.self) { style in
						Text(style.rawValue.capitalized).tag(style)
					}
				}
				.pickerStyle(.segmented).labelsHidden().frame(width: UI.controlWidth)
			}
			SettingsRow("Colour", icon: "paintpalette") {
				HStack(spacing: 6) {
					ForEach(CanvasColour.allCases, id: \.self) { colour in
						let isSelected = model.config.dictation.brush.colour == colour
						Button {
							model.config.dictation.brush.colour = colour
						} label: {
							Circle()
								.fill(Color(cgColor: colour.cgColor()))
								.frame(width: 16, height: 16)
								.overlay {
									if isSelected {
										Image(systemName: "checkmark")
											.font(.system(size: 8, weight: .bold))
											.foregroundStyle(.black)
									}
								}
								.frame(width: 24, height: 24)
								.contentShape(Rectangle())
						}
						.buttonStyle(.plain)
						.help(colour.rawValue.capitalized)
						.accessibilityLabel(colour.rawValue.capitalized)
						.accessibilityAddTraits(isSelected ? .isSelected : [])
					}
				}
			}
			SettingsRow("Show in screen sharing and recordings", icon: "rectangle.on.rectangle") {
				Toggle("", isOn: $model.config.dictation.brush.showsInSharing).labelsHidden()
			}
			SettingsRow("Dim the rest of the screen while I rest on something", icon: "circle.lefthalf.filled") {
				Toggle("", isOn: $model.config.dictation.brush.dimsWhileResting).labelsHidden()
			}
		}
	}

	private func help(action: ShortcutAction) -> String {
		if !GlobalShortcuts.isAvailable(action: action, config: model.config) {
			return "Enable Dictation to use this shortcut"
		}
		return action.subtitle
	}
}
