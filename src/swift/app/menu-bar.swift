import AppKit
import SwiftUI

/// The menu bar icon: five rounded voice bars, drawn as a template image so it matches
/// the menu bar in light and dark mode. Bars are still when idle and animate per state.
enum BarsIcon {
	static let idle: [CGFloat] = [0.32, 0.62, 1.0, 0.62, 0.32]

	static func image(heights: [CGFloat], isDimmed: Bool = false) -> NSImage {
		let size = NSSize(width: 18, height: 16)
		let img = NSImage(size: size, flipped: false) { rect in
			let barW: CGFloat = 2.2
			let gap: CGFloat = 1.6
			let total = CGFloat(heights.count) * barW + CGFloat(heights.count - 1) * gap
			var x = (rect.width - total) / 2
			NSColor.black.withAlphaComponent(isDimmed ? 0.45 : 1).setFill()
			for h in heights {
				let bh = max(barW, min(1, h) * 13)
				let r = NSRect(x: x, y: (rect.height - bh) / 2, width: barW, height: bh)
				NSBezierPath(roundedRect: r, xRadius: barW / 2, yRadius: barW / 2).fill()
				x += barW + gap
			}
			return true
		}
		img.isTemplate = true
		img.accessibilityDescription = "Zen"
		return img
	}

	/// Menu bar dictation marker: crisp I-beam cursor on the left + 3 compact voice bars so Dictating reads differently
	/// from Listening (5 full bars) right in the macOS menu bar.
	static func dictationImage(heights: [CGFloat]) -> NSImage {
		let size = NSSize(width: 18, height: 16)
		let img = NSImage(size: size, flipped: false) { rect in
			NSColor.black.setFill()
			// Crisp I-beam text cursor on the left
			NSBezierPath(roundedRect: NSRect(x: 2.2, y: 2.5, width: 1.4, height: 11), xRadius: 0.7, yRadius: 0.7).fill()
			NSBezierPath(roundedRect: NSRect(x: 0.9, y: 12.2, width: 4.0, height: 1.3), xRadius: 0.6, yRadius: 0.6)
				.fill()
			NSBezierPath(roundedRect: NSRect(x: 0.9, y: 2.5, width: 4.0, height: 1.3), xRadius: 0.6, yRadius: 0.6)
				.fill()
			// Three voice bars to the right
			let barW: CGFloat = 2.0
			let gap: CGFloat = 1.6
			var x: CGFloat = 7.4
			for h in heights.prefix(3) {
				let bh = max(barW, min(1, h) * 12)
				let r = NSRect(x: x, y: (rect.height - bh) / 2, width: barW, height: bh)
				NSBezierPath(roundedRect: r, xRadius: barW / 2, yRadius: barW / 2).fill()
				x += barW + gap
			}
			return true
		}
		img.isTemplate = true
		img.accessibilityDescription = "Dictating"
		return img
	}
}

/// Zen's pixel eyes (board 11: "the menu bar glyph is just the pixel eyes"), as a template image.
enum EyesIcon {
	/// Two eyes, 5×7 pixels each, white of the eye only (pupils punched out so they read as eyes in one colour).
	private static let eye = [".XXX.", "XXXXX", "XX.XX", "X...X", "X...X", "XX.XX", ".XXX."]

	static func image(isDimmed: Bool = false) -> NSImage {
		let img = NSImage(size: NSSize(width: 18, height: 16), flipped: true) { _ in
			NSColor.black.withAlphaComponent(isDimmed ? 0.45 : 1).setFill()
			let unit: CGFloat = 1.5
			for originX in [2.0, 10.0] as [CGFloat] {
				for (row, line) in eye.enumerated() {
					for (col, ch) in line.enumerated() where ch == "X" {
						NSRect(x: originX + CGFloat(col) * unit, y: 3 + CGFloat(row) * unit, width: unit, height: unit)
							.fill()
					}
				}
			}
			return true
		}
		img.isTemplate = true
		img.accessibilityDescription = "PixelZen"
		return img
	}
}

/// Drives the status item icon from the controller state.
final class MenuBarIcon {
	private weak var button: NSStatusBarButton?
	private var timer: Timer?
	private var phase: Double = 0
	private var smoothed: [CGFloat] = BarsIcon.idle
	private let level: () -> Float

	init(button: NSStatusBarButton?, level: @escaping () -> Float) {
		self.button = button
		self.level = level
		button?.image = EyesIcon.image(isDimmed: true)
	}

	deinit { timer?.invalidate() }

