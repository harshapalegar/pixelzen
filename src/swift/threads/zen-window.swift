import AppKit
import SwiftUI

// MARK: - Window content

/// What the Zen window can ask the rest of the app to do.
struct ThreadsActions {
	/// Start talking to Zen in the current conversation (⌘J).
	var talk: () -> Void = {}
	/// Make this thread the conversation again, and listen.
	var continueThread: (_ sessionId: String) -> Void = { _ in }
	/// A follow-up typed into a task.
	var messageTask: (_ taskId: String, _ text: String) -> Void = { _, _ in }
	/// A cut-off task's Continue (it picks up where it stopped) and Discard (it's put away as stopped).
	var continueTask: (_ taskId: String) -> Void = { _ in }
	var discardTask: (_ taskId: String) -> Void = { _ in }
	/// The user is deleting this thread: the brain lets go of it before its files go. `isCurrent`: it's the one Zen is in.
	var forgetThread: (_ sessionId: String, _ isCurrent: Bool) -> Void = { _, _ in }
	/// Zen starts a fresh conversation (the earlier one stays in the list).
	var newConversation: () -> Void = {}
}

/// Which side of the Zen window is showing. Kept in UserDefaults so the menu, the pet and ⌘, can point the window
/// somewhere before it opens; the Settings pane itself is "settingsPane".
enum ZenSection: String {
	case threads, settings

	static let defaultsKey = "zenWindowSection"
}

/// Zen's one window: every conversation and background task on the left, read-only, and Settings (with the
/// license) one click away in the same sidebar. There is deliberately no composer: you talk to Zen with ⌘J.
struct ZenWindowView: View {
	@ObservedObject var store: ThreadStore
	@ObservedObject var settings: SettingsModel
	@ObservedObject private var shortcuts = ShortcutState.shared
	var actions = ThreadsActions()
	@AppStorage(ZenSection.defaultsKey) private var sectionRaw = ZenSection.threads.rawValue
	@AppStorage("settingsPane") private var paneRaw = Pane.general.rawValue
	@FocusState private var isSearchFocused: Bool

	static let sidebarWidth: CGFloat = 280

	private var section: ZenSection { ZenSection(rawValue: sectionRaw) ?? .threads }
	private var pane: Pane { Pane(rawValue: paneRaw) ?? .general }

	var body: some View {
		HStack(spacing: 0) {
			Group {
				switch section {
				case .threads: sidebar
				case .settings:
					SettingsSidebar(
						selection: pane,
						attention: settings.permissions.missingAtLaunch != nil ? [.privacy] : [],
						select: { p in withAnimation(.easeOut(duration: 0.12)) { paneRaw = p.rawValue } },
						back: { go(to: .threads) })
				}
			}
			.frame(width: Self.sidebarWidth)
			.background(ZenColor.sidebar)
			Rectangle().fill(UI.hairline).frame(width: 1).ignoresSafeArea(edges: .top)
			Group {
				switch section {
				case .threads: detail
				case .settings: SettingsDetail(model: settings, pane: pane)
				}
			}
			.frame(maxWidth: .infinity, maxHeight: .infinity)
		}
		.frame(minWidth: 820, idealWidth: 1080, minHeight: 560, idealHeight: 740)
		.background(ZenColor.window)
		.environment(\.colorScheme, .dark)
		.tint(ZenColor.sky)
		.background { if section == .threads { keyboardShortcuts } }
	}

	private func go(to section: ZenSection) {
		withAnimation(.easeOut(duration: 0.15)) { sectionRaw = section.rawValue }
	}

