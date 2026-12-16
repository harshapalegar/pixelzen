import Foundation
import Testing

@testable import PixelZen

/// What's new after an update, once (FOUNDATION-PLAN §11).
@Suite struct WhatsNewTests {
	private let changelog = Data(
		"""
		[
		  {"version": "1.0.18", "build": 139, "date": "2026-12-04", "title": "A soft “Hey Zen” is enough",
		   "changes": ["A quiet “Hey Zen” now wakes Zen.", "Zen shows up in front of full-screen apps."]},
		  {"version": "1.0.17", "build": 138, "date": "2026-12-04", "title": "Zen hears you, not your Mac",
		   "changes": ["Zen no longer takes the sound your Mac is playing for you talking."]}
		]
		""".utf8)

	@Test func theEntryForAVersion() throws {
		let news = try #require(WhatsNew.entry(version: "1.0.18", in: changelog))
		#expect(news.title == "A soft “Hey Zen” is enough")
		#expect(news.changes.count == 2)
		#expect(news.detail == "A quiet “Hey Zen” now wakes Zen.")
		#expect(news.url.absoluteString == "https://pixelzen.app/changelog/?ref=pixelzen-app#v1-0-18")
		#expect(WhatsNew.entry(version: "1.0.19", in: changelog) == nil)  // a dev build, or written up later
		#expect(WhatsNew.entry(version: "1.0.18", in: Data("not json".utf8)) == nil)
		#expect(WhatsNew.entry(version: "1.0.18", in: Data("[]".utf8)) == nil)
	}

	/// The card has room for a sentence: the first change's first, up to a colon.
	@Test func theCardsLine() {
		let line = { (change: String) in WhatsNew(version: "1.0.18", title: "T", changes: [change]).detail }
		#expect(
			line(
				"Hold Option while a video plays and Zen now hears you, not the video: it takes what your Mac is playing "
					+ "out of what the mic hears.")
				== "Hold Option while a video plays and Zen now hears you, not the video.")
		#expect(
			line("Zen now uses almost no CPU while it waits: about 0.3% instead of 5 to 7%. Hidden windows rest.")
				== "Zen now uses almost no CPU while it waits.")
		#expect(line("Since 1.0.10 they never did. Now they do.") == "Since 1.0.10 they never did.")
		#expect(line("Your threads now live in one Zen window.") == "Your threads now live in one Zen window.")
		// One word before the colon.
		#expect(line("New: Zen reads 10:30 aloud. More.") == "New: Zen reads 10:30 aloud.")
		#expect(line("Is it faster? Yes.") == "Is it faster?")
		#expect(WhatsNew(version: "1.0.18", title: "T", changes: []).detail == "")
	}

	/// Once per update; a new install says nothing, and a copy set up before this came along counts as updated.
	@Test func whenItsDue() {
		#expect(WhatsNew.isDue(current: "1.0.19", lastSeen: "1.0.18", hasCompletedOnboarding: true))
		#expect(WhatsNew.isDue(current: "1.1.0", lastSeen: "1.0.19", hasCompletedOnboarding: true))
		#expect(!WhatsNew.isDue(current: "1.0.19", lastSeen: "1.0.19", hasCompletedOnboarding: true))
		#expect(!WhatsNew.isDue(current: "1.0.18", lastSeen: "1.0.19", hasCompletedOnboarding: true))  // went back
		#expect(WhatsNew.isDue(current: "1.0.19", lastSeen: nil, hasCompletedOnboarding: true))
		#expect(!WhatsNew.isDue(current: "1.0.19", lastSeen: nil, hasCompletedOnboarding: false))
	}

	@Test func versionsGoByNumber() {
		#expect(WhatsNew.isNewer("1.0.10", than: "1.0.9"))
		#expect(WhatsNew.isNewer("1.1.0", than: "1.0.19"))
		#expect(WhatsNew.isNewer("2.0", than: "1.9.9"))
		#expect(!WhatsNew.isNewer("1.0", than: "1.0.0"))
		#expect(!WhatsNew.isNewer("1.0.9", than: "1.0.10"))
	}

	@Test func theLastSeenVersionIsKept() throws {
		var config = Config()
		config.lastSeenVersion = "1.0.19"
		#expect(try Config.decoded(data: JSONEncoder().encode(config)).lastSeenVersion == "1.0.19")
		#expect(try Config.decoded(data: Data("{}".utf8)).lastSeenVersion == nil)
	}

	/// The changelog the app comes with (build.sh copies it in): every entry has what the card shows, once.
	@Test func theSitesChangelogReads() throws {
		let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
			.deletingLastPathComponent().appendingPathComponent("site/changelog.json")
		let data = try Data(contentsOf: file)
		let object = try JSONSerialization.jsonObject(with: data)
		let entries = try #require(object as? [[String: Any]])
		#expect(!entries.isEmpty)
		let versions = entries.compactMap { $0["version"] as? String }
		#expect(versions.count == entries.count)
		#expect(Set(versions).count == versions.count)
		for version in versions {
			let news = try #require(WhatsNew.entry(version: version, in: data), "\(version)")
			#expect(!news.changes.isEmpty, "\(version)")
		}
	}
}
