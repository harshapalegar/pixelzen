use crate::{
    Finding,
    runner::{runtime, wayland},
    takeover, unavailable,
};
use anyhow::{Context, Result, ensure};
use ashpd::desktop::{
    global_shortcuts::{GlobalShortcuts, NewShortcut},
    remote_desktop::RemoteDesktop,
    screencast::Screencast,
    screenshot::ScreenshotProxy,
};
use futures_util::StreamExt;
use serde_json::json;
use std::{
    env, fs,
    process::Command,
    time::{Duration, Instant},
};
use x11rb::{
    connection::Connection,
    protocol::{
        Event,
        xinput::{ConnectionExt as _, EventMask, XIEventMask},
        xproto::*,
        xtest::ConnectionExt as _,
    },
};

const BUS: &str = "app.pixelzen.Spike";
const PATH: &str = "/app/pixelzen/Spike";
struct Listener(bool);
#[zbus::interface(name = "app.pixelzen.Spike")]
impl Listener {
    fn toggle(&mut self) -> bool {
        self.0 = !self.0;
        self.0
    }
}
async fn register() -> Result<zbus::Connection> {
    Ok(zbus::connection::Builder::session()?
        .name(BUS)?
        .serve_at(PATH, Listener(false))?
        .build()
        .await?)
}
pub async fn listen() -> Result<()> {
    let _bus = register().await?;
    std::future::pending().await
}
pub async fn toggle() -> Result<bool> {
    let bus = zbus::Connection::session().await?;
    Ok(zbus::Proxy::new(&bus, BUS, PATH, BUS)
        .await?
        .call("Toggle", &())
        .await?)
}
pub async fn toggle_test() -> Finding {
    let _bus = register().await.map_err(unavailable)?;
    for expected in [true, false] {
        let reply = tokio::task::spawn_blocking(|| {
            Command::new(env::current_exe()?).arg("--toggle").output()
        })
        .await??;
        ensure!(
            reply.status.success()
                && String::from_utf8(reply.stdout)?.trim() == expected.to_string(),
            "wrong reply to --toggle"
        );
    }
    Ok(json!("two second instances toggled on and off"))
}

pub async fn versions() -> Finding {
    let v = json!({"GlobalShortcuts":GlobalShortcuts::new().await.ok().map(|p|p.version()),
        "RemoteDesktop":RemoteDesktop::new().await.ok().map(|p|p.version()),
        "Screenshot":ScreenshotProxy::new().await.ok().map(|p|p.version()),
        "ScreenCast":Screencast::new().await.ok().map(|p|p.version())});
    if v.as_object().unwrap().values().all(|v| v.is_null()) {
        return Err(unavailable("no portals"));
    }
    Ok(v)
}
pub async fn hold(restart: bool) -> Finding {
    let portal = GlobalShortcuts::new().await.map_err(unavailable)?;
    let session = portal
        .create_session(Default::default())
        .await
        .map_err(unavailable)?;
    let trigger = env::var("ZEN_TRIGGER").unwrap_or_else(|_| "LOGO+z".to_string());
    let id = if trigger == "LOGO+z" {
        "zen-talk"
    } else {
        "zen-modifier"
    };
    let list = portal
        .list_shortcuts(&session, Default::default())
        .await
        .map_err(unavailable)?
        .response()
        .map_err(unavailable)?;
    let old = list
        .shortcuts()
        .iter()
        .find(|s| s.id() == id)
        .map(|s| s.trigger_description().to_owned())
        .filter(|s| !s.is_empty());
    let binding = runtime(id)?;
    if restart {
        let expected = fs::read_to_string(binding).map_err(|_| unavailable("no previous bind"))?;
        ensure!(
            old.as_ref() == Some(&expected),
            "shortcut no longer listed with the same trigger"
        );
        return Ok(json!({"listed_before_rebinding":old}));
    }
    let _ = fs::remove_file(&binding);
    let mut down = portal.receive_activated().await?;
    let mut up = portal.receive_deactivated().await?;
    let actual = if let Some(actual) = old {
        actual
    } else {
        let response = portal
            .bind_shortcuts(
                &session,
                &[NewShortcut::new(id, "Hold to speak").preferred_trigger(trigger.as_str())],
                None,
                Default::default(),
            )
            .await
            .map_err(unavailable)?
            .response()
            .map_err(unavailable)?;
        response
            .shortcuts()
            .iter()
            .find(|s| s.id() == id)
            .map(|s| s.trigger_description().to_owned())
            .filter(|s| !s.is_empty())
            .ok_or_else(|| unavailable("not bound"))?
    };
    fs::write(binding, &actual)?;
    eprintln!("Hold {actual} for one second and release");
    let edge = tokio::time::timeout(Duration::from_secs(12), async {
        loop {
            let event = down.next().await.context("activation stream closed")?;
            if event.shortcut_id() == id {
                break Ok::<_, anyhow::Error>(event);
            }
        }
    })
    .await
    .map_err(|_| unavailable(format!("bound {actual}, no press observed")))??;
    let elapsed = Instant::now();
    loop {
        let event = tokio::time::timeout(Duration::from_secs(6), up.next())
            .await
            .context("press seen without release")?
            .context("deactivation stream closed")?;
        if event.shortcut_id() == id && event.session_handle() == edge.session_handle() {
            ensure!(
                elapsed.elapsed() >= Duration::from_millis(100),
                "edges arrived together; hold not demonstrated"
            );
            return Ok(
                json!({"version":portal.version(),"requested":trigger,"bound":actual,"held_ms":elapsed.elapsed().as_millis()}),
            );
        }
    }
}

