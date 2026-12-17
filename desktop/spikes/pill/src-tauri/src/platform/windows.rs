use std::collections::{HashMap, HashSet};
use std::ffi::c_void;
use std::mem::{size_of, zeroed};
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU32, Ordering};
use std::sync::{Arc, Mutex};

use tauri::{Emitter, WebviewWindow};
use windows_sys::Win32::Foundation::{
    CloseHandle, GetLastError, BOOL, FILETIME, HWND, LPARAM, LRESULT, POINT, RECT, WPARAM,
};
use windows_sys::Win32::Graphics::Gdi::{
    BitBlt, CreateCompatibleBitmap, CreateCompatibleDC, DeleteDC, DeleteObject, GetDC, GetDIBits,
    GetMonitorInfoW, MonitorFromPoint, ReleaseDC, SelectObject, BITMAPINFO, BITMAPINFOHEADER,
    BI_RGB, DIB_RGB_COLORS, HMONITOR, MONITORINFO, MONITOR_DEFAULTTONEAREST, SRCCOPY,
};
use windows_sys::Win32::System::Diagnostics::ToolHelp::{
    CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W, TH32CS_SNAPPROCESS,
};
use windows_sys::Win32::System::ProcessStatus::{K32GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS};
use windows_sys::Win32::System::Threading::{
    GetCurrentProcessId, GetCurrentThreadId, GetProcessTimes, OpenProcess,
    PROCESS_QUERY_LIMITED_INFORMATION, PROCESS_VM_READ,
};
use windows_sys::Win32::UI::HiDpi::{GetDpiForMonitor, MDT_EFFECTIVE_DPI};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    CallNextHookEx, DispatchMessageW, GetAncestor, GetCursorPos, GetForegroundWindow, GetMessageW,
    GetWindowLongPtrW, GetWindowRect, GetWindowTextW, PostThreadMessageW, SetForegroundWindow,
    SetWindowDisplayAffinity, SetWindowLongPtrW, SetWindowPos, SetWindowsHookExW, ShowWindow,
    TranslateMessage, UnhookWindowsHookEx, WindowFromPoint, GA_ROOT, GWL_EXSTYLE, HHOOK,
    HWND_TOPMOST, MSG, MSLLHOOKSTRUCT, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOOWNERZORDER, SWP_NOSIZE,
    SWP_SHOWWINDOW, SW_SHOWNOACTIVATE, WDA_EXCLUDEFROMCAPTURE, WDA_NONE, WH_MOUSE_LL, WM_MOUSEMOVE,
    WM_QUIT, WS_EX_APPWINDOW, WS_EX_LAYERED, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST,
    WS_EX_TRANSPARENT,
};

use crate::config::{
    top_center_origin, MonitorRect, PillRect, WINDOW_LOGICAL_HEIGHT, WINDOW_LOGICAL_WIDTH,
};
use crate::platform::{
    write_rgba_png, ClickThroughCheck, FocusSnapshot, ProcessMetric, ProcessTreeSnapshot,
    StartupReport, WindowSetupReport,
};

/// What lets the mouse through to the window below. Windows only passes clicks on to another
/// app's window when the window is layered as well as transparent; tao sets the same pair.
const PASS_THROUGH: isize = (WS_EX_TRANSPARENT | WS_EX_LAYERED) as isize;

/// Shared geometry read by the event-driven WH_MOUSE_LL hook thread.
/// No polling timers run: the hook only fires on actual mouse movement.
struct SharedGeometry {
    hwnd: isize,
    win_origin: (i32, i32),
    scale: f64,
    pill_logical: PillRect,
    focusable: bool,
    inside_pill: bool,
    /// A refresh is already on its way to the main thread.
    refresh_queued: bool,
    /// The window that had the keyboard before the pill took it for typing.
    typed_over: isize,
}

static GLOBAL_GEOM: Mutex<Option<Arc<Mutex<SharedGeometry>>>> = Mutex::new(None);
static GLOBAL_WINDOW_EMIT: Mutex<Option<WebviewWindow>> = Mutex::new(None);
static HOOK_THREAD_ID: AtomicU32 = AtomicU32::new(0);
static HOOK_HANDLE: AtomicIsize = AtomicIsize::new(0);
static HOOK_STOPPED: AtomicBool = AtomicBool::new(false);

