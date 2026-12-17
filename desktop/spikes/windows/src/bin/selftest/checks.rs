use super::{Report, fixture::*, skip};
use anyhow::{Context, Result, ensure};
use std::{
    fs,
    sync::atomic::Ordering,
    thread,
    time::{Duration, Instant},
};
use windows::{
    Graphics::Capture::GraphicsCaptureSession,
    Win32::UI::{Input::KeyboardAndMouse::*, WindowsAndMessaging::*},
};
use zen_windows::{
    capture::{self, Source},
    hook::Hooks,
    input::Target,
    uia::{Client, Item},
};

pub const NAMES: &[&str] = &[
    "UIA list",
    "password",
    "disabled",
    "press",
    "toggle",
    "select",
    "set",
    "read",
    "stale",
    "wrong foreground",
    "Unicode and chord",
    "mouse click",
    "hook recovery",
    "takeover",
    "multiple displays",
    "window JPEG",
    "monitor JPEG and exclusion",
    "protected",
    "minimised",
    "physical gesture",
    "UIPI",
];

fn until(mut f: impl FnMut() -> bool) -> Result<()> {
    let start = Instant::now();
    while !f() {
        ensure!(
            start.elapsed() < Duration::from_secs(3),
            "timed out waiting for effect"
        );
        thread::sleep(Duration::from_millis(15));
    }
    Ok(())
}

fn click(f: &Fixture, t: &Target) -> Result<()> {
    let count = f.clicks();
    t.click(center(f.child(BUTTON)?)?)?;
    until(|| f.clicks() > count)
}

fn pictures(report: &mut Report, f: &Fixture, client: &Client) {
    for (name, src, file) in [
        (NAMES[15], Source::Window, "window.jpg"),
        (NAMES[16], Source::Monitor, "monitor.jpg"),
    ] {
        report.check(name, || {
            if !GraphicsCaptureSession::IsSupported()? {
                return skip("WGC unsupported");
            }
            let monitor = matches!(src, Source::Monitor);
            let sample = if monitor {
                f.show_overlay()?
            } else {
                center(f.child(PASSWORD)?)?
            };
            thread::sleep(Duration::from_millis(200));
            // SAFETY: The test holds only borrowed handles, checked by User32.
            unsafe {
                if GetForegroundWindow() != f.root {
                    return skip("fixture not in foreground");
                }
                if monitor {
                    ensure!(IsWindowVisible(f.overlay).as_bool(), "overlay missing");
                }
            }
            let pic = capture::capture(client, f.root, src, Some(sample))?;
            ensure!(pic.redactions == 1, "expected exactly one password field");
            let color = pic.sample.context("sample outside frame")?;
            if monitor {
                ensure!(color.iter().all(|v| *v > 230), "overlay visible: {color:?}");
            } else {
                ensure!(color == [0; 3], "password not black");
            }
            ensure!(pic.jpeg.starts_with(&[255, 216]), "invalid JPEG");
            fs::write(file, pic.jpeg)?;
            Ok(format!(
                "{}x{}, frame {:.2} ms, 1 password masked, sample {color:?}",
                pic.width, pic.height, pic.frame_ms
            ))
        });
        f.hide_overlay();
    }
    report.check(NAMES[17], || {
        capture::exclude(f.overlay)?;
        let e = capture::capture(client, f.overlay, Source::Window, None)
            .err()
            .context("captured protected overlay")?;
        ensure!(e.to_string().contains("protected"), "{e}");
        Ok(e.to_string())
    });
    report.check(NAMES[18], || {
        f.minimize(true);
        let result = capture::capture(client, f.root, Source::Window, None);
        f.minimize(false);
        let e = result.err().context("captured minimised fixture")?;
        ensure!(e.to_string().contains("minimised"), "{e}");
        Ok(e.to_string())
    });
}

