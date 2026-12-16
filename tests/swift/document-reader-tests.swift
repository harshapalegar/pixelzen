import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing

@testable import PixelZen

/// Package §10 ("The whole document"): local reading, section splitting, deterministic picking, privacy, and tool
/// plumbing. All binary fixtures are created at test time in a temporary directory and removed on teardown.
@Suite struct DocumentReaderTests {
	private func withTempDir(_ body: (URL) async throws -> Void) async throws {
		let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
			"pixelzen-doc-tests-\(UUID().uuidString)", isDirectory: true)
		try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: dir) }
		try await body(dir)
	}

	/// Creates a real PDF with selectable CoreText on each page.
	private func writeTextPDF(to url: URL, pages: [String]) throws {
		var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
		let context = try #require(CGContext(url as CFURL, mediaBox: &mediaBox, nil))
		let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
		for pageText in pages {
			context.beginPDFPage(nil)
			let attributed = NSAttributedString(
				string: pageText, attributes: [kCTFontAttributeName as NSAttributedString.Key: font])
			let framesetter = CTFramesetterCreateWithAttributedString(attributed)
			let path = CGPath(rect: CGRect(x: 50, y: 50, width: 512, height: 692), transform: nil)
			let frame = CTFramesetterCreateFrame(
				framesetter, CFRange(location: 0, length: attributed.length), path, nil)
			CTFrameDraw(frame, context)
			context.endPDFPage()
		}
		context.closePDF()
	}

	/// Creates an image-only PDF with zero text glyphs (simulating a scanned PDF).
	private func writeScannedPDF(to url: URL, pageCount: Int) throws {
		var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
		let context = try #require(CGContext(url as CFURL, mediaBox: &mediaBox, nil))
		let bitmap = try #require(
			CGContext(
				data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
				space: CGColorSpace(name: CGColorSpace.sRGB)!,
				bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
		bitmap.setFillColor(CGColor(red: 0.9, green: 0.9, blue: 0.85, alpha: 1))
		bitmap.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
		let image = try #require(bitmap.makeImage())
		for _ in 0..<pageCount {
			context.beginPDFPage(nil)
			context.draw(image, in: CGRect(x: 40, y: 40, width: 532, height: 712))
			context.endPDFPage()
		}
		context.closePDF()
	}

	/// Builds a 38-page Q4 report fixture with 10 distinct topic bands (4 pages each, 2 for appendix).
	private func makeQ4ReportPages() -> [String] {
		let bands: [(range: ClosedRange<Int>, title: String, detail: String)] = [
			(1...4, "Executive Summary", "Overall performance highlights, strategic priorities, and board takeaways."),
			(5...8, "Revenue and Growth", "Annual recurring revenue grew 34 percent to 48 million dollars in Q4."),
			(9...12, "Operating Expenses", "Cloud infrastructure spend and travel budgets were reduced by 12 percent."),
			(13...16, "Product Roadmap", "Upcoming milestones include offline sync, voice workflows, and plugin SDK."),
			(
				17...20, "Customer Retention and Churn",
				"Net dollar retention reached 118 percent while SMB churn dropped."
			),
			(
				21...24, "Security and Compliance",
				"SOC2 Type II audit completed with zero critical findings and HIPAA readiness."
			),
			(
				25...28, "Hiring and Headcount",
				"Engineering headcount grew to 84 employees with six open roles in Zurich."
			),
			(29...32, "Regional Breakdown", "EMEA and APAC enterprise bookings accelerated across Germany and Japan."),
			(
				33...36, "Risks and Mitigations",
				"Vendor lock-in, currency volatility, and regulatory shifts are monitored."
			),
			(
				37...38, "Appendix and Definitions",
				"Glossary of GAAP margins, cohort formulas, and accounting conventions."
			),
		]
		var pages: [String] = []
		for page in 1...38 {
			let band = bands.first { $0.range.contains(page) }!
			let body = """
				\(band.title)
				Page \(page) of the Q4 Annual Report.
				\(band.detail)
				Detailed commentary for page \(page) covering \(band.title.lowercased()) metrics and quarterly results.
				"""
			pages.append(body)
		}
		return pages
	}

	// MARK: - Fixture Tests

	@Test func reads38PagePDFOffMainThreadAndFormatsNoteAndIslandLine() async throws {
		try await withTempDir { dir in
			let pdfURL = dir.appendingPathComponent("Q4-report.pdf")
			try writeTextPDF(to: pdfURL, pages: makeQ4ReportPages())

			let doc = try await Task.detached(priority: .userInitiated) {
				#expect(!Thread.isMainThread)
				return try DocumentReader.read(url: pdfURL, neverLookAt: [])
			}.value

			#expect(doc.title == "Q4-report.pdf")
			#expect(doc.kind == .pdf)
			#expect(doc.pageCount == 38)
			#expect(doc.notice == nil)
			#expect(doc.sections.count == 10)
			#expect(doc.sections.first?.pages == 1...4)
			#expect(doc.sections.last?.pages == 37...38)
			#expect(DocumentContext.islandLine(for: doc) == "Read Q4-report.pdf, 38 pages.")
			let header = "[Document: Q4-report.pdf, 38 pages · path: \"\(try #require(doc.path))\"]"
			#expect(DocumentContext.header(for: doc) == header)

			let note = try #require(
				DocumentContext.note(question: "What drove customer churn this quarter?", document: doc))
			#expect(note.hasPrefix(header + "\n"))
			#expect(note.contains("Outline:"))
			#expect(note.contains("Customer Retention and Churn"))
			#expect(note.contains("118 percent"))
			#expect(!note.contains("\n\n"))
			#expect(note.count <= DocumentPicker.defaultBudget + 200)

			// TranscriptParser treats the entire document note as a single bracketed note, never user words.
			let (request, notes) = TranscriptParser.splitNotes(text: note + "\n\nWhat drove customer churn?")
			#expect(request == "What drove customer churn?")
			#expect(notes.count == 1)

			// Reading a specific section via read_document returns that section; out-of-range throws.
			let section5 = try DocumentReader.formatToolResult(document: doc, section: 5)
			#expect(section5.text.contains("Section 5 of 10"))
			#expect(section5.text.contains("Customer Retention and Churn"))
			let pinned = try DocumentReader.perform(path: doc.path, section: 5) { _, _, _ in
				Issue.record("An explicit file path must bypass the front document")
				throw DocumentReaderError.noFrontDocument
			}
			#expect(pinned.text == section5.text)
			#expect(throws: DocumentReaderError.sectionOutOfRange(requested: 99, total: 10)) {
				_ = try DocumentReader.formatToolResult(document: doc, section: 99)
			}
		}
	}

	@Test func scannedPDFWithNoTextReturnsScanNotice() async throws {
		try await withTempDir { dir in
			let scanURL = dir.appendingPathComponent("scanned-invoice.pdf")
			try writeScannedPDF(to: scanURL, pageCount: 3)

			let doc = try await Task.detached(priority: .userInitiated) {
				try DocumentReader.read(url: scanURL, neverLookAt: [])
			}.value

			#expect(doc.kind == .pdf)
			#expect(doc.pageCount == 3)
			#expect(doc.sections.isEmpty)
			#expect(doc.notice == "This PDF is a scan; I can look at the pages instead")
			#expect(DocumentContext.islandLine(for: doc) == "Read scanned-invoice.pdf, 3 pages.")

			let note = try #require(DocumentContext.note(question: "What is the total?", document: doc))
			#expect(note.hasPrefix("[Document: scanned-invoice.pdf, 3 pages · path: "))
			#expect(note.contains("This PDF is a scan; I can look at the pages instead"))
			#expect(!note.contains("\n\n"))

			let toolResult = try DocumentReader.formatToolResult(document: doc, section: nil)
			#expect(toolResult.text.contains("This PDF is a scan; I can look at the pages instead"))
		}
	}

	@Test func readsDocxAndRtfAndHtmlOffMainThread() async throws {
		try await withTempDir { dir in
			let source = """
				Executive Overview

				PixelZen 1.2 introduces local document reading without uploading whole files unnecessarily.

				Risk Factors

				Large scanned PDFs contain no embedded text and require visual inspection instead.

				Next Steps:

				Ship the local reader with strict privacy controls and clear section outlines.
				"""
			let attributed = NSAttributedString(string: source)

			// DOCX written via NSAttributedString
			let docxURL = dir.appendingPathComponent("launch-plan.docx")
			let docxData = try attributed.data(
				from: NSRange(location: 0, length: attributed.length),
				documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
			try docxData.write(to: docxURL)

			// RTF written via NSAttributedString
			let rtfURL = dir.appendingPathComponent("launch-plan.rtf")
			let rtfData = try attributed.data(
				from: NSRange(location: 0, length: attributed.length),
				documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
			try rtfData.write(to: rtfURL)

			// HTML file
			let htmlURL = dir.appendingPathComponent("guide.html")
			let html = """
				<html><head><title>Guide</title><style>body{color:red}</style></head>
				<body>
				<h1>Installation</h1>
				<p>Download the Mac app &amp; drag it into Applications.</p>
				<h2>Privacy</h2>
				<p>Never-look-at apps are always skipped.</p>
				</body></html>
				"""
			try html.write(to: htmlURL, atomically: true, encoding: .utf8)

			let (docx, rtf, htmlDoc) = try await Task.detached(priority: .userInitiated) {
				#expect(!Thread.isMainThread)
				return (
					try DocumentReader.read(url: docxURL, neverLookAt: []),
					try DocumentReader.read(url: rtfURL, neverLookAt: []),
					try DocumentReader.read(url: htmlURL, neverLookAt: [])
				)
			}.value

			#expect(docx.kind == .richText)
			#expect(docx.sections.count >= 3)
			#expect(docx.sections.map(\.title).contains("Executive Overview"))
			#expect(docx.sections.map(\.title).contains("Risk Factors"))
			#expect(docx.sections.map(\.body).joined(separator: "\n").contains("local document reading"))

			#expect(rtf.kind == .richText)
			#expect(rtf.sections.count >= 3)
			#expect(rtf.sections.map(\.title).contains("Risk Factors"))

			#expect(htmlDoc.kind == .richText)
			#expect(htmlDoc.sections.map(\.title) == ["Installation", "Privacy"])
			#expect(htmlDoc.sections[0].body.contains("Download the Mac app & drag it into Applications."))
			#expect(!htmlDoc.sections[0].body.contains("color:red"))
		}
	}

	@Test func reads2MBTextFileQuicklyWithinBudgetAndFindsNeedleSection() async throws {
		try await withTempDir { dir in
			let textURL = dir.appendingPathComponent("huge-log.txt")
			let filler = String(
				repeating: "Routine operational telemetry entry for standard daytime batch processing. ", count: 14)
			var blocks: [String] = []
			blocks.reserveCapacity(2_100)
			for idx in 1...2_050 {
				if idx == 1_450 {
					blocks.append(
						"Quantum Widget Inventory\nWarehouse Osaka holds 4,820 calibrated quantum widgets ready for shipment."
					)
				} else {
					blocks.append("Entry \(idx)\n\(filler)")
				}
			}
			let content = blocks.joined(separator: "\n\n")
			#expect(content.utf8.count > 2 * 1024 * 1024)
			try content.write(to: textURL, atomically: true, encoding: .utf8)

			let started = Date()
			let doc = try await Task.detached(priority: .userInitiated) {
				#expect(!Thread.isMainThread)
				return try DocumentReader.read(url: textURL, neverLookAt: [])
			}.value
			let elapsed = Date().timeIntervalSince(started)

			#expect(elapsed < 5.0)
			#expect(doc.kind == .plainText)
			#expect(!doc.isTruncated)
			#expect(doc.sections.count > 100)
			// Every section body respects the plain-text size cap.
			#expect(doc.sections.allSatisfy { $0.body.count <= DocumentSectioner.defaultMaxSectionChars + 100 })

			let note = try #require(
				DocumentContext.note(question: "How many quantum widgets are in the Osaka warehouse?", document: doc))
			#expect(note.contains("4,820 calibrated quantum widgets"))
			#expect(note.count <= DocumentPicker.defaultBudget + 300)
			#expect(!note.contains("\n\n"))
		}
	}

	@Test func readsMarkdownWithHeadingsAndIgnoresCodeFences() async throws {
		try await withTempDir { dir in
			let mdURL = dir.appendingPathComponent("architecture.md")
			let markdown = """
				Introductory summary before the first heading.

				# Voice Pipeline

				Audio is captured locally and transcribed on the Neural Engine.

				```bash
				# This comment inside a code fence is not a heading
				swift build
				```

				## Screen Privacy

				Password managers and secure fields are never sent off the Mac.

				Deployment Notes
				----------------

				Signed and notarized releases ship as DMG images.
				"""
			try markdown.write(to: mdURL, atomically: true, encoding: .utf8)

			let doc = try DocumentReader.read(url: mdURL, neverLookAt: [])
			#expect(doc.kind == .markdown)
			#expect(
				doc.sections.map(\.title) == [
					"Introductory summary before the first heading.",
					"Voice Pipeline",
					"Screen Privacy",
					"Deployment Notes",
				])
			#expect(doc.sections[1].body.contains("# This comment inside a code fence is not a heading"))
			#expect(DocumentContext.islandLine(for: doc) == "Read architecture.md, 4 sections.")
		}
	}

	@Test func readsCSVPreservingHeaderAcrossSections() async throws {
		try await withTempDir { dir in
			let csvURL = dir.appendingPathComponent("sales.csv")
			var lines = ["Date,Region,Product,Revenue,Notes"]
			for row in 1...150 {
				if row == 115 {
					lines.append("2026-11-14,Nordics,Aurora Pro,98400,Enterprise annual renewal")
				} else {
					lines.append(
						"2026-10-\(String(format: "%02d", (row % 28) + 1)),North America,Standard,\(1000 + row),Normal order"
					)
				}
			}
			try lines.joined(separator: "\n").write(to: csvURL, atomically: true, encoding: .utf8)

			let doc = try DocumentReader.read(url: csvURL, neverLookAt: [])
			#expect(doc.kind == .csv)
			#expect(doc.sections.count == 2)
			#expect(doc.sections[0].title == "Rows 1–80")
			#expect(doc.sections[1].title == "Rows 81–150")
			#expect(doc.sections.allSatisfy { $0.body.hasPrefix("Header: Date,Region,Product,Revenue,Notes\n") })

			let picked = DocumentPicker.pick(
				question: "What was the Aurora Pro Nordics revenue?", sections: doc.sections, budget: 3_500)
			#expect(picked.sections.map(\.number) == [2])
			#expect(picked.sections[0].body.contains("98400"))
		}
	}

	// MARK: - Section Picking Table Tests

	private static let reportSections: [DocumentContent.Section] = [
		.init(
			number: 1, title: "Executive Summary (pp. 1–4)",
			body: "Overall Q4 highlights, board summary, and strategic priorities for the coming year.", pages: 1...4),
		.init(
			number: 2, title: "Revenue and Growth (pp. 5–8)",
			body: "Annual recurring revenue reached 48 million dollars with 34 percent year-over-year growth.",
			pages: 5...8),
		.init(
			number: 3, title: "Operating Expenses (pp. 9–12)",
			body: "Cloud hosting costs, infrastructure spend, and travel expenses dropped 12 percent.", pages: 9...12),
		.init(
			number: 4, title: "Product Roadmap (pp. 13–16)",
			body: "Planned launches include offline sync, local document reading, and a new plugin SDK.", pages: 13...16
		),
		.init(
			number: 5, title: "Customer Retention and Churn (pp. 17–20)",
			body: "Net dollar retention improved to 118 percent while monthly SMB churn declined sharply.",
			pages: 17...20),
		.init(
			number: 6, title: "Security and Compliance (pp. 21–24)",
			body: "SOC2 Type II certification passed with zero critical findings; HIPAA readiness underway.",
			pages: 21...24),
		.init(
			number: 7, title: "Hiring and Headcount (pp. 25–28)",
			body: "Engineering headcount reached 84 people with six open staff positions in Zurich.", pages: 25...28),
		.init(
			number: 8, title: "Regional Breakdown (pp. 29–32)",
			body: "EMEA and APAC bookings accelerated strongly across Germany, France, and Japan.", pages: 29...32),
		.init(
			number: 9, title: "Risks and Mitigations (pp. 33–36)",
			body: "Vendor lock-in, foreign exchange volatility, and supply chain disruption plans.", pages: 33...36),
		.init(
			number: 10, title: "Appendix and Definitions (pp. 37–38)",
			body: "Accounting glossary covering GAAP gross margin and cohort calculation formulas.", pages: 37...38),
	]

	@Test(
		arguments: [
			("What drove customer churn this quarter?", [5]),
			("How much did operating expenses drop?", [3]),
			("What is our SOC2 compliance status?", [6]),
			("What's on page 26?", [7]),
			("Check section 9 for me", [9]),
			("How did EMEA and APAC perform?", [8]),
			("What does the glossary say about GAAP margin?", [10]),
			("Summarize this report", [1]),
			("Compare our hiring headcount and product roadmap", [4, 7]),
		] as [(String, [Int])])
	func sectionPickingTableSelectsExpectedSections(question: String, expected: [Int]) {
		// Pad bodies so not every section fits in the budget, forcing real relevance selection.
		let padded = Self.reportSections.map { section -> DocumentContent.Section in
			var copy = section
			copy.body += "\n" + String(repeating: "Additional quarterly context. ", count: 40)
			return copy
		}
		let picked = DocumentPicker.pick(question: question, sections: padded, budget: 3_600)
		#expect(picked.outline.count == 10)
		#expect(picked.omittedSectionCount > 0)
		let chosenNumbers = Set(picked.sections.map(\.number))
		for number in expected {
			#expect(chosenNumbers.contains(number), "Expected section \(number) for question: \(question)")
		}
	}

	@Test func titleMatchOutweighsSingleBodyMention() {
		let sections: [DocumentContent.Section] = [
			.init(
				number: 1, title: "General Notes",
				body: "We briefly mentioned retention once while discussing office supplies. "
					+ String(repeating: "Filler text. ", count: 80)),
			.init(
				number: 2, title: "Retention Strategy",
				body: "Quarterly targets for accounts and onboarding milestones. "
					+ String(repeating: "Filler text. ", count: 80)),
		]
		let scores = DocumentPicker.scoreSections(question: "Tell me about retention", sections: sections)
		#expect(scores[1].score > scores[0].score)
	}

	// MARK: - Privacy (NeverLookAt)

	@Test func neverLookAtBlocksPasswordManagersSystemPromptsAndCustomApps() async throws {
		#expect(DocumentReader.isAppBlocked(bundleID: "com.1password.1password", neverLookAt: []))
		#expect(DocumentReader.isAppBlocked(bundleID: "com.bitwarden.desktop", neverLookAt: []))
		#expect(DocumentReader.isAppBlocked(bundleID: "com.apple.Passwords", neverLookAt: []))
		#expect(DocumentReader.isAppBlocked(bundleID: "com.apple.keychainaccess", neverLookAt: []))
		#expect(DocumentReader.isAppBlocked(bundleID: nil, owner: "SecurityAgent", neverLookAt: []))
		#expect(!DocumentReader.isAppBlocked(bundleID: "com.apple.Preview", neverLookAt: []))
		#expect(DocumentReader.isAppBlocked(bundleID: "com.bank.app", neverLookAt: ["com.bank.app"]))

		try await withTempDir { dir in
			let secretFile = dir.appendingPathComponent("statement.txt")
			try "Account balance: $42,000".write(to: secretFile, atomically: true, encoding: .utf8)

			// Owning app is a default password manager → refused.
			do {
				_ = try DocumentReader.read(
					url: secretFile,
					owningApp: .init(name: "1Password", bundleID: "com.1password.1password"),
					neverLookAt: [])
				Issue.record("Expected 1Password document read to be refused")
			} catch let error as DocumentReaderError {
				#expect(error == .blocked(app: "1Password"))
				#expect(error.message == "PixelZen is set never to look at 1Password.")
			}

			// Owning app is in user's never-look-at list → refused.
			do {
				_ = try DocumentReader.read(
					url: secretFile,
					owningApp: .init(name: "MyBank", bundleID: "com.bank.app"),
					neverLookAt: ["com.bank.app"])
				Issue.record("Expected never-look-at app document read to be refused")
			} catch let error as DocumentReaderError {
				#expect(error == .blocked(app: "MyBank"))
				#expect(error.message == "PixelZen is set never to look at MyBank.")
			}

			// File path inside a blocked app's container → refused even without owningApp.
			let containerPath = "/Users/me/Library/Containers/com.bank.app/Data/Documents/statement.pdf"
			#expect(
				DocumentReader.blockedContainerApp(forPath: containerPath, neverLookAt: ["com.bank.app"])
					== "com.bank.app")
			let vaultPath = "/Users/me/Library/Group Containers/2BUA8C4S2C.com.1password.1password/vault.txt"
			#expect(DocumentReader.blockedContainerApp(forPath: vaultPath, neverLookAt: []) == "1Password")
		}
	}

	// MARK: - Helpers, ControlAction, and TrustPolicy

	@Test func sectionWithoutPathRequiresTheLastReadFile() throws {
		let section = DocumentContent.Section(number: 1, title: "Summary", body: "Original document")
		let original = DocumentContent(
			title: "report.md", path: "/tmp/one/report.md", kind: .markdown, sections: [section])
		var other = original
		other.path = "/tmp/two/report.md"
		other.sections[0].body = "Unrelated document"
		let last = try #require(DocumentReader.LastRead(original))

		let match = try DocumentReader.perform(
			path: nil, section: 1, reference: { last },
			front: { _, _, expected in
				#expect(expected?.identity == last.identity)
				return original
			})
		#expect(match.text.contains(section.body))
		let changed = #expect(throws: ControlError.self) {
			try DocumentReader.perform(path: nil, section: 1, reference: { last }, front: { _, _, _ in other })
		}
		#expect(changed?.message == DocumentReaderError.ambiguousSection.message)
		let noPrevious = #expect(throws: ControlError.self) {
			try DocumentReader.perform(
				path: nil, section: 1, reference: { nil },
				front: { _, _, _ in
					Issue.record("An unpinned section must never read the front document")
					return other
				})
		}
		#expect(noPrevious?.message == DocumentReaderError.ambiguousSection.message)
	}

	@Test func browserReferencePinsTheLivePageWithoutExposingItsToken() throws {
		let address = "https://example.com/report?token=…"
		let original = DocumentContent(
			title: "Report", path: address, kind: .webPage,
			sections: [.init(number: 1, title: "Summary", body: "First page")],
			browserIdentity: BrowserDocumentIdentity(
				address: "https://example.com/report?token=original", title: "Report", pid: 3, window: 4),
			browserReference: UUID())
		let reference = try #require(original.sectionPath)
		let header = DocumentContext.header(for: original)
		#expect(header.contains("path: \"\(reference)\""))
		#expect(header.contains("page: \"\(address)\""))
		#expect(!header.contains("token=original"))
		let last = try #require(DocumentReader.LastRead(original))
		let result = try DocumentReader.perform(
			path: reference, section: 1, reference: { last }, front: { _, _, _ in original })
		#expect(result.text.contains("First page"))

		var switched = original
		switched.browserIdentity = BrowserDocumentIdentity(
			address: "https://example.com/report?token=new", title: "Report", pid: 3, window: 4)
		let error = #expect(throws: ControlError.self) {
			try DocumentReader.perform(
				path: reference, section: 1, reference: { last }, front: { _, _, _ in switched })
		}
		#expect(error?.message == DocumentReaderError.ambiguousSection.message)
		switched.browserReference = UUID()
		let newer = try #require(DocumentReader.LastRead(switched))
		let stale = #expect(throws: ControlError.self) {
			try DocumentReader.perform(
				path: reference, section: 1, reference: { newer },
				front: { _, _, _ in
					Issue.record("An old browser reference must never read a newer page with the same redacted address")
					return switched
				})
		}
		#expect(stale?.message == DocumentReaderError.ambiguousSection.message)
	}

	@Test func parsesAXDocumentFileURLsAndRejectsWebURLs() {
		#expect(
			DocumentReader.fileURL(fromAXDocument: "file:///Users/me/Q4%20Report.pdf")?.path
				== "/Users/me/Q4 Report.pdf")
		#expect(DocumentReader.fileURL(fromAXDocument: "https://example.com/report.pdf") == nil)
		#expect(DocumentReader.fileURL(fromAXDocument: "") == nil)
	}

	@Test func rejectsBinaryAndUnexportedIWorkFilesCleanly() async throws {
		try await withTempDir { dir in
			let binaryURL = dir.appendingPathComponent("image.dat")
			try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x00, 0x01, 0x02]).write(to: binaryURL)
			#expect(throws: DocumentReaderError.unsupportedFormat(name: "image.dat", hint: "it is a binary file.")) {
				_ = try DocumentReader.read(url: binaryURL, neverLookAt: [])
			}

			let pagesURL = dir.appendingPathComponent("Proposal.pages")
			try Data("PK".utf8).write(to: pagesURL)
			#expect(
				throws: DocumentReaderError.unsupportedFormat(
					name: "Proposal.pages",
					hint: "export it as PDF or DOCX, or I can look at the window instead.")
			) {
				_ = try DocumentReader.read(url: pagesURL, neverLookAt: [])
			}
		}
	}

	@Test func detectsDocumentQuestionsWithoutTriggeringOnUnrelatedChat() {
		#expect(DocumentContext.isAboutDocument("Summarize this PDF"))
		#expect(DocumentContext.isAboutDocument("What does section 4 say?"))
		#expect(DocumentContext.isAboutDocument("Check page 12 in this report"))
		#expect(DocumentContext.isAboutDocument("What are the key points in this document?"))
		#expect(!DocumentContext.isAboutDocument("What time is it?"))
		#expect(!DocumentContext.isAboutDocument("Turn on dark mode"))
		#expect(!DocumentContext.isAboutDocument(""))
	}

	@Test func controlActionAndTrustPolicyAllowReadDocumentEverywhere() throws {
		let bare = try JSONDecoder().decode(ControlAction.self, from: Data(#"{"name":"read_document"}"#.utf8))
		#expect(bare.name == .readDocument && bare.path == nil && bare.section == nil)

		let full = try JSONDecoder().decode(
			ControlAction.self, from: Data(#"{"name":"read_document","path":"~/Q4-report.pdf","section":4}"#.utf8))
		#expect(full.name == .readDocument && full.path == "~/Q4-report.pdf" && full.section == 4)
		#expect(full.name.isLook && !full.name.isAct && !full.name.sendsEvents && !full.name.isOnScreen)
		#expect(ControlAction.isControl(tool: "mcp__zen__read_document"))
		#expect(ControlAction.isControl(tool: "read_document"))

		for level in TrustLevel.allCases {
			var settings = TrustSettings()
			settings.level = level
			#expect(
				TrustPolicy.decide(
					tool: "mcp__zen__read_document", input: #"{"path":"~/Q4-report.pdf","section":4}"#,
					settings: settings) == .allow)
		}
	}
}
