// Standalone, Command-Line-Tools-runnable verification of Pixel Zen's pure logic.
// The XCTest target (Tests/PixelZenTests) is the canonical suite for Xcode/CI;
// this script provides equivalent checks where XCTest.framework is unavailable.
//
// Run via Scripts/run-checks.sh (compiles this with the needed source files).

import CoreGraphics
import Foundation

var failures = 0
func check(_ condition: Bool, _ message: String) {
	if condition {
		print("  ✓ \(message)")
	} else {
		print("  ✘ \(message)")
		failures += 1
	}
}

print("Model Codable round-trip")
do {
	let session = Session(
		name: "Design Sprint",
		apps: [
			SessionApp(bundleID: "com.figma.Desktop", localizedName: "Figma", executableURL: "/Applications/Figma.app"),
			SessionApp(
				bundleID: "com.apple.Safari",
				localizedName: "Safari",
				executableURL: "/Applications/Safari.app",
				windowFrames: [
					WindowFrame(
						displayID: 1,
						globalFrame: FrameRect(x: 0, y: 0, width: 1440, height: 900),
						relativeFrame: FrameRect(x: 0, y: 0, width: 0.5, height: 0.5)
					)
				]
			),
		],
		displayConfiguration: DisplayConfiguration(displays: [
			DisplayInfo(id: 1, frame: FrameRect(x: 0, y: 0, width: 1920, height: 1080), isMain: true)
		]),
		createdAt: Date(timeIntervalSince1970: 1_700_000_000),
		updatedAt: Date(timeIntervalSince1970: 1_700_000_500),
		schedule: Schedule(isEnabled: true, daysOfWeek: [2, 4], hour: 9, minute: 30),
		rules: WorkspaceRules(
			clearAction: .hide,
			restoreFullscreen: true,
			autoRestoreSeconds: 900,
			outsiderBehavior: .hide,
			preserveIgnoredApps: true,
			minimizeExtraWindows: true,
			targetDisplayConfigurationID: nil,
			spaceProfileMode: .currentDesktop,
			activationOrder: .savedOrder
		)
	)
	let encoder = JSONEncoder()
	encoder.dateEncodingStrategy = .iso8601
	let decoder = JSONDecoder()
	decoder.dateDecodingStrategy = .iso8601
	let decoded = try decoder.decode(Session.self, from: encoder.encode(session))
	check(decoded == session, "Session encodes and decodes losslessly")
} catch {
	check(false, "Session round-trip threw: \(error)")
}
do {
	let legacyApp = try JSONDecoder().decode(
		SessionApp.self,
		from: Data(
			"""
			{
			  "id": "00000000-0000-0000-0000-000000000002",
			  "bundleID": "com.example.Legacy",
			  "localizedName": "Legacy",
			  "executableURL": "/Applications/Legacy.app",
			  "windowFrames": []
			}
			""".utf8))
	check(legacyApp.wasFullscreen == false, "legacy session apps default fullscreen state to false")
	check(legacyApp.isMenuBarApplication == false, "legacy session apps default menu-bar state to false")
} catch {
	check(false, "legacy SessionApp decode threw: \(error)")
}
let partialHide = WorkspaceHideResult(appStatuses: [
	WorkspaceAppHideStatus(bundleID: "com.example.hidden", localizedName: "Hidden", outcome: .hidden),
	WorkspaceAppHideStatus(bundleID: "com.example.failed", localizedName: "Failed", outcome: .failed),
])
check(partialHide.hiddenCount == 1, "hide result counts hidden apps")
check(partialHide.failedCount == 1, "hide result counts failed apps")
check(partialHide.summaryMessage == "1 app hidden, 1 need attention.", "partial hide result summarizes failures")

print("FrameRect bridging")
let rect = FrameRect(x: 10, y: 20, width: 30, height: 40)
check(FrameRect(rect.cgRect) == rect, "FrameRect <-> CGRect is stable")