pub fn prepare_startup_env() -> StartupReport {
    StartupReport {
        os: "windows".into(),
        arch: std::env::consts::ARCH.into(),
        backend: "win32-webview2".into(),
        display_env: "win32-dwm".into(),
        nvidia_workaround: "not applicable on Windows".into(),
        notes: vec![
            "WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST applied to pill HWND".into(),
            "Click-through outside pill via event-driven WH_MOUSE_LL toggling WS_EX_TRANSPARENT (0 idle timers)".into(),
        ],
    }
}

pub struct WindowsBackend {
    hwnd: isize,
    geom: Arc<Mutex<SharedGeometry>>,
}

impl WindowsBackend {
    pub fn attach(
        window: &WebviewWindow,
        _startup: &StartupReport,
    ) -> Result<(Self, WindowSetupReport), String> {
        let raw_hwnd = window
            .hwnd()
            .map_err(|e| format!("failed to get Win32 HWND: {e}"))?;
        let hwnd = raw_hwnd.0 as HWND;
        let hwnd_val = hwnd as isize;

        // 1. Apply non-activating, tool-window (hidden from taskbar & Alt-Tab), topmost styles.
        unsafe {
            let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
            let next_ex = (ex & !(WS_EX_APPWINDOW as isize))
                | (WS_EX_NOACTIVATE as isize)
                | (WS_EX_TOOLWINDOW as isize)
                | (WS_EX_TOPMOST as isize)
                | PASS_THROUGH;
            SetWindowLongPtrW(hwnd, GWL_EXSTYLE, next_ex);
        }

        // 2. Exclude pill from screen captures (Windows 10 2004+ / Windows 11).
        let capture_status = unsafe {
            let ok = SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE);
            if ok != 0 {
                "WDA_EXCLUDEFROMCAPTURE applied".to_string()
            } else {
                let err = GetLastError();
                format!("WDA_EXCLUDEFROMCAPTURE failed (GetLastError={err})")
            }
        };
        eprintln!("[pill/windows] {capture_status}");

        // 3. Position top-centre on the monitor currently holding the pointer at its exact DPI scale.
        let (monitor, scale, origin) = position_on_pointer_monitor(hwnd);

        // 4. Show without activating so focus never leaves the foreground app.
        unsafe {
            ShowWindow(hwnd, SW_SHOWNOACTIVATE);
            SetWindowPos(
                hwnd,
                HWND_TOPMOST,
                origin.0,
                origin.1,
                (WINDOW_LOGICAL_WIDTH as f64 * scale).round() as i32,
                (WINDOW_LOGICAL_HEIGHT as f64 * scale).round() as i32,
                SWP_NOACTIVATE | SWP_NOOWNERZORDER | SWP_SHOWWINDOW,
            );
        }

        let geom = Arc::new(Mutex::new(SharedGeometry {
            hwnd: hwnd_val,
            win_origin: origin,
            scale,
            pill_logical: PillRect::default(),
            focusable: false,
            inside_pill: false,
            refresh_queued: false,
            typed_over: 0,
        }));

        if let Ok(mut g) = GLOBAL_GEOM.lock() {
            *g = Some(geom.clone());
        }
        if let Ok(mut w) = GLOBAL_WINDOW_EMIT.lock() {
            *w = Some(window.clone());
        }

        start_mouse_hook_thread();

        let report = WindowSetupReport {
            monitor,
            scale_factor: scale,
            window_origin: origin,
            exclude_from_capture: capture_status,
            always_on_top: true,
            skip_taskbar: true,
            non_activating: true,
        };

