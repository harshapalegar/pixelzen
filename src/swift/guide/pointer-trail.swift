import CoreGraphics
import Foundation

struct ShownItem: Equatable {
	enum Content: Equatable {
		case text
		case crop(CGRect)
	}

	let number: Int
	let contextLine: String
	let content: Content

	var reference: String { "This (\(number))" }
}

enum ShowLog {
	static let started = "show: started"

	static func snapped(to control: PointerTrail.Control) -> String {
		"show: snapped to \(control.kind) \(PointerTrail.quoted(control.caption)) in \(control.app)"
	}

	static func cancelled(_ reason: ShowCancellation) -> String { "show: cancelled (\(reason.rawValue))" }

	static func sent(_ items: [ShownItem]) -> String {
		let crops = items.reduce(into: 0) { count, item in
			if case .crop = item.content { count += 1 }
		}
		let itemWord = items.count == 1 ? "item" : "items"
		let cropWord = crops == 1 ? "crop" : "crops"
		return "show: sent \(items.count) \(itemWord) (\(crops) \(cropWord))"
	}
}

/// The last 30 seconds of a show, as screen points and times on the same clock as the start of the mic audio.
struct PointerTrail {
	typealias WordTiming = (word: String, start: TimeInterval, end: TimeInterval)

	struct Control: Equatable {
		let id: Int
		let kind: String
		let label: String
		let app: String
		var frame: CGRect?
		var window: String?
		var place: String?
		var value: String?
		var address: String?
		/// Selected text whose onscreen range is at the pointer.
		var selection: String?

		var caption: String { selection == nil ? label : "Selected text" }

		fileprivate func contextLine(number: Int) -> String {
			let prefix = "Shown with the pointer (\(number)): "
			let location = app + (place.map { "'s \($0)" } ?? "")
			var line =
				if let selection {
					"selected text \(PointerTrail.quoted(selection)) in \(location)"
				} else {
					"the \(label.isEmpty ? "" : PointerTrail.quoted(label) + " ")\(kind) in \(location)"
				}
			if selection == nil {
				if let value {
					line +=
						kind == "checkbox" || kind == "switch"
						? ", \(value)" : ", holding \(PointerTrail.quoted(value))"
				}
				if let address { line += ", address \(PointerTrail.quoted(address))" }
			}
			if let window { line += ", window \(PointerTrail.quoted(window))" }
			return prefix + line
		}
	}

	enum Observation: Equatable {
		case control(Control)
		case area
		case off(reason: String)
	}

	struct PointChange: Equatable {
		let thing: ShownThing
		let logLine: String?
	}

	private enum Subject: Hashable {
		case control(Int, selection: String?)
		case area(CGPointKey)
	}

	private struct CGPointKey: Hashable {
		let x: CGFloat
		let y: CGFloat
	}

	private struct Sample {
		let at: Date
		let point: CGPoint
		let control: Control?
		let speed: CGFloat
		let isResting: Bool

		var subject: Subject {
			control.map { .control($0.id, selection: $0.selection) } ?? .area(CGPointKey(x: point.x, y: point.y))
		}

		func item(number: Int) -> ShownItem {
			if let control {
				return ShownItem(number: number, contextLine: control.contextLine(number: number), content: .text)
			}
			let rect = CGRect(x: point.x - 160, y: point.y - 160, width: 320, height: 320)
			return ShownItem(
				number: number, contextLine: "Shown with the pointer (\(number)): a screen crop", content: .crop(rect))
		}
	}

	private enum Reading {
		case visible(Sample)
		/// Retain the time of a gap for matching, without its pointer, reason or element.
		case off(Date)

		var at: Date {
			switch self {
			case .visible(let sample): return sample.at
			case .off(let at): return at
			}
		}
	}

	static let samplingInterval: TimeInterval = 0.05
	static let sampleLimit = 600
	/// Engine hint included whenever one or more items were shown with the pointer.
	static let hint = #"The user showed things with the pointer; "this" means the shown item."#

	/// Context lines for the engine (hint + one line per shown item), or nil when nothing was shown.
	static func contextNote(for items: [ShownItem]) -> String? {
		guard !items.isEmpty else { return nil }
		return ([hint] + items.map(\.contextLine)).joined(separator: "\n")
	}
	private static let restSeconds: TimeInterval = 0.12
	private static let restRadius: CGFloat = 4
	private static let lookBack: TimeInterval = 0.15
	private static let fastSpeed: CGFloat = 1_500
	private static let restingSearch: TimeInterval = 0.4
	private static let pointingWords: Set<String> = [
		"this", "that", "these", "those", "here", "there", "it", "him", "her", "them",
	]