	/// ⌘⇧[ / ⌘⇧] (as in t3code) and ⌘↑ / ⌘↓ move between threads; ⌘F searches.
	private var keyboardShortcuts: some View {
		ZStack {
			Button("") { store.selectAdjacent(offset: -1) }.keyboardShortcut("[", modifiers: [.command, .shift])
			Button("") { store.selectAdjacent(offset: 1) }.keyboardShortcut("]", modifiers: [.command, .shift])
			Button("") {
				unlessTyping({ $0.moveToBeginningOfDocument(nil) }) { store.selectAdjacent(offset: -1) }
			}
			.keyboardShortcut(.upArrow, modifiers: .command)
			Button("") { unlessTyping({ $0.moveToEndOfDocument(nil) }) { store.selectAdjacent(offset: 1) } }
				.keyboardShortcut(.downArrow, modifiers: .command)
			Button("") { isSearchFocused = true }.keyboardShortcut("f", modifiers: .command)
			Button("") {
				unlessTyping({ $0.deleteToBeginningOfLine(nil) }) {
					if let thread = store.selected { confirmDelete(thread: thread) }
				}
			}
			.keyboardShortcut(.delete, modifiers: .command)
		}
		.buttonStyle(.plain)
		.opacity(0)
		.frame(width: 0, height: 0)
		.accessibilityHidden(true)
	}

	/// While you're typing (in the search field, to a task) these keys are the text's, as everywhere on a Mac: ⌘⌫ there
	/// asked to delete the thread, and ⌘↑ left the task you were writing to.
	private func unlessTyping(_ edit: (NSTextView) -> Void, _ action: () -> Void) {
		if let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.isEditable { edit(text) } else { action() }
	}

	// MARK: Sidebar

	private var sidebar: some View {
		let visible = store.visibleThreads
		let sections = ThreadSection.allCases.compactMap { section -> (ThreadSection, [ThreadSummary])? in
			let threads = visible.filter { ThreadSection.of(thread: $0, now: store.now) == section }
			return threads.isEmpty ? nil : (section, threads)
		}
		return VStack(alignment: .leading, spacing: 0) {
			Spacer().frame(height: 12)
			HStack(alignment: .center, spacing: 6) {
				PixelText("Threads", size: 22)
				Spacer(minLength: 0)
				ToolbarIcon(
					symbol: "square.and.pencil", help: "New conversation: Zen starts fresh",
					action: actions.newConversation)
				ToolbarIcon(
					symbol: "mic",
					help: shortcuts.settings.talk.map { "Talk to Zen (\($0.plainText))" } ?? "Talk to Zen",
					action: actions.talk)
			}
			.padding(.leading, 18)
			.padding(.trailing, 12)
			.padding(.top, 26)
			.padding(.bottom, 12)
			SearchField(text: $store.query, isFocused: $isSearchFocused).padding(.horizontal, 12).padding(.bottom, 6)
			ScrollView {
				LazyVStack(alignment: .leading, spacing: 1, pinnedViews: []) {
					ForEach(sections, id: \.0) { section, threads in
						PixelText(section.title, size: 16, color: ZenColor.muted, tracking: 0.12)
							.padding(.horizontal, 10)
							.padding(.top, 12)
							.padding(.bottom, 4)
						ForEach(threads) { thread in
							let isSelected = thread.id == store.selectedId
							ThreadRow(
								thread: thread, isSelected: isSelected && store.openTaskId == nil,
								isCurrent: thread.id == store.currentId,
								taskCount: store.tasks(threadId: thread.id).count, now: store.now
							) {
								store.openTaskId = nil
								store.selectedId = thread.id
							}
							.contextMenu {
								if thread.id == store.currentId {
									Button("Talk Here") { actions.talk() }
								} else {
									Button("Continue This Conversation") { actions.continueThread(thread.id) }
										.disabled(thread.isLive(now: store.now))
								}
								Divider()
								Button("Delete Thread…") { confirmDelete(thread: thread) }
									.disabled(thread.isLive(now: store.now))
							}
							// The selected thread lists all its tasks; others only the ones still working.
							ForEach(
								store.tasks(threadId: thread.id).filter { isSelected || $0.isLive(now: store.now) }
							) { task in
								TaskRow(task: task, isSelected: task.id == store.openTaskId, now: store.now) {
									store.show(task: task)
								}
							}
						}
					}
					searchStatus(isEmpty: visible.isEmpty)
				}
				.padding(.horizontal, 10)
				.padding(.bottom, 10)
			}
			Rectangle().fill(UI.hairline).frame(height: 1)
			SettingsRowButton { go(to: .settings) }
				.padding(.horizontal, 10)
				.padding(.vertical, 8)
		}
	}

