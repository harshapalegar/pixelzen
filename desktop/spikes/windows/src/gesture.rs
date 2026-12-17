//! All times are monotonic milliseconds. The hook never records ordinary keys.
pub const HOLD_MS: u64 = 120;
const GAP_MS: u64 = 350;

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum Action {
    Talk,
    Send,
    Cancel,
    HandsFree,
}

#[derive(Default)]
pub struct Gesture {
    since: Option<u64>,
    last_tap: Option<u64>,
    talking: bool,
    latched: bool,
    blocked: bool,
}

impl Gesture {
    pub fn is_latched(&self) -> bool {
        self.latched
    }
    /// Call on each change and on timer ticks. A held second tap latches until
    /// the next chord. A shortcut stays cancelled through modifier repeats.
    pub fn update(&mut self, now: u64, chord: bool, other_down: bool) -> Option<Action> {
        if other_down {
            self.last_tap = None;
            if chord {
                self.blocked = true;
                self.since = None;
                let active = self.talking || self.latched;
                self.talking = false;
                self.latched = false;
                return active.then_some(Action::Cancel);
            }
        }
        if !chord {
            self.blocked = false;
            if let Some(start) = self.since.take() {
                if std::mem::take(&mut self.talking) {
                    return Some(Action::Send);
                }
                if !other_down && !self.latched && now - start < HOLD_MS {
                    self.last_tap = Some(now);
                }
            }
            return None;
        }
        if self.blocked || self.talking {
            return None;
        }
        if self.since.is_none() && self.latched {
            self.latched = false;
            self.blocked = true;
            return Some(Action::Send);
        }
        let start = *self.since.get_or_insert(now);
        if now - start < HOLD_MS || self.latched {
            return None;
        }
        if self
            .last_tap
            .take()
            .is_some_and(|tap| start - tap <= GAP_MS)
        {
            self.latched = true;
            Some(Action::HandsFree)
        } else {
            self.talking = true;
            Some(Action::Talk)
        }
    }

    /// Losing the input desktop is not consent to send a partial recording.
    pub fn interrupt(&mut self) -> Option<Action> {
        let active = self.talking || self.latched;
        *self = Self::default();
        active.then_some(Action::Cancel)
    }
}

#[cfg(test)]
mod tests {
    use super::{Action::*, *};
    #[test]
    fn tap_does_nothing_and_expires() {
        let mut g = Gesture::default();
        assert_eq!(g.update(0, true, false), None);
        assert_eq!(g.update(100, false, false), None);
        g.update(500, true, false);
        assert_eq!(g.update(620, true, false), Some(Talk));
        assert_eq!(g.update(640, true, false), None);
        assert_eq!(g.update(641, false, false), Some(Send));
        assert_eq!(g.update(642, false, false), None);
    }
    #[test]
    fn shortcut_before_or_after_threshold() {
        for elapsed in [40, 150] {
            let mut g = Gesture::default();
            g.update(0, true, false);
            g.update(elapsed, true, false);
            assert_eq!(
                g.update(elapsed + 1, true, true),
                (elapsed >= HOLD_MS).then_some(Cancel)
            );
            assert_eq!(g.update(400, true, false), None);
            assert_eq!(g.update(600, true, false), None);
            assert_eq!(g.update(700, false, false), None);
        }
    }
    #[test]
    fn hold_last_tap_then_release_and_stop() {
        for taps in 1..=2 {
            let mut g = Gesture::default();
            for i in 0..taps {
                g.update(i * 100, true, false);
                g.update(i * 100 + 50, false, false);
            }
            g.update(210, true, false);
            assert_eq!(g.update(330, true, false), Some(HandsFree));
            assert_eq!(g.update(400, true, false), None);
            assert_eq!(g.update(410, false, false), None);
            assert_eq!(g.update(440, true, false), Some(Send));
            assert_eq!(g.update(650, true, false), None);
        }
    }
    #[test]
    fn shortcut_during_second_hold_cancels_hands_free() {
        let mut g = Gesture::default();
        g.update(0, true, false);
        g.update(50, false, false);
        g.update(100, true, false);
        assert_eq!(g.update(220, true, false), Some(HandsFree));
        assert_eq!(g.update(240, true, true), Some(Cancel));
        assert!(!g.is_latched());
        assert_eq!(g.update(250, false, false), None);
    }
    #[test]
    fn desktop_loss_cancels_and_forgets_modifiers() {
        let mut g = Gesture::default();
        g.update(0, true, false);
        g.update(120, true, false);
        assert_eq!(g.interrupt(), Some(Cancel));
        assert_eq!(g.update(300, false, false), None);
        assert_eq!(g.interrupt(), None);
    }
}
