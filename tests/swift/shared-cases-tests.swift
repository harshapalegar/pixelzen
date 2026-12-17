import Foundation
import Testing

@testable import PixelZen

/// Strict JSON fixture loader and runner for `tests/shared/*.json`. Every unknown or missing field fails the test.
@Suite struct SharedCasesTests {
	private static let sharedDir: URL = URL(fileURLWithPath: #filePath)
		.deletingLastPathComponent()
		.deletingLastPathComponent()
		.appendingPathComponent("shared", isDirectory: true)

	private static let validPlatforms: Set<String> = ["mac", "windows", "linux"]

	// MARK: - Strict JSON helpers

	private struct SchemaError: Error, CustomStringConvertible {
		let description: String
	}

	private struct Fixture {
		let file: String
		let cases: [Case]
	}

	private struct Case {
		let name: String
		let input: [String: Any]
		let expected: Any
	}

	private static func loadFixture(_ file: String) throws -> Fixture {
		let url = sharedDir.appendingPathComponent(file)
		let data = try Data(contentsOf: url)
		guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
			throw SchemaError(description: "\(file): root must be a JSON object")
		}
		try checkKeys(root, required: ["about", "source", "cases"], optional: [], context: file)
		_ = try requireNonEmptyString(root, "about", context: file)
		_ = try requireNonEmptyString(root, "source", context: file)
		guard let rawCases = root["cases"] as? [Any] else {
			throw SchemaError(description: "\(file): 'cases' must be an array")
		}
		var seenNames = Set<String>()
		var parsed: [Case] = []
		parsed.reserveCapacity(rawCases.count)
		for (index, raw) in rawCases.enumerated() {
			let baseCtx = "\(file) case #\(index)"
			guard let obj = raw as? [String: Any] else {
				throw SchemaError(description: "\(baseCtx): case must be an object")
			}
			try checkKeys(
				obj, required: ["name", "input", "expected"], optional: ["platforms", "note"], context: baseCtx)
			let name = try requireNonEmptyString(obj, "name", context: baseCtx)
			let ctx = "\(file) [\(name)]"
			if !seenNames.insert(name).inserted {
				throw SchemaError(description: "\(ctx): duplicate case name")
			}
			if obj.keys.contains("platforms") {
				let list = try requireStringArray(obj, "platforms", context: ctx)
				if list.isEmpty { throw SchemaError(description: "\(ctx): 'platforms' must not be empty") }
				if Set(list).count != list.count {
					throw SchemaError(description: "\(ctx): 'platforms' has duplicate values")
				}
				for p in list where !validPlatforms.contains(p) {
					throw SchemaError(description: "\(ctx): unknown platform '\(p)'")
				}
			}
			if obj.keys.contains("note") {
				_ = try requireNonEmptyString(obj, "note", context: ctx)
			}
			guard let input = obj["input"] as? [String: Any] else {
				throw SchemaError(description: "\(ctx): 'input' must be an object")
			}
			guard let expected = obj["expected"] else {
				throw SchemaError(description: "\(ctx): missing 'expected'")
			}
			parsed.append(Case(name: name, input: input, expected: expected))
		}
		return Fixture(file: file, cases: parsed)
	}

	private static func checkKeys(
		_ obj: [String: Any], required: Set<String>, optional: Set<String>, context: String
	) throws {
		let keys = Set(obj.keys)
		let missing = required.subtracting(keys).sorted()
		if !missing.isEmpty {
			throw SchemaError(description: "\(context): missing field(s): \(missing.joined(separator: ", "))")
		}
		let unknown = keys.subtracting(required.union(optional)).sorted()
		if !unknown.isEmpty {
			throw SchemaError(description: "\(context): unknown field(s): \(unknown.joined(separator: ", "))")
		}
	}

	private static func isJSONBool(_ value: Any) -> Bool {
		guard let num = value as? NSNumber else { return false }
		return CFGetTypeID(num) == CFBooleanGetTypeID()
	}

	private static func requireString(_ obj: [String: Any], _ key: String, context: String) throws -> String {
		guard let value = obj[key] as? String else {
			throw SchemaError(description: "\(context): '\(key)' must be a string")
		}
		return value
	}

	private static func requireNonEmptyString(_ obj: [String: Any], _ key: String, context: String) throws -> String {
		let value = try requireString(obj, key, context: context)
		if value.isEmpty { throw SchemaError(description: "\(context): '\(key)' must not be empty") }
		return value
	}

	private static func requireOptionalString(_ obj: [String: Any], _ key: String, context: String) throws -> String? {
		guard let raw = obj[key] else { throw SchemaError(description: "\(context): missing '\(key)'") }
		if raw is NSNull { return nil }
		guard let value = raw as? String else {
			throw SchemaError(description: "\(context): '\(key)' must be string or null")
		}
		return value
	}

	private static func requireBool(_ obj: [String: Any], _ key: String, context: String) throws -> Bool {
		guard let raw = obj[key], isJSONBool(raw), let value = raw as? Bool else {
			throw SchemaError(description: "\(context): '\(key)' must be a boolean")
		}
		return value
	}

	private static func requireInt(_ obj: [String: Any], _ key: String, context: String) throws -> Int {
		guard let raw = obj[key], !isJSONBool(raw), let num = raw as? NSNumber else {
			throw SchemaError(description: "\(context): '\(key)' must be an integer")
		}
		let d = num.doubleValue
		guard d.isFinite, d.rounded() == d else {
			throw SchemaError(description: "\(context): '\(key)' must be an integer")
		}
		return Int(d)
	}

	private static func requireDouble(_ obj: [String: Any], _ key: String, context: String) throws -> Double {
		guard let raw = obj[key], !isJSONBool(raw), let num = raw as? NSNumber else {
			throw SchemaError(description: "\(context): '\(key)' must be a number")
		}
		return num.doubleValue
	}

	private static func requireOptionalDouble(_ obj: [String: Any], _ key: String, context: String) throws -> Double? {
		guard let raw = obj[key] else { throw SchemaError(description: "\(context): missing '\(key)'") }
		if raw is NSNull { return nil }
		guard !isJSONBool(raw), let num = raw as? NSNumber else {
			throw SchemaError(description: "\(context): '\(key)' must be number or null")
		}
		return num.doubleValue
	}

