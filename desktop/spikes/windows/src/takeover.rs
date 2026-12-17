use std::sync::{
    Mutex,
    atomic::{AtomicBool, Ordering},
};

pub const TAG: usize = 0x5A45_4E31;

/// The unassigned key 0xB9, injected with extra info "MSAA" (Microsoft Active Accessibility).
/// It looks like Windows' accessibility layer sending itself a key to win foreground rights when
/// Zen presses or focuses a control through UI Automation. It types nothing, and a person's
/// keyboard never sends it (it is injected), so it is not a takeover. On the Windows runner it
/// stopped every check after the first Invoke.
pub const ACCESSIBILITY_UNLOCK: (u32, usize) = (0xB9, 0x4141_534D);

/// Only trust a matching tag on an injected event. Other automation is
/// competing for focus too. Stop stays set until a new explicit request.
#[derive(Default)]
pub struct Gate(AtomicBool, Mutex<Option<String>>);

impl Gate {
    /// A key event: like `observe_what`, but Windows' own accessibility unlock key never stops Zen.
    pub fn observe_key(
        &self,
        injected: bool,
        extra: usize,
        vk: u32,
        what: impl FnOnce() -> String,
    ) -> bool {
        if injected && (vk, extra) == ACCESSIBILITY_UNLOCK {
            return false;
        }
        self.observe_what(injected, extra, what)
    }
    pub fn observe(&self, injected: bool, extra: usize) -> bool {
        self.observe_what(injected, extra, String::new)
    }
    /// `what`: the event, kept from the first one that stopped Zen since the last `arm`, so a stop can say why.
    pub fn observe_what(
        &self,
        injected: bool,
        extra: usize,
        what: impl FnOnce() -> String,
    ) -> bool {
        let ours = injected && extra == TAG;
        if !ours
            && !self.0.swap(true, Ordering::SeqCst)
            && let Ok(mut why) = self.1.try_lock()
        {
            *why = Some(format!(
                "{} (injected {injected}, extra {extra:#x})",
                what()
            ));
        }
        ours
    }
    /// The event that stopped Zen, if one was recorded.
    pub fn why(&self) -> String {
        self.1
            .try_lock()
            .ok()
            .and_then(|w| w.clone())
            .unwrap_or_default()
    }
    pub fn stopped(&self) -> bool {
        self.0.load(Ordering::SeqCst)
    }
    pub fn arm(&self) {
        if let Ok(mut why) = self.1.try_lock() {
            *why = None;
        }
        self.0.store(false, Ordering::SeqCst);
    }
}

#[test]
fn only_zen_is_ignored_and_stop_is_sticky() {
    let gate = Gate::default();
    for (injected, tag) in [(false, 0), (true, 0), (false, TAG)] {
        gate.arm();
        assert!(gate.observe(true, TAG));
        assert!(!gate.stopped());
        assert!(!gate.observe(injected, tag));
        gate.observe(true, TAG);
        assert!(gate.stopped());
    }
}

#[test]
fn accessibility_unlock_key_is_not_a_takeover() {
    let gate = Gate::default();
    let (vk, extra) = ACCESSIBILITY_UNLOCK;
    gate.arm();
    assert!(!gate.observe_key(true, extra, vk, String::new));
    assert!(!gate.stopped());
    // The same key from a keyboard, any other injected key, or the tag on another key still stops Zen.
    for (injected, extra, vk) in [(false, extra, vk), (true, extra, 0x41), (true, 0, vk)] {
        gate.arm();
        gate.observe_key(injected, extra, vk, String::new);
        assert!(gate.stopped(), "{injected} {extra:#x} {vk:#x}");
    }
}
