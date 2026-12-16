import AVFoundation
import AppKit
import ApplicationServices
import ServiceManagement
import SwiftUI

// MARK: - Design tokens (Claude-calm dark monochrome + PixelZen pixel typography)

/// Restrained monochrome surfaces inspired by Claude Desktop dark mode: warm obsidian cards,
/// crisp monochrome SF icons, a single interactive accent (`ZenColor.sky`), and VT323 pixel titles.
enum UI {
	static let controlWidth: CGFloat = 216
	static let labelWidth: CGFloat = 240
	static let radius: CGFloat = 10
	static let cardRadius: CGFloat = 12
	static let hairline = Color.white.opacity(0.06)
	static let cardBorder = Color.white.opacity(0.08)
	static let surface = Color(hex: 0x171716)
	static let surfaceElevated = Color(hex: 0x1D1D1B)
	static let fieldFill = Color(hex: 0x1E1E1C)
	static let fieldStroke = Color.white.opacity(0.10)
	static let body = Font.system(size: 13)
	static let bodyMedium = Font.system(size: 13, weight: .medium)
	static let caption = Font.system(size: 12)
	static let sectionLabel = Color(hex: 0x7A7974)
}

// MARK: - Panes

/// The eight monochrome icon-first Settings screens.
enum Pane: String, CaseIterable, Identifiable {
	case general, dictation, voice, ai, keyboard, privacy, memory, account

	init?(rawValue: String) {
		switch rawValue {
		case "general": self = .general
		case "dictation": self = .dictation
		case "voice", "listening": self = .voice
		case "ai", "engines", "assistant": self = .ai
		case "keyboard", "shortcuts": self = .keyboard
		case "privacy", "trust", "tools": self = .privacy
		case "memory": self = .memory
		case "account", "license", "about": self = .account
		default: return nil
		}
	}

	var id: String { rawValue }

	var title: String {
		switch self {
		case .general: return "General"
		case .dictation: return "Dictation"
		case .voice: return "Voice"
		case .ai: return "AI"
		case .keyboard: return "Shortcuts"
		case .privacy: return "Privacy"
		case .memory: return "Memory"
		case .account: return "Account"
		}
	}

	var subtitle: String {
		switch self {
		case .general: return "Talk triggers, notch appearance, and desktop pet."
		case .dictation: return "Hold a key and speak into any app — private and instant."
		case .voice: return "On-device hearing, speaking, and audio ducking."
		case .ai: return "Claude and ChatGPT plans, models, MCP servers, and skills."
		case .keyboard: return "Global hotkeys, voice bar keys, and window navigation."
		case .privacy: return "Autonomy level, confirmations, and macOS permissions."
		case .memory: return "Preferences and facts Zen remembers as local files."
		case .account: return "License, automatic updates, and local data."
		}
	}

	/// Uniform clean monochrome SF Symbols (outline/regular family, matching Claude Desktop's calm stroke language).
	var icon: String {
		switch self {
		case .general: return "slider.horizontal.3"
		case .dictation: return "mic"
		case .voice: return "waveform"
		case .ai: return "cpu"
		case .keyboard: return "command"
		case .privacy: return "lock.shield"
		case .memory: return "brain"
		case .account: return "person.circle"
		}
	}
}

// MARK: - Monochrome icon & status primitives

/// Calm monochrome icon container used in headers and hero cards — never rainbow-tinted.
struct IconBadge: View {
	let symbol: String
	var size: CGFloat = 28
	var isActive = false

	var body: some View {
		ZStack {
			RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
				.fill(isActive ? Color.white.opacity(0.09) : Color.white.opacity(0.045))
			RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
				.strokeBorder(Color.white.opacity(isActive ? 0.14 : 0.07), lineWidth: 1)
			Image(systemName: symbol)
				.font(.system(size: size * 0.44, weight: .medium))
				.foregroundStyle(isActive ? ZenColor.dial : ZenColor.dialDim)
		}
		.frame(width: size, height: size)
		.accessibilityHidden(true)
	}
}

/// Clean monochrome row glyph — crisp, unboxed, uniform 1.5pt optical weight just like Claude Settings.
struct RowIcon: View {
	let symbol: String
	var color: Color = ZenColor.dialDim