	@ViewBuilder private func searchStatus(isEmpty: Bool) -> some View {
		let isSearching = !store.query.trimmingCharacters(in: .whitespaces).isEmpty
		if isSearching, store.isSearchingContent {
			HStack(spacing: 6) {
				ProgressView().controlSize(.mini)
				Text("Searching messages…")
			}
			.font(UI.caption).foregroundStyle(.tertiary)
			.frame(maxWidth: .infinity)
			.padding(.top, 14)
		} else if store.hasLoadedList, isEmpty {
			Text(isSearching ? "No threads found" : "No threads yet")
				.font(UI.caption).foregroundStyle(.tertiary)
				.frame(maxWidth: .infinity)
				.padding(.top, 24)
		}
	}

	// MARK: Detail

	@ViewBuilder private var detail: some View {
		if let task = store.openTask {
			taskDetail(task: task)
		} else if let thread = store.selected {
			VStack(spacing: 0) {
				ThreadHeader(
					thread: thread, transcript: store.transcript, isCurrent: thread.id == store.currentId,
					now: store.now
				) {
					if thread.id == store.currentId { actions.talk() } else { actions.continueThread(thread.id) }
				}
				Rectangle().fill(UI.hairline).frame(height: 1)
				if !store.sentEntries.isEmpty {
					SentSectionView(threadId: thread.id, entries: store.sentEntries)
					Rectangle().fill(UI.hairline).frame(height: 1)
				}
				if let transcript = store.transcript {
					TranscriptView(
						threadId: thread.id, transcript: transcript, isLive: thread.isLive(now: store.now),
						taskLinks: TaskLinks(
							task: { name in store.task(named: name, threadId: thread.id) },
							open: { id in store.openTaskId = id }, now: store.now),
						sketches: store.sketches)
				} else {
					centered { ProgressView().controlSize(.small) }
				}
				Rectangle().fill(UI.hairline).frame(height: 1)
				footer
			}
		} else if store.hasLoadedList {
			centered {
				VStack(spacing: 8) {
					Image(systemName: "bubble.left.and.text.bubble.right").font(.system(size: 28, weight: .light))
						.foregroundStyle(.tertiary)
					Text("No threads yet").font(UI.bodyMedium)
					Group {
						if let talk = shortcuts.settings.talk {
							HStack(spacing: 6) {
								Text("Press")
								KeyCaps(shortcut: talk, size: 10)
								Text("and talk to Zen; conversations show up here.")
							}
						} else {
							Text("Talk to Zen from the menu bar; conversations show up here.")
						}
					}
					.font(UI.caption)
					.foregroundStyle(.secondary)
				}
			}
		} else {
			centered { ProgressView().controlSize(.small) }
		}
	}

