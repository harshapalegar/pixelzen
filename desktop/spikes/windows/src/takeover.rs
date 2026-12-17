use std::sync::{
    Mutex,
    atomic::{AtomicBool, Ordering},
};

pub const TAG: usize = 0x5A45_4E31;

/// Only trust a matching tag on an injected event. Other automation is
/// competing for focus too. Stop stays set until a new explicit request.
#[derive(Default)]
pub struct Gate(AtomicBool, Mutex<Option<String>>);

impl Gate {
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
