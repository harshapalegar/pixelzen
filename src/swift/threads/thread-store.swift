import Foundation

/// A Zen conversation: the foreground one, or a background job (a fork that ran on its own).
struct ThreadSummary: Identifiable, Equatable {
	let id: String
	var job: String?
	var forkedFrom: String?
	var startedAt: Date
	let transcriptURL: URL
	var title: String
	var lastActivity: Date
	/// The latest message, for the list: "You: …" or "Zen: …".
	var preview: String? = nil
	/// How many requests it holds.
	var requestCount = 0

	var isBackground: Bool { job != nil }
	/// Written to in the last few seconds: Zen is probably still working on it.
	func isLive(now: Date) -> Bool { now.timeIntervalSince(lastActivity) < ThreadStore.liveSeconds }
}

/// A task a thread started: a session of its own, shown as a card in the thread and opened from there.
struct TaskSummary: Identifiable, Equatable {
	/// The brain's task id, for messaging it.
	let id: String
	let name: String
	let threadId: String?
	let sessionId: String
	let startedAt: Date
	var transcriptURL: URL?
	var lastActivity: Date?
	/// What it said last: its result, when it's done.
	var result: String?
	/// Where it is, as the brain last saved it (`.unknown`: a task from before states were saved).
	var state = BrainBridge.TaskStatus.unknown
	/// The engine it runs on (`EngineID`'s raw value, or a newer PixelZen's): only that one can carry it on.
	var engine = EngineID.claude.rawValue

	/// "Claude", "ChatGPT", or the name a newer PixelZen gave its engine.
	var engineTitle: String { EngineID(rawValue: engine)?.title ?? engine }

	/// Working on it (or waiting for you): its saved state says so, or, for a task from before states were saved, its
	/// transcript was written a moment ago.
	func isLive(now: Date) -> Bool {
		guard state == .unknown else { return state.needsTheBrain }
		return lastActivity.map { now.timeIntervalSince($0) < ThreadStore.liveSeconds } ?? false
	}

	/// What its card and row say, and the symbol beside it (nil: a spinner, it's working on it).
	func status(now: Date) -> (title: String, symbol: String?) {
		if isLive(now: now) {
			switch state {
			case .waiting: return ("Waiting for you", "hand.raised")
			case .queued: return ("Queued", nil)
			default: return ("Working", nil)
			}
		}
		switch state {
		case .paused: return ("Paused", "pause")
		case .done: return ("Done", "checkmark")
		case .failed: return ("Failed", "xmark")
		case .stopped: return ("Stopped", "stop")
		case .interrupted: return ("Interrupted", "exclamationmark.circle")
		case .unknown, .queued, .running, .waiting: return ("Outcome unknown", "questionmark.circle")
		}
	}
}

/// ~/.pixelzen/tasks.jsonl, written by the brain (see tasks.ts): a record line per task session (a task gets a new one
/// if its session changes), a state line each time it changes, step lines; and deleted lines from the app.
enum TaskIndex {
	struct Record: Equatable {
		let taskId: String
		let name: String
		let sessionId: String
		let threadId: String?
		let at: Date
		/// Its latest state line's state: `.unknown` without one.
		var state = BrainBridge.TaskStatus.unknown
		/// The engine its latest session runs on: Claude for a task saved before tasks said theirs.
		var engine = EngineID.claude.rawValue
	}

	/// The latest record and state per task, oldest task first. Lines of other kinds (steps, a newer version's) are
	/// skipped, and so is a state with no record before it.
	static func records(text: String) -> [Record] {
		var byId: [String: Record] = [:]
		var order: [String] = []
		for line in LineFile.lines(in: text) {
			guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else {
				continue
			}
			if object["isDeleted"] as? Bool == true, let taskId = object["taskId"] as? String {
				byId[taskId] = nil  // deleted with its thread
				order.removeAll { $0 == taskId }
				continue
			}
			if let taskId = object["taskId"] as? String, let state = object["state"] as? String {
				byId[taskId]?.state = BrainBridge.TaskStatus(rawValue: state) ?? .unknown
				continue
			}
			guard let taskId = object["taskId"] as? String, let name = object["name"] as? String,
				let sessionId = object["sessionId"] as? String,
				let at = (object["at"] as? String).flatMap(TranscriptParser.parseDate)
			else { continue }
			if byId[taskId] == nil { order.append(taskId) }
			byId[taskId] = Record(
				taskId: taskId, name: name, sessionId: sessionId, threadId: object["threadId"] as? String,
				at: byId[taskId]?.at ?? at, state: byId[taskId]?.state ?? .unknown,
				engine: object["engine"] as? String ?? EngineID.claude.rawValue)
		}
		return order.compactMap { byId[$0] }
	}
}

