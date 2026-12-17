use crate::{
    Finding, SAMPLE,
    runner::{fixture, runtime, wayland},
    unavailable,
};
use anyhow::{Context, Result, ensure};
use ashpd::desktop::{
    PersistMode,
    remote_desktop::{DeviceType, KeyState, RemoteDesktop, SelectDevicesOptions},
};
use futures_util::StreamExt;
use reis::{
    ei,
    event::{DeviceCapability as Cap, EiEvent},
};
use serde_json::{Value, json};
use std::{fs, os::unix::net::UnixStream, thread::sleep, time::Duration};
use x11rb::{
    connection::Connection,
    protocol::{xproto::*, xtest::ConnectionExt as _},
    rust_connection::RustConnection,
};

pub fn code(conn: &RustConnection, keysym: u32) -> Option<u8> {
    let setup = conn.setup();
    let mapping = conn
        .get_keyboard_mapping(setup.min_keycode, setup.max_keycode - setup.min_keycode + 1)
        .ok()?
        .reply()
        .ok()?;
    // Only unmodified level zero is valid for this experiment.
    mapping
        .keysyms
        .chunks(usize::from(mapping.keysyms_per_keycode))
        .position(|levels| levels[0] == keysym)
        .map(|i| setup.min_keycode + i as u8)
}
fn keysym(c: char) -> u32 {
    if u32::from(c) <= 255 {
        u32::from(c)
    } else {
        0x01000000 | u32::from(c)
    }
}

fn prepare(click: bool) -> Finding {
    fixture(if click { "click" } else { "type" })?;
    sleep(Duration::from_millis(450));
    let s = fixture("status")?;
    if s["active"] != true || (!click && s["focused"] != true) || (click && s["fullscreen"] != true)
    {
        return Err(unavailable("fixture does not report active target"));
    }
    Ok(s)
}

fn same_front(conn: &RustConnection, screen: usize, s: &Value) -> Result<u32> {
    let atom = conn
        .intern_atom(false, b"_NET_ACTIVE_WINDOW")?
        .reply()?
        .atom;
    let root = conn.setup().roots[screen].root;
    let active = conn
        .get_property(false, root, atom, AtomEnum::WINDOW, 0, 1)?
        .reply()?
        .value32()
        .and_then(|mut a| a.next())
        .context("no active window")
        .map_err(unavailable)?;
    ensure!(
        Some(u64::from(active)) == s["xid"].as_u64(),
        "front window changed"
    );
    let mut focus = conn.get_input_focus()?.reply()?.focus;
    for _ in 0..16 {
        if focus == active {
            return Ok(active);
        }
        if focus <= 1 || focus == root {
            break;
        }
        focus = conn.query_tree(focus)?.reply()?.parent;
    }
    anyhow::bail!("keyboard focus is outside the fixture")
}
pub fn front() -> Finding {
    if wayland() {
        return Err(unavailable(
            "no independent foreground query in RemoteDesktop; fixture self-report cannot validate other apps",
        ));
    }
    let (conn, n) = x11rb::connect(None).map_err(unavailable)?;
    let target = prepare(false)?;
    Ok(json!({"EWMH_and_input_focus":same_front(&conn,n,&target)?}))
}
fn verify(s: &Value, click: bool) -> Finding {
    sleep(Duration::from_millis(400));
    let after = fixture("status")?;
    ensure!(after["active"] == true, "lost focus");
    if click {
        ensure!(
            after["clicks"].as_u64() == s["clicks"].as_u64().map(|x| x + 1),
            "no click received"
        );
        Ok(json!("one click received by fullscreen target"))
    } else {
        ensure!(
            after["text"] == SAMPLE,
            "fixture text differs from Unicode sample"
        );
        Ok(json!(SAMPLE))
    }
}

pub fn xtest(name: &str) -> Finding {
    let click = name == "XTest click";
    let target = prepare(click)?;
    let (conn, n) = x11rb::connect(None).map_err(unavailable)?;
    let screen = &conn.setup().roots[n];
    same_front(&conn, n, &target)?;
    if click {
        let (x, y) = (
            (screen.width_in_pixels / 2) as i16,
            (screen.height_in_pixels / 2) as i16,
        );
        conn.xtest_fake_input(MOTION_NOTIFY_EVENT, 0, 0, screen.root, x, y, 0)?
            .check()?;
        same_front(&conn, n, &target)?;
        for kind in [BUTTON_PRESS_EVENT, BUTTON_RELEASE_EVENT] {
            conn.xtest_fake_input(kind, 1, 0, screen.root, 0, 0, 0)?;
        }
    } else {
        let keys = if name == "XTest paste" {
            let ctrl = code(&conn, 0xffe3).context("no Control_L")?;
            let v = code(&conn, 118)
                .context("no v at level zero")
                .map_err(unavailable)?;
            vec![(ctrl, true), (v, true), (v, false), (ctrl, false)]
        } else {
            let mut events = vec![];
            for c in SAMPLE.chars() {
                let key = code(&conn, keysym(c))
                    .ok_or_else(|| unavailable(format!("{c} absent at level zero; no remap")))?;
                events.extend([(key, true), (key, false)]);
            }
            events
        };
        same_front(&conn, n, &target)?;
        for (key, down) in keys {
            conn.xtest_fake_input(
                if down {
                    KEY_PRESS_EVENT
                } else {
                    KEY_RELEASE_EVENT
                },
                key,
                0,
                screen.root,
                0,
                0,
                0,
            )?;
        }
    }
    conn.flush()?;
    verify(&target, click)
}

