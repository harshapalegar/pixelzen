import Foundation
import Testing

@testable import PixelZen

@Suite struct EnvironmentTests {
	@Test func toolsInstalledThroughNodeVersionManagersAreFound() throws {
		// `npm i -g @anthropic-ai/claude-code` under nvm lands in ~/.nvm/versions/node/<v>/bin, which an app opened
		// from the Dock never had on its PATH.
		let home = FileManager.default.temporaryDirectory.appendingPathComponent("zen-home-\(UUID().uuidString)").path
		defer { try? FileManager.default.removeItem(atPath: home) }
		for dir in [".nvm/versions/node/v18.20.4/bin", ".nvm/versions/node/v22.11.0/bin", ".volta/bin"] {
			try FileManager.default.createDirectory(atPath: "\(home)/\(dir)", withIntermediateDirectories: true)
		}
		let bins = Shell.versionManagerBins(home: home)
		#expect(bins.contains("\(home)/.volta/bin"))
		// Newest Node first, so the current install wins over an old one.
		let v22 = try #require(bins.firstIndex(of: "\(home)/.nvm/versions/node/v22.11.0/bin"))
		let v18 = try #require(bins.firstIndex(of: "\(home)/.nvm/versions/node/v18.20.4/bin"))
		#expect(v22 < v18)
		#expect(!bins.contains("\(home)/.asdf/shims"))  // only folders that exist
	}

	@Test func aFullDiskIsNamedBeforeTheVoiceDownloads() {
		#expect(
			VoiceModels.diskShortfall(for: .hearing, available: 300_000_000) == "Needs 0.9 GB free; this Mac has 0.3 GB"
		)
		#expect(VoiceModels.diskShortfall(for: .hearing, available: 20_000_000_000) == nil)
		#expect(VoiceModels.diskShortfall(for: .hearing, available: nil) == nil)  // unknown: try anyway
	}
}

/// Running a program always comes to an end.
@Suite struct ShellTests {
	private let sh = URL(fileURLWithPath: "/bin/sh")

	private func run(_ script: String, timeout: TimeInterval = 20) async -> (Shell.Result, seconds: Double) {
		let start = Date()
		let result = await Shell.run(executable: sh, arguments: ["-c", script], timeoutSeconds: timeout)
		return (result, Date().timeIntervalSince(start))
	}

	@Test func allOfALongOutputIsThere() async {
		let (result, _) = await run("head -c 300000 /dev/zero | tr '\\0' 'a'; printf b")
		#expect(result.isSuccess)
		#expect(result.output.count == 300_001)
		#expect(result.output.hasSuffix("ab"))
	}

	@Test func somethingLeftRunningIsNotWaitedFor() async {
		// It keeps the output open long after the program itself has ended.
		let (result, seconds) = await run("echo ready; sleep 30 & echo $! >&2; exit 3")
		#expect(result.status == 3)
		#expect(result.output == "ready\n")
		#expect(seconds < 10)
	}

	@Test func oneThatWontQuitIsKilled() async {
		// It ends by itself after a while, so that a Zen that waits for it fails here instead of hanging.
		let script = "trap '' TERM; echo started; i=0; while [ $i -lt 250 ]; do i=$((i+1)); sleep 0.1; done"
		let (result, seconds) = await run(script, timeout: 0.5)
		#expect(!result.isSuccess)
		#expect(result.output == "started\n")
		#expect(seconds < 15)
	}

	@Test func oneThatIsntThereFails() async {
		let result = await Shell.run(executable: URL(fileURLWithPath: "/nowhere/zen"), arguments: [])
		#expect(result.status == -1 && result.output.isEmpty)
	}

	@Test func oneWithNoOutputSucceeds() async {
		let (result, seconds) = await run("exec 1>&-; exit 0")
		#expect(result.isSuccess && result.output.isEmpty)
		#expect(seconds < 5)
	}
}

@Suite @MainActor struct VoiceModelProgressTests {
	/// Parakeet reports its files present at every launch: from then on it's getting ready, not a download at "99%".
	@Test func aDownloadsLastStretchIsGettingReady() throws {
		// One no other test has loaded (a loaded model is simply ready).
		let model = try #require(VoiceModels.Model.allCases.first { !VoiceModels.isLoaded($0) })
		let models = VoiceModels()
		models.report(model: model, fraction: 0.4)
		#expect(models.state(model) == .downloading(0.4))
		models.report(model: model, fraction: 0.2)  // never backwards
		#expect(models.state(model) == .downloading(0.4))
		models.report(model: model, fraction: 1)
		#expect(models.state(model) == .preparing)
		#expect(models.detail(model).hasSuffix(" · getting ready"))
		models.report(model: model, fraction: 0.5)  // a late report doesn't make it a download again
		#expect(models.state(model) == .preparing)
	}
}
