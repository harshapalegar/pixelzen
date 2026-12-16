import SwiftUI

/// Crisp vector brand marks (official Claude starburst, official OpenAI hexagonal blossom, Google Chrome wheel)
/// rendered natively in SwiftUI so they stay razor-sharp at any DPI, in monochrome or subtle brand tint.
enum BrandLogo {
	/// Authentic 12-ray Anthropic / Claude starburst mark (warm terracotta `#D97757` or monochrome).
	static let claudeBrandColor = Color(hex: 0xD97757)

	struct Claude: View {
		var size: CGFloat = 18
		var color: Color = ZenColor.dial

		var body: some View {
			Canvas { gc, sz in
				let cx = sz.width / 2
				let cy = sz.height / 2
				let r = min(sz.width, sz.height) * 0.48
				// Official Claude spark silhouette: 12 organically varied tapered rays from a tight core.
				let rays: [(deg: Double, len: CGFloat, base: CGFloat, tip: CGFloat)] = [
					(-96, 1.00, 0.105, 0.042),
					(-64, 0.90, 0.095, 0.038),
					(-34, 0.98, 0.105, 0.042),
					(-4, 0.88, 0.095, 0.038),
					(26, 1.00, 0.105, 0.042),
					(56, 0.88, 0.095, 0.038),
					(86, 0.98, 0.105, 0.042),
					(116, 0.90, 0.095, 0.038),
					(146, 0.98, 0.105, 0.042),
					(176, 0.86, 0.095, 0.038),
					(206, 0.98, 0.105, 0.042),
					(236, 0.88, 0.095, 0.038),
				]
				var combined = Path()
				let hubR = r * 0.25
				combined.addEllipse(in: CGRect(x: cx - hubR, y: cy - hubR, width: hubR * 2, height: hubR * 2))
				for ray in rays {
					let rad = ray.deg * .pi / 180
					let ux = CGFloat(cos(rad))
					let uy = CGFloat(sin(rad))
					let px = -uy
					let py = ux
					let tipX = cx + ux * r * ray.len
					let tipY = cy + uy * r * ray.len
					let bx = cx + ux * r * 0.12
					let by = cy + uy * r * 0.12
					let bw = r * ray.base
					let tw = r * ray.tip

					var p = Path()
					p.move(to: CGPoint(x: bx + px * bw, y: by + py * bw))
					p.addLine(to: CGPoint(x: tipX + px * tw, y: tipY + py * tw))
					p.addQuadCurve(
						to: CGPoint(x: tipX - px * tw, y: tipY - py * tw),
						control: CGPoint(x: tipX + ux * tw * 1.15, y: tipY + uy * tw * 1.15))
					p.addLine(to: CGPoint(x: bx - px * bw, y: by - py * bw))
					p.closeSubpath()
					combined.addPath(p)
				}
				gc.fill(combined, with: .color(color))
			}
			.frame(width: size, height: size)
			.accessibilityHidden(true)
		}
	}

	/// Official OpenAI / ChatGPT hexagonal blossom mark (exact 24×24 brand geometry, filled even-odd).
	struct OpenAI: View {
		var size: CGFloat = 18
		var color: Color = ZenColor.dial

