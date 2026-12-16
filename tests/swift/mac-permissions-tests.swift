import Foundation
import Testing

@testable import PixelZen

@Suite struct MacPermissionTests {
	@Test func preflightCodesMeanGrantedDeniedOrNotAskedYet() {
		#expect(TCCPreflight.status(code: 0) == .granted)
		#expect(TCCPreflight.status(code: 1) == .denied)
		#expect(TCCPreflight.status(code: 2) == .unknown)
		#expect(TCCPreflight.status(code: -1) == .unknown)
	}

	/// The folders are checked through it: without it, Zen would fall back to guessing.
	@Test func thisMacOSHasThePreflight() {
		#expect(TCCPreflight.status(service: "kTCCServiceSystemPolicyDesktopFolder") != nil)
	}

	@Test func foldersAreGrantedOnlyWhenAllThreeAre() {
		let all: [TCCPreflight.Status?] = [.granted, .granted, .granted]
		#expect(MacPermission.areFoldersGranted(statuses: all, hasAsked: false, hasFullDiskAccess: { false }))
		// Not asked yet (after a reset, or never): not granted, and nothing reads a folder to find out.
		let notAsked: [TCCPreflight.Status?] = [.granted, .unknown, .granted]
		#expect(!MacPermission.areFoldersGranted(statuses: notAsked, hasAsked: true, hasFullDiskAccess: { false }))
		let denied: [TCCPreflight.Status?] = [.granted, .granted, .denied]
		#expect(!MacPermission.areFoldersGranted(statuses: denied, hasAsked: true, hasFullDiskAccess: { false }))
	}

	@Test func fullDiskAccessCoversTheFolders() {
		let notAsked: [TCCPreflight.Status?] = [.unknown, .unknown, .unknown]
		#expect(MacPermission.areFoldersGranted(statuses: notAsked, hasAsked: false, hasFullDiskAccess: { true }))
	}

	@Test func atLaunchZenAsksForAccessibilityFirstThenTheMic() {
		#expect(PermissionStatus(granted: [.microphone, .screenRecording]).missingAtLaunch == .accessibility)
		#expect(PermissionStatus(granted: []).missingAtLaunch == .accessibility)
		#expect(PermissionStatus(granted: [.accessibility]).missingAtLaunch == .microphone)
		// The others are asked for when a request needs them.
		#expect(PermissionStatus(granted: [.accessibility, .microphone]).missingAtLaunch == nil)
	}

	@Test func withoutThePreflightHavingAskedCounts() {
		let missing: [TCCPreflight.Status?] = [nil, nil, nil]
		#expect(MacPermission.areFoldersGranted(statuses: missing, hasAsked: true, hasFullDiskAccess: { false }))
		#expect(!MacPermission.areFoldersGranted(statuses: missing, hasAsked: false, hasFullDiskAccess: { false }))
	}
}