        Ok((
            Self {
                hwnd: hwnd_val,
                geom,
            },
            report,
        ))
    }

    pub fn update_pill_bounds(&self, window: &WebviewWindow, bounds: PillRect) {
        if let Ok(mut g) = self.geom.lock() {
            g.pill_logical = bounds;
        }
        // A card that grows under a still pointer has to become clickable at once.
        queue_refresh(window, &self.geom);
    }

    pub fn set_focusable(&self, window: &WebviewWindow, focusable: bool) {
        let hwnd = self.hwnd as HWND;
        unsafe {
            let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
            if focusable {
                let before = GetForegroundWindow();
                if let Ok(mut g) = self.geom.lock() {
                    g.focusable = true;
                    if !is_same_or_child_window(before, hwnd) {
                        g.typed_over = before as isize;
                    }
                }
                let next = ex & !(WS_EX_NOACTIVATE as isize) & !PASS_THROUGH;
                SetWindowLongPtrW(hwnd, GWL_EXSTYLE, next);
                SetForegroundWindow(hwnd);
            } else {
                let mut typed_over = 0;
                if let Ok(mut g) = self.geom.lock() {
                    g.focusable = false;
                    typed_over = std::mem::take(&mut g.typed_over);
                }
                SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex | (WS_EX_NOACTIVATE as isize));
                // Hand the keyboard back, unless the person has already gone somewhere else.
                if typed_over != 0 && is_same_or_child_window(GetForegroundWindow(), hwnd) {
                    SetForegroundWindow(typed_over as HWND);
                }
                // The empty area around the pill must let clicks through again straight away.
                queue_refresh(window, &self.geom);
            }
        }
    }

    pub fn reposition_to_pointer_monitor(&self, _window: &WebviewWindow) {
        let hwnd = self.hwnd as HWND;
        let (_mon, scale, origin) = position_on_pointer_monitor(hwnd);
        if let Ok(mut g) = self.geom.lock() {
            g.win_origin = origin;
            g.scale = scale;
        }
    }

    pub fn probe_focus(&self, _window: &WebviewWindow) -> FocusSnapshot {
        unsafe {
            let fg = GetForegroundWindow();
            let fg_val = fg as isize;
            let pill_is_active = is_same_or_child_window(fg, self.hwnd as HWND);
            let mut buf = [0u16; 256];
            let len = if !fg.is_null() {
                GetWindowTextW(fg, buf.as_mut_ptr(), buf.len() as i32) as usize
            } else {
                0
            };
            let title = String::from_utf16_lossy(&buf[..len]);
            FocusSnapshot {
                status: "measured".into(),
                window_id: Some(format!("0x{fg_val:x}")),
                title: Some(title),
                pill_is_active,
            }
        }
    }

    pub fn probe_click_through(
        &self,
        _window: &WebviewWindow,
        bounds: PillRect,
    ) -> ClickThroughCheck {
        let hwnd = self.hwnd as HWND;
        let (origin, scale) = self
            .geom
            .lock()
            .map(|g| (g.win_origin, g.scale))
            .unwrap_or(((0, 0), 1.0));

        let phys_pill = bounds.scaled(scale);
        let inside_pt = (
            origin.0 + phys_pill.x + phys_pill.width / 2,
            origin.1 + phys_pill.y + phys_pill.height / 2,
        );
        // Point inside the 560x520 transparent margin well below the pill
        let outside_pt = (
            origin.0 + (24.0 * scale).round() as i32,
            origin.1 + ((WINDOW_LOGICAL_HEIGHT - 40) as f64 * scale).round() as i32,
        );

        let (inside_hit, outside_pass, styles_ok) = unsafe {
            // Test outside point with WS_EX_TRANSPARENT set (normal state when pointer is outside pill)
            apply_transparent_flag(hwnd, true);
            let hit_out = WindowFromPoint(POINT {
                x: outside_pt.0,
                y: outside_pt.1,
            });
            let outside_passes = !is_same_or_child_window(hit_out, hwnd);

            // Test inside point with WS_EX_TRANSPARENT cleared (normal state when pointer is over pill)
            apply_transparent_flag(hwnd, false);
            let hit_in = WindowFromPoint(POINT {
                x: inside_pt.0,
                y: inside_pt.1,
            });
            let inside_hits = is_same_or_child_window(hit_in, hwnd);

            // Restore click-through
            apply_transparent_flag(hwnd, true);

            let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
            let ok = (ex & WS_EX_NOACTIVATE as isize) != 0
                && (ex & WS_EX_TOOLWINDOW as isize) != 0
                && (ex & WS_EX_TOPMOST as isize) != 0;
            (inside_hits, outside_passes, ok)
        };

        ClickThroughCheck {
            status: if inside_hit && outside_pass && styles_ok {
                "passed".into()
            } else {
                "failed".into()
            },
            pill_rect: bounds,
            inside_point: inside_pt,
            outside_point: outside_pt,
            inside_hits_pill: Some(inside_hit),
            outside_passes_through: Some(outside_pass),
            note: format!(
                "Win32 WindowFromPoint verified; WS_EX_NOACTIVATE|TOOLWINDOW|TOPMOST={styles_ok}"
            ),
        }
    }

    pub fn capture_window_png(
        &self,
        _window: &WebviewWindow,
        out_path: &Path,
    ) -> Result<(), String> {
        let hwnd = self.hwnd as HWND;
        unsafe {
            // Temporarily turn off WDA_EXCLUDEFROMCAPTURE so BitBlt captures our rendered pill in CI,
            // then restore WDA_EXCLUDEFROMCAPTURE immediately after.
            SetWindowDisplayAffinity(hwnd, WDA_NONE);
            std::thread::sleep(std::time::Duration::from_millis(60));

            let mut rect: RECT = zeroed();
            if GetWindowRect(hwnd, &mut rect) == 0 {
                SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE);
                return Err("GetWindowRect failed".into());
            }
            let width = (rect.right - rect.left).max(1) as u32;
            let height = (rect.bottom - rect.top).max(1) as u32;

            let screen_dc = GetDC(std::ptr::null_mut());
            let mem_dc = CreateCompatibleDC(screen_dc);
            let bmp = CreateCompatibleBitmap(screen_dc, width as i32, height as i32);
            let old = SelectObject(mem_dc, bmp);

            let blt_ok = BitBlt(
                mem_dc,
                0,
                0,
                width as i32,
                height as i32,
                screen_dc,
                rect.left,
                rect.top,
                SRCCOPY,
            );

            let mut bmi: BITMAPINFO = zeroed();
            bmi.bmiHeader.biSize = size_of::<BITMAPINFOHEADER>() as u32;
            bmi.bmiHeader.biWidth = width as i32;
            bmi.bmiHeader.biHeight = -(height as i32); // top-down DIB
            bmi.bmiHeader.biPlanes = 1;
            bmi.bmiHeader.biBitCount = 32;
            bmi.bmiHeader.biCompression = BI_RGB;

            let mut bgra = vec![0u8; (width * height * 4) as usize];
            let lines = GetDIBits(
                mem_dc,
                bmp,
                0,
                height,
                bgra.as_mut_ptr() as *mut c_void,
                &mut bmi,
                DIB_RGB_COLORS,
            );

            SelectObject(mem_dc, old);
            DeleteObject(bmp);
            DeleteDC(mem_dc);
            ReleaseDC(std::ptr::null_mut(), screen_dc);
            SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE);

            if blt_ok == 0 || lines == 0 {
                return Err("BitBlt/GetDIBits failed".into());
            }

            // Convert BGRA -> RGBA (force opaque alpha for desktop screenshot readability)
            for px in bgra.chunks_exact_mut(4) {
                px.swap(0, 2);
                px[3] = 255;
            }
            write_rgba_png(out_path, width, height, &bgra)
        }
    }

    pub fn shutdown(&self) {
        HOOK_STOPPED.store(true, Ordering::SeqCst);
        let tid = HOOK_THREAD_ID.swap(0, Ordering::SeqCst);
        if tid != 0 {
            unsafe {
                PostThreadMessageW(tid, WM_QUIT, 0, 0);
            }
        }
        if let Ok(mut w) = GLOBAL_WINDOW_EMIT.lock() {
            *w = None;
        }
        if let Ok(mut g) = GLOBAL_GEOM.lock() {
            *g = None;
        }
    }
}

