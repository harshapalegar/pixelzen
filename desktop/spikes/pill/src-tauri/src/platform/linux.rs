use std::collections::{HashMap, HashSet};
use std::ffi::{c_char, c_int, c_void, CString};
use std::path::Path;
use std::process::Command;
use std::sync::{Mutex, OnceLock};

use cairo::{RectangleInt, Region};
use gdk::prelude::{DeviceExt, MonitorExt, SeatExt};
use glib::translate::ToGlibPtr;
use gtk::prelude::{GtkWindowExt, WidgetExt};
use tauri::WebviewWindow;
use wayland_client::protocol::wl_registry;
use wayland_client::{Connection, Dispatch, QueueHandle};
use x11rb::connection::Connection as X11Connection;
use x11rb::errors::ReplyError;
use x11rb::protocol::shape::{self, SK};
use x11rb::protocol::xproto::{ConnectionExt as XprotoExt, ImageFormat};

use crate::config::{
    top_center_origin, MonitorRect, PillRect, WINDOW_LOGICAL_HEIGHT, WINDOW_LOGICAL_WIDTH,
};
use crate::platform::{
    write_rgba_png, ClickThroughCheck, FocusSnapshot, ProcessMetric, ProcessTreeSnapshot,
    StartupReport, WindowSetupReport,
};

/// Dynamic FFI binding to `libgtk-layer-shell.so.0`.
/// Why dlopen instead of the `gtk-layer-shell` Rust crate:
/// 1. `gtk-layer-shell` 0.8 on crates.io is unmaintained and pins `gtk 0.18` / `gdk-sys 0.18`,
///    which conflicts with `tauri 2.13` (`gtk 0.19` / `gdk-sys 0.19`).
/// 2. Runtime `dlopen` lets the binary run cleanly on X11/GNOME machines even if
///    `libgtk-layer-shell` is not installed, falling back to XWayland/X11 instead of failing to load.
mod layer_shell_ffi {
    use super::*;

    pub const LAYER_OVERLAY: c_int = 3;
    pub const EDGE_LEFT: c_int = 0;
    pub const EDGE_RIGHT: c_int = 1;
    pub const EDGE_TOP: c_int = 2;
    pub const EDGE_BOTTOM: c_int = 3;
    pub const KEYBOARD_NONE: c_int = 0;
    pub const KEYBOARD_ON_DEMAND: c_int = 2;

    pub struct LayerShellLib {
        is_supported: unsafe extern "C" fn() -> c_int,
        init_for_window: unsafe extern "C" fn(*mut c_void),
        set_layer: unsafe extern "C" fn(*mut c_void, c_int),
        set_anchor: unsafe extern "C" fn(*mut c_void, c_int, c_int),
        set_margin: unsafe extern "C" fn(*mut c_void, c_int, c_int),
        set_exclusive_zone: unsafe extern "C" fn(*mut c_void, c_int),
        set_keyboard_mode: unsafe extern "C" fn(*mut c_void, c_int),
        set_namespace: unsafe extern "C" fn(*mut c_void, *const c_char),
        set_monitor: unsafe extern "C" fn(*mut c_void, *mut c_void),
    }

    unsafe impl Send for LayerShellLib {}
    unsafe impl Sync for LayerShellLib {}

    static LIB: OnceLock<Option<LayerShellLib>> = OnceLock::new();

    unsafe fn load_sym<T>(handle: *mut c_void, name: &str) -> Option<T> {
        let cname = CString::new(name).ok()?;
        let ptr = libc::dlsym(handle, cname.as_ptr());
        if ptr.is_null() {
            return None;
        }
        Some(std::mem::transmute_copy::<*mut c_void, T>(&ptr))
    }

