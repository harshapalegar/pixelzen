import AppKit
import SwiftUI

/// Debug aid: `Zen --render-hud <dir>` renders every voice-bar state to PNGs (the live bar is
/// excluded from screen capture, so this is how its design gets reviewed).
enum HUDPreview {
	/// True while PNG previews render (live-only modifiers like drop targets are skipped).
	nonisolated(unsafe) static var isRendering = false
	@MainActor static func render(to dir: String) {
		isRendering = true
		let base: [(String, (HUDModel) -> Void)] = [
			(
				"1-listening-empty",
				{ m in
					m.phase = .listening
					m.status = "Listening"
				}
			),
			(
				"2-listening-text",
				{ m in
					m.phase = .listening
					m.status = "Listening"
					m.text = "Move every screenshot on my desktop into a folder called Screen"
					m.isHoldingTalkKey = true
				}
			),
			(
				"3-thinking",
				{ m in
					m.phase = .thinking
					m.status = "Working"
					m.text = "move every screenshot on my desktop into a folder called Screenshots"
					m.engineColor = ZenColor.mint
					m.activity = "Moving 14 screenshots to Desktop/Screenshots"
					m.history = ["Found 14 files", "Created folder", "Moving 14 screenshots to Desktop/Screenshots"]
					m.activityIcon = "terminal"
					m.steps = 3
					m.startedAt = Date().addingTimeInterval(-7)
				}
			),
			(
				"4-looking",
				{ m in
					m.phase = .looking
					m.status = "Looking at your screen"
					m.text = "what's this error?"
					m.activity = "Reading the error in Xcode"
					m.activityIcon = "eye"
					m.steps = 1
				}
			),
			(
				"5-speaking",
				{ m in
					m.phase = .speaking
					m.status = "Zen"
					m.context = "what's on my calendar tomorrow?"
					m.text =
						"You've got three things tomorrow: standup at 10, lunch with Priya at 1, and the design review at 4. Want me to block focus time in the morning?"
				}
			),
			(
				"6-followup",
				{ m in
					m.phase = .followUp
					m.status = "Listening for a follow-up"
					m.context =
						"You've got three things tomorrow: standup at 10, lunch with Priya at 1, and the design review at 4."
					m.deadline = Date().addingTimeInterval(4)
					m.deadlineTotal = 6
				}
			),
			(
				"9b-replied-long-markdown",
				{ m in
					m.phase = .replied
					m.isSilent = true
					m.status = "Zen"
					m.context = "Remove Zen confirmations"
					m.text = """
						I've removed the confirmation feature completely, and the new build is installed. Restart Zen to pick it up.

						- **What changed:** Claude now runs in full bypass mode, so every action goes ahead without a prompt.
						- **What I deleted:** the risky-command checker, the yes/no prompt in the voice bar, and the `Confirm risky actions` setting.
						- **Screen setting:** its "Ask first" option used the same prompt, so I removed it. If you had it on, it now counts as automatic.

						## Tests
						All 62 tests pass. Nothing is committed: your folder already had a lot of uncommitted work, so I left it for you to review.
						1. Open Settings
						2. Check the [Assistant pane](https://example.com)
						3. Restart Zen and try a risky command to confirm it just runs, then ask it something long enough that the reply has to scroll inside the voice bar.
						"""
					m.deadline = Date().addingTimeInterval(3)
					m.deadlineTotal = 5
				}
			),
			(
				"9c-listening-attachment",
				{ m in
					m.phase = .listening
					m.status = "Listening"
					m.attachments = [
						URL(fileURLWithPath: "/Users/me/Desktop/CleanShot 2026-11-18 at 6.50.03 PM@2x.png")
					]
				}
			),
			(
				"9d-drop-zone",
				{ m in
					m.phase = .dropZone
					m.status = "Zen"
					m.isDragActive = true
					m.isDropTargeted = true
				}
			),
			(
				"9-replied-silent",
				{ m in
					m.phase = .replied
					m.isSilent = true
					m.status = "Zen"
					m.context = "how much battery do I have?"
					m.text = "You're at 82%, about 6 hours left."
					m.deadline = Date().addingTimeInterval(3)
					m.deadlineTotal = 5
				}
			),
			(
				"9e-replied-muted",
				{ m in
					m.phase = .replied
					m.status = "Zen"
					m.context = "when's my next meeting?"
					m.text = "Your next meeting is the design review with Priya at 10:30 tomorrow, in the Lisbon room."
					m.replyNote = "Your Mac is muted"
					m.action = HUDAction(title: "Turn sound up") {}
					m.secondaryAction = HUDAction(title: "Copy") {}
					m.deadline = Date().addingTimeInterval(9)
					m.deadlineTotal = 12
				}
			),
			(
				"9f-whats-new",
				{ m in
					// The card as Controller.showWhatsNew makes it, from 1.0.18's entry in site/changelog.json.
					let news = WhatsNew(
						version: "1.0.18", title: "A soft “Hey Zen” is enough",
						changes: [
							"Hold Option while a video plays and Zen now hears you, not the video: it takes what your Mac is "
								+ "playing out of what the mic hears, on your Mac, so it writes down what you said."
						])
					m.phase = .moment
					m.moment = HUDMoment(
						label: "New in \(news.version)", text: news.title, detail: news.detail,
						primary: HUDAction(title: "See what's new") {}, secondary: HUDAction(title: "OK") {})
				}
			),
			(
				"10-notice",
				{ m in
					m.phase = .notice
					m.status = "Silent mode on"
					m.text = "Replies appear here without being spoken"
					m.noticeIcon = "speaker.slash.fill"
					m.deadline = Date().addingTimeInterval(1)
					m.deadlineTotal = 1.8
				}
			),
			(
				"11-error",
				{ m in
					m.phase = .error
					m.status = "Not signed in to Claude Code"
					m.text = "Run `claude` in a terminal and /login."
					m.deadline = Date().addingTimeInterval(6)
					m.deadlineTotal = 8
				}
			),
			(
				"13-dictating",
				{ m in
					m.phase = .dictating
					m.status = "Dictating"
					m.context = "Slack"
					m.text = "sounds good, I'll send the deck over by Friday"
				}
			),
			(
				"14-dictating-locked",
				{ m in
					m.phase = .dictating
					m.status = "Dictating"
					m.context = "Notes"
					m.isDictationLocked = true
				}
			),
			(
				"15-confirm",
				{ m in
					m.phase = .confirm
					m.status = "Needs your OK"
					m.text = "Move 3 old screenshots to the Trash?"
					m.context = "They're duplicates. You can put them back from the Trash."
					m.returnAllows = true
				}
			),
			(
				"16-error-fix",
				{ m in
					m.phase = .error
					m.status = "Zen needs microphone access"
					m.action = HUDAction(title: "Open Settings") {}
				}
			),
			(
				"17-didnt-catch",
				{ m in
					m.phase = .error
					m.isConfused = true
					m.status = "I didn't catch that"
					m.text = "Hold fn a bit longer"
				}
			),
			(
				"18-reply-design",
				{ m in
					m.phase = .speaking
					m.status = "Zen"
					m.context = "What's using my CPU?"
					m.text =
						"Chrome, about 38% across 22 tabs. Everything else is under 5%. Want me to close the idle tabs?"
				}
			),
			(
				"19-on-it-long",
				{ m in
					m.phase = .notice
					m.status = "On it"
					m.text =
						"That is too much comprehensive task you are doing as of now. Can you just uh open Chrome and open just Gmail and then you can just go through all of my tasks and list what is urgent today and what can wait until next week"
				}
			),
			(
				"20-task-done",
				{ m in
					m.phase = .moment
					m.moment = HUDMoment(
						label: "Task done", labelColor: ZenColor.mint, trailing: "4:51",
						text: "Your Q4 deck is ready: 5 slides, brand colours, revenue up front.",
						primary: HUDAction(title: "Show steps") {}, secondary: HUDAction(title: "OK") {})
				}
			),
			(
				"21-engine-limit",
				{ m in
					m.phase = .moment
					m.moment = HUDMoment(
						label: "Claude limit reached", labelColor: ZenColor.amber, dot: ZenColor.amber,
						trailing: "Resets 14:00", text: "Want me to finish this one with ChatGPT?",
						primary: HUDAction(title: "Use ChatGPT") {}, secondary: HUDAction(title: "Wait") {})
				}
			),
			(
				"22-signed-out",
				{ m in
					m.phase = .moment
					m.engineColor = ZenColor.mint
					m.moment = HUDMoment(
						label: "ChatGPT is signed out", dot: ZenColor.mint,
						text: "Sign in once and I'll pick up your request right where it stopped.",
						primary: HUDAction(title: "Sign in to ChatGPT") {}, secondary: HUDAction(title: "Use Claude") {}
					)
				}
			),
			(
				"23-models-downloading",
				{ m in
					m.phase = .moment
					m.moment = HUDMoment(
						label: "Getting my better ears · 62%", detail: "Using Apple's voice until Parakeet finishes",
						progress: 0.62)
				}
			),
			(
				"24-update-ready",
				{ m in
					m.phase = .notice
					m.status = "PixelZen 1.1 is ready"
					m.action = HUDAction(title: "Restart") {}
					m.secondaryAction = HUDAction(title: "Later") {}
				}
			),
			(
				"12-hover",
				{ m in
					m.phase = .speaking
					m.isHovering = true
					m.status = "Zen"
					m.context = "summarize this page"
					m.text = "It's a launch post for a new note-taking app with offline sync and end-to-end encryption."
				}
			),
		]
		// The sign-in prompt, as the talk key or a shortcut shows it on a signed-out Mac (Controller.showSignInPrompt).
		let prompts: [(String, (HUDModel) -> Void)] = SignInNudge.allCases.map { nudge in
			(
				"60-sign-in-\(nudge)",
				{ m in
					let moment = Controller.signInMoment(nudge, signIn: {}, dismiss: {})
					m.phase = .moment
					m.moment = moment
					m.status = moment.label
					m.text = moment.text
					m.context = moment.detail
				}
			)
		}
		let states = base + prompts
		try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
		let notch = CGSize(width: 206, height: 38)
		// The 16-inch camera island at its default resolution (FOUNDATION-PLAN §12).
		let islandMac = NotchGeometry.compute(
			frame: CGRect(x: 0, y: 0, width: 1736, height: 1133),
			visibleFrame: CGRect(x: 0, y: 0, width: 1736, height: 1092), safeTop: 41, leftAuxWidth: 838.5,
			rightAuxWidth: 838.5)
		var count = 0
		for (name, setup) in states {
			// The 14" MacBook Pro's housing at "Larger Text" (the tallest): it's outlined in red, so anything of the
			// island's that would hide behind it shows up in review.
			write(name: name, setup: setup, to: dir) { m in
				m.notchInset = notch.height
				m.notchKeepOut = notch.width + 16
				return AnyView(
					UnevenRoundedRectangle(cornerRadii: .init(bottomLeading: 8, bottomTrailing: 8))
						.stroke(Color.red, lineWidth: 1.5)
						.frame(width: notch.width, height: notch.height))
			}
			count += 1
			// A few from the camera island, with Apple's capsule drawn over the camera as macOS does.
			guard ["1-", "2-", "3-", "10-", "15-", "18-"].contains(where: name.hasPrefix), let chrome = islandMac.island
			else { continue }
			write(name: "island-\(name)", setup: setup, to: dir) { m in
				m.island = chrome
				m.notchInset = islandMac.contentInset
				m.notchKeepOut = islandMac.keepOutWidth
				return AnyView(
					Capsule(style: .continuous).fill(Color.black)
						.frame(width: chrome.pill.width, height: chrome.pill.height)
						.padding(.top, chrome.pillTop))
			}
			count += 1
		}
		print("rendered \(count) states to \(dir)")
	}

