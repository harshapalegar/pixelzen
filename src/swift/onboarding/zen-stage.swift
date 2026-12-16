import SwiftUI

/// The first thing a new user sees: Zen floating in a small night sky that glows in its colours, with a miniature
/// notch above it acting out what Zen does, on a loop. Hold the talk key → the island drops out listening → "On it"
/// while Zen works → "Done". It explains the product in eight seconds without a word of instructions, and it's the
/// same island they'll see a minute later in their own notch.
///
/// Reduce Motion shows one still frame (Zen listening) instead of the loop.
struct ZenStage: View {
	/// The talk key's label ("⌥", "fn").
	var talkKey: String
	var height: CGFloat = 236
	/// What the miniature island acts out.
	var request = "Tidy up my desktop"
	var working = "Sorting 24 files"
	var done = "Desktop tidy · 24 files in 4 folders"

	/// Previews: a moment of the loop to draw, frozen.
	var frozenAt: Double?

	@State private var start = Date()
	/// Its window is closed but kept (setup, a key to switch to): it went on drawing 30 times a second.
	@State private var isOnScreen = true
	private var isReduced: Bool { NotchMotion.isReduced }

	var body: some View {
		TimelineView(.animation(minimumInterval: 1.0 / 30, paused: isReduced || frozenAt != nil || !isOnScreen)) {
			context in
			let t = frozenAt ?? (isReduced ? 2.8 : context.date.timeIntervalSince(start))
			let beat = StageBeat.at(time: t)
			ZStack(alignment: .top) {
				StageSky(time: t)
				MiniIsland(beat: beat, time: t, request: request, working: working, done: done)
					.animation(.spring(response: 0.5, dampingFraction: 0.78), value: beat)
				zen(beat: beat, time: t)
				keyCap(beat: beat)
			}
			.frame(maxWidth: .infinity)
			.frame(height: height)
			.clipped()
			// Melts into the window below instead of ending in a hard edge.
			.mask(
				LinearGradient(
					stops: [.init(color: .black, location: 0.72), .init(color: .clear, location: 1)],
					startPoint: .top, endPoint: .bottom))
		}
		.readsOnScreen($isOnScreen)
		.accessibilityElement(children: .ignore)
		.accessibilityLabel("Zen, the assistant that lives in your notch")
	}

	private func zen(beat: StageBeat, time t: Double) -> some View {
		// A slow float, with a happy hop when the job's done. Elevation drives Zen's built-in grounded shadow.
		let bob = sin(t * 1.7) * 5
		let hop = StageBeat.hop(time: t)
		let elevation = max(0, CGFloat(hop - bob + 5))
		let simLevel: Float =
			beat == .listening ? Float(0.35 + 0.45 * abs(sin(t * 6.5))) : 0
		return ZenMascotView(
			mood: beat.mood,
			level: { simLevel },
			isAnimating: false,
			elevation: elevation,
			extra: beat == .done ? .confetti : .none,
			frozenAt: isReduced ? nil : t
		)
		.frame(width: 108, height: 108)
		.padding(.top, 98)
	}

	private func keyCap(beat: StageBeat) -> some View {
		let isDown = beat == .listening || beat == .pressing
		return PixelText(talkKey, size: 26, color: ZenColor.ink, isUppercased: false)
			.frame(width: 46, height: 40)
			.background(
				RoundedRectangle(cornerRadius: 9, style: .continuous).fill(ZenColor.dial)
					.shadow(color: .black.opacity(0.5), radius: 0, x: 0, y: isDown ? 1 : 4)
			)
			.offset(y: isDown ? 3 : 0)
			.overlay(alignment: .top) {
				PixelText("Hold", size: 14, color: ZenColor.dialDim).offset(y: -20)
			}
			.opacity(beat.showsKey ? 1 : 0)
			.scaleEffect(beat.showsKey ? 1 : 0.8)
			.animation(.spring(response: 0.3, dampingFraction: 0.7), value: beat)
			.frame(maxWidth: .infinity, alignment: .trailing)
			.padding(.trailing, 44)
			.padding(.top, 150)
	}
}

/// Where the loop is. Eight seconds: rest, press, listen, work, done, fold.
enum StageBeat: Equatable {
	case resting, pressing, listening, working, done

	static let length = 8.6
	static let doneStart = 6.2

	static func at(time: Double) -> StageBeat {
		switch time.truncatingRemainder(dividingBy: length) {
		case ..<1.0: return .resting
		case ..<1.6: return .pressing
		case ..<4.2: return .listening
		case ..<doneStart: return .working
		case ..<8.0: return .done
		default: return .resting
		}
	}

