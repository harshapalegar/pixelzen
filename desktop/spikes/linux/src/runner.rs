use crate::{
    Finding, Unavailable, accessibility, audio, brain, capture, input, privacy, shortcuts,
    unavailable,
};
use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use std::{
    env, fs,
    io::{Read, Write},
    os::unix::net::UnixStream,
    path::PathBuf,
    process::Command,
    time::{Duration, Instant},
};

pub fn runtime(file: &str) -> Result<PathBuf> {
    Ok(PathBuf::from(env::var("XDG_RUNTIME_DIR")?)
        .join("zen-control")
        .join(file))
}
pub fn fixture(request: &str) -> Finding {
    let mut client = UnixStream::connect(runtime("fixture")?).map_err(unavailable)?;
    client.set_read_timeout(Some(Duration::from_secs(3)))?;
    writeln!(client, "{request}")?;
    let mut data = String::new();
    client.read_to_string(&mut data)?;
    let reply: Value = serde_json::from_str(&data)?;
    ensure!(
        reply["pid"].as_u64() == Some(env::var("ZEN_FIXTURE_PID")?.parse()?),
        "fixture changed"
    );
    Ok(reply)
}

fn lab() -> Result<()> {
    if env::var("ZEN_SPIKE_LAB").as_deref() != Ok("disposable") {
        return Err(unavailable("requires an isolated test desktop"));
    }
    Ok(())
}
pub fn wayland() -> bool {
    env::var("XDG_SESSION_TYPE").as_deref() == Ok("wayland")
}

async fn probe(name: &str) -> Finding {
    match name {
        "parent death" => brain::check(),
        "toggle" => shortcuts::toggle_test().await,
        "AT-SPI status" => accessibility::status().await,
        "portal versions" => shortcuts::versions().await,
        "hold" if wayland() => shortcuts::hold(false).await,
        "binding on restart" if wayland() => shortcuts::hold(true).await,
        "untrusted desktop refusal" => {
            use privacy::Window::*;
            for (complete, windows) in [
                (false, vec![KnownFixture]),
                (true, vec![Manager]),
                (true, vec![Password]),
                (true, vec![Uninspected]),
            ] {
                ensure!(!privacy::authorize(complete, &windows));
            }
            Ok(json!(
                "policy rejected incomplete inventory, manager, secure and unknown windows; no screen read"
            ))
        }
        _ => {
            lab()?;
            if let Ok(reason) = env::var("ZEN_NO_DISPLAY")
                && !matches!(name, "duck" | "crash restore")
            {
                return Err(unavailable(reason));
            }
            match name {
                "GTK controls" | "password refusal" | "action and stale" | "editable text" => {
                    accessibility::check(name).await
                }
                "Qt6" | "Firefox" | "Chromium" | "Electron" => accessibility::sample(name).await,
                "duck" | "crash restore" => audio::pulse::check(name == "crash restore"),
                "front window" => input::front(),
                "hold" | "takeover source" => shortcuts::raw(name == "takeover source"),
                "XTest click" | "XTest keysyms" | "XTest paste" => input::xtest(name),
                "RemoteDesktop"
                | "restore RemoteDesktop"
                | "EIS paste"
                | "EIS click"
                | "portal keysyms" => input::remote(name).await,
                "ScreenCast" | "restore ScreenCast" | "Screenshot" | "repeat Screenshot"
                | "GetImage" => capture::check(name).await,
                _ => anyhow::bail!("unknown test {name}"),
            }
        }
    }
}