	/// A task opened from its card: its own transcript, and a box to message it.
	private func taskDetail(task: TaskSummary) -> some View {
		let isLive = task.isLive(now: store.now)
		let thread = store.threads.first { $0.id == task.threadId }
		return VStack(spacing: 0) {
			VStack(alignment: .leading, spacing: 8) {
				Button {
					store.openTaskId = nil
				} label: {
					HStack(spacing: 4) {
						Image(systemName: "chevron.left").font(.system(size: 9.5, weight: .semibold))
						Text(thread?.title ?? "Back to the thread").lineLimit(1)
					}
					.font(.system(size: 11.5, weight: .medium))
					.foregroundStyle(.secondary)
					.contentShape(Rectangle())
				}
				.buttonStyle(.plain)
				.help("Back to the thread (Esc)")
				.keyboardShortcut(.cancelAction)
				HStack(spacing: 10) {
					Image(systemName: "square.stack.3d.up").font(.system(size: 14, weight: .medium))
						.foregroundStyle(.secondary)
					Text(task.name).font(.system(size: 17, weight: .semibold)).lineLimit(1)
					Spacer(minLength: 0)
					HStack(spacing: 5) {
						let status = task.status(now: store.now)
						if isLive {
							if let symbol = status.symbol {
								Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
							} else {
								ProgressView().controlSize(.mini)
							}
							Text(status.title)
						} else if let last = task.lastActivity {
							Text("\(status.title) · last active \(Format.relative(date: last, now: store.now))")
						}
					}
					.font(UI.caption).foregroundStyle(.secondary)
					if task.state == .paused, task.engine == settings.config.engine.rawValue {
						Button("Continue") { actions.continueTask(task.id) }
							.controlSize(.small).help("Give it the screen back and let it go on")
					}
					if task.state == .interrupted {
						// Cut off when Zen's brain stopped: carry it on where it stopped (on the engine it ran on), or
						// put it away.
						if task.engine == settings.config.engine.rawValue {
							Button("Continue") { actions.continueTask(task.id) }
								.controlSize(.small).help("Carry it on where it stopped")
						} else {
							Text("Switch to \(task.engineTitle) to carry it on").font(UI.caption)
								.foregroundStyle(.secondary)
						}
						Button("Discard") { actions.discardTask(task.id) }
							.controlSize(.small).help("Put it away as stopped")
					}
				}
				Text("Task on \(task.engineTitle) · started \(Format.dateTime(date: task.startedAt))")
					.font(UI.caption).foregroundStyle(.secondary)
			}
			.padding(.horizontal, 24)
			.padding(.top, 12)
			.padding(.bottom, 14)
			Rectangle().fill(UI.hairline).frame(height: 1)
			if !store.sentEntries.isEmpty {
				SentSectionView(threadId: task.id, entries: store.sentEntries)
				Rectangle().fill(UI.hairline).frame(height: 1)
			}
			if let transcript = store.transcript {
				TranscriptView(threadId: task.id, transcript: transcript, isLive: isLive, sketches: store.sketches)
			} else {
				centered { ProgressView().controlSize(.small) }
			}
			Rectangle().fill(UI.hairline).frame(height: 1)
			Composer(
				placeholder: isLive
					? "Add to this task…"
					: task.state == .interrupted
						? "Tell this task how to carry on…" : "Message this task to pick it up again…"
			) { text in
				actions.messageTask(task.id, text)
			}
			.frame(maxWidth: 736)
			.padding(.horizontal, 24)
			.padding(.vertical, 12)
			.frame(maxWidth: .infinity)
		}
	}

	/// What talking does from here: carry on in the current conversation, or continue this one first.
	private var footer: some View {
		let isCurrent = store.selectedId == store.currentId
		let talk = ShortcutState.shared.talkText
		return HStack(spacing: 6) {
			Image(systemName: isCurrent ? "mic.fill" : "arrow.uturn.forward").font(.system(size: 10, weight: .semibold))
			Text(
				isCurrent
					? "\(talk.prefix(1).uppercased() + talk.dropFirst()) to keep talking here"
					: "An earlier conversation. Continue it to talk here")
			Spacer().frame(width: 10)
			KeyCaps(glyphs: [.command, .shift, KeyGlyph(label: "[")], size: 9.5)
			KeyCaps(glyphs: [.command, .shift, KeyGlyph(label: "]")], size: 9.5)
			Text("switch threads")
		}
		.font(UI.caption)
		.foregroundStyle(.tertiary)
		.frame(maxWidth: .infinity)
		.frame(height: 34)
	}

	/// Asks first: deleting removes the thread and its tasks from this Mac for good.
	private func confirmDelete(thread: ThreadSummary) {
		guard !thread.isLive(now: store.now) else { return }  // still working: it would write the files back
		let taskCount = store.tasks.filter { $0.threadId == thread.id }.count
		let alert = NSAlert()
		alert.messageText = "Delete “\(thread.title.count > 60 ? thread.title.prefix(60) + "…" : thread.title)”?"
		alert.informativeText =
			"The conversation\(taskCount == 0 ? "" : " and its \(taskCount) task\(taskCount == 1 ? "" : "s")") will be deleted from this Mac: Zen's copy and the one Claude Code or Codex keeps. This can't be undone."
			+ (thread.id == store.currentId ? " Zen starts a new conversation." : "")
		alert.addButton(withTitle: "Delete")
		alert.addButton(withTitle: "Cancel")
		alert.buttons.first?.hasDestructiveAction = true
		guard alert.runModal() == .alertFirstButtonReturn else { return }
		actions.forgetThread(thread.id, thread.id == store.currentId)
		store.delete(threadId: thread.id)
	}

