import AppKit
import ApplicationServices
import Foundation
import PDFKit

struct BrowserDocumentIdentity: Equatable, Sendable {
	// Keep the original address local. The model only sees the redacted address.
	let address: String
	let title: String
	let pid: pid_t
	let window: CFHashCode
}

/// A local document or web page read on this Mac (docs/zen/SHOW-ME-PLAN.md §10).
struct DocumentContent: Equatable, Sendable {
	enum Kind: String, Equatable, Sendable {
		case pdf
		case richText
		case markdown
		case csv
		case plainText
		case webPage
	}

	struct Section: Equatable, Sendable {
		/// 1-based section number, matching the outline and `read_document({ section })`.
		var number: Int
		var title: String
		var body: String
		/// Inclusive 1-based page range for PDF sections.
		var pages: ClosedRange<Int>? = nil
	}

	/// Display name, e.g. "Q4-report.pdf" or a web page's title.
	var title: String
	/// Local path (`~` for home) or redacted page address, when known.
	var path: String?
	var kind: Kind
	/// Total pages for PDFs.
	var pageCount: Int?
	/// Sections in document order (1-based). Empty when `notice` explains why no text could be extracted.
	var sections: [Section]
	/// True when a very large file or web page was capped at the read limit.
	var isTruncated: Bool = false
	/// Non-nil when the document could not yield text (e.g. a scanned PDF).
	var notice: String? = nil
	var browserIdentity: BrowserDocumentIdentity? = nil
	/// A local handle for this reading, so two URLs that redact to the same address cannot be confused.
	var browserReference: UUID? = nil
	/// The app showing the document, when read from the front window (e.g. "Preview", "Safari").
	var app: String? = nil

	var sectionPath: String? {
		if kind == .webPage { return browserReference.map { "browser:\($0.uuidString)" } }
		return path
	}

	/// One short line for the log: metadata only, never document text.
	var logLine: String {
		var parts = [kind.rawValue]
		if let pageCount { parts.append("\(pageCount) \(pageCount == 1 ? "page" : "pages")") }
		if notice != nil {
			parts.append("scan")
		} else {
			parts.append("\(sections.count) \(sections.count == 1 ? "section" : "sections")")
		}
		if isTruncated { parts.append("truncated") }
		return parts.joined(separator: " · ")
	}
}

/// Errors returned when a document cannot be read.
enum DocumentReaderError: Error, Equatable, Sendable {
	case blocked(app: String)
	case noAccessibility
	case noFrontDocument
	case fileNotFound(path: String)
	case unsupportedFormat(name: String, hint: String?)
	case unreadable(name: String)
	case sectionOutOfRange(requested: Int, total: Int)
	case ambiguousSection

	var message: String {
		switch self {
		case .blocked(let app):
			return "PixelZen is set never to look at \(app)."
		case .noAccessibility:
			return "Zen can't read the document in front yet: it needs Accessibility permission. "
				+ "Tell the user to enable Zen in System Settings, Privacy & Security, Accessibility."
		case .noFrontDocument:
			return "No document or web page was found in front to read."
		case .fileNotFound(let path):
			return "Couldn't find a readable file at \(path)."
		case .unsupportedFormat(let name, let hint):
			return "Can't read \(name) directly; \(hint ?? "I can look at the window instead.")"
		case .unreadable(let name):
			return "Couldn't read \(name)."
		case .sectionOutOfRange(let requested, let total):
			let word = total == 1 ? "section" : "sections"
			return "Section \(requested) is out of range. This document has \(total) \(word) (1–\(total))."
		case .ambiguousSection:
			return
				"Zen couldn't verify the document for that section. Pass the path from the document note, or read the intended document again."
		}
	}

	var controlError: ControlError {
		switch self {
		case .noAccessibility: return ControlError(message: message, needs: .accessibility)
		default: return ControlError(message: message)
		}
	}
}

// MARK: - Section Splitting (pure)

/// Splits raw documents of each supported format into bounded, numbered sections.
enum DocumentSectioner {
	static let defaultMaxSectionChars = 4_500
	static let defaultPagesPerSection = 4

	/// Groups PDF pages into numbered sections. Small PDFs (up to 6 pages) keep 1 page per section; longer PDFs group
	/// up to `pagesPerSection` consecutive pages, flushing early when a group reaches `maxSectionChars`.
	static func splitPDF(
		pages: [String],
		pagesPerSection: Int = defaultPagesPerSection,
		maxSectionChars: Int = defaultMaxSectionChars
	) -> [DocumentContent.Section] {
		guard !pages.isEmpty else { return [] }
		let groupLimit = pages.count <= 6 ? 1 : max(1, pagesPerSection)
		var sections: [DocumentContent.Section] = []
		var groupStart = 1
		var groupEnd = 1
		var groupParts: [String] = []
		var groupChars = 0
		var firstLineHeading: String?

		func flush() {
			guard !groupParts.isEmpty else { return }
			let body = groupParts.joined(separator: "\n\n")
			let pageLabel = groupStart == groupEnd ? "p. \(groupStart)" : "pp. \(groupStart)–\(groupEnd)"
			let title: String
			if let heading = firstLineHeading, !heading.isEmpty {
				title = "\(heading) (\(pageLabel))"
			} else {
				title = groupStart == groupEnd ? "Page \(groupStart)" : "Pages \(groupStart)–\(groupEnd)"
			}
			let range = groupStart...groupEnd
			if body.count > maxSectionChars * 2 {
				let pieces = splitOversizedText(body, maxChars: maxSectionChars)
				for (idx, piece) in pieces.enumerated() {
					let partTitle = pieces.count == 1 ? title : "\(title) (part \(idx + 1))"
					sections.append(
						DocumentContent.Section(
							number: sections.count + 1, title: partTitle, body: piece, pages: range))
				}
			} else {
				sections.append(
					DocumentContent.Section(number: sections.count + 1, title: title, body: body, pages: range))
			}
			groupParts = []
			groupChars = 0
			firstLineHeading = nil
		}

		for (index, rawPage) in pages.enumerated() {
			let pageNumber = index + 1
			let cleaned = normalizeNewlines(rawPage).trimmingCharacters(in: .whitespacesAndNewlines)
			guard !cleaned.isEmpty else { continue }
			let marked = "[Page \(pageNumber)]\n\(cleaned)"
			let currentPageCount = groupParts.isEmpty ? 0 : (pageNumber - groupStart)
			if !groupParts.isEmpty, currentPageCount >= groupLimit || groupChars + marked.count > maxSectionChars {
				flush()
			}
			if groupParts.isEmpty {
				groupStart = pageNumber
				firstLineHeading = inferredTitle(from: cleaned, limit: 60)
			}
			groupEnd = pageNumber
			groupParts.append(marked)
			groupChars += marked.count + 2
		}
		flush()
		return sections
	}

	/// Splits Markdown by ATX (`#`–`######`) and Setext (`===` / `---`) headings, ignoring fenced code blocks.
	static func splitMarkdown(_ text: String, maxSectionChars: Int = defaultMaxSectionChars)
		-> [DocumentContent.Section]
	{
		let normalized = normalizeNewlines(text)
		let lines = normalized.components(separatedBy: "\n")
		var rawSections: [(title: String, body: String)] = []
		var currentTitle: String?
		var currentLines: [String] = []
		var inFence = false
		var fenceChar: Character = "`"
		var index = 0

		func flush() {
			let body = currentLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
			if let title = currentTitle {
				if !title.isEmpty || !body.isEmpty {
					rawSections.append((title: title, body: body.isEmpty ? title : body))
				}
			} else if !body.isEmpty {
				rawSections.append((title: inferredTitle(from: body, limit: 60) ?? "Overview", body: body))
			}
			currentLines = []
		}

		while index < lines.count {
			let line = lines[index]
			let trimmed = line.trimmingCharacters(in: .whitespaces)
			if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
				let marker = trimmed.first!
				if !inFence {
					inFence = true
					fenceChar = marker
				} else if marker == fenceChar {
					inFence = false
				}
				currentLines.append(line)
				index += 1
				continue
			}

			if !inFence, let heading = parseATXHeading(trimmed) {
				flush()
				currentTitle = heading
				index += 1
				continue
			}

			if !inFence, !trimmed.isEmpty, index + 1 < lines.count,
				isSetextUnderline(lines[index + 1].trimmingCharacters(in: .whitespaces))
			{
				flush()
				currentTitle = trimmed
				index += 2
				continue
			}

			currentLines.append(line)
			index += 1
		}
		flush()

