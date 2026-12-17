use anyhow::{Context, Result, ensure};
use std::{
    sync::{
        atomic::{AtomicUsize, Ordering},
        mpsc,
    },
    thread,
    time::Duration,
};
use windows::{
    Win32::{
        Foundation::*,
        Graphics::Gdi::*,
        System::LibraryLoader::GetModuleHandleW,
        UI::{HiDpi::GetDpiForWindow, Input::KeyboardAndMouse::SetFocus, WindowsAndMessaging::*},
    },
    core::{BOOL, PCWSTR, w},
};
use zen_windows::capture;

const CLASS: PCWSTR = w!("ZenFixture");
pub const BUTTON: i32 = 1;
pub const CHECK: i32 = 2;
pub const EDIT: i32 = 3;
pub const PASSWORD: i32 = 4;
pub const LIST: i32 = 5;
pub const DISABLED: i32 = 6;
pub const STALE: i32 = 7;
const DESTROY: u32 = WM_APP + 7;
const FOCUS: u32 = WM_APP + 8;
static CLICKS: AtomicUsize = AtomicUsize::new(0);

unsafe extern "system" fn proc(hwnd: HWND, msg: u32, w: WPARAM, l: LPARAM) -> LRESULT {
    // SAFETY: User32 calls us on the owning thread. The only controls we
    // destroy or focus are children looked up by constant ID on this HWND.
    unsafe {
        match msg {
            WM_DESTROY => PostQuitMessage(0),
            WM_COMMAND if w.0 == BUTTON as usize => {
                CLICKS.fetch_add(1, Ordering::SeqCst);
            }
            DESTROY => {
                if let Ok(child) = GetDlgItem(Some(hwnd), STALE) {
                    let _ = DestroyWindow(child);
                }
            }
            FOCUS => {
                if let Ok(child) = GetDlgItem(Some(hwnd), EDIT) {
                    let _ = SetFocus(Some(child));
                }
            }
            _ => return DefWindowProcW(hwnd, msg, w, l),
        }
    }
    LRESULT(0)
}