	func update(state: Controller.State) {
		timer?.invalidate()
		timer = nil
		switch state {
		case .starting:
			button?.image = EyesIcon.image(isDimmed: true)
		case .idle:
			smoothed = BarsIcon.idle
			button?.image = EyesIcon.image()
		case .listening(.dictation):
			animate(isDictation: true) { [weak self] t in
				let l = CGFloat(min(1, (self?.level() ?? 0) * 1.6))
				return Self.listeningFrame(time: t, level: l)
			}
		case .listening:
			animate { [weak self] t in
				let l = CGFloat(min(1, (self?.level() ?? 0) * 1.6))
				return Self.listeningFrame(time: t, level: l)
			}
		case .thinking:
			animate { t in Self.thinkingFrame(time: t) }
		case .speaking:
			animate { t in Self.speakingFrame(time: t) }
		}
	}

	/// Follows the mic: louder speech, taller bars (with a little life when quiet).
	static func listeningFrame(time t: Double, level l: CGFloat) -> [CGFloat] {
		var out: [CGFloat] = []
		for (i, base) in BarsIcon.idle.enumerated() {
			let phase: Double = t * 7.0 + Double(i) * 1.7
			let wobble: CGFloat = 0.12 * CGFloat(sin(phase))
			let h: CGFloat = 0.18 + base * (0.25 + l * 0.85) + wobble * (0.3 + l)
			out.append(h)
		}
		return out
	}

	/// A slow wave travelling across the bars.
	static func thinkingFrame(time t: Double) -> [CGFloat] {
		var out: [CGFloat] = []
		for i in 0..<5 {
			let phase: Double = t * 3.2 - Double(i) * 0.9
			let v: Double = (sin(phase) + 1.0) / 2.0
			out.append(0.25 + 0.6 * CGFloat(v))
		}
		return out
	}

	/// Lively, speech-like motion.
	static func speakingFrame(time t: Double) -> [CGFloat] {
		var out: [CGFloat] = []
		for i in 0..<5 {
			let a: Double = sin(t * 8.5 + Double(i) * 1.3)
			let b: Double = cos(t * 3.1 + Double(i) * 0.7)
			out.append(0.3 + 0.7 * CGFloat(abs(a * b)))
		}
		return out
	}

	private func animate(isDictation: Bool = false, frame: @escaping (Double) -> [CGFloat]) {
		let start = Date()
		let timer = Timer(timeInterval: 1.0 / 24, repeats: true) { [weak self] timer in
			guard let self, let button = self.button else { return timer.invalidate() }
			guard button.window?.isVisible == true else { return }
			let target = frame(Date().timeIntervalSince(start))
			// Ease toward the target so motion looks smooth rather than jittery.
			self.smoothed = zip(self.smoothed, target).map { $0 + ($1 - $0) * 0.45 }
			button.image =
				isDictation ? BarsIcon.dictationImage(heights: self.smoothed) : BarsIcon.image(heights: self.smoothed)
		}
		RunLoop.main.add(timer, forMode: .common)  // keep animating while the menu is open
		self.timer = timer
	}
}

/// What the menu says while Zen isn't answering at all: no license, or paused (and for how much longer).
enum MenuRest {
	static func line(
		isLicenseLocked: Bool, pausedUntil: Date?, now: Date = Date()
	) -> (title: String, detail: String)? {
		if isLicenseLocked { return ("PixelZen needs a license", "Activate it below and Zen is back") }
		guard let pausedUntil else { return nil }
		let minutes = minutesLeft(until: pausedUntil, now: now)
		return ("Zen is paused", "Resume below, or it wakes in \(minutes) minute\(minutes == 1 ? "" : "s")")
	}

	/// Whole minutes, rounded up: never "0 min" while it's still paused, and 60 right after a pause for an hour.
	static func minutesLeft(until end: Date, now: Date = Date()) -> Int {
		max(1, Int((end.timeIntervalSince(now) / 60).rounded(.up)))
	}
}

/// Header shown at the top of the menu: what Zen is doing right now.
struct MenuHeader: View {
	let title: String
	let detail: String
	let color: Color
	/// Zen is out on the desktop; nil hides the button (before setup, or while the license is locked).
	var isPetOut: Bool? = nil
	var togglePet: () -> Void = {}
	@State private var isHovering = false

