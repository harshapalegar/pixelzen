import Foundation
import Testing

@testable import PixelZen

@Suite struct MenuRestTests {
	private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

	@Test func saysNothingWhileZenAnswers() {
		#expect(MenuRest.line(isLicenseLocked: false, pausedUntil: nil, now: now) == nil)
	}

	/// It said "in an hour" until the hour was over.
	@Test(arguments: [(3600.0, "60 minutes"), (3599, "60 minutes"), (600, "10 minutes"), (61, "2 minutes")])
	func saysHowMuchLonger(seconds: Double, left: String) {
		let line = MenuRest.line(isLicenseLocked: false, pausedUntil: now.addingTimeInterval(seconds), now: now)
		#expect(line?.title == "Zen is paused")
		#expect(line?.detail == "Resume below, or it wakes in \(left)")
	}

	@Test func neverSaysNoTimeIsLeft() {
		#expect(MenuRest.minutesLeft(until: now.addingTimeInterval(20), now: now) == 1)
		#expect(MenuRest.minutesLeft(until: now.addingTimeInterval(-5), now: now) == 1)
		let line = MenuRest.line(isLicenseLocked: false, pausedUntil: now.addingTimeInterval(20), now: now)
		#expect(line?.detail.hasSuffix("in 1 minute") == true)
	}

	/// Without a license it said Zen was paused and would wake in an hour.
	@Test func asksForALicense() {
		for until in [nil, now.addingTimeInterval(600)] {
			let line = MenuRest.line(isLicenseLocked: true, pausedUntil: until, now: now)
			#expect(line?.title == "PixelZen needs a license")
		}
	}
}