		if rawSections.isEmpty { return [] }
		return buildCappedSections(from: rawSections, maxSectionChars: maxSectionChars)
	}

	/// Splits rich text (DOCX, RTF, DOC, ODT, HTML) by paragraphs with heading-like lines, capped at `maxSectionChars`.
	static func splitRichText(_ text: String, maxSectionChars: Int = defaultMaxSectionChars)
		-> [DocumentContent.Section]
	{
		let normalized = normalizeNewlines(text)
		let lines = normalized.components(separatedBy: "\n")
		var rawSections: [(title: String, body: String)] = []
		var currentTitle: String?
		var currentLines: [String] = []

		func flush() {
			let body = currentLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
			guard !body.isEmpty || currentTitle != nil else { return }
			let title = currentTitle ?? inferredTitle(from: body, limit: 60) ?? "Section \(rawSections.count + 1)"
			rawSections.append((title: title, body: body.isEmpty ? title : body))
			currentLines = []
		}

		for (idx, line) in lines.enumerated() {
			let trimmed = line.trimmingCharacters(in: .whitespaces)
			let prevBlank = idx == 0 || lines[idx - 1].trimmingCharacters(in: .whitespaces).isEmpty
			let nextNonEmpty = ((idx + 1)..<lines.count).first {
				!lines[$0].trimmingCharacters(in: .whitespaces).isEmpty
			}
			let hasBodyAfter = nextNonEmpty != nil
			if isHeadingLike(trimmed, precededByBreak: prevBlank, hasFollowingContent: hasBodyAfter) {
				let hasAccumulatedBody = currentLines.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
				if hasAccumulatedBody || currentTitle != nil {
					flush()
				}
				currentTitle = trimmed.hasSuffix(":") ? String(trimmed.dropLast()) : trimmed
				continue
			}
			currentLines.append(line)
		}
		flush()

		guard !rawSections.isEmpty else { return [] }
		return buildCappedSections(from: rawSections, maxSectionChars: maxSectionChars)
	}

	/// Splits CSV/TSV text into row chunks, keeping the header row at the top of every section.
	static func splitCSV(
		_ text: String,
		maxSectionChars: Int = defaultMaxSectionChars,
		maxRowsPerSection: Int = 80
	) -> [DocumentContent.Section] {
		let lines = normalizeNewlines(text).components(separatedBy: "\n").filter {
			!$0.trimmingCharacters(in: .whitespaces).isEmpty
		}
		guard let header = lines.first else { return [] }
		let rows = Array(lines.dropFirst())
		if rows.isEmpty {
			return [DocumentContent.Section(number: 1, title: "Header", body: header)]
		}

		let headerPrefix = "Header: \(header)\n"
		let effectiveLimit = max(500, maxSectionChars - headerPrefix.count)
		var sections: [DocumentContent.Section] = []
		var chunk: [String] = []
		var chunkChars = 0
		var startRow = 1

		func flush(endRow: Int) {
			guard !chunk.isEmpty else { return }
			let title = startRow == endRow ? "Row \(startRow)" : "Rows \(startRow)–\(endRow)"
			let body = headerPrefix + chunk.joined(separator: "\n")
			sections.append(DocumentContent.Section(number: sections.count + 1, title: title, body: body))
			chunk = []
			chunkChars = 0
		}

		for (idx, row) in rows.enumerated() {
			let rowNumber = idx + 1
			if !chunk.isEmpty, chunk.count >= maxRowsPerSection || chunkChars + row.count + 1 > effectiveLimit {
				flush(endRow: rowNumber - 1)
				startRow = rowNumber
			}
			chunk.append(row)
			chunkChars += row.count + 1
		}
		flush(endRow: rows.count)
		return sections
	}

	/// Splits plain text by blank-line blocks grouped up to `maxSectionChars`.
	static func splitPlainText(_ text: String, maxSectionChars: Int = defaultMaxSectionChars)
		-> [DocumentContent.Section]
	{
		let normalized = normalizeNewlines(text).trimmingCharacters(in: .whitespacesAndNewlines)
		guard !normalized.isEmpty else { return [] }
		let blocks = splitBlankLineBlocks(normalized)
		var sections: [DocumentContent.Section] = []
		var group: [String] = []
		var groupChars = 0

		func flush() {
			guard !group.isEmpty else { return }
			let body = group.joined(separator: "\n\n")
			let title = inferredTitle(from: body, limit: 60) ?? "Part \(sections.count + 1)"
			sections.append(DocumentContent.Section(number: sections.count + 1, title: title, body: body))
			group = []
			groupChars = 0
		}

		for block in blocks {
			if block.count > maxSectionChars {
				flush()
				for piece in splitOversizedText(block, maxChars: maxSectionChars) {
					let title = inferredTitle(from: piece, limit: 60) ?? "Part \(sections.count + 1)"
					sections.append(DocumentContent.Section(number: sections.count + 1, title: title, body: piece))
				}
				continue
			}
			if !group.isEmpty, groupChars + block.count + 2 > maxSectionChars {
				flush()
			}
			group.append(block)
			groupChars += block.count + 2
		}
		flush()
		return sections
	}

	/// Splits web page blocks collected via Accessibility (`AXHeading` as section boundaries).
	static func splitWebPage(
		blocks: [(isHeading: Bool, text: String)],
		maxSectionChars: Int = defaultMaxSectionChars
	) -> [DocumentContent.Section] {
		let cleaned = blocks.compactMap { block -> (isHeading: Bool, text: String)? in
			let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
			return text.isEmpty ? nil : (block.isHeading, text)
		}
		guard !cleaned.isEmpty else { return [] }
		let hasHeadings = cleaned.contains { $0.isHeading }
		guard hasHeadings else {
			return splitPlainText(cleaned.map(\.text).joined(separator: "\n\n"), maxSectionChars: maxSectionChars)
		}
		var rawSections: [(title: String, body: String)] = []
		var currentTitle: String?
		var currentParts: [String] = []

		func flush() {
			let body = currentParts.joined(separator: "\n")
			if let title = currentTitle {
				rawSections.append((title: title, body: body.isEmpty ? title : body))
			} else if !body.isEmpty {
				rawSections.append((title: inferredTitle(from: body, limit: 60) ?? "Overview", body: body))
			}
			currentParts = []
		}

		for block in cleaned {
			if block.isHeading {
				flush()
				currentTitle = UIElements.cleaned(block.text, limit: 80) ?? block.text
			} else {
				currentParts.append(block.text)
			}
		}
		flush()
		return buildCappedSections(from: rawSections, maxSectionChars: maxSectionChars)
	}

	/// Pure, off-main HTML-to-Markdown-like text conversion (strips scripts/styles and preserves `<h1>`–`<h6>` headings).
	static func extractHTMLText(_ html: String) -> String {
		var s = normalizeNewlines(html)
		for tag in ["script", "style", "noscript", "head"] {
			s = s.replacingOccurrences(
				of: "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>", with: "",
				options: [.regularExpression, .caseInsensitive])
		}
		s = s.replacingOccurrences(
			of: "<h([1-6])\\b[^>]*>([\\s\\S]*?)</h\\1>", with: "\n\n# $2\n\n",
			options: [.regularExpression, .caseInsensitive])
		s = s.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
		s = s.replacingOccurrences(
			of: "</?(p|div|li|tr|section|article|header|footer|blockquote)\\b[^>]*>", with: "\n",
			options: [.regularExpression, .caseInsensitive])
		s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
		s = decodeHTMLEntities(s)
		return s.trimmingCharacters(in: .whitespacesAndNewlines)
	}

	// MARK: Helpers

	static func normalizeNewlines(_ text: String) -> String {
		text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
	}

	private static func parseATXHeading(_ trimmed: String) -> String? {
		guard trimmed.hasPrefix("#") else { return nil }
		let hashes = trimmed.prefix(while: { $0 == "#" })
		guard (1...6).contains(hashes.count) else { return nil }
		let rest = trimmed.dropFirst(hashes.count)
		guard let first = rest.first, first == " " || first == "\t" else { return nil }
		var title = rest.trimmingCharacters(in: .whitespaces)
		while title.hasSuffix("#") { title.removeLast() }
		title = title.trimmingCharacters(in: .whitespaces)
		return title.isEmpty ? nil : title
	}

	private static func isSetextUnderline(_ trimmed: String) -> Bool {
		guard trimmed.count >= 3 else { return false }
		return trimmed.allSatisfy { $0 == "=" } || trimmed.allSatisfy { $0 == "-" }
	}

	static func isHeadingLike(_ trimmed: String, precededByBreak: Bool, hasFollowingContent: Bool) -> Bool {
		guard hasFollowingContent, trimmed.count >= 2, trimmed.count <= 90 else { return false }
		guard !trimmed.hasSuffix(","), !trimmed.hasSuffix(";") else { return false }
		if trimmed.hasPrefix("- ") || trimmed.hasPrefix("• ") || trimmed.hasPrefix("* ") { return false }

		// Numbered or labeled headings: "1. Introduction", "2.3 Risk Factors", "Chapter 2 ...", "Section 4 ..."
		if trimmed.range(
			of: #"^((\d+(\.\d+)*\.?)|(chapter|section|part|appendix)\s+[a-z0-9]+[.:]?)\s+\S"#,
			options: [.regularExpression, .caseInsensitive]
		) != nil, !trimmed.hasSuffix(".") {
			return true
		}

		// ALL CAPS heading (at least 3 letters, no lowercase letters).
		let letters = trimmed.unicodeScalars.filter { CharacterSet.letters.contains($0) }
		if letters.count >= 3, trimmed.count <= 65,
			letters.allSatisfy({ CharacterSet.uppercaseLetters.contains($0) })
		{
			return true
		}

		let words = trimmed.split(whereSeparator: { $0.isWhitespace })
		// Short colon heading: "Next Steps:"
		if trimmed.hasSuffix(":"), words.count <= 7, trimmed.count <= 60,
			let first = trimmed.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(first)
		{
			return true
		}

		// Title Case standalone line (preceded by a break, no terminal sentence punctuation).
		if precededByBreak, words.count <= 9, !trimmed.hasSuffix("."), !trimmed.hasSuffix("?"), !trimmed.hasSuffix("!"),
			!trimmed.contains(". "),
			let first = trimmed.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(first)
		{
			let significant = words.filter { $0.count > 3 }
			if significant.isEmpty {
				return words.allSatisfy { word in
					word.unicodeScalars.first.map { CharacterSet.uppercaseLetters.contains($0) } ?? false
				}
			}
			let capitalized = significant.filter { word in
				word.unicodeScalars.first.map { CharacterSet.uppercaseLetters.contains($0) } ?? false
			}
			return capitalized.count * 10 >= significant.count * 7
		}

		return false
	}

	private static func buildCappedSections(
		from rawSections: [(title: String, body: String)],
		maxSectionChars: Int
	) -> [DocumentContent.Section] {
		var result: [DocumentContent.Section] = []
		for raw in rawSections {
			if raw.body.count <= maxSectionChars {
				result.append(DocumentContent.Section(number: result.count + 1, title: raw.title, body: raw.body))
			} else {
				let pieces = splitOversizedText(raw.body, maxChars: maxSectionChars)
				for (idx, piece) in pieces.enumerated() {
					let title = pieces.count == 1 ? raw.title : "\(raw.title) (part \(idx + 1))"
					result.append(DocumentContent.Section(number: result.count + 1, title: title, body: piece))
				}
			}
		}
		return result
	}

	private static func splitBlankLineBlocks(_ text: String) -> [String] {
		var blocks: [String] = []
		var current: [String] = []
		for line in text.components(separatedBy: "\n") {
			if line.trimmingCharacters(in: .whitespaces).isEmpty {
				if !current.isEmpty {
					blocks.append(current.joined(separator: "\n"))
					current = []
				}
			} else {
				current.append(line)
			}
		}
		if !current.isEmpty { blocks.append(current.joined(separator: "\n")) }
		return blocks
	}

	private static func splitOversizedText(_ text: String, maxChars: Int) -> [String] {
		let limit = max(200, maxChars)
		guard text.count > limit else { return [text] }
		var pieces: [String] = []
		var current = ""
		for line in text.components(separatedBy: "\n") {
			if line.count > limit {
				if !current.isEmpty {
					pieces.append(current)
					current = ""
				}
				var start = line.startIndex
				while start < line.endIndex {
					let end = line.index(start, offsetBy: limit, limitedBy: line.endIndex) ?? line.endIndex
					pieces.append(String(line[start..<end]))
					start = end
				}
				continue
			}
			if !current.isEmpty, current.count + line.count + 1 > limit {
				pieces.append(current)
				current = line
			} else {
				current = current.isEmpty ? line : current + "\n" + line
			}
		}
		if !current.isEmpty { pieces.append(current) }
		return pieces
	}

	private static func inferredTitle(from text: String, limit: Int) -> String? {
		for line in text.components(separatedBy: "\n") {
			let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
			guard !trimmed.isEmpty, !trimmed.hasPrefix("[Page ") else { continue }
			return UIElements.cleaned(trimmed, limit: limit)
		}
		return nil
	}

	private static func decodeHTMLEntities(_ text: String) -> String {
		var out = text
		let named: [(String, String)] = [
			("&nbsp;", " "), ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
			("&apos;", "'"), ("&mdash;", "—"), ("&ndash;", "–"),
		]
		for (entity, replacement) in named {
			out = out.replacingOccurrences(of: entity, with: replacement)
		}
		return out
	}
}