/// Which Claude Code sessions are Zen's, read from the brain's threads index and, for sessions from
/// before it existed, Zen's log. Transcripts are Claude Code's own files; nothing here writes.
enum ThreadIndex {
	struct Record: Equatable {
		let sessionId: String
		let job: String?
		let forkedFrom: String?
		let at: Date
		/// A title Zen gave the thread (`{"sessionId", "title"}` lines); nil on other lines.
		var title: String? = nil
	}

	/// Merges records per session: the first start wins, the latest job wins (a foreground request
	/// later moved to the background becomes a job), the first known fork parent wins, the latest title wins.
	static func merge(records: [Record]) -> [String: Record] {
		var merged: [String: Record] = [:]
		for record in records.sorted(by: { $0.at < $1.at }) {
			guard let existing = merged[record.sessionId] else {
				merged[record.sessionId] = record
				continue
			}
			merged[record.sessionId] = Record(
				sessionId: record.sessionId, job: record.job ?? existing.job,
				forkedFrom: existing.forkedFrom ?? record.forkedFrom, at: existing.at,
				title: record.title ?? existing.title)
		}
		return merged
	}

	/// Threads the user deleted: their lines (`"isDeleted": true`) outlast the log lines that name them.
	static func deletedIds(indexText: String) -> Set<String> {
		Set(
			LineFile.lines(in: indexText).compactMap { line in
				guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
					object["isDeleted"] as? Bool == true
				else { return nil }
				return object["sessionId"] as? String
			})
	}