pub fn raw(takeover_check: bool) -> Finding {
    if wayland() {
        return Err(unavailable(
            "no passive global Wayland device stream; XWayland would only observe X clients",
        ));
    }
    let (conn, n) = x11rb::connect(None).map_err(unavailable)?;
    let root = conn.setup().roots[n].root;
    let version = conn
        .xinput_xi_query_version(2, 1)?
        .reply()
        .map_err(unavailable)?;
    let devices = conn.xinput_xi_query_device(0u16)?.reply()?;
    let xtest = devices
        .infos
        .iter()
        .find(|d| String::from_utf8_lossy(&d.name).contains("XTEST keyboard"))
        .map(|d| d.deviceid);
    let code = crate::input::code(&conn, 0xffe3).context("no Control_L")?;
    conn.xinput_xi_select_events(
        root,
        &[EventMask {
            deviceid: 1,
            mask: vec![XIEventMask::RAW_KEY_PRESS | XIEventMask::RAW_KEY_RELEASE],
        }],
    )?
    .check()?;
    for kind in [KEY_PRESS_EVENT, KEY_RELEASE_EVENT] {
        conn.xtest_fake_input(kind, code, 0, root, 0, 0, 0)?;
    }
    conn.flush()?;
    let mut source = None;
    loop {
        match conn.wait_for_event()? {
            Event::XinputRawKeyPress(e) if e.detail == u32::from(code) => source = Some(e.sourceid),
            Event::XinputRawKeyRelease(e)
                if e.detail == u32::from(code) && source == Some(e.sourceid) =>
            {
                if takeover_check {
                    ensure!(
                        takeover::classify(e.sourceid, xtest, true)
                            == takeover::Decision::ExpectedSynthetic,
                        "XTest device not identified"
                    );
                }
                let groups = Command::new("id").arg("-Gn").output()?;
                let groups = String::from_utf8(groups.stdout)?;
                // SAFETY: geteuid has no arguments or side effects.
                ensure!(
                    unsafe { libc::geteuid() } != 0
                        && !groups.split_whitespace().any(|g| g == "input")
                );
                return Ok(
                    json!({"XI2":[version.major_version,version.minor_version],"modifier":"Control_L","source":source,"xtest_keyboard":xtest,"synthetic_only":true}),
                );
            }
            _ => (),
        }
    }
}