	/// One state on a wallpaper, with `camera` (set up on the model) drawn over the top centre.
	@MainActor private static func write(
		name: String, setup: (HUDModel) -> Void, to dir: String, camera: (HUDModel) -> AnyView
	) {
		let m = HUDModel()
		m.isVisible = true
		m.inputLevel = { 0.45 }
		m.outputLevel = { 0.5 }
		setup(m)
		let overlay = camera(m)
		let view = ZStack(alignment: .top) {
			LinearGradient(
				colors: [Color(red: 0.16, green: 0.32, blue: 0.48), Color(red: 0.36, green: 0.55, blue: 0.62)],
				startPoint: .top, endPoint: .bottom)
			HUDView(model: m)
			overlay
		}
		.frame(width: 760, height: 520)
		let r = ImageRenderer(content: view)
		r.scale = 2
		if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
			let png = rep.representation(using: .png, properties: [:])
		{
			try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
		}
	}
}

extension HUDPreview {
	/// Dev aid: `Zen --render-hud-spec <spec.json> <dir>` renders custom voice-bar states on a transparent
	/// background (for video edits). spec = [{"name","phase","status","text","context","activity","icon","steps","scale"}].
	@MainActor static func renderSpec(specPath: String, to dir: String) {
		isRendering = true
		guard let data = FileManager.default.contents(atPath: specPath),
			let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
		else {
			print("bad spec")
			return
		}
		try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
		let phases: [String: HUDPhase] = [
			"listening": .listening, "thinking": .thinking, "speaking": .speaking, "looking": .looking,
			"followUp": .followUp, "replied": .replied, "dictating": .dictating, "dropZone": .dropZone,
		]
		for it in items {
			let m = HUDModel()
			m.isVisible = true
			m.inputLevel = { 0.55 }
			m.outputLevel = { 0.55 }
			m.phase = phases[it["phase"] as? String ?? "listening"] ?? .listening
			m.status = it["status"] as? String ?? ""
			m.text = it["text"] as? String ?? ""
			m.context = it["context"] as? String ?? ""
			m.activity = it["activity"] as? String ?? ""
			m.activityIcon = it["icon"] as? String ?? "sparkle"
			m.steps = it["steps"] as? Int ?? 0
			m.startedAt = Date().addingTimeInterval(-(it["elapsed"] as? Double ?? 3))
			let view = HUDView(model: m).frame(width: 760).fixedSize(horizontal: false, vertical: true)
			let r = ImageRenderer(content: view)
			r.scale = it["scale"] as? Double ?? 3
			r.isOpaque = false
			if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
				let png = rep.representation(using: .png, properties: [:])
			{
				try? png.write(
					to: URL(fileURLWithPath: dir).appendingPathComponent("\(it["name"] as? String ?? "x").png"))
			}
		}
		print("rendered \(items.count) states to \(dir)")
	}
}
