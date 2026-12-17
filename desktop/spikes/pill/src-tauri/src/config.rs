use serde::{Deserialize, Serialize};

/// Fixed logical canvas size of the transparent pill window.
/// Keeping the native window at its maximum size avoids resize flashes on state changes;
/// everything outside `PillRect` lets clicks pass straight through.
pub const WINDOW_LOGICAL_WIDTH: i32 = 560;
pub const WINDOW_LOGICAL_HEIGHT: i32 = 520;

/// Interactive pill bounding box in window-local logical CSS pixels.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct PillRect {
    pub x: i32,
    pub y: i32,
    pub width: i32,
    pub height: i32,
}

impl Default for PillRect {
    fn default() -> Self {
        // Resting pill centered at the top of the 560px canvas (168 + 2*6 = 180px wide, 24px tall)
        Self {
            x: (WINDOW_LOGICAL_WIDTH - 180) / 2,
            y: 0,
            width: 180,
            height: 24,
        }
    }
}

impl PillRect {
    pub fn contains(&self, px: i32, py: i32) -> bool {
        px >= self.x && px < self.x + self.width && py >= self.y && py < self.y + self.height
    }

    pub fn scaled(&self, scale: f64) -> Self {
        Self {
            x: (self.x as f64 * scale).round() as i32,
            y: (self.y as f64 * scale).round() as i32,
            width: (self.width as f64 * scale).round().max(1.0) as i32,
            height: (self.height as f64 * scale).round().max(1.0) as i32,
        }
    }
}

/// Monitor rectangle (origin + size) in either physical pixels (Windows) or GDK logical pixels (Linux).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct MonitorRect {
    pub x: i32,
    pub y: i32,
    pub width: i32,
    pub height: i32,
}

/// Computes the top-centre window origin for a window of `(win_w, win_h)` on `monitor`.
pub fn top_center_origin(monitor: MonitorRect, win_w: i32, win_h: i32) -> (i32, i32, i32, i32) {
    let x = monitor.x + (monitor.width - win_w) / 2;
    let y = monitor.y;
    (x, y, win_w, win_h)
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct IdleTelemetry {
    pub frames_rendered: u64,
    pub active_raf: bool,
    pub active_timers: u32,
}

#[derive(Debug, Clone)]
pub struct SelftestArgs {
    pub enabled: bool,
    pub out_dir: std::path::PathBuf,
    pub idle_secs: u64,
    pub latency_runs: usize,
}

impl SelftestArgs {
    pub fn from_env() -> Self {
        let mut enabled = false;
        let mut out_dir = std::path::PathBuf::from("selftest-out");
        let mut idle_secs = 20u64;
        let mut latency_runs = 50usize;

        let mut args = std::env::args().skip(1);
        while let Some(arg) = args.next() {
            match arg.as_str() {
                "--selftest" => enabled = true,
                "--out-dir" => {
                    if let Some(v) = args.next() {
                        out_dir = std::path::PathBuf::from(v);
                    }
                }
                "--idle-secs" => {
                    if let Some(v) = args.next() {
                        if let Ok(n) = v.parse::<u64>() {
                            idle_secs = n;
                        }
                    }
                }
                "--latency-runs" => {
                    if let Some(v) = args.next() {
                        if let Ok(n) = v.parse::<usize>() {
                            latency_runs = n.max(1);
                        }
                    }
                }
                _ => {}
            }
        }

        Self {
            enabled,
            out_dir,
            idle_secs,
            latency_runs,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn top_center_places_window_flush_at_top_center() {
        let mon = MonitorRect {
            x: 1920,
            y: 0,
            width: 2560,
            height: 1440,
        };
        let (x, y, w, h) = top_center_origin(mon, 840, 780);
        assert_eq!((x, y, w, h), (1920 + 860, 0, 840, 780));
    }

    #[test]
    fn pill_rect_scaling_and_hit_test() {
        let r = PillRect::default();
        assert!(r.contains(280, 12));
        assert!(!r.contains(20, 400));
        let scaled = r.scaled(1.5);
        assert_eq!(scaled.width, 270);
        assert_eq!(scaled.height, 36);
    }
}
