import SwiftUI

/// The Paper file's tokens ("PixelZen — Zen in the Notch"). Zen's own surfaces are dark: the island is pure black,
/// windows are near-black with recessed rows. Pixel type (VT323) carries Zen's voice; SF Pro carries the fine print.
enum ZenColor {
	static let island = Color(hex: 0x000000)
	/// Warm obsidian window & sidebar surfaces inspired by Claude's calm dark chrome.
	static let window = Color(hex: 0x121211)
	static let sidebar = Color(hex: 0x0E0E0D)
	static let recess = Color(hex: 0x1A1A18)
	static let recessLine = Color(hex: 0x2B2B28)
	static let border = Color(hex: 0x262623)
	static let borderStrong = Color(hex: 0x3A3A36)
	static let buttonDark = Color(hex: 0x21211F)
	static let chip = Color(hex: 0x262624)
	static let dial = Color(hex: 0xF3F2EE)
	static let dialDim = Color(hex: 0xA3A29D)
	static let muted = Color(hex: 0x8A8984)
	static let faint = Color(hex: 0x5E5D59)
	static let ink = Color(hex: 0x111110)
	static let desk = Color(hex: 0xECECEA)
	/// Claude's brand colour (warm terracotta).
	static let amber = Color(hex: 0xD97757)
	/// Ready / Allowed / ChatGPT semantic mint.
	static let mint = Color(hex: 0x46E0A0)
	static let warn = Color(hex: 0xFF5A3C)
	/// Zen's primary interactive accent & live body gradient.
	static let sky = Color(hex: 0x5CCCF9)
	static let lilac = Color(hex: 0xA99BF0)
	static let orchid = Color(hex: 0xC99CEB)
	static let blush = Color(hex: 0xFF7FC4)
	static let liveGradient = LinearGradient(colors: [sky, lilac, blush], startPoint: .leading, endPoint: .trailing)
}

extension Color {
	init(hex: UInt32, opacity: Double = 1) {
		self.init(
			.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
			blue: Double(hex & 0xFF) / 255, opacity: opacity)
	}
}

/// Type styles. Pixel sizes are the Paper sizes (VT323 px); fine print is SF Pro.
enum ZenFont {
	static func pixel(_ size: CGFloat) -> Font { Pixel.font(size) }
	static func ui(_ size: CGFloat, weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
}

// MARK: - Text

/// Zen's voice: pixel type, upper-cased like the designs.
struct PixelText: View {
	let text: String
	var size: CGFloat = 20
	var color = ZenColor.dial
	var tracking: CGFloat = 0
	var isUppercased = true

	init(
		_ text: String, size: CGFloat = 20, color: Color = ZenColor.dial, tracking: CGFloat = 0,
		isUppercased: Bool = true
	) {
		self.text = text
		self.size = size
		self.color = color
		self.tracking = tracking
		self.isUppercased = isUppercased
	}

	var body: some View {
		Text(Self.drawable(isUppercased ? text.uppercased() : text))
			.font(ZenFont.pixel(size)).tracking(size * tracking).foregroundStyle(color)
	}

	/// The pixel font has no "…" and draws "_" instead ("LOADING USAGE_"): three dots read right.
	static func drawable(_ text: String) -> String { text.replacingOccurrences(of: "…", with: "...") }
}

/// The SF Pro fine print under pixel titles.
struct FinePrint: View {
	let text: String
	var size: CGFloat = 12
	var color = ZenColor.muted

	init(_ text: String, size: CGFloat = 12, color: Color = ZenColor.muted) {
		self.text = text
		self.size = size
		self.color = color
	}

	var body: some View {
		Text(text).font(ZenFont.ui(size)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
	}
}

// MARK: - Buttons

enum ZenButtonKind {
	/// Light pill on dark: the step forward.
	case primary
	/// Dark pill: back, skip, secondary choices.
	case secondary
	/// Small chip-sized action inside a row (INSTALL, GRANT…).
	case chip
	/// Small light chip (the one action in a row that matters right now).
	case chipPrimary
	/// Red text on dark: stop, forget.
	case danger
}

struct ZenButtonStyle: ButtonStyle {
	var kind = ZenButtonKind.primary
	var isWide = false

