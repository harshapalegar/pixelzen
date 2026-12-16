#!/bin/zsh
# Verify the shared pane routes against live AX titles on this Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
probe_dir=$(mktemp -d "${TMPDIR:-/tmp}/pixelzen-settings.XXXXXX")
trap 'rm -rf "$probe_dir"' EXIT
cat > "$probe_dir/main.swift" <<'SWIFT'
import AppKit
import ApplicationServices

setlinebuf(stdout)

func isLocked() -> Bool {
	let session = CGSessionCopyCurrentDictionary() as? [String: Any]
	return session?["CGSSessionScreenIsLocked"] as? Bool == true
}

enum ProbeStopped: Error { case screenLocked }

guard AXIsProcessTrusted() else {
	print("FAIL: Accessibility permission is needed to read System Settings window titles.")
	exit(1)
}

guard !isLocked() else {
	print("STOP: Unlock the Mac before checking System Settings pane routes.")
	exit(2)
}

func probe() -> Int32 {
	defer {
		NSRunningApplication.runningApplications(withBundleIdentifier: SettingsPaneNavigation.bundleID)
			.forEach { _ = $0.terminate() }
	}
	var direct = 0
	var fallback = 0
	var failures = 0
	let version = ProcessInfo.processInfo.operatingSystemVersionString
	print("System Settings panes on \(version)")
	for pane in SettingsPane.all {
		let open = Process()
		open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
		open.arguments = [pane.url.absoluteString]
		var didOpen = false
		var title = ""
		let deadline = ProcessInfo.processInfo.systemUptime + 3
		do {
			try open.run()
			open.waitUntilExit()
			while open.terminationStatus == 0, ProcessInfo.processInfo.systemUptime < deadline {
				guard !isLocked() else { throw ProbeStopped.screenLocked }
				if let (_, window) = SettingsPaneNavigation.window() {
					title = SettingsPaneNavigation.title(of: window)
					if SettingsPaneNavigation.matches(pane, window: window) {
						didOpen = true
						break
					}
				}
				Thread.sleep(forTimeInterval: 0.075)
			}
		} catch ProbeStopped.screenLocked {
			print("STOP: The Mac locked while checking \(pane.name).")
			return 2
		} catch {
			print("FAIL opening \(pane.name): \(error.localizedDescription)")
		}
		if didOpen {
			let observed = title.isEmpty ? "General content heading; empty AXTitle" : title
			print("OK \(pane.name) — \(observed)")
			direct += 1
		} else {
			print("FAIL URL \(pane.name) — AXTitle was \(String(reflecting: title)) — \(pane.url)")
			NSWorkspace.shared.open(SettingsPaneNavigation.appURL)
			do {
				let found = try SettingsPaneNavigation.search(pane, until: ProcessInfo.processInfo.systemUptime + 1.5) {
					guard !isLocked() else { throw ProbeStopped.screenLocked }
				}
				if let (_, window) = found {
					print("OK search \(pane.name) — \(SettingsPaneNavigation.title(of: window))")
					fallback += 1
				} else {
					print("FAIL search \(pane.name)")
					failures += 1
				}
			} catch {
				print("STOP: The Mac locked while searching for \(pane.name).")
				return 2
			}
		}
	}
	print("\(direct) direct, \(fallback) via search, \(failures) failed")
	return failures == 0 ? 0 : 1
}

exit(probe())
SWIFT
swiftc src/swift/guide/settings-panes.swift "$probe_dir/main.swift" -o "$probe_dir/probe"
"$probe_dir/probe"
