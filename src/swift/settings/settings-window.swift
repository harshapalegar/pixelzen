import AVFoundation
import AppKit
import ApplicationServices
import ServiceManagement
import SwiftUI

// MARK: - Settings, inside the Zen window

/// Claude-inspired calm monochrome Settings inside the Zen window, preserving PixelZen's pixel display typography.
struct SettingsDetail: View {
	@ObservedObject var model: SettingsModel
	let pane: Pane
	@State private var isShowingSaved = false
	@State private var hideSavedWork: DispatchWorkItem?

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 18) {
				header
				Group {
					switch pane {
					case .general: GeneralPane(model: model)
					case .dictation: DictationPane(model: model)
					case .voice: VoicePane(model: model)
					case .ai: AIPane(model: model)
					case .keyboard: KeyboardPane(model: model)
					case .privacy: PrivacyPane(model: model)
					case .memory: MemoryPane(model: model)
					case .account: AccountPane(model: model)
					}
				}
				.id(pane)
				.transition(.opacity)
			}
			.frame(maxWidth: 720, alignment: .leading)
			.padding(.horizontal, 34).padding(.top, 42).padding(.bottom, 28)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		.scrollIndicators(.never)
		.id(pane)
		.onAppear { model.refreshPermissions() }
		.onChange(of: model.savedAt) { _ in flashSaved() }
	}

	private var header: some View {
		HStack(alignment: .center, spacing: 14) {
			IconBadge(symbol: pane.icon, size: 38, isActive: true)
			VStack(alignment: .leading, spacing: 2) {
				PixelText(pane.title, size: 28, tracking: 0.03)
				if !pane.subtitle.isEmpty {
					Text(pane.subtitle).font(ZenFont.ui(13)).foregroundStyle(ZenColor.muted)
						.fixedSize(horizontal: false, vertical: true)
				}
			}
			Spacer()
			if isShowingSaved {
				StatusPill(text: "Saved", symbol: "checkmark", tone: .ready)
					.transition(.opacity.combined(with: .move(edge: .trailing)))
			}
		}
		.padding(.bottom, 2)
	}

	private func flashSaved() {
		withAnimation(.easeOut(duration: 0.15)) { isShowingSaved = true }
		hideSavedWork?.cancel()
		let w = DispatchWorkItem { withAnimation(.easeIn(duration: 0.4)) { isShowingSaved = false } }
		hideSavedWork = w
		DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: w)
	}
}

/// Calm monochrome Settings sidebar (Claude Desktop style): crisp unboxed mono icons + pixel titles.
struct SettingsSidebar: View {
	let selection: Pane
	var attention: Set<Pane> = []
	let select: (Pane) -> Void
	let back: () -> Void

	var body: some View {
		VStack(alignment: .leading, spacing: 2) {
			HStack(spacing: 8) {
				BackIconPill(action: back)
				PixelText("Settings", size: 22, tracking: 0.04)
				Spacer()
			}
			.padding(.horizontal, 8)
			.padding(.top, 34)
			.padding(.bottom, 14)

			ForEach(Pane.allCases) { p in
				SidebarItem(pane: p, isSelected: p == selection, needsAttention: attention.contains(p)) { select(p) }
			}
			Spacer()
			VersionFooter(updates: UpdateChecker.shared).padding(.horizontal, 8).padding(.bottom, 14)
		}
		.padding(.horizontal, 12)
	}
}

private struct BackIconPill: View {
	let action: () -> Void
	@State private var isHovering = false

	var body: some View {
		Button(action: action) {
			Image(systemName: "chevron.left")
				.font(.system(size: 11, weight: .semibold))
				.foregroundStyle(isHovering ? ZenColor.dial : ZenColor.muted)
				.frame(width: 26, height: 26)
				.background(
					RoundedRectangle(cornerRadius: 7, style: .continuous)
						.fill(isHovering ? Color.white.opacity(0.08) : Color.white.opacity(0.04))
				)
				.overlay(
					RoundedRectangle(cornerRadius: 7, style: .continuous)
						.strokeBorder(Color.white.opacity(isHovering ? 0.12 : 0.06), lineWidth: 1)
				)
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.animation(.easeOut(duration: 0.1), value: isHovering)
		.help("Back to Threads")
		.accessibilityLabel("Threads")
	}
}

struct SidebarItem: View {
	let pane: Pane
	let isSelected: Bool
	var needsAttention = false
	let action: () -> Void
	@State private var isHovering = false

	var body: some View {
		Button(action: action) {
			HStack(spacing: 11) {
				Image(systemName: pane.icon)
					.font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
					.foregroundStyle(isSelected ? ZenColor.dial : isHovering ? ZenColor.dialDim : ZenColor.muted)
					.frame(width: 20)
				PixelText(
					pane.title, size: 19,
					color: isSelected ? ZenColor.dial : isHovering ? ZenColor.dialDim : ZenColor.muted)
				Spacer()
				if needsAttention {
					Circle().fill(ZenColor.amber).frame(width: 7, height: 7).help("Needs your attention")
				}
			}
			.padding(.horizontal, 10)
			.frame(height: 34)
			.background(
				RoundedRectangle(cornerRadius: 8, style: .continuous)
					.fill(isSelected ? Color.white.opacity(0.08) : isHovering ? Color.white.opacity(0.04) : .clear)
			)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.animation(.easeOut(duration: 0.1), value: isHovering)
	}
}

// MARK: - License

struct LicensePane: View {
	@ObservedObject var model: SettingsModel
	/// The app's; previews pass their own.
	@ObservedObject var license: LicenseManager
	@State private var isWorking = false
	@State private var error: String?

