import Testing

@testable import PixelZen

/// What the voice bar and a task's card say each step is.
@Suite struct ToolLabelTests {
	@Test func zenTaskAndMemoryToolsSayWhatTheyDo() {
		#expect(HUD.describe(tool: "mcp__zen__start_task", summary: "").label == "Starting a task")
		#expect(HUD.describe(tool: "mcp__zen__message_task", summary: "").label == "Messaging a task")
		#expect(HUD.describe(tool: "mcp__zen__list_tasks", summary: "").label == "Checking on tasks")
		#expect(HUD.describe(tool: "mcp__zen__stop_task", summary: "").label == "Stopping a task")
		#expect(HUD.describe(tool: "mcp__zen__remember", summary: "").label == "Remembering")
		#expect(HUD.describe(tool: "mcp__zen__forget", summary: "").label == "Forgetting")
		#expect(HUD.describe(tool: "mcp__zen__sign_in_to_server", summary: "").label == "Signing in")
	}

	/// A ChatGPT task's steps read as Claude's do: its commands as Bash, with what they run.
	@Test func codexStepsReadAsClaudes() {
		#expect(HUD.describe(tool: "Bash", summary: "mkdir -p haikus").label == "mkdir -p haikus")
		#expect(HUD.describe(tool: "Edit", summary: "~/haikus/1.txt").label == "Editing ~/haikus/1.txt")
		#expect(HUD.describe(tool: "mcp__zen__click", summary: "").label == "Clicking")
	}
}

/// Every Zen tool and computer action gets its own icon and label; only real clicks say "Clicking".
@Suite struct HUDDescribeTests {
	/// Every non-click `mcp__zen__*` tool registered in the brain (plus an unknown future name).
	static let nonClickZenTools = [
		"look_at_screen", "screenshot", "zoom", "front_window", "ui_elements", "read_text", "read_document",
		"press", "type_into", "type", "key", "hold_key", "right_click", "middle_click", "double_click",
		"triple_click", "left_click_drag", "left_mouse_down", "left_mouse_up", "mouse_move", "cursor_position",
		"scroll", "point_at", "sketch", "guide_steps", "open_application", "open_settings_pane", "mac_control",
		"switch_display", "read_clipboard", "write_clipboard", "wait", "wait_for_screen", "computer_batch",
		"start_task", "message_task", "list_tasks", "stop_task", "remember", "forget", "answer_style",
		"sign_in_to_server", "needs_user", "future_unknown_tool",
	]

	@Test(arguments: nonClickZenTools)
	func noNonClickZenToolFallsThroughToClicking(name: String) {
		let described = HUD.describe(tool: "mcp__zen__\(name)", summary: "")
		#expect(!described.icon.isEmpty)
		#expect(!described.label.isEmpty)
		#expect(described.label != "Clicking")
	}

	@Test func onlyRealClicksSayClicking() {
		#expect(HUD.describe(tool: "mcp__zen__left_click", summary: "").label == "Clicking")
		#expect(HUD.describe(tool: "mcp__zen__click", summary: "").label == "Clicking")
		#expect(HUD.describe(tool: "left_click", summary: "").label == "Clicking")
	}

	@Test func specificStepLabelsForScreenAndControlTools() {
		#expect(HUD.describe(tool: "mcp__zen__press", summary: "Send") == ("hand.tap", "Pressing Send"))
		#expect(HUD.describe(tool: "mcp__zen__press", summary: "").label == "Pressing a control")
		#expect(HUD.describe(tool: "mcp__zen__type_into", summary: "Search") == ("keyboard", "Typing into Search"))
		#expect(HUD.describe(tool: "mcp__zen__type_into", summary: "").label == "Typing")
		#expect(HUD.describe(tool: "mcp__zen__ui_elements", summary: "Safari").label == "Reading Safari")
		#expect(HUD.describe(tool: "mcp__zen__read_text", summary: "Safari").label == "Reading Safari")
		#expect(HUD.describe(tool: "mcp__zen__read_document", summary: "Q4.pdf").label == "Reading Q4.pdf")
		#expect(HUD.describe(tool: "mcp__zen__point_at", summary: "FileVault").label == "Pointing at FileVault")
		#expect(
			HUD.describe(tool: "mcp__zen__open_settings_pane", summary: "Privacy").label
				== "Opening Privacy settings")
		#expect(
			HUD.describe(tool: "mcp__zen__open_settings_pane", summary: "Privacy Settings").label
				== "Opening Privacy Settings")
		#expect(HUD.describe(tool: "mcp__zen__double_click", summary: "").label == "Double-clicking")
		#expect(HUD.describe(tool: "mcp__zen__left_click_drag", summary: "").label == "Dragging")
		#expect(HUD.describe(tool: "mcp__zen__scroll", summary: "").label == "Scrolling")
		#expect(HUD.describe(tool: "mcp__zen__key", summary: "⌘C").label == "Pressing ⌘C")
		#expect(HUD.describe(tool: "mcp__zen__key", summary: "cmd+c").label == "Pressing ⌘C")
		#expect(HUD.describe(tool: "mcp__zen__key", summary: "").label == "Pressing keys")
		#expect(HUD.describe(tool: "mcp__zen__mac_control", summary: "Turning volume up").label == "Turning volume up")
		#expect(HUD.describe(tool: "mcp__zen__mac_control", summary: "volume_up").label == "Turning volume up")
		#expect(
			HUD.describe(tool: "mcp__zen__computer_batch", summary: "Click, type, Return").label
				== "Click, type, Return")
		// Bare computer action names also map cleanly.
		#expect(HUD.describe(tool: "press", summary: "Send").label == "Pressing Send")
		#expect(HUD.describe(tool: "double_click", summary: "").label == "Double-clicking")
	}
}