pub fn run(report: &mut Report, f: &Fixture, client: &Client, hooks: &Hooks) {
    let mut items = Vec::new();
    report.check(NAMES[0], || {
        items = client.list(f.root)?;
        for id in BUTTON..=STALE {
            let child = f.child(id)?;
            ensure!(
                items.iter().any(|i| i.native == child),
                "missing fixture control {id}"
            );
        }
        ensure!(
            items.iter().enumerate().all(|(n, i)| n + 1 == i.number),
            "numbering"
        );
        Ok(format!("{} nodes, all seven controls", items.len()))
    });
    let item = |id| -> Result<&Item> {
        let h = f.child(id)?;
        items
            .iter()
            .find(|i| i.native == h)
            .context("missing control")
    };
    let stats = &hooks.stats;
    let gate = &stats.gate;
    gate.arm();
    let target = || Target::new(f.root, gate);
    // SAFETY: This query never activates or changes another window.
    let front = unsafe { GetForegroundWindow() == f.root };
    report.check(NAMES[1], || {
        let p = item(PASSWORD)?;
        ensure!(
            p.password && p.value.is_none() && p.label.is_empty(),
            "password exposed"
        );
        if !front {
            return skip("value omitted, cannot verify read refusal without focus");
        }
        let err = p
            .read(&target()?)
            .err()
            .context("text read unexpectedly allowed")?;
        ensure!(err.to_string().contains("password"), "{err}");
        Ok("IsPassword set, no label/value, read refused".into())
    });
    if !front {
        for name in &NAMES[2..15] {
            report.check(name, || skip("fixture could not take foreground"));
        }
    } else {
        report.check(NAMES[2], || {
            let p = item(DISABLED)?;
            ensure!(
                !p.enabled && p.press(&target()?).is_err(),
                "disabled button pressed"
            );
            Ok("disabled and refused".into())
        });
        report.check(NAMES[3], || {
            let before = f.clicks();
            let method = item(BUTTON)?.press(&target()?)?;
            until(|| f.clicks() > before)?;
            Ok(method.into())
        });
        report.check(NAMES[4], || {
            let method = item(CHECK)?.press(&target()?)?;
            until(|| f.checked().is_ok_and(|b| b))?;
            Ok(method.into())
        });
        report.check(NAMES[5], || {
            let method = items
                .iter()
                .find(|i| i.label == "Two")
                .context("list item missing")?
                .press(&target()?)?;
            until(|| f.selection().is_ok_and(|i| i == 1))?;
            Ok(method.into())
        });
        report.check(NAMES[6], || {
            let method = item(EDIT)?.set(&target()?, "changed")?;
            until(|| f.text().is_ok_and(|s| s == "changed"))?;
            Ok(method.into())
        });
        report.check(NAMES[7], || {
            ensure!(
                item(EDIT)?.read(&target()?)?.trim_end() == "changed",
                "Text pattern mismatch"
            );
            Ok("Text returned edited value".into())
        });
        report.check(NAMES[8], || {
            let stale = item(STALE)?;
            f.destroy_control();
            let e = stale
                .press(&target()?)
                .err()
                .context("stale control accepted")?;
            ensure!(e.to_string().contains("stale"), "{e}");
            Ok(e.to_string())
        });
        report.check(NAMES[9], || {
            let wrong = Target::new(f.overlay, gate)?;
            let e = wrong.text("x").err().context("wrong target accepted")?;
            ensure!(e.to_string().contains("foreground"), "{e}");
            Ok(e.to_string())
        });
        report.check(NAMES[10], || {
            f.focus();
            let before = stats.keys.load(Ordering::Relaxed);
            let t = target()?;
            t.select_all()?;
            t.text("café 🌿\n二")?;
            let want = "café 🌿\r\n二";
            // The fixture's own text, so it is safe to show: says whether the old text was selected and replaced.
            until(|| f.text().is_ok_and(|s| s == want))
                .with_context(|| format!("field holds {:?}", f.text().unwrap_or_default()))?;
            let events = stats.keys.load(Ordering::Relaxed) - before;
            ensure!(
                events > 0 && !gate.stopped(),
                "own keys classified incorrectly"
            );
            Ok(format!(
                "{events} hook events, worst callback {:.4} ms",
                stats.worst_ns.load(Ordering::Relaxed) as f64 / 1e6
            ))
        });
        report.check(NAMES[11], || {
            let before = stats.mouse.load(Ordering::Relaxed);
            click(f, &target()?)?;
            ensure!(
                stats.mouse.load(Ordering::Relaxed) > before && !gate.stopped(),
                "own mouse classified incorrectly"
            );
            Ok("tagged click received".into())
        });
        report.check(NAMES[12], || {
            let removed = stats.removals.load(Ordering::Acquire);
            hooks.simulate_removal()?;
            until(|| stats.removals.load(Ordering::Acquire) > removed)?;
            let before = stats.renewals.load(Ordering::Acquire);
            until(|| stats.renewals.load(Ordering::Acquire) > before)?;
            let n = stats.keys.load(Ordering::Relaxed);
            target()?.chord(&[VK_F24])?;
            until(|| stats.keys.load(Ordering::Relaxed) > n)?;
            Ok("callback after deliberate unhook and timer renewal".into())
        });
        report.check(NAMES[13], || {
            let t = target()?;
            t.competing_input()?;
            until(|| gate.stopped())?;
            ensure!(t.check().is_err(), "gate still open");
            gate.arm();
            t.competing_mouse()?;
            until(|| gate.stopped())?;
            ensure!(t.check().is_err(), "mouse failed to stop input");
            Ok("untagged F24 and mouse move each stopped input".into())
        });
        gate.arm();
        report.check(NAMES[14], || {
            let screens = monitors()?;
            if screens.len() < 2 {
                return skip("one monitor");
            }
            let mut dpis = Vec::new();
            for r in &screens {
                let dpi = f.reposition(r.left + 60, r.top + 60)?;
                thread::sleep(Duration::from_millis(200));
                click(f, &target()?)?;
                dpis.push(dpi);
            }
            let details = format!("clicks on {} monitors, DPI {dpis:?}", screens.len());
            if !screens.iter().any(|r| r.left < 0 || r.top < 0)
                || dpis.iter().all(|d| *d == dpis[0])
            {
                return skip(&details);
            }
            Ok(details)
        });
        let _ = f.reposition(60, 60);
    }
    pictures(report, f, client);
    report.check(NAMES[19], || {
        skip("physical keyboard required, use --manual")
    });
    report.check(NAMES[20], || {
        skip("elevated window required, use --elevated")
    });
}
