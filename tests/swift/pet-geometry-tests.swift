import CoreGraphics
import Testing

@testable import PixelZen

/// Where desktop Zen's options bar goes (right-click on Zen): above Zen, and always whole on the screen.
@Suite struct PetGeometryTests {
	/// A 1512 × 950 visible frame, like a 14" MacBook's below the menu bar.
	let screen = CGRect(x: 0, y: 0, width: 1512, height: 950)
	let bar = CGSize(width: 214, height: 40)

	@Test func centredAboveZen() {
		let pet = CGRect(x: 600, y: 300, width: 96, height: 96)
		#expect(PetGeometry.barOrigin(pet: pet, bar: bar, in: screen) == CGPoint(x: 541, y: 398))
	}

	/// The click test's case: Zen by the left edge put the bar at x = -61.5, and Talk off the screen.
	@Test func keptOnScreenByTheLeftEdge() {
		let pet = CGRect(x: 0, y: 300, width: 91, height: 91)
		let origin = PetGeometry.barOrigin(pet: pet, bar: bar, in: screen)
		#expect(origin == CGPoint(x: 0, y: 393))
	}

	@Test func keptOnScreenByTheRightEdge() {
		let pet = CGRect(x: 1430, y: 300, width: 82, height: 82)
		#expect(PetGeometry.barOrigin(pet: pet, bar: bar, in: screen).x == screen.maxX - bar.width)
	}

	@Test func belowZenWhenThereIsNoRoomAbove() {
		let pet = CGRect(x: 600, y: 860, width: 82, height: 82)
		#expect(PetGeometry.barOrigin(pet: pet, bar: bar, in: screen) == CGPoint(x: 534, y: 818))
	}

	/// A second display to the left has negative coordinates: the bar stays on that screen.
	@Test func onAScreenLeftOfTheMainOne() {
		let left = CGRect(x: -1920, y: 0, width: 1920, height: 1050)
		let pet = CGRect(x: -1920, y: 200, width: 82, height: 82)
		#expect(PetGeometry.barOrigin(pet: pet, bar: bar, in: left) == CGPoint(x: -1920, y: 284))
	}

	/// A screen narrower than the bar (it can't fit): it starts at the screen's left edge rather than off it.
	@Test func aScreenNarrowerThanTheBar() {
		let narrow = CGRect(x: 0, y: 0, width: 150, height: 600)
		let pet = CGRect(x: 40, y: 100, width: 82, height: 82)
		#expect(PetGeometry.barOrigin(pet: pet, bar: bar, in: narrow).x == 0)
	}
}
