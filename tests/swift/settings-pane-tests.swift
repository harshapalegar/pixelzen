import Foundation
import Testing

@testable import PixelZen

@Suite struct SettingsPaneTests {
	@Test func allPanesHaveUniqueNamesAndURLs() {
		#expect(SettingsPane.all.count == 28)
		#expect(Set(SettingsPane.all.map(\.name)).count == SettingsPane.all.count)
		#expect(Set(SettingsPane.all.map(\.url)).count == SettingsPane.all.count)
		for pane in SettingsPane.all {
			#expect(pane.url.scheme == "x-apple.systempreferences")
			#expect(!pane.url.absoluteString.hasSuffix(":"))
			#expect(SettingsPane.lookup(pane.name) == pane)
		}
	}

	@Test(arguments: [
		("wifi", "Wi-Fi"), ("wi-fi", "Wi-Fi"), ("Wi‑Fi", "Wi-Fi"), ("filevault", "FileVault"),
		("night shift", "Displays"), ("Control Center", "Control Centre"), ("Printers & Scanners", "Printers"),
		("About", "General"), ("About This Mac", "General"), ("Software Update", "General"), ("Storage", "General"),
		("General > About", "General"), ("Privacy & Security > FileVault", "FileVault"),
		("System Settings → Wallpaper", "Wallpaper"), ("Wallpaper settings", "Wallpaper"),
		("Display settings", "Displays"), ("Default web browser", "Desktop & Dock"),
		("Desktop & Dock > Default web browser", "Desktop & Dock"), ("Privacy", "Privacy & Security"),
	])
	func spokenNames(_ spoken: String, _ pane: String) {
		#expect(SettingsPane.lookup(spoken)?.name == pane)
	}

	@Test func titleVerificationHandlesRenamesAndRequiresTheFileVaultAnchor() throws {
		#expect(try #require(SettingsPane.lookup("battery")).matches(windowTitle: "Battery – Battery Level: 50%"))
		#expect(try #require(SettingsPane.lookup("siri")).matches(windowTitle: "Apple Intelligence & Siri"))
		let fileVault = try #require(SettingsPane.lookup("filevault"))
		#expect(fileVault.url.query == "FileVault")
		#expect(!fileVault.matches(windowTitle: "Privacy & Security"))
		#expect(SettingsPane.lookup("unknown pane") == nil)
		#expect(SettingsPane.lookup("System Settings") == nil)
	}

	@Test func theToolOpensPanesInEveryTrustLevelWithoutApproval() throws {
		let data = Data(#"{"name":"open_settings_pane","pane":"FileVault"}"#.utf8)
		let action = try JSONDecoder().decode(ControlAction.self, from: data)
		#expect(action.name == .openSettingsPane && action.pane == "FileVault")
		#expect(action.name.isLook && !action.name.isAct && !action.name.sendsEvents)
		for level in TrustLevel.allCases {
			var settings = TrustSettings()
			settings.level = level
			settings.custom = ["FileVault"]
			#expect(
				TrustPolicy.decide(
					tool: "mcp__zen__open_settings_pane", input: #"{"pane":"FileVault"}"#, settings: settings) == .allow
			)
		}
	}
}