fn run_check(name: &str) -> Result<Value> {
    let seconds = if wayland() { "35" } else { "12" };
    let result = Command::new("timeout")
        .stderr(std::process::Stdio::inherit())
        .args(["-k", "2", seconds])
        .arg(env::current_exe()?)
        .args(["--check", name])
        .output()?;

    if result.status.code() == Some(124) {
        if wayland()
            && matches!(
                name,
                "hold"
                    | "binding on restart"
                    | "RemoteDesktop"
                    | "restore RemoteDesktop"
                    | "EIS paste"
                    | "EIS click"
                    | "portal keysyms"
                    | "ScreenCast"
                    | "restore ScreenCast"
                    | "Screenshot"
                    | "repeat Screenshot"
            )
        {
            return Ok(
                json!({"status":"not possible here","details":"portal, gesture or stream timed out"}),
            );
        }
        anyhow::bail!("worker exceeded deadline")
    }
    ensure!(result.status.success(), "worker exited {}", result.status);
    Ok(serde_json::from_slice(&result.stdout)?)
}

pub async fn run() -> Result<()> {
    let args: Vec<_> = env::args().collect();
    match args.get(1).map(String::as_str) {
        Some("--toggle") => {
            println!("{}", shortcuts::toggle().await?);
            return Ok(());
        }
        Some("--listen") => return shortcuts::listen().await,
        Some("--parent") => return brain::parent(),
        Some("--duck-crash") => {
            lab()?;
            return audio::pulse::crash();
        }
        Some("--check") => {
            let outcome = match probe(args.get(2).context("missing check")?).await {
                Ok(details) => json!({"status":"passed","details":details}),
                Err(e) => {
                    json!({"status":if e.is::<Unavailable>(){"not possible here"}else{"failed"},"details":format!("{e:#}")})
                }
            };
            println!("{outcome}");
            return Ok(());
        }
        Some("--toolkits") => (),
        Some(_) => anyhow::bail!("use selftest, --listen, --toggle, --toolkits or --check NAME"),
        None => (),
    }
    let dir = runtime("")?;
    fs::create_dir_all(&dir)?;
    let desktop = env::var("XDG_CURRENT_DESKTOP").unwrap_or_default();
    let session = env::var("XDG_SESSION_TYPE").unwrap_or_default();
    ensure!(
        matches!(session.as_str(), "wayland" | "x11"),
        "unknown session type"
    );
    let versions = env::var("ZEN_VERSIONS").unwrap_or_else(|_| "not supplied".into());
    let mut checks = vec![
        "parent death",
        "toggle",
        "untrusted desktop refusal",
        "AT-SPI status",
        "GTK controls",
        "password refusal",
        "action and stale",
        "editable text",
        "duck",
        "crash restore",
        "front window",
        "hold",
        "takeover source",
    ];
    if wayland() {
        checks.extend([
            "portal versions",
            "binding on restart",
            "RemoteDesktop",
            "restore RemoteDesktop",
            "portal keysyms",
            "EIS paste",
            "EIS click",
            "ScreenCast",
            "restore ScreenCast",
            "Screenshot",
            "repeat Screenshot",
        ])
    } else {
        checks.extend(["XTest keysyms", "XTest paste", "XTest click", "GetImage"])
    }
    if args.get(1).is_some_and(|s| s == "--toolkits") {
        checks = vec![
            "AT-SPI status",
            "GTK controls",
            "Qt6",
            "Firefox",
            "Chromium",
            "Electron",
        ];
    }
    let mut results = Vec::new();
    let mut failed = false;
    for name in checks {
        eprintln!("Testing {name}");
        let start = Instant::now();
        let mut result = run_check(name)
            .unwrap_or_else(|e| json!({"status":"failed","details":format!("{e:#}")}));
        result["name"] = json!(name);
        result["elapsed_ms"] = json!(start.elapsed().as_millis());
        result["desktop"] = json!(desktop);
        result["session_type"] = json!(session);
        result["versions"] = json!(versions);
        // The reason too: a cancelled job uploads no results.json. Fixture text only; never a user's desktop.
        let details: String = result["details"].to_string().chars().take(400).collect();
        eprintln!("{name}: {} {details}", result["status"]);
        failed |= result["status"] == "failed";
        results.push(result);
        fs::write("results.json.tmp", serde_json::to_vec_pretty(&results)?)?;
        fs::rename("results.json.tmp", "results.json")?;
    }
    ensure!(!failed, "see failed checks in results.json");
    Ok(())
}