	private static func requireStringArray(_ obj: [String: Any], _ key: String, context: String) throws -> [String] {
		guard let raw = obj[key] as? [Any] else {
			throw SchemaError(description: "\(context): '\(key)' must be a string array")
		}
		return try raw.map { item in
			guard let s = item as? String else {
				throw SchemaError(description: "\(context): '\(key)' elements must be strings")
			}
			return s
		}
	}

	private static func requireOptionalStringArray(
		_ obj: [String: Any], _ key: String, context: String
	) throws -> [String]? {
		guard let raw = obj[key] else { throw SchemaError(description: "\(context): missing '\(key)'") }
		if raw is NSNull { return nil }
		return try requireStringArray(obj, key, context: context)
	}

	private static func requireDoubleArray(_ obj: [String: Any], _ key: String, context: String) throws -> [Double] {
		guard let raw = obj[key] as? [Any] else {
			throw SchemaError(description: "\(context): '\(key)' must be a number array")
		}
		return try raw.map { item in
			guard !isJSONBool(item), let num = item as? NSNumber else {
				throw SchemaError(description: "\(context): '\(key)' elements must be numbers")
			}
			return num.doubleValue
		}
	}

	private static func requireStringMap(_ obj: [String: Any], _ key: String, context: String) throws -> [String:
		String]
	{
		guard let raw = obj[key] as? [String: Any] else {
			throw SchemaError(description: "\(context): '\(key)' must be a string map")
		}
		var out: [String: String] = [:]
		for (k, v) in raw {
			guard let s = v as? String else {
				throw SchemaError(description: "\(context): '\(key).\(k)' must be a string")
			}
			out[k] = s
		}
		return out
	}

	private static func requireObject(_ obj: [String: Any], _ key: String, context: String) throws -> [String: Any] {
		guard let value = obj[key] as? [String: Any] else {
			throw SchemaError(description: "\(context): '\(key)' must be an object")
		}
		return value
	}

	private static func expectStringValue(_ raw: Any, context: String) throws -> String {
		guard let s = raw as? String else { throw SchemaError(description: "\(context): expected must be string") }
		return s
	}

	private static func expectOptionalStringValue(_ raw: Any, context: String) throws -> String? {
		if raw is NSNull { return nil }
		return try expectStringValue(raw, context: context)
	}

	private static func expectBoolValue(_ raw: Any, context: String) throws -> Bool {
		guard isJSONBool(raw), let b = raw as? Bool else {
			throw SchemaError(description: "\(context): expected must be boolean")
		}
		return b
	}

	private static func expectDoubleValue(_ raw: Any, context: String) throws -> Double {
		guard !isJSONBool(raw), let n = raw as? NSNumber else {
			throw SchemaError(description: "\(context): expected must be number")
		}
		return n.doubleValue
	}

	private static func expectOptionalDoubleValue(_ raw: Any, context: String) throws -> Double? {
		if raw is NSNull { return nil }
		return try expectDoubleValue(raw, context: context)
	}

	private static func expectStringArrayValue(_ raw: Any, context: String) throws -> [String] {
		guard let arr = raw as? [Any] else {
			throw SchemaError(description: "\(context): expected must be string array")
		}
		return try arr.map { item in
			guard let s = item as? String else {
				throw SchemaError(description: "\(context): expected array elements must be strings")
			}
			return s
		}
	}

	// MARK: - 1. wake-phrase.json

