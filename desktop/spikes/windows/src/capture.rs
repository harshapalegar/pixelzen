//! Keep fixtures and local desktops private. For monitor capture, persist only
//! pixels inside the approved window. Never save an intermediate raw frame.
use crate::uia::Client;
use anyhow::{Context, Result, bail, ensure};
use std::{
    thread,
    time::{Duration, Instant},
};
use windows::{
    Graphics::{
        Capture::*,
        DirectX::{Direct3D11::IDirect3DDevice, DirectXPixelFormat},
    },
    Win32::{
        Foundation::*,
        Graphics::{Direct3D::*, Direct3D11::*, Dwm::*, Dxgi::IDXGIDevice, Gdi::*},
        System::WinRT::{Direct3D11::*, Graphics::Capture::IGraphicsCaptureItemInterop},
        UI::WindowsAndMessaging::*,
    },
    core::{Interface, factory},
};

pub fn exclude(overlay: HWND) -> Result<()> {
    // SAFETY: Windows checks ownership and top-level status before setting affinity.
    unsafe {
        SetWindowDisplayAffinity(overlay, WDA_EXCLUDEFROMCAPTURE)?;
    }
    Ok(())
}

fn bounds(hwnd: HWND) -> Result<RECT> {
    // SAFETY: Both output parameters have the exact layout required by their APIs.
    unsafe {
        ensure!(IsWindow(Some(hwnd)).as_bool(), "stale window");
        ensure!(!IsIconic(hwnd).as_bool(), "minimised window");
        let mut affinity = 0;
        if GetWindowDisplayAffinity(hwnd, &mut affinity).is_ok() && affinity != 0 {
            bail!("protected window");
        }
        let mut rect = RECT::default();
        DwmGetWindowAttribute(
            hwnd,
            DWMWA_EXTENDED_FRAME_BOUNDS,
            (&raw mut rect).cast(),
            size_of_val(&rect) as u32,
        )?;
        Ok(rect)
    }
}

fn d3d(driver: D3D_DRIVER_TYPE) -> Result<(ID3D11Device, ID3D11DeviceContext, IDirect3DDevice)> {
    // SAFETY: The default adapter matches HARDWARE or WARP and both output
    // slots are initialized. The WinRT wrapper retains its DXGI device.
    unsafe {
        let (mut device, mut context) = (None, None);
        D3D11CreateDevice(
            None,
            driver,
            HMODULE::default(),
            D3D11_CREATE_DEVICE_BGRA_SUPPORT,
            None,
            D3D11_SDK_VERSION,
            Some(&mut device),
            None,
            Some(&mut context),
        )?;
        let device = device.context("D3D device missing")?;
        let wrapper =
            CreateDirect3D11DeviceFromDXGIDevice(&device.cast::<IDXGIDevice>()?)?.cast()?;
        Ok((device, context.context("D3D context missing")?, wrapper))
    }
}

fn pixels(item: &GraphicsCaptureItem) -> Result<Vec<u8>> {
    let (device, ctx, wrapper) =
        d3d(D3D_DRIVER_TYPE_HARDWARE).or_else(|_| d3d(D3D_DRIVER_TYPE_WARP))?;
    let size = item.Size()?;
    let pool = Direct3D11CaptureFramePool::CreateFreeThreaded(
        &wrapper,
        DirectXPixelFormat::B8G8R8A8UIntNormalized,
        2,
        size,
    )?;
    let session = pool.CreateCaptureSession(item)?;
    session.SetIsCursorCaptureEnabled(false)?;
    session.StartCapture()?;
    let start = Instant::now();
    let frame = loop {
        match pool.TryGetNextFrame() {
            Ok(frame) => break frame,
            Err(e) if e.code() == S_OK => {
                ensure!(
                    start.elapsed() < Duration::from_secs(3),
                    "no frame (protected or unavailable)"
                );
                thread::sleep(Duration::from_millis(10));
            }
            Err(e) => return Err(e.into()),
        }
    };
    session.Close()?;
    ensure!(frame.ContentSize()? == size, "capture size changed");
    let surface: IDirect3DDxgiInterfaceAccess = frame.Surface()?.cast()?;
    let mut bytes = Vec::new();
    // SAFETY: The pool format is BGRA8. Copy into a CPU-readable texture of
    // the same shape. Each slice spans one unpadded row inside the mapping,
    // and all bytes are copied before Unmap and frame release.
    unsafe {
        let texture: ID3D11Texture2D = surface.GetInterface()?;
        let mut desc = D3D11_TEXTURE2D_DESC::default();
        texture.GetDesc(&mut desc);
        ensure!(
            desc.Width == size.Width as u32 && desc.Height == size.Height as u32,
            "texture size mismatch"
        );
        desc.Usage = D3D11_USAGE_STAGING;
        desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ.0 as u32;
        desc.BindFlags = 0;
        desc.MiscFlags = 0;
        let mut copy = None;
        device.CreateTexture2D(&desc, None, Some(&mut copy))?;
        let copy = copy.context("missing staging texture")?;
        ctx.CopyResource(&copy, &texture);
        let mut map = D3D11_MAPPED_SUBRESOURCE::default();
        ctx.Map(&copy, 0, D3D11_MAP_READ, 0, Some(&mut map))?;
        let row = desc.Width as usize * 4;
        if !map.pData.is_null() && map.RowPitch as usize >= row {
            bytes.reserve(row * desc.Height as usize);
            for y in 0..desc.Height as usize {
                bytes.extend_from_slice(std::slice::from_raw_parts(
                    map.pData.cast::<u8>().add(y * map.RowPitch as usize),
                    row,
                ));
            }
        }
        ctx.Unmap(&copy, 0);
    }
    frame.Close()?;
    pool.Close()?;
    ensure!(!bytes.is_empty(), "bad texture mapping");
    Ok(bytes)
}