// MARK: - Section Picking (pure)

/// Deterministic, local-only relevance scoring and budget packing for long documents.
enum DocumentPicker {
	struct Picked: Equatable, Sendable {
		/// Formatted outline entries, e.g. "1. Executive Summary (pp. 1–4)".
		var outline: [String]
		/// Number of outline entries omitted when a massive document has hundreds of sections.
		var omittedOutlineCount: Int
		/// Selected sections, sorted in ascending document order.
		var sections: [DocumentContent.Section]
		/// Number of sections not included due to `budget`.
		var omittedSectionCount: Int
	}

	static let defaultBudget = 12_000
	static let defaultMaxOutlineChars = 2_500

	private static let stopwords: Set<String> = [
		"the", "and", "for", "that", "this", "with", "from", "what", "where", "when", "how", "why", "who", "which",
		"does", "did", "are", "was", "were", "have", "has", "had", "about", "into", "your", "they", "them", "their",
		"there", "here", "will", "would", "could", "should", "can", "not", "but", "all", "any", "its", "our", "you",
		"say", "says", "tell", "document", "file", "page", "pages", "section", "sections", "pdf", "doc", "read",
		"please", "give", "show", "find", "check", "look", "summarize", "summary", "explain", "overview", "whole",
		"been", "being", "than", "then", "also", "just", "more", "most", "some", "such", "only", "over", "very",
	]

