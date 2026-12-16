import AppKit
import SwiftUI

/// Dev aid: `PixelZen --render-mascot <dir>` renders contact sheets of all Zen moods, lip-sync frames,
/// eye gaze matrix, and detail tiers to PNGs for visual inspection.
enum MascotPreview {
	@MainActor static func render(to directory: String) throws {
		try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
		try write(moodGrid(size: 96), name: "moods-96", to: directory)
		try write(moodGrid(size: 48), name: "moods-48", to: directory)
		try write(moodGrid(size: 24), name: "moods-24", to: directory)
		try write(lipSyncStrip(), name: "lip-sync", to: directory)
		try write(gazeGrid(), name: "gaze-matrix", to: directory)
		try write(propsStrip(), name: "props-and-extras", to: directory)
		print("rendered mascot sheets to \(directory)")
	}

	private static func moodGrid(size: CGFloat) -> some View {
		let cols = Array(repeating: GridItem(.fixed(max(size + 28, 96)), spacing: 12), count: 5)
		return LazyVGrid(columns: cols, spacing: 16) {
			ForEach(ZenMood.allCases, id: \.self) { mood in
				VStack(spacing: 6) {
					ZenMascotView(
						mood: mood,
						level: { mood == .speak ? 0.55 : (mood == .listen ? 0.65 : 0) },
						seed: 42,
						frozenAt: 1.35,
						frozenMoodElapsed: mood == .sleep ? 2.5 : 1.0
					)
					.frame(width: size, height: size)
					.background(Color.white.opacity(0.04))
					.clipShape(RoundedRectangle(cornerRadius: 8))
					PixelText(mood.rawValue, size: 15, color: ZenColor.dialDim)
				}
			}
		}
		.padding(20)
		.background(ZenColor.window)
		.environment(\.colorScheme, .dark)
	}

	private static func lipSyncStrip() -> some View {
		let levels: [(String, Float)] = [
			("silent 0.0", 0.0), ("small 0.1", 0.1), ("mid 0.3", 0.3), ("wide 0.7", 0.7),
		]
		return HStack(spacing: 16) {
			ForEach(levels, id: \.0) { label, lvl in
				VStack(spacing: 6) {
					ZenMascotView(mood: .speak, level: { lvl }, seed: 7, frozenAt: 0.5)
						.frame(width: 92, height: 92)
					PixelText(label, size: 15, color: ZenColor.dialDim)
				}
			}
			VStack(spacing: 6) {
				ZenMascotView(mood: .sleep, seed: 7, frozenAt: 0.45, frozenMoodElapsed: 0.45)
					.frame(width: 92, height: 92)
				PixelText("yawn", size: 15, color: ZenColor.dialDim)
			}
		}
		.padding(20)
		.background(ZenColor.window)
		.environment(\.colorScheme, .dark)
	}

	private static func gazeGrid() -> some View {
		let coords: [CGFloat] = [-2.0, 0, 2.0]
		return VStack(spacing: 12) {
			ForEach(coords, id: \.self) { gy in
				HStack(spacing: 12) {
					ForEach(coords, id: \.self) { gx in
						ZenMascotView(mood: .awake, gaze: CGPoint(x: gx, y: gy), seed: 10, frozenAt: 0.2)
							.frame(width: 76, height: 76)
							.background(Color.white.opacity(0.04))
							.clipShape(RoundedRectangle(cornerRadius: 8))
					}
				}
			}
		}
		.padding(20)
		.background(ZenColor.window)
		.environment(\.colorScheme, .dark)
	}

	private static func propsStrip() -> some View {
		HStack(spacing: 16) {
			propTile("dizzy stars", mood: .confused, extra: .dizzyStars, t: 0.8)
			propTile("confetti", mood: .happy, extra: .confetti, t: 0.6)
			propTile("petted hearts", mood: .blush, extra: .hearts, t: 0.7)
			propTile("hop shadow", mood: .happy, extra: .none, t: 0.5, elevation: 18)
		}
		.padding(20)
		.background(ZenColor.window)
		.environment(\.colorScheme, .dark)
	}

	private static func propTile(
		_ label: String, mood: ZenMood, extra: ZenPropExtra, t: Double, elevation: CGFloat = 0
	) -> some View {
		VStack(spacing: 6) {
			ZenMascotView(
				mood: mood, elevation: elevation, extra: extra, seed: 9, frozenAt: t,
				stageScale: elevation > 0 ? PetStage.paddingRatio : 1,
				stageBottomInset: elevation > 0 ? 8 : 0
			)
			.frame(width: 112, height: 112)
			.background(Color.white.opacity(0.04))
			.clipShape(RoundedRectangle(cornerRadius: 8))
			PixelText(label, size: 15, color: ZenColor.dialDim)
		}
	}

	@MainActor private static func write<V: View>(_ view: V, name: String, to directory: String) throws {
		let renderer = ImageRenderer(content: view)
		renderer.scale = 2
		let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
		guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
			let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
		else { throw CocoaError(.fileWriteUnknown, userInfo: [NSURLErrorKey: url]) }
		try png.write(to: url)
	}
}