fn pump(tx: mpsc::Sender<(usize, usize)>) -> Result<()> {
    // SAFETY: All classes, strings and callback addresses are static. User32
    // owns the children and calls proc on this thread until WM_DESTROY.
    unsafe {
        let instance = GetModuleHandleW(None)?.into();
        let class = WNDCLASSW {
            lpfnWndProc: Some(proc),
            lpszClassName: CLASS,
            hInstance: instance,
            hCursor: LoadCursorW(None, IDC_ARROW)?,
            hbrBackground: HBRUSH(GetStockObject(WHITE_BRUSH).0),
            ..Default::default()
        };
        ensure!(
            RegisterClassW(&class) != 0,
            "fixture class registration failed"
        );
        let root = CreateWindowExW(
            WINDOW_EX_STYLE(0),
            CLASS,
            w!("Zen control fixture"),
            WS_OVERLAPPEDWINDOW,
            60,
            60,
            500,
            440,
            None,
            None,
            Some(instance),
            None,
        )?;
        for (id, kind, name, style, y, height) in [
            (
                BUTTON,
                w!("BUTTON"),
                w!("Press here"),
                BS_PUSHBUTTON,
                10,
                32,
            ),
            (CHECK, w!("BUTTON"), w!("Option"), BS_AUTOCHECKBOX, 50, 32),
            (
                EDIT,
                w!("EDIT"),
                w!("Sample"),
                ES_MULTILINE | ES_WANTRETURN | WS_BORDER.0 as i32,
                90,
                68,
            ),
            (
                PASSWORD,
                w!("EDIT"),
                w!("fixture-only"),
                ES_PASSWORD | WS_BORDER.0 as i32,
                168,
                30,
            ),
            (
                LIST,
                w!("LISTBOX"),
                w!(""),
                LBS_NOTIFY | WS_BORDER.0 as i32,
                210,
                70,
            ),
            (
                DISABLED,
                w!("BUTTON"),
                w!("Disabled"),
                WS_DISABLED.0 as i32,
                288,
                32,
            ),
            (STALE, w!("BUTTON"), w!("Temporary"), 0, 330, 32),
        ] {
            let child = CreateWindowExW(
                WINDOW_EX_STYLE(0),
                kind,
                name,
                WS_CHILD | WS_VISIBLE | WS_TABSTOP | WINDOW_STYLE(style as u32),
                15,
                y,
                270,
                height,
                Some(root),
                Some(HMENU(id as usize as _)),
                Some(instance),
                None,
            )?;
            if id == LIST {
                for item in [w!("One"), w!("Two")] {
                    SendMessageW(child, LB_ADDSTRING, None, Some(LPARAM(item.0 as isize)));
                }
            }
        }
        let _ = ShowWindow(root, SW_SHOW);
        let _ = SetForegroundWindow(root);
        let _ = SetFocus(GetDlgItem(Some(root), EDIT).ok());
        // SS_BLACKRECT on white gives an observable exclusion test.
        let overlay = CreateWindowExW(
            WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW,
            w!("STATIC"),
            w!(""),
            WS_POPUP | WINDOW_STYLE(4),
            390,
            170,
            65,
            65,
            Some(root),
            None,
            Some(instance),
            None,
        )?;
        tx.send((root.0 as usize, overlay.0 as usize))?;
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).0 > 0 {
            let _ = TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
    Ok(())
}

pub fn rect(hwnd: HWND) -> Result<RECT> {
    let mut rect = RECT::default();
    // SAFETY: User32 fills our stack RECT or reports a stale handle.
    unsafe {
        GetWindowRect(hwnd, &mut rect)?;
    }
    Ok(rect)
}
pub fn center(hwnd: HWND) -> Result<POINT> {
    let r = rect(hwnd)?;
    Ok(POINT {
        x: r.left.midpoint(r.right),
        y: r.top.midpoint(r.bottom),
    })
}

pub struct Fixture {
    pub root: HWND,
    pub overlay: HWND,
    worker: Option<thread::JoinHandle<Result<()>>>,
}

impl Fixture {
    pub fn start() -> Result<Self> {
        let (tx, rx) = mpsc::channel();
        let worker = thread::spawn(move || pump(tx));
        match rx.recv_timeout(Duration::from_secs(5)) {
            Ok((a, b)) => Ok(Self {
                root: HWND(a as _),
                overlay: HWND(b as _),
                worker: Some(worker),
            }),
            Err(e) => {
                if worker.is_finished() {
                    worker.join().ok().context("fixture thread panic")??;
                }
                Err(e.into())
            }
        }
    }
    pub fn clicks(&self) -> usize {
        CLICKS.load(Ordering::SeqCst)
    }
    pub fn child(&self, id: i32) -> Result<HWND> {
        // SAFETY: GetDlgItem returns a borrowed child or fails.
        Ok(unsafe { GetDlgItem(Some(self.root), id)? })
    }
    pub fn focus(&self) {
        // SAFETY: Private synchronous message with no pointers.
        unsafe {
            SendMessageW(self.root, FOCUS, None, None);
        }
    }
    pub fn destroy_control(&self) {
        // SAFETY: Private synchronous message with no pointers.
        unsafe {
            SendMessageW(self.root, DESTROY, None, None);
        }
    }
    pub fn text(&self) -> Result<String> {
        let mut s = [0; 256];
        // SAFETY: Read the public edit only, into a stack buffer of known length.
        let n = unsafe { GetWindowTextW(self.child(EDIT)?, &mut s) };
        Ok(String::from_utf16_lossy(&s[..n as usize]))
    }
    pub fn checked(&self) -> Result<bool> {
        // SAFETY: BM_GETCHECK takes no pointers.
        Ok(unsafe { SendMessageW(self.child(CHECK)?, BM_GETCHECK, None, None).0 == 1 })
    }
    pub fn selection(&self) -> Result<isize> {
        // SAFETY: LB_GETCURSEL takes no pointers.
        Ok(unsafe { SendMessageW(self.child(LIST)?, LB_GETCURSEL, None, None).0 })
    }
    pub fn show_overlay(&self) -> Result<POINT> {
        capture::exclude(self.overlay)?;
        // SAFETY: The popup is owned by this fixture and shown without activation.
        unsafe {
            let _ = ShowWindow(self.overlay, SW_SHOWNOACTIVATE);
        }
        center(self.overlay)
    }
    pub fn hide_overlay(&self) {
        // SAFETY: Only hides our own popup.
        unsafe {
            let _ = ShowWindow(self.overlay, SW_HIDE);
        }
    }
    pub fn minimize(&self, on: bool) {
        // SAFETY: Only changes the show state of our own fixture.
        unsafe {
            let _ = ShowWindow(self.root, if on { SW_MINIMIZE } else { SW_RESTORE });
        }
    }
    pub fn reposition(&self, x: i32, y: i32) -> Result<u32> {
        // SAFETY: Our fixture stays at its original physical size.
        unsafe {
            SetWindowPos(self.root, None, x, y, 0, 0, SWP_NOSIZE | SWP_NOZORDER)?;
            Ok(GetDpiForWindow(self.root))
        }
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        // SAFETY: Request shutdown on the window's owner thread, then join it.
        unsafe {
            let _ = PostMessageW(Some(self.root), WM_CLOSE, WPARAM(0), LPARAM(0));
        }
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}

pub fn monitors() -> Result<Vec<RECT>> {
    unsafe extern "system" fn add(_: HMONITOR, _: HDC, r: *mut RECT, data: LPARAM) -> BOOL {
        // SAFETY: Enumeration is synchronous. The caller supplied a unique
        // Vec pointer and Windows supplies a valid RECT during this callback.
        unsafe {
            (*(data.0 as *mut Vec<RECT>)).push(*r);
        }
        true.into()
    }
    let mut out = Vec::new();
    // SAFETY: out stays valid until enumeration returns.
    unsafe {
        EnumDisplayMonitors(None, None, Some(add), LPARAM((&raw mut out) as isize)).ok()?;
    }
    Ok(out)
}
