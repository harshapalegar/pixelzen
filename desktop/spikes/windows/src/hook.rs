use crate::{
    gesture::{Action, Gesture},
    input,
    takeover::{Gate, TAG},
};
use anyhow::{Context, Result, ensure};
use std::{
    cell::RefCell,
    sync::{
        Arc,
        atomic::{AtomicU64, Ordering},
        mpsc,
    },
    thread,
    time::{Duration, Instant},
};
use windows::Win32::{
    Foundation::*,
    System::{LibraryLoader::GetModuleHandleW, Threading::GetCurrentThreadId},
    UI::{Input::KeyboardAndMouse::*, WindowsAndMessaging::*},
};

#[derive(Default)]
pub struct Stats {
    pub keys: AtomicU64,
    pub mouse: AtomicU64,
    pub worst_ns: AtomicU64,
    pub renewals: AtomicU64,
    pub removals: AtomicU64,
    pub mask_failures: AtomicU64,
    pub gate: Gate,
}

pub struct Hooks {
    pub stats: Arc<Stats>,
    pub actions: mpsc::Receiver<Action>,
    thread: u32,
    worker: Option<thread::JoinHandle<Result<()>>>,
}

const REMOVE: u32 = WM_APP + 1;
const MODS: [VIRTUAL_KEY; 4] = [VK_LCONTROL, VK_RCONTROL, VK_LWIN, VK_RWIN];

struct State {
    start: Instant,
    tx: mpsc::Sender<Action>,
    stats: Arc<Stats>,
    mods: [bool; 4],
    gesture: Gesture,
}

thread_local! {static STATE:RefCell<Option<State>>=const{RefCell::new(None)};}

impl State {
    fn chord(&self) -> bool {
        (self.mods[0] || self.mods[1]) && (self.mods[2] || self.mods[3])
    }
    fn update(&mut self, other: bool) {
        if let Some(a) =
            self.gesture
                .update(self.start.elapsed().as_millis() as u64, self.chord(), other)
        {
            let _ = self.tx.send(a);
        }
    }
    fn tick(&mut self) {
        if !self.mods.contains(&true) && !self.gesture.is_latched() {
            return;
        }
        if !input::desktop_ready() {
            self.mods.fill(false);
            if let Some(a) = self.gesture.interrupt() {
                let _ = self.tx.send(a);
            }
            self.stats.gate.observe(false, 0);
            return;
        }
        for (down, key) in self.mods.iter_mut().zip(MODS) {
            // SAFETY: Poll only to clear missed releases, never to start a
            // gesture. The async state changes after the LL callback returns.
            *down &= unsafe { GetAsyncKeyState(key.0 as i32) } < 0;
        }
        self.update(false);
    }
}

unsafe extern "system" fn keyboard(code: i32, w: WPARAM, l: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 {
        let start = Instant::now();
        // SAFETY: HC_ACTION on WH_KEYBOARD_LL supplies this struct for the callback.
        let k = unsafe { *(l.0 as *const KBDLLHOOKSTRUCT) };
        let mask = STATE.with_borrow_mut(|state| {
            let s = state.as_mut()?;
            let injected = k.flags.contains(LLKHF_INJECTED);
            s.stats.keys.fetch_add(1, Ordering::Relaxed);
            s.stats
                .gate
                .observe_key(injected, k.dwExtraInfo, k.vkCode, || {
                    format!(
                        "key vk {:#x} scan {:#x} flags {:#x}",
                        k.vkCode, k.scanCode, k.flags.0
                    )
                });
            if injected {
                return None;
            }
            let down = !k.flags.contains(LLKHF_UP);
            let was = s.chord();
            let index = MODS.iter().position(|v| v.0 as u32 == k.vkCode);
            if let Some(i) = index {
                s.mods[i] = down;
            }
            s.update(index.is_none() && down);
            (!was && s.chord()).then(|| s.stats.clone())
        });
        if let Some(stats) = mask {
            // Let Windows see both edges of both modifiers, including shortcuts.
            // A paired unassigned key prevents Win release acting as Start.
            // SAFETY: These tagged inputs carry no text. Do not retain a TLS
            // borrow across SendInput, which can re-enter the hook.
            unsafe {
                let fg = GetForegroundWindow();
                let events = [false, true].map(|up| input::key(VIRTUAL_KEY(0xe8), 0, up, TAG));
                if fg.is_invalid()
                    || GetForegroundWindow() != fg
                    || SendInput(&events, size_of::<INPUT>() as i32) != 2
                {
                    stats.mask_failures.fetch_add(1, Ordering::Relaxed);
                }
            }
        }
        STATE.with_borrow(|s| {
            if let Some(s) = s {
                s.stats
                    .worst_ns
                    .fetch_max(start.elapsed().as_nanos() as u64, Ordering::Relaxed);
            }
        });
    }
    // SAFETY: Forward the original hook arguments unchanged.
    unsafe { CallNextHookEx(None, code, w, l) }
}

