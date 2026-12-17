use std::sync::atomic::{AtomicBool, Ordering};

pub const TAG: usize = 0x5A45_4E31;

/// Only trust a matching tag on an injected event. Other automation is
/// competing for focus too. Stop stays set until a new explicit request.
#[derive(Default)]
pub struct Gate(AtomicBool);

impl Gate {
    pub fn observe(&self, injected: bool, extra: usize) -> bool {
        let ours = injected && extra == TAG;
        if !ours {
            self.0.store(true, Ordering::SeqCst);
        }
        ours
    }
    pub fn stopped(&self) -> bool {
        self.0.load(Ordering::SeqCst)
    }
    pub fn arm(&self) {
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