print("Display matching")
let savedDisplays = DisplayConfiguration(displays: [
	DisplayInfo(id: 1, frame: FrameRect(x: 0, y: 0, width: 1920, height: 1080), isMain: true)
])
let sameDisplays = DisplayConfiguration(displays: [
	DisplayInfo(id: 1, frame: FrameRect(x: 0, y: 0, width: 1920, height: 1080), isMain: true)
])
let changedDisplays = DisplayConfiguration(displays: [
	DisplayInfo(id: 1, frame: FrameRect(x: 1920, y: 0, width: 1280, height: 720), isMain: true)
])
let savedWindowFrame = WindowFrame(
	displayID: 1,
	globalFrame: FrameRect(x: 100, y: 120, width: 800, height: 500),
	relativeFrame: FrameRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25)
)
let unchangedTarget = DisplayMatcher.targetFrame(
	for: savedWindowFrame,
	savedConfiguration: savedDisplays,
	currentConfiguration: sameDisplays
)
check(FrameRect(unchangedTarget) == savedWindowFrame.globalFrame, "unchanged display restore uses exact global frame")
let changedTarget = DisplayMatcher.targetFrame(
	for: savedWindowFrame,
	savedConfiguration: savedDisplays,
	currentConfiguration: changedDisplays
)
check(
	FrameRect(changedTarget) == FrameRect(x: 2240, y: 360, width: 640, height: 180),
	"changed display restore uses relative frame")
check(DisplayMatcher.configurationsMatch(savedDisplays, sameDisplays), "matching display configurations are detected")
check(
	!DisplayMatcher.configurationsMatch(savedDisplays, changedDisplays), "changed display configurations are detected")

print("App config validation")
check(AppConfig.isUsable("real-value"), "real config values are accepted")
check(AppConfig.isUsable("YOUR-WORKER-URL") == false, "YOUR-* placeholders are rejected")
check(AppConfig.isUsable("   ") == false, "blank config values are rejected")
check(AppConfig.marketingSiteURL.absoluteString == "https://pixelzen.app", "marketing URL defaults to production site")

await MainActor.run {
	print("Ignore list")
	let suite = "PixelZenChecks.\(UUID().uuidString)"
	let defaults = UserDefaults(suiteName: suite)!
	defaults.removePersistentDomain(forName: suite)
	let ignore = IgnoreListManager(defaults: defaults)
	let baseline = ignore.entries.count
	ignore.add(bundleID: "com.example.app", localizedName: "Example")
	check(ignore.isIgnored(bundleID: "com.example.app"), "added entry is ignored")
	check(ignore.entries.count == baseline + 1, "entry count increments")
	ignore.add(bundleID: "com.example.app", localizedName: "Example")
	check(ignore.entries.count == baseline + 1, "duplicate add is a no-op")
	let again = IgnoreListManager(defaults: defaults)
	check(again.isIgnored(bundleID: "com.example.app"), "ignore list persists")

	print("Global shortcuts")
	let defaultSave = GlobalShortcut.default(for: .saveWorkspace)
	let defaultHide = GlobalShortcut.default(for: .hideWorkspace)
	let defaultRestore = GlobalShortcut.default(for: .restoreWorkspace)
	let defaultQuickSwitcher = GlobalShortcut.default(for: .quickSwitcher)
	check(defaultSave.displayString == "⌥⌘S", "save shortcut default is Option-Command-S")
	check(defaultHide.displayString == "⌃⌥⌘H", "hide shortcut default is Control-Option-Command-H")
	check(defaultRestore.displayString == "⌥⌘R", "restore shortcut default is Option-Command-R")
	check(defaultQuickSwitcher.displayString == "⌥⌘K", "quick switcher shortcut default is Option-Command-K")
	if let encoded = try? JSONEncoder().encode(defaultHide),
		let decoded = try? JSONDecoder().decode(GlobalShortcut.self, from: encoded)
	{
		check(decoded == defaultHide, "global shortcut serializes losslessly")
	} else {
		check(false, "global shortcut serialization failed")
	}

	print("Workspace click mode")
	let oldClickMode = UserDefaults.standard.object(forKey: WorkspacePreferences.workspaceClickModeKey)
	UserDefaults.standard.removeObject(forKey: WorkspacePreferences.workspaceClickModeKey)
	check(WorkspacePreferences.workspaceClickMode == .temporaryHide, "workspace click mode defaults to temporary hide")
	WorkspacePreferences.workspaceClickMode = .temporaryHide
	check(WorkspacePreferences.workspaceClickMode == .temporaryHide, "workspace click mode persists temporary hide")
	if let oldClickMode {
		UserDefaults.standard.set(oldClickMode, forKey: WorkspacePreferences.workspaceClickModeKey)
	} else {
		UserDefaults.standard.removeObject(forKey: WorkspacePreferences.workspaceClickModeKey)
	}
}

