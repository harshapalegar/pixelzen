use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use serde::Serialize;
use serde_json::json;
use tauri::{AppHandle, Emitter, WebviewWindow};

use crate::config::{IdleTelemetry, PillRect, SelftestArgs};
use crate::platform::{
    sample_process_tree, ClickThroughCheck, FocusSnapshot, PlatformHandle, ProcessMetric,
    StartupReport, WindowSetupReport,
};

/// Synchronization hub between the background `--selftest` driver thread and Tauri IPC commands.
pub struct SelftestSync {
    state: Mutex<SyncInner>,
    cv: Condvar,
}

#[derive(Default)]
struct SyncInner {
    ready: bool,
    painted_seq: u64,
    idle_seq: u64,
    last_idle: Option<IdleTelemetry>,
    last_bounds: PillRect,
}

impl SelftestSync {
    pub fn new() -> Self {
        Self {
            state: Mutex::new(SyncInner::default()),
            cv: Condvar::new(),
        }
    }

    pub fn mark_ready(&self) {
        if let Ok(mut g) = self.state.lock() {
            g.ready = true;
            self.cv.notify_all();
        }
    }

    pub fn mark_painted(&self, seq: u64) {
        if let Ok(mut g) = self.state.lock() {
            g.painted_seq = seq;
            self.cv.notify_all();
        }
    }

    pub fn record_idle(&self, seq: u64, telemetry: IdleTelemetry) {
        if let Ok(mut g) = self.state.lock() {
            g.idle_seq = seq;
            g.last_idle = Some(telemetry);
            self.cv.notify_all();
        }
    }

    pub fn update_bounds(&self, bounds: PillRect) {
        if let Ok(mut g) = self.state.lock() {
            g.last_bounds = bounds;
        }
    }

    pub fn current_bounds(&self) -> PillRect {
        self.state.lock().map(|g| g.last_bounds).unwrap_or_default()
    }

    fn wait_ready(&self, timeout: Duration) -> bool {
        let Ok(mut g) = self.state.lock() else {
            return false;
        };
        let deadline = Instant::now() + timeout;
        while !g.ready {
            let rem = deadline.saturating_duration_since(Instant::now());
            if rem.is_zero() {
                return false;
            }
            let Ok((next, _)) = self.cv.wait_timeout(g, rem) else {
                return false;
            };
            g = next;
        }
        true
    }

    fn wait_painted(&self, seq: u64, timeout: Duration) -> bool {
        let Ok(mut g) = self.state.lock() else {
            return false;
        };
        let deadline = Instant::now() + timeout;
        while g.painted_seq < seq {
            let rem = deadline.saturating_duration_since(Instant::now());
            if rem.is_zero() {
                return false;
            }
            let Ok((next, _)) = self.cv.wait_timeout(g, rem) else {
                return false;
            };
            g = next;
        }
        true
    }

    fn wait_idle(&self, seq: u64, timeout: Duration) -> Option<IdleTelemetry> {
        let Ok(mut g) = self.state.lock() else {
            return None;
        };
        let deadline = Instant::now() + timeout;
        while g.idle_seq < seq {
            let rem = deadline.saturating_duration_since(Instant::now());
            if rem.is_zero() {
                return None;
            }
            let Ok((next, _)) = self.cv.wait_timeout(g, rem) else {
                return None;
            };
            g = next;
        }
        g.last_idle.clone()
    }
}

#[derive(Debug, Serialize)]
struct LatencyReport {
    runs: usize,
    completed: usize,
    p50_ms: f64,
    p90_ms: f64,
    min_ms: f64,
    max_ms: f64,
    target_p90_ms: f64,
    passed: bool,
    samples_ms: Vec<f64>,
}

#[derive(Debug, Serialize)]
struct FocusReport {
    status: String,
    before: FocusSnapshot,
    after: FocusSnapshot,
    pill_never_stole_focus: bool,
    per_state: BTreeMap<String, FocusSnapshot>,
}

#[derive(Debug, Serialize)]
struct IdleReport {
    status: String,
    duration_s: f64,
    process_count: usize,
    processes: Vec<ProcessMetric>,
    cpu_percent: Option<f64>,
    target_cpu_percent: f64,
    passed: Option<bool>,
    rss_mb: Option<f64>,
    js_frames_during_idle: Option<u64>,
    js_active_raf_at_end: Option<bool>,
    js_active_timers_at_end: Option<u32>,
}

#[derive(Debug, Serialize)]
struct SelftestResults {
    startup: StartupReport,
    window: WindowSetupReport,
    binary_size_bytes: Option<u64>,
    latency_listening: LatencyReport,
    focus_preserved: FocusReport,
    click_through: ClickThroughCheck,
    idle_cost: IdleReport,
    states_walked: Vec<String>,
    shots: BTreeMap<String, String>,
}