	/// How high Zen hops when the job's done: a second of it, each time round (it only hopped the first time).
	static func hop(time: Double) -> Double {
		guard at(time: time) == .done else { return 0 }
		let since = time.truncatingRemainder(dividingBy: length) - doneStart
		return abs(sin(since * 7)) * 10 * max(0, 1 - since)
	}

	var mood: ZenMood {
		switch self {
		case .resting: return .awake
		case .pressing, .listening: return .listen
		case .working: return .work
		case .done: return .happy
		}
	}

	var showsKey: Bool { self == .pressing || self == .listening }
}

/// A dark sky with a slow aurora in Zen's colours and a few twinkling pixel stars.
private struct StageSky: View {
	let time: Double

	var body: some View {
		ZStack {
			LinearGradient(
				colors: [Color(hex: 0x07070C), Color(hex: 0x111024), ZenColor.window], startPoint: .top,
				endPoint: .bottom)
			// The aurora: three soft blobs drifting on different periods, so it never visibly repeats.
			GeometryReader { g in
				let w = g.size.width
				let h = g.size.height
				ZStack {
					blob(ZenColor.sky, x: w * (0.26 + 0.07 * sin(time * 0.31)), y: h * 0.6, size: w * 0.62)
					blob(ZenColor.lilac, x: w * (0.52 + 0.05 * sin(time * 0.23 + 1)), y: h * 0.48, size: w * 0.56)
					blob(ZenColor.blush, x: w * (0.76 + 0.07 * sin(time * 0.37 + 2)), y: h * 0.64, size: w * 0.58)
				}
				.opacity(0.42)
			}
			Canvas { gc, size in
				for star in Self.stars {
					let twinkle = 0.35 + 0.65 * (0.5 + 0.5 * sin(time * star.speed + star.phase))
					let p = CGPoint(x: star.x * size.width, y: star.y * size.height)
					let unit = star.size
					var plus = Path()
					plus.addRect(CGRect(x: p.x - unit / 2, y: p.y - unit * 1.5, width: unit, height: unit * 3))
					plus.addRect(CGRect(x: p.x - unit * 1.5, y: p.y - unit / 2, width: unit * 3, height: unit))
					gc.fill(plus, with: .color(star.color.opacity(twinkle)))
				}
			}
		}
	}

	/// A soft light: a radial gradient fading to nothing (cheaper than blurring a shape, and it draws everywhere).
	private func blob(_ color: Color, x: CGFloat, y: CGFloat, size: CGFloat) -> some View {
		Circle()
			.fill(
				RadialGradient(
					colors: [color, color.opacity(0.35), color.opacity(0)], center: .center, startRadius: 0,
					endRadius: size / 2)
			)
			.frame(width: size, height: size)
			.scaleEffect(x: 1, y: 0.7)
			.position(x: x, y: y)
	}

	private struct Star {
		let x: CGFloat, y: CGFloat, size: CGFloat, speed: Double, phase: Double
		let color: Color
	}

	private static let stars: [Star] = [
		Star(x: 0.09, y: 0.30, size: 2, speed: 1.3, phase: 0, color: ZenColor.sky),
		Star(x: 0.19, y: 0.68, size: 1.5, speed: 1.9, phase: 1, color: ZenColor.dial),
		Star(x: 0.30, y: 0.22, size: 1.5, speed: 1.1, phase: 2, color: ZenColor.dial),
		Star(x: 0.80, y: 0.26, size: 2, speed: 1.6, phase: 0.5, color: ZenColor.blush),
		Star(x: 0.90, y: 0.52, size: 1.5, speed: 2.1, phase: 1.7, color: ZenColor.dial),
		Star(x: 0.70, y: 0.78, size: 1.5, speed: 1.4, phase: 2.6, color: ZenColor.lilac),
		Star(x: 0.12, y: 0.86, size: 2, speed: 1.2, phase: 3.1, color: ZenColor.lilac),
		Star(x: 0.62, y: 0.16, size: 1.5, speed: 1.8, phase: 0.9, color: ZenColor.dial),
	]
}

/// The notch in miniature, hanging from the top of the stage: a closed pill at rest, then it pours out to say what
/// Zen hears, what it's doing and what it did. Same shape and shadow as the real one.
private struct MiniIsland: View {
	let beat: StageBeat
	let time: Double
	let request: String
	let working: String
	let done: String

	private static let shoulder: CGFloat = 7

