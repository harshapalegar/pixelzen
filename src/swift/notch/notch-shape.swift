import SwiftUI

/// The outline of everything that hangs from the notch: flush with the top of the screen, flaring into it with two
/// concave "shoulders", straight sides and rounded bottom corners. The shoulders are what make it read as part of
/// the screen's edge rather than a box pinned under it: the black runs into the top edge the way the camera
/// housing does.
///
/// The body sits `shoulder` points in from each side of the frame; the shoulders fill that margin. Give the view
/// `.padding(.horizontal, shoulder)` (or use `notchBackground`) so the content keeps its width.
struct NotchShape: InsettableShape {
	var shoulder: CGFloat
	var bottomRadius: CGFloat
	var inset: CGFloat = 0

	var animatableData: AnimatablePair<CGFloat, CGFloat> {
		get { AnimatablePair(shoulder, bottomRadius) }
		set {
			shoulder = newValue.first
			bottomRadius = newValue.second
		}
	}

	func inset(by amount: CGFloat) -> NotchShape {
		var shape = self
		shape.inset += amount
		return shape
	}

	func path(in rect: CGRect) -> Path {
		let r = rect.insetBy(dx: inset, dy: inset)
		guard r.width > 0, r.height > 0 else { return Path() }
		let s = max(0, min(shoulder, r.width / 4, r.height / 2))
		let bodyMinX = r.minX + s
		let bodyMaxX = r.maxX - s
		let b = max(0, min(bottomRadius, (bodyMaxX - bodyMinX) / 2, r.height - s))
		// (SwiftUI's y axis points down, so `clockwise` reads mirrored: each arc below takes the short way round.)
		var p = Path()
		p.move(to: CGPoint(x: r.minX, y: r.minY))
		// Left shoulder: from the screen's edge, curving down into the body's side (a quarter of a circle, so the
		// tangent meets the top edge and the side without a kink).
		p.addArc(
			center: CGPoint(x: r.minX, y: r.minY + s), radius: s, startAngle: .degrees(-90), endAngle: .degrees(0),
			clockwise: false)
		p.addLine(to: CGPoint(x: bodyMinX, y: r.maxY - b))
		p.addArc(
			center: CGPoint(x: bodyMinX + b, y: r.maxY - b), radius: b, startAngle: .degrees(180),
			endAngle: .degrees(90), clockwise: true)
		p.addLine(to: CGPoint(x: bodyMaxX - b, y: r.maxY))
		p.addArc(
			center: CGPoint(x: bodyMaxX - b, y: r.maxY - b), radius: b, startAngle: .degrees(90),
			endAngle: .degrees(0), clockwise: true)
		p.addLine(to: CGPoint(x: bodyMaxX, y: r.minY + s))
		// Right shoulder, mirrored.
		p.addArc(
			center: CGPoint(x: r.maxX, y: r.minY + s), radius: s, startAngle: .degrees(180),
			endAngle: .degrees(270), clockwise: false)
		p.closeSubpath()
		return p
	}
}

extension View {
	/// Draws `fill` behind the view in the notch outline, with the shoulders added either side of it (the view keeps
	/// its width; the shape grows by `shoulder` on each side) and clips the view to the same outline.
	func notchBackground(_ fill: Color, shoulder: CGFloat, bottomRadius: CGFloat) -> some View {
		let shape = NotchShape(shoulder: shoulder, bottomRadius: bottomRadius)
		return self.padding(.horizontal, shoulder)
			.background(shape.fill(fill))
			.clipShape(shape)
	}
}

/// Grows a notch panel out of the notch: the panel is revealed through a notch outline that starts the size of the
/// camera housing and springs out to the panel's full size (and back on the way in), so the black visibly pours
/// out of the notch instead of fading in as a box. Pair with an animation on `isShown`.
struct NotchReveal: ViewModifier {
	var isShown: Bool
	/// The outline while closed: the camera housing (or the virtual notch), shoulders included.
	var collapsed: CGSize
	var shoulder: CGFloat
	var bottomRadius: CGFloat
	/// Over a real camera housing the closed outline is hidden by the housing itself, so the black stays solid and
	/// simply pours out of it. Elsewhere (a virtual notch) it fades in as it grows.
	var isOverHardware = false

	func body(content: Content) -> some View {
		content
			.opacity(isShown || isOverHardware ? 1 : 0)
			.mask {
				GeometryReader { g in
					NotchShape(
						shoulder: shoulder,
						bottomRadius: isShown ? bottomRadius : min(bottomRadius, collapsed.height / 2)
					)
					.frame(
						width: isShown ? g.size.width : min(g.size.width, collapsed.width),
						height: isShown ? g.size.height : min(g.size.height, collapsed.height)
					)
					.frame(width: g.size.width, height: g.size.height, alignment: .top)
				}
			}
	}
}

