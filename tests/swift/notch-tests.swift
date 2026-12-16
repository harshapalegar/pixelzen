import Foundation
import SwiftUI
import Testing

@testable import PixelZen

struct NotchGeometryTests {
	@Test func findsTheHardwareNotchBetweenTheAuxiliaryAreas() {
		// 14" MacBook Pro: 1512 × 982 points, camera housing ≈ 185 pt wide, 32 pt tall.
		let frame = CGRect(x: 0, y: 0, width: 1512, height: 982)
		let g = NotchGeometry.compute(
			frame: frame, visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 950), safeTop: 32,
			leftAuxWidth: 663.5, rightAuxWidth: 663.5)
		#expect(g.isHardware)
		#expect(g.rect == CGRect(x: 663.5, y: 950, width: 185, height: 32))
	}

	@Test func usesAVirtualNotchOnScreensWithoutOne() {
		// An external display to the right of the laptop, with a 25 pt menu bar.
		let frame = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
		let g = NotchGeometry.compute(
			frame: frame, visibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415), safeTop: 0,
			leftAuxWidth: nil, rightAuxWidth: nil)
		#expect(!g.isHardware)
		#expect(g.rect.midX == frame.midX)
		#expect(g.rect.maxY == frame.maxY)
		#expect(g.rect.height == 25)
		#expect(g.rect.width == NotchGeometry.virtualWidth)
	}

	@Test func keepsAMinimumHeightWhenTheMenuBarAutoHides() {
		let frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
		let g = NotchGeometry.compute(
			frame: frame, visibleFrame: frame, safeTop: 0, leftAuxWidth: nil, rightAuxWidth: nil)
		#expect(g.rect.height == 24)
	}
}

struct ZenMoodTests {
	@Test func everyMoodHasAFace() {
		for mood in ZenMood.allCases where mood != .confused && mood != .speak {
			#expect(ZenArt.eyes[mood.rawValue] != nil, "no sprite for \(mood)")
		}
	}

	@Test func spritesAreRectangular() {
		for (name, rows) in ZenArt.eyes {
			#expect(Set(rows.map(\.count)).count == 1, "ragged sprite \(name)")
		}
	}
}

/// The notch panels never activate Zen, so every click on them is a "first click": their content has to accept it,
/// or buttons and scroll bars in the island do nothing.
@Suite @MainActor struct IslandClickTests {
	@Test func islandContentActsOnTheFirstClick() {
		let host = FirstClickHostingView(rootView: Text("Allow"))
		#expect(host.acceptsFirstMouse(for: nil))
	}

	@Test func notchPanelsTakeTheKeyboardOnlyWhenAllowed() {
		let panel = NotchPanel(
			contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: [.nonactivatingPanel, .borderless],
			backing: .buffered, defer: true)
		#expect(!panel.canBecomeKey)
		panel.allowsKey = true
		#expect(panel.canBecomeKey)
		#expect(!panel.canBecomeMain)
	}
}

/// Nothing the island draws may sit behind the camera housing, on any notched Mac at any scaling.
@Suite struct NotchKeepOutTests {
	/// (name, screen points, menu bar = housing height, housing width) as macOS reports them.
	static let macs: [(String, CGSize, CGFloat, CGFloat)] = [
		("MacBook Air 13.6\" default", CGSize(width: 1470, height: 956), 32, 184),
		("MacBook Air 15\" default", CGSize(width: 1710, height: 1112), 32, 184),
		("MacBook Pro 14\" default", CGSize(width: 1512, height: 982), 32, 185),
		("MacBook Pro 16\" default", CGSize(width: 1728, height: 1117), 32, 185),
		("MacBook Pro 14\" larger text", CGSize(width: 1352, height: 878), 38, 206),
		("MacBook Pro 16\" more space", CGSize(width: 2056, height: 1329), 32, 155),
	]

	@Test func contentStartsBelowTheHousingOnEveryNotchedMac() {
		for (name, size, top, width) in Self.macs {
			let aux = (size.width - width) / 2
			let g = NotchGeometry.compute(
				frame: CGRect(origin: .zero, size: size),
				visibleFrame: CGRect(x: 0, y: 0, width: size.width, height: size.height - top), safeTop: top,
				leftAuxWidth: aux, rightAuxWidth: aux)
			#expect(g.isHardware, "\(name)")
			#expect(g.contentInset == top, "\(name): content must start \(top) pt down")
			#expect(g.keepOutWidth >= width, "\(name)")
			#expect(abs(g.rect.midX - size.width / 2) < 0.5, "\(name): housing is centred")
		}
	}

