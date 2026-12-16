import Foundation
import Testing

@testable import PixelZen

/// The window a sign-in or an installer runs in: whether it worked is what it says, and what Zen goes on from.
@Suite struct TerminalTests {
	private func run(_ command: String) throws -> (output: String, isMarked: Bool) {
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zen-terminal \(UUID().uuidString)")
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: folder) }
		let marker = folder.appendingPathComponent("sign-in.done")
		let script = folder.appendingPathComponent("script.command")
		try Terminal.script(command: command, marker: marker).write(to: script, atomically: true, encoding: .utf8)
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/bin/zsh")
		process.arguments = ["-f", script.path]  // without your own zsh setup
		process.environment = ["PATH": "/usr/bin:/bin", "TERM": "dumb"]
		let output = Pipe()
		process.standardOutput = output
		process.standardError = output
		try process.run()
		let data = output.fileHandleForReading.readDataToEndOfFile()
		process.waitUntilExit()
		return (String(decoding: data, as: UTF8.self), FileManager.default.fileExists(atPath: marker.path))
	}

	@Test func saysDoneOnlyWhenItWorked() throws {
		let worked = try run("echo signed in")
		#expect(worked.output.contains("signed in") && worked.output.contains("Done."))
		#expect(worked.isMarked)
	}

	@Test func saysSoWhenItDidNot() throws {
		let failed = try run("echo 'no such account' && false")
		#expect(failed.output.contains("no such account") && failed.output.contains("That didn't work."))
		#expect(!failed.output.contains("Done.") && !failed.isMarked)
	}

	@Test func theCommandItselfIsShownNotRunTwice() throws {
		let shown = try run("echo `printf hi`")
		#expect(shown.output.contains("running `echo 'printf hi'`"))
		#expect(shown.output.contains("\nhi\n"))
	}
}
