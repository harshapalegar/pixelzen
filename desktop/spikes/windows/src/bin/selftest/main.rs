#[cfg(not(windows))]
fn main() {
    eprintln!("selftest needs Windows. Run cargo test for portable checks.");
}
#[cfg(windows)]
mod checks;
#[cfg(windows)]
mod fixture;
#[cfg(windows)]
mod probes;
#[cfg(windows)]
use runner::*;
#[cfg(windows)]
fn main() -> anyhow::Result<()> {
    runner::run()
}

#[cfg(windows)]
mod runner {
    use super::{checks, fixture::Fixture, probes};
    use anyhow::{Context, Result, ensure};
    use serde_json::{Value, json};
    use std::{
        env, fs,
        io::{self, BufRead, Write},
        path::PathBuf,
        sync::atomic::Ordering,
        thread,
        time::{Duration, Instant},
    };
    use windows::Win32::{System::WinRT::*, UI::WindowsAndMessaging::GetForegroundWindow};
    use zen_windows::{
        brain::Brain,
        hook::Hooks,
        input::{self, Target},
        sound::Ducker,
        uia::Client,
    };

    #[derive(Default)]
    pub struct Report {
        rows: Vec<Value>,
        failed: bool,
    }
    #[derive(Debug)]
    struct Unavailable(String);
    impl std::fmt::Display for Unavailable {
        fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
            f.write_str(&self.0)
        }
    }
    impl std::error::Error for Unavailable {}
    pub fn skip<T>(why: &str) -> Result<T> {
        Err(Unavailable(why.into()).into())
    }

    impl Report {
        pub fn check(&mut self, name: &str, f: impl FnOnce() -> Result<String>) {
            self.record(name, false, f);
        }
        pub fn finding(&mut self, name: &str, f: impl FnOnce() -> Result<String>) {
            self.record(name, true, f);
        }
        fn record(&mut self, name: &str, finding: bool, f: impl FnOnce() -> Result<String>) {
            let start = Instant::now();
            let (status, details) = match f() {
                Ok(details) => ("passed", details),
                Err(e) if e.is::<Unavailable>() => ("not possible here", e.to_string()),
                Err(e) => {
                    self.failed |= !finding;
                    ("failed", format!("{e:#}"))
                }
            };
            let ms = start.elapsed().as_secs_f64() * 1000.;
            println!("{name} {status} {ms:.2}ms {details}");
            self.rows.push(
                json!({"name":name,"status":status,"ms":ms,"details":details,"finding":finding}),
            );
            fs::write(
                "results.json",
                serde_json::to_vec_pretty(&self.rows).unwrap(),
            )
            .expect("write results");
        }
    }

    fn journal() -> Result<PathBuf> {
        let dir = PathBuf::from(env::var_os("LOCALAPPDATA").context("LOCALAPPDATA missing")?)
            .join("ZenControlSpike");
        fs::create_dir_all(&dir)?;
        Ok(dir.join("volumes.json"))
    }

    fn audio(report: &mut Report) {
        report.check("restore previous journal", || {
            let mut d = Ducker::open(journal()?)?;
            let n = d.restore()?;
            if d.pending() != 0 {
                return skip("audio device or session absent, journal retained");
            }
            Ok(format!("{n} entries recovered"))
        });
        let mut additions = None;
        report.check("audio round trip", || {
            let mut d = Ducker::open(journal()?)?;
            if d.pending() != 0 {
                return skip("unresolved journal");
            }
            let (devices, first, added) = match d.lower(Duration::from_millis(1200)) {
                Err(e)
                    if e.downcast_ref::<windows::core::Error>().is_some_and(|e| {
                        matches!(e.code().0 as u32, 0x88890010 | 0x80070426 | 0x80070422)
                    }) && d.pending() == 0 =>
                {
                    return skip("Windows audio service unavailable");
                }
                result => result?,
            };
            additions = Some(added);
            let restored = d.restore()?;
            if first + added == 0 {
                return skip(&format!("{devices} outputs, no audible app sessions"));
            }
            ensure!(restored == first + added, "unrestored sessions");
            Ok(format!(
                "{devices} outputs, {first} initial, {added} new, {restored} restored"
            ))
        });
        report.check("new sessions while lowered", || match additions {
            Some(n) if n > 0 => Ok(format!("{n} additional sessions lowered and read back")),
            _ => skip("no new session observed in the hold, use --sound"),
        });
        report.check("crash recovery", || {
            if additions.is_none() {
                return skip("audio check could not run");
            }
            if Ducker::open(journal()?)?.pending() != 0 {
                return skip("unresolved journal");
            }
            let mut child = Brain::spawn(&env::current_exe()?, &["--crash"])?;
            let result = child.request(&json!("lower"));
            drop(child);
            let mut fresh = Ducker::open(journal()?)?;
            let saved = fresh.pending();
            let restored = fresh.restore()?;
            let result = result?;
            if saved == 0 {
                return skip("no other app session to recover");
            }
            ensure!(
                result == json!(saved) && saved == restored,
                "crash recovery count mismatch"
            );
            Ok(format!(
                "{restored} session volumes read back after child exit"
            ))
        });
    }

    fn interactive() -> Result<()> {
        let hooks = Hooks::start()?;
        println!(
            "60 seconds. Try Ctrl+Win holds, taps and shortcuts. Only transitions are printed."
        );
        let start = Instant::now();
        while start.elapsed() < Duration::from_secs(60) {
            if let Ok(a) = hooks.actions.recv_timeout(Duration::from_millis(200)) {
                println!("{a:?}");
            }
        }
        println!(
            "Worst callback {:.3}ms, mask failures {}, takeover {}",
            hooks.stats.worst_ns.load(Ordering::Relaxed) as f64 / 1e6,
            hooks.stats.mask_failures.load(Ordering::Relaxed),
            hooks.stats.gate.stopped()
        );
        Ok(())
    }

    fn desktop(report: &mut Report) -> Result<()> {
        let fixture = Fixture::start()?;
        thread::sleep(Duration::from_millis(400));
        let client = Client::new()?;
        let hooks = Hooks::start()?;
        checks::run(report, &fixture, &client, &hooks);
        drop(hooks);
        drop(fixture);
        probes::run(report, &client);
        Ok(())
    }

    fn execute(mode: &str) -> Result<()> {
        match mode {
            "--manual" => return interactive(),
            "--elevated" => {
                println!("Focus an elevated app in five seconds. No keys will be sent.");
                thread::sleep(Duration::from_secs(5));
                // SAFETY: Read-only query of the interactive window.
                let hwnd = unsafe { GetForegroundWindow() };
                let gate = zen_windows::takeover::Gate::default();
                let err = Target::new(hwnd, &gate)
                    .err()
                    .context("expected UIPI refusal")?;
                ensure!(err.to_string().contains("administrator"), "{err}");
                println!("{err}");
                return Ok(());
            }
            "--crash" => {
                let _ = io::stdin().lock().lines().next();
                let mut d = Ducker::open(journal()?)?;
                d.lower(Duration::from_millis(300))?;
                println!("{}", d.pending());
                io::stdout().flush()?;
                std::process::exit(0);
            }
            "--sound" => {
                let mut d = Ducker::open(journal()?)?;
                d.restore()?;
                println!("Lowering for 15s. Start playback in another app now.");
                let counts = d.lower(Duration::from_secs(15))?;
                println!(
                    "(devices, initial, added) {counts:?}, restored {}",
                    d.restore()?
                );
                return Ok(());
            }
            "" => {}
            _ => anyhow::bail!("unknown mode"),
        }
        let mut report = Report::default();
        audio(&mut report);
        report.check("job and UTF-8 JSON lines", || {
            let mut child = Brain::spawn(&env::current_exe()?, &["--echo"])?;
            for msg in [json!({"prompt":"你好 🌿\nsecond line"}), json!([1, "café"])] {
                ensure!(child.request(&msg)? == msg, "JSON lines mismatch");
            }
            child.check_kill()?;
            Ok("two replies, child exited on job close with stdin open".into())
        });
        if input::desktop_ready() {
            if let Err(e) = desktop(&mut report) {
                report.check("desktop setup", || Err(e));
                for name in checks::NAMES
                    .iter()
                    .chain(["Notepad", "Edge default", "Edge forced accessibility"].iter())
                {
                    report.check(name, || skip("desktop setup failed"));
                }
            }
        } else {
            for name in checks::NAMES
                .iter()
                .chain(["Notepad", "Edge default", "Edge forced accessibility"].iter())
            {
                report.check(name, || skip("no input desktop or foreground window"));
            }
        }
        ensure!(!report.failed, "one or more required checks failed");
        Ok(())
    }

    pub fn run() -> Result<()> {
        let mode = env::args().nth(1).unwrap_or_default();
        if mode == "--echo" {
            for line in io::stdin().lock().lines() {
                let value: Value = serde_json::from_str(&line?)?;
                println!("{value}");
                io::stdout().flush()?;
            }
            return Ok(());
        }
        input::init_dpi()?;
        // SAFETY: Main thread enters the MTA once. execute drops all WinRT and
        // COM references before the matching uninitialization.
        unsafe {
            RoInitialize(RO_INIT_MULTITHREADED)?;
        }
        let result = execute(&mode);
        // SAFETY: Balances the successful RoInitialize above on this thread.
        unsafe {
            RoUninitialize();
        }
        result
    }
}