    pub fn load() -> Option<&'static LayerShellLib> {
        LIB.get_or_init(|| unsafe {
            let candidates = ["libgtk-layer-shell.so.0", "libgtk-layer-shell.so"];
            let mut handle = std::ptr::null_mut();
            for cand in candidates {
                if let Ok(cname) = CString::new(cand) {
                    // RTLD_GLOBAL | RTLD_NOW so libgtk-layer-shell interposes wl_surface hooks cleanly
                    let h = libc::dlopen(cname.as_ptr(), libc::RTLD_NOW | libc::RTLD_GLOBAL);
                    if !h.is_null() {
                        handle = h;
                        break;
                    }
                }
            }
            if handle.is_null() {
                return None;
            }
            Some(LayerShellLib {
                is_supported: load_sym(handle, "gtk_layer_is_supported")?,
                init_for_window: load_sym(handle, "gtk_layer_init_for_window")?,
                set_layer: load_sym(handle, "gtk_layer_set_layer")?,
                set_anchor: load_sym(handle, "gtk_layer_set_anchor")?,
                set_margin: load_sym(handle, "gtk_layer_set_margin")?,
                set_exclusive_zone: load_sym(handle, "gtk_layer_set_exclusive_zone")?,
                set_keyboard_mode: load_sym(handle, "gtk_layer_set_keyboard_mode")?,
                set_namespace: load_sym(handle, "gtk_layer_set_namespace")?,
                set_monitor: load_sym(handle, "gtk_layer_set_monitor")?,
            })
        })
        .as_ref()
    }

    impl LayerShellLib {
        pub fn is_supported(&self) -> bool {
            unsafe { (self.is_supported)() != 0 }
        }

        pub fn init_for_window(&self, win: &gtk::ApplicationWindow) {
            let ptr: *mut gtk::ffi::GtkApplicationWindow = win.to_glib_none().0;
            unsafe { (self.init_for_window)(ptr as *mut c_void) };
        }

        pub fn set_layer(&self, win: &gtk::ApplicationWindow, layer: c_int) {
            let ptr: *mut gtk::ffi::GtkApplicationWindow = win.to_glib_none().0;
            unsafe { (self.set_layer)(ptr as *mut c_void, layer) };
        }

        pub fn set_anchor(&self, win: &gtk::ApplicationWindow, edge: c_int, anchor: bool) {
            let ptr: *mut gtk::ffi::GtkApplicationWindow = win.to_glib_none().0;
            unsafe { (self.set_anchor)(ptr as *mut c_void, edge, if anchor { 1 } else { 0 }) };
        }

        pub fn set_margin(&self, win: &gtk::ApplicationWindow, edge: c_int, margin: c_int) {
            let ptr: *mut gtk::ffi::GtkApplicationWindow = win.to_glib_none().0;
            unsafe { (self.set_margin)(ptr as *mut c_void, edge, margin) };
        }

        pub fn set_exclusive_zone(&self, win: &gtk::ApplicationWindow, zone: c_int) {
            let ptr: *mut gtk::ffi::GtkApplicationWindow = win.to_glib_none().0;
            unsafe { (self.set_exclusive_zone)(ptr as *mut c_void, zone) };
        }

        pub fn set_keyboard_mode(&self, win: &gtk::ApplicationWindow, mode: c_int) {
            let ptr: *mut gtk::ffi::GtkApplicationWindow = win.to_glib_none().0;
            unsafe { (self.set_keyboard_mode)(ptr as *mut c_void, mode) };
        }

        pub fn set_namespace(&self, win: &gtk::ApplicationWindow, ns: &str) {
            if let Ok(cns) = CString::new(ns) {
                let ptr: *mut gtk::ffi::GtkApplicationWindow = win.to_glib_none().0;
                unsafe { (self.set_namespace)(ptr as *mut c_void, cns.as_ptr()) };
            }
        }

        pub fn set_monitor(&self, win: &gtk::ApplicationWindow, monitor: &gdk::Monitor) {
            let wptr: *mut gtk::ffi::GtkApplicationWindow = win.to_glib_none().0;
            let mptr: *mut gdk::ffi::GdkMonitor = monitor.to_glib_none().0;
            unsafe { (self.set_monitor)(wptr as *mut c_void, mptr as *mut c_void) };
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum LinuxMode {
    LayerShell,
    XWayland,
    X11,
}

impl LinuxMode {
    fn as_str(&self) -> &'static str {
        match self {
            LinuxMode::LayerShell => "layer-shell",
            LinuxMode::XWayland => "xwayland",
            LinuxMode::X11 => "x11",
        }
    }
}

/// Minimal Wayland registry listener to check whether the running compositor advertises
/// `zwlr_layer_shell_v1` BEFORE GTK initializes (so GNOME Wayland cleanly falls back to XWayland).
struct LayerShellProbe {
    has_layer_shell: bool,
}

impl Dispatch<wl_registry::WlRegistry, ()> for LayerShellProbe {
    fn event(
        state: &mut Self,
        _proxy: &wl_registry::WlRegistry,
        event: wl_registry::Event,
        _data: &(),
        _conn: &Connection,
        _qh: &QueueHandle<Self>,
    ) {
        if let wl_registry::Event::Global { interface, .. } = event {
            if interface == "zwlr_layer_shell_v1" {
                state.has_layer_shell = true;
            }
        }
    }
}

fn probe_wayland_layer_shell() -> Option<bool> {
    let conn = Connection::connect_to_env().ok()?;
    let display = conn.display();
    let mut queue = conn.new_event_queue();
    let qh = queue.handle();
    let _registry = display.get_registry(&qh, ());
    let mut state = LayerShellProbe {
        has_layer_shell: false,
    };
    queue.roundtrip(&mut state).ok()?;
    Some(state.has_layer_shell)
}

fn detect_nvidia_proprietary() -> bool {
    Path::new("/sys/module/nvidia").exists() || Path::new("/proc/driver/nvidia/version").exists()
}

fn has_drm_render_node() -> bool {
    let Ok(entries) = std::fs::read_dir("/dev/dri") else {
        return false;
    };
    entries.flatten().any(|e| {
        e.file_name()
            .to_str()
            .map(|n| n.starts_with("renderD"))
            .unwrap_or(false)
    })
}

/// Runs BEFORE Tauri/GTK initializes. Picks layer-shell vs XWayland vs X11 and applies the
/// WebKitGTK DMA-BUF workaround ONLY on proprietary NVIDIA or headless no-DRM environments
/// so Intel/AMD desktops keep full hardware rendering speed.
pub fn prepare_startup_env() -> StartupReport {
    let wayland = std::env::var("WAYLAND_DISPLAY").unwrap_or_default();
    let x11 = std::env::var("DISPLAY").unwrap_or_default();
    let session = std::env::var("XDG_SESSION_TYPE").unwrap_or_default();
    let desktop = std::env::var("XDG_CURRENT_DESKTOP").unwrap_or_default();
    let forced = std::env::var("ZEN_LINUX_BACKEND").unwrap_or_default();
    let mut notes = Vec::new();

    let mode = if !forced.is_empty() {
        notes.push(format!("forced via ZEN_LINUX_BACKEND={forced}"));
        match forced.as_str() {
            "layer-shell" => LinuxMode::LayerShell,
            "xwayland" => LinuxMode::XWayland,
            _ => LinuxMode::X11,
        }
    } else if !wayland.is_empty() {
        match probe_wayland_layer_shell() {
            Some(true) => {
                if layer_shell_ffi::load().is_some() {
                    notes.push("Wayland registry advertised zwlr_layer_shell_v1 and libgtk-layer-shell.so.0 loaded".into());
                    LinuxMode::LayerShell
                } else {
                    notes.push("Wayland compositor advertises zwlr_layer_shell_v1, but libgtk-layer-shell.so.0 is missing; falling back to XWayland".into());
                    LinuxMode::XWayland
                }
            }
            Some(false) => {
                notes.push(format!(
                    "Wayland compositor ({desktop}) has no zwlr_layer_shell_v1; falling back to XWayland (GDK_BACKEND=x11)"
                ));
                LinuxMode::XWayland
            }
            None => {
                notes.push("Wayland probe failed; falling back to X11/XWayland".into());
                if !x11.is_empty() {
                    LinuxMode::XWayland
                } else {
                    LinuxMode::LayerShell
                }
            }
        }
    } else {
        notes.push("X11 session detected (no WAYLAND_DISPLAY)".into());
        LinuxMode::X11
    };

    match mode {
        LinuxMode::LayerShell => {
            // Load libgtk-layer-shell before GTK/Wayland init so its wl_surface hooks are in place
            let _ = layer_shell_ffi::load();
            std::env::set_var("GDK_BACKEND", "wayland");
        }
        LinuxMode::XWayland | LinuxMode::X11 => {
            std::env::set_var("GDK_BACKEND", "x11");
        }
    }

    // Handle known NVIDIA/WebKitGTK DMA-BUF issues without penalizing Intel/AMD GPUs.
    let nvidia_workaround = if std::env::var_os("WEBKIT_DISABLE_DMABUF_RENDERER").is_some() {
        "user-provided WEBKIT_DISABLE_DMABUF_RENDERER kept".into()
    } else if detect_nvidia_proprietary() {
        std::env::set_var("WEBKIT_DISABLE_DMABUF_RENDERER", "1");
        "enabled WEBKIT_DISABLE_DMABUF_RENDERER=1 (NVIDIA proprietary driver detected)".into()
    } else if !has_drm_render_node() {
        std::env::set_var("WEBKIT_DISABLE_DMABUF_RENDERER", "1");
        "enabled WEBKIT_DISABLE_DMABUF_RENDERER=1 (no /dev/dri/renderD* node; headless Xvfb/virtual)".into()
    } else {
        "not applied (non-NVIDIA GPU with DRM render node keeps DMA-BUF acceleration)".into()
    };

    let display_env =
        format!("session={session} desktop={desktop} WAYLAND_DISPLAY={wayland} DISPLAY={x11}");
    eprintln!(
        "[pill/linux] selected backend={} ({display_env}); graphics: {nvidia_workaround}",
        mode.as_str()
    );

    StartupReport {
        os: "linux".into(),
        arch: std::env::consts::ARCH.into(),
        backend: mode.as_str().into(),
        display_env,
        nvidia_workaround,
        notes,
    }
}

pub struct LinuxBackend {
    mode: LinuxMode,
    window_origin: Mutex<(i32, i32)>,
}

impl LinuxBackend {
    pub fn attach(
        window: &WebviewWindow,
        startup: &StartupReport,
    ) -> Result<(Self, WindowSetupReport), String> {
        let mode = match startup.backend.as_str() {
            "layer-shell" => LinuxMode::LayerShell,
            "xwayland" => LinuxMode::XWayland,
            _ => LinuxMode::X11,
        };

        let gtk_win = window
            .gtk_window()
            .map_err(|e| format!("failed to get GTK window: {e}"))?;

        gtk_win.set_decorated(false);
        gtk_win.set_app_paintable(true);
        gtk_win.set_resizable(false);
        gtk_win.set_default_size(WINDOW_LOGICAL_WIDTH, WINDOW_LOGICAL_HEIGHT);
        gtk_win.set_size_request(WINDOW_LOGICAL_WIDTH, WINDOW_LOGICAL_HEIGHT);
        gtk_win.set_accept_focus(false);
        gtk_win.set_focus_on_map(false);
        gtk_win.set_skip_taskbar_hint(true);
        gtk_win.set_skip_pager_hint(true);

        if let Some(screen) = WidgetExt::screen(&gtk_win) {
            if let Some(visual) = screen.rgba_visual() {
                gtk_win.set_visual(Some(&visual));
            }
        }

        let mut exclude_note = "not possible here (Linux has no WDA_EXCLUDEFROMCAPTURE equivalent; PixelZen hides Zen before screenshots per CROSS-PLATFORM-PLAN §6)".to_string();
        let (monitor, scale, origin) = match mode {
            LinuxMode::LayerShell => {
                let ls = layer_shell_ffi::load()
                    .ok_or_else(|| "libgtk-layer-shell.so.0 could not be loaded".to_string())?;
                if !ls.is_supported() {
                    return Err("libgtk-layer-shell reported unsupported after Wayland init".into());
                }
                if gtk_win.is_realized() {
                    gtk_win.unrealize();
                }
                ls.init_for_window(&gtk_win);
                ls.set_layer(&gtk_win, layer_shell_ffi::LAYER_OVERLAY);
                ls.set_anchor(&gtk_win, layer_shell_ffi::EDGE_TOP, true);
                ls.set_anchor(&gtk_win, layer_shell_ffi::EDGE_LEFT, false);
                ls.set_anchor(&gtk_win, layer_shell_ffi::EDGE_RIGHT, false);
                ls.set_anchor(&gtk_win, layer_shell_ffi::EDGE_BOTTOM, false);
                ls.set_margin(&gtk_win, layer_shell_ffi::EDGE_TOP, 0);
                // -1 ignores panels/bars so pill sits flush with the top edge over fullscreen apps
                ls.set_exclusive_zone(&gtk_win, -1);
                ls.set_keyboard_mode(&gtk_win, layer_shell_ffi::KEYBOARD_NONE);
                ls.set_namespace(&gtk_win, "pixelzen-pill");

                let (mon_rect, scale, mon_opt) = active_gdk_monitor(&gtk_win);
                if let Some(mon) = mon_opt {
                    ls.set_monitor(&gtk_win, &mon);
                }
                let (x, y, _, _) =
                    top_center_origin(mon_rect, WINDOW_LOGICAL_WIDTH, WINDOW_LOGICAL_HEIGHT);
                exclude_note.push_str("; layer-shell Overlay + KeyboardMode::None configured");
                (mon_rect, scale, (x, y))
            }
            LinuxMode::X11 | LinuxMode::XWayland => {
                gtk_win.set_type_hint(gdk::WindowTypeHint::Utility);
                gtk_win.set_keep_above(true);
                gtk_win.stick();

                let (mon_rect, scale, _) = active_gdk_monitor(&gtk_win);
                let (x, y, _, _) =
                    top_center_origin(mon_rect, WINDOW_LOGICAL_WIDTH, WINDOW_LOGICAL_HEIGHT);
                gtk_win.move_(x, y);
                (mon_rect, scale, (x, y))
            }
        };

        // Apply initial resting input shape before showing so empty area is click-through from frame 0
        apply_input_region(&gtk_win, PillRect::default());
        gtk_win.show_all();
        if mode != LinuxMode::LayerShell {
            gtk_win.move_(origin.0, origin.1);
            gtk_win.set_keep_above(true);
        }
        apply_input_region(&gtk_win, PillRect::default());

        // Re-center on monitor topology changes
        if let Some(display) = gdk::Display::default() {
            let win_clone = window.clone();
            let mode_copy = mode;
            display.connect_monitor_added(move |_, _| {
                reposition_gtk(&win_clone, mode_copy);
            });
            let win_clone2 = window.clone();
            let mode_copy2 = mode;
            display.connect_monitor_removed(move |_, _| {
                reposition_gtk(&win_clone2, mode_copy2);
            });
        }

        let report = WindowSetupReport {
            monitor,
            scale_factor: scale,
            window_origin: origin,
            exclude_from_capture: exclude_note,
            always_on_top: true,
            skip_taskbar: true,
            non_activating: true,
        };

        Ok((
            Self {
                mode,
                window_origin: Mutex::new(origin),
            },
            report,
        ))
    }

    pub fn update_pill_bounds(&self, window: &WebviewWindow, bounds: PillRect) {
        let win = window.clone();
        let _ = window.run_on_main_thread(move || {
            if let Ok(gtk_win) = win.gtk_window() {
                apply_input_region(&gtk_win, bounds);
            }
        });
    }

    pub fn set_focusable(&self, window: &WebviewWindow, focusable: bool) {
        let win = window.clone();
        let mode = self.mode;
        let _ = window.run_on_main_thread(move || {
            if let Ok(gtk_win) = win.gtk_window() {
                match mode {
                    LinuxMode::LayerShell => {
                        if let Some(ls) = layer_shell_ffi::load() {
                            let kb = if focusable {
                                layer_shell_ffi::KEYBOARD_ON_DEMAND
                            } else {
                                layer_shell_ffi::KEYBOARD_NONE
                            };
                            ls.set_keyboard_mode(&gtk_win, kb);
                        }
                        gtk_win.set_accept_focus(focusable);
                    }
                    LinuxMode::X11 | LinuxMode::XWayland => {
                        gtk_win.set_accept_focus(focusable);
                        if focusable {
                            gtk_win.present();
                        }
                    }
                }
            }
        });
    }

    pub fn reposition_to_pointer_monitor(&self, window: &WebviewWindow) {
        let win = window.clone();
        let mode = self.mode;
        if let Some(origin) = reposition_gtk(&win, mode) {
            if let Ok(mut guard) = self.window_origin.lock() {
                *guard = origin;
            }
        }
    }

    pub fn probe_focus(&self, window: &WebviewWindow) -> FocusSnapshot {
        let pill_is_active = window.is_focused().unwrap_or(false);
        if self.mode == LinuxMode::LayerShell {
            return FocusSnapshot {
                status: "not possible here (Wayland isolates foreign focused windows; verified pill_is_active via GTK)".into(),
                window_id: None,
                title: None,
                pill_is_active,
            };
        }

        match x11rb::connect(None) {
            Ok((conn, _)) => match conn
                .get_input_focus()
                .map_err(ReplyError::from)
                .and_then(|c| c.reply())
            {
                Ok(reply) => FocusSnapshot {
                    status: "measured".into(),
                    window_id: Some(format!("0x{:x}", reply.focus)),
                    title: None,
                    pill_is_active,
                },
                Err(e) => FocusSnapshot {
                    status: format!("error: {e}"),
                    window_id: None,
                    title: None,
                    pill_is_active,
                },
            },
            Err(e) => FocusSnapshot {
                status: format!("not possible here (X11 connect failed: {e})"),
                window_id: None,
                title: None,
                pill_is_active,
            },
        }
    }

    pub fn probe_click_through(
        &self,
        window: &WebviewWindow,
        bounds: PillRect,
    ) -> ClickThroughCheck {
        let inside_pt = (bounds.x + bounds.width / 2, bounds.y + bounds.height / 2);
        let outside_pt = (24, WINDOW_LOGICAL_HEIGHT - 40);

        if self.mode == LinuxMode::LayerShell {
            return ClickThroughCheck {
                status: "not possible here (Wayland compositors do not expose foreign hit-test queries to clients)".into(),
                pill_rect: bounds,
                inside_point: inside_pt,
                outside_point: outside_pt,
                inside_hits_pill: None,
                outside_passes_through: None,
                note: "wl_surface input region applied via gtk_widget_input_shape_combine_region".into(),
            };
        }

        let Some(xid) = get_x11_window_id(window) else {
            return ClickThroughCheck {
                status: "not possible here (could not read X11 window id)".into(),
                pill_rect: bounds,
                inside_point: inside_pt,
                outside_point: outside_pt,
                inside_hits_pill: None,
                outside_passes_through: None,
                note: String::new(),
            };
        };

        match x11rb::connect(None) {
            Ok((conn, _)) => {
                match shape::get_rectangles(&conn, xid, SK::INPUT)
                    .map_err(ReplyError::from)
                    .and_then(|c| c.reply())
                {
                    Ok(reply) => {
                        let scale = window.scale_factor().unwrap_or(1.0);
                        let in_scaled = (
                            (inside_pt.0 as f64 * scale).round() as i32,
                            (inside_pt.1 as f64 * scale).round() as i32,
                        );
                        let out_scaled = (
                            (outside_pt.0 as f64 * scale).round() as i32,
                            (outside_pt.1 as f64 * scale).round() as i32,
                        );
                        let hit_in = reply.rectangles.iter().any(|r| {
                            in_scaled.0 >= r.x as i32
                                && in_scaled.0 < (r.x as i32 + r.width as i32)
                                && in_scaled.1 >= r.y as i32
                                && in_scaled.1 < (r.y as i32 + r.height as i32)
                        });
                        let hit_out = reply.rectangles.iter().any(|r| {
                            out_scaled.0 >= r.x as i32
                                && out_scaled.0 < (r.x as i32 + r.width as i32)
                                && out_scaled.1 >= r.y as i32
                                && out_scaled.1 < (r.y as i32 + r.height as i32)
                        });
                        let outside_passes = !hit_out;
                        ClickThroughCheck {
                            status: if hit_in && outside_passes {
                                "passed".into()
                            } else {
                                "failed".into()
                            },
                            pill_rect: bounds,
                            inside_point: inside_pt,
                            outside_point: outside_pt,
                            inside_hits_pill: Some(hit_in),
                            outside_passes_through: Some(outside_passes),
                            note: format!(
                                "X11 ShapeInput returned {} rect(s) on xid=0x{xid:x}",
                                reply.rectangles.len()
                            ),
                        }
                    }
                    Err(e) => ClickThroughCheck {
                        status: format!("not possible here (XShapeGetRectangles error: {e})"),
                        pill_rect: bounds,
                        inside_point: inside_pt,
                        outside_point: outside_pt,
                        inside_hits_pill: None,
                        outside_passes_through: None,
                        note: String::new(),
                    },
                }
            }
            Err(e) => ClickThroughCheck {
                status: format!("not possible here (X11 connect error: {e})"),
                pill_rect: bounds,
                inside_point: inside_pt,
                outside_point: outside_pt,
                inside_hits_pill: None,
                outside_passes_through: None,
                note: String::new(),
            },
        }
    }

    pub fn capture_window_png(
        &self,
        window: &WebviewWindow,
        out_path: &Path,
    ) -> Result<(), String> {
        let origin = self.window_origin.lock().map(|g| *g).unwrap_or((0, 0));

        if self.mode == LinuxMode::LayerShell {
            if let Some(parent) = out_path.parent() {
                let _ = std::fs::create_dir_all(parent);
            }
            let geom = format!(
                "{},{} {}x{}",
                origin.0.max(0),
                origin.1.max(0),
                WINDOW_LOGICAL_WIDTH,
                WINDOW_LOGICAL_HEIGHT
            );
            let status = Command::new("grim")
                .args(["-g", &geom])
                .arg(out_path)
                .status()
                .map_err(|e| format!("not possible here (grim unavailable: {e})"))?;
            if status.success() {
                return Ok(());
            }
            let status2 = Command::new("grim")
                .arg(out_path)
                .status()
                .map_err(|e| format!("grim failed: {e}"))?;
            if status2.success() {
                return Ok(());
            }
            return Err("not possible here (grim returned non-zero)".into());
        }

        let (conn, screen_num) = x11rb::connect(None).map_err(|e| format!("x11 connect: {e}"))?;
        let screen = &conn.setup().roots[screen_num];
        let scale = window.scale_factor().unwrap_or(1.0);
        let x = (origin.0 as f64 * scale).round().max(0.0) as i16;
        let y = (origin.1 as f64 * scale).round().max(0.0) as i16;
        let w = ((WINDOW_LOGICAL_WIDTH as f64 * scale).round() as u16)
            .min(screen.width_in_pixels.saturating_sub(x as u16))
            .max(1);
        let h = ((WINDOW_LOGICAL_HEIGHT as f64 * scale).round() as u16)
            .min(screen.height_in_pixels.saturating_sub(y as u16))
            .max(1);

        let reply = conn
            .get_image(ImageFormat::Z_PIXMAP, screen.root, x, y, w, h, !0)
            .map_err(|e| format!("get_image req: {e}"))?
            .reply()
            .map_err(|e| format!("get_image reply: {e}"))?;

        if reply.data.len() < (w as usize * h as usize * 4) {
            return Err(format!(
                "unexpected X11 ZPixmap size {} for {}x{}",
                reply.data.len(),
                w,
                h
            ));
        }

        let mut rgba = reply.data;
        for px in rgba.chunks_exact_mut(4) {
            px.swap(0, 2);
            px[3] = 255;
        }
        write_rgba_png(out_path, w as u32, h as u32, &rgba)
    }

    pub fn shutdown(&self) {}
}

fn active_gdk_monitor(
    gtk_win: &gtk::ApplicationWindow,
) -> (MonitorRect, f64, Option<gdk::Monitor>) {
    let display = gdk::Display::default();
    let monitor = display.as_ref().and_then(|d| {
        d.default_seat()
            .and_then(|s| s.pointer())
            .and_then(|p| {
                let (_, px, py) = p.position();
                d.monitor_at_point(px, py)
            })
            .or_else(|| d.primary_monitor())
            .or_else(|| d.monitor(0))
    });

    if let Some(mon) = monitor {
        let geom = mon.geometry();
        let scale = mon.scale_factor().max(1) as f64;
        return (
            MonitorRect {
                x: geom.x(),
                y: geom.y(),
                width: geom.width(),
                height: geom.height(),
            },
            scale,
            Some(mon),
        );
    }

    let scale = gtk_win.scale_factor().max(1) as f64;
    (
        MonitorRect {
            x: 0,
            y: 0,
            width: 1280,
            height: 720,
        },
        scale,
        None,
    )
}

fn reposition_gtk(window: &WebviewWindow, mode: LinuxMode) -> Option<(i32, i32)> {
    let gtk_win = window.gtk_window().ok()?;
    let (mon_rect, _scale, mon_opt) = active_gdk_monitor(&gtk_win);
    let (x, y, _, _) = top_center_origin(mon_rect, WINDOW_LOGICAL_WIDTH, WINDOW_LOGICAL_HEIGHT);
    match mode {
        LinuxMode::LayerShell => {
            if let (Some(ls), Some(mon)) = (layer_shell_ffi::load(), mon_opt) {
                ls.set_monitor(&gtk_win, &mon);
            }
        }
        LinuxMode::X11 | LinuxMode::XWayland => {
            gtk_win.move_(x, y);
        }
    }
    Some((x, y))
}

fn apply_input_region(gtk_win: &gtk::ApplicationWindow, bounds: PillRect) {
    let rect = RectangleInt::new(
        bounds.x,
        bounds.y,
        bounds.width.max(1),
        bounds.height.max(1),
    );
    let region = Region::create_rectangle(&rect);
    gtk_win.input_shape_combine_region(Some(&region));
    if let Some(gdk_win) = gtk_win.window() {
        gdk_win.input_shape_combine_region(&region, 0, 0);
    }
}

fn get_x11_window_id(window: &WebviewWindow) -> Option<u32> {
    use raw_window_handle::{HasWindowHandle, RawWindowHandle};
    let handle = window.window_handle().ok()?;
    match handle.as_raw() {
        RawWindowHandle::Xlib(h) => Some(h.window as u32),
        RawWindowHandle::Xcb(h) => Some(h.window.get()),
        _ => None,
    }
}

pub fn sample_process_tree() -> Result<ProcessTreeSnapshot, String> {
    let root_pid = std::process::id();
    let ticks_per_sec = unsafe { libc::sysconf(libc::_SC_CLK_TCK) }.max(1) as f64;

    let mut children: HashMap<u32, Vec<u32>> = HashMap::new();
    let mut stats: HashMap<u32, (String, f64)> = HashMap::new();

    let Ok(proc_dir) = std::fs::read_dir("/proc") else {
        return Err("cannot read /proc".into());
    };

    for entry in proc_dir.flatten() {
        let Ok(pid) = entry.file_name().to_string_lossy().parse::<u32>() else {
            continue;
        };
        let stat_path = entry.path().join("stat");
        let Ok(content) = std::fs::read_to_string(&stat_path) else {
            continue;
        };
        let (Some(lparen), Some(rparen)) = (content.find('('), content.rfind(')')) else {
            continue;
        };
        let name = content[lparen + 1..rparen].to_string();
        let rest: Vec<&str> = content[rparen + 2..].split_whitespace().collect();
        if rest.len() <= 12 {
            continue;
        }
        let ppid: u32 = rest[1].parse().unwrap_or(0);
        let utime: u64 = rest[11].parse().unwrap_or(0);
        let stime: u64 = rest[12].parse().unwrap_or(0);
        let cpu_seconds = (utime + stime) as f64 / ticks_per_sec;
        children.entry(ppid).or_default().push(pid);
        stats.insert(pid, (name, cpu_seconds));
    }

    let mut pids = HashSet::new();
    let mut queue = vec![root_pid];
    while let Some(pid) = queue.pop() {
        if pids.insert(pid) {
            if let Some(kids) = children.get(&pid) {
                queue.extend(kids.iter().copied());
            }
        }
    }

    let mut processes = Vec::new();
    for pid in pids {
        let (name, cpu_seconds) = stats
            .get(&pid)
            .cloned()
            .unwrap_or_else(|| ("unknown".into(), 0.0));
        let rss_mb = read_proc_rss_mb(pid);
        processes.push(ProcessMetric {
            pid,
            name,
            cpu_seconds,
            rss_mb,
        });
    }
    processes.sort_by_key(|p| p.pid);
    Ok(ProcessTreeSnapshot { processes })
}

fn read_proc_rss_mb(pid: u32) -> f64 {
    let Ok(status) = std::fs::read_to_string(format!("/proc/{pid}/status")) else {
        return 0.0;
    };
    for line in status.lines() {
        if let Some(rest) = line.strip_prefix("VmRSS:") {
            let kb: f64 = rest
                .split_whitespace()
                .next()
                .and_then(|s| s.parse().ok())
                .unwrap_or(0.0);
            return kb / 1024.0;
        }
    }
    0.0
}