	/// Picks the outline and best-matching sections for `question` within `budget` characters.
	static func pick(
		question: String,
		sections: [DocumentContent.Section],
		budget: Int = defaultBudget,
		maxOutlineChars: Int = defaultMaxOutlineChars
	) -> Picked {
		guard !sections.isEmpty else {
			return Picked(outline: [], omittedOutlineCount: 0, sections: [], omittedSectionCount: 0)
		}
		let effectiveBudget = max(400, budget)
		let fullOutline = sections.map { "\($0.number). \($0.title)" }
		let fullOutlineChars = fullOutline.reduce(0) { $0 + $1.count + 1 }

		// If the entire document (outline + every section) fits within the budget, include all sections.
		let allSectionsChars = sections.reduce(0) { $0 + sectionFormattedLength($1) }
		if fullOutlineChars + allSectionsChars <= effectiveBudget {
			return Picked(outline: fullOutline, omittedOutlineCount: 0, sections: sections, omittedSectionCount: 0)
		}

		let scores = scoreSections(question: question, sections: sections)
		let hasPositiveScore = scores.contains { $0.score > 0 }
		let ranked: [DocumentContent.Section]
		if hasPositiveScore {
			ranked = scores.sorted { a, b in
				if a.score != b.score { return a.score > b.score }
				return a.section.number < b.section.number
			}.map(\.section)
		} else {
			// General or empty question ("summarize this"): take from the beginning in order.
			ranked = sections
		}

		// Reserve budget for outline first, then pack top-ranked sections.
		let outlineReserve = min(fullOutlineChars, maxOutlineChars, effectiveBudget / 3)
		var remaining = max(250, effectiveBudget - outlineReserve)
		var chosen: [DocumentContent.Section] = []

		for section in ranked {
			let needed = sectionFormattedLength(section)
			if needed <= remaining {
				chosen.append(section)
				remaining -= needed
			} else if chosen.isEmpty {
				// Even the top match exceeds remaining budget: include a truncated slice rather than nothing.
				let overhead = sectionHeaderLength(section) + 64
				let allowedBody = max(120, remaining - overhead)
				let clipped = String(section.body.prefix(allowedBody)).trimmingCharacters(in: .whitespacesAndNewlines)
				var trimmed = section
				trimmed.body = "\(clipped)… (truncated; read section \(section.number) with the path from the header)"
				chosen.append(trimmed)
				remaining = 0
				break
			}
		}

		chosen.sort { $0.number < $1.number }
		let chosenNumbers = Set(chosen.map(\.number))
		let (outline, omittedOutline) = buildBoundedOutline(
			sections: sections, chosenNumbers: chosenNumbers, maxChars: max(200, outlineReserve))
		return Picked(
			outline: outline, omittedOutlineCount: omittedOutline, sections: chosen,
			omittedSectionCount: max(0, sections.count - chosen.count))
	}

