use crate::{
    Finding,
    privacy::{self, Window},
    runner::fixture,
    unavailable,
};
#[cfg(feature = "pipewire")]
use anyhow::Context;
use anyhow::{Result, ensure};
use ashpd::desktop::screenshot::Screenshot;
use serde_json::json;
use std::time::{Duration, Instant};
use x11rb::{
    connection::Connection,
    protocol::xproto::{ConnectionExt, ImageFormat},
};

fn pixels(data: &[u8]) -> Result<usize> {
    // Symmetric RGB values work with either RGBx or BGRx.
    let (mut green, mut pink) = (0, 0);
    for p in data.as_chunks::<4>().0 {
        if p[0] < 15 && p[1] > 240 && p[2] < 15 {
            green += 1
        }
        if p[0] > 240 && p[1] < 15 && p[2] > 240 {
            pink += 1
        }
    }
    ensure!(green > 500, "missing fixture marker");
    ensure!(pink < 100, "overlay still visible");
    Ok(data.len())
}
fn x11() -> Result<usize> {
    let (conn, n) = x11rb::connect(None).map_err(unavailable)?;
    let s = &conn.setup().roots[n];
    let image = conn
        .get_image(
            ImageFormat::Z_PIXMAP,
            s.root,
            0,
            0,
            s.width_in_pixels,
            s.height_in_pixels,
            u32::MAX,
        )?
        .reply()?;
    pixels(&image.data)
}

#[cfg(feature = "pipewire")]
fn frame(fd: std::os::fd::OwnedFd, node: u32) -> Result<usize> {
    use pipewire as pw;
    use pw::{
        properties::properties,
        spa::{
            self,
            param::{
                format::{FormatProperties as P, MediaSubtype, MediaType},
                video::VideoFormat,
            },
            pod::{self, Pod},
        },
    };
    use std::{cell::RefCell, rc::Rc};
    pw::init();
    let main = pw::main_loop::MainLoopRc::new(None)?;
    let ctx = pw::context::ContextRc::new(&main, None)?;
    let core = ctx.connect_fd_rc(fd, None)?;
    let stream = pw::stream::StreamBox::new(
        &core,
        "Zen fixture",
        properties! { *pw::keys::MEDIA_TYPE => "Video", *pw::keys::MEDIA_CATEGORY => "Capture" },
    )?;
    let output = Rc::new(RefCell::new(None));
    let result = output.clone();
    let stop = main.clone();
    let _listener = stream
        .add_local_listener::<()>()
        .process(move |stream, _| {
            let Some(mut buffer) = stream.dequeue_buffer() else {
                return;
            };
            let Some(plane) = buffer.datas_mut().first_mut() else {
                return;
            };
            let offset = plane.chunk().offset() as usize;
            let size = plane.chunk().size() as usize;
            if size > 0
                && let Some(bytes) = plane.data().and_then(|d| d.get(offset..offset + size))
            {
                *result.borrow_mut() = Some(pixels(bytes));
                stop.quit();
            }
        })
        .register()?;
    let format = pod::object!(
        spa::utils::SpaTypes::ObjectParamFormat,
        spa::param::ParamType::EnumFormat,
        pod::property!(P::MediaType, Id, MediaType::Video),
        pod::property!(P::MediaSubtype, Id, MediaSubtype::Raw),
        pod::property!(
            P::VideoFormat,
            Choice,
            Enum,
            Id,
            VideoFormat::BGRx,
            VideoFormat::BGRx,
            VideoFormat::BGRA,
            VideoFormat::RGBx,
            VideoFormat::RGBA,
        ),
    );
    let data = pod::serialize::PodSerializer::serialize(
        std::io::Cursor::new(Vec::new()),
        &pod::Value::Object(format),
    )
    .map_err(|_| anyhow::anyhow!("video format encoding failed"))?
    .0
    .into_inner();
    stream.connect(
        spa::utils::Direction::Input,
        Some(node),
        pw::stream::StreamFlags::AUTOCONNECT | pw::stream::StreamFlags::MAP_BUFFERS,
        &mut [Pod::from_bytes(&data).context("video format")?],
    )?;
    main.run();
    output.borrow_mut().take().context("no readable frame")?
}

#[cfg(feature = "pipewire")]
async fn cast(restore: bool) -> Result<(usize, bool)> {
    use crate::input::{save_token, take_token};
    use ashpd::desktop::{
        PersistMode,
        screencast::{Screencast, SelectSourcesOptions, SourceType},
    };
    let portal = Screencast::new().await.map_err(unavailable)?;
    let session = portal
        .create_session(Default::default())
        .await
        .map_err(unavailable)?;
    let token = take_token("cast", restore)?;
    let options = SelectSourcesOptions::default()
        .set_sources(SourceType::MONITOR)
        .set_persist_mode(PersistMode::ExplicitlyRevoked)
        .set_restore_token(token.as_deref());
    portal
        .select_sources(&session, options)
        .await
        .map_err(unavailable)?
        .response()
        .map_err(unavailable)?;
    let streams = portal
        .start(&session, None, Default::default())
        .await
        .map_err(unavailable)?
        .response()
        .map_err(unavailable)?;
    save_token("cast", streams.restore_token())?;
    let node = streams
        .streams()
        .first()
        .context("empty stream list")?
        .pipe_wire_node_id();
    let fd = portal
        .open_pipe_wire_remote(&session, Default::default())
        .await
        .map_err(unavailable)?;
    let size = frame(fd, node)?;
    Ok((size, streams.restore_token().is_some()))
}

async fn capture(name: &str) -> Finding {
    match name {
        "GetImage" => Ok(json!({"bytes":x11()?})),
        "ScreenCast" | "restore ScreenCast" => {
            #[cfg(feature = "pipewire")]
            {
                let (size, token) = cast(name.starts_with("restore")).await?;
                Ok(json!({"bytes":size,"returned_token":token,"prompt_count":"not measured"}))
            }
            #[cfg(not(feature = "pipewire"))]
            Err(unavailable("build with --features pipewire"))
        }
        _ => {
            let shot = Screenshot::request()
                .interactive(false)
                .send()
                .await
                .map_err(unavailable)?
                .response()
                .map_err(unavailable)?;
            let result = fixture(&format!("inspect {}", shot.uri().as_str()))?;
            ensure!(result["marker"] == true, "marker absent or overlay visible");
            Ok(json!({"interactive":false,"marker":true,"prompt_count":"not measured"}))
        }
    }
}

pub async fn check(name: &str) -> Finding {
    // Only the disposable desktop harness can attest to the inventory. Replace
    // the entire form, including its password widget, before any screen read.
    let lab = fixture("scene")?;
    ensure!(
        privacy::authorize(lab["safe_scene"] == true, &[Window::KnownFixture]),
        "refused picture"
    );
    tokio::time::sleep(Duration::from_millis(350)).await;
    ensure!(
        fixture("status")?["overlay"] == true,
        "overlay never mapped"
    );
    let start = Instant::now();
    let hidden = fixture("hide")?;
    ensure!(
        hidden["overlay"] == false && hidden["safe_scene"] == true,
        "refused picture"
    );
    tokio::time::sleep(Duration::from_millis(80)).await;
    let result = capture(name).await;
    fixture("show")?;
    for _ in 0..50 {
        if fixture("status")?["overlay"] == true {
            let mut details = result?;
            details["hide_capture_show_ms"] = json!(start.elapsed().as_millis());
            return Ok(details);
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    anyhow::bail!("overlay did not return")
}
