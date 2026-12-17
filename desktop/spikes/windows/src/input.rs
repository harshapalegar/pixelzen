use crate::{
    coordinates::absolute,
    takeover::{Gate, TAG},
};
use anyhow::{Context, Result, bail, ensure};
use windows::Win32::{
    Foundation::*,
    Security::*,
    System::{StationsAndDesktops::*, Threading::*},
    UI::{HiDpi::*, Input::KeyboardAndMouse::*, WindowsAndMessaging::*},
};

pub fn init_dpi() -> Result<()> {
    // SAFETY: Called before creating any window or starting worker threads.
    unsafe {
        SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2)?;
    }
    Ok(())
}

pub fn desktop_ready() -> bool {
    // SAFETY: We close only the desktop we opened. The foreground handle is borrowed.
    unsafe {
        let Ok(d) = OpenInputDesktop(DESKTOP_CONTROL_FLAGS(0), false, DESKTOP_READOBJECTS) else {
            return false;
        };
        let _ = CloseDesktop(d);
        !GetForegroundWindow().is_invalid()
    }
}

fn elevated(pid: u32) -> Result<bool> {
    // SAFETY: TokenElevation writes a fixed size TOKEN_ELEVATION. Both handles are
    // owned here and closed even if the corresponding query fails.
    unsafe {
        let process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid)?;
        let mut token = HANDLE::default();
        let result = OpenProcessToken(process, TOKEN_QUERY, &mut token);
        CloseHandle(process)?;
        result?;
        let mut value = TOKEN_ELEVATION::default();
        let mut len = 0;
        let result = GetTokenInformation(
            token,
            TokenElevation,
            Some((&raw mut value).cast()),
            size_of_val(&value) as u32,
            &mut len,
        );
        CloseHandle(token)?;
        result?;
        Ok(value.TokenIsElevated != 0)
    }
}

pub struct Target<'a> {
    window: HWND,
    pid: u32,
    gate: &'a Gate,
}

impl<'a> Target<'a> {
    pub fn new(window: HWND, gate: &'a Gate) -> Result<Self> {
        let mut pid = 0;
        // SAFETY: Windows validates the borrowed window and fills our PID.
        unsafe {
            ensure!(
                GetWindowThreadProcessId(window, Some(&mut pid)) != 0,
                "stale window"
            );
        }
        if pid != std::process::id()
            && elevated(pid)
                .context("Can't inspect target. It may be running as administrator (UIPI)")?
            && !elevated(std::process::id())?
        {
            bail!("Target runs as administrator. UIPI prevents control.");
        }
        Ok(Self { window, pid, gate })
    }