	/// Scores every section against `question` using deterministic word overlap, IDF weighting, title boost, bigrams,
	/// and explicit section/page references.
	static func scoreSections(question: String, sections: [DocumentContent.Section]) -> [(
		section: DocumentContent.Section, score: Double
	)] {
		let queryTokens = tokenize(question)
		let uniqueQuery = Array(Set(queryTokens))
		let queryBigrams = bigrams(of: queryTokens)
		let explicitSections = referencedNumbers(in: question, pattern: #"\b(?:section|part)\s+(\d+)\b"#)
		let explicitPages = referencedNumbers(in: question, pattern: #"\b(?:page|pages|pp?\.?)\s+(\d+)\b"#)

		// Pre-tokenize each section once.
		let prepared:
			[(
				section: DocumentContent.Section, titleCounts: [String: Int], bodyCounts: [String: Int],
				titleLower: String, bodyLower: String
			)] = sections.map { section in
				let titleTokens = tokenize(section.title)
				let bodyTokens = tokenize(section.body)
				return (
					section,
					frequencyMap(titleTokens),
					frequencyMap(bodyTokens),
					section.title.lowercased(),
					section.body.lowercased()
				)
			}

		// Document frequency across sections for IDF weighting.
		var docFreq: [String: Int] = [:]
		for term in uniqueQuery {
			var count = 0
			for item in prepared where item.titleCounts[term] != nil || item.bodyCounts[term] != nil {
				count += 1
			}
			docFreq[term] = count
		}

		let totalDocs = Double(sections.count)
		return prepared.map { item in
			var score = 0.0
			if explicitSections.contains(item.section.number) { score += 100.0 }
			if let range = item.section.pages, explicitPages.contains(where: { range.contains($0) }) {
				score += 100.0
			}

			var distinctMatched = 0
			for term in uniqueQuery {
				let titleTF = item.titleCounts[term] ?? 0
				let bodyTF = item.bodyCounts[term] ?? 0
				guard titleTF > 0 || bodyTF > 0 else { continue }
				distinctMatched += 1
				let idf = 1.0 + log((totalDocs + 1.0) / Double((docFreq[term] ?? 0) + 1))
				if titleTF > 0 {
					score += 4.0 * Double(min(titleTF, 3)) * idf
				}
				if bodyTF > 0 {
					score += (1.0 + log(Double(min(bodyTF, 20)))) * idf
				}
			}

			if distinctMatched > 1 {
				score += Double(distinctMatched) * 1.5
			}

			for phrase in queryBigrams {
				if item.titleLower.contains(phrase) { score += 5.0 }
				if item.bodyLower.contains(phrase) { score += 2.0 }
			}

			return (item.section, score)
		}
	}

	// MARK: Helpers

	private static func sectionHeaderLength(_ section: DocumentContent.Section) -> Int {
		"Section \(section.number): \(section.title)\n".count
	}

	private static func sectionFormattedLength(_ section: DocumentContent.Section) -> Int {
		sectionHeaderLength(section) + section.body.count + 2
	}

	private static func buildBoundedOutline(
		sections: [DocumentContent.Section],
		chosenNumbers: Set<Int>,
		maxChars: Int
	) -> (lines: [String], omitted: Int) {
		let all = sections.map { "\($0.number). \($0.title)" }
		let totalChars = all.reduce(0) { $0 + $1.count + 1 }
		if totalChars <= maxChars { return (all, 0) }

		// Always keep picked sections, plus as many leading and trailing outline entries as fit.
		var kept = Set<Int>()
		var used = 0
		func tryKeep(_ index: Int) {
			guard !kept.contains(index) else { return }
			let cost = all[index].count + 1
			if used + cost <= maxChars || kept.isEmpty {
				kept.insert(index)
				used += cost
			}
		}

		for (idx, section) in sections.enumerated() where chosenNumbers.contains(section.number) {
			tryKeep(idx)
		}
		for idx in 0..<min(5, sections.count) { tryKeep(idx) }
		if sections.count > 1 { tryKeep(sections.count - 1) }
		for idx in 0..<sections.count where used < maxChars { tryKeep(idx) }

		let sorted = kept.sorted()
		var lines: [String] = []
		var previous: Int?
		for idx in sorted {
			if let prev = previous, idx > prev + 1 { lines.append("…") }
			lines.append(all[idx])
			previous = idx
		}
		return (lines, max(0, sections.count - kept.count))
	}

	static func tokenize(_ text: String) -> [String] {
		let lower = text.lowercased()
		var tokens: [String] = []
		var current = ""
		for scalar in lower.unicodeScalars {
			if CharacterSet.alphanumerics.contains(scalar) {
				current.unicodeScalars.append(scalar)
			} else if !current.isEmpty {
				if let normalized = normalizeToken(current) { tokens.append(normalized) }
				current = ""
			}
		}
		if !current.isEmpty, let normalized = normalizeToken(current) { tokens.append(normalized) }
		return tokens
	}

	private static func normalizeToken(_ raw: String) -> String? {
		guard raw.count >= 2, !stopwords.contains(raw) else { return nil }
		var word = raw
		if word.count > 4, word.hasSuffix("ies") {
			word = String(word.dropLast(3)) + "y"
		} else if word.count > 4,
			word.hasSuffix("ses") || word.hasSuffix("xes") || word.hasSuffix("zes") || word.hasSuffix("ches")
				|| word.hasSuffix("shes")
		{
			word = String(word.dropLast(2))
		} else if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss"), !word.hasSuffix("us"),
			!word.hasSuffix("is")
		{
			word = String(word.dropLast())
		}
		return stopwords.contains(word) ? nil : word
	}

	private static func frequencyMap(_ tokens: [String]) -> [String: Int] {
		var map: [String: Int] = [:]
		for token in tokens { map[token, default: 0] += 1 }
		return map
	}

	private static func bigrams(of tokens: [String]) -> [String] {
		guard tokens.count >= 2 else { return [] }
		return (0..<(tokens.count - 1)).map { "\(tokens[$0]) \(tokens[$0 + 1])" }
	}

	private static func referencedNumbers(in text: String, pattern: String) -> Set<Int> {
		guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
		let range = NSRange(text.startIndex..., in: text)
		var numbers: Set<Int> = []
		for match in regex.matches(in: text, range: range) {
			if let groupRange = Range(match.range(at: 1), in: text), let value = Int(text[groupRange]) {
				numbers.insert(value)
			}
		}
		return numbers
	}
}

// MARK: - Document Context (pure helper for Controller integration)

/// Pure formatting helpers for attaching the document in front to a request and showing what was read in the island
/// (docs/zen/SHOW-ME-PLAN.md §10).
enum DocumentContext {
	/// How a document note begins, so `TranscriptParser` can recognize it.
	static let opening = "Document: "

	/// Short summary of the document for the island and the sent ledger, e.g. "Q4-report.pdf, 38 pages".
	static func summary(for document: DocumentContent) -> String {
		if let pages = document.pageCount {
			return "\(document.title), \(pages) \(pages == 1 ? "page" : "pages")"
		}
		if document.sections.count > 1 {
			return "\(document.title), \(document.sections.count) sections"
		}
		return document.title
	}

	/// A short line for the island, e.g. "Read Q4-report.pdf, 38 pages."
	static func islandLine(for document: DocumentContent) -> String {
		"Read \(summary(for: document))."
	}

	/// What the sent ledger records when this document (or one section of it) goes to the engine.
	static func sentItem(for document: DocumentContent, section: Int? = nil) -> SentItem {
		let detail = section.map { "\(document.title), section \($0)" } ?? summary(for: document)
		return SentItem(kind: .document, app: document.app, detail: detail)
	}

	/// The bracketed header line, e.g. "[Document: Q4-report.pdf, 38 pages]".
	static func header(for document: DocumentContent) -> String {
		let title = UIElements.cleaned(document.title, limit: .max) ?? "Untitled"
		var details = title
		if let pages = document.pageCount {
			details += ", \(pages) \(pages == 1 ? "page" : "pages")"
		} else if document.sections.count > 1 {
			details += ", \(document.sections.count) sections"
		}
		let encoder = JSONEncoder()
		encoder.outputFormatting = .withoutEscapingSlashes
		if let path = document.sectionPath, let literal = try? encoder.encode(path) {
			details += " · path: \(String(decoding: literal, as: UTF8.self))"
		}
		if document.kind == .webPage, let address = document.path, let literal = try? encoder.encode(address) {
			details += " · page: \(String(decoding: literal, as: UTF8.self))"
		}
		return "[\(opening)\(details)]"
	}

	/// Pure heuristic for whether `question` likely refers to a document in front.
	static func isAboutDocument(_ question: String) -> Bool {
		let lower = question.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
		guard !lower.isEmpty else { return false }
		let patterns = [
			#"\b(this|the)\s+(doc|document|pdf|file|report|paper|article|page|contract|spreadsheet|csv|deck|draft|memo|letter|agreement|policy|manual|guide|book|chapter|table)\b"#,
			#"\b(summarize|summary|tldr|tl;dr|key points|main points|takeaways)\b"#,
			#"\b(page|pages|section|chapter)\s+\d+\b"#,
			#"\b(in this|in here|what does this say|what'?s in this|explain this|read this)\b"#,
		]
		return patterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
	}

	/// One bracketed paragraph (no blank lines inside, matching `ContextPack.note` and `TranscriptParser.splitNotes`)
	/// containing the document header, outline, and best-matching sections for `question` within `budget` characters.
	static func note(
		question: String,
		document: DocumentContent,
		budget: Int = DocumentPicker.defaultBudget
	) -> String? {
		let titleLine = header(for: document)
		if let notice = document.notice {
			DocumentReader.remember(document)
			return ContextPack.flattened([titleLine, notice, "[End of document]"].joined(separator: "\n"))
		}
		guard !document.sections.isEmpty else { return nil }

		var prefixLines = [titleLine]
		if document.isTruncated { prefixLines.append("(Large file: showing the first portion read locally.)") }
		let overhead = prefixLines.reduce(0) { $0 + $1.count + 1 } + 110
		let picked = DocumentPicker.pick(
			question: question, sections: document.sections, budget: max(400, budget - overhead))

		var lines = prefixLines
		if document.sections.count > 1, !picked.outline.isEmpty {
			lines.append("Outline:")
			lines.append(contentsOf: picked.outline)
			if picked.omittedOutlineCount > 0 {
				lines.append("(... \(picked.omittedOutlineCount) more sections)")
			}
		}
		for section in picked.sections {
			lines.append("Section \(section.number): \(section.title)")
			lines.append(section.body)
		}
		if picked.omittedSectionCount > 0, document.sectionPath != nil {
			let word = picked.omittedSectionCount == 1 ? "section" : "sections"
			lines.append(
				"[End of document; \(picked.omittedSectionCount) other \(word) available via read_document using the path above]"
			)
		} else {
			lines.append("[End of document]")
		}
		DocumentReader.remember(document)
		return ContextPack.flattened(lines.joined(separator: "\n"))
	}
}

// MARK: - Document Reader (local file reading + front document discovery)

/// Reads the document in front or a local file on this Mac (callable off the main thread). Respects `NeverLookAt` and
/// `Redaction.isBlocked`, enforces size caps, and never makes network calls.
enum DocumentReader {
	enum Identity: Equatable {
		case file(URL)
		case browser(BrowserDocumentIdentity)

		init?(_ document: DocumentContent) {
			if document.kind == .webPage {
				guard let browser = document.browserIdentity else { return nil }
				self = .browser(browser)
			} else {
				guard let path = document.path else { return nil }
				self = .file(DocumentReader.localURL(path: path))
			}
		}
	}

	struct LastRead {
		let identity: Identity
		let path: String?
		let browserReference: UUID?

		init?(_ document: DocumentContent) {
			guard let identity = Identity(document) else { return nil }
			self.identity = identity
			path = document.sectionPath
			browserReference = document.browserReference
		}

		func verify(_ candidate: Identity?) throws {
			guard candidate == identity else { throw DocumentReaderError.ambiguousSection }
		}
	}

	private static let lastReadLock = NSLock()
	nonisolated(unsafe) private static var lastRead: LastRead?

	static func remember(_ document: DocumentContent) {
		lastReadLock.withLock { lastRead = LastRead(document) }
	}

	private static func localURL(path: String) -> URL {
		URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
	}

	/// Owning app metadata for privacy checks.
	struct AppIdentity: Equatable, Sendable {
		var name: String
		var bundleID: String?
	}

	static let scannedPDFNotice = "This PDF is a scan; I can look at the pages instead"

	/// 4 MB cap for text/Markdown/CSV files (a 2 MB text file reads completely; huge logs stay bounded).
	static let maxTextBytes = 4 * 1024 * 1024
	static let maxRichTextBytes = 25 * 1024 * 1024
	static let maxPDFBytes = 100 * 1024 * 1024
	static let maxPDFPages = 500
	static let maxWebChars = 120_000
	static let maxWebNodes = 15_000
	static let webReadBudget: TimeInterval = 1.5
	static let axTimeout: Float = 0.25

	private static let richTextTypes: [String: NSAttributedString.DocumentType] = [
		"rtf": .rtf,
		"rtfd": .rtfd,
		"docx": .officeOpenXML,
		"doc": .docFormat,
		"odt": .openDocument,
	]
	private static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd"]
	private static let csvExtensions: Set<String> = ["csv", "tsv"]
	private static let htmlExtensions: Set<String> = ["html", "htm"]
	private static let iWorkExtensions: Set<String> = ["pages", "key", "numbers"]

	// MARK: Privacy (pure, testable)

	/// Whether an app is blocked by `NeverLookAt`, default password managers, or system password prompts.
	static func isAppBlocked(
		bundleID: String?,
		owner: String = "",
		neverLookAt: Set<String> = NeverLookAt.added
	) -> Bool {
		NeverLookAt.contains(bundleID: bundleID, owner: owner, added: neverLookAt)
	}

	/// Display name for a blocked app refusal ("1Password", "Bank", etc.).
	static func blockedDisplayName(bundleID: String?, owner: String?) -> String {
		if let known = bundleID.flatMap(Redaction.passwordManagerName) { return known }
		if let owner, !owner.isEmpty { return owner }
		return bundleID ?? "that app"
	}

	/// If `path` lives inside a blocked app's sandbox container, returns that app's display name.
	static func blockedContainerApp(forPath path: String, neverLookAt: Set<String> = NeverLookAt.added) -> String? {
		let components = (path as NSString).pathComponents
		guard let idx = components.firstIndex(where: { $0 == "Containers" || $0 == "Group Containers" }),
			idx + 1 < components.count
		else { return nil }
		let container = components[idx + 1]
		if isAppBlocked(bundleID: container, neverLookAt: neverLookAt) {
			return blockedDisplayName(bundleID: container, owner: nil)
		}
		// Group containers often look like "TEAMID.com.1password.1password" or "group.com.bank.app".
		let lowered = container.lowercased()
		let allBlocked = Set(Redaction.passwordManagers.keys.map { $0.lowercased() }).union(
			neverLookAt.map { $0.lowercased() })
		if let match = allBlocked.first(where: { lowered == $0 || lowered.hasSuffix(".\($0)") }) {
			return blockedDisplayName(bundleID: match, owner: nil)
		}
		return nil
	}

	// MARK: URL & Path Helpers (pure)

	/// Parses an `AXDocument` string into a local file URL; nil for web URLs or invalid strings.
	static func fileURL(fromAXDocument raw: String) -> URL? {
		let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return nil }
		if let url = URL(string: trimmed), url.isFileURL {
			return url.standardizedFileURL
		}
		if trimmed.hasPrefix("/") {
			return URL(fileURLWithPath: trimmed).standardizedFileURL
		}
		return nil
	}

	/// Whether `url` points to an existing readable file (or `.rtfd` package directory, not a plain folder).
	static func isReadableFileURL(_ url: URL) -> Bool {
		var isDir: ObjCBool = false
		guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return false }
		if isDir.boolValue { return url.pathExtension.lowercased() == "rtfd" }
		return true
	}