	private func centered<Content: View>(@ViewBuilder content: () -> Content) -> some View {
		content().frame(maxWidth: .infinity, maxHeight: .infinity)
	}
}

private struct SearchField: View {
	@Binding var text: String
	var isFocused: FocusState<Bool>.Binding

	var body: some View {
		HStack(spacing: 6) {
			Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary)
			TextField("SEARCH THREADS", text: $text).textFieldStyle(.plain).font(ZenFont.pixel(18))
				.focused(isFocused)
				.onExitCommand { text = "" }
			if !text.isEmpty {
				Button {
					text = ""
				} label: {
					Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
				}
				.buttonStyle(.plain)
			}
		}
		.padding(.horizontal, 12)
		.frame(height: 34)
		.background(ZenColor.recess, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
		.overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(ZenColor.border))
	}
}

/// One thread in the list: what kind it is (an icon), what it's about, the latest message, and when. Threads used to
/// show Zen's face and the day's date on every row, so a day's conversations all looked alike.
private struct ThreadRow: View {
	let thread: ThreadSummary
	let isSelected: Bool
	/// The conversation Zen talks in now.
	let isCurrent: Bool
	let taskCount: Int
	let now: Date
	let action: () -> Void
	@State private var isHovering = false

	var body: some View {
		let isLive = thread.isLive(now: now)
		Button(action: action) {
			HStack(alignment: .center, spacing: 10) {
				ThreadIcon(kind: kind(isLive: isLive), size: 28)
				VStack(alignment: .leading, spacing: 3) {
					// The name gets the whole width; when and how many tasks go on the line under it.
					Text(thread.title)
						.font(.system(size: 13, weight: isSelected ? .semibold : .medium))
						.foregroundStyle(ZenColor.dial)
						.lineLimit(1).truncationMode(.tail)
					HStack(spacing: 6) {
						Text(subtitle(isLive: isLive))
							.font(.system(size: 12)).foregroundStyle(ZenColor.muted)
							.lineLimit(1).truncationMode(.tail)
						Spacer(minLength: 4)
						if taskCount > 0 {
							Label("\(taskCount)", systemImage: "bolt.fill")
								.font(.system(size: 10, weight: .semibold)).foregroundStyle(ZenColor.amber)
								.labelStyle(.titleAndIcon).fixedSize()
								.help("\(taskCount) background task\(taskCount == 1 ? "" : "s")")
						}
						Text(isLive ? "Now" : Format.listTime(date: thread.lastActivity, now: now))
							.font(.system(size: 11).monospacedDigit())
							.foregroundStyle(isLive ? ZenColor.sky : ZenColor.faint)
							.fixedSize()
					}
				}
			}
			.padding(.horizontal, 10)
			.padding(.vertical, 9)
			.background(
				RoundedRectangle(cornerRadius: 10, style: .continuous)
					.fill(isSelected ? ZenColor.recess : isHovering ? Color(hex: 0x141414) : .clear)
			)
			.overlay(alignment: .leading) {
				if isSelected { Capsule().fill(ZenColor.sky).frame(width: 3, height: 22).offset(x: -1) }
			}
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.animation(.easeOut(duration: 0.1), value: isHovering)
		.help(
			"\(thread.title)\n\(thread.isBackground ? "Background task" : "Conversation") · \(thread.requestCount) request\(thread.requestCount == 1 ? "" : "s") · \(Format.dateTime(date: thread.lastActivity))"
		)
	}

	private func kind(isLive: Bool) -> ThreadIcon.Kind {
		if isLive { return .working }
		if thread.isBackground { return .task }
		return isCurrent ? .current : .conversation
	}

	private func subtitle(isLive: Bool) -> String {
		if isLive { return thread.isBackground ? "Working on it…" : "Zen is working…" }
		return thread.preview ?? (thread.isBackground ? "Background task" : "No messages yet")
	}
}

/// What a thread is, at a glance: the current conversation, an earlier one, a background task, or one working now.
struct ThreadIcon: View {
	enum Kind { case current, conversation, task, working }
	let kind: Kind
	var size: CGFloat = 30