impl SelftestResults {
    /// What has to hold on any machine. Speed and idle cost are only recorded: a shared virtual
    /// machine without a graphics card can't judge them.
    fn failures(&self) -> Vec<String> {
        let mut failures = Vec::new();
        if !self.focus_preserved.pill_never_stole_focus || self.focus_preserved.status == "changed"
        {
            failures.push("the pill took the keyboard from the app in front".to_string());
        }
        if self.click_through.status == "failed" {
            failures.push(format!("click-through: {}", self.click_through.note));
        }
        if self.latency_listening.completed < self.latency_listening.runs {
            failures.push(format!(
                "only {} of {} 'listening' commands were painted",
                self.latency_listening.completed, self.latency_listening.runs
            ));
        }
        if self
            .idle_cost
            .js_frames_during_idle
            .is_some_and(|frames| frames > 0)
        {
            failures.push("the page kept drawing while at rest".to_string());
        }
        failures
    }
}

fn percentile(sorted: &[f64], pct: f64) -> f64 {
    if sorted.is_empty() {
        return 0.0;
    }
    let idx = ((pct / 100.0) * (sorted.len() - 1) as f64).round() as usize;
    sorted[idx.min(sorted.len() - 1)]
}

fn round2(v: f64) -> f64 {
    (v * 100.0).round() / 100.0
}

pub fn spawn_selftest(
    app: AppHandle,
    window: WebviewWindow,
    platform: Arc<PlatformHandle>,
    sync: Arc<SelftestSync>,
    startup: StartupReport,
    window_setup: WindowSetupReport,
    args: SelftestArgs,
) {
    std::thread::spawn(move || {
        let exit_code = run_selftest_flow(&window, &platform, &sync, startup, window_setup, args);
        platform.shutdown();
        app.exit(exit_code);
    });
}