	static func displayPath(for url: URL, home: String = NSHomeDirectory()) -> String {
		let path = url.standardizedFileURL.path
		return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
	}

	// MARK: Reading Local Files (off-main safe)

	/// Reads a local file into a structured `DocumentContent`. Safe to call off the main thread.
	static func read(
		url: URL,
		owningApp: AppIdentity? = nil,
		neverLookAt: Set<String> = NeverLookAt.added,
		checkDefaultHandler: Bool = false
	) throws -> DocumentContent {
		if let owningApp, isAppBlocked(bundleID: owningApp.bundleID, owner: owningApp.name, neverLookAt: neverLookAt) {
			throw DocumentReaderError.blocked(
				app: blockedDisplayName(bundleID: owningApp.bundleID, owner: owningApp.name))
		}
		let standardized = url.standardizedFileURL
		if let containerApp = blockedContainerApp(forPath: standardized.path, neverLookAt: neverLookAt) {
			throw DocumentReaderError.blocked(app: containerApp)
		}
		guard isReadableFileURL(standardized) else {
			throw DocumentReaderError.fileNotFound(path: displayPath(for: standardized))
		}
		if checkDefaultHandler, let handlerURL = NSWorkspace.shared.urlForApplication(toOpen: standardized),
			let bundle = Bundle(url: handlerURL)
		{
			let handlerID = bundle.bundleIdentifier
			let handlerName =
				(bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
				?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
				?? handlerURL.deletingPathExtension().lastPathComponent
			if isAppBlocked(bundleID: handlerID, owner: handlerName, neverLookAt: neverLookAt) {
				throw DocumentReaderError.blocked(app: blockedDisplayName(bundleID: handlerID, owner: handlerName))
			}
		}

		let ext = standardized.pathExtension.lowercased()
		var content: DocumentContent
		if ext == "pdf" {
			content = try readPDF(url: standardized)
		} else if let docType = richTextTypes[ext] {
			content = try readRichText(url: standardized, type: docType)
		} else if htmlExtensions.contains(ext) {
			content = try readHTML(url: standardized)
		} else if markdownExtensions.contains(ext) {
			content = try readTextFile(url: standardized, kind: .markdown)
		} else if csvExtensions.contains(ext) {
			content = try readTextFile(url: standardized, kind: .csv)
		} else if iWorkExtensions.contains(ext) {
			throw DocumentReaderError.unsupportedFormat(
				name: standardized.lastPathComponent,
				hint: "export it as PDF or DOCX, or I can look at the window instead.")
		} else {
			content = try readTextFile(url: standardized, kind: .plainText)
		}
		content.app = owningApp?.name
		return content
	}

	private static func readPDF(url: URL) throws -> DocumentContent {
		let size = fileSize(url)
		guard size <= maxPDFBytes else {
			throw DocumentReaderError.unsupportedFormat(
				name: url.lastPathComponent, hint: "the PDF is over 100 MB.")
		}
		guard let pdf = PDFDocument(url: url) else {
			throw DocumentReaderError.unreadable(name: url.lastPathComponent)
		}
		let totalPages = pdf.pageCount
		let inspectedPages = min(totalPages, maxPDFPages)
		var pageTexts: [String] = []
		pageTexts.reserveCapacity(inspectedPages)
		var hasAnyText = false
		for index in 0..<inspectedPages {
			let text = pdf.page(at: index)?.string ?? ""
			if !hasAnyText, text.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted) != nil {
				hasAnyText = true
			}
			pageTexts.append(text)
		}
		if totalPages > 0, !hasAnyText {
			return DocumentContent(
				title: url.lastPathComponent, path: displayPath(for: url), kind: .pdf, pageCount: totalPages,
				sections: [], isTruncated: totalPages > maxPDFPages, notice: scannedPDFNotice)
		}
		let sections = DocumentSectioner.splitPDF(pages: pageTexts)
		return DocumentContent(
			title: url.lastPathComponent, path: displayPath(for: url), kind: .pdf, pageCount: totalPages,
			sections: sections, isTruncated: totalPages > maxPDFPages)
	}

	private static func readRichText(url: URL, type: NSAttributedString.DocumentType) throws -> DocumentContent {
		if type != .rtfd, fileSize(url) > maxRichTextBytes {
			throw DocumentReaderError.unsupportedFormat(
				name: url.lastPathComponent, hint: "the document is over 25 MB.")
		}
		let attributed: NSAttributedString
		do {
			attributed = try NSAttributedString(
				url: url, options: [.documentType: type], documentAttributes: nil)
		} catch {
			throw DocumentReaderError.unreadable(name: url.lastPathComponent)
		}
		let sections = DocumentSectioner.splitRichText(attributed.string)
		return DocumentContent(
			title: url.lastPathComponent, path: displayPath(for: url), kind: .richText, pageCount: nil,
			sections: sections)
	}