	var body: some View {
		ZStack {
			RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(fill)
			if kind == .working {
				ZenMascotView(mood: .work, isAnimating: false).frame(width: size * 0.78, height: size * 0.78)
			} else {
				Image(systemName: symbol).font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(tint)
			}
		}
		.frame(width: size, height: size)
		.accessibilityHidden(true)
	}

	private var symbol: String {
		switch kind {
		case .current: return "mic.fill"
		case .conversation: return "bubble.left.and.bubble.right.fill"
		case .task: return "bolt.fill"
		case .working: return "ellipsis"
		}
	}

	private var tint: Color {
		switch kind {
		case .current: return ZenColor.ink
		case .conversation: return ZenColor.dialDim
		case .task: return ZenColor.amber
		case .working: return ZenColor.sky
		}
	}

	private var fill: Color {
		switch kind {
		case .current: return ZenColor.sky
		case .conversation: return Color.white.opacity(0.07)
		case .task: return ZenColor.amber.opacity(0.14)
		case .working: return ZenColor.sky.opacity(0.14)
		}
	}
}

/// A task under its thread: status, name, and when it last did anything.
private struct TaskRow: View {
	let task: TaskSummary
	let isSelected: Bool
	let now: Date
	let action: () -> Void
	@State private var isHovering = false

	var body: some View {
		let isLive = task.isLive(now: now)
		let status = task.status(now: now)
		Button(action: action) {
			HStack(spacing: 8) {
				Group {
					if isLive, status.symbol == nil {
						ProgressView().controlSize(.mini).scaleEffect(0.8)
					} else if task.lastActivity == nil, !isLive {
						Image(systemName: "circle.dashed")
					} else {
						Image(systemName: status.symbol ?? "checkmark")
					}
				}
				.font(.system(size: 9, weight: .semibold))
				.foregroundStyle(.tertiary)
				.frame(width: 14)
				Text(task.name)
					.font(.system(size: 12, weight: isSelected ? .semibold : .regular))
					.foregroundStyle(isSelected ? ZenColor.dial : ZenColor.dialDim)
					.lineLimit(1)
					.truncationMode(.tail)
				Spacer(minLength: 6)
				if !isLive, let last = task.lastActivity {
					Text(Format.compact(date: last, now: now))
						.font(.system(size: 11).monospacedDigit())
						.foregroundStyle(.tertiary)
				}
			}
			.padding(.leading, 40)
			.padding(.trailing, 10)
			.frame(height: 26)
			.background(
				RoundedRectangle(cornerRadius: 7, style: .continuous)
					.fill(Color.primary.opacity(isSelected ? 0.10 : isHovering ? 0.05 : 0))
			)
			.overlay(alignment: .leading) {
				Rectangle().fill(UI.hairline).frame(width: 1).padding(.leading, 24)
			}
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.animation(.easeOut(duration: 0.1), value: isHovering)
		.help("\(task.name)\nTask · \(task.lastActivity == nil && !isLive ? "not started" : status.title.lowercased())")
	}
}

/// A borderless icon button for the sidebar's header.
private struct ToolbarIcon: View {
	let symbol: String
	let help: String
	let action: () -> Void
	@State private var isHovering = false

	var body: some View {
		Button(action: action) {
			Image(systemName: symbol)
				.font(.system(size: 12.5, weight: .medium))
				.foregroundStyle(isHovering ? .primary : .secondary)
				.frame(width: 28, height: 28)
				.background(
					RoundedRectangle(cornerRadius: 7, style: .continuous)
						.fill(Color.primary.opacity(isHovering ? 0.08 : 0))
				)
				.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.help(help)
	}
}

private struct LiveDot: View {
	@State private var isDim = false
	var body: some View {
		Rectangle().fill(ZenColor.sky).frame(width: 6, height: 6)
			.opacity(isDim ? 0.25 : 0.9)
			.onAppear { withAnimation(.easeInOut(duration: 0.8).repeatForever()) { isDim = true } }
			.help("Working")
	}
}

/// The way into Settings, pinned under the thread list.
private struct SettingsRowButton: View {
	let action: () -> Void
	@ObservedObject private var license = LicenseManager.shared
	@ObservedObject private var updates = UpdateChecker.shared
	@State private var isHovering = false

