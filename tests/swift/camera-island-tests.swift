import AppKit
import Foundation
import Testing

@testable import PixelZen

/// The MacBook Pro with the PROLED XDR display has a camera island instead of a notch (FOUNDATION-PLAN §12). Measured on
/// the 16-inch at its default 1,736-point width: a 59-point slot in the menu bar, a 58 by 31 point capsule whose top is
/// 8.5 points under the screen's edge. These check Zen tells it from a notch at every resolution setting, on both
/// sizes, and hangs from it the way Apple's island does.
@Suite struct CameraIslandTests {
	/// (name, screen points) for both camera-island Macs at their resolution settings. The panels are 3472 × 2266 and
	/// 3024 × 1986 pixels at the same density, so the camera is the same number of pixels on both: 116 by 62.
	static let islandMacs: [(String, CGSize)] = [
		("16-inch default", CGSize(width: 1736, height: 1133)),
		("16-inch more space", CGSize(width: 2064, height: 1347)),
		("16-inch larger text", CGSize(width: 1496, height: 976)),
		("14-inch default", CGSize(width: 1512, height: 993)),
		("14-inch more space", CGSize(width: 1800, height: 1182)),
		("14-inch larger text", CGSize(width: 1352, height: 888)),
	]

	/// What macOS would report for an island Mac in a mode `size` wide: a slot that's 118 panel pixels (59 points at the
	/// 16-inch's default 2 pixels a point), in that mode's points.
	static func geometry(_ size: CGSize, panelWidth: CGFloat, model: String? = nil, menuBar: CGFloat = 41)
		-> NotchGeometry
	{
		let slot = 118 * size.width / panelWidth
		let aux = (size.width - slot) / 2
		return NotchGeometry.compute(
			frame: CGRect(origin: .zero, size: size),
			visibleFrame: CGRect(x: 0, y: 0, width: size.width, height: size.height - menuBar), safeTop: menuBar,
			leftAuxWidth: aux, rightAuxWidth: aux, model: model)
	}

	static func panelWidth(_ name: String) -> CGFloat { name.hasPrefix("16") ? 3472 : 3024 }

	@Test func findsTheCameraIslandAtItsMeasuredSize() {
		let g = Self.geometry(CGSize(width: 1736, height: 1133), panelWidth: 3472)
		#expect(g.kind == .cameraIsland)
		#expect(g.isHardware)
		#expect(abs(g.rect.width - 58) < 0.01 && abs(g.rect.height - 31) < 0.01)
		#expect(abs((1133 - g.rect.maxY) - 8.5) < 0.01, "the capsule's top is 8.5 points under the screen's edge")
		#expect(abs(g.rect.midX - 868) < 0.01, "centred in the slot")
	}

	@Test func findsItOnBothSizesAtEveryResolution() {
		for (name, size) in Self.islandMacs {
			let g = Self.geometry(size, panelWidth: Self.panelWidth(name))
			#expect(g.kind == .cameraIsland, "\(name)")
			// The camera is the same 116 × 62 pixels everywhere: in points, it grows as the setting gives fewer.
			let pointsPerPixel = size.width / Self.panelWidth(name)
			#expect(abs(g.rect.width - 116 * pointsPerPixel) < 0.01, "\(name)")
			#expect(abs(g.rect.height - 62 * pointsPerPixel) < 0.01, "\(name)")
			#expect(abs(g.rect.midX - size.width / 2) < 0.01, "\(name): centred")
		}
	}

	@Test func notchedMacsStayNotched() {
		// The 16-inch's measured notch (220 of 2,056 points; about 185 of 1,728) and the narrowest share in the notch
		// tests (155 of 2,056).
		for (name, size, notch) in [
			("16-inch more space", CGSize(width: 2056, height: 1329), CGFloat(220)),
			("16-inch default", CGSize(width: 1728, height: 1117), 185),
			("14-inch default", CGSize(width: 1512, height: 982), 185),
			("MacBook Air 13.6-inch", CGSize(width: 1470, height: 956), 184),
			("narrowest share", CGSize(width: 2056, height: 1329), 155),
		] {
			let aux = (size.width - notch) / 2
			let g = NotchGeometry.compute(
				frame: CGRect(origin: .zero, size: size),
				visibleFrame: CGRect(x: 0, y: 0, width: size.width, height: size.height - 32), safeTop: 32,
				leftAuxWidth: aux, rightAuxWidth: aux, model: "Mac17,6")
			#expect(g.kind == .notch, "\(name)")
			#expect(g.island == nil, "\(name)")
			#expect(g.surfaceTop == 0, "\(name): flush with the top")
			#expect(g.rect.width == notch && g.rect.height == 32, "\(name)")
		}
	}