	var body: some View {
		Image(systemName: symbol)
			.font(.system(size: 14, weight: .medium))
			.foregroundStyle(color)
			.frame(width: 20, height: 20)
			.accessibilityHidden(true)
	}
}

/// Quiet info glyph beside a row title that reveals longer technical caveats on hover.
struct InfoHint: View {
	let text: String
	@State private var isHovering = false

	var body: some View {
		Image(systemName: "info.circle")
			.font(.system(size: 11, weight: .regular))
			.foregroundStyle(isHovering ? ZenColor.dial : ZenColor.faint)
			.onHover { isHovering = $0 }
			.help(text)
			.accessibilityLabel(text)
	}
}

/// Compact semantic status pill (only 3 functional tones + neutral monochrome).
struct StatusPill: View {
	enum Tone { case ready, warn, danger, live, neutral }
	let text: String
	var symbol: String? = nil
	var tone = Tone.ready
	var isSpinning = false

	var body: some View {
		HStack(spacing: 5) {
			if isSpinning {
				ProgressView().controlSize(.mini).scaleEffect(0.75)
			} else if let symbol {
				Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
			} else {
				Circle().fill(color).frame(width: 6, height: 6)
			}
			PixelText(text, size: 15, color: color, tracking: 0.04)
		}
		.foregroundStyle(color)
		.padding(.horizontal, 9)
		.frame(height: 24)
		.background(Capsule().fill(fill))
		.overlay(Capsule().strokeBorder(stroke, lineWidth: 1))
		.fixedSize()
	}

	private var color: Color {
		switch tone {
		case .ready: return ZenColor.mint
		case .warn: return ZenColor.amber
		case .danger: return ZenColor.warn
		case .live: return ZenColor.sky
		case .neutral: return ZenColor.dialDim
		}
	}

	private var fill: Color {
		tone == .neutral ? Color.white.opacity(0.05) : color.opacity(0.11)
	}

	private var stroke: Color {
		tone == .neutral ? Color.white.opacity(0.09) : color.opacity(0.22)
	}
}

/// Monochrome icon-first segmented pill control with crisp active surface.
struct IconSegmented<Value: Hashable>: View {
	struct Option: Identifiable {
		let value: Value
		let symbol: String
		let label: String
		var help: String = ""
		var id: Value { value }
	}

	let options: [Option]
	@Binding var selection: Value
	var isIconOnly = false

	var body: some View {
		HStack(spacing: 2) {
			ForEach(options) { option in
				let isSelected = option.value == selection
				Button {
					withAnimation(.easeOut(duration: 0.14)) { selection = option.value }
				} label: {
					HStack(spacing: 5) {
						Image(systemName: option.symbol)
							.font(.system(size: 11, weight: .medium))
						if !isIconOnly, !option.label.isEmpty {
							PixelText(option.label, size: 15, color: isSelected ? ZenColor.dial : ZenColor.muted)
						}
					}
					.foregroundStyle(isSelected ? ZenColor.dial : ZenColor.muted)
					.padding(.horizontal, isIconOnly ? 9 : 8)
					.frame(height: 24)
					.background(
						RoundedRectangle(cornerRadius: 6, style: .continuous)
							.fill(isSelected ? Color(hex: 0x2C2C29) : .clear)
					)
					.overlay(
						RoundedRectangle(cornerRadius: 6, style: .continuous)
							.strokeBorder(isSelected ? Color.white.opacity(0.11) : .clear, lineWidth: 1)
					)
					.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
				.help(option.help.isEmpty ? option.label : option.help)
				.accessibilityLabel(option.label.isEmpty ? option.help : option.label)
				.accessibilityAddTraits(isSelected ? .isSelected : [])
			}
		}
		.padding(2)
		.background(
			RoundedRectangle(cornerRadius: 8, style: .continuous)
				.fill(ZenColor.window)
				.overlay(
					RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(UI.fieldStroke, lineWidth: 1))
		)
	}
}

/// Monochrome tactile action button (icon + optional concise pixel label, or icon-only with tooltip).
struct IconActionButton: View {
	let symbol: String
	var title: String? = nil
	var isProminent = false
	var tint: Color? = nil
	var help: String = ""
	var isSpinning = false
	let action: () -> Void
	@State private var isHovering = false
	@Environment(\.isEnabled) private var isEnabled

