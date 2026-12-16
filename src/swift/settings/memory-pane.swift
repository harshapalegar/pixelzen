import AVFoundation
import AppKit
import ApplicationServices
import ServiceManagement
import SwiftUI

// MARK: - Memory (Claude-calm monochrome)

struct MemoryPane: View {
	@ObservedObject var model: SettingsModel
	@State private var query = ""
	@State private var armedID: String?

	private var filtered: [MemoryItem] {
		let q = query.lowercased()
		return q.isEmpty
			? model.memories : model.memories.filter { ($0.name + " " + $0.description).lowercased().contains(q) }
	}

	var body: some View {
		VStack(alignment: .leading, spacing: 16) {
			HStack(spacing: 8) {
				HStack(spacing: 7) {
					Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(ZenColor.muted)
					TextField("Search memories…", text: $query).textFieldStyle(.plain).font(UI.body)
					if !query.isEmpty {
						Button {
							query = ""
						} label: {
							Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(
								ZenColor.faint)
						}
						.buttonStyle(.plain)
					}
				}
				.padding(.horizontal, 10)
				.frame(height: 30)
				.background(UI.fieldFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
				.overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(UI.fieldStroke))

				IconActionButton(symbol: "folder", help: "Open memory folder in Finder") {
					NSWorkspace.shared.open(Constants.memoryDirectory)
				}
				IconActionButton(symbol: "arrow.clockwise", help: "Refresh memories") {
					withAnimation { model.loadMemories() }
				}
			}

			SettingsGroup(
				title: "\(model.memories.count) \(model.memories.count == 1 ? "Memory" : "Memories")",
				icon: "brain",
				footer: "Shared between Claude and ChatGPT · say “remember…” or “forget…” anytime."
			) {
				if filtered.isEmpty {
					HStack {
						Spacer()
						VStack(spacing: 8) {
							IconBadge(
								symbol: model.memories.isEmpty ? "brain" : "magnifyingglass", size: 36, isActive: false)
							PixelText(
								model.memories.isEmpty ? "Nothing remembered yet" : "No matches", size: 18,
								color: ZenColor.dialDim)
							if model.memories.isEmpty {
								Text("Try “Zen, remember that I prefer Chrome.”")
									.font(UI.caption).foregroundStyle(ZenColor.faint)
							}
						}
						.padding(.vertical, 28)
						Spacer()
					}
				}
				ForEach(filtered) { m in memoryRow(item: m) }
			}
		}
		.onAppear {
			model.loadMemories()
			model.watchMemories()
		}
		.onDisappear { model.stopWatchingMemories() }
	}

	private func memoryRow(item m: MemoryItem) -> some View {
		HStack(spacing: 12) {
			RowIcon(symbol: icon(type: m.type))
			VStack(alignment: .leading, spacing: 2) {
				HStack(spacing: 6) {
					Text(m.name).font(UI.bodyMedium).foregroundStyle(ZenColor.dial)
					if !m.type.isEmpty {
						Text(m.type).font(.system(size: 10, weight: .medium)).foregroundStyle(ZenColor.muted)
							.padding(.horizontal, 6).padding(.vertical, 2)
							.background(Color.white.opacity(0.06), in: Capsule())
					}
				}
				if !m.description.isEmpty {
					Text(m.description).font(UI.caption).foregroundStyle(ZenColor.muted).lineLimit(2)
				}
			}
			Spacer()
			IconButton(symbol: "arrow.up.forward.square", help: "Open file") { NSWorkspace.shared.open(m.url) }
			if armedID == m.id {
				IconActionButton(symbol: "trash", title: "Forget", tint: ZenColor.warn) {
					model.deleteMemory(item: m)
					armedID = nil
				}
				.transition(.opacity)
			} else {
				IconButton(symbol: "trash", help: "Forget (moves to Trash)") {
					withAnimation(.easeOut(duration: 0.12)) { armedID = m.id }
					DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
						if armedID == m.id { withAnimation { armedID = nil } }
					}
				}
			}
		}
		.padding(.vertical, 10)
	}

	private func icon(type: String) -> String {
		switch type {
		case "user": return "person"
		case "feedback": return "text.bubble"
		case "project": return "folder"
		case "reference": return "link"
		default: return "doc.text"
		}
	}
}