	@Test func screensWithoutANotchNeedNoBand() {
		let g = NotchGeometry.compute(
			frame: CGRect(x: 0, y: 0, width: 2560, height: 1080),
			visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1055), safeTop: 0, leftAuxWidth: nil,
			rightAuxWidth: nil)
		#expect(g.contentInset == 0)
		#expect(g.keepOutWidth == 0)
	}

	@Test func theRestingPillKeepsItsGapCentredWhateverTheLabels() {
		// A short left wing (Zen) and a long right one (a task's name): the gap is still dead centre.
		let gap: CGFloat = 201
		let width = 2 * 230 + gap
		let range = NotchWings.gapRange(width: width, gap: gap)
		#expect(abs((range.lowerBound + range.upperBound) / 2 - width / 2) < 0.01)
		#expect(range.upperBound - range.lowerBound == gap)
	}
}

@Suite struct MicrophoneNameTests {
	@Test func readableNamesPassThroughAndTheInternalAggregateDoesnt() {
		#expect(AudioCapture.displayName("AirPods Pro") == "AirPods Pro")
		#expect(AudioCapture.displayName(nil) == nil)
		let aggregate = AudioCapture.displayName("CADefaultDeviceAggregate-24562-0")
		#expect(aggregate != nil && !(aggregate ?? "").hasPrefix("CADefaultDeviceAggregate"))
	}
}

/// The working pill scales with the band it lives in, on every Mac.
@Suite struct PillMetricsTests {
	@Test func everythingFitsInsideTheBand() {
		for (height, isHardware, notch) in [
			(CGFloat(32), true, CGFloat(185)), (38, true, 206), (32, true, 155), (24, false, 200), (25, false, 200),
			(37, false, 200),
		] {
			let m = PillMetrics(height: height, isHardware: isHardware, notchWidth: notch)
			#expect(m.mascot <= height - 4, "Zen fits a \(height) pt band")
			#expect(m.text <= height - 8, "text fits a \(height) pt band")
			#expect(m.corner <= height / 2)
			#expect(isHardware ? m.gap >= notch : m.gap > 0, "the housing stays clear")
		}
	}

	@Test func theWidestPillStaysOnScreen() {
		// The narrowest notched screen at its tallest housing, with the longest label.
		let m = PillMetrics(height: 38, isHardware: true, notchWidth: 206)
		#expect(m.width(label: 1000) < 1352 * 0.6)
		let plain = PillMetrics(height: 24, isHardware: false, notchWidth: 200)
		#expect(plain.width(label: 1000) < 760)
	}

	@Test func atRestNothingShowsBesideTheNotch() {
		// This MacBook Air's notch (179 of 1,470 points) and the others measured: at rest the black is the housing
		// itself, shoulders included, and open it's wider than the housing with Zen either side.
		for (height, notch) in [(CGFloat(32), CGFloat(179)), (32, 185), (38, 206), (32, 155), (32, 220)] {
			let m = PillMetrics(height: height, isHardware: true, notchWidth: notch)
			#expect(m.restInnerWidth + 2 * m.shoulder == notch, "\(notch) pt notch")
			#expect(m.openMinWidth > notch + 2 * m.mascot, "\(notch) pt notch: Zen shows either side when open")
		}
		#expect(PillMetrics(height: 25, isHardware: false, notchWidth: 200).restInnerWidth == 0)
	}

	@Test func aDisplayWithoutANotchUsesItsMenuBar() {
		let g = NotchGeometry.compute(
			frame: CGRect(x: 0, y: 0, width: 2560, height: 1080),
			visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1055), safeTop: 0, leftAuxWidth: nil,
			rightAuxWidth: nil)
		let m = PillMetrics.of(geometry: g)
		#expect(m.height == 25)
		#expect(!m.isHardware)
	}
}

/// The island's measured frame decides where it takes clicks. A sibling that doesn't report a frame (the Spacer
/// under the bar) must not wipe it out: that let every click on the island through to the app below.
@Suite struct BarFrameTests {
	@Test func unsetSiblingKeepsTheFrame() {
		var value = CGRect(x: 110, y: 0, width: 460, height: 115)
		BarFrameKey.reduce(value: &value) { .zero }
		#expect(value == CGRect(x: 110, y: 0, width: 460, height: 115))
	}

	@Test func firstFrameIsTakenFromAnUnsetStart() {
		var value = BarFrameKey.defaultValue
		BarFrameKey.reduce(value: &value) { CGRect(x: 10, y: 0, width: 300, height: 44) }
		#expect(value == CGRect(x: 10, y: 0, width: 300, height: 44))
	}
}