	private var readings: [Reading] = []
	private var rest: (point: CGPoint, since: Date)?
	private var shownThing: ShownThing = .area
	private var snappedTo: Subject?

	var sampleCount: Int {
		readings.reduce(into: 0) { count, reading in
			if case .visible = reading { count += 1 }
		}
	}
	var oldestSampleAt: Date? {
		for case .visible(let sample) in readings { return sample.at }
		return nil
	}

	@discardableResult mutating func record(
		_ observation: Observation, point: CGPoint, at now: Date
	) -> PointChange? {
		guard readings.last.map({ now >= $0.at }) ?? true else { return nil }
		let control: Control?
		switch observation {
		case .off(let reason):
			append(.off(now))
			rest = nil
			return updateShownThing(.off(reason: reason))
		case .control(let element): control = element
		case .area: control = nil
		}

		var speed: CGFloat = 0
		var sameControl = false
		if case .visible(let previous) = readings.last {
			sameControl = previous.control?.id == control?.id && previous.control?.selection == control?.selection
			let elapsed = now.timeIntervalSince(previous.at)
			if elapsed > 0 { speed = distance(point, previous.point) / elapsed }
		}
		if !sameControl || rest.map({ distance(point, $0.point) > Self.restRadius }) != false {
			rest = (point, now)
		}
		let isResting = rest.map { now >= $0.since.addingTimeInterval(Self.restSeconds) } ?? false
		let sample = Sample(at: now, point: point, control: control, speed: speed, isResting: isResting)
		append(.visible(sample))

		if let control, let frame = control.frame, isResting || snappedTo == sample.subject {
			return updateShownThing(
				.control(frame: frame, kind: control.kind, label: control.caption),
				subject: sample.subject, snapped: control)
		}
		return updateShownThing(.area)
	}

	/// Match words from the final recognition pass. Empty or absent timings use the release sample.
	func items(words: [WordTiming], audioStartedAt: Date) -> [ShownItem] {
		guard let first = readings.first else { return [] }
		let trimSet = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
		let spoken = words.filter {
			$0.start.isFinite
				&& Self.pointingWords.contains($0.word.lowercased().trimmingCharacters(in: trimSet))
		}.map { audioStartedAt.addingTimeInterval($0.start) }
			.filter { $0 >= first.at }
			.sorted()

		if spoken.isEmpty {
			guard case .visible(let last) = readings.last else { return [] }
			return [last.item(number: 1)]
		}
		var items: [ShownItem] = []
		var seen = Set<Subject>()
		for word in spoken {
			let time = word.addingTimeInterval(-Self.lookBack)
			guard let sample = match(at: time), seen.insert(sample.subject).inserted else { continue }
			items.append(sample.item(number: items.count + 1))
		}
		return items
	}

	private func match(at time: Date) -> Sample? {
		guard
			let i = readings.indices.min(by: {
				abs(readings[$0].at.timeIntervalSince(time)) < abs(readings[$1].at.timeIntervalSince(time))
			}), case .visible(let sample) = readings[i]
		else { return nil }
		guard sample.speed > Self.fastSpeed else { return sample }
		var best = sample
		var shortest = Self.restingSearch
		for step in [-1, 1] {
			var index = i + step
			while readings.indices.contains(index), case .visible(let candidate) = readings[index] {
				let difference = abs(candidate.at.timeIntervalSince(time))
				if difference > shortest { break }
				if candidate.isResting {
					best = candidate
					shortest = difference
					break
				}
				index += step
			}
		}
		return best
	}

	private mutating func append(_ reading: Reading) {
		readings.append(reading)
		if readings.count > Self.sampleLimit { readings.removeFirst() }
	}

	private mutating func updateShownThing(
		_ thing: ShownThing, subject: Subject? = nil, snapped: Control? = nil
	) -> PointChange? {
		let changedTarget = subject != snappedTo
		defer {
			shownThing = thing
			snappedTo = subject
		}
		guard thing != shownThing || changedTarget else { return nil }
		return PointChange(thing: thing, logLine: changedTarget ? snapped.map(ShowLog.snapped) : nil)
	}

	private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

	fileprivate static func quoted(_ text: String) -> String {
		let escaped =
			text
			.replacingOccurrences(of: "\\", with: "\\\\")
			.replacingOccurrences(of: "\"", with: "\\\"")
			.split(whereSeparator: \.isNewline).joined(separator: " ")
		return "\"\(escaped)\""
	}
}