pub fn take_token(kind: &str, restore: bool) -> Result<Option<String>> {
    let path = runtime(kind)?;
    let token = if restore {
        Some(fs::read_to_string(&path).map_err(|_| unavailable("no previous restore token"))?)
    } else {
        None
    };
    if path.exists() {
        fs::remove_file(path)?
    }
    Ok(token)
}
pub fn save_token(kind: &str, token: Option<&str>) -> Result<()> {
    if let Some(token) = token {
        fs::write(runtime(kind)?, token)?
    }
    Ok(())
}
pub async fn remote(name: &str) -> Finding {
    let portal = RemoteDesktop::new().await.map_err(unavailable)?;
    let session = portal
        .create_session(Default::default())
        .await
        .map_err(unavailable)?;
    let token = take_token(
        "remote",
        name == "restore RemoteDesktop" || (name != "RemoteDesktop" && runtime("remote")?.exists()),
    )?;
    let devices = DeviceType::KEYBOARD | DeviceType::POINTER;
    let options = SelectDevicesOptions::default()
        .set_devices(devices)
        .set_persist_mode(PersistMode::ExplicitlyRevoked)
        .set_restore_token(token.as_deref());
    portal
        .select_devices(&session, options)
        .await
        .map_err(unavailable)?
        .response()
        .map_err(unavailable)?;
    let grant = portal
        .start(&session, None, Default::default())
        .await
        .map_err(unavailable)?
        .response()
        .map_err(unavailable)?;
    save_token("remote", grant.restore_token())?;
    if !grant.devices().contains(devices) {
        return Err(unavailable("did not receive both requested devices"));
    }
    if name == "portal keysyms" {
        let target = prepare(false)?;
        for c in SAMPLE.chars() {
            ensure!(fixture("status")?["focused"] == true, "lost entry focus");
            for state in [KeyState::Pressed, KeyState::Released] {
                portal
                    .notify_keyboard_keysym(&session, keysym(c) as i32, state, Default::default())
                    .await
                    .map_err(unavailable)?;
            }
        }
        return verify(&target, false);
    }
    let fd = portal
        .connect_to_eis(&session, Default::default())
        .await
        .map_err(unavailable)?;
    let ctx = ei::Context::new(UnixStream::from(fd))?;
    let (connection, mut events) = ctx
        .handshake_tokio("Zen lab", ei::handshake::ContextType::Sender)
        .await?;
    if name.ends_with("RemoteDesktop") {
        return Ok(
            json!({"EIS":"sender handshake","version":portal.version(),"sent_token":token.is_some(),"returned_token":grant.restore_token().is_some(),"prompt_count":"not measured"}),
        );
    }
    let click = name == "EIS click";
    while let Some(event) = events.next().await {
        match event? {
            EiEvent::SeatAdded(e) => e
                .seat
                .bind_capabilities(Cap::Keyboard | Cap::Button | Cap::PointerAbsolute),
            EiEvent::DeviceResumed(e) => {
                let dev = &e.device;
                let raw = dev.device();
                let serial = connection.serial();
                let frame = || {
                    let mut time = libc::timespec {
                        tv_sec: 0,
                        tv_nsec: 0,
                    };
                    // SAFETY: the timespec lives for the duration of this call.
                    unsafe {
                        libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut time);
                    }
                    raw.frame(
                        serial,
                        (time.tv_sec * 1_000_000 + time.tv_nsec / 1000) as u64,
                    );
                };
                let target;
                if click {
                    let (Some(pointer), Some(button), Some(region)) = (
                        dev.interface::<ei::PointerAbsolute>(),
                        dev.interface::<ei::Button>(),
                        dev.regions().first(),
                    ) else {
                        continue;
                    };
                    target = prepare(true)?;
                    raw.start_emulating(serial, 1);
                    pointer.motion_absolute(
                        (region.x + region.width / 2) as f32,
                        (region.y + region.height / 2) as f32,
                    );
                    frame();
                    for state in [
                        ei::button::ButtonState::Press,
                        ei::button::ButtonState::Released,
                    ] {
                        button.button(0x110, state);
                        frame();
                    }
                } else {
                    let Some(keyboard) = dev.interface::<ei::Keyboard>() else {
                        continue;
                    };
                    target = prepare(false)?;
                    raw.start_emulating(serial, 1);
                    // evdev KEY_LEFTCTRL + KEY_V. Deliberately test the active layout.
                    use ei::keyboard::KeyState::{Press, Released};
                    for (key, state) in [(29, Press), (47, Press), (47, Released), (29, Released)] {
                        keyboard.key(key, state);
                        frame();
                    }
                }
                raw.stop_emulating(serial);
                connection.flush()?;
                return verify(&target, click);
            }
            _ => (),
        }
        connection.flush()?;
    }
    Err(unavailable("EIS closed before usable device"))
}
