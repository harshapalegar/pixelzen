import Testing

@testable import PixelZen

@Suite struct HotKeyPauseTests {
	@Test func comesBackAfterTheLastOneEnds() {
		var pause = HotKeyPause()
		// Zen types, a task types too; the first is done (they stay aside for the second), then the second.
		var changes: [Bool] = []
		var isOver: [Bool] = []
		for begins in [true, true, false, false] {
			changes.append(pause.changed(begins: begins))
			isOver.append(pause.isOver)
		}
		#expect(changes == [true, false, false, true])
		#expect(isOver == [false, false, false, true])
		// One end too many never takes the next pause's place.
		let extraEnd = pause.changed(begins: false)
		let next = pause.changed(begins: true)
		#expect(!extraEnd && next && !pause.isOver)
	}
}