	@Test func wakePhrase() throws {
		let fixture = try Self.loadFixture("wake-phrase.json")
		for c in fixture.cases {
			let ctx = "\(fixture.file) [\(c.name)]"
			let op = try Self.requireString(c.input, "op", context: ctx)
			switch op {
			case "match":
				try Self.checkKeys(c.input, required: ["op", "text", "isRelaxed"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let isRelaxed = try Self.requireBool(c.input, "isRelaxed", context: ctx)
				let expected = try Self.expectOptionalStringValue(c.expected, context: ctx)
				#expect(WakePhrase.match(text: text, isRelaxed: isRelaxed) == expected, "\(ctx)")
			case "wake":
				try Self.checkKeys(
					c.input, required: ["op", "text", "isEnded", "isRelaxed", "soundSeconds"], optional: [],
					context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let isEnded = try Self.requireBool(c.input, "isEnded", context: ctx)
				let isRelaxed = try Self.requireBool(c.input, "isRelaxed", context: ctx)
				let soundSeconds = try Self.requireOptionalDouble(c.input, "soundSeconds", context: ctx)
				let expected = try Self.expectOptionalStringValue(c.expected, context: ctx)
				let actual = WakePhrase.wake(
					text: text, isEnded: isEnded, isRelaxed: isRelaxed, soundSeconds: soundSeconds)
				#expect(actual == expected, "\(ctx)")
			case "isPlain":
				try Self.checkKeys(c.input, required: ["op", "text"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let expected = try Self.expectBoolValue(c.expected, context: ctx)
				#expect(WakePhrase.isPlain(text: text) == expected, "\(ctx)")
			case "within":
				try Self.checkKeys(c.input, required: ["op", "words"], optional: [], context: ctx)
				let words = try Self.requireStringArray(c.input, "words", context: ctx)
				let actual = WakePhrase.within(words: words)
				if c.expected is NSNull {
					#expect(actual == nil, "\(ctx)")
				} else {
					guard let obj = c.expected as? [String: Any] else {
						throw SchemaError(description: "\(ctx): expected must be object or null")
					}
					try Self.checkKeys(obj, required: ["index", "rest"], optional: [], context: ctx)
					let expIndex = try Self.requireInt(obj, "index", context: ctx)
					let expRest = try Self.requireString(obj, "rest", context: ctx)
					#expect(actual?.index == expIndex && actual?.rest == expRest, "\(ctx)")
				}
			case "isSaidAlone":
				try Self.checkKeys(c.input, required: ["op", "text", "soundSeconds"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let soundSeconds = try Self.requireOptionalDouble(c.input, "soundSeconds", context: ctx)
				let expected = try Self.expectBoolValue(c.expected, context: ctx)
				#expect(WakePhrase.isSaidAlone(text: text, soundSeconds: soundSeconds) == expected, "\(ctx)")
			case "strip":
				try Self.checkKeys(c.input, required: ["op", "text"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let expected = try Self.expectStringValue(c.expected, context: ctx)
				#expect(WakePhrase.strip(text: text) == expected, "\(ctx)")
			case "stripAfterTalk":
				try Self.checkKeys(c.input, required: ["op", "text"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let expected = try Self.expectStringValue(c.expected, context: ctx)
				#expect(WakePhrase.strip(afterTalk: text) == expected, "\(ctx)")
			default:
				throw SchemaError(description: "\(ctx): unknown op '\(op)'")
			}
		}
	}

	// MARK: - 2. quick-commands.json

	private static func decodeQuickCommand(_ raw: Any, context: String) throws -> QuickCommand? {
		if raw is NSNull { return nil }
		guard let obj = raw as? [String: Any] else {
			throw SchemaError(description: "\(context): expected must be object or null")
		}
		let kind = try requireString(obj, "kind", context: context)
		switch kind {
		case "volume":
			let action = try requireString(obj, "action", context: context)
			switch action {
			case "up":
				try checkKeys(obj, required: ["kind", "action"], optional: [], context: context)
				return .volume(.up)
			case "down":
				try checkKeys(obj, required: ["kind", "action"], optional: [], context: context)
				return .volume(.down)
			case "mute":
				try checkKeys(obj, required: ["kind", "action"], optional: [], context: context)
				return .volume(.mute)
			case "unmute":
				try checkKeys(obj, required: ["kind", "action"], optional: [], context: context)
				return .volume(.unmute)
			case "to":
				try checkKeys(obj, required: ["kind", "action", "level"], optional: [], context: context)
				return .volume(.to(try requireInt(obj, "level", context: context)))
			default:
				throw SchemaError(description: "\(context): unknown volume action '\(action)'")
			}
		case "media":
			try checkKeys(obj, required: ["kind", "action"], optional: [], context: context)
			let action = try requireString(obj, "action", context: context)
			switch action {
			case "play": return .media(.play)
			case "pause": return .media(.pause)
			case "next": return .media(.next)
			case "previous": return .media(.previous)
			case "playPause": return .media(.playPause)
			default: throw SchemaError(description: "\(context): unknown media action '\(action)'")
			}
		case "darkMode":
			try checkKeys(obj, required: ["kind", "enabled"], optional: [], context: context)
			return .darkMode(try requireBool(obj, "enabled", context: context))
		case "openApp":
			try checkKeys(obj, required: ["kind", "name", "path"], optional: [], context: context)
			let name = try requireString(obj, "name", context: context)
			let path = try requireString(obj, "path", context: context)
			return .openApp(name: name, url: URL(fileURLWithPath: path))
		case "openSite":
			try checkKeys(obj, required: ["kind", "name", "url"], optional: [], context: context)
			let name = try requireString(obj, "name", context: context)
			let urlString = try requireString(obj, "url", context: context)
			guard let url = URL(string: urlString) else {
				throw SchemaError(description: "\(context): invalid URL '\(urlString)'")
			}
			return .openSite(name: name, url: url)
		case "time":
			try checkKeys(obj, required: ["kind"], optional: [], context: context)
			return .time
		case "date":
			try checkKeys(obj, required: ["kind"], optional: [], context: context)
			return .date
		case "battery":
			try checkKeys(obj, required: ["kind"], optional: [], context: context)
			return .battery
		case "lockScreen":
			try checkKeys(obj, required: ["kind"], optional: [], context: context)
			return .lockScreen
		default:
			throw SchemaError(description: "\(context): unknown QuickCommand kind '\(kind)'")
		}
	}

	private static func decodeOwnReply(_ raw: Any, context: String) throws -> OwnReply {
		guard let obj = raw as? [String: Any] else {
			throw SchemaError(description: "\(context): expected must be an object")
		}
		let kind = try requireString(obj, "kind", context: context)
		switch kind {
		case "askEngine":
			try checkKeys(obj, required: ["kind"], optional: [], context: context)
			return .askEngine
		case "nothing":
			try checkKeys(obj, required: ["kind"], optional: [], context: context)
			return .nothing
		case "say":
			try checkKeys(obj, required: ["kind", "text"], optional: [], context: context)
			return .say(try requireString(obj, "text", context: context))
		case "show":
			try checkKeys(obj, required: ["kind", "text"], optional: [], context: context)
			return .show(try requireString(obj, "text", context: context))
		case "muted":
			try checkKeys(obj, required: ["kind", "text"], optional: [], context: context)
			return .muted(try requireString(obj, "text", context: context))
		default:
			throw SchemaError(description: "\(context): unknown OwnReply kind '\(kind)'")
		}
	}

	@Test func quickCommands() throws {
		let fixture = try Self.loadFixture("quick-commands.json")
		for c in fixture.cases {
			let ctx = "\(fixture.file) [\(c.name)]"
			let op = try Self.requireString(c.input, "op", context: ctx)
			switch op {
			case "parse":
				try Self.checkKeys(
					c.input, required: ["op", "text", "isAnswering", "isHandsFree", "apps"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let isAnswering = try Self.requireBool(c.input, "isAnswering", context: ctx)
				let isHandsFree = try Self.requireBool(c.input, "isHandsFree", context: ctx)
				let apps = try Self.requireStringMap(c.input, "apps", context: ctx)
				let actual = QuickCommand.parse(
					text: text, isAnswering: isAnswering, isHandsFree: isHandsFree,
					findApp: { apps[$0].map { URL(fileURLWithPath: $0) } })
				let expected = try Self.decodeQuickCommand(c.expected, context: ctx)
				#expect(actual == expected, "\(ctx)")
			case "core":
				try Self.checkKeys(c.input, required: ["op", "text"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let expected = try Self.expectStringValue(c.expected, context: ctx)
				#expect(QuickCommand.core(of: text) == expected, "\(ctx)")
			case "ownReply":
				try Self.checkKeys(
					c.input, required: ["op", "reply", "wasStopped", "isFree", "isSilentMode", "isMuted"],
					optional: [], context: ctx)
				let reply = try Self.requireOptionalString(c.input, "reply", context: ctx)
				let wasStopped = try Self.requireBool(c.input, "wasStopped", context: ctx)
				let isFree = try Self.requireBool(c.input, "isFree", context: ctx)
				let isSilentMode = try Self.requireBool(c.input, "isSilentMode", context: ctx)
				let isMuted = try Self.requireBool(c.input, "isMuted", context: ctx)
				let actual = OwnReply.after(
					reply, wasStopped: wasStopped, isFree: isFree, isSilentMode: isSilentMode, isMuted: isMuted)
				let expected = try Self.decodeOwnReply(c.expected, context: ctx)
				#expect(actual == expected, "\(ctx)")
			case "ownReplyNote":
				try Self.checkKeys(c.input, required: ["op", "said", "reply"], optional: [], context: ctx)
				let said = try Self.requireString(c.input, "said", context: ctx)
				let reply = try Self.requireString(c.input, "reply", context: ctx)
				let expected = try Self.expectStringValue(c.expected, context: ctx)
				#expect(OwnReply.note(said: said, reply: reply) == expected, "\(ctx)")
			default:
				throw SchemaError(description: "\(ctx): unknown op '\(op)'")
			}
		}
	}

	// MARK: - 3. conversation-end.json

	private static func decodeParts(_ raw: [String], context: String) throws -> Set<Closer.Part> {
		var parts: Set<Closer.Part> = []
		for p in raw {
			guard let part = Closer.Part(rawValue: p) else {
				throw SchemaError(description: "\(context): unknown Closer.Part '\(p)'")
			}
			parts.insert(part)
		}
		return parts
	}

	private static func decodeClosing(_ raw: Any, context: String) throws -> Closing? {
		if raw is NSNull { return nil }
		guard let obj = raw as? [String: Any] else {
			throw SchemaError(description: "\(context): expected must be object or null")
		}
		let kind = try requireString(obj, "kind", context: context)
		switch kind {
		case "closer":
			try checkKeys(obj, required: ["kind", "parts", "said"], optional: [], context: context)
			let partNames = try requireStringArray(obj, "parts", context: context)
			let parts = try decodeParts(partNames, context: context)
			let sorted = parts.sorted().map(\.rawValue)
			if partNames != sorted {
				throw SchemaError(description: "\(context): 'parts' must be sorted and unique")
			}
			let said = try requireString(obj, "said", context: context)
			return .closer(Closer(parts: parts, said: said))
		case "request":
			try checkKeys(obj, required: ["kind", "text", "endsConversation"], optional: [], context: context)
			let text = try requireString(obj, "text", context: context)
			let ends = try requireBool(obj, "endsConversation", context: context)
			return .request(text, endsConversation: ends)
		default:
			throw SchemaError(description: "\(context): unknown Closing kind '\(kind)'")
		}
	}

	@Test func conversationEnd() throws {
		let fixture = try Self.loadFixture("conversation-end.json")
		for c in fixture.cases {
			let ctx = "\(fixture.file) [\(c.name)]"
			let op = try Self.requireString(c.input, "op", context: ctx)
			switch op {
			case "read":
				try Self.checkKeys(c.input, required: ["op", "text", "isAnswering"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let isAnswering = try Self.requireBool(c.input, "isAnswering", context: ctx)
				let expected = try Self.decodeClosing(c.expected, context: ctx)
				#expect(Closer.read(text: text, isAnswering: isAnswering) == expected, "\(ctx)")
			case "reply":
				try Self.checkKeys(
					c.input, required: ["op", "parts", "said", "variant", "isWorking"], optional: [], context: ctx)
				let parts = try Self.decodeParts(
					try Self.requireStringArray(c.input, "parts", context: ctx), context: ctx)
				let said = try Self.requireString(c.input, "said", context: ctx)
				let variant = try Self.requireInt(c.input, "variant", context: ctx)
				let isWorking = try Self.requireBool(c.input, "isWorking", context: ctx)
				let expected = try Self.expectOptionalStringValue(c.expected, context: ctx)
				#expect(
					Closer(parts: parts, said: said).reply(variant: variant, isWorking: isWorking) == expected, "\(ctx)"
				)
			case "isOtherAlphabet":
				try Self.checkKeys(c.input, required: ["op", "text"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let expected = try Self.expectBoolValue(c.expected, context: ctx)
				#expect(Closer.isOtherAlphabet(text: text) == expected, "\(ctx)")
			case "hasOtherAlphabet":
				try Self.checkKeys(c.input, required: ["op", "text"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let expected = try Self.expectBoolValue(c.expected, context: ctx)
				#expect(Closer.hasOtherAlphabet(text: text) == expected, "\(ctx)")
			case "isNoise":
				try Self.checkKeys(c.input, required: ["op", "text"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let expected = try Self.expectBoolValue(c.expected, context: ctx)
				#expect(Closer.isNoise(text: text) == expected, "\(ctx)")
			case "followUp":
				try Self.checkKeys(c.input, required: ["op", "reply", "mode"], optional: [], context: ctx)
				let reply = try Self.requireString(c.input, "reply", context: ctx)
				let modeName = try Self.requireString(c.input, "mode", context: ctx)
				guard let mode = FollowUpMode(rawValue: modeName) else {
					throw SchemaError(description: "\(ctx): unknown FollowUpMode '\(modeName)'")
				}
				let expected = try Self.expectBoolValue(c.expected, context: ctx)
				#expect(FollowUp.shouldListen(after: reply, mode: mode) == expected, "\(ctx)")
			default:
				throw SchemaError(description: "\(ctx): unknown op '\(op)'")
			}
		}
	}

	// MARK: - 4. spoken-forms.json

	@Test func spokenForms() throws {
		let fixture = try Self.loadFixture("spoken-forms.json")
		for c in fixture.cases {
			let ctx = "\(fixture.file) [\(c.name)]"
			try Self.checkKeys(c.input, required: ["op", "text"], optional: [], context: ctx)
			let op = try Self.requireString(c.input, "op", context: ctx)
			let text = try Self.requireString(c.input, "text", context: ctx)
			let expected = try Self.expectStringValue(c.expected, context: ctx)
			switch op {
			case "spokenForms": #expect(SpokenForms.of(text) == expected, "\(ctx)")
			case "cleaned": #expect(SpeechText.cleaned(text: text) == expected, "\(ctx)")
			case "spoken": #expect(SpeechText.spoken(text: text) == expected, "\(ctx)")
			default: throw SchemaError(description: "\(ctx): unknown op '\(op)'")
			}
		}
	}

	// MARK: - 5. reply-format.json

	private static func decodeBlocks(_ raw: Any, context: String) throws -> [ReplyFormat.Block] {
		guard let arr = raw as? [Any] else {
			throw SchemaError(description: "\(context): expected must be an array")
		}
		return try arr.enumerated().map { idx, item in
			let itemCtx = "\(context)[\(idx)]"
			guard let obj = item as? [String: Any] else {
				throw SchemaError(description: "\(itemCtx): block must be an object")
			}
			let kind = try requireString(obj, "kind", context: itemCtx)
			switch kind {
			case "text":
				try checkKeys(obj, required: ["kind", "text"], optional: [], context: itemCtx)
				return .text(try requireString(obj, "text", context: itemCtx))
			case "item":
				try checkKeys(obj, required: ["kind", "marker", "text", "level"], optional: [], context: itemCtx)
				return .item(
					marker: try requireString(obj, "marker", context: itemCtx),
					text: try requireString(obj, "text", context: itemCtx),
					level: try requireInt(obj, "level", context: itemCtx))
			default:
				throw SchemaError(description: "\(itemCtx): unknown Block kind '\(kind)'")
			}
		}
	}

	@Test func replyFormat() throws {
		let fixture = try Self.loadFixture("reply-format.json")
		for c in fixture.cases {
			let ctx = "\(fixture.file) [\(c.name)]"
			let op = try Self.requireString(c.input, "op", context: ctx)
			switch op {
			case "display":
				try Self.checkKeys(c.input, required: ["op", "text"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let expected = try Self.expectStringValue(c.expected, context: ctx)
				#expect(ReplyFormat.display(text: text) == expected, "\(ctx)")
			case "paragraphs":
				try Self.checkKeys(c.input, required: ["op", "display"], optional: [], context: ctx)
				let display = try Self.requireString(c.input, "display", context: ctx)
				let expected = try Self.expectStringArrayValue(c.expected, context: ctx)
				#expect(ReplyFormat.paragraphs(display: display) == expected, "\(ctx)")
			case "blocks":
				try Self.checkKeys(c.input, required: ["op", "paragraph"], optional: [], context: ctx)
				let paragraph = try Self.requireString(c.input, "paragraph", context: ctx)
				let expected = try Self.decodeBlocks(c.expected, context: ctx)
				#expect(ReplyFormat.blocks(paragraph: paragraph) == expected, "\(ctx)")
			case "plain":
				try Self.checkKeys(c.input, required: ["op", "text"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let expected = try Self.expectStringValue(c.expected, context: ctx)
				#expect(ReplyFormat.plain(text: text) == expected, "\(ctx)")
			case "links":
				try Self.checkKeys(c.input, required: ["op", "paragraph"], optional: [], context: ctx)
				let paragraph = try Self.requireString(c.input, "paragraph", context: ctx)
				let actual = ReplyFormat.attributed(paragraph: paragraph).runs.compactMap { $0.link?.absoluteString }
				let expected = try Self.expectStringArrayValue(c.expected, context: ctx)
				#expect(actual == expected, "\(ctx)")
			default:
				throw SchemaError(description: "\(ctx): unknown op '\(op)'")
			}
		}
	}

	// MARK: - 6. dictation-cleanup.json

	@Test func dictationCleanup() throws {
		let fixture = try Self.loadFixture("dictation-cleanup.json")
		for c in fixture.cases {
			let ctx = "\(fixture.file) [\(c.name)]"
			let op = try Self.requireString(c.input, "op", context: ctx)
			switch op {
			case "clean":
				try Self.checkKeys(
					c.input, required: ["op", "raw", "isTerminal", "isSmartCleanupEnabled", "customWords"],
					optional: [], context: ctx)
				let raw = try Self.requireString(c.input, "raw", context: ctx)
				let isTerminal = try Self.requireBool(c.input, "isTerminal", context: ctx)
				let isSmart = try Self.requireBool(c.input, "isSmartCleanupEnabled", context: ctx)
				let customWords = try Self.requireStringArray(c.input, "customWords", context: ctx)
				let opts = DictationCleanup.Options(isSmartCleanupEnabled: isSmart, customWords: customWords)
				let expected = try Self.expectStringValue(c.expected, context: ctx)
				#expect(DictationCleanup.clean(raw, isTerminal: isTerminal, options: opts) == expected, "\(ctx)")
			case "withAutoSpace":
				try Self.checkKeys(c.input, required: ["op", "text", "precedingCharacter"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let beforeStr = try Self.requireOptionalString(c.input, "precedingCharacter", context: ctx)
				let before: Character?
				if let beforeStr {
					guard beforeStr.count == 1, let ch = beforeStr.first else {
						throw SchemaError(description: "\(ctx): 'precedingCharacter' must be a single character")
					}
					before = ch
				} else {
					before = nil
				}
				let expected = try Self.expectStringValue(c.expected, context: ctx)
				#expect(DictationCleanup.withAutoSpace(text, precedingCharacter: before) == expected, "\(ctx)")
			default:
				throw SchemaError(description: "\(ctx): unknown op '\(op)'")
			}
		}
	}

	// MARK: - 7. setting-commands.json

	private static func decodeSettingCommand(_ raw: Any, context: String) throws -> SettingCommand? {
		if raw is NSNull { return nil }
		guard let obj = raw as? [String: Any] else {
			throw SchemaError(description: "\(context): SettingCommand must be object or null")
		}
		let kind = try requireString(obj, "kind", context: context)
		switch kind {
		case "pace":
			try checkKeys(obj, required: ["kind", "pace"], optional: [], context: context)
			switch try requireString(obj, "pace", context: context) {
			case "slower": return .pace(.slower)
			case "faster": return .pace(.faster)
			case "usual": return .pace(.usual)
			case let other: throw SchemaError(description: "\(context): unknown pace '\(other)'")
			}
		case "wake":
			try checkKeys(obj, required: ["kind", "enabled"], optional: [], context: context)
			return .wake(try requireBool(obj, "enabled", context: context))
		case "quiet":
			try checkKeys(obj, required: ["kind", "minutes"], optional: [], context: context)
			return .quiet(minutes: try requireOptionalDouble(obj, "minutes", context: context))
		case "talkAgain":
			try checkKeys(obj, required: ["kind"], optional: [], context: context)
			return .talkAgain
		case "pause":
			try checkKeys(obj, required: ["kind", "minutes"], optional: [], context: context)
			return .pause(minutes: try requireDouble(obj, "minutes", context: context))
		default:
			throw SchemaError(description: "\(context): unknown SettingCommand kind '\(kind)'")
		}
	}

	@Test func settingCommands() throws {
		let fixture = try Self.loadFixture("setting-commands.json")
		let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
		for c in fixture.cases {
			let ctx = "\(fixture.file) [\(c.name)]"
			let op = try Self.requireString(c.input, "op", context: ctx)
			switch op {
			case "parse":
				try Self.checkKeys(c.input, required: ["op", "text", "isAnswering"], optional: [], context: ctx)
				let text = try Self.requireString(c.input, "text", context: ctx)
				let isAnswering = try Self.requireBool(c.input, "isAnswering", context: ctx)
				let expected = try Self.decodeSettingCommand(c.expected, context: ctx)
				#expect(SettingCommand.parse(text: text, isAnswering: isAnswering) == expected, "\(ctx)")
			case "minutes":
				try Self.checkKeys(c.input, required: ["op", "said"], optional: [], context: ctx)
				let said = try Self.requireString(c.input, "said", context: ctx)
				let expected = try Self.expectOptionalDoubleValue(c.expected, context: ctx)
				#expect(SettingCommand.minutes(in: said) == expected, "\(ctx)")
			case "description":
				try Self.checkKeys(c.input, required: ["op", "command"], optional: [], context: ctx)
				guard let command = try Self.decodeSettingCommand(c.input["command"] as Any, context: ctx) else {
					throw SchemaError(description: "\(ctx): 'command' must not be null")
				}
				let expected = try Self.expectStringValue(c.expected, context: ctx)
				#expect(command.description == expected, "\(ctx)")
			case "apply":
				try Self.checkKeys(
					c.input,
					required: [
						"op", "command", "speed", "wakeEnabled", "wakeHasOffered", "isSilentMode", "hasSilentModeUntil",
					], optional: [], context: ctx)
				guard let command = try Self.decodeSettingCommand(c.input["command"] as Any, context: ctx) else {
					throw SchemaError(description: "\(ctx): 'command' must not be null")
				}
				var config = Config()
				config.textToSpeech.speed = try Self.requireDouble(c.input, "speed", context: ctx)
				config.wake.isEnabled = try Self.requireBool(c.input, "wakeEnabled", context: ctx)
				config.wake.hasOffered = try Self.requireBool(c.input, "wakeHasOffered", context: ctx)
				config.isSilentMode = try Self.requireBool(c.input, "isSilentMode", context: ctx)
				if try Self.requireBool(c.input, "hasSilentModeUntil", context: ctx) {
					config.silentModeUntil = fixedNow.addingTimeInterval(1800)
				}
				let result = command.applied(to: config, now: fixedNow)
				let duration: Double? = result.config.silentModeUntil?.timeIntervalSince(fixedNow)
				guard let exp = c.expected as? [String: Any] else {
					throw SchemaError(description: "\(ctx): expected must be an object")
				}
				try Self.checkKeys(
					exp,
					required: [
						"speed", "wakeEnabled", "wakeHasOffered", "isSilentMode", "silentModeDurationSeconds",
						"reply", "replyPrefix",
					], optional: [], context: ctx)
				let expSpeed = try Self.requireDouble(exp, "speed", context: ctx)
				let expWake = try Self.requireBool(exp, "wakeEnabled", context: ctx)
				let expOffered = try Self.requireBool(exp, "wakeHasOffered", context: ctx)
				let expSilent = try Self.requireBool(exp, "isSilentMode", context: ctx)
				let expDuration = try Self.requireOptionalDouble(exp, "silentModeDurationSeconds", context: ctx)
				let expReply = try Self.requireOptionalString(exp, "reply", context: ctx)
				let expPrefix = try Self.requireOptionalString(exp, "replyPrefix", context: ctx)
				if (expReply == nil) == (expPrefix == nil) {
					throw SchemaError(description: "\(ctx): exactly one of 'reply' or 'replyPrefix' must be set")
				}
				#expect(result.config.textToSpeech.speed == expSpeed, "\(ctx)")
				#expect(result.config.wake.isEnabled == expWake, "\(ctx)")
				#expect(result.config.wake.hasOffered == expOffered, "\(ctx)")
				#expect(result.config.isSilentMode == expSilent, "\(ctx)")
				#expect(duration == expDuration, "\(ctx)")
				if let expReply { #expect(result.reply == expReply, "\(ctx)") }
				if let expPrefix { #expect(result.reply.hasPrefix(expPrefix), "\(ctx)") }
			default:
				throw SchemaError(description: "\(ctx): unknown op '\(op)'")
			}
		}
	}

	// MARK: - 8. return-key.json

	@Test func returnKey() throws {
		let fixture = try Self.loadFixture("return-key.json")
		let epoch = Date(timeIntervalSinceReferenceDate: 800_000_000)
		let at = { (seconds: Double) in epoch.addingTimeInterval(seconds) }
		for c in fixture.cases {
			let ctx = "\(fixture.file) [\(c.name)]"
			let op = try Self.requireString(c.input, "op", context: ctx)
			let expected = try Self.expectBoolValue(c.expected, context: ctx)
			switch op {
			case "answersCard":
				try Self.checkKeys(
					c.input, required: ["op", "withZenAt", "cardAt", "handsOnAt", "movedAt", "now"], optional: [],
					context: ctx)
				var key = ReturnKey()
				for t in try Self.requireDoubleArray(c.input, "withZenAt", context: ctx) { key.wasWithZen(at: at(t)) }
				for t in try Self.requireDoubleArray(c.input, "cardAt", context: ctx) { key.cardCameUp(at: at(t)) }
				let handsOn = at(try Self.requireDouble(c.input, "handsOnAt", context: ctx))
				let moved = try Self.requireOptionalDouble(c.input, "movedAt", context: ctx).map(at) ?? .distantPast
				let now = at(try Self.requireDouble(c.input, "now", context: ctx))
				#expect(key.answersCard(handsOnAt: handsOn, movedAt: moved, now: now) == expected, "\(ctx)")
			case "hasBeenRead":
				try Self.checkKeys(c.input, required: ["op", "cardAt", "now"], optional: [], context: ctx)
				var key = ReturnKey()
				if let card = try Self.requireOptionalDouble(c.input, "cardAt", context: ctx) {
					key.cardCameUp(at: at(card))
				}
				let now = at(try Self.requireDouble(c.input, "now", context: ctx))
				#expect(key.hasBeenRead(now: now) == expected, "\(ctx)")
			case "sendsFollowUp":
				try Self.checkKeys(c.input, required: ["op", "startedAt", "handsOnAt"], optional: [], context: ctx)
				let started = at(try Self.requireDouble(c.input, "startedAt", context: ctx))
				let handsOn = at(try Self.requireDouble(c.input, "handsOnAt", context: ctx))
				#expect(ReturnKey.sendsFollowUp(startedAt: started, handsOnAt: handsOn) == expected, "\(ctx)")
			default:
				throw SchemaError(description: "\(ctx): unknown op '\(op)'")
			}
		}
	}

	// MARK: - 9. unread-speech.json

	private final class TaggedUtterance {
		let id: String
		init(_ id: String) { self.id = id }
	}

	private enum UnreadOutput: Equatable {
		case next(id: String?, text: String?)
		case removed([String])
		case state(isEmpty: Bool, isHeldUp: Bool, utterances: [String])
	}

	private static func decodeUnreadOutputs(_ raw: Any, context: String) throws -> [UnreadOutput] {
		guard let arr = raw as? [Any] else {
			throw SchemaError(description: "\(context): expected must be an array")
		}
		return try arr.enumerated().map { idx, item in
			let itemCtx = "\(context)[\(idx)]"
			guard let obj = item as? [String: Any] else {
				throw SchemaError(description: "\(itemCtx): output must be an object")
			}
			let kind = try requireString(obj, "kind", context: itemCtx)
			switch kind {
			case "next":
				try checkKeys(obj, required: ["kind", "item"], optional: [], context: itemCtx)
				if obj["item"] is NSNull { return .next(id: nil, text: nil) }
				let entry = try requireObject(obj, "item", context: itemCtx)
				try checkKeys(entry, required: ["id", "text"], optional: [], context: itemCtx)
				return .next(
					id: try requireString(entry, "id", context: itemCtx),
					text: try requireString(entry, "text", context: itemCtx))
			case "removed":
				try checkKeys(obj, required: ["kind", "ids"], optional: [], context: itemCtx)
				return .removed(try requireStringArray(obj, "ids", context: itemCtx))
			case "state":
				try checkKeys(
					obj, required: ["kind", "isEmpty", "isHeldUp", "utterances"], optional: [], context: itemCtx)
				return .state(
					isEmpty: try requireBool(obj, "isEmpty", context: itemCtx),
					isHeldUp: try requireBool(obj, "isHeldUp", context: itemCtx),
					utterances: try requireStringArray(obj, "utterances", context: itemCtx))
			default:
				throw SchemaError(description: "\(itemCtx): unknown output kind '\(kind)'")
			}
		}
	}

	@Test func unreadSpeech() throws {
		let fixture = try Self.loadFixture("unread-speech.json")
		let epoch = Date(timeIntervalSinceReferenceDate: 1_000_000)
		let at = { (seconds: Double) in epoch.addingTimeInterval(seconds) }
		for c in fixture.cases {
			let ctx = "\(fixture.file) [\(c.name)]"
			let op = try Self.requireString(c.input, "op", context: ctx)
			switch op {
			case "sequence":
				try Self.checkKeys(c.input, required: ["op", "steps"], optional: [], context: ctx)
				guard let rawSteps = c.input["steps"] as? [Any] else {
					throw SchemaError(description: "\(ctx): 'steps' must be an array")
				}
				var queue = UnreadSpeech<TaggedUtterance>()
				var objects: [String: TaggedUtterance] = [:]
				func obj(for id: String) -> TaggedUtterance {
					if let existing = objects[id] { return existing }
					let created = TaggedUtterance(id)
					objects[id] = created
					return created
				}
				var outputs: [UnreadOutput] = []
				for (idx, rawStep) in rawSteps.enumerated() {
					let stepCtx = "\(ctx) step #\(idx)"
					guard let step = rawStep as? [String: Any] else {
						throw SchemaError(description: "\(stepCtx): step must be an object")
					}
					let action = try Self.requireString(step, "action", context: stepCtx)
					switch action {
					case "add":
						try Self.checkKeys(step, required: ["action", "id"], optional: [], context: stepCtx)
						queue.add(obj(for: try Self.requireString(step, "id", context: stepCtx)))
					case "read":
						try Self.checkKeys(
							step, required: ["action", "id", "text", "at"], optional: [], context: stepCtx)
						let id = try Self.requireString(step, "id", context: stepCtx)
						let text = try Self.requireString(step, "text", context: stepCtx)
						let t = try Self.requireDouble(step, "at", context: stepCtx)
						queue.read(obj(for: id), as: text, at: at(t))
					case "next":
						try Self.checkKeys(step, required: ["action", "at"], optional: [], context: stepCtx)
						let t = try Self.requireDouble(step, "at", context: stepCtx)
						let item = queue.next(at: at(t))
						outputs.append(.next(id: item?.utterance.id, text: item?.text))
					case "remove":
						try Self.checkKeys(step, required: ["action", "ids"], optional: [], context: stepCtx)
						let ids = try Self.requireOptionalStringArray(step, "ids", context: stepCtx)
						let removed: [TaggedUtterance]
						if let ids {
							let set = Set(ids)
							removed = queue.remove { set.contains($0.id) }
						} else {
							removed = queue.remove()
						}
						outputs.append(.removed(removed.map(\.id)))
					case "state":
						try Self.checkKeys(step, required: ["action"], optional: [], context: stepCtx)
						outputs.append(
							.state(
								isEmpty: queue.isEmpty, isHeldUp: queue.isHeldUp,
								utterances: queue.utterances.map(\.id)))
					default:
						throw SchemaError(description: "\(stepCtx): unknown action '\(action)'")
					}
				}
				let expected = try Self.decodeUnreadOutputs(c.expected, context: ctx)
				#expect(outputs == expected, "\(ctx)")
			case "lastWord":
				try Self.checkKeys(
					c.input, required: ["op", "isTalking", "isBluetooth", "isOnMic"], optional: [], context: ctx)
				let isTalking = try Self.requireBool(c.input, "isTalking", context: ctx)
				let isBluetooth = try Self.requireBool(c.input, "isBluetooth", context: ctx)
				let isOnMic = try Self.requireBool(c.input, "isOnMic", context: ctx)
				let expected = try Self.expectDoubleValue(c.expected, context: ctx)
				let actual = LastWord.tailSeconds(isTalking: isTalking, isBluetooth: isBluetooth, isOnMic: isOnMic)
				#expect(actual == expected, "\(ctx)")
			default:
				throw SchemaError(description: "\(ctx): unknown op '\(op)'")
			}
		}
	}

	// MARK: - 10. trust.json

	private static func decodeRiskyAction(_ raw: String, context: String) throws -> RiskyAction {
		guard let action = RiskyAction(rawValue: raw) else {
			throw SchemaError(description: "\(context): unknown RiskyAction '\(raw)'")
		}
		return action
	}

	private static func decodeTrustLevel(_ raw: String, context: String) throws -> TrustLevel {
		guard let level = TrustLevel(rawValue: raw) else {
			throw SchemaError(description: "\(context): unknown TrustLevel '\(raw)'")
		}
		return level
	}

	private static func decodeDecision(_ raw: Any, context: String) throws -> TrustPolicy.Decision {
		guard let obj = raw as? [String: Any] else {
			throw SchemaError(description: "\(context): expected must be an object")
		}
		let kind = try requireString(obj, "kind", context: context)
		switch kind {
		case "allow":
			try checkKeys(obj, required: ["kind"], optional: [], context: context)
			return .allow
		case "ask":
			try checkKeys(obj, required: ["kind", "action"], optional: [], context: context)
			let actionName = try requireOptionalString(obj, "action", context: context)
			let action = try actionName.map { try decodeRiskyAction($0, context: context) }
			return .ask(action)
		case "deny":
			try checkKeys(obj, required: ["kind", "reason"], optional: [], context: context)
			return .deny(reason: try requireString(obj, "reason", context: context))
		default:
			throw SchemaError(description: "\(context): unknown Decision kind '\(kind)'")
		}
	}

	@Test func trust() throws {
		let fixture = try Self.loadFixture("trust.json")
		for c in fixture.cases {
			let ctx = "\(fixture.file) [\(c.name)]"
			let op = try Self.requireString(c.input, "op", context: ctx)
			switch op {
			case "classify":
				try Self.checkKeys(c.input, required: ["op", "tool", "input"], optional: [], context: ctx)
				let tool = try Self.requireString(c.input, "tool", context: ctx)
				let input = try Self.requireString(c.input, "input", context: ctx)
				let expName = try Self.expectOptionalStringValue(c.expected, context: ctx)
				let expected = try expName.map { try Self.decodeRiskyAction($0, context: ctx) }
				#expect(TrustPolicy.classify(tool: tool, input: input) == expected, "\(ctx)")
			case "isReadOnlyCommand":
				try Self.checkKeys(c.input, required: ["op", "command"], optional: [], context: ctx)
				let command = try Self.requireString(c.input, "command", context: ctx)
				let expected = try Self.expectBoolValue(c.expected, context: ctx)
				#expect(TrustPolicy.isReadOnlyCommand(command) == expected, "\(ctx)")
			case "decide":
				try Self.checkKeys(c.input, required: ["op", "tool", "input", "settings"], optional: [], context: ctx)
				let tool = try Self.requireString(c.input, "tool", context: ctx)
				let input = try Self.requireString(c.input, "input", context: ctx)
				let rawSettings = try Self.requireObject(c.input, "settings", context: ctx)
				try Self.checkKeys(
					rawSettings, required: ["level", "alwaysAsk", "custom"], optional: [], context: "\(ctx) settings")
				var settings = TrustSettings()
				settings.level = try Self.decodeTrustLevel(
					try Self.requireString(rawSettings, "level", context: ctx), context: ctx)
				settings.alwaysAsk = try Self.requireStringArray(rawSettings, "alwaysAsk", context: ctx).map {
					try Self.decodeRiskyAction($0, context: ctx)
				}
				settings.custom = try Self.requireStringArray(rawSettings, "custom", context: ctx)
				let expected = try Self.decodeDecision(c.expected, context: ctx)
				#expect(TrustPolicy.decide(tool: tool, input: input, settings: settings) == expected, "\(ctx)")
			case "decodeSettings":
				try Self.checkKeys(c.input, required: ["op", "json"], optional: [], context: ctx)
				let json = try Self.requireString(c.input, "json", context: ctx)
				let actual = try JSONDecoder().decode(TrustSettings.self, from: Data(json.utf8))
				guard let exp = c.expected as? [String: Any] else {
					throw SchemaError(description: "\(ctx): expected must be an object")
				}
				try Self.checkKeys(
					exp,
					required: ["level", "alwaysAsk", "custom", "isAnswerByVoiceEnabled", "neverLookAt"],
					optional: [], context: ctx)
				var expected = TrustSettings()
				expected.level = try Self.decodeTrustLevel(
					try Self.requireString(exp, "level", context: ctx), context: ctx)
				expected.alwaysAsk = try Self.requireStringArray(exp, "alwaysAsk", context: ctx).map {
					try Self.decodeRiskyAction($0, context: ctx)
				}
				expected.custom = try Self.requireStringArray(exp, "custom", context: ctx)
				expected.isAnswerByVoiceEnabled = try Self.requireBool(exp, "isAnswerByVoiceEnabled", context: ctx)
				expected.neverLookAt = try Self.requireStringArray(exp, "neverLookAt", context: ctx)
				#expect(actual == expected, "\(ctx)")
			default:
				throw SchemaError(description: "\(ctx): unknown op '\(op)'")
			}
		}
	}
}