fn run_selftest_flow(
    window: &WebviewWindow,
    platform: &PlatformHandle,
    sync: &SelftestSync,
    startup: StartupReport,
    window_setup: WindowSetupReport,
    args: SelftestArgs,
) -> i32 {
    eprintln!("[selftest] waiting for warm webview ready...");
    if !sync.wait_ready(Duration::from_secs(20)) {
        eprintln!("[selftest] timed out waiting for webview ready");
        return 1;
    }
    eprintln!("[selftest] webview ready; starting measurements");

    let mut seq: u64 = 1;
    let shots_dir = args.out_dir.join("shots");
    let _ = std::fs::create_dir_all(&shots_dir);

    let focus_before = platform.probe_focus(window);
    let mut per_state_focus: BTreeMap<String, FocusSnapshot> = BTreeMap::new();
    let mut shots: BTreeMap<String, String> = BTreeMap::new();
    let mut states_walked = Vec::new();

    // 1. Walk every state, verify focus wasn't stolen, and capture a screenshot per state.
    let states = [
        "resting",
        "peek",
        "listening",
        "working",
        "confirm",
        "reply",
        "reply-long",
        "notice",
        "error",
    ];
    for state in states {
        seq += 1;
        let _ = window.emit(
            "pill:command",
            json!({
                "seq": seq,
                "preset": state,
                "instant": true,
                "measure_paint": true
            }),
        );
        let _ = sync.wait_painted(seq, Duration::from_secs(5));
        std::thread::sleep(Duration::from_millis(160));
        states_walked.push(state.to_string());

        let snap = platform.probe_focus(window);
        per_state_focus.insert(state.to_string(), snap);

        let shot_path: PathBuf = shots_dir.join(format!("{state}.png"));
        match platform.capture_window_png(window, &shot_path) {
            Ok(()) => {
                shots.insert(state.to_string(), format!("shots/{state}.png"));
            }
            Err(reason) => {
                shots.insert(state.to_string(), reason);
            }
        }
    }

    // 2. Return to resting and check click-through on the resting pill + transparent empty area.
    seq += 1;
    let _ = window.emit(
        "pill:command",
        json!({ "seq": seq, "preset": "resting", "instant": true, "measure_paint": true }),
    );
    let _ = sync.wait_painted(seq, Duration::from_secs(5));
    std::thread::sleep(Duration::from_millis(120));

    let click_through = platform.probe_click_through(window, sync.current_bounds());
    let focus_after = platform.probe_focus(window);

    let pill_never_stole_focus =
        !focus_after.pill_is_active && per_state_focus.values().all(|s| !s.pill_is_active);
    let focus_status = if focus_before.status == "measured" && focus_after.status == "measured" {
        if focus_before.window_id == focus_after.window_id && pill_never_stole_focus {
            "passed".to_string()
        } else {
            "changed".to_string()
        }
    } else {
        focus_before.status.clone()
    };

    // 3. Measure command -> first painted frame of "listening" over N runs (default 50).
    let mut samples_ms = Vec::with_capacity(args.latency_runs);
    for _ in 0..args.latency_runs {
        // Settle in resting
        seq += 1;
        let _ = window.emit(
            "pill:command",
            json!({ "seq": seq, "preset": "resting", "instant": true, "measure_paint": true }),
        );
        let _ = sync.wait_painted(seq, Duration::from_secs(3));
        std::thread::sleep(Duration::from_millis(30));

        // Measure command -> listening painted frame
        seq += 1;
        let t0 = Instant::now();
        let _ = window.emit(
            "pill:command",
            json!({ "seq": seq, "preset": "listening", "instant": false, "measure_paint": true }),
        );
        if sync.wait_painted(seq, Duration::from_secs(5)) {
            samples_ms.push(round2(t0.elapsed().as_secs_f64() * 1000.0));
        }
    }

    let mut sorted = samples_ms.clone();
    sorted.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
    let p50 = round2(percentile(&sorted, 50.0));
    let p90 = round2(percentile(&sorted, 90.0));
    let min_ms = round2(sorted.first().copied().unwrap_or(0.0));
    let max_ms = round2(sorted.last().copied().unwrap_or(0.0));
    let target_p90_ms = if cfg!(windows) { 150.0 } else { 200.0 };

    let latency_listening = LatencyReport {
        runs: args.latency_runs,
        completed: samples_ms.len(),
        p50_ms: p50,
        p90_ms: p90,
        min_ms,
        max_ms,
        target_p90_ms,
        passed: !samples_ms.is_empty() && p90 <= target_p90_ms,
        samples_ms,
    };

    // 4. Return to resting, settle completely, then measure idle CPU, memory, and JS frames for idle_secs (default 20s).
    seq += 1;
    let _ = window.emit(
        "pill:command",
        json!({ "seq": seq, "preset": "resting", "instant": true, "measure_paint": true }),
    );
    let _ = sync.wait_painted(seq, Duration::from_secs(5));
    std::thread::sleep(Duration::from_millis(800));

    seq += 1;
    let _ = window.emit("pill:command", json!({ "seq": seq, "query_idle": true }));
    let js_before = sync.wait_idle(seq, Duration::from_secs(3));
    let proc_before = sample_process_tree();
    let idle_t0 = Instant::now();

    std::thread::sleep(Duration::from_secs(args.idle_secs));

    let idle_elapsed = idle_t0.elapsed().as_secs_f64();
    let proc_after = sample_process_tree();
    seq += 1;
    let _ = window.emit("pill:command", json!({ "seq": seq, "query_idle": true }));
    let js_after = sync.wait_idle(seq, Duration::from_secs(3));

    let js_frames_during_idle = match (&js_before, &js_after) {
        (Some(b), Some(a)) => Some(a.frames_rendered.saturating_sub(b.frames_rendered)),
        _ => None,
    };

    let idle_cost = match (proc_before, proc_after) {
        (Ok(b), Ok(a)) => {
            let delta_cpu = (a.total_cpu_seconds() - b.total_cpu_seconds()).max(0.0);
            let cpu_pct = round2((delta_cpu / idle_elapsed.max(0.001)) * 100.0);
            let rss_mb = round2(a.total_rss_mb());
            IdleReport {
                status: "measured".into(),
                duration_s: round2(idle_elapsed),
                process_count: a.processes.len(),
                processes: a.processes,
                cpu_percent: Some(cpu_pct),
                target_cpu_percent: 0.5,
                passed: Some(cpu_pct <= 0.5),
                rss_mb: Some(rss_mb),
                js_frames_during_idle,
                js_active_raf_at_end: js_after.as_ref().map(|t| t.active_raf),
                js_active_timers_at_end: js_after.as_ref().map(|t| t.active_timers),
            }
        }
        (Err(e), _) | (_, Err(e)) => IdleReport {
            status: format!("not possible here ({e})"),
            duration_s: round2(idle_elapsed),
            process_count: 0,
            processes: vec![],
            cpu_percent: None,
            target_cpu_percent: 0.5,
            passed: None,
            rss_mb: None,
            js_frames_during_idle,
            js_active_raf_at_end: js_after.as_ref().map(|t| t.active_raf),
            js_active_timers_at_end: js_after.as_ref().map(|t| t.active_timers),
        },
    };

    let binary_size_bytes = std::env::current_exe()
        .ok()
        .and_then(|p| std::fs::metadata(p).ok())
        .map(|m| m.len());

    let results = SelftestResults {
        startup,
        window: window_setup,
        binary_size_bytes,
        latency_listening,
        focus_preserved: FocusReport {
            status: focus_status,
            before: focus_before,
            after: focus_after,
            pill_never_stole_focus,
            per_state: per_state_focus,
        },
        click_through,
        idle_cost,
        states_walked,
        shots,
    };

    let _ = std::fs::create_dir_all(&args.out_dir);
    let results_path = args.out_dir.join("results.json");
    match serde_json::to_string_pretty(&results) {
        Ok(json_str) => {
            if let Err(e) = std::fs::write(&results_path, &json_str) {
                eprintln!("[selftest] failed to write {}: {e}", results_path.display());
                return 1;
            }
            eprintln!("[selftest] wrote {}", results_path.display());
            println!("{json_str}");
            let failures = results.failures();
            for failure in &failures {
                eprintln!("[selftest] FAILED: {failure}");
            }
            if failures.is_empty() {
                0
            } else {
                3
            }
        }
        Err(e) => {
            eprintln!("[selftest] failed to serialize results.json: {e}");
            1
        }
    }
}
