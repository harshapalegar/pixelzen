use super::{Report, skip};
use anyhow::{Context, Result, ensure};
use std::{env, fs, path::PathBuf, process::Command, thread, time::Duration};
use windows::{
    Win32::{Foundation::*, UI::WindowsAndMessaging::*},
    core::BOOL,
};
use zen_windows::{brain::Brain, uia::Client};

struct Search<'a> {
    title: &'a str,
    window: HWND,
}
unsafe extern "system" fn find(hwnd: HWND, data: LPARAM) -> BOOL {
    // SAFETY: EnumWindows is synchronous. The search and text buffer remain
    // alive for this callback. Only our unique fixture title is retained.
    unsafe {
        let state = &mut *(data.0 as *mut Search);
        let mut buf = [0; 512];
        if IsWindowVisible(hwnd).as_bool() {
            let n = GetWindowTextW(hwnd, &mut buf);
            if String::from_utf16_lossy(&buf[..n as usize]).contains(state.title) {
                state.window = hwnd;
            }
        }
    }
    true.into()
}

fn probe(client: &Client, edge: Option<bool>) -> Result<String> {
    let marker = format!(
        "ZenProbe{}{}",
        std::process::id(),
        match edge {
            Some(true) => 2,
            Some(false) => 1,
            None => 0,
        }
    );
    let dir = env::temp_dir().join(&marker);
    fs::create_dir(&dir)?;
    let path = dir.join(format!(
        "{marker}.{}",
        if edge.is_some() { "html" } else { "txt" }
    ));
    let result = (|| -> Result<String> {
        let _browser;
        let mut notepad_pid = None;
        if let Some(force) = edge {
            let Some(exe) = ["ProgramFiles(x86)", "ProgramFiles", "LOCALAPPDATA"]
                .into_iter()
                .filter_map(env::var_os)
                .map(|p| PathBuf::from(p).join("Microsoft/Edge/Application/msedge.exe"))
                .find(|p| p.is_file())
            else {
                return skip("Edge not installed");
            };
            fs::write(
                &path,
                format!(
                    "<title>{marker}</title><button>Zen page button</button><input value='sample'><input type=password>"
                ),
            )?;
            let profile = format!("--user-data-dir={}", dir.join("profile").display());
            let url = format!(
                "file:///{}",
                path.to_string_lossy()
                    .replace('\\', "/")
                    .replace(' ', "%20")
            );
            let mut args = vec![
                "--no-first-run",
                "--no-default-browser-check",
                "--disable-background-networking",
                &profile,
                &url,
            ];
            if force {
                args.insert(0, "--force-renderer-accessibility");
            }
            _browser = Brain::spawn(&exe, &args)?;
        } else {
            fs::write(&path, "Zen sample")?;
            let exe = PathBuf::from(env::var_os("SystemRoot").context("missing SystemRoot")?)
                .join("System32/notepad.exe");
            if !exe.is_file() {
                return skip("Notepad not installed");
            }
            let child = Command::new(exe).arg(&path).spawn()?;
            notepad_pid = Some(child.id());
        }
        let mut state = Search {
            title: &marker,
            window: HWND::default(),
        };
        for _ in 0..60 {
            thread::sleep(Duration::from_millis(200));
            // SAFETY: state lives until enumeration returns on this thread.
            unsafe {
                EnumWindows(Some(find), LPARAM((&raw mut state) as isize))?;
            }
            if !state.window.is_invalid() {
                break;
            }
        }
        ensure!(
            !state.window.is_invalid(),
            "fixture title not found within 12s"
        );
        thread::sleep(Duration::from_millis(700));
        let tree = client.structure(state.window);
        // Edge is confined to our job. Modern Notepad can put our tab into
        // an existing window. Never close that window or send it keystrokes.
        if edge.is_none() {
            let mut pid = 0;
            // SAFETY: Only close a dedicated legacy window with our own PID
            // match and original title. Shared tab hosts are left alone.
            unsafe {
                GetWindowThreadProcessId(state.window, Some(&mut pid));
                if Some(pid) == notepad_pid && IsWindow(Some(state.window)).as_bool() {
                    let _ = PostMessageW(Some(state.window), WM_CLOSE, WPARAM(0), LPARAM(0));
                }
            }
        }
        let items = tree?;
        let count = items.len();
        if edge.is_some() {
            let button = items.iter().any(|i| i.label == "Zen page button");
            let password = items.iter().any(|i| i.password);
            ensure!(
                button && password,
                "{count} nodes, page button={button}, password={password}"
            );
        } else {
            // Kinds only, never labels or values: says which control holds Notepad's text when none is readable.
            let mut kinds = std::collections::BTreeMap::<&str, usize>::new();
            for i in &items {
                *kinds.entry(i.kind.as_str()).or_default() += 1;
            }
            // And the text patterns of each document or edit control, again by name only.
            let surfaces: Vec<_> = items
                .iter()
                .filter(|i| !i.password && matches!(i.kind.as_str(), "document" | "edit"))
                .map(|i| (i.kind.as_str(), i.text_patterns()))
                .collect();
            ensure!(
                items
                    .iter()
                    .any(|i| i.readable_text_pattern().unwrap_or(false)),
                "{count} nodes, no text surface; kinds {kinds:?}; patterns {surfaces:?}"
            );
        }
        Ok(format!("{count} nodes, fixture controls accessible"))
    })();
    let _ = fs::remove_dir_all(dir);
    result
}

pub fn run(report: &mut Report, client: &Client) {
    for (name, edge) in [
        ("Notepad", None),
        ("Edge default", Some(false)),
        ("Edge forced accessibility", Some(true)),
    ] {
        report.finding(name, || probe(client, edge));
    }
}
