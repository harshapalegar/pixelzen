import AppKit
import CoreGraphics
import Foundation
import Testing

@testable import PixelZen

/// Zen's pointer (docs/zen/LIVE-SCREEN-PLAN.md P0): pace timing, where it reaches, where the mini Zen sits, the
/// sprite, and the overlay's on/off life with the system pointer swapped for a fake.
@Suite struct ZenPointerTests {
	@Test func paceTimesAreClampedAndInstantIsZero() {
		#expect(PointerPace.instant.travelTime(distance: 2000) == 0)
		#expect(PointerPace.normal.travelTime(distance: 2) == 0)  // too short to see
		#expect(PointerPace.normal.travelTime(distance: 10) == 0.12)  // never quicker than the floor
		#expect(PointerPace.normal.travelTime(distance: 5000) == 0.45)  // never slower than the cap
		#expect(PointerPace.slow.travelTime(distance: 5000) == 0.9)
		#expect(PointerPace.slow.travelTime(distance: 450) == 0.5)
		#expect(PointerPace.slow.travelTime(distance: 450) > PointerPace.normal.travelTime(distance: 450))
	}

	@Test func paceDecodesUnknownAsNormal() throws {
		let decoded = try JSONDecoder().decode([PointerPace].self, from: Data(#"["slow","warp","instant"]"#.utf8))
		#expect(decoded == [.slow, .normal, .instant])
	}

	@Test func configKeepsPaceAndHapticsDefaults() throws {
		let config = try Config.read(data: Data("{}".utf8)).config
		#expect(config.pointerPace == .normal)
		#expect(config.isHapticsEnabled)
		let slow = try Config.read(data: Data(#"{"pointerPace":"slow","isHapticsEnabled":false}"#.utf8)).config
		#expect(slow.pointerPace == .slow)
		#expect(!slow.isHapticsEnabled)
	}

	@Test func reachGoesToAButtonsMiddleAndJustInsideAField() {
		let frame = CGRect(x: 100, y: 200, width: 200, height: 30)
		#expect(ZenPointerOverlay.reachPoint(frame: frame, kind: .press) == CGPoint(x: 200, y: 215))
		#expect(ZenPointerOverlay.reachPoint(frame: frame, kind: .type) == CGPoint(x: 124, y: 215))
		let narrow = CGRect(x: 10, y: 10, width: 40, height: 20)
		#expect(ZenPointerOverlay.reachPoint(frame: narrow, kind: .type).x == 20)
	}

	@Test func miniZenSitsBelowRightAndTurnsInAtTheEdges() {
		let display = CGSize(width: 1512, height: 982)
		let middle = ZenPointerOverlay.miniPoint(tip: CGPoint(x: 700, y: 500), displaySize: display)
		#expect(middle.x > 700 && middle.y < 500)
		let right = ZenPointerOverlay.miniPoint(tip: CGPoint(x: 1505, y: 500), displaySize: display)
		#expect(right.x < 1505)
		#expect(right.x + ZenPointerView.miniSize / 2 <= display.width)
		let bottom = ZenPointerOverlay.miniPoint(tip: CGPoint(x: 700, y: 5), displaySize: display)
		#expect(bottom.y > 5)
		#expect(bottom.y - ZenPointerView.miniSize / 2 >= 0)
	}

	@Test func spriteIsARectangleWithItsTipTopLeft() throws {
		let width = ZenPointerSprite.grid[0].count
		#expect(ZenPointerSprite.grid.allSatisfy { $0.count == width })
		#expect(ZenPointerSprite.grid[0].first == "O")
		#expect(ZenPointerSprite.anchor.x < 0.1 && ZenPointerSprite.anchor.y > 0.9)
		let image = try #require(ZenPointerSprite.image(scale: 2))
		#expect(image.width == Int(ZenPointerSprite.size.width * 2))
	}

	@MainActor @Test func overlayHidesTheSystemPointerOnlyWhileUp() async throws {
		let overlay = ZenPointerOverlay()
		var hidden = 0
		var shown = 0
		var changes: [Bool] = []
		overlay.hideSystemCursor = {
			hidden += 1
			return true
		}
		overlay.showSystemCursor = { shown += 1 }
		overlay.reassertSystemCursor = {}
		overlay.onActiveChange = { changes.append($0) }

		overlay.begin(owner: "")
		#expect(overlay.isActive)
		overlay.begin(owner: "")  // again while up: nothing new
		overlay.moved(to: CGPoint(x: 300, y: 300))
		overlay.reach(frame: CGRect(x: 100, y: 100, width: 80, height: 24), kind: .press)
		overlay.reach(frame: .zero, kind: .press)  // nothing to reach: ignored
		overlay.typing()
		#expect(hidden == 1)
		#expect(changes == [true])

		overlay.hideNow(reason: "test")
		#expect(!overlay.isActive)
		#expect(shown >= 1)
		#expect(changes == [true, false])
		overlay.hideNow(reason: "again")  // already down: no second change
		#expect(changes == [true, false])
	}

	@MainActor @Test func aNewStepCallsOffTheReturnAndFade() async throws {
		let overlay = ZenPointerOverlay()
		overlay.hideSystemCursor = { true }
		overlay.showSystemCursor = {}
		overlay.reassertSystemCursor = {}
		var changes: [Bool] = []
		overlay.onActiveChange = { changes.append($0) }
		overlay.pace = { .instant }
		overlay.begin(owner: "")
		overlay.rest()
		overlay.begin(owner: "")  // the next step came in time
		try await Task.sleep(for: .seconds(ZenPointer.lingerSeconds + 0.6))
		#expect(overlay.isActive)
		#expect(changes == [true])
		overlay.hideNow(reason: "test")
	}
}
