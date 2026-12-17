use std::{
    sync::{
        Mutex, OnceLock,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::Instant,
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
/// How long after a UI Automation action returns its own simulated input may still arrive.
const GRACE_MS: u64 = 300;

/// Milliseconds on a monotonic clock, never 0.
fn now_ms() -> u64 {
    static EPOCH: OnceLock<Instant> = OnceLock::new();
    EPOCH.get_or_init(Instant::now).elapsed().as_millis() as u64 + 1
}

/// The third field: until when (see `now_ms`) Zen is acting through UI Automation; 0 when not.
#[derive(Default)]
pub struct Gate(AtomicBool, Mutex<Option<String>>, AtomicU64);

/// Held while Zen calls a UI Automation action. Older controls carry some actions out with
/// simulated input that Zen can't tag (pressing a list item through its accessibility proxy
/// sends an injected mouse move and click; focusing sends the MSAA key). While this is held, and
/// for GRACE_MS after, injected input belongs to Zen's action. A real keyboard or mouse still
/// stops Zen at once: that input is never injected.
pub struct Acting<'a>(&'a Gate);

impl Drop for Acting<'_> {
    fn drop(&mut self) {
        self.0.2.store(now_ms() + GRACE_MS, Ordering::SeqCst);
    }
}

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
        let ours = injected && (extra == TAG || now_ms() < self.2.load(Ordering::SeqCst));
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
    /// Marks a UI Automation action of Zen's own: see `Acting`.
    pub fn acting(&self) -> Acting<'_> {
        self.2.store(u64::MAX, Ordering::SeqCst);
        Acting(self)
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

#[test]
fn injected_input_during_zens_own_action_is_not_a_takeover() {
    let gate = Gate::default();
    gate.arm();
    {
        let _zen = gate.acting();
        gate.observe(true, 0);
        assert!(!gate.stopped());
    }
    gate.observe(true, 0);
    assert!(!gate.stopped(), "inside the grace period");
    std::thread::sleep(std::time::Duration::from_millis(GRACE_MS + 50));
    gate.observe(true, 0);
    assert!(gate.stopped(), "after the grace period");
    // A person's input stops Zen even mid-action.
    gate.arm();
    let _zen = gate.acting();
    gate.observe(false, 0);
    assert!(gate.stopped());
}
