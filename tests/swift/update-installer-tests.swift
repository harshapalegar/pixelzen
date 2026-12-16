import CryptoKit
import Foundation
import Testing

@testable import PixelZen

@Suite(.serialized) struct UpdateInstallerTests {
	private static let payload = Data("not really a disk image".utf8)
	private static let payloadHash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()

	private func session() -> URLSession {
		let configuration = URLSessionConfiguration.ephemeral
		configuration.protocolClasses = [DMGStub.self]
		return URLSession(configuration: configuration)
	}

	private func release(sha256: String?) -> Release {
		Release(
			version: "9.9.9", build: 999, url: URL(string: "https://dl.test/Zen-9.9.9.dmg")!, sha256: sha256,
			minimumSystemVersion: nil, notes: nil)
	}

	@Test func acceptsADownloadThatMatchesTheChecksum() async throws {
		let dmg = try await UpdateInstaller.download(release: release(sha256: Self.payloadHash), session: session())
		defer { try? FileManager.default.removeItem(at: dmg) }
		#expect(try Data(contentsOf: dmg) == Self.payload)
	}

	@Test func rejectsADownloadThatDoesnt() async {
		let wrong = String(repeating: "0", count: 64)
		await #expect(throws: UpdateInstaller.Failure.checksumMismatch) {
			_ = try await UpdateInstaller.download(release: release(sha256: wrong), session: session())
		}
	}

	@Test func refusesAFeedWithoutAChecksum() async {
		await #expect(throws: UpdateInstaller.Failure.self) {
			_ = try await UpdateInstaller.download(release: release(sha256: nil), session: session())
		}
	}

	@Test func rejectsAnAppThatIsntZen() async throws {
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zen-verify-\(UUID().uuidString)")
		defer { try? FileManager.default.removeItem(at: folder) }
		let impostor = try makeApp(in: folder, name: "Impostor", bundleID: "com.example.other", build: "999")
		let current = try makeApp(in: folder, name: "Current", bundleID: "com.pixelzen.app", build: "1")
		await #expect(throws: UpdateInstaller.Failure.badPackage("a different app's bundle id")) {
			try await UpdateInstaller.verify(app: impostor, release: release(sha256: nil), against: current)
		}
		let wrongBuild = try makeApp(in: folder, name: "Old", bundleID: "com.pixelzen.app", build: "5")
		await #expect(throws: UpdateInstaller.Failure.badPackage("its build doesn't match the release")) {
			try await UpdateInstaller.verify(app: wrongBuild, release: release(sha256: nil), against: current)
		}
	}

	@Test func unsignedBuildsDontUpdateThemselves() {
		// The test runner, like a local or dev build, isn't a signed Zen release in a writable folder.
		guard case .failure = UpdateInstaller.installableLocation() else {
			Issue.record("expected the test runner not to be installable")
			return
		}
	}

	@Test func refusesUpdatesFromAnotherSigner() async throws {
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zen-signer-\(UUID().uuidString)")
		defer { try? FileManager.default.removeItem(at: folder) }
		let current = try makeApp(in: folder, name: "Current", bundleID: "com.pixelzen.app", build: "1")
		let unsigned = try makeApp(in: folder, name: "Next", bundleID: "com.pixelzen.app", build: "2")
		// Neither is signed: there's no developer to match, so nothing is installed.
		#expect(UpdateInstaller.designatedRequirement(of: current) == nil)
		await #expect(throws: UpdateInstaller.Failure.self) {
			try await UpdateInstaller.verify(
				app: unsigned,
				release: Release(
					version: "1.0.1", build: 2, url: URL(string: "https://dl.pixelzen.app/x.dmg")!,
					minimumSystemVersion: nil, notes: nil), against: current)
		}
	}

	@Test func trustsZensDeveloperIDTeamOnly() throws {
		// The requirement a copy on the local certificate uses to accept the notarized build.
		#expect(UpdateInstaller.developerIDRequirement != nil)
		#expect(UpdateInstaller.developerIDRequirementText.contains("\"com.pixelzen.app\""))
		#expect(UpdateInstaller.developerIDRequirementText.contains("subject.OU] = \"\(Constants.developerTeamID)\""))
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zen-devid-\(UUID().uuidString)")
		defer { try? FileManager.default.removeItem(at: folder) }
		let unsigned = try makeApp(in: folder, name: "Next", bundleID: "com.pixelzen.app", build: "2")
		#expect(!UpdateInstaller.satisfies(app: unsigned, requirement: UpdateInstaller.developerIDRequirement!))
		#expect(UpdateInstaller.signer(of: unsigned) == nil)
	}

	@Test func hashesFilesInChunks() throws {
		let file = FileManager.default.temporaryDirectory.appendingPathComponent("zen-hash-\(UUID().uuidString)")
		defer { try? FileManager.default.removeItem(at: file) }
		try Self.payload.write(to: file)
		#expect(try UpdateInstaller.sha256(file: file) == Self.payloadHash)
	}

	// MARK: After the swap

	@Test func zenIsOpenedAgainOnlyOnceTheOldOneIsGone() async throws {
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zen-relaunch-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: folder) }
		// Stands in for `open`: notes what it was asked to open.
		let opened = folder.appendingPathComponent("opened")
		let open = folder.appendingPathComponent("open.sh")
		try "#!/bin/sh\nprintf '%s|' \"$@\" > '\(opened.path)'\n".write(to: open, atomically: true, encoding: .utf8)
		try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: open.path)
		// The old Zen takes its time to quit (a headset's audio device).
		let old = Process()
		old.executableURL = URL(fileURLWithPath: "/bin/sleep")
		old.arguments = ["2.5"]
		try old.run()
		let app = folder.appendingPathComponent("Pixel Zen.app")
		let relaunch = Process()
		relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
		relaunch.arguments = UpdateInstaller.relaunchArguments(
			app: app, pid: old.processIdentifier, open: open.path)
		try relaunch.run()
		try await Task.sleep(for: .seconds(1.5))
		#expect(old.isRunning)
		#expect(!FileManager.default.fileExists(atPath: opened.path))
		for _ in 0..<100 where !FileManager.default.fileExists(atPath: opened.path) {
			try await Task.sleep(for: .seconds(0.1))
		}
		try await Task.sleep(for: .seconds(0.2))
		#expect(!old.isRunning)
		#expect(try String(contentsOf: opened, encoding: .utf8) == "-n|\(app.path)|")
	}

	@Test func whatEarlierUpdatesLeftBehindIsRemoved() async throws {
		let manager = FileManager.default
		let folder = manager.temporaryDirectory.appendingPathComponent("zen-leftovers-\(UUID().uuidString)")
		defer { try? manager.removeItem(at: folder) }
		let apps = folder.appendingPathComponent("Applications")
		let temporary = folder.appendingPathComponent("tmp")
		let current = try makeApp(in: apps, name: "PixelZen", bundleID: "com.pixelzen.app", build: "140")
		let staged = try makeApp(in: apps, name: ".Zen-update-139", bundleID: "com.pixelzen.app", build: "139")
		for name in [".Zen-update-x.app", "Zen-update-138.app", ".Zen-update-138.app.bak", "My.Zen-update-1.app"] {
			try manager.createDirectory(at: apps.appendingPathComponent(name), withIntermediateDirectories: true)
		}
		try manager.createDirectory(at: temporary, withIntermediateDirectories: true)
		for name in ["Zen-139.dmg", "Zen-139.dmg.txt", "My Zen-139.dmg"] {
			try Data().write(to: temporary.appendingPathComponent(name))
		}
		// An empty mount point goes; one with something in it is never emptied.
		for name in ["zen-update-139", "zen-update-138"] {
			try manager.createDirectory(
				at: temporary.appendingPathComponent(name), withIntermediateDirectories: true)
		}
		try Data().write(to: temporary.appendingPathComponent("zen-update-138/kept"))

		await UpdateInstaller.cleanUp(beside: current, temporary: temporary)

		#expect(!manager.fileExists(atPath: staged.path))
		#expect(
			try manager.contentsOfDirectory(atPath: apps.path).sorted() == [
				".Zen-update-138.app.bak", ".Zen-update-x.app", "My.Zen-update-1.app", "PixelZen.app",
				"Zen-update-138.app",
			])
		#expect(
			try manager.contentsOfDirectory(atPath: temporary.path).sorted() == [
				"My Zen-139.dmg", "Zen-139.dmg.txt", "zen-update-138",
			])
		#expect(manager.fileExists(atPath: temporary.appendingPathComponent("zen-update-138/kept").path))
	}

	@Test func aDownloadThatIsntAnUpdateLeavesNothingBehind() async throws {
		let manager = FileManager.default
		let folder = manager.temporaryDirectory.appendingPathComponent("zen-stage-\(UUID().uuidString)")
		defer { try? manager.removeItem(at: folder) }
		let current = try makeApp(in: folder, name: "PixelZen", bundleID: "com.pixelzen.app", build: "1")
		let dmg = folder.appendingPathComponent("Zen.dmg")
		try Self.payload.write(to: dmg)  // not a disk image
		let release = Release(
			version: "9.9.8", build: Int.random(in: 1_000_000..<9_000_000), url: URL(string: "https://dl.test/x.dmg")!,
			minimumSystemVersion: nil, notes: nil)
		await #expect(throws: UpdateInstaller.Failure.badPackage("the disk image wouldn't open")) {
			_ = try await UpdateInstaller.stage(dmg: dmg, release: release, replacing: current)
		}
		#expect(try manager.contentsOfDirectory(atPath: folder.path) == ["PixelZen.app"])
		#expect(
			!manager.fileExists(
				atPath: manager.temporaryDirectory.appendingPathComponent("zen-update-\(release.build)").path))
	}

	@Test func aCopyThatIsntGoodDoesntStay() async throws {
		let manager = FileManager.default
		let folder = manager.temporaryDirectory.appendingPathComponent("zen-copy-\(UUID().uuidString)")
		defer { try? manager.removeItem(at: folder) }
		let app = try makeApp(in: folder, name: "PixelZen", bundleID: "com.pixelzen.app", build: "2")
		let staged = folder.appendingPathComponent(".Zen-update-2.app")
		await #expect(throws: UpdateInstaller.Failure.badPackage("its signature isn't valid")) {
			try await UpdateInstaller.copy(app: app, to: staged) { copy in
				#expect(manager.fileExists(atPath: copy.appendingPathComponent("Contents/Info.plist").path))
				throw UpdateInstaller.Failure.badPackage("its signature isn't valid")
			}
		}
		#expect(try manager.contentsOfDirectory(atPath: folder.path) == ["PixelZen.app"])
		// A good one takes the place of whatever an earlier try left there.
		try Data().write(to: staged)
		try await UpdateInstaller.copy(app: app, to: staged) { _ in }
		#expect(manager.fileExists(atPath: staged.appendingPathComponent("Contents/Info.plist").path))
	}

	private func makeApp(in folder: URL, name: String, bundleID: String, build: String) throws -> URL {
		let app = folder.appendingPathComponent("\(name).app")
		let contents = app.appendingPathComponent("Contents")
		try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
		let info: [String: Any] = [
			"CFBundleIdentifier": bundleID, "CFBundleVersion": build, "CFBundleExecutable": name,
			"CFBundlePackageType": "APPL",
		]
		try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
			.write(to: contents.appendingPathComponent("Info.plist"))
		return app
	}
}

/// Serves a fixed body for every request.
private final class DMGStub: URLProtocol {
	override class func canInit(with request: URLRequest) -> Bool { true }
	override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

	override func startLoading() {
		let http = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
		client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
		client?.urlProtocol(self, didLoad: Data("not really a disk image".utf8))
		client?.urlProtocolDidFinishLoading(self)
	}

	override func stopLoading() {}
}
