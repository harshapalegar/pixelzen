import Carbon.HIToolbox

/// Zen's hotkeys stepping aside, for Zen pressing keys (two conversations can at once) or a shortcut being recorded.
/// They're back once the last of those is over: the first one to end used to bring them back for all.
struct HotKeyPause {
	private var count = 0

	var isOver: Bool { count == 0 }

	/// One more begins, or one ends; whether the hotkeys step aside, or come back, now.
	mutating func changed(begins: Bool) -> Bool {
		let wasOver = isOver
		count = max(0, count + (begins ? 1 : -1))
		return isOver != wasOver
	}
}

/// System-wide hotkey via Carbon's RegisterEventHotKey (no Accessibility permission needed).
final class HotKey {
	private var ref: EventHotKeyRef?
	private let keyCode: Int
	private let modifiers: Int
	private static var handlers: [UInt32: () -> Void] = [:]
	/// Every live hotkey, so they can all be suspended together.
	private static var registered: [UInt32: () -> HotKey?] = [:]
	private static var isHandlerInstalled = false
	private static var nextID: UInt32 = 1
	private let id: UInt32

	/// keyCode: e.g. kVK_ANSI_J; modifiers: e.g. cmdKey | optionKey
	init?(keyCode: Int, modifiers: Int, handler: @escaping () -> Void) {
		HotKey.installHandlerIfNeeded()
		id = HotKey.nextID
		HotKey.nextID += 1
		self.keyCode = keyCode
		self.modifiers = modifiers
		guard register() else { return nil }
		HotKey.handlers[id] = handler
		HotKey.registered[id] = { [weak self] in self }
	}

	deinit {
		if let ref { UnregisterEventHotKey(ref) }
		HotKey.handlers[id] = nil
		HotKey.registered[id] = nil
	}

	/// Takes the key now, or once Zen's hotkeys are back.
	private func register() -> Bool {
		guard HotKey.pause.isOver else { return true }
		let hkID = EventHotKeyID(signature: OSType(0x4A52_5653), id: id)  // 'JRVS'
		let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hkID, GetApplicationEventTarget(), 0, &ref)
		if status != noErr { Log.info(message: "hotkey: register failed \(status)") }
		return status == noErr
	}

	private static var pause = HotKeyPause()

	/// A registered hotkey takes its key away from every app. While Zen itself is pressing keys
	/// (computer control), its hotkeys step aside, so an Escape it sends reaches the app in front
	/// instead of stopping Zen. Main thread only; each `true` takes a `false`.
	///
	/// Also those made meanwhile: a confirm card for a task took Return just as Zen was typing something else, and the
	/// Return Zen typed allowed it.
	static func setAllSuspended(isSuspended: Bool) {
		guard pause.changed(begins: isSuspended) else { return }
		for hotKey in registered.values.compactMap({ $0() }) {
			if isSuspended, let ref = hotKey.ref {
				UnregisterEventHotKey(ref)
				hotKey.ref = nil
			} else if !isSuspended, hotKey.ref == nil {
				_ = hotKey.register()
			}
		}
	}

	private static func installHandlerIfNeeded() {
		guard !isHandlerInstalled else { return }
		isHandlerInstalled = true
		var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
		InstallEventHandler(
			GetApplicationEventTarget(),
			{ _, event, _ in
				var hkID = EventHotKeyID()
				GetEventParameter(
					event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
					nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
				if let h = HotKey.handlers[hkID.id] { DispatchQueue.main.async { h() } }
				return noErr
			}, 1, &spec, nil, nil)
	}
}