	var body: some View {
		Button(action: action) {
			HStack(spacing: 5) {
				if isSpinning {
					ProgressView().controlSize(.small).scaleEffect(0.65).frame(width: 12, height: 12)
				} else {
					Image(systemName: symbol).font(.system(size: 11, weight: .medium))
				}
				if let title, !title.isEmpty {
					PixelText(title, size: 16, color: foreground)
				}
			}
			.foregroundStyle(foreground)
			.padding(.horizontal, title == nil ? 0 : 10)
			.frame(minWidth: title == nil ? 28 : nil, minHeight: 28, maxHeight: 28)
			.background(
				RoundedRectangle(cornerRadius: 7, style: .continuous)
					.fill(background)
			)
			.overlay(
				RoundedRectangle(cornerRadius: 7, style: .continuous)
					.strokeBorder(border, lineWidth: 1)
			)
			.opacity(isEnabled ? 1 : 0.45)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.animation(.easeOut(duration: 0.1), value: isHovering)
		.help(help.isEmpty ? (title ?? "") : help)
		.accessibilityLabel(title ?? help)
		.disabled(isSpinning)
	}

	private var foreground: Color {
		if isProminent { return ZenColor.ink }
		if let tint { return tint }
		return isHovering ? ZenColor.dial : ZenColor.dialDim
	}

	private var background: Color {
		if isProminent { return (tint ?? ZenColor.dial).opacity(isHovering ? 0.9 : 1) }
		if let tint, isHovering { return tint.opacity(0.14) }
		return isHovering ? Color(hex: 0x2A2A27) : ZenColor.buttonDark
	}

	private var border: Color {
		if isProminent { return .clear }
		if let tint { return tint.opacity(isHovering ? 0.35 : 0.18) }
		return Color.white.opacity(isHovering ? 0.14 : 0.08)
	}
}

// MARK: - Layout primitives

/// Options belonging to the row above them: indented under a quiet hairline rail.
struct SubSettings<Content: View>: View {
	@ViewBuilder var content: Content

	var body: some View {
		VStack(spacing: 0) {
			_VariadicView.Tree(DividedLayout()) { content }
		}
		.padding(.leading, 22)
		.overlay(alignment: .leading) {
			RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.12)).frame(width: 2)
				.padding(.vertical, 10).padding(.leading, 9)
		}
		.transition(.opacity.combined(with: .move(edge: .top)))
	}
}

/// A collapsible Advanced section in Claude's calm dark card style.
struct FoldedGroup<Content: View>: View {
	let title: String
	var icon: String = "wrench.and.screwdriver"
	var detail: String? = nil
	@ViewBuilder var content: Content
	@State private var isOpen = false
	@State private var isHovering = false

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			Button {
				withAnimation(.easeOut(duration: 0.18)) { isOpen.toggle() }
			} label: {
				HStack(spacing: 9) {
					Image(systemName: icon).font(.system(size: 12, weight: .medium))
						.foregroundStyle(isOpen || isHovering ? ZenColor.dial : ZenColor.muted)
					PixelText(
						title, size: 17, color: isHovering || isOpen ? ZenColor.dial : UI.sectionLabel, tracking: 0.08)
					if let detail, !isOpen {
						Text(detail).font(UI.caption).foregroundStyle(ZenColor.faint).lineLimit(1)
					}
					Spacer()
					Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
						.foregroundStyle(isHovering ? ZenColor.dial : ZenColor.faint)
						.rotationEffect(.degrees(isOpen ? 90 : 0))
				}
				.padding(.horizontal, 14)
				.frame(height: 40)
				.background(
					RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
						.fill(isHovering ? UI.surfaceElevated : UI.surface)
				)
				.overlay(
					RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
						.strokeBorder(UI.cardBorder, lineWidth: 1)
				)
				.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.onHover { isHovering = $0 }
			if isOpen {
				VStack(alignment: .leading, spacing: 14) { content }
					.transition(.opacity.combined(with: .move(edge: .top)))
			}
		}
	}
}