print("File storage")
do {
	let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString, isDirectory: true)
	let storage = FileStorageService(directory: dir)
	try storage.save([Session(name: "A"), Session(name: "B")], as: "sessions")
	let loaded = storage.load([Session].self, from: "sessions")
	check(loaded?.map(\.name) == ["A", "B"], "sessions persist to disk and reload")
} catch {
	check(false, "File storage threw: \(error)")
}

print("Session sync merge")
do {
	let id = UUID()
	let olderLocal = Session(
		id: id,
		name: "Local Old",
		updatedAt: Date(timeIntervalSince1970: 100)
	)
	let newerRemote = Session(
		id: id,
		name: "Remote New",
		updatedAt: Date(timeIntervalSince1970: 200)
	)
	let addedRemote = Session(
		id: UUID(),
		name: "Remote Added",
		updatedAt: Date(timeIntervalSince1970: 150)
	)
	let merge = SessionMergePolicy.merge(local: [olderLocal], remote: [newerRemote, addedRemote])
	check(merge.changedCount == 2, "remote sessions add and replace by updated date")
	check(merge.sessions.map(\.name) == ["Remote New", "Remote Added"], "merged sessions sort by latest update")

	let newerLocal = Session(
		id: id,
		name: "Local Newer",
		updatedAt: Date(timeIntervalSince1970: 300)
	)
	let staleRemote = Session(
		id: id,
		name: "Remote Stale",
		updatedAt: Date(timeIntervalSince1970: 250)
	)
	let staleMerge = SessionMergePolicy.merge(local: [newerLocal], remote: [staleRemote])
	check(staleMerge.changedCount == 0, "stale remote sessions do not overwrite newer local sessions")
	check(staleMerge.sessions.first?.name == "Local Newer", "newer local session is preserved")
}

print("Window readiness judge")
check(
	WindowReadinessJudge.verdict(
		WindowReadinessObservation(observedCount: 2, expectedCount: 2, elapsed: 0.2, timeSinceLastGrowth: 0),
		timeout: 4
	) == .proceed,
	"expected window count proceeds immediately"
)
check(
	WindowReadinessJudge.verdict(
		WindowReadinessObservation(observedCount: 1, expectedCount: 3, elapsed: 0.2, timeSinceLastGrowth: 0.1),
		timeout: 4
	) == .keepWaiting,
	"keeps waiting for more windows while progress is fresh"
)
check(
	WindowReadinessJudge.verdict(
		WindowReadinessObservation(observedCount: 1, expectedCount: 3, elapsed: 2, timeSinceLastGrowth: 1),
		timeout: 4
	) == .proceed,
	"stalls out via no-progress grace instead of waiting the full timeout"
)
check(
	WindowReadinessJudge.verdict(
		WindowReadinessObservation(observedCount: 0, expectedCount: 1, elapsed: 4, timeSinceLastGrowth: 4),
		timeout: 4
	) == .proceed,
	"overall timeout always resolves the wait"
)

print("Recurring schedules")
let weekdaySchedule = Schedule(isEnabled: true, daysOfWeek: [2, 4], hour: 9, minute: 30)
check(weekdaySchedule.matches(weekday: 2, hour: 9, minute: 30), "schedule matches enabled selected weekday and time")
check(!weekdaySchedule.matches(weekday: 3, hour: 9, minute: 30), "schedule rejects unselected weekday")
check(!weekdaySchedule.matches(weekday: 2, hour: 10, minute: 30), "schedule rejects wrong time")
let dailySchedule = Schedule(isEnabled: true, daysOfWeek: [], hour: 9, minute: 30)
check(dailySchedule.matches(weekday: 7, hour: 9, minute: 30), "empty schedule day set means every day")

print("")
if failures == 0 {
	print("All checks passed.")
	exit(0)
} else {
	print("\(failures) check(s) failed.")
	exit(1)
}
