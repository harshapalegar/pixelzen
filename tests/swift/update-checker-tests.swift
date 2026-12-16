import Foundation
import Testing

@testable import PixelZen

@Suite(.serialized) struct UpdateCheckerTests {
	private let sonoma = OperatingSystemVersion(majorVersion: 14, minorVersion: 5, patchVersion: 0)

	private func release(build: Int, minimum: String? = nil) -> Release {
		Release(
			version: "0.2.0", build: build, url: URL(string: "https://dl.pixelzen.app/Zen-0.2.0.dmg")!,
			minimumSystemVersion: minimum, notes: nil)
	}

	@Test func offersOnlyHigherBuilds() {
		#expect(release(build: 2).isUpdate(currentBuild: 1, systemVersion: sonoma))
		#expect(!release(build: 1).isUpdate(currentBuild: 1, systemVersion: sonoma))
		#expect(!release(build: 1).isUpdate(currentBuild: 2, systemVersion: sonoma))
	}

	@Test func skipsReleasesThisMacCannotRun() {
		#expect(release(build: 2, minimum: "13.0").isUpdate(currentBuild: 1, systemVersion: sonoma))
		#expect(release(build: 2, minimum: "14.5").isUpdate(currentBuild: 1, systemVersion: sonoma))
		#expect(!release(build: 2, minimum: "14.6").isUpdate(currentBuild: 1, systemVersion: sonoma))
		#expect(!release(build: 2, minimum: "15").isUpdate(currentBuild: 1, systemVersion: sonoma))
	}

	@Test func decodesTheFeed() throws {
		let json = """
			{"version":"0.1.0","build":1,"url":"https://dl.pixelzen.app/Zen-0.1.0.dmg","sha256":"",
			"minimumSystemVersion":"13.0","releasedAt":"2026-11-25T00:00:00Z","notes":"First public release."}
			"""
		let release = try JSONDecoder().decode(Release.self, from: Data(json.utf8))
		#expect(release.build == 1 && release.minimumSystemVersion == "13.0")
		#expect(release.critical == nil)  // older feeds have no "critical": an ordinary update
	}