/// Quiet bordered button with hover and pressed feedback.
struct SubtleButtonStyle: ButtonStyle {
	var isProminent = false
	func makeBody(configuration: Configuration) -> some View {
		SubtleButton(configuration: configuration, isProminent: isProminent)
	}
	private struct SubtleButton: View {
		let configuration: ButtonStyle.Configuration
		let isProminent: Bool
		@State private var isHovering = false
		@Environment(\.isEnabled) private var isEnabled
		var body: some View {
			configuration.label
				.font(ZenFont.pixel(17))
				.textCase(.uppercase)
				.foregroundStyle(isProminent ? ZenColor.ink : ZenColor.dial)
				.padding(.horizontal, 11)
				.frame(height: 28)
				.background(
					RoundedRectangle(cornerRadius: 7, style: .continuous)
						.fill(
							isProminent
								? ZenColor.dial.opacity(configuration.isPressed ? 0.8 : 1)
								: (configuration.isPressed
									? ZenColor.borderStrong : isHovering ? Color(hex: 0x2A2A27) : ZenColor.buttonDark))
				)
				.overlay(
					RoundedRectangle(cornerRadius: 7, style: .continuous)
						.strokeBorder(
							isProminent ? .clear : Color.white.opacity(isHovering ? 0.14 : 0.08), lineWidth: 1)
				)
				.opacity(isEnabled ? 1 : 0.45)
				.scaleEffect(configuration.isPressed ? 0.985 : 1)
				.animation(.easeOut(duration: 0.12), value: isHovering)
				.animation(.easeOut(duration: 0.08), value: configuration.isPressed)
				.onHover { isHovering = $0 }
				.contentShape(Rectangle())
		}
	}
}

/// Monochrome icon button with a quiet hover surface.
struct IconButton: View {
	let symbol: String
	var help: String = ""
	var tint: Color? = nil
	var isSpinning = false
	let action: () -> Void
	@State private var isHovering = false
	var body: some View {
		Button(action: action) {
			Group {
				if isSpinning {
					ProgressView().controlSize(.small).scaleEffect(0.7)
				} else {
					Image(systemName: symbol).font(.system(size: 12, weight: .medium))
				}
			}
			.frame(width: 28, height: 28)
			.foregroundStyle(isHovering ? (tint ?? ZenColor.dial) : (tint?.opacity(0.85) ?? ZenColor.muted))
			.background(
				RoundedRectangle(cornerRadius: 7, style: .continuous)
					.fill(isHovering ? (tint ?? Color.white).opacity(0.09) : .clear)
			)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.animation(.easeOut(duration: 0.1), value: isHovering)
		.help(help)
		.accessibilityLabel(help)
		.disabled(isSpinning)
	}
}

/// A titled group of rows separated by subtle hairlines inside a warm obsidian card.
struct SettingsGroup<Content: View>: View {
	var title: String? = nil
	var icon: String? = nil
	var footer: String? = nil
	var trailing: AnyView? = nil
	@ViewBuilder var content: Content

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			if title != nil || trailing != nil {
				HStack(spacing: 6) {
					if let icon {
						Image(systemName: icon).font(.system(size: 10, weight: .medium)).foregroundStyle(
							UI.sectionLabel)
					}
					if let title { PixelText(title, size: 15, color: UI.sectionLabel, tracking: 0.1) }
					Spacer()
					trailing
				}
				.padding(.horizontal, 4)
			}
			VStack(spacing: 0) {
				_VariadicView.Tree(DividedLayout()) { content }
			}
			.padding(.horizontal, 16).padding(.vertical, 2)
			.background(UI.surface, in: RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous))
			.overlay(
				RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
					.strokeBorder(UI.cardBorder, lineWidth: 1)
			)
			if let footer {
				Text(footer).font(UI.caption).foregroundStyle(ZenColor.muted).padding(.horizontal, 4).padding(.top, 2)
					.fixedSize(horizontal: false, vertical: true)
			}
		}
		.toggleStyle(.zen)
	}
}

struct DividedLayout: _VariadicView_MultiViewRoot {
	func body(children: _VariadicView.Children) -> some View {
		let last = children.last?.id
		ForEach(children) { child in
			child
			if child.id != last { Rectangle().fill(UI.hairline).frame(height: 1) }
		}
	}
}

/// Clean Claude-style monochrome row: crisp unboxed monochrome icon (or custom leading logo), pixel title, concise help,
/// and right-aligned control.
struct SettingsRow<Leading: View, Content: View>: View {
	let label: String
	var help: String? = nil
	var info: String? = nil
	@ViewBuilder var leading: Leading
	@ViewBuilder var content: Content