fn masks(client: &Client, window: HWND) -> Result<Vec<RECT>> {
    let mut rects = Vec::new();
    for item in client.structure(window)? {
        if item.password {
            let r = item.rect;
            ensure!(
                r.left < r.right && r.top < r.bottom,
                "cannot locate password"
            );
            rects.push(r);
        }
    }
    Ok(rects)
}

#[derive(Clone, Copy)]
pub enum Source {
    Window,
    Monitor,
}

pub struct Picture {
    pub jpeg: Vec<u8>,
    pub redactions: usize,
    pub width: u16,
    pub height: u16,
    pub frame_ms: f64,
    pub sample: Option<[u8; 3]>,
}

fn inside(r: RECT, x: i32, y: i32, pad: i32) -> bool {
    x >= r.left.saturating_sub(pad)
        && x < r.right.saturating_add(pad)
        && y >= r.top.saturating_sub(pad)
        && y < r.bottom.saturating_add(pad)
}

// A monitor frame can contain other apps even inside the approved rectangle.
// Refuse overlapping windows unless Windows explicitly excludes them.
fn unobstructed(root: HWND, area: RECT) -> Result<()> {
    // SAFETY: Walk borrowed top-level handles, bounding the walk in case the
    // z-order changes. All out parameters point to initialized stack values.
    unsafe {
        ensure!(
            GetForegroundWindow() == root,
            "capture target lost foreground"
        );
        let mut previous = root;
        for _ in 0..512 {
            let Ok(hwnd) = GetWindow(previous, GW_HWNDPREV) else {
                return Ok(());
            };
            previous = hwnd;
            if !IsWindowVisible(hwnd).as_bool() || IsIconic(hwnd).as_bool() {
                continue;
            }
            let mut r = RECT::default();
            GetWindowRect(hwnd, &mut r)?;
            if r.left >= area.right
                || r.top >= area.bottom
                || r.right <= area.left
                || r.bottom <= area.top
            {
                continue;
            }
            let mut affinity = 0;
            if GetWindowDisplayAffinity(hwnd, &mut affinity).is_ok()
                && affinity == WDA_EXCLUDEFROMCAPTURE.0
            {
                continue;
            }
            let mut cloaked = 0u32;
            if DwmGetWindowAttribute(
                hwnd,
                DWMWA_CLOAKED,
                (&raw mut cloaked).cast(),
                size_of_val(&cloaked) as u32,
            )
            .is_ok()
                && cloaked != 0
            {
                continue;
            }
            bail!("another window overlaps the approved area");
        }
    }
    bail!("unstable z-order")
}

pub fn capture(
    client: &Client,
    window: HWND,
    source: Source,
    sample: Option<POINT>,
) -> Result<Picture> {
    let allowed = bounds(window)?;
    let secrets = masks(client, window)?;
    let factory: IGraphicsCaptureItemInterop = factory::<GraphicsCaptureItem, _>()?;
    // SAFETY: Interop receives borrowed handles. Monitor info is sized and
    // initialized, and stays in the same physical coordinate system as UIA.
    let (item, rect): (GraphicsCaptureItem, RECT) = unsafe {
        match source {
            Source::Window => (factory.CreateForWindow(window)?, allowed),
            Source::Monitor => {
                let monitor = MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST);
                let mut info = MONITORINFO {
                    cbSize: size_of::<MONITORINFO>() as u32,
                    ..Default::default()
                };
                GetMonitorInfoW(monitor, &mut info).ok()?;
                (factory.CreateForMonitor(monitor)?, info.rcMonitor)
            }
        }
    };
    let size = item.Size()?;
    let width = u16::try_from(size.Width)?;
    let height = u16::try_from(size.Height)?;
    ensure!(
        rect.right - rect.left == size.Width
            && rect.bottom - rect.top == size.Height
            && width > 0
            && height > 0,
        "unknown capture origin or size"
    );
    if matches!(source, Source::Monitor) {
        unobstructed(window, allowed)?;
    }
    let start = Instant::now();
    let mut image = pixels(&item)?;
    let frame_ms = start.elapsed().as_secs_f64() * 1000.;
    if matches!(source, Source::Monitor) {
        unobstructed(window, allowed)?;
    }
    ensure!(
        bounds(window)? == allowed && masks(client, window)? == secrets,
        "window or password layout changed"
    );
    let mut visible = false;
    let mut color = None;
    for (i, p) in image.as_chunks_mut::<4>().0.iter_mut().enumerate() {
        let x = rect.left + (i % width as usize) as i32;
        let y = rect.top + (i / width as usize) as i32;
        if !inside(allowed, x, y, 0) || secrets.iter().any(|r| inside(*r, x, y, 6)) {
            p[..3].fill(0);
        }
        if sample == Some(POINT { x, y }) {
            color = Some([p[2], p[1], p[0]]);
        }
        visible |= p[..3].iter().any(|&v| v > 8);
    }
    ensure!(visible, "black frame (protected or unavailable)");
    let mut jpeg = Vec::new();
    jpeg_encoder::Encoder::new(&mut jpeg, 90).encode(
        &image,
        width,
        height,
        jpeg_encoder::ColorType::Bgra,
    )?;
    Ok(Picture {
        jpeg,
        redactions: secrets.len(),
        width,
        height,
        frame_ms,
        sample: color,
    })
}