	@Test func aReleaseDateDecodesAndNeverGatesTheUpdate() throws {
		// Every plan includes every release: the date is only information.
		let json = """
			{"version":"9.0.0","build":900,"url":"https://dl.pixelzen.app/PixelZen.dmg","sha256":"","minimumSystemVersion":"13.0","releasedAt":"2030-01-01T00:00:00.250Z"}
			"""
		let release = try JSONDecoder().decode(Release.self, from: Data(json.utf8))
		#expect(release.releasedAt == "2030-01-01T00:00:00.250Z")
		#expect(
			release.isUpdate(
				currentBuild: 152,
				systemVersion: OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0)))
	}

	@Test func decodesACriticalFix() throws {
		let json = """
			{"version":"1.0.1","build":102,"url":"https://dl.pixelzen.app/PixelZen-1.0.1-102.dmg","sha256":"",
			"minimumSystemVersion":"14.0","notes":"Fixes clicks.","critical":true}
			"""
		#expect(try JSONDecoder().decode(Release.self, from: Data(json.utf8)).critical == true)
	}

	// MARK: The whole check, against a stubbed feed

	private func checker(feed: String, status: Int = 200, currentBuild: Int = 1, presented: Recorder)
		-> (UpdateChecker, UserDefaults)
	{
		FeedStub.respond(status: status, body: feed)
		let configuration = URLSessionConfiguration.ephemeral
		configuration.protocolClasses = [FeedStub.self]
		let defaults = UserDefaults(suiteName: "zen-update-tests-\(UUID().uuidString)")!
		let checker = UpdateChecker(
			feedURL: URL(string: "https://feed.test/latest.json")!, session: URLSession(configuration: configuration),
			currentBuild: currentBuild, defaults: defaults,
			present: { release in
				await presented.add(build: release.build)
				return true
			})
		return (checker, defaults)
	}

	private static let feedV2 = """
		{"version":"0.2.0","build":2,"url":"https://dl.pixelzen.app/Zen-0.2.0.dmg","minimumSystemVersion":"13.0","notes":"Faster."}
		"""

	@Test @MainActor func aFeedNotPublishedYetFallsBackToTheOlderOne() async {
		// What pixelzen.app served before the first release made with the new release.sh: no update.json (404).
		FeedStub.respond(status: 500, body: "")
		FeedStub.respond(file: "update.json", status: 404, body: "Not found")
		FeedStub.respond(file: "latest.json", status: 200, body: Self.feedV2)
		let configuration = URLSessionConfiguration.ephemeral
		configuration.protocolClasses = [FeedStub.self]
		let checker = UpdateChecker(
			feedURL: URL(string: "https://feed.test/update.json")!,
			fallbackFeedURL: URL(string: "https://feed.test/latest.json")!,
			session: URLSession(configuration: configuration), currentBuild: 3,
			defaults: UserDefaults(suiteName: "zen-update-tests-\(UUID().uuidString)")!,
			present: { _ in true })
		await checker.check(isManual: true)
		#expect(checker.status == .upToDate)  // build 2 in the older feed, 3 here: nothing to do, and no error
	}

	@Test @MainActor func findsANewerReleaseAndNotifiesOnce() async {
		let presented = Recorder()
		let (checker, _) = checker(feed: Self.feedV2, presented: presented)
		var changes = 0
		checker.onChange = { changes += 1 }
		await checker.check()
		#expect(checker.available?.version == "0.2.0")
		#expect(changes == 1)
		await checker.check()  // the next poll: same release, no second notification
		#expect(changes == 1)
		#expect(await presented.builds == [2])
	}

	@Test @MainActor func staysQuietWhenUpToDate() async {
		let presented = Recorder()
		let (checker, _) = checker(feed: Self.feedV2, currentBuild: 2, presented: presented)
		await checker.check()
		#expect(checker.available == nil)
		#expect(await presented.builds.isEmpty)
	}

	@Test @MainActor func ignoresBrokenFeeds() async {
		let presented = Recorder()
		let (missing, _) = checker(feed: "not found", status: 404, presented: presented)
		await missing.check()
		#expect(missing.available == nil)
		let (garbled, _) = checker(feed: "{\"version\":", presented: presented)
		await garbled.check()
		#expect(garbled.available == nil)
		#expect(await presented.builds.isEmpty)
	}

	@Test @MainActor func remembersWhatItAlreadyAnnounced() async {
		let presented = Recorder()
		let (first, defaults) = checker(feed: Self.feedV2, presented: presented)
		await first.check()
		// A relaunch (new checker, same defaults) offers the update in the menu but doesn't notify again.
		let configuration = URLSessionConfiguration.ephemeral
		configuration.protocolClasses = [FeedStub.self]
		let relaunched = UpdateChecker(
			feedURL: URL(string: "https://feed.test/latest.json")!, session: URLSession(configuration: configuration),
			currentBuild: 1, defaults: defaults,
			present: { release in
				await presented.add(build: release.build)
				return true
			})
		await relaunched.check()
		#expect(relaunched.available?.build == 2)
		#expect(await presented.builds == [2])
	}

	// MARK: A newer release while one waits to be installed

	private static func feed(version: String, build: Int, critical: Bool = false, minimum: String = "13.0") -> String {
		"""
		{"version":"\(version)","build":\(build),"url":"https://dl.pixelzen.app/Zen-\(version).dmg",
		"minimumSystemVersion":"\(minimum)","critical":\(critical)}
		"""
	}

	/// One that gets releases ready as files in a folder of its own, with nothing to install.
	@MainActor private func updating(feed: String, fails: @escaping (Int) -> Bool = { _ in false }) throws
		-> (UpdateChecker, URL)
	{
		FeedStub.respond(status: 200, body: feed)
		let configuration = URLSessionConfiguration.ephemeral
		configuration.protocolClasses = [FeedStub.self]
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zen-ready-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		let checker = UpdateChecker(
			feedURL: URL(string: "https://feed.test/update.json")!, session: URLSession(configuration: configuration),
			currentBuild: 1, defaults: UserDefaults(suiteName: "zen-update-tests-\(UUID().uuidString)")!,
			installsUpdates: true, location: { .success(folder.appendingPathComponent("PixelZen.app")) },
			get: { release, current, _ in
				if fails(release.build) { throw UpdateInstaller.Failure.checksumMismatch }
				let staged = current.deletingLastPathComponent().appendingPathComponent(
					".Zen-update-\(release.build).app")
				try Data().write(to: staged)
				return staged
			}, present: { _ in true })
		return (checker, folder)
	}

	private func ready(in folder: URL) throws -> [String] {
		try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
	}

	@Test @MainActor func aNewerReleaseTakesTheWaitingOnesPlace() async throws {
		let (checker, folder) = try updating(feed: Self.feed(version: "0.2.0", build: 2))
		defer { try? FileManager.default.removeItem(at: folder) }
		await checker.check()
		#expect(checker.status == .ready)
		#expect(try ready(in: folder) == [".Zen-update-2.app"])
		// Automatic updates are off and nobody restarts: the fix that shouldn't wait was never noticed.
		FeedStub.respond(status: 200, body: Self.feed(version: "0.2.1", build: 3, critical: true))
		var changes = 0
		checker.onChange = { changes += 1 }
		await checker.check()
		#expect(checker.status == .ready)
		#expect(checker.available?.build == 3)
		#expect(checker.available?.critical == true)
		#expect(try ready(in: folder) == [".Zen-update-3.app"])
		#expect(changes == 1)
	}

	@Test @MainActor func theWaitingOneIsKeptWhileNothingNewerIsReady() async throws {
		var fetched: [Int] = []
		let (checker, folder) = try updating(feed: Self.feed(version: "0.2.0", build: 3)) { build in
			fetched.append(build)
			return build == 4
		}
		defer { try? FileManager.default.removeItem(at: folder) }
		await checker.check()
		for feed in [
			Self.feed(version: "0.2.0", build: 3),  // the same one
			Self.feed(version: "0.1.9", build: 2),  // pulled back: newer than this Mac's, older than the waiting one
			Self.feed(version: "0.1.0", build: 1),  // pulled back to what this Mac has
			Self.feed(version: "0.2.1", build: 4),  // newer, but its download fails
			Self.feed(version: "0.3.0", build: 5, minimum: "99.0"),  // not for this Mac
			"{\"version\":",
		] {
			FeedStub.respond(status: 200, body: feed)
			await checker.check()
			#expect(checker.status == .ready)
			#expect(checker.available?.build == 3)
			#expect(try ready(in: folder) == [".Zen-update-3.app"])
		}
		#expect(fetched == [3, 4])
		FeedStub.respond(status: 503, body: "")
		await checker.check(isManual: true)
		#expect(checker.status == .ready && checker.available?.build == 3)
		#expect(checker.manualResult == "PixelZen 0.2.0 is ready. Restart Zen to finish updating.")
	}
}

/// Collects what the checker would have notified about.
private actor Recorder {
	private(set) var builds: [Int] = []
	func add(build: Int) { builds.append(build) }
}

/// Serves one canned response for every request.
private final class FeedStub: URLProtocol {
	private static let lock = NSLock()
	nonisolated(unsafe) private static var response: (status: Int, body: Data) = (200, Data())
	/// Answers for one file name ("update.json"), ahead of `response`.
	nonisolated(unsafe) private static var byFile: [String: (status: Int, body: Data)] = [:]

	static func respond(status: Int, body: String) {
		lock.withLock {
			response = (status, Data(body.utf8))
			byFile = [:]
		}
	}

	static func respond(file: String, status: Int, body: String) {
		lock.withLock { byFile[file] = (status, Data(body.utf8)) }
	}

	override class func canInit(with request: URLRequest) -> Bool { true }
	override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

	override func startLoading() {
		let file = request.url?.lastPathComponent ?? ""
		let (status, body) = Self.lock.withLock { Self.byFile[file] ?? Self.response }
		let http = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
		client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
		client?.urlProtocol(self, didLoad: body)
		client?.urlProtocolDidFinishLoading(self)
	}

	override func stopLoading() {}
}
