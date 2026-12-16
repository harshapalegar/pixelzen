import AppKit
import SwiftUI

/// macOS permissions in Claude-calm monochrome (Settings → Privacy).
struct PermissionsSection: View {
	@ObservedObject var model: SettingsModel

	static let needed: [MacPermission] = [.microphone, .accessibility]
	static let optional: [MacPermission] = [.screenRecording, .folders, .systemAudio, .fullDiskAccess]

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			SettingsGroup(title: "Required Permissions", icon: "checkmark.shield") {
				ForEach(Self.needed) { permission in row(permission: permission) }
			}
			SettingsGroup(
				title: "Optional Permissions", icon: "plus.circle",
				footer: "Zen works without these and asks only when needed · manage anytime in System Settings."
			) {
				ForEach(Self.optional) { permission in row(permission: permission) }
			}
		}
		.onAppear { model.refreshPermissions() }
		.onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
			model.refreshPermissions()
		}
		.animation(.easeOut(duration: 0.2), value: model.permissions)
	}

	private func row(permission: MacPermission) -> some View {
		SettingsRow(permission.title, icon: permission.icon, help: permission.purpose) {
			PermissionControl(model: model, permission: permission)
		}
	}
}

struct PermissionControl: View {
	@ObservedObject var model: SettingsModel
	let permission: MacPermission

	var body: some View {
		if model.permissions.isGranted(permission: permission) {
			StatusPill(text: "Allowed", symbol: "checkmark", tone: .ready)
		} else {
			let isWaiting = model.askedPermission == permission
			IconActionButton(
				symbol: isWaiting ? "clock" : "lock.open",
				title: isWaiting ? "Waiting" : "Allow",
				isProminent: !isWaiting,
				tint: isWaiting ? ZenColor.amber : nil,
				help: permission.purpose,
				isSpinning: isWaiting
			) { model.ask(permission: permission) }
		}
	}
}

struct PermissionsBanner: View {
	@ObservedObject var model: SettingsModel

	var body: some View {
		let missing = PermissionsSection.needed.filter { !model.permissions.isGranted(permission: $0) }
		if let next = missing.first {
			let isWaiting = model.askedPermission == next
			HStack(alignment: .center, spacing: 14) {
				IconBadge(symbol: next.icon, size: 36, isActive: true)
				VStack(alignment: .leading, spacing: 3) {
					PixelText(
						missing.count == 1 ? "1 permission needed" : "\(missing.count) permissions needed", size: 19,
						color: ZenColor.dial)
					Text(
						isWaiting
							? "Enable PixelZen in System Settings, then return here."
							: "Next: \(next.title) — \(next.purpose.prefix(1).lowercased() + next.purpose.dropFirst())."
					)
					.font(UI.caption).foregroundStyle(ZenColor.muted).fixedSize(horizontal: false, vertical: true)
				}
				Spacer(minLength: 8)
				IconActionButton(
					symbol: "lock.open", title: isWaiting ? "Waiting" : "Allow", isProminent: true,
					isSpinning: isWaiting
				) { model.ask(permission: next) }
			}
			.padding(14)
			.background(UI.surfaceElevated, in: RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous))
			.overlay(
				RoundedRectangle(cornerRadius: UI.cardRadius, style: .continuous)
					.strokeBorder(ZenColor.amber.opacity(0.42), lineWidth: 1)
			)
			.transition(.opacity)
		}
	}
}