	init(
		_ label: String, help: String? = nil, info: String? = nil,
		@ViewBuilder leading: () -> Leading,
		@ViewBuilder content: () -> Content
	) {
		self.label = label
		self.help = help
		self.info = info
		self.leading = leading()
		self.content = content()
	}

	var body: some View {
		HStack(alignment: .center, spacing: 12) {
			leading
			VStack(alignment: .leading, spacing: 2) {
				HStack(spacing: 6) {
					PixelText(label, size: 19)
					if let info { InfoHint(text: info) }
				}
				if let help {
					Text(help).font(UI.caption).foregroundStyle(ZenColor.muted)
						.fixedSize(horizontal: false, vertical: true)
				}
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			content
		}
		.padding(.vertical, 11)
		.frame(minHeight: 46)
	}
}

extension SettingsRow where Leading == AnyView {
	init(
		_ label: String, icon: String? = nil, help: String? = nil, info: String? = nil,
		@ViewBuilder content: () -> Content
	) {
		self.label = label
		self.help = help
		self.info = info
		self.leading = icon.map { AnyView(RowIcon(symbol: $0)) } ?? AnyView(EmptyView())
		self.content = content()
	}
}

struct StatusDot: View {
	let text: String
	let color: Color
	var isSpinning = false

	static func pixel(_ color: Color) -> Color {
		switch color {
		case .green: return ZenColor.mint
		case .orange, .yellow: return ZenColor.amber
		case .red: return ZenColor.warn
		case .secondary: return ZenColor.muted
		default: return color
		}
	}

	var body: some View {
		HStack(spacing: 6) {
			if isSpinning {
				ProgressView().controlSize(.mini)
			} else {
				Circle().fill(StatusDot.pixel(color)).frame(width: 6, height: 6)
			}
			PixelText(text, size: 16, color: StatusDot.pixel(color))
		}
		.transition(.opacity)
	}
}

struct ValueSlider: View {
	@Binding var value: Double
	let range: ClosedRange<Double>
	var step: Double = 0
	let format: (Double) -> String
	var body: some View {
		HStack(spacing: 10) {
			Slider(
				value: Binding(get: { value }, set: { value = Self.stepped($0, step: step) }),
				in: range
			)
			.controlSize(.small)
			.tint(ZenColor.sky)
			Text(format(value))
				.font(ZenFont.pixel(17).monospacedDigit())
				.foregroundStyle(ZenColor.dialDim)
				.frame(width: 44, alignment: .trailing)
		}
		.frame(width: UI.controlWidth)
	}

	static func stepped(_ value: Double, step: Double) -> Double {
		guard step > 0 else { return value }
		return ((value / step).rounded() * step * 1_000_000).rounded() / 1_000_000
	}
}

struct Field: View {
	let placeholder: String
	@Binding var text: String
	var isMonospaced = false
	var onSubmit: () -> Void = {}
	@FocusState private var isFocused: Bool
	var body: some View {
		TextField(placeholder, text: $text)
			.textFieldStyle(.plain)
			.font(isMonospaced ? .system(size: 12, design: .monospaced) : UI.body)
			.focused($isFocused)
			.onSubmit(onSubmit)
			.padding(.horizontal, 9)
			.frame(width: UI.controlWidth, height: 28)
			.background(UI.fieldFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
			.overlay(
				RoundedRectangle(cornerRadius: 7, style: .continuous)
					.strokeBorder(
						isFocused ? ZenColor.sky.opacity(0.8) : UI.fieldStroke, lineWidth: isFocused ? 1.5 : 1)
			)
			.animation(.easeOut(duration: 0.12), value: isFocused)
	}
}

/// API key field with show/hide and a live validity indicator.
struct KeyField: View {
	@Binding var value: String?
	let validation: KeyValidation
	var onRetry: () -> Void = {}
	@State private var isRevealed = false
	@FocusState private var isFocused: Bool