fn position_on_pointer_monitor(hwnd: HWND) -> (MonitorRect, f64, (i32, i32)) {
    unsafe {
        let mut pt = POINT { x: 0, y: 0 };
        GetCursorPos(&mut pt);
        let hmon: HMONITOR = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST);

        let mut mi: MONITORINFO = zeroed();
        mi.cbSize = size_of::<MONITORINFO>() as u32;
        GetMonitorInfoW(hmon, &mut mi);

        let mut dpi_x: u32 = 96;
        let mut dpi_y: u32 = 96;
        let _ = GetDpiForMonitor(hmon, MDT_EFFECTIVE_DPI, &mut dpi_x, &mut dpi_y);
        let scale = (dpi_x as f64 / 96.0).max(0.5);

        let mon = MonitorRect {
            x: mi.rcMonitor.left,
            y: mi.rcMonitor.top,
            width: mi.rcMonitor.right - mi.rcMonitor.left,
            height: mi.rcMonitor.bottom - mi.rcMonitor.top,
        };
        let phys_w = (WINDOW_LOGICAL_WIDTH as f64 * scale).round() as i32;
        let phys_h = (WINDOW_LOGICAL_HEIGHT as f64 * scale).round() as i32;
        let (x, y, w, h) = top_center_origin(mon, phys_w, phys_h);

        SetWindowPos(
            hwnd,
            HWND_TOPMOST,
            x,
            y,
            w,
            h,
            SWP_NOACTIVATE | SWP_NOOWNERZORDER,
        );
        (mon, scale, (x, y))
    }
}

