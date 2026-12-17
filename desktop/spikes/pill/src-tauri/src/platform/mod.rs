use std::path::Path;

use serde::Serialize;
use tauri::WebviewWindow;

use crate::config::{MonitorRect, PillRect};

#[cfg(target_os = "linux")]
mod linux;
#[cfg(target_os = "macos")]
mod macos;
#[cfg(windows)]
mod windows;

#[derive(Debug, Clone, Serialize)]
pub struct StartupReport {
    pub os: String,
    pub arch: String,
    pub backend: String,
    pub display_env: String,
    pub nvidia_workaround: String,
    pub notes: Vec<String>,
}

#[derive(Debug, Clone, Serialize)]
pub struct WindowSetupReport {
    pub monitor: MonitorRect,
    pub scale_factor: f64,
    pub window_origin: (i32, i32),
    pub exclude_from_capture: String,
    pub always_on_top: bool,
    pub skip_taskbar: bool,
    pub non_activating: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct FocusSnapshot {
    pub status: String,
    pub window_id: Option<String>,
    pub title: Option<String>,
    pub pill_is_active: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct ClickThroughCheck {
    pub status: String,
    pub pill_rect: PillRect,
    pub inside_point: (i32, i32),
    pub outside_point: (i32, i32),
    pub inside_hits_pill: Option<bool>,
    pub outside_passes_through: Option<bool>,
    pub note: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct ProcessMetric {
    pub pid: u32,
    pub name: String,
    pub cpu_seconds: f64,
    pub rss_mb: f64,
}

#[derive(Debug, Clone)]
pub struct ProcessTreeSnapshot {
    pub processes: Vec<ProcessMetric>,
}

impl ProcessTreeSnapshot {
    pub fn total_cpu_seconds(&self) -> f64 {
        self.processes.iter().map(|p| p.cpu_seconds).sum()
    }

    pub fn total_rss_mb(&self) -> f64 {
        self.processes.iter().map(|p| p.rss_mb).sum()
    }
}

/// Runs BEFORE Tauri/GTK initialization (crucial on Linux for GDK_BACKEND & WEBKIT_DISABLE_DMABUF_RENDERER).
pub fn prepare_startup_env() -> StartupReport {
    #[cfg(windows)]
    {
        windows::prepare_startup_env()
    }
    #[cfg(target_os = "linux")]
    {
        linux::prepare_startup_env()
    }
    #[cfg(target_os = "macos")]
    {
        macos::prepare_startup_env()
    }
    #[cfg(not(any(windows, target_os = "linux", target_os = "macos")))]
    {
        StartupReport {
            os: std::env::consts::OS.into(),
            arch: std::env::consts::ARCH.into(),
            backend: "unsupported".into(),
            display_env: String::new(),
            nvidia_workaround: "not applicable".into(),
            notes: vec![],
        }
    }
}

pub struct PlatformHandle {
    #[cfg(windows)]
    inner: windows::WindowsBackend,
    #[cfg(target_os = "linux")]
    inner: linux::LinuxBackend,
    #[cfg(target_os = "macos")]
    inner: macos::MacosBackend,
}

impl PlatformHandle {
    pub fn attach(
        window: &WebviewWindow,
        startup: &StartupReport,
    ) -> Result<(Self, WindowSetupReport), String> {
        #[cfg(windows)]
        {
            let (inner, report) = windows::WindowsBackend::attach(window, startup)?;
            Ok((Self { inner }, report))
        }
        #[cfg(target_os = "linux")]
        {
            let (inner, report) = linux::LinuxBackend::attach(window, startup)?;
            Ok((Self { inner }, report))
        }
        #[cfg(target_os = "macos")]
        {
            let (inner, report) = macos::MacosBackend::attach(window, startup)?;
            Ok((Self { inner }, report))
        }
    }

    pub fn update_pill_bounds(&self, window: &WebviewWindow, bounds: PillRect) {
        self.inner.update_pill_bounds(window, bounds);
    }

    pub fn set_focusable(&self, window: &WebviewWindow, focusable: bool) {
        self.inner.set_focusable(window, focusable);
    }

    pub fn reposition_to_pointer_monitor(&self, window: &WebviewWindow) {
        self.inner.reposition_to_pointer_monitor(window);
    }

    pub fn probe_focus(&self, window: &WebviewWindow) -> FocusSnapshot {
        self.inner.probe_focus(window)
    }

    pub fn probe_click_through(
        &self,
        window: &WebviewWindow,
        bounds: PillRect,
    ) -> ClickThroughCheck {
        self.inner.probe_click_through(window, bounds)
    }

    pub fn capture_window_png(
        &self,
        window: &WebviewWindow,
        out_path: &Path,
    ) -> Result<(), String> {
        self.inner.capture_window_png(window, out_path)
    }

    pub fn shutdown(&self) {
        self.inner.shutdown();
    }
}

pub fn sample_process_tree() -> Result<ProcessTreeSnapshot, String> {
    #[cfg(windows)]
    {
        windows::sample_process_tree()
    }
    #[cfg(target_os = "linux")]
    {
        linux::sample_process_tree()
    }
    #[cfg(target_os = "macos")]
    {
        macos::sample_process_tree()
    }
}

/// Shared pure-Rust RGBA PNG writer used by platform screenshot capture in --selftest.
#[allow(dead_code)]
pub fn write_rgba_png(path: &Path, width: u32, height: u32, rgba: &[u8]) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).map_err(|e| format!("create_dir_all: {e}"))?;
    }
    let file = std::fs::File::create(path).map_err(|e| format!("create png: {e}"))?;
    let mut encoder = png::Encoder::new(std::io::BufWriter::new(file), width, height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    let mut writer = encoder
        .write_header()
        .map_err(|e| format!("png header: {e}"))?;
    writer
        .write_image_data(rgba)
        .map_err(|e| format!("png write: {e}"))?;
    Ok(())
}
