// Minimal macOS stub so `cargo check` succeeds on Apple Silicon during development.
// On macOS PixelZen stays in native Swift (CROSS-PLATFORM-PLAN.md §1); do not launch this binary on macOS.

use std::path::Path;
use tauri::WebviewWindow;

use crate::config::{MonitorRect, PillRect};
use crate::platform::{
    ClickThroughCheck, FocusSnapshot, ProcessTreeSnapshot, StartupReport, WindowSetupReport,
};

pub fn prepare_startup_env() -> StartupReport {
    StartupReport {
        os: "macos".into(),
        arch: std::env::consts::ARCH.into(),
        backend: "macos-stub".into(),
        display_env: "appkit".into(),
        nvidia_workaround: "not applicable on macOS".into(),
        notes: vec!["macOS stays on the native Swift app; this stub is compile-check only".into()],
    }
}

pub struct MacosBackend;

impl MacosBackend {
    pub fn attach(
        _window: &WebviewWindow,
        _startup: &StartupReport,
    ) -> Result<(Self, WindowSetupReport), String> {
        Ok((
            Self,
            WindowSetupReport {
                monitor: MonitorRect {
                    x: 0,
                    y: 0,
                    width: 1440,
                    height: 900,
                },
                scale_factor: 2.0,
                window_origin: (440, 0),
                exclude_from_capture: "not applicable on macOS stub".into(),
                always_on_top: true,
                skip_taskbar: true,
                non_activating: true,
            },
        ))
    }

    pub fn update_pill_bounds(&self, _window: &WebviewWindow, _bounds: PillRect) {}
    pub fn set_focusable(&self, _window: &WebviewWindow, _focusable: bool) {}
    pub fn reposition_to_pointer_monitor(&self, _window: &WebviewWindow) {}

    pub fn probe_focus(&self, _window: &WebviewWindow) -> FocusSnapshot {
        FocusSnapshot {
            status: "not possible here (macOS stub)".into(),
            window_id: None,
            title: None,
            pill_is_active: false,
        }
    }

    pub fn probe_click_through(
        &self,
        _window: &WebviewWindow,
        bounds: PillRect,
    ) -> ClickThroughCheck {
        ClickThroughCheck {
            status: "not possible here (macOS stub)".into(),
            pill_rect: bounds,
            inside_point: (bounds.x + bounds.width / 2, bounds.y + bounds.height / 2),
            outside_point: (24, 480),
            inside_hits_pill: None,
            outside_passes_through: None,
            note: "macOS uses native Swift app".into(),
        }
    }

    pub fn capture_window_png(
        &self,
        _window: &WebviewWindow,
        _out_path: &Path,
    ) -> Result<(), String> {
        Err("not possible here (macOS stub)".into())
    }

    pub fn shutdown(&self) {}
}

pub fn sample_process_tree() -> Result<ProcessTreeSnapshot, String> {
    Err("not possible here (macOS stub)".into())
}
