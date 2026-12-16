import Foundation
import Testing

@testable import PixelZen

@MainActor @Suite struct OnboardingFnKeyTests {
	private func model(_ usage: FnKeyUsage) -> OnboardingModel {
		var config = Config()
		config.dictation.key = .fn
		let model = OnboardingModel(settings: SettingsModel(config: config))
		model.findDictationApps = { [] }
		model.startVoiceModels = {}
		model.readFnUsage = { usage }
		return model
	}

	private func wait(seconds: Double, until isDone: () -> Bool) async {
		let end = Date().addingTimeInterval(seconds)
		while !isDone(), Date() < end { try? await Task.sleep(nanoseconds: 50_000_000) }
	}

	@Test func movesOnWhenFnIsFree() async {
		let model = model(.doNothing)
		model.step = .fnKey
		await wait(seconds: 6) { model.step == .voice }
		#expect(model.step == .voice)
		model.windowClosed()
	}

	/// It sent you forward again within two seconds: the steps before couldn't be reached.
	@Test func staysWhenYouComeBack() async {
		let model = model(.doNothing)
		model.step = .voice
		model.goBack()
		await wait(seconds: 3) { model.step != .fnKey }
		#expect(model.step == .fnKey)
		model.goForward()  // Continue is there to press
		#expect(model.step == .voice)
		model.windowClosed()
	}

	@Test func movesOnWhenItBecomesFreeAfterYouCameBack() async {
		let model = model(.doNothing)
		var usage = FnKeyUsage.showEmoji
		model.readFnUsage = { usage }
		model.step = .voice
		model.goBack()
		await wait(seconds: 1.5) { model.step != .fnKey }
		#expect(model.step == .fnKey)
		usage = .doNothing
		await wait(seconds: 6) { model.step == .voice }
		#expect(model.step == .voice)
		model.windowClosed()
	}
}

@Suite struct MicrophoneOptionsTests {
	@Test func aMicThatIsUnpluggedIsStillNamed() {
		let options = [SelectOption(id: "", title: "System default"), SelectOption(id: "usb", title: "Desk mic")]
		#expect(MicrophoneOptions.with(chosen: "usb", in: options) == options)
		#expect(MicrophoneOptions.with(chosen: nil, in: options) == options)
		#expect(MicrophoneOptions.with(chosen: "", in: options) == options)
		let gone = MicrophoneOptions.with(chosen: "34-88:input", in: options)
		#expect(gone.map(\.title) == ["System default", "Desk mic", "Not connected"])
		#expect(gone.last?.id == "34-88:input")
	}
}

@Suite struct ZenStageTests {
	@Test func zenHopsEveryTimeTheJobIsDone() {
		let done = StageBeat.doneStart
		#expect(StageBeat.at(time: done + 0.2) == .done)
		#expect(StageBeat.hop(time: done + 0.2) > 5)
		#expect(abs(StageBeat.hop(time: done + 0.2 + StageBeat.length) - StageBeat.hop(time: done + 0.2)) < 0.001)
		#expect(abs(StageBeat.hop(time: done + 0.2 + 5 * StageBeat.length) - StageBeat.hop(time: done + 0.2)) < 0.001)
		// Back on the ground a second later, and while it rests, listens or works.
		for time in [0.0, 1.2, 3, 5.5, done + 1.2, StageBeat.length + 3] { #expect(StageBeat.hop(time: time) == 0) }
	}
}