	var body: some View {
		VStack(alignment: .leading, spacing: 14) {
			if let token = license.token, license.isLicensed {
				SettingsGroup(title: "This Mac", icon: "checkmark.seal") {
					SettingsRow("Plan", icon: "checkmark.seal") {
						StatusPill(text: "PixelZen \(token.planName)", symbol: "checkmark", tone: .ready)
					}
					if let email = token.email {
						SettingsRow("Licensed to", icon: "envelope") {
							Text(email).font(ZenFont.ui(13)).foregroundStyle(ZenColor.dialDim)
						}
					}
					SettingsRow("Price", icon: "gift", help: "PixelZen is free. Nothing to pay, ever") {
						EmptyView()
					}
				}
				SettingsGroup(
					title: "Devices", icon: "laptopcomputer",
					footer: error
						?? "Turning PixelZen off here signs this Mac out of your plan. Any Mac signs in with the same account."
				) {
					SettingsRow("This Mac", icon: "eject") {
						IconActionButton(
							symbol: "xmark.circle", title: isWorking ? "Turning off" : "Turn off", tint: ZenColor.warn,
							isSpinning: isWorking
						) { deactivate() }
					}
				}
			} else {
				SettingsGroup(title: "This Mac", icon: "checkmark.seal") {
					SettingsRow(
						License.isBypassed
							? "Development build" : license.isSignedIn ? "Not set up here" : "Not signed in",
						icon: "checkmark.seal",
						help: License.isBypassed
							? "ZEN_LICENSE_BYPASS=1 skips sign-in"
							: license.isSignedIn
								? "Set up PixelZen on this Mac with your account"
								: "PixelZen is free. Sign in to use Zen"
					) {
						IconActionButton(
							symbol: "person.crop.circle", title: license.isSignedIn ? "Set up" : "Sign in",
							isProminent: true
						) {
							model.onOpenLicense?()
						}
					}
				}
			}
			if let email = license.accountEmail {
				SettingsGroup(title: "Account", icon: "person.crop.circle") {
					SettingsRow("Signed in", icon: "person.crop.circle", help: email) {
						IconActionButton(symbol: "rectangle.portrait.and.arrow.right", title: "Sign out") {
							license.signOut()
						}
					}
				}
			} else if license.isLicensed, !License.isBypassed {
				// Running on a plan from before Google sign-in: one sign-in moves it onto the account.
				SettingsGroup(title: "Account", icon: "person.crop.circle") {
					SettingsRow(
						"Not signed in", icon: "person.crop.circle", help: "Sign in with the email your plan is under"
					) {
						IconActionButton(symbol: "person.crop.circle", title: "Sign in", isProminent: true) {
							model.onOpenLicense?()
						}
					}
				}
			}
		}
	}

	private func deactivate() {
		let alert = NSAlert()
		alert.messageText = "Turn PixelZen off on this Mac?"
		alert.informativeText =
			"Zen stops working here until you sign in again. Your other Macs keep working."
		alert.addButton(withTitle: "Turn Off")
		alert.addButton(withTitle: "Cancel")
		alert.buttons.first?.hasDestructiveAction = true
		guard alert.runModal() == .alertFirstButtonReturn else { return }
		isWorking = true
		error = nil
		Task { @MainActor in
			defer { isWorking = false }
			do {
				try await license.deactivate()
				model.onLicenseRemoved?()
			} catch let failure as LicenseError {
				error = failure.message
			} catch {
				self.error = LicenseError.offline.message
			}
		}
	}
}

private struct VersionFooter: View {
	@ObservedObject var updates: UpdateChecker

	var body: some View {
		VStack(alignment: .leading, spacing: 8) {
			if updates.status == .ready, let version = updates.available?.version {
				Button {
					updates.install()
				} label: {
					HStack(spacing: 6) {
						Image(systemName: "arrow.down.circle").font(.system(size: 12, weight: .semibold))
						PixelText("Update \(version)", size: 15, color: ZenColor.ink)
					}
					.foregroundStyle(ZenColor.ink)
					.padding(.horizontal, 10)
					.frame(height: 26)
					.background(ZenColor.dial, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
					.fixedSize()
				}
				.buttonStyle(.plain)
				.help("Restarts Zen to finish updating")
			}
			PixelText(
				updates.status == .downloading
					? "v\(UpdateChecker.currentVersion) · updating..." : "v\(UpdateChecker.currentVersion)",
				size: 15, color: ZenColor.faint
			)
			.lineLimit(1)
		}
	}
}
