import Foundation

/// What's new after an update (FOUNDATION-PLAN §11): once per version, a card from the changelog that comes with the app
/// (site/changelog.json, copied in by build.sh), with See what's new opening the site's changelog at that version.
struct WhatsNew: Equatable {
	let version: String
	let title: String
	let changes: [String]

	/// An entry of site/changelog.json.
	private struct Entry: Decodable {
		let version: String
		let title: String
		let changes: [String]
	}

	/// The changelog's entry for `version`; nil when it has none (a dev build, a release written up later) or can't be
	/// read.
	static func entry(version: String, in changelog: Data) -> WhatsNew? {
		guard let entries = try? JSONDecoder().decode([Entry].self, from: changelog),
			let entry = entries.first(where: { $0.version == version }),
			!entry.title.isEmpty
		else { return nil }
		return WhatsNew(version: entry.version, title: entry.title, changes: entry.changes)
	}

	/// The changelog that came with this copy of PixelZen.
	static func bundled(version: String) -> WhatsNew? {
		guard let url = Bundle.main.url(forResource: "changelog", withExtension: "json"),
			let data = try? Data(contentsOf: url)
		else { return nil }
		return entry(version: version, in: data)
	}

	/// Whether `current` is an update to show What's new for, once. `lastSeen`: the version it was last shown for, or
	/// that was installed. None kept yet: a copy set up before this came along is an update (its setup is done), a new
	/// one isn't.
	static func isDue(current: String, lastSeen: String?, hasCompletedOnboarding: Bool) -> Bool {
		guard let lastSeen else { return hasCompletedOnboarding }
		return isNewer(current, than: lastSeen)
	}

	/// "1.0.19" after "1.0.18", "1.1.0" after "1.0.19", "1.0.10" after "1.0.9": number by number.
	static func isNewer(_ version: String, than other: String) -> Bool {
		let parts = { (version: String) in version.split(separator: ".").map { Int($0) ?? 0 } }
		let (a, b) = (parts(version), parts(other))
		for i in 0..<max(a.count, b.count) {
			let (x, y) = (i < a.count ? a[i] : 0, i < b.count ? b[i] : 0)
			if x != y { return x > y }
		}
		return false
	}

	/// The site's changelog at this version (pixelzen.app/changelog/#v1-0-19, as site/scripts/pages.py names them).
	var url: URL {
		let anchor = "v" + version.replacingOccurrences(of: ".", with: "-")
		return URL(string: "https://pixelzen.app/changelog/?ref=pixelzen-app#" + anchor)!
	}

	/// Under the title on the card: the first change's first sentence, up to a colon ("…hears you, not the video: it
	/// takes…" ends at "not the video."), since the card cut the whole of it off mid-word. The rest is a click away.
	var detail: String {
		guard let first = changes.first else { return "" }
		let end = first.range(of: #"(?<=[.!?])\s"#, options: .regularExpression)?.lowerBound ?? first.endIndex
		let sentence = String(first[..<end])
		let clause = sentence.components(separatedBy: ": ")[0]
		// "New: …" would leave one word: the sentence, then.
		guard clause != sentence, clause.split(separator: " ").count >= 4 else { return sentence }
		return clause.last.map { ".!?".contains($0) } == true ? clause : clause + "."
	}
}