unsafe extern "system" fn mouse(code: i32, w: WPARAM, l: LPARAM) -> LRESULT {
    if code == HC_ACTION as i32 {
        // SAFETY: HC_ACTION on WH_MOUSE_LL supplies a live MSLLHOOKSTRUCT.
        let m = unsafe { *(l.0 as *const MSLLHOOKSTRUCT) };
        STATE.with_borrow(|state| {
            if let Some(s) = state {
                s.stats.mouse.fetch_add(1, Ordering::Relaxed);
                s.stats
                    .gate
                    .observe_what(m.flags & LLMHF_INJECTED != 0, m.dwExtraInfo, || {
                        format!(
                            "mouse {:#x} at {},{} flags {:#x}",
                            w.0, m.pt.x, m.pt.y, m.flags
                        )
                    });
            }
        });
    }
    // SAFETY: Forward the original hook arguments unchanged.
    unsafe { CallNextHookEx(None, code, w, l) }
}

struct Pair(HHOOK, HHOOK);
impl Pair {
    fn install() -> Result<Self> {
        // SAFETY: Both callbacks are static and run on this pumping thread.
        unsafe {
            let module = Some(GetModuleHandleW(None)?.into());
            let k = SetWindowsHookExW(WH_KEYBOARD_LL, Some(keyboard), module, 0)?;
            match SetWindowsHookExW(WH_MOUSE_LL, Some(mouse), module, 0) {
                Ok(m) => Ok(Self(k, m)),
                Err(e) => {
                    let _ = UnhookWindowsHookEx(k);
                    Err(e.into())
                }
            }
        }
    }
}
impl Drop for Pair {
    fn drop(&mut self) {
        // SAFETY: These registrations belong to this thread. Windows might
        // already have removed a slow hook, in which case unhook fails harmlessly.
        unsafe {
            let _ = UnhookWindowsHookEx(self.0);
            let _ = UnhookWindowsHookEx(self.1);
        }
    }
}

impl Hooks {
    pub fn start() -> Result<Self> {
        let (tx, actions) = mpsc::channel();
        let (ready, rx) = mpsc::channel();
        let stats = Arc::<Stats>::default();
        let shared = stats.clone();
        let worker = thread::spawn(move || -> Result<()> {
            STATE.replace(Some(State {
                stats: shared.clone(),
                tx,
                start: Instant::now(),
                mods: [false; 4],
                gesture: Gesture::default(),
            }));
            let mut pair = Some(Pair::install()?);
            let mut renewed = Instant::now();
            // SAFETY: This thread owns the message queue and timer. MSG lives
            // through dispatch. No pointers are passed in our private messages.
            unsafe {
                ensure!(SetTimer(None, 0, 15, None) != 0, "hook timer failed");
                ready.send(GetCurrentThreadId())?;
                let mut msg = MSG::default();
                loop {
                    let status = GetMessageW(&mut msg, None, 0, 0).0;
                    ensure!(status >= 0, "hook pump failed");
                    if status == 0 {
                        break;
                    }
                    if msg.message == REMOVE {
                        pair.take();
                        shared.removals.fetch_add(1, Ordering::Release);
                    }
                    if msg.message == WM_TIMER {
                        STATE.with_borrow_mut(|s| {
                            if let Some(s) = s {
                                s.tick()
                            }
                        });
                        // Windows gives no removal notification. Refresh even
                        // if there has been no input, without injecting probes.
                        if renewed.elapsed() >= Duration::from_secs(2) {
                            match Pair::install() {
                                Ok(next) => pair = Some(next),
                                Err(e) => {
                                    shared.gate.observe(false, 0);
                                    return Err(e);
                                }
                            }
                            renewed = Instant::now();
                            shared.renewals.fetch_add(1, Ordering::Release);
                        }
                    }
                }
            }
            Ok(())
        });

        let thread = match rx.recv_timeout(Duration::from_secs(5)) {
            Ok(id) => id,
            Err(_) => {
                if worker.is_finished() {
                    worker.join().ok().context("hook panic")??;
                }
                anyhow::bail!("hook startup failed")
            }
        };
        Ok(Self {
            stats,
            actions,
            thread,
            worker: Some(worker),
        })
    }
    pub fn simulate_removal(&self) -> Result<()> {
        // SAFETY: Thread ID came from the worker and REMOVE carries no pointers.
        unsafe {
            PostThreadMessageW(self.thread, REMOVE, WPARAM(0), LPARAM(0))?;
        }
        Ok(())
    }
}
impl Drop for Hooks {
    fn drop(&mut self) {
        // SAFETY: WM_QUIT targets our own worker's queue and carries no data.
        unsafe {
            let _ = PostThreadMessageW(self.thread, WM_QUIT, WPARAM(0), LPARAM(0));
        }
        if let Some(worker) = self.worker.take() {
            let _ = worker.join();
        }
    }
}