	@Test func aMacOnApplesListHasTheIslandWhateverTheSlot() {
		for model in ["Mac17,10", "Mac17,11", "Mac17,12", "Mac17,13"] {
			let aux = (1736 - 200) / 2.0
			let g = NotchGeometry.compute(
				frame: CGRect(x: 0, y: 0, width: 1736, height: 1133),
				visibleFrame: CGRect(x: 0, y: 0, width: 1736, height: 1092), safeTop: 41, leftAuxWidth: aux,
				rightAuxWidth: aux, model: model)
			#expect(g.kind == .cameraIsland, "\(model)")
		}
		// A newer island Mac, not on the list yet, is told by its slot.
		#expect(
			Self.geometry(CGSize(width: 1736, height: 1133), panelWidth: 3472, model: "Mac19,1").kind == .cameraIsland)
	}

	@Test func aScreenWithoutASlotHasNeither() {
		// An external display while the island Mac's lid is closed.
		let g = NotchGeometry.compute(
			frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
			visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415), safeTop: 0, leftAuxWidth: nil,
			rightAuxWidth: nil, model: "Mac17,10")
		#expect(g.kind == .virtual)
		#expect(g.island == nil)
	}

	@Test func hangsFromTheIslandAsApplesDoes() throws {
		let g = Self.geometry(CGSize(width: 1736, height: 1133), panelWidth: 3472)
		let island = try #require(g.island)
		#expect(island.surfaceTop == 6, "open, it starts 2.5 points above the capsule")
		#expect(island.pillTopInSurface == 2.5)
		#expect(island.contentInset == 39.5, "content starts 6 points under the camera's floor")
		#expect(island.compactTop == 6.5, "the pill grows 2 points upward from the capsule")
		#expect(island.compactHeight == 33)
		#expect(g.keepOutWidth == 74, "the camera's 58, and Apple's 8 points each side of it")
		#expect(g.surfaceTop == 6)
		#expect(g.contentInset == 39.5)
	}

	@Test func nothingSitsOnTheCameraAtAnyResolution() throws {
		for (name, size) in Self.islandMacs {
			let g = Self.geometry(size, panelWidth: Self.panelWidth(name))
			let island = try #require(g.island, "\(name)")
			let floor = island.pillTop + island.pill.height
			#expect(
				island.surfaceTop + island.contentInset >= floor + 6 - 0.001,
				"\(name): content under the camera's floor")
			#expect(island.surfaceTop <= island.pillTop, "\(name): the open surface covers the camera's top")
			#expect(
				abs(island.compactTop + island.compactHeight - floor) < 0.001,
				"\(name): the pill ends at the camera's floor")
			#expect(g.keepOutWidth >= g.rect.width + 16, "\(name)")
		}
	}

	@Test func theRestingPillFloatsAroundTheCamera() {
		let g = Self.geometry(CGSize(width: 1736, height: 1133), panelWidth: 3472)
		var m = PillMetrics.of(geometry: g)
		#expect(m.isCameraIsland)
		#expect(m.islandTop == 6.5)
		#expect(m.height == 33)
		#expect(m.shoulder == 0, "a capsule under the edge, no flare into it")
		#expect(m.gap == 74, "the camera's 58, and Apple's 8 points each side of it")
		#expect(m.mascot <= m.height - 4 && m.text <= m.height - 8, "Zen and its words fit the capsule")
		#expect(m.restInnerWidth == 58, "at rest, the camera alone")
		// While an app has the microphone open, Apple's capsule takes the camera's sides: the wings move out.
		m.appleWing = CameraIsland.appleWing
		#expect(m.gap == 58 + 16 + 2 * CameraIsland.appleWing)
		#expect(m.width(label: 1000) < 1736 * 0.6, "the widest pill stays well inside the screen")
	}

	@Test func theSlotShareTellsAnIslandFromANotch() {
		#expect(CameraIsland.isIsland(slotWidth: 59, screenWidth: 1736, model: nil))
		#expect(!CameraIsland.isIsland(slotWidth: 185, screenWidth: 1728, model: nil))
		#expect(!CameraIsland.isIsland(slotWidth: 0, screenWidth: 1728, model: "Mac17,10"), "no slot, no island")
		#expect(CameraIsland.isIsland(slotWidth: 185, screenWidth: 1728, model: "Mac17,12"))
	}

	@Test func readsThisMacsModel() throws {
		let model = try #require(CameraIsland.thisMac)
		#expect(model.hasPrefix("Mac"), "\(model)")
	}

	@Test @MainActor func noTouchBeforeMacOS27() throws {
		guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27, let screen = NSScreen.screens.first
		else { return }
		#expect(CameraIsland.touchCapabilities(of: screen) == nil)
	}
}
