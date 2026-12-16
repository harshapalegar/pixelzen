import Foundation
import Testing

@testable import PixelZen

@Suite struct MCPConfigTests {
	@Test func splitsCommandLinesLikeAShell() throws {
		#expect(try MCPConfig.splitCommand(line: "npx -y @scope/server") == ["npx", "-y", "@scope/server"])
		#expect(
			try MCPConfig.splitCommand(line: #"uvx mcp-server --root "/Users/me/My Docs" --name='a b'"#)
				== ["uvx", "mcp-server", "--root", "/Users/me/My Docs", "--name=a b"])
		#expect(
			try MCPConfig.splitCommand(line: #"node /path/with\ space/index.js """#) == [
				"node", "/path/with space/index.js", "",
			])
		#expect(try MCPConfig.splitCommand(line: "   ") == [])
		#expect(throws: MCPConfig.ConfigError.self) { try MCPConfig.splitCommand(line: #"npx "unclosed"#) }
	}

	@Test func parsesEnvironmentAndHeaderLines() throws {
		#expect(
			try MCPConfig.parsePairs(text: "TOKEN=abc=def\n\n# comment\n KEY = value ", separator: "=")
				== ["TOKEN": "abc=def", "KEY": "value"])
		#expect(
			try MCPConfig.parsePairs(text: "Authorization: Bearer x:y", separator: ":")
				== ["Authorization": "Bearer x:y"])
		#expect(throws: MCPConfig.ConfigError.self) { try MCPConfig.parsePairs(text: "NOEQUALS", separator: "=") }
	}

	@Test func buildsServersFromTheForm() throws {
		let local = try MCPConfig.server(kind: .command, commandLine: "npx -y pkg", url: "", pairs: "A=1")
		#expect(local["command"] as? String == "npx")
		#expect(local["args"] as? [String] == ["-y", "pkg"])
		#expect(local["env"] as? [String: String] == ["A": "1"])
		let remote = try MCPConfig.server(kind: .sse, commandLine: "", url: " https://x.dev/sse ", pairs: "")
		#expect(remote["type"] as? String == "sse")
		#expect(remote["url"] as? String == "https://x.dev/sse")
		#expect(remote["headers"] == nil)
	}

	@Test func importsAWholeConfig() throws {
		let servers = try MCPConfig.servers(
			pasted:
				#"{"mcpServers": {"fs": {"command": "npx", "args": ["x"]}, "web": {"type": "http", "url": "https://a.b/mcp"}}}"#,
			name: "")
		#expect(Set(servers.keys) == ["fs", "web"])
	}

	@Test func importsAMapOfServersAndASingleNamedServer() throws {
		#expect(try MCPConfig.servers(pasted: #"{"gh": {"command": "gh-mcp"}}"#, name: "").keys.sorted() == ["gh"])
		#expect(
			try MCPConfig.servers(pasted: #"{"url": "https://a.b/mcp"}"#, name: "remote").keys.sorted() == ["remote"])
		#expect(throws: MCPConfig.ConfigError.self) { try MCPConfig.servers(pasted: #"{"command": "x"}"#, name: "") }
	}

	@Test(arguments: [
		#"not json"#, #"[1, 2]"#, #"{"zen": {"command": "x"}}"#, #"{"bad name": {"command": "x"}}"#,
		#"{"x": {"url": "ftp://nope"}}"#, #"{"x": {"args": ["no command"]}}"#, #"{"x": "string"}"#, "",
	])
	func rejectsBadConfigs(text: String) {
		#expect(throws: MCPConfig.ConfigError.self) { try MCPConfig.servers(pasted: text, name: "") }
	}
}

@Suite struct MCPFileTests {
	private func servers(_ data: Data) throws -> [String: Any] {
		let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
		return try #require(object["mcpServers"] as? [String: Any])
	}

	@Test func keepsEverythingElseInTheFile() throws {
		let file = Data(
			#"{"mcpServers": {"gh": {"command": "gh-mcp", "env": {"TOKEN": "t"}, "timeout": 5}}, "other": [1]}"#.utf8)
		let changed = try MCPConfig.changed(data: file) { $0["web"] = ["url": "https://a.b/mcp"] }
		#expect(Set(try servers(changed).keys) == ["gh", "web"])
		let gh = try #require(try servers(changed)["gh"] as? [String: Any])
		#expect(gh["timeout"] as? Int == 5 && (gh["env"] as? [String: String]) == ["TOKEN": "t"])
		let object = try #require(try JSONSerialization.jsonObject(with: changed) as? [String: Any])
		#expect(object["other"] as? [Int] == [1])
	}

	@Test(arguments: [nil, "", " \n\t", "{}", #"{"other": 1}"#]) func startsAFileThatHasNoServers(text: String?) throws
	{
		let changed = try MCPConfig.changed(data: text.map { Data($0.utf8) }) { $0["web"] = ["url": "https://a.b/mcp"] }
		#expect(Set(try servers(changed).keys) == ["web"])
	}

	/// Written over, the servers in it (and their tokens) were gone.
	@Test(arguments: [
		#"{"mcpServers": {"gh": {"command": "gh-mcp" "args": []}}}"#, "// my servers\n{\"mcpServers\": {}}",
		#"{"mcpServers": {"gh": {"command": "gh-mcp"}}"#, "[]", #"{"mcpServers": []}"#, #"{"mcpServers": "x"}"#,
	]) func leavesAFileItCannotReadAlone(text: String) {
		var isChanged = false
		#expect(throws: MCPConfig.ConfigError.self) {
			try MCPConfig.changed(data: Data(text.utf8)) { _ in isChanged = true }
		}
		#expect(!isChanged)
	}

	/// Foundation reads one comma too many (the brain doesn't): the change repairs it.
	@Test func repairsACommaTooMany() throws {
		let file = Data(#"{"mcpServers": {"gh": {"command": "gh-mcp"},}}"#.utf8)
		let changed = try MCPConfig.changed(data: file) { $0["web"] = ["url": "https://a.b/mcp"] }
		#expect(Set(try servers(changed).keys) == ["gh", "web"])
	}

	@Test func takesEnvironmentLinesAsTheyAreInAShell() throws {
		#expect(
			try MCPConfig.parsePairs(
				text: "export TOKEN=\"ghp_x\"\nNAME='a b'\nJSON={\"a\":\"b\"}\nQUOTE=\"\nEMPTY=\"\"", separator: "=")
				== ["TOKEN": "ghp_x", "NAME": "a b", "JSON": #"{"a":"b"}"#, "QUOTE": "\"", "EMPTY": ""])
		// A header's value is what it is.
		#expect(try MCPConfig.parsePairs(text: "X-Tag: \"a\"", separator: ":") == ["X-Tag": "\"a\""])
	}
}