	private static func readHTML(url: URL) throws -> DocumentContent {
		let (data, isTruncated) = try readBoundedData(url: url, maxBytes: maxTextBytes)
		let raw = decodeText(data) ?? ""
		let sections: [DocumentContent.Section]
		// WebKit's NSAttributedString HTML importer requires the main thread; off-main use the pure extractor so we
		// never block or assert on main.
		if Thread.isMainThread,
			let attributed = try? NSAttributedString(
				data: data,
				options: [
					.documentType: NSAttributedString.DocumentType.html,
					.characterEncoding: String.Encoding.utf8.rawValue,
				],
				documentAttributes: nil)
		{
			sections = DocumentSectioner.splitRichText(attributed.string)
		} else {
			let extracted = DocumentSectioner.extractHTMLText(raw)
			sections = DocumentSectioner.splitMarkdown(extracted)
		}
		return DocumentContent(
			title: url.lastPathComponent, path: displayPath(for: url), kind: .richText, pageCount: nil,
			sections: sections, isTruncated: isTruncated)
	}

	private static func readTextFile(url: URL, kind: DocumentContent.Kind) throws -> DocumentContent {
		let (data, isTruncated) = try readBoundedData(url: url, maxBytes: maxTextBytes)
		if isLikelyBinary(data) {
			throw DocumentReaderError.unsupportedFormat(
				name: url.lastPathComponent, hint: "it is a binary file.")
		}
		guard let text = decodeText(data) else {
			throw DocumentReaderError.unreadable(name: url.lastPathComponent)
		}
		let sections: [DocumentContent.Section]
		switch kind {
		case .markdown: sections = DocumentSectioner.splitMarkdown(text)
		case .csv: sections = DocumentSectioner.splitCSV(text)
		default: sections = DocumentSectioner.splitPlainText(text)
		}
		return DocumentContent(
			title: url.lastPathComponent, path: displayPath(for: url), kind: kind, pageCount: nil,
			sections: sections, isTruncated: isTruncated)
	}

	private static func readBoundedData(url: URL, maxBytes: Int) throws -> (data: Data, isTruncated: Bool) {
		guard let handle = try? FileHandle(forReadingFrom: url) else {
			throw DocumentReaderError.unreadable(name: url.lastPathComponent)
		}
		defer { try? handle.close() }
		let totalSize = fileSize(url)
		let chunk = (try? handle.read(upToCount: maxBytes)) ?? Data()
		return (chunk, totalSize > maxBytes)
	}