		var body: some View {
			Canvas { gc, sz in
				let u = min(sz.width, sz.height)
				let s = u / 24.0
				let ox = (sz.width - u) / 2
				let oy = (sz.height - u) / 2
				func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }

				var p = Path()
				// Outer blossom contour
				p.move(to: pt(22.282, 9.821))
				p.addArc(
					center: pt(16.602, 7.935), radius: 5.985 * s, startAngle: .degrees(18.37),
					endAngle: .degrees(-30.36), clockwise: true)
				p.addArc(
					center: pt(16.524, 7.922), radius: 6.046 * s, startAngle: .degrees(-29.88),
					endAngle: .degrees(-102.10), clockwise: true)
				p.addArc(
					center: pt(10.746, 6.065), radius: 6.065 * s, startAngle: .degrees(-41.96),
					endAngle: .degrees(-161.91), clockwise: true)
				p.addArc(
					center: pt(6.183, 10.045), radius: 5.985 * s, startAngle: .degrees(-101.59),
					endAngle: .degrees(-150.33), clockwise: true)
				p.addArc(
					center: pt(6.209, 10.122), radius: 6.046 * s, startAngle: .degrees(-149.81),
					endAngle: .degrees(137.86), clockwise: true)
				p.addArc(
					center: pt(7.399, 16.070), radius: 5.980 * s, startAngle: .degrees(-161.56),
					endAngle: .degrees(149.68), clockwise: true)
				p.addArc(
					center: pt(7.482, 16.073), radius: 6.051 * s, startAngle: .degrees(150.10),
					endAngle: .degrees(77.89), clockwise: true)
				p.addArc(
					center: pt(13.226, 18.015), radius: 5.985 * s, startAngle: .degrees(138.39),
					endAngle: .degrees(89.68), clockwise: true)
				p.addArc(
					center: pt(13.265, 17.944), radius: 6.056 * s, startAngle: .degrees(90.05),
					endAngle: .degrees(17.79), clockwise: true)
				p.addArc(
					center: pt(17.826, 13.927), radius: 5.989 * s, startAngle: .degrees(78.39),
					endAngle: .degrees(29.69), clockwise: true)
				p.addArc(
					center: pt(17.781, 13.873), radius: 6.056 * s, startAngle: .degrees(29.93),
					endAngle: .degrees(-41.99), clockwise: true)
				p.closeSubpath()

				// 6 inner petal cutouts
				p.move(to: pt(13.260, 22.429))
				p.addArc(
					center: pt(13.253, 17.954), radius: 4.476 * s, startAngle: .degrees(89.91),
					endAngle: .degrees(129.88), clockwise: false)
				p.addLine(to: pt(10.525, 21.308))
				p.addLine(to: pt(15.304, 18.550))
				p.addArc(
					center: pt(14.902, 17.864), radius: 0.795 * s, startAngle: .degrees(59.61),
					endAngle: .degrees(0.31), clockwise: true)
				p.addLine(to: pt(15.696, 11.132))
				p.addLine(to: pt(17.716, 12.300))
				p.addArc(
					center: pt(17.684, 12.364), radius: 0.071 * s, startAngle: .degrees(-63.13),
					endAngle: .degrees(-9.19), clockwise: false)
				p.addLine(to: pt(17.754, 17.935))
				p.addArc(
					center: pt(13.250, 17.925), radius: 4.504 * s, startAngle: .degrees(0.12),
					endAngle: .degrees(89.88), clockwise: false)
				p.closeSubpath()

				p.move(to: pt(3.599, 18.304))
				p.addArc(
					center: pt(7.468, 16.063), radius: 4.471 * s, startAngle: .degrees(149.92),
					endAngle: .degrees(-170.04), clockwise: false)
				p.addLine(to: pt(3.207, 15.375))
				p.addLine(to: pt(7.990, 18.134))
				p.addArc(
					center: pt(8.380, 17.468), radius: 0.771 * s, startAngle: .degrees(120.40),
					endAngle: .degrees(59.60), clockwise: true)
				p.addLine(to: pt(14.613, 14.765))
				p.addLine(to: pt(14.613, 17.097))
				p.addArc(
					center: pt(14.533, 17.094), radius: 0.080 * s, startAngle: .degrees(2.60),
					endAngle: .degrees(54.12), clockwise: false)
				p.addLine(to: pt(9.740, 19.950))
				p.addArc(
					center: pt(7.494, 16.052), radius: 4.499 * s, startAngle: .degrees(60.05),
					endAngle: .degrees(149.96), clockwise: false)
				p.closeSubpath()

				p.move(to: pt(2.341, 7.896))
				p.addArc(
					center: pt(6.221, 10.144), radius: 4.485 * s, startAngle: .degrees(-149.91),
					endAngle: .degrees(-109.74), clockwise: false)
				p.addLine(to: pt(4.706, 11.600))
				p.addArc(
					center: pt(5.473, 11.610), radius: 0.766 * s, startAngle: .degrees(-179.25),
					endAngle: .degrees(119.59), clockwise: true)
				p.addLine(to: pt(10.909, 15.631))
				p.addLine(to: pt(8.889, 16.799))
				p.addArc(
					center: pt(8.853, 16.732), radius: 0.076 * s, startAngle: .degrees(62.03),
					endAngle: .degrees(117.97), clockwise: false)
				p.addLine(to: pt(3.987, 14.013))
				p.addArc(
					center: pt(6.246, 10.116), radius: 4.504 * s, startAngle: .degrees(120.10),
					endAngle: .degrees(-150.12), clockwise: false)
				p.closeSubpath()

				p.move(to: pt(18.937, 11.751))
				p.addLine(to: pt(13.104, 8.364))
				p.addLine(to: pt(15.119, 7.200))
				p.addArc(
					center: pt(15.155, 7.267), radius: 0.076 * s, startAngle: .degrees(-117.97),
					endAngle: .degrees(-62.03), clockwise: false)
				p.addLine(to: pt(20.020, 9.991))
				p.addArc(
					center: pt(17.774, 13.884), radius: 4.494 * s, startAngle: .degrees(-60.01),
					endAngle: .degrees(69.56), clockwise: false)
				p.addLine(to: pt(19.344, 12.418))
				p.addArc(
					center: pt(18.554, 12.442), radius: 0.790 * s, startAngle: .degrees(-1.75),
					endAngle: .degrees(-61.03), clockwise: true)
				p.closeSubpath()

				p.move(to: pt(20.948, 8.728))
				p.addLine(to: pt(20.806, 8.643))
				p.addLine(to: pt(16.032, 5.861))
				p.addArc(
					center: pt(15.640, 6.530), radius: 0.776 * s, startAngle: .degrees(-59.59),
					endAngle: .degrees(-120.41), clockwise: true)
				p.addLine(to: pt(9.409, 9.230))
				p.addLine(to: pt(9.409, 6.897))
				p.addArc(
					center: pt(9.475, 6.890), radius: 0.066 * s, startAngle: .degrees(174.01),
					endAngle: .degrees(-124.44), clockwise: false)
				p.addLine(to: pt(14.268, 4.049))
				p.addArc(
					center: pt(16.514, 7.948), radius: 4.499 * s, startAngle: .degrees(-119.95),
					endAngle: .degrees(9.74), clockwise: false)
				p.closeSubpath()

				p.move(to: pt(8.306, 12.863))
				p.addLine(to: pt(6.287, 11.699))
				p.addArc(
					center: pt(6.328, 11.630), radius: 0.080 * s, startAngle: .degrees(121.05),
					endAngle: .degrees(171.29), clockwise: false)
				p.addLine(to: pt(6.248, 6.074))
				p.addArc(
					center: pt(10.748, 6.080), radius: 4.499 * s, startAngle: .degrees(-179.93),
					endAngle: .degrees(-50.26), clockwise: false)
				p.addLine(to: pt(13.482, 2.701))
				p.addLine(to: pt(8.704, 5.459))
				p.addArc(
					center: pt(9.106, 6.145), radius: 0.795 * s, startAngle: .degrees(-120.39),
					endAngle: .degrees(-179.69), clockwise: true)
				p.closeSubpath()

				// Central hexagon cutout
				p.move(to: pt(9.404, 10.498))
				p.addLine(to: pt(12.006, 8.998))
				p.addLine(to: pt(14.613, 10.498))
				p.addLine(to: pt(14.613, 13.497))
				p.addLine(to: pt(12.016, 14.997))
				p.addLine(to: pt(9.409, 13.497))
				p.closeSubpath()

				gc.fill(p, with: .color(color), style: FillStyle(eoFill: true))
			}
			.frame(width: size, height: size)
			.accessibilityHidden(true)
		}
	}

	/// Crisp monochrome Google Chrome wheel mark (outer circle, center core, 3 tangent dividers).
	struct Chrome: View {
		var size: CGFloat = 16
		var color: Color = ZenColor.dial

		var body: some View {
			Canvas { gc, sz in
				let cx = sz.width / 2
				let cy = sz.height / 2
				let outerR = min(sz.width, sz.height) * 0.44
				let innerR = outerR * 0.44
				let coreR = outerR * 0.25
				let stroke = max(1.15, min(sz.width, sz.height) * 0.088)

				var ring = Path()
				ring.addEllipse(in: CGRect(x: cx - outerR, y: cy - outerR, width: outerR * 2, height: outerR * 2))
				ring.addEllipse(in: CGRect(x: cx - innerR, y: cy - innerR, width: innerR * 2, height: innerR * 2))

				let dist = sqrt(outerR * outerR - innerR * innerR)
				for deg in [-90.0, 30.0, 150.0] {
					let rad = deg * .pi / 180
					let sx = cx + CGFloat(cos(rad)) * innerR
					let sy = cy + CGFloat(sin(rad)) * innerR
					let tx = CGFloat(-sin(rad))
					let ty = CGFloat(cos(rad))
					ring.move(to: CGPoint(x: sx, y: sy))
					ring.addLine(to: CGPoint(x: sx + tx * dist, y: sy + ty * dist))
				}

				gc.stroke(ring, with: .color(color), style: StrokeStyle(lineWidth: stroke, lineCap: .round))
				let core = Path(ellipseIn: CGRect(x: cx - coreR, y: cy - coreR, width: coreR * 2, height: coreR * 2))
				gc.fill(core, with: .color(color))
			}
			.frame(width: size, height: size)
			.accessibilityHidden(true)
		}
	}

	/// Returns the official vector mark for an AI engine (`Claude` starburst or `OpenAI` blossom).
	@ViewBuilder static func engine(_ id: EngineID, size: CGFloat = 18, color: Color = ZenColor.dial) -> some View {
		switch id {
		case .claude: Claude(size: size, color: color)
		case .chatgpt: OpenAI(size: size, color: color)
		}
	}
}
