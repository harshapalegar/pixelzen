import Foundation
import Testing

@testable import PixelZen

/// ~/.pixelzen was made with the default mode (0755): any other account on the Mac could read zen.log (every request,
/// word for word), the conversations and the memory. These use a folder of their own, never the real one.
@Suite struct PrivateFolderTests {
	private func mode(_ url: URL) throws -> Int {
		let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
		return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
	}

	private func scratch() throws -> URL {
		let url = FileManager.default.temporaryDirectory.appendingPathComponent("zen-private-\(UUID().uuidString)")
		try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
		return url
	}

	@Test func aNewFolderIsTheUsersAlone() throws {
		let root = try scratch()
		defer { try? FileManager.default.removeItem(at: root) }
		let folder = root.appendingPathComponent(".pixelzen")
		#expect(PrivateFolder.prepare(folder))
		#expect(try mode(folder) == 0o700)
	}

	@Test func anOpenFolderFromAnOlderBuildIsClosedAndKeepsItsFiles() throws {
		let root = try scratch()
		defer { try? FileManager.default.removeItem(at: root) }
		let folder = root.appendingPathComponent(".pixelzen")
		try FileManager.default.createDirectory(
			at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
		let log = folder.appendingPathComponent("zen.log")
		try Data("heard [manual]: call mom\n".utf8).write(to: log)
		#expect(try mode(folder) == 0o755)
		#expect(PrivateFolder.prepare(folder))
		#expect(try mode(folder) == 0o700)
		#expect(try String(contentsOf: log, encoding: .utf8) == "heard [manual]: call mom\n")
	}

	@Test func aSymlinkedFolderIsClosedWhereItReallyIs() throws {
		let root = try scratch()
		defer { try? FileManager.default.removeItem(at: root) }
		let real = root.appendingPathComponent("elsewhere")
		try FileManager.default.createDirectory(
			at: real, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
		let link = root.appendingPathComponent(".pixelzen")
		try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
		#expect(PrivateFolder.prepare(link))
		#expect(try mode(real) == 0o700)
	}
}