	static func records(indexText: String) -> [Record] {
		LineFile.lines(in: indexText).compactMap { line in
			guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
				object["isDeleted"] as? Bool != true,
				let id = object["sessionId"] as? String,
				let at = (object["at"] as? String).flatMap(TranscriptParser.parseDate)
			else { return nil }
			let title = (object["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
			return Record(
				sessionId: id, job: object["job"] as? String, forkedFrom: object["forkedFrom"] as? String, at: at,
				title: title?.isEmpty == false ? title : nil)
		}
	}

	/// `[2026-11-17 14:10:50.933] brain: session <id> model=… effort=… job=<job>` lines.
	static func records(logText: String) -> [Record] {
		let formatter = DateFormatter()
		formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
		return logText.split(whereSeparator: \.isNewline).compactMap { line in
			guard line.contains("brain: session "), line.hasPrefix("["), line.count > 25 else { return nil }
			let stamp = String(line.dropFirst().prefix(23))
			let words = line.split(separator: " ")
			guard let date = formatter.date(from: stamp),
				let index = words.firstIndex(of: "session"), index + 1 < words.count,
				words.dropFirst(index + 2).contains(where: { $0.hasPrefix("model=") })
			else { return nil }
			let id = String(words[index + 1])
			guard id.count == 36 else { return nil }
			let job = words.first(where: { $0.hasPrefix("job=") }).map { String($0.dropFirst(4)) }
			return Record(sessionId: id, job: job, forkedFrom: nil, at: date)
		}
	}
}

/// Feeds the Threads window. Reloads the list and the open thread while the window is visible, so a
/// running task streams in.
@MainActor final class ThreadStore: ObservableObject {
	nonisolated static let liveSeconds: TimeInterval = 8
	static let refreshSeconds: TimeInterval = 1.5

	@Published private(set) var threads: [ThreadSummary] = []
	/// Sessions Zen knows about whose transcripts Claude Code has since deleted (cleanupPeriodDays).
	@Published private(set) var missingCount = 0
	@Published private(set) var hasLoadedList = false
	@Published var selectedId: String? {
		didSet {
			guard selectedId != oldValue else { return }
			if openTaskId != nil {
				openTaskId = nil  // loads the thread
			} else {
				loadViewed(isForced: true)
			}
		}
	}
	/// Every task, oldest first.
	@Published private(set) var tasks: [TaskSummary] = []
	/// The task opened from its card, shown instead of its thread.
	@Published var openTaskId: String? {
		didSet { if openTaskId != oldValue { loadViewed(isForced: true) } }
	}
	/// The transcript on screen: the open task's, or the selected thread's.
	@Published private(set) var transcript: ThreadTranscript?
	/// What Zen sent out of this Mac from the viewed thread or task (SHOW-ME-PLAN §1.2.1 L).
	@Published private(set) var sentEntries: [SentLedger.Entry] = []
	/// Sketches Zen drew during the viewed thread or task, kept locally for replay (SKETCH-PLAN §1, S4).
	@Published private(set) var sketches: [SavedSketch] = []
	@Published private(set) var isLoadingTranscript = false
	@Published private(set) var now = Date()
	/// The sidebar's search: matches titles at once, and what was said in each thread a moment later.
	@Published var query = "" {
		didSet { if query != oldValue { searchContent() } }
	}
	/// Threads whose messages or steps contain the query.
	@Published private(set) var contentMatches: Set<String> = []
	@Published private(set) var isSearchingContent = false
	/// The thread Zen is talking in now (the brain's saved session).
	@Published private(set) var currentId: String?

	private var timer: Timer?
	private var loadedVersion: (id: String, modified: Date)?
	private var loadedSentVersion: (sessionId: String, modified: Date?, size: Int?)?
	private var loadedSketchesVersion: (sessionId: String, modified: Date?, count: Int)?
	private var titleCache: [URL: (modified: Date, info: ThreadInfo)] = [:]
	/// Each task's last words, by transcript, rebuilt when the file changes.
	private var resultCache: [URL: (modified: Date, result: String?)] = [:]
	private var isRefreshing = false
	/// Deleted by you; their files go in a moment. A refresh in between brought them back.
	private var deletingIds: Set<String> = []
	private let queue = DispatchQueue(label: "zen.threads", qos: .userInitiated)
	/// Searchable text per transcript, rebuilt when the file changes.
	private var searchCache: [URL: (modified: Date, text: String)] = [:]
	private var searchTask: Task<Void, Never>?

	var selected: ThreadSummary? { threads.first { $0.id == selectedId } }
	var openTask: TaskSummary? { tasks.first { $0.id == openTaskId } }

	/// The thread's task with this name (the latest, if it was started twice).
	func task(named name: String, threadId: String) -> TaskSummary? {
		tasks.last { $0.threadId == threadId && $0.name.caseInsensitiveCompare(name) == .orderedSame }
	}

	private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

	/// The threads the sidebar shows, newest activity first.
	var visibleThreads: [ThreadSummary] {
		let query = trimmedQuery
		guard !query.isEmpty else { return threads }
		let taskMatches = Set(
			tasks.filter { $0.name.localizedCaseInsensitiveContains(query) }.compactMap(\.threadId))
		return threads.filter {
			$0.title.localizedCaseInsensitiveContains(query) || contentMatches.contains($0.id)
				|| taskMatches.contains($0.id)
		}
	}

	/// The tasks a thread started, newest first.
	func tasks(threadId: String) -> [TaskSummary] {
		tasks.filter { $0.threadId == threadId }.reversed()
	}

	/// Opens a task in the detail pane, selecting its thread.
	func show(task: TaskSummary) {
		if let threadId = task.threadId, threadId != selectedId { selectedId = threadId }
		openTaskId = task.id
	}

	/// Moves the selection up (-1) or down (+1) the sidebar.
	func selectAdjacent(offset: Int) {
		let visible = visibleThreads
		guard !visible.isEmpty else { return }
		let index = visible.firstIndex { $0.id == selectedId }.map { $0 + offset } ?? 0
		selectedId = visible[min(max(index, 0), visible.count - 1)].id
	}

	private func searchContent() {
		searchTask?.cancel()
		let query = trimmedQuery
		guard !query.isEmpty else {
			contentMatches = []
			isSearchingContent = false
			return
		}
		isSearchingContent = true
		searchTask = Task { [weak self] in
			try? await Task.sleep(nanoseconds: 220_000_000)  // wait for typing to pause
			guard let self, !Task.isCancelled else { return }
			// A task's words count for the thread that started it.
			let sources =
				self.threads.map { (id: $0.id, url: $0.transcriptURL, modified: $0.lastActivity) }
				+ self.tasks.compactMap { task -> (id: String, url: URL, modified: Date)? in
					guard let threadId = task.threadId, let url = task.transcriptURL, let modified = task.lastActivity
					else { return nil }
					return (threadId, url, modified)
				}
			let cache = self.searchCache
			let (matches, updated) = await withCheckedContinuation { continuation in
				self.queue.async {
					continuation.resume(returning: Self.search(query: query, sources: sources, cache: cache))
				}
			}
			guard self.timer != nil else { return }  // the window closed meanwhile
			// Keep what was read even when a newer search took over, so it doesn't read every file again.
			self.searchCache.merge(updated) { $0.modified >= $1.modified ? $0 : $1 }
			guard !Task.isCancelled else { return }
			self.contentMatches = matches
			self.isSearchingContent = false
		}
	}

	nonisolated private static func search(
		query: String, sources: [(id: String, url: URL, modified: Date)], cache: [URL: (modified: Date, text: String)]
	) -> (Set<String>, [URL: (modified: Date, text: String)]) {
		var cache = cache
		var matches: Set<String> = []
		for source in sources where !matches.contains(source.id) {
			let text: String
			if let cached = cache[source.url], cached.modified == source.modified {
				text = cached.text
			} else {
				let data = (try? Data(contentsOf: source.url, options: .mappedIfSafe)) ?? Data()
				text = TranscriptParser.parse(data: data).searchableText
				cache[source.url] = (source.modified, text)
			}
			if text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil {
				matches.insert(source.id)
			}
		}
		return (matches, cache)
	}

	func start() {
		refreshList()
		timer?.invalidate()
		let timer = Timer(timeInterval: Self.refreshSeconds, repeats: true) { [weak self] _ in
			Task { @MainActor in
				self?.now = Date()
				self?.refreshList()
			}
		}
		RunLoop.main.add(timer, forMode: .common)
		self.timer = timer
	}

	/// The window closed: stop refreshing and let go of what's only needed on screen (the open transcript with
	/// its screenshots, the search text of every thread). `start()` loads them again.
	func stop() {
		timer?.invalidate()
		timer = nil
		searchTask?.cancel()
		searchTask = nil
		query = ""
		searchCache = [:]
		transcript = nil
		sentEntries = []
		sketches = []
		loadedVersion = nil
		loadedSentVersion = nil
		loadedSketchesVersion = nil
		isLoadingTranscript = false
	}

	private func refreshList() {
		guard !isRefreshing else { return }
		isRefreshing = true
		let cache = titleCache
		let results = resultCache
		queue.async {
			let (threads, missing, cache) = Self.scan(titleCache: cache)
			let (tasks, updatedResults) = Self.scanTasks(resultCache: results)
			let current = (try? String(contentsOf: Constants.sessionFile, encoding: .utf8))?
				.trimmingCharacters(in: .whitespacesAndNewlines)
			Task { @MainActor in
				self.isRefreshing = false
				let currentId = current?.isEmpty == false ? current : nil
				if self.currentId != currentId { self.currentId = currentId }
				self.titleCache = cache
				self.resultCache = updatedResults
				let (threads, tasks) = Self.shown(threads: threads, tasks: tasks, without: self.deletingIds)
				if self.tasks != tasks { self.tasks = tasks }
				if self.threads != threads { self.threads = threads }
				self.missingCount = missing
				self.hasLoadedList = true
				if self.selectedId == nil || !threads.contains(where: { $0.id == self.selectedId }) {
					self.selectedId = threads.first?.id
				} else {
					self.loadViewed(isForced: false)
				}
			}
		}
	}

	/// Parses what's on screen (the open task, or the selected thread) again when its file changed, or
	/// always when switching.
	private func loadViewed(isForced: Bool) {
		let sessionId = openTask?.sessionId ?? selected?.id
		let viewedId = openTaskId ?? selectedId
		loadSent(sessionId: sessionId, viewedId: viewedId, isForced: isForced)
		loadSketches(sessionId: sessionId, viewedId: viewedId, isForced: isForced)
		let viewed: (id: String, url: URL, modified: Date, since: Date?)?
		if let task = openTask {
			viewed = task.transcriptURL.map { (task.id, $0, task.lastActivity ?? task.startedAt, nil) }
		} else if let thread = selected {
			let since = thread.forkedFrom == nil ? nil : thread.startedAt
			viewed = (thread.id, thread.transcriptURL, thread.lastActivity, since)
		} else {
			viewed = nil
		}
		guard let viewed else {
			transcript = nil
			loadedVersion = nil
			isLoadingTranscript = openTaskId != nil  // a task whose session hasn't started yet
			return
		}
		if !isForced, let loaded = loadedVersion, loaded.id == viewed.id, loaded.modified == viewed.modified {
			return
		}
		if isForced {
			transcript = nil
			isLoadingTranscript = true
		}
		loadedVersion = (viewed.id, viewed.modified)
		queue.async {
			let data = (try? Data(contentsOf: viewed.url)) ?? Data()
			let parsed = TranscriptParser.parse(data: data, since: viewed.since)
			Task { @MainActor in
				guard (self.openTaskId ?? self.selectedId) == viewed.id else { return }
				self.isLoadingTranscript = false
				if self.transcript != parsed { self.transcript = parsed }
			}
		}
	}

	/// Reloads `sent.jsonl` entries for the viewed thread or task when the ledger file changes or the selection switches.
	private func loadSent(sessionId: String?, viewedId: String?, isForced: Bool) {
		guard let sessionId, let viewedId else {
			sentEntries = []
			loadedSentVersion = nil
			return
		}
		let attrs = try? FileManager.default.attributesOfItem(atPath: SentLedger.file.path)
		let modified = attrs?[.modificationDate] as? Date
		let size = attrs?[.size] as? Int
		if !isForced, let loaded = loadedSentVersion,
			loaded.sessionId == sessionId, loaded.modified == modified, loaded.size == size
		{
			return
		}
		if isForced { sentEntries = [] }
		loadedSentVersion = (sessionId, modified, size)
		queue.async {
			let text = LineFile.text(of: SentLedger.file)
			let entries = SentLedger.entries(text: text, sessionId: sessionId)
			Task { @MainActor in
				guard (self.openTaskId ?? self.selectedId) == viewedId else { return }
				if self.sentEntries != entries { self.sentEntries = entries }
			}
		}
	}

	/// Reloads saved local sketches for the viewed thread or task when its sketches folder changes.
	private func loadSketches(sessionId: String?, viewedId: String?, isForced: Bool) {
		guard let sessionId, let viewedId else {
			sketches = []
			loadedSketchesVersion = nil
			return
		}
		let signature = SketchStore.directorySignature(sessionId: sessionId)
		if !isForced, let loaded = loadedSketchesVersion,
			loaded.sessionId == sessionId, loaded.modified == signature.modified, loaded.count == signature.count
		{
			return
		}
		if isForced { sketches = [] }
		loadedSketchesVersion = (sessionId, signature.modified, signature.count)
		queue.async {
			let loaded = SketchStore.load(sessionId: sessionId)
			Task { @MainActor in
				guard (self.openTaskId ?? self.selectedId) == viewedId else { return }
				if self.sketches != loaded { self.sketches = loaded }
			}
		}
	}

	// MARK: - Scanning (off the main thread)

	/// At launch: copies Zen's threads that only Claude Code still holds into ~/.pixelzen/threads.
	nonisolated static func keepThreads() {
		DispatchQueue.global(qos: .utility).async {
			adopt(sessionIds: Array(records().keys), files: transcriptFiles())
		}
	}

	nonisolated private static func records() -> [String: ThreadIndex.Record] {
		let indexText = LineFile.text(of: Constants.threadsFile)
		let logText = LineFile.text(of: Constants.logFile)
		let deleted = ThreadIndex.deletedIds(indexText: indexText)
		return ThreadIndex.merge(
			records: ThreadIndex.records(logText: logText) + ThreadIndex.records(indexText: indexText)
		).filter { !deleted.contains($0.key) }
	}

	// MARK: - Deleting

	/// The list without the threads being deleted and their tasks; a task's own session isn't a thread of the list.
	nonisolated static func shown(
		threads: [ThreadSummary], tasks: [TaskSummary], without deleting: Set<String>
	) -> ([ThreadSummary], [TaskSummary]) {
		let sessions = Set(tasks.map(\.sessionId))
		return (
			threads.filter { !sessions.contains($0.id) && !deleting.contains($0.id) },
			tasks.filter { task in task.threadId.map { !deleting.contains($0) } ?? true }
		)
	}

	/// Deletes a thread and the tasks it started from this Mac: Zen's copies, Claude Code's and Codex's transcripts, and
	/// their lines in the indexes (marked deleted, so the log can't bring them back). Call `forget(thread:)` on
	/// the brain first; the files go a moment later, once it has let go of them.
	func delete(threadId: String) {
		let taskIds = tasks.filter { $0.threadId == threadId }.map(\.id)
		let sessions = [threadId] + tasks.filter { $0.threadId == threadId }.map(\.sessionId)
		deletingIds.insert(threadId)
		threads.removeAll { $0.id == threadId }
		tasks.removeAll { $0.threadId == threadId }
		if selectedId == threadId { selectedId = visibleThreads.first?.id }
		queue.asyncAfter(deadline: .now() + 1) {
			Self.deleteFiles(sessionIds: sessions)
			SentLedger.remove(sessionIds: Set(sessions))
			let at = ISO8601DateFormatter().string(from: Date())
			LineFile.append(
				Data(#"{"sessionId":"\#(threadId)","isDeleted":true,"at":"\#(at)"}"#.utf8), to: Constants.threadsFile)
			for taskId in taskIds {
				LineFile.append(
					Data(#"{"taskId":"\#(taskId)","isDeleted":true,"at":"\#(at)"}"#.utf8), to: Constants.tasksFile)
			}
			Log.info(message: "threads: deleted \(threadId) and \(taskIds.count) task(s)")
			Task { @MainActor in self.refreshList() }
			// A scan that began before they went may still have them.
			DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self.deletingIds.remove(threadId) }
		}
	}

	nonisolated private static func deleteFiles(sessionIds: [String]) {
		let manager = FileManager.default
		let projects =
			(try? manager.contentsOfDirectory(at: Constants.claudeProjectsDirectory, includingPropertiesForKeys: nil))
			?? []
		for id in sessionIds where UUID(uuidString: id) != nil {
			for folder in [Constants.threadsDirectory] + projects {
				try? manager.removeItem(at: folder.appendingPathComponent("\(id).jsonl"))
				try? manager.removeItem(at: folder.appendingPathComponent(id))  // subagents, tool results, sketches
			}
		}
		SketchStore.delete(sessionIds: sessionIds)
		let codexHome = CodexCLI.authFile.deletingLastPathComponent()
		for file in codexTranscripts(sessionIds: sessionIds, home: codexHome) {
			try? manager.removeItem(at: file)
		}
	}

	/// Codex's own transcripts of ChatGPT conversations: sessions/2026/12/03/rollout-<time>-<id>.jsonl, or archived.
	nonisolated static func codexTranscripts(sessionIds: [String], home: URL) -> [URL] {
		let ids = sessionIds.filter { UUID(uuidString: $0) != nil }
		guard !ids.isEmpty else { return [] }
		return ["sessions", "archived_sessions"].flatMap { folder -> [URL] in
			let files = FileManager.default.enumerator(
				at: home.appendingPathComponent(folder), includingPropertiesForKeys: nil)
			return (files?.allObjects as? [URL] ?? []).filter { file in
				let name = file.lastPathComponent
				return name.hasPrefix("rollout-") && name.hasSuffix(".jsonl") && ids.contains { name.contains($0) }
			}
		}
	}

	nonisolated private static func scanTasks(resultCache: [URL: (modified: Date, result: String?)]) -> (
		[TaskSummary], [URL: (modified: Date, result: String?)]
	) {
		let text = LineFile.text(of: Constants.tasksFile)
		let files = transcriptFiles()
		var cache = resultCache
		let tasks = TaskIndex.records(text: text).map { record in
			var task = TaskSummary(
				id: record.taskId, name: record.name, threadId: record.threadId, sessionId: record.sessionId,
				startedAt: record.at, state: record.state, engine: record.engine)
			guard let url = files[record.sessionId] else { return task }
			let modified =
				((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date)
				?? record.at
			task.transcriptURL = url
			task.lastActivity = modified
			if let cached = cache[url], cached.modified == modified {
				task.result = cached.result
			} else {
				let data = (try? Data(contentsOf: url, options: .mappedIfSafe)) ?? Data()
				task.result = TranscriptParser.parse(data: data).lastReply
				cache[url] = (modified, task.result)
			}
			return task
		}
		return (tasks, cache)
	}

	nonisolated private static func scan(titleCache: [URL: (modified: Date, info: ThreadInfo)]) -> (
		[ThreadSummary], Int, [URL: (modified: Date, info: ThreadInfo)]
	) {
		let records = records()
		let files = transcriptFiles()
		adopt(sessionIds: Array(records.keys), files: files)
		var cache = titleCache
		var threads: [ThreadSummary] = []
		var missing = 0
		for record in records.values {
			guard let url = files[record.sessionId] else {
				missing += 1
				continue
			}
			let modified =
				((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date)
				?? record.at
			// Read once per change of the file: the name, the latest message and how many requests.
			let info: ThreadInfo
			if let cached = cache[url], cached.modified == modified {
				info = cached.info
			} else {
				let data = (try? Data(contentsOf: url, options: .mappedIfSafe)) ?? Data()
				info = ThreadInfo(
					transcript: TranscriptParser.parse(data: data), givenTitle: TranscriptParser.givenTitle(data: data))
				cache[url] = (modified, info)
			}
			// A task keeps the name it was given. A conversation is named for what it's about (ThreadTitle), or for
			// the day it started until something's been asked.
			let title =
				record.job != nil || record.forkedFrom != nil
				? (record.title ?? info.givenTitle ?? info.title ?? "Untitled")
				: (info.givenTitle ?? info.title ?? Format.day(date: record.at))
			threads.append(
				ThreadSummary(
					id: record.sessionId, job: record.job, forkedFrom: record.forkedFrom, startedAt: record.at,
					transcriptURL: url, title: title, lastActivity: modified, preview: info.preview,
					requestCount: info.requestCount))
		}
		return (threads.sorted { $0.lastActivity > $1.lastActivity }, missing, cache)
	}

	/// Every transcript, by session id: Zen's own copies (~/.pixelzen/threads) and the ones Claude Code keeps across
	/// all working directories. Where both exist the fuller one wins; Claude Code's never outlives its cleanup.
	nonisolated private static func transcriptFiles() -> [String: URL] {
		let manager = FileManager.default
		var files: [String: URL] = [:]
		func size(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
		let projects =
			(try? manager.contentsOfDirectory(at: Constants.claudeProjectsDirectory, includingPropertiesForKeys: nil))
			?? []
		for project in projects {
			for file in (try? manager.contentsOfDirectory(at: project, includingPropertiesForKeys: nil)) ?? []
			where file.pathExtension == "jsonl" {
				files[file.deletingPathExtension().lastPathComponent] = file
			}
		}
		let own =
			(try? manager.contentsOfDirectory(at: Constants.threadsDirectory, includingPropertiesForKeys: nil)) ?? []
		for file in own where file.pathExtension == "jsonl" {
			let id = file.deletingPathExtension().lastPathComponent
			if let theirs = files[id], size(theirs) > size(file) { continue }
			files[id] = file
		}
		return files
	}

	/// Copies Zen's threads that only Claude Code holds into ~/.pixelzen/threads, before its cleanup deletes them.
	nonisolated private static func adopt(sessionIds: [String], files: [String: URL]) {
		let manager = FileManager.default
		try? manager.createDirectory(at: Constants.threadsDirectory, withIntermediateDirectories: true)
		for id in sessionIds {
			guard let file = files[id], !file.path.hasPrefix(Constants.threadsDirectory.path) else { continue }
			let destination = Constants.threadsDirectory.appendingPathComponent("\(id).jsonl")
			guard !manager.fileExists(atPath: destination.path) else { continue }
			do {
				try manager.copyItem(at: file, to: destination)
				chmod(destination.path, 0o600)
			} catch {
				Log.info(message: "threads: couldn't keep \(id): \(error)")
			}
		}
	}
}

/// What the thread list shows of a transcript, read when the file changes.
struct ThreadInfo: Equatable {
	/// What it's about (ThreadTitle), from its requests.
	var title: String?
	/// A name set on the thread itself (a task's, or one given by hand).
	var givenTitle: String?
	var preview: String?
	var requestCount = 0

	init(title: String? = nil, givenTitle: String? = nil, preview: String? = nil, requestCount: Int = 0) {
		self.title = title
		self.givenTitle = givenTitle
		self.preview = preview
		self.requestCount = requestCount
	}

	init(transcript: ThreadTranscript, givenTitle: String?) {
		var requests: [String] = []
		var last: String?
		for item in transcript.items where !item.isInherited {
			switch item.kind {
			case .user(let text, _) where !text.isEmpty:
				requests.append(text)
				last = "You: " + text
			case .assistant(let text) where !text.isEmpty:
				last = "Zen: " + text
			default: break
			}
		}
		self.init(
			title: ThreadTitle.make(requests: requests), givenTitle: givenTitle,
			preview: last.map { $0.replacingOccurrences(of: "\n", with: " ") }.map { String($0.prefix(140)) },
			requestCount: requests.count)
	}
}