	var body: some View {
		let isOpen = beat != .resting && beat != .pressing
		VStack(alignment: .leading, spacing: 5) {
			if isOpen {
				HStack(spacing: 6) {
					Circle().fill(dotColor).frame(width: 5, height: 5)
					PixelText(label, size: 14, color: labelColor, tracking: 0.06)
					Spacer(minLength: 8)
					if beat == .listening { bars } else if beat == .working { dots }
				}
				PixelText(line, size: 17, color: ZenColor.dial, isUppercased: false)
					.lineLimit(1)
					.id(beat)
					.transition(.opacity.combined(with: .move(edge: .bottom)))
			}
		}
		.padding(.horizontal, 14)
		.padding(.top, isOpen ? 12 : 0)
		.padding(.bottom, isOpen ? 11 : 0)
		.frame(width: isOpen ? 272 : 96, height: isOpen ? 62 : 22, alignment: .topLeading)
		.notchBackground(ZenColor.island, shoulder: Self.shoulder, bottomRadius: isOpen ? 16 : 9)
		.modifier(NotchShadow(isShown: true, depth: 0.6, isGlowing: beat == .listening, time: time))
	}

	private var label: String {
		switch beat {
		case .resting, .pressing, .listening: return "Listening"
		case .working: return "On it"
		case .done: return "Done"
		}
	}

	private var labelColor: Color {
		switch beat {
		case .done: return ZenColor.mint
		case .working: return ZenColor.amber
		default: return ZenColor.sky
		}
	}

	private var dotColor: Color { labelColor }

	/// What you said, typed out as you say it; then the step; then the result.
	private var line: String {
		switch beat {
		case .resting, .pressing: return ""
		case .listening:
			let progress = min(1, max(0, (time.truncatingRemainder(dividingBy: StageBeat.length) - 1.7) / 1.8))
			return String(request.prefix(Int(Double(request.count) * progress)))
		case .working: return working
		case .done: return done
		}
	}

	private var bars: some View {
		HStack(spacing: 2) {
			ForEach(0..<7, id: \.self) { i in
				let h = 3 + 9 * abs(sin(time * 9 + Double(i) * 0.9)) * (0.5 + 0.5 * sin(time * 2.3 + Double(i)))
				RoundedRectangle(cornerRadius: 1).fill(ZenColor.liveGradient).frame(width: 2.5, height: h)
			}
		}
		.frame(height: 12)
	}

	private var dots: some View {
		HStack(spacing: 3) {
			ForEach(0..<3, id: \.self) { i in
				Rectangle().fill(ZenColor.amber)
					.frame(width: 3, height: 3)
					.opacity(0.3 + 0.7 * max(0, sin(time * 6 - Double(i) * 0.8)))
			}
		}
	}
}

/// Pixel text that types itself in, a letter at a time, the first time it appears.
struct TypedPixelText: View {
	let text: String
	var size: CGFloat = 30
	var tracking: CGFloat = 0.02
	/// Seconds before the first letter.
	var delay: Double = 0.2
	var perLetter: Double = 0.045
	@State private var start = Date()
	/// It's all there: nothing left to draw.
	@State private var isTyped = false
	@State private var isOnScreen = true

	var body: some View {
		let total = delay + perLetter * Double(text.count)
		TimelineView(.animation(minimumInterval: 1.0 / 30, paused: NotchMotion.isReduced || isTyped || !isOnScreen)) {
			context in
			let elapsed = context.date.timeIntervalSince(start)
			let count =
				NotchMotion.isReduced || isTyped || elapsed >= total
				? text.count : max(0, Int((elapsed - delay) / perLetter))
			ZStack(alignment: .leading) {
				// The full text, invisible, holds the layout still while the letters arrive.
				PixelText(text, size: size, tracking: tracking).opacity(0)
				PixelText(
					String(text.prefix(count)) + (count < text.count && count > 0 ? "_" : ""), size: size,
					tracking: tracking)
			}
		}
		.readsOnScreen($isOnScreen)
		.task {
			try? await Task.sleep(for: .seconds(total + 0.2))
			isTyped = true
		}
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(text)
	}
}

/// Lines that rise into place one after another when the screen appears.
struct Staggered: ViewModifier {
	let index: Int
	var delay: Double = 0.55
	@State private var isShown = false

	func body(content: Content) -> some View {
		content
			.opacity(isShown ? 1 : 0)
			.offset(y: isShown ? 0 : 10)
			.onAppear {
				if NotchMotion.isReduced {
					isShown = true
					return
				}
				withAnimation(.spring(response: 0.5, dampingFraction: 0.82).delay(delay + Double(index) * 0.13)) {
					isShown = true
				}
			}
	}
}