	func makeBody(configuration: Configuration) -> some View {
		let isChip = kind == .chip || kind == .chipPrimary
		configuration.label
			.font(ZenFont.pixel(isChip ? 18 : 20))
			.textCase(.uppercase)
			.lineLimit(1)
			.foregroundStyle(foreground)
			.padding(.horizontal, isChip ? 12 : 18)
			.frame(height: isChip ? 28 : 38)
			.frame(maxWidth: isWide ? .infinity : nil)
			.background(RoundedRectangle(cornerRadius: isChip ? 8 : 10, style: .continuous).fill(background))
			.contentShape(Rectangle())
			.opacity(configuration.isPressed ? 0.75 : 1)
			.scaleEffect(configuration.isPressed ? 0.97 : 1)
			.animation(.easeOut(duration: 0.12), value: configuration.isPressed)
	}

	private var foreground: Color {
		switch kind {
		case .primary, .chipPrimary: return ZenColor.ink
		case .secondary, .chip: return ZenColor.dial
		case .danger: return ZenColor.warn
		}
	}

	private var background: Color {
		switch kind {
		case .primary, .chipPrimary: return ZenColor.dial
		case .secondary, .danger: return ZenColor.buttonDark
		case .chip: return ZenColor.chip
		}
	}
}

extension ButtonStyle where Self == ZenButtonStyle {
	static func zen(_ kind: ZenButtonKind = .primary, wide: Bool = false) -> ZenButtonStyle {
		ZenButtonStyle(kind: kind, isWide: wide)
	}
}

// MARK: - Rows, cards, controls

/// A recessed row: pixel title, SF subtitle, trailing accessory. The workhorse of setup and Settings.
struct ZenRow<Leading: View, Trailing: View>: View {
	let title: String
	var subtitle: String? = nil
	var isSelected = false
	var titleSize: CGFloat = 20
	@ViewBuilder var leading: () -> Leading
	@ViewBuilder var trailing: () -> Trailing

	var body: some View {
		HStack(spacing: 12) {
			leading()
			VStack(alignment: .leading, spacing: 1) {
				PixelText(title, size: titleSize)
				if let subtitle { FinePrint(subtitle) }
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			trailing()
		}
		.padding(.horizontal, 12).padding(.vertical, 10)
		.background(
			RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ZenColor.recess)
				.overlay(
					RoundedRectangle(cornerRadius: 12, style: .continuous)
						.strokeBorder(isSelected ? ZenColor.borderStrong : ZenColor.recess, lineWidth: 1))
		)
	}
}

extension ZenRow where Leading == EmptyView {
	init(
		title: String, subtitle: String? = nil, isSelected: Bool = false, titleSize: CGFloat = 20,
		@ViewBuilder trailing: @escaping () -> Trailing
	) {
		self.init(
			title: title, subtitle: subtitle, isSelected: isSelected, titleSize: titleSize, leading: { EmptyView() },
			trailing: trailing)
	}
}

/// The engine's dot: amber for Claude, mint for ChatGPT.
struct EngineDot: View {
	var color: Color
	var size: CGFloat = 8
	var body: some View { RoundedRectangle(cornerRadius: size / 2).fill(color).frame(width: size, height: size) }
}

/// A radio in the Paper style: a thick light ring when on, a thin dim ring when off.
struct ZenRadio: View {
	var isOn: Bool
	var body: some View {
		Circle()
			.strokeBorder(isOn ? ZenColor.dial : ZenColor.borderStrong, lineWidth: isOn ? 5 : 1.5)
			.frame(width: 18, height: 18)
	}
}

/// A pixel progress bar: square segments that fill with a colour (or Zen's gradient).
struct SegmentedProgress: View {
	var fraction: Double
	var segments = 10
	var color: Color? = ZenColor.sky
	var height: CGFloat = 8
	var spacing: CGFloat = 2

	var body: some View {
		let filled = Int((min(max(fraction, 0), 1) * Double(segments)).rounded(.down))
		HStack(spacing: spacing) {
			ForEach(0..<segments, id: \.self) { i in
				Rectangle()
					.fill(i < filled ? fill(index: i) : ZenColor.recessLine)
					.frame(height: height)
			}
		}
		.animation(.easeOut(duration: 0.25), value: filled)
		.accessibilityElement()
		.accessibilityValue("\(Int(fraction * 100)) percent")
	}