	private static func fileSize(_ url: URL) -> Int {
		(try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
	}

	private static func isLikelyBinary(_ data: Data) -> Bool {
		guard !data.isEmpty else { return false }
		// UTF-16 BOMs legitimately contain NUL bytes.
		if data.count >= 2, (data[0] == 0xFF && data[1] == 0xFE) || (data[0] == 0xFE && data[1] == 0xFF) {
			return false
		}
		return data.prefix(8_192).contains(0)
	}

	private static func decodeText(_ data: Data) -> String? {
		if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
		// If truncated mid-UTF-8-sequence, drop up to 3 trailing bytes and retry.
		for trim in 1...min(3, data.count) {
			if let utf8 = String(data: data.dropLast(trim), encoding: .utf8) { return utf8 }
		}
		if let utf16 = String(data: data, encoding: .utf16) { return utf16 }
		return String(data: data, encoding: .isoLatin1)
	}

	// MARK: Finding the Document in Front (Accessibility)

	/// Finds and reads the document currently in front: front window's `AXDocument`, else Finder's single-file
	/// selection, else a browser page's full text via `AXWebArea`. Callable off the main thread.
	static func readFrontDocument(
		hasAccessibility: Bool = AXIsProcessTrusted(),
		neverLookAt: Set<String> = NeverLookAt.added,
		expected: LastRead? = nil
	) throws -> DocumentContent {
		let app: NSRunningApplication? =
			Thread.isMainThread ? UIElements.frontApp() : DispatchQueue.main.sync { UIElements.frontApp() }
		guard let app else { throw DocumentReaderError.noFrontDocument }
		let ownerName = app.localizedName ?? app.bundleIdentifier ?? "that app"
		if isAppBlocked(bundleID: app.bundleIdentifier, owner: ownerName, neverLookAt: neverLookAt) {
			throw DocumentReaderError.blocked(app: blockedDisplayName(bundleID: app.bundleIdentifier, owner: ownerName))
		}
		guard hasAccessibility else { throw DocumentReaderError.noAccessibility }
		guard let window = UIElements.frontWindow(of: app) else { throw DocumentReaderError.noFrontDocument }
		let owning = AppIdentity(name: ownerName, bundleID: app.bundleIdentifier)

		// 1. Front window's AXDocument (file URL).
		if let docValue: String = UIElements.attribute(window, kAXDocumentAttribute),
			let fileURL = fileURL(fromAXDocument: docValue),
			isReadableFileURL(fileURL)
		{
			try expected?.verify(.file(fileURL.standardizedFileURL))
			return try read(url: fileURL, owningApp: owning, neverLookAt: neverLookAt)
		}

		// 2. Finder selection (one file).
		if app.bundleIdentifier == "com.apple.finder",
			let selectedURL = finderSelectedFile(in: window, app: app)
		{
			try expected?.verify(.file(selectedURL.standardizedFileURL))
			return try read(url: selectedURL, owningApp: owning, neverLookAt: neverLookAt)
		}

		// 3. Browser page's full text through AXWebArea.
		if UIElements.isBrowser(app) || hasWebArea(in: window) {
			if var webDoc = try readWebArea(in: window, pid: app.processIdentifier, expected: expected) {
				webDoc.app = ownerName
				return webDoc
			}
		}

		throw DocumentReaderError.noFrontDocument
	}

	/// Reads Finder's single selected file via Accessibility (no AppleScript, so no Automation permission prompt).
	private static func finderSelectedFile(in window: AXUIElement, app: NSRunningApplication) -> URL? {
		let folderURL: URL? = (UIElements.attribute(window, kAXDocumentAttribute) as String?).flatMap(fileURL)
		let axApp = UIElements.application(app)
		var candidates: [AXUIElement] = []
		if let focused: AXUIElement = UIElements.attribute(axApp, kAXFocusedUIElementAttribute) {
			candidates.append(focused)
		}

		// Bounded BFS in Finder's front window for the file list / outline / icon view.
		var queue = [window]
		var visited = 0
		let deadline = Date().addingTimeInterval(0.4)
		while !queue.isEmpty, visited < 200, Date() < deadline {
			let next = queue.removeFirst()
			visited += 1
			AXUIElementSetMessagingTimeout(next, axTimeout)
			let role: String? = UIElements.attribute(next, kAXRoleAttribute)
			if role == "AXOutline" || role == "AXList" || role == "AXBrowser" || role == "AXIcon" {
				candidates.append(next)
			}
			if let children: [AXUIElement] = UIElements.attribute(next, kAXChildrenAttribute) {
				queue.append(contentsOf: children)
			}
		}

		for container in candidates {
			let selected: [AXUIElement] =
				UIElements.attribute(container, kAXSelectedRowsAttribute)
				?? UIElements.attribute(container, kAXSelectedChildrenAttribute)
				?? []
			guard selected.count == 1, let item = selected.first else { continue }
			if let url = extractURL(from: item, folder: folderURL, depth: 0), isReadableFileURL(url) {
				return url
			}
		}
		return nil
	}

	private static func extractURL(from element: AXUIElement, folder: URL?, depth: Int) -> URL? {
		AXUIElementSetMessagingTimeout(element, axTimeout)
		guard !UIElements.isInsideSecureField(element) else { return nil }
		if let urlValue: URL = UIElements.attribute(element, kAXURLAttribute), urlValue.isFileURL {
			return urlValue.standardizedFileURL
		}
		if let urlString: String = UIElements.attribute(element, kAXURLAttribute),
			let parsed = fileURL(fromAXDocument: urlString)
		{
			return parsed
		}
		if let folder {
			let name: String? =
				UIElements.attribute(element, "AXFilename")
				?? UIElements.attribute(element, kAXTitleAttribute)
				?? UIElements.attribute(element, kAXValueAttribute)
			if let name, !name.isEmpty, !name.contains("/") {
				let candidate = folder.appendingPathComponent(name).standardizedFileURL
				if isReadableFileURL(candidate) { return candidate }
			}
		}
		guard depth < 2, let children: [AXUIElement] = UIElements.attribute(element, kAXChildrenAttribute) else {
			return nil
		}
		for child in children.prefix(8) {
			if let found = extractURL(from: child, folder: folder, depth: depth + 1) { return found }
		}
		return nil
	}

	private static func hasWebArea(in window: AXUIElement) -> Bool {
		findWebArea(in: window) != nil
	}

	private static func findWebArea(in window: AXUIElement) -> AXUIElement? {
		var queue = [window]
		var visited = 0
		let deadline = Date().addingTimeInterval(0.4)
		while !queue.isEmpty, visited < 200, Date() < deadline {
			let next = queue.removeFirst()
			visited += 1
			AXUIElementSetMessagingTimeout(next, axTimeout)
			guard let (role, subrole) = UIElements.roles(next),
				!DictationText.isSecure(role: role, subrole: subrole)
			else { continue }
			if role == "AXWebArea" { return next }
			if let children: [AXUIElement] = UIElements.attribute(next, kAXChildrenAttribute) {
				queue.append(contentsOf: children)
			}
		}
		return nil
	}

	private static func readWebArea(in window: AXUIElement, pid: pid_t, expected: LastRead?) throws -> DocumentContent?
	{
		guard let webArea = findWebArea(in: window) else { return nil }
		AXUIElementSetMessagingTimeout(webArea, axTimeout)
		func currentPage() -> (title: String, identity: BrowserDocumentIdentity?) {
			let areaTitle: String? = UIElements.attribute(webArea, kAXTitleAttribute)
			let windowTitle: String? = UIElements.attribute(window, kAXTitleAttribute)
			let title =
				areaTitle.flatMap { UIElements.cleaned($0, limit: 90) }
				?? windowTitle.flatMap { UIElements.cleaned($0, limit: 90) }
				?? "Web page"
			let rawURL: String? =
				(UIElements.attribute(webArea, kAXURLAttribute) as URL?)?.absoluteString
				?? (UIElements.attribute(webArea, kAXURLAttribute) as String?)
			let identity = rawURL.flatMap { address -> BrowserDocumentIdentity? in
				guard !address.isEmpty else { return nil }
				return BrowserDocumentIdentity(address: address, title: title, pid: pid, window: CFHash(window))
			}
			return (title, identity)
		}
		let (title, identity) = currentPage()
		try expected?.verify(identity.map(Identity.browser))

		var blocks: [(isHeading: Bool, text: String)] = []
		var seen = Set<AXKey>()
		var totalChars = 0
		var visited = 0
		var isTruncated = false
		let deadline = Date().addingTimeInterval(webReadBudget)

		func walk(_ element: AXUIElement, depth: Int) {
			guard depth <= 60, visited < maxWebNodes, totalChars < maxWebChars, Date() < deadline else {
				if visited >= maxWebNodes || totalChars >= maxWebChars || Date() >= deadline { isTruncated = true }
				return
			}
			guard seen.insert(AXKey(element)).inserted else { return }
			visited += 1
			guard let node = UIElements.readInTree(element), !node.isHidden, !node.isSecure else { return }

			if node.role == "AXHeading" {
				let rawHeading = UIElements.label(of: node)
				let heading =
					rawHeading.isEmpty
					? (node.title ?? node.value ?? node.description).flatMap({ UIElements.cleaned($0, limit: 120) })
					: UIElements.cleaned(rawHeading, limit: 120)
				if let text = heading, blocks.last?.text != text {
					blocks.append((true, text))
					totalChars += text.count + 1
				}
				return
			}
			if node.role == "AXStaticText" || node.role == "AXTextArea" {
				let limit = node.role == "AXTextArea" ? min(8_000, maxWebChars - totalChars) : 2_000
				if let text = (node.value ?? node.title).flatMap({ UIElements.cleaned($0, limit: limit) }) {
					if blocks.last?.text != text {
						blocks.append((false, text))
						totalChars += text.count + 1
					}
				}
				return
			}
			for child in node.children { walk(child, depth: depth + 1) }
		}
		walk(webArea, depth: 0)
		if let identity, currentPage().identity != identity { throw DocumentReaderError.ambiguousSection }

		let sections = DocumentSectioner.splitWebPage(blocks: blocks)
		guard !sections.isEmpty else { return nil }
		return DocumentContent(
			title: title, path: identity.flatMap { ContextPack.address($0.address) }, kind: .webPage, pageCount: nil,
			sections: sections, isTruncated: isTruncated, browserIdentity: identity,
			browserReference: expected?.browserReference ?? identity.map { _ in UUID() })
	}

	// MARK: Tool Dispatch (`read_document`)

	/// Executes the `read_document({ path?, section? })` tool call from `ComputerControl`.
	static func perform(
		path: String?,
		section: Int?,
		hasAccessibility: Bool = AXIsProcessTrusted(),
		neverLookAt: Set<String> = NeverLookAt.added,
		reference: () -> LastRead? = { lastReadLock.withLock { lastRead } },
		front: (Bool, Set<String>, LastRead?) throws -> DocumentContent = readFrontDocument
	) throws -> ControlResult {
		do {
			let document: DocumentContent
			let last = reference()
			if let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
				if let last, case .browser = last.identity, last.path == path {
					document = try front(hasAccessibility, neverLookAt, last)
					try last.verify(Identity(document))
				} else if path.hasPrefix("browser:") {
					throw DocumentReaderError.ambiguousSection
				} else {
					document = try read(url: localURL(path: path), neverLookAt: neverLookAt, checkDefaultHandler: true)
				}
			} else if section != nil {
				guard let last else { throw DocumentReaderError.ambiguousSection }
				document = try front(hasAccessibility, neverLookAt, last)
				try last.verify(Identity(document))
			} else {
				document = try front(hasAccessibility, neverLookAt, nil)
			}
			let result = try formatToolResult(document: document, section: section)
			if section == nil { remember(document) }
			Log.info(message: "document: \(document.logLine)")
			return result
		} catch let error as DocumentReaderError {
			throw error.controlError
		}
	}

	/// Formats a `DocumentContent` for a `read_document` tool response (pure, testable).
	static func formatToolResult(
		document: DocumentContent,
		section: Int?,
		budget: Int = DocumentPicker.defaultBudget
	) throws -> ControlResult {
		let header = DocumentContext.header(for: document)
		if let notice = document.notice {
			return ControlResult(text: "\(header)\n\(notice)")
		}
		if let requested = section {
			guard let match = document.sections.first(where: { $0.number == requested }) else {
				throw DocumentReaderError.sectionOutOfRange(requested: requested, total: document.sections.count)
			}
			var lines = [header]
			lines.append("Section \(match.number) of \(document.sections.count): \(match.title)")
			lines.append(match.body)
			return ControlResult(
				text: lines.joined(separator: "\n"), sent: [DocumentContext.sentItem(for: document, section: requested)]
			)
		}

		let picked = DocumentPicker.pick(question: "", sections: document.sections, budget: budget)
		var lines = [header]
		if document.isTruncated { lines.append("(Large file: read the first portion on this Mac.)") }
		if document.sections.count > 1, !picked.outline.isEmpty {
			lines.append("Outline:")
			lines.append(contentsOf: picked.outline)
			if picked.omittedOutlineCount > 0 {
				lines.append("(... \(picked.omittedOutlineCount) more sections)")
			}
		}
		for item in picked.sections {
			lines.append("Section \(item.number): \(item.title)")
			lines.append(item.body)
		}
		if picked.omittedSectionCount > 0, document.sectionPath != nil {
			lines.append("Call read_document with a section number and the path from the header.")
		}
		return ControlResult(
			text: lines.joined(separator: "\n"), sent: [DocumentContext.sentItem(for: document)])
	}
}

private struct AXKey: Hashable {
	let element: AXUIElement
	init(_ element: AXUIElement) { self.element = element }
	func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
	static func == (a: AXKey, b: AXKey) -> Bool { CFEqual(a.element, b.element) }
}