fn apply_transparent_flag(hwnd: HWND, transparent: bool) {
    unsafe {
        let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
        let has = (ex & PASS_THROUGH) == PASS_THROUGH;
        if has == transparent {
            return;
        }
        let next = if transparent {
            ex | PASS_THROUGH
        } else {
            ex & !PASS_THROUGH
        };
        SetWindowLongPtrW(hwnd, GWL_EXSTYLE, next);
        // Re-assert topmost without activating
        SetWindowPos(
            hwnd,
            HWND_TOPMOST,
            0,
            0,
            0,
            0,
            SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE | SWP_NOOWNERZORDER,
        );
    }
}

fn is_same_or_child_window(candidate: HWND, root: HWND) -> bool {
    if candidate.is_null() || root.is_null() {
        return false;
    }
    if candidate == root {
        return true;
    }
    // WebView2's own child windows belong to another process, so compare the top-level window
    // and not the process: otherwise a click the web page swallowed counts as "passed through".
    unsafe { GetAncestor(candidate, GA_ROOT) == root }
}

fn start_mouse_hook_thread() {
    HOOK_STOPPED.store(false, Ordering::SeqCst);
    std::thread::spawn(|| unsafe {
        let tid = GetCurrentThreadId();
        HOOK_THREAD_ID.store(tid, Ordering::SeqCst);
        let hook: HHOOK =
            SetWindowsHookExW(WH_MOUSE_LL, Some(mouse_ll_proc), std::ptr::null_mut(), 0);
        HOOK_HANDLE.store(hook as isize, Ordering::SeqCst);
        if hook.is_null() {
            eprintln!(
                "[pill/windows] WH_MOUSE_LL failed (GetLastError={})",
                GetLastError()
            );
            return;
        }
        let mut msg: MSG = zeroed();
        while !HOOK_STOPPED.load(Ordering::SeqCst)
            && GetMessageW(&mut msg, std::ptr::null_mut(), 0, 0) > 0
        {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
        UnhookWindowsHookEx(hook);
        HOOK_HANDLE.store(0, Ordering::SeqCst);
    });
}

/// Only compares numbers. Changing the window's style from here would send a message to the main
/// thread and wait for it, which holds up every mouse movement on the PC and can lock up for good
/// if the main thread is waiting for the same geometry.
unsafe extern "system" fn mouse_ll_proc(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code >= 0 && wparam as u32 == WM_MOUSEMOVE {
        let pt = (*(lparam as *const MSLLHOOKSTRUCT)).pt;
        let geom = GLOBAL_GEOM.lock().ok().and_then(|g| g.clone());
        if let Some(geom) = geom {
            let crossed = geom
                .lock()
                .map(|g| pointer_inside(&g, pt) != g.inside_pill)
                .unwrap_or(false);
            if crossed {
                let window = GLOBAL_WINDOW_EMIT.lock().ok().and_then(|w| w.clone());
                if let Some(window) = window {
                    queue_refresh(&window, &geom);
                }
            }
        }
    }
    CallNextHookEx(std::ptr::null_mut(), code, wparam, lparam)
}

fn pointer_inside(g: &SharedGeometry, pt: POINT) -> bool {
    g.pill_logical
        .scaled(g.scale)
        .contains(pt.x - g.win_origin.0, pt.y - g.win_origin.1)
}

/// Asks the main thread, which owns the window, to look at the pointer again. One at a time.
fn queue_refresh(window: &WebviewWindow, geom: &Arc<Mutex<SharedGeometry>>) {
    match geom.lock() {
        Ok(mut g) if !g.refresh_queued => g.refresh_queued = true,
        _ => return,
    }
    let (win, shared) = (window.clone(), geom.clone());
    if window
        .run_on_main_thread(move || refresh_pointer(&win, &shared))
        .is_err()
    {
        if let Ok(mut g) = geom.lock() {
            g.refresh_queued = false;
        }
    }
}

/// Runs on the main thread. The geometry is never locked while Windows is being called.
fn refresh_pointer(window: &WebviewWindow, geom: &Arc<Mutex<SharedGeometry>>) {
    let mut pt = POINT { x: 0, y: 0 };
    let have_pointer = unsafe { GetCursorPos(&mut pt) != 0 };
    let (hwnd, inside, crossed, focusable) = match geom.lock() {
        Ok(mut g) => {
            g.refresh_queued = false;
            let inside = have_pointer && pointer_inside(&g, pt);
            let crossed = inside != g.inside_pill;
            g.inside_pill = inside;
            (g.hwnd, inside, crossed, g.focusable)
        }
        Err(_) => return,
    };
    apply_transparent_flag(hwnd as HWND, !focusable && !inside);
    if crossed {
        let _ = window.emit("pill:hover", inside);
    }
}

fn filetime_to_seconds(ft: FILETIME) -> f64 {
    let ticks = ((ft.dwHighDateTime as u64) << 32) | (ft.dwLowDateTime as u64);
    ticks as f64 / 10_000_000.0
}

pub fn sample_process_tree() -> Result<ProcessTreeSnapshot, String> {
    unsafe {
        let root_pid = GetCurrentProcessId();
        let snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if snap == windows_sys::Win32::Foundation::INVALID_HANDLE_VALUE {
            return Err("CreateToolhelp32Snapshot failed".into());
        }

        let mut children: HashMap<u32, Vec<u32>> = HashMap::new();
        let mut names: HashMap<u32, String> = HashMap::new();
        let mut entry: PROCESSENTRY32W = zeroed();
        entry.dwSize = size_of::<PROCESSENTRY32W>() as u32;

        if Process32FirstW(snap, &mut entry) != 0 {
            loop {
                let end = entry
                    .szExeFile
                    .iter()
                    .position(|&c| c == 0)
                    .unwrap_or(entry.szExeFile.len());
                let name = String::from_utf16_lossy(&entry.szExeFile[..end]);
                names.insert(entry.th32ProcessID, name);
                children
                    .entry(entry.th32ParentProcessID)
                    .or_default()
                    .push(entry.th32ProcessID);
                if Process32NextW(snap, &mut entry) == 0 {
                    break;
                }
            }
        }
        CloseHandle(snap);

        // BFS from root_pid to collect our process and all WebView2 / child processes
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
            let handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_VM_READ, 0, pid);
            if handle.is_null() {
                continue;
            }
            let mut create_t: FILETIME = zeroed();
            let mut exit_t: FILETIME = zeroed();
            let mut kernel_t: FILETIME = zeroed();
            let mut user_t: FILETIME = zeroed();
            let cpu_ok: BOOL = GetProcessTimes(
                handle,
                &mut create_t,
                &mut exit_t,
                &mut kernel_t,
                &mut user_t,
            );

            let mut mem: PROCESS_MEMORY_COUNTERS = zeroed();
            mem.cb = size_of::<PROCESS_MEMORY_COUNTERS>() as u32;
            let mem_ok: BOOL = K32GetProcessMemoryInfo(handle, &mut mem, mem.cb);
            CloseHandle(handle);

            let cpu_seconds = if cpu_ok != 0 {
                filetime_to_seconds(kernel_t) + filetime_to_seconds(user_t)
            } else {
                0.0
            };
            let rss_mb = if mem_ok != 0 {
                mem.WorkingSetSize as f64 / (1024.0 * 1024.0)
            } else {
                0.0
            };
            processes.push(ProcessMetric {
                pid,
                name: names.get(&pid).cloned().unwrap_or_else(|| "unknown".into()),
                cpu_seconds,
                rss_mb,
            });
        }

        processes.sort_by_key(|p| p.pid);
        Ok(ProcessTreeSnapshot { processes })
    }
}