	private func fill(index: Int) -> Color {
		if let color { return color }
		let stops = [ZenColor.sky, ZenColor.lilac, ZenColor.orchid, ZenColor.blush]
		return stops[min(stops.count - 1, index * stops.count / max(1, segments))]
	}
}

/// Step dots: the current step is a long bar.
struct StepDots: View {
	var count: Int
	var current: Int
	var body: some View {
		HStack(spacing: 6) {
			ForEach(0..<count, id: \.self) { i in
				Rectangle()
					.fill(i == current ? ZenColor.dial : ZenColor.borderStrong)
					.frame(width: i == current ? 18 : 6, height: 6)
			}
		}
		.animation(.spring(response: 0.3, dampingFraction: 0.8), value: current)
		.accessibilityLabel("Step \(current + 1) of \(count)")
	}
}

/// The Paper toggle: a 38×22 squircle, sky when on, with a square knob.
struct ZenToggleStyle: ToggleStyle {
	func makeBody(configuration: Configuration) -> some View {
		HStack(spacing: 8) {
			configuration.label
			RoundedRectangle(cornerRadius: 5, style: .continuous)
				.fill(configuration.isOn ? ZenColor.sky : Color(hex: 0x2E2E2E))
				.frame(width: 38, height: 22)
				.overlay(alignment: configuration.isOn ? .trailing : .leading) {
					RoundedRectangle(cornerRadius: 3, style: .continuous).fill(ZenColor.dial)
						.frame(width: 16, height: 16).padding(3)
				}
				.animation(.spring(response: 0.25, dampingFraction: 0.8), value: configuration.isOn)
				.contentShape(Rectangle())
				.onTapGesture { configuration.isOn.toggle() }
				.accessibilityElement()
				.accessibilityAddTraits(.isButton)
				.accessibilityValue(configuration.isOn ? "On" : "Off")
		}
	}
}

extension ToggleStyle where Self == ZenToggleStyle {
	static var zen: ZenToggleStyle { ZenToggleStyle() }
}

/// A segmented choice in pixel type (COMPACT | COMFY, MED | HIGH | MAX…).
struct PixelSegmented<Value: Hashable>: View {
	let options: [(Value, String)]
	@Binding var selection: Value

	var body: some View {
		HStack(spacing: 2) {
			ForEach(options, id: \.0) { value, title in
				Button {
					selection = value
				} label: {
					PixelText(title, size: 16, color: value == selection ? ZenColor.dial : ZenColor.muted)
						.padding(.horizontal, 8).frame(height: 22)
						.background(
							RoundedRectangle(cornerRadius: 5).fill(value == selection ? ZenColor.borderStrong : .clear))
				}
				.buttonStyle(.plain)
			}
		}
		.padding(2)
		.background(RoundedRectangle(cornerRadius: 7).fill(ZenColor.window))
	}
}

/// A keycap (fn, ⌘, esc…), as in Settings → Keyboard.
struct KeyCap: View {
	let label: String
	var isLit = false
	var body: some View {
		Text(label)
			.font(ZenFont.pixel(16))
			.foregroundStyle(isLit ? ZenColor.ink : ZenColor.dial)
			.padding(.horizontal, 6).frame(minWidth: 22, minHeight: 22)
			.background(RoundedRectangle(cornerRadius: 5).fill(isLit ? ZenColor.sky : ZenColor.chip))
	}
}

/// A small pixel section label ("NOTCH", "MCP SERVERS"…).
struct SectionLabel: View {
	let text: String
	init(_ text: String) { self.text = text }
	var body: some View { PixelText(text, size: 15, color: ZenColor.muted, tracking: 0.1) }
}

/// Pixel status words at the end of a row.
struct StatusWord: View {
	enum Tone { case ready, warn, neutral, live }
	let text: String
	var tone = Tone.ready
	var body: some View {
		PixelText(text, size: 19, color: color)
	}
	private var color: Color {
		switch tone {
		case .ready: return ZenColor.mint
		case .warn: return ZenColor.warn
		case .neutral: return ZenColor.muted
		case .live: return ZenColor.sky
		}
	}
}

// MARK: - Dark window chrome

extension View {
	/// The dark Zen window background (setup, Settings, Threads).
	func zenWindowBackground() -> some View {
		self.background(ZenColor.window).preferredColorScheme(.dark)
	}
}