	var body: some View {
		VStack(alignment: .trailing, spacing: 5) {
			HStack(spacing: 6) {
				let b = Binding(get: { value ?? "" }, set: { value = $0 })
				Group {
					if isRevealed { TextField("Paste API key", text: b) } else { SecureField("Paste API key", text: b) }
				}
				.textFieldStyle(.plain)
				.font(.system(size: 12, design: .monospaced))
				.focused($isFocused)
				Button {
					isRevealed.toggle()
				} label: {
					Image(systemName: isRevealed ? "eye.slash" : "eye").font(.system(size: 11)).foregroundStyle(
						.secondary)
				}
				.buttonStyle(.plain)
				.help(isRevealed ? "Hide key" : "Show key")
			}
			.padding(.horizontal, 9)
			.frame(width: UI.controlWidth, height: 28)
			.background(UI.fieldFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
			.overlay(
				RoundedRectangle(cornerRadius: 7, style: .continuous)
					.strokeBorder(borderColor, lineWidth: isFocused ? 1.5 : 1)
			)
			.animation(.easeOut(duration: 0.12), value: isFocused)

			Group {
				switch validation {
				case .missing: StatusDot(text: "Not set", color: .secondary.opacity(0.5))
				case .checking: StatusDot(text: "Checking key…", color: .secondary, isSpinning: true)
				case .valid: StatusDot(text: "Key verified", color: .green)
				case .invalid(let reason):
					HStack(spacing: 6) {
						StatusDot(text: reason, color: .red)
						Button("Retry", action: onRetry).buttonStyle(.plain).font(UI.caption).foregroundStyle(
							ZenColor.sky)
					}
				}
			}
			.animation(.easeOut(duration: 0.15), value: validation)
		}
	}

	private var borderColor: Color {
		if isFocused { return ZenColor.sky.opacity(0.8) }
		if case .invalid = validation { return Color.red.opacity(0.6) }
		return UI.fieldStroke
	}
}

// MARK: - Select

struct SelectOption: Identifiable, Hashable {
	let id: String
	let title: String
	var subtitle: String = ""
	var icon: String? = nil
}

/// Monochrome picker showing the current choice; opening reveals a searchable popover list.
struct Select: View {
	let options: [SelectOption]
	@Binding var selection: String
	var isSearchable = false
	var prompt = "Search"
	var width: CGFloat = UI.controlWidth
	var isShowingSubtitleInField = false

	@State private var isOpen = false
	@State private var isHovering = false
	private var current: SelectOption? { options.first { $0.id == selection } }

	var body: some View {
		Button {
			isOpen.toggle()
		} label: {
			HStack(spacing: 8) {
				if let icon = current?.icon {
					Image(systemName: icon).font(.system(size: 11, weight: .medium)).foregroundStyle(ZenColor.dialDim)
						.frame(width: 14)
				}
				Text(PixelText.drawable((current?.title ?? (selection.isEmpty ? "Choose…" : selection)).uppercased()))
					.font(ZenFont.pixel(18)).foregroundStyle(ZenColor.dial).lineLimit(1).fixedSize()
				if isShowingSubtitleInField, let sub = current?.subtitle, !sub.isEmpty {
					Text(sub).font(UI.caption).foregroundStyle(.secondary).lineLimit(1)
				}
				Spacer(minLength: 4)
				Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(ZenColor.muted)
			}
			.padding(.horizontal, 10)
			.frame(minWidth: width, minHeight: 28, maxHeight: 28)
			.fixedSize(horizontal: true, vertical: false)
			.background(
				isOpen ? ZenColor.borderStrong : isHovering ? Color(hex: 0x282825) : ZenColor.buttonDark,
				in: RoundedRectangle(cornerRadius: 7, style: .continuous)
			)
			.overlay(
				RoundedRectangle(cornerRadius: 7, style: .continuous)
					.strokeBorder(isOpen ? ZenColor.sky.opacity(0.45) : UI.fieldStroke, lineWidth: 1)
			)
			.contentShape(Rectangle())
			.animation(.easeOut(duration: 0.12), value: isHovering)
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.popover(isPresented: $isOpen, arrowEdge: .bottom) {
			SelectList(
				options: options, selection: $selection, isSearchable: isSearchable, prompt: prompt,
				width: max(width, 280)
			) { isOpen = false }
		}
	}
}

struct SelectList: View {
	let options: [SelectOption]
	@Binding var selection: String
	let isSearchable: Bool
	let prompt: String
	let width: CGFloat
	let dismiss: () -> Void

	@State private var query = ""
	@State private var highlighted = 0
	@FocusState private var isFocused: Bool

	private var filtered: [SelectOption] {
		let q = query.trimmingCharacters(in: .whitespaces).lowercased()
		guard !q.isEmpty else { return options }
		return options.filter { ($0.title + " " + $0.subtitle + " " + $0.id).lowercased().contains(q) }
	}