    /// Marks a UI Automation action Zen is about to take on this target: see `takeover::Acting`.
    pub fn acting(&self) -> crate::takeover::Acting<'a> {
        self.gate.acting()
    }

    pub fn window(&self) -> HWND {
        self.window
    }

    pub fn check(&self) -> Result<()> {
        ensure!(desktop_ready(), "no interactive desktop");
        let mut pid = 0;
        // SAFETY: Both queries only inspect HWNDs and the PID output is writable.
        unsafe {
            ensure!(
                GetForegroundWindow() == self.window
                    && GetWindowThreadProcessId(self.window, Some(&mut pid)) != 0
                    && pid == self.pid,
                "foreground changed"
            );
        }
        ensure!(
            !self.gate.stopped(),
            "stopped by takeover: {}",
            self.gate.why()
        );
        Ok(())
    }

    fn send(&self, events: &[INPUT]) -> Result<()> {
        self.check()?;
        // SAFETY: INPUT is the native layout. Each event and its matching release
        // share a single batch so a focus check cannot strand a modifier.
        let sent = unsafe { SendInput(events, size_of::<INPUT>() as i32) };
        ensure!(
            sent as usize == events.len(),
            "SendInput sent {sent}/{} (possibly UIPI)",
            events.len()
        );
        Ok(())
    }

    pub fn text(&self, text: &str) -> Result<()> {
        for c in text.replace("\r\n", "\n").chars() {
            if matches!(c, '\n' | '\r') {
                self.chord(&[VK_RETURN])?;
            } else {
                let mut events = Vec::with_capacity(4);
                for &unit in c.encode_utf16(&mut [0; 2]).iter() {
                    for up in [false, true] {
                        events.push(key(VIRTUAL_KEY(0), unit, up, TAG));
                    }
                }
                self.send(&events)?;
            }
        }
        Ok(())
    }

    pub fn chord(&self, keys: &[VIRTUAL_KEY]) -> Result<()> {
        let events: Vec<_> = keys
            .iter()
            .map(|&k| key(k, 0, false, TAG))
            .chain(keys.iter().rev().map(|&k| key(k, 0, true, TAG)))
            .collect();
        ensure!(!keys.is_empty(), "empty chord");
        self.send(&events)
    }

    /// Selects everything in the focused field. Not Ctrl+A: classic multi-line edit fields
    /// ignore it (on the Windows runner Zen's text went in before the old text instead of
    /// replacing it). Ctrl+Home, then Ctrl+Shift+End, works in every edit field.
    pub fn select_all(&self) -> Result<()> {
        self.chord(&[VK_CONTROL, VK_HOME])?;
        self.chord(&[VK_CONTROL, VK_SHIFT, VK_END])
    }

    pub fn click(&self, p: POINT) -> Result<()> {
        // SAFETY: PMv2 supplies physical coordinates. WindowFromPoint returns a
        // borrowed HWND and these system metrics have no pointer arguments.
        let (dx, dy) = unsafe {
            let hit = WindowFromPoint(p);
            ensure!(
                !hit.is_invalid()
                    && GetAncestor(hit, GA_ROOT) == self.window
                    && IsWindowEnabled(hit).as_bool(),
                "point is covered or disabled"
            );
            (
                absolute(
                    p.x,
                    GetSystemMetrics(SM_XVIRTUALSCREEN),
                    GetSystemMetrics(SM_CXVIRTUALSCREEN),
                )
                .context("outside desktop x")?,
                absolute(
                    p.y,
                    GetSystemMetrics(SM_YVIRTUALSCREEN),
                    GetSystemMetrics(SM_CYVIRTUALSCREEN),
                )
                .context("outside desktop y")?,
            )
        };
        self.send(
            &[
                MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK,
                MOUSEEVENTF_LEFTDOWN,
                MOUSEEVENTF_LEFTUP,
            ]
            .map(|flags| INPUT {
                r#type: INPUT_MOUSE,
                Anonymous: INPUT_0 {
                    mi: MOUSEINPUT {
                        dx,
                        dy,
                        dwFlags: flags,
                        dwExtraInfo: TAG,
                        ..Default::default()
                    },
                },
            }),
        )
    }

    /// Distinct injected sender for testing the takeover path without hardware.
    pub fn competing_input(&self) -> Result<()> {
        self.send(&[key(VK_F24, 0, false, 0), key(VK_F24, 0, true, 0)])
    }

    pub fn competing_mouse(&self) -> Result<()> {
        self.send(&[INPUT {
            r#type: INPUT_MOUSE,
            Anonymous: INPUT_0 {
                mi: MOUSEINPUT {
                    dx: 1,
                    dwFlags: MOUSEEVENTF_MOVE,
                    ..Default::default()
                },
            },
        }])
    }
}

pub(crate) fn key(vk: VIRTUAL_KEY, scan: u16, up: bool, tag: usize) -> INPUT {
    let mut flags = KEYBD_EVENT_FLAGS(0);
    if vk.0 == 0 {
        flags |= KEYEVENTF_UNICODE;
    }
    if up {
        flags |= KEYEVENTF_KEYUP;
    }
    if matches!(
        vk,
        VK_LWIN
            | VK_RWIN
            | VK_RCONTROL
            | VK_RMENU
            | VK_LEFT
            | VK_RIGHT
            | VK_UP
            | VK_DOWN
            | VK_DELETE
            | VK_HOME
            | VK_END
    ) {
        flags |= KEYEVENTF_EXTENDEDKEY;
    }
    INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 {
            ki: KEYBDINPUT {
                wVk: vk,
                wScan: scan,
                dwFlags: flags,
                dwExtraInfo: tag,
                ..Default::default()
            },
        },
    }
}