/// Grows a surface out of the camera island: it's revealed through a rounded outline that starts as the camera's capsule
/// and springs out to the surface's full size (and back on the way in). The capsule it starts as sits under the one
/// macOS draws around the camera, in a window above Zen's, so the black stays solid and pours out of the camera.
struct IslandReveal: ViewModifier {
	var isShown: Bool
	var island: IslandChrome
	/// The surface's own corners, all four alike.
	var radius: CGFloat

	func body(content: Content) -> some View {
		content.mask {
			GeometryReader { g in
				RoundedRectangle(cornerRadius: isShown ? radius : island.pill.height / 2, style: .continuous)
					.frame(
						width: isShown ? g.size.width : min(g.size.width, island.pill.width),
						height: isShown ? g.size.height : min(g.size.height, island.pill.height)
					)
					.offset(y: isShown ? 0 : island.pillTopInSurface)
					.frame(width: g.size.width, height: g.size.height, alignment: .top)
			}
		}
	}
}

enum NotchMotion {
	static var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
	/// Out of the notch: quick, with a touch of overshoot so it lands rather than stops.
	static var open: Animation {
		isReduced ? .easeOut(duration: 0.15) : .spring(response: 0.46, dampingFraction: 0.8, blendDuration: 0.1)
	}
	/// Back in: faster and without bounce (a panel shouldn't wobble on its way out of sight).
	static var close: Animation { isReduced ? .easeIn(duration: 0.12) : .spring(response: 0.3, dampingFraction: 1) }
	/// How long `close` takes to settle, before the window can be ordered out.
	static var closeDuration: TimeInterval { isReduced ? 0.14 : 0.32 }
}

/// The soft shadow under everything that hangs from the notch. It lifts the black off whatever is behind it, so the
/// island reads as an object floating over the page, not a hole cut in it. Two layers: a tight contact shadow for the
/// edge, and a wide, low one for depth. While Zen listens, a soft glow in Zen's own colours (sky, lilac, blush: the
/// waveform's) breathes out from under it, so you can tell from the corner of your eye that the mic is open.
///
/// Apply after any mask or reveal, so the shadow follows the shape that's actually drawn.
struct NotchShadow: ViewModifier {
	var isShown = true
	/// 1 for the island and the voice bar; smaller for the bubble beside Zen.
	var depth: CGFloat = 1
	var isGlowing = false
	/// Relative glow strength (0…1): 1 while listening, lower (~0.35–0.45) while looking or acting on screen (N2).
	var glowIntensity: Double = 1
	/// Optional live mic level (0…1) to make the listening halo softly pulse with your voice.
	var level: (() -> Float)? = nil
	/// An enclosing animation can supply its own time instead of starting a second timeline.
	var time: Double? = nil
	@State private var isOnScreen = true

	func body(content: Content) -> some View {
		let clampedIntensity = max(0, min(1, glowIntensity))
		let isLit = isShown && isGlowing && clampedIntensity > 0
		let shadowOpacity = isLit ? (0.5 - 0.3 * clampedIntensity) : 0.5
		content
			.compositingGroup()
			.shadow(color: .black.opacity(isShown ? 0.32 : 0), radius: 2 * depth, x: 0, y: 1 * depth)
			// The depth shadow steps back while the glow is up, or the two mix into a muddy grey.
			.shadow(
				color: .black.opacity(isShown ? shadowOpacity : 0), radius: 22 * depth, x: 0, y: 10 * depth
			)
			.background { glowBackdrop(isLit: isLit, intensity: clampedIntensity) }
			.animation(.easeOut(duration: 0.35), value: isLit)
			.animation(.easeOut(duration: 0.35), value: clampedIntensity)
	}

	@ViewBuilder private func glowBackdrop(isLit: Bool, intensity: Double) -> some View {
		if isLit, !NotchMotion.isReduced, let time {
			glow(at: time, intensity: intensity)
		} else if isLit, !NotchMotion.isReduced {
			TimelineView(.animation(minimumInterval: 1.0 / 24, paused: !isOnScreen)) { ctx in
				glow(at: ctx.date.timeIntervalSinceReferenceDate, intensity: intensity)
			}
			.readsOnScreen($isOnScreen)
		} else if isLit {
			glow(at: 0, intensity: intensity)
		}
	}

	private func glow(at time: Double, intensity: Double) -> some View {
		let breath = 0.5 + 0.5 * sin(time * 2.1)
		let voice = Double(max(0, min(1, (level?() ?? 0) * 1.8)))
		let opacity = min(0.98, (0.58 + 0.22 * breath + 0.28 * voice) * intensity)
		return RoundedRectangle(cornerRadius: 30, style: .continuous)
			.fill(ZenColor.liveGradient)
			.padding(.horizontal, 18)
			.offset(y: 10)
			.blur(radius: 24 + CGFloat(voice) * 8)
			.opacity(opacity)
			.allowsHitTesting(false)
	}
}