	var body: some View {
		VStack(spacing: 0) {
			if isSearchable {
				HStack(spacing: 7) {
					Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
					TextField(prompt, text: $query)
						.textFieldStyle(.plain)
						.font(UI.body)
						.focused($isFocused)
						.onSubmit(pickHighlighted)
						.onChange(of: query) { _ in highlighted = 0 }
				}
				.padding(.horizontal, 12)
				.frame(height: 38)
				Rectangle().fill(UI.hairline).frame(height: 1)
			}
			ScrollViewReader { proxy in
				ScrollView {
					VStack(spacing: 1) {
						if filtered.isEmpty {
							Text("No results").font(UI.body).foregroundStyle(.secondary).padding(.vertical, 18)
						}
						ForEach(Array(filtered.enumerated()), id: \.element.id) { i, o in
							optionRow(option: o, index: i).id(o.id)
						}
					}
					.padding(5)
				}
				.frame(maxHeight: 300)
				.onChange(of: highlighted) { i in
					if filtered.indices.contains(i) { proxy.scrollTo(filtered[i].id) }
				}
			}
		}
		.frame(width: width)
		.fixedSize(horizontal: false, vertical: true)
		.modifier(KeyNav(up: { move(by: -1) }, down: { move(by: 1) }, enter: pickHighlighted, escape: dismiss))
		.onAppear {
			highlighted = filtered.firstIndex { $0.id == selection } ?? 0
			isFocused = true
		}
	}

	private func optionRow(option o: SelectOption, index: Int) -> some View {
		let active = index == highlighted
		return Button {
			pick(option: o)
		} label: {
			HStack(spacing: 9) {
				if let icon = o.icon {
					Image(systemName: icon).font(.system(size: 12)).foregroundStyle(active ? ZenColor.dial : .secondary)
						.frame(width: 16)
				}
				VStack(alignment: .leading, spacing: 1) {
					Text(o.title).font(UI.body)
					if !o.subtitle.isEmpty {
						Text(o.subtitle).font(UI.caption).foregroundStyle(.secondary).lineLimit(2)
					}
				}
				Spacer(minLength: 8)
				if o.id == selection {
					Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(
						ZenColor.sky)
				}
			}
			.padding(.horizontal, 9)
			.padding(.vertical, 6)
			.frame(maxWidth: .infinity, alignment: .leading)
			.background(
				RoundedRectangle(cornerRadius: 6, style: .continuous)
					.fill(active ? Color.primary.opacity(0.09) : .clear)
			)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { if $0 { highlighted = index } }
	}

	private func move(by d: Int) {
		guard !filtered.isEmpty else { return }
		highlighted = (highlighted + d + filtered.count) % filtered.count
	}
	private func pickHighlighted() { if filtered.indices.contains(highlighted) { pick(option: filtered[highlighted]) } }
	private func pick(option o: SelectOption) {
		selection = o.id
		dismiss()
	}
}

/// Arrow / Return / Esc handling.
struct KeyNav: ViewModifier {
	let up: () -> Void, down: () -> Void, enter: () -> Void, escape: () -> Void
	func body(content: Content) -> some View {
		if #available(macOS 14.0, *) {
			content
				.onKeyPress(.upArrow) {
					up()
					return .handled
				}
				.onKeyPress(.downArrow) {
					down()
					return .handled
				}
				.onKeyPress(.return) {
					enter()
					return .handled
				}
				.onKeyPress(.escape) {
					escape()
					return .handled
				}
		} else {
			content
		}
	}
}

// MARK: - Bindings

extension Binding {
	init<Root: AnyObject>(root: Root, keyPath: ReferenceWritableKeyPath<Root, Value>) {
		self.init(get: { root[keyPath: keyPath] }, set: { root[keyPath: keyPath] = $0 })
	}
}

extension Binding where Value: RawRepresentable, Value.RawValue == String {
	var rawValue: Binding<String> {
		Binding<String>(
			get: { wrappedValue.rawValue },
			set: { if let value = Value(rawValue: $0) { wrappedValue = value } })
	}
}

extension Binding where Value == String? {
	var emptyAsNil: Binding<String> {
		Binding<String>(get: { wrappedValue ?? "" }, set: { wrappedValue = $0.isEmpty ? nil : $0 })
	}
}