	var body: some View {
		Button(action: action) {
			HStack(spacing: 10) {
				Image(systemName: "gearshape").font(.system(size: 13.5, weight: .medium))
					.foregroundStyle(isHovering ? ZenColor.dial : ZenColor.muted)
					.frame(width: 20)
				PixelText("Settings", size: 19, color: isHovering ? ZenColor.dial : ZenColor.dialDim)
				Spacer(minLength: 6)
				if updates.status == .ready {
					PixelText("Update", size: 15, color: ZenColor.ink)
						.padding(.horizontal, 6)
						.frame(height: 18)
						.background(ZenColor.dial, in: RoundedRectangle(cornerRadius: 5))
				} else if let token = license.token, license.isLicensed {
					PixelText(token.planName, size: 15, color: ZenColor.faint)
				}
				KeyCaps(glyphs: [.command, KeyGlyph(label: ",")], size: 9.5)
			}
			.padding(.horizontal, 12)
			.frame(height: 38)
			.background(
				RoundedRectangle(cornerRadius: 10, style: .continuous)
					.fill(isHovering ? Color(hex: 0x121212) : .clear)
			)
			.contentShape(Rectangle())
		}
		.buttonStyle(.plain)
		.onHover { isHovering = $0 }
		.animation(.easeOut(duration: 0.1), value: isHovering)
		.help("Settings, shortcuts, voice and your license (⌘,)")
	}
}

// MARK: - Window

/// The one Zen window. "Open Zen…", ⌘,, "Settings…" and the desktop pet all land here.
final class ZenWindowController: NSObject, NSWindowDelegate {
	let model: SettingsModel
	private let store: ThreadStore
	private let actions: ThreadsActions
	private var window: NSWindow?

	@MainActor init(model: SettingsModel, actions: ThreadsActions) {
		self.model = model
		store = ThreadStore()
		self.actions = actions
		super.init()
	}

	/// Opens on the threads.
	@MainActor func showThreads() {
		UserDefaults.standard.set(ZenSection.threads.rawValue, forKey: ZenSection.defaultsKey)
		show()
	}

	/// Opens on Settings, at `pane` when given (otherwise the last one).
	@MainActor func showSettings(pane: Pane? = nil) {
		if let pane { UserDefaults.standard.set(pane.rawValue, forKey: "settingsPane") }
		UserDefaults.standard.set(ZenSection.settings.rawValue, forKey: ZenSection.defaultsKey)
		show()
	}

	/// Closes the window as its close button does (dev hook: tests that nothing keeps running behind it).
	@MainActor func close() { window?.performClose(nil) }

	@MainActor private func show() {
		if window == nil {
			let w = NSWindow(
				contentViewController: NSHostingController(
					rootView: ZenWindowView(store: store, settings: model, actions: actions)))
			w.title = "Zen"
			w.backgroundColor = NSColor(ZenColor.window)
			w.appearance = NSAppearance(named: .darkAqua)
			w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
			w.titlebarAppearsTransparent = true
			w.titleVisibility = .hidden
			w.isReleasedWhenClosed = false
			w.setFrameAutosaveName("ZenThreads")
			w.delegate = self
			w.initialFirstResponder = nil
			if !w.setFrameUsingName("ZenThreads") {
				w.setContentSize(NSSize(width: 1080, height: 740))
				w.center()
			}
			window = w
		}
		store.start()
		model.refreshPermissions()
		if let window { AppPresence.show(window: window) }
		// Don't drop the user into a text field (it would select the API key).
		DispatchQueue.main.async { self.window?.makeFirstResponder(nil) }
	}

	func windowWillClose(_ notification: Notification) {
		MainActor.assumeIsolated { store.stop() }
		model.onStopSample?()
		AppPresence.windowClosed()
		// Let the window and its views go: their timers (permission checks, plan usage, the Claude Code
		// recheck) would otherwise keep firing behind a closed window. `show()` builds a new one at the saved frame.
		DispatchQueue.main.async { [weak self] in
			guard let self, self.window?.isVisible != true else { return }
			self.window?.delegate = nil
			self.window = nil
		}
	}
}