	var body: some View {
		HStack(spacing: 10) {
			ZenMascotView(mood: .awake, isAnimating: false).frame(width: 30, height: 30)
			VStack(alignment: .leading, spacing: 1) {
				PixelText(title, size: 20, tracking: 0.04)
				if !detail.isEmpty {
					Text(detail).font(.system(size: 11)).foregroundStyle(ZenColor.muted).lineLimit(1)
						.truncationMode(.tail)
				}
			}
			Spacer(minLength: 0)
			if let isPetOut {
				// Out onto the desktop, or back up into the notch, in one click (icon-first).
				Button(action: togglePet) {
					Image(systemName: isPetOut ? "arrow.up.to.line" : "macwindow.on.rectangle")
						.font(.system(size: 12, weight: .semibold))
						.foregroundStyle(isHovering ? ZenColor.sky : ZenColor.dial)
						.frame(width: 28, height: 26)
						.background(
							RoundedRectangle(cornerRadius: 7, style: .continuous)
								.fill(isHovering ? ZenColor.sky.opacity(0.16) : Color.white.opacity(0.09))
						)
						.overlay(
							RoundedRectangle(cornerRadius: 7, style: .continuous)
								.strokeBorder(Color.white.opacity(isHovering ? 0.16 : 0.06), lineWidth: 1)
						)
						.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
				.onHover { isHovering = $0 }
				.help(isPetOut ? "Send Zen back into the notch" : "Let Zen out onto your desktop")
				.accessibilityLabel(isPetOut ? "Send Zen back into the notch" : "Let Zen out onto your desktop")
			}
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 8)
		.frame(width: 280, alignment: .leading)
		.environment(\.colorScheme, .dark)
	}
}

/// The top of the menu bar menu: what you do most, one click each, as Control Center does it. A switch lights up
/// while it's on.
struct MenuTiles: View {
	struct Tile: Identifiable {
		let id: String
		let title: String
		let symbol: String
		var isOn = false
		var isEnabled = true
		let help: String
		let action: () -> Void
	}

	let tiles: [Tile]

	var body: some View {
		HStack(spacing: 6) {
			ForEach(tiles) { tile in MenuTileButton(tile: tile) }
		}
		.padding(.horizontal, 12)
		.padding(.vertical, 6)
		.frame(width: 280)
		.environment(\.colorScheme, .dark)
	}
}

private struct MenuTileButton: View {
	let tile: MenuTiles.Tile
	@State private var isHovering = false

	var body: some View {
		Button(action: tile.action) {
			VStack(spacing: 5) {
				Image(systemName: tile.symbol)
					.font(.system(size: 16, weight: .semibold))
					.foregroundStyle(tile.isOn ? ZenColor.ink : ZenColor.dial)
					.frame(width: 46, height: 38)
					.background(
						RoundedRectangle(cornerRadius: 11, style: .continuous)
							.fill(
								tile.isOn
									? ZenColor.sky : Color.white.opacity(isHovering && tile.isEnabled ? 0.17 : 0.08))
					)
				PixelText(tile.title, size: 14, color: tile.isOn ? ZenColor.dial : ZenColor.muted)
					.lineLimit(1)
			}
			.frame(maxWidth: .infinity)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.disabled(!tile.isEnabled)
		.opacity(tile.isEnabled ? 1 : 0.4)
		.onHover { isHovering = $0 }
		.animation(.easeOut(duration: 0.12), value: isHovering)
		.animation(.easeOut(duration: 0.15), value: tile.isOn)
		.help(tile.help)
		.accessibilityLabel(tile.title)
		.accessibilityAddTraits(tile.isOn ? .isSelected : [])
	}
}

/// Which engine thinks: both side by side, one click to switch (it was a submenu).
struct MenuEngineSwitch: View {
	let current: EngineID
	let pick: (EngineID) -> Void

	var body: some View {
		HStack(spacing: 4) {
			PixelText("Engine", size: 15, color: ZenColor.muted, tracking: 0.08)
			Spacer(minLength: 6)
			ForEach(EngineID.allCases) { engine in
				Button {
					pick(engine)
				} label: {
					HStack(spacing: 5) {
						BrandLogo.engine(
							engine, size: 12,
							color: engine == current
								? (engine == .claude ? BrandLogo.claudeBrandColor : ZenColor.dial) : ZenColor.muted)
						PixelText(engine.title, size: 16, color: engine == current ? ZenColor.dial : ZenColor.muted)
					}
					.padding(.horizontal, 9)
					.frame(height: 24)
					.background(
						RoundedRectangle(cornerRadius: 7, style: .continuous)
							.fill(engine == current ? Color.white.opacity(0.14) : .clear)
					)
					.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
				.help(engine == current ? "\(engine.title) is thinking" : "Switch to \(engine.title)")
			}
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 4)
		.frame(width: 280)
		.environment(\.colorScheme, .dark)
	}
}
