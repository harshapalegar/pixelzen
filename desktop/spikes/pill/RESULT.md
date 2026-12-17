# Phase 1 Pill Spike — Result

> Scope: `desktop/spikes/pill/**` and `.github/workflows/spike-pill.yml`.
> Date: 2026-12-16. Built and checked on macOS arm64 (no Windows/Linux linker or display server on this machine; Windows and Linux runtime checks live in `.github/workflows/spike-pill.yml`).

---

## 1. What Was Built

- **UI (`desktop/spikes/pill/src/`, plain TypeScript + CSS + Vite, no React)**
  - **Pill states**: `resting`, `peek` (on hover), `listening` (live 14-bar sky→lilac→blush waveform, `LISTEN` mode marker, live words, breathing `NotchShadow` glow), `working` (step text, history, `STEP N · M:SS` clock, round Stop button), `confirm` (title, scrollable detail, full-width `Skip` / `Allow` pills), `reply` (markdown-lite paragraphs and bullet/numbered lists, grows up to `320px` then scrolls with a bottom fade mask, hover Copy/Close controls), `notice` & `error` (compact one-line/two-line pill with optional fix chip or dismiss), and `typing` (inline composer that requests window focus only while typing).
  - **Notch outline & spring motion**: exact port of `NotchShape` (`src/notch-shape.ts`, concave top shoulders + rounded bottom corners) driven by an analytical damped spring (`src/spring.ts`) matching SwiftUI's `.spring(response:dampingFraction:)` curves (`0.46/0.80` open, `0.30/1.00` close, `0.42/0.82` resting↔peek, `0.36/0.86` phase switch). The OS window stays fixed at `560×520` logical pixels so resizing states never causes a native window resize flash.
  - **Zen mascot (`src/zen-rig.ts`, `src/zen-mascot.ts`)**: direct port of `zen-rig.swift` and `zen-mascot.swift` — same 6-lobe cloud, radial gradient (`#C9F3FF → #5CCCF9 → #7FAEF8 → #C9A3F0 → #FF72B8`), top-left specular highlight, grounded shadow, pixel-grid faces, organic blinking (`ZenBlink`), mouth amplitude stages (`closed`/`small`/`medium`/`wide`), pixel props (`zzz`, thought dots, listen bars, `?`), and all moods (`sleep`, `awake`, `listen`, `think`, `work`, `speak`, `happy`, `confused`, `error`, plus `curious` on confirm).
  - **Accessibility & reduced motion**: VT323 bundled in `public/fonts/VT323-Regular.ttf` (with `VT323-OFL.txt`), semantic `<button>` elements with `aria-label`s, `:focus-visible` rings, `aria-live` polite/assertive announcements, `Escape` / `Enter` keyboard handling, and live `prefers-reduced-motion` support.
  - **Idle invariant**: when `resting` and springs have settled, the UI cancels its `requestAnimationFrame` loop and clears all timers (`0` active rAFs, `0` active timers).
  - **`?demo` browser harness (`src/demo.ts`)**: works in any ordinary browser without Tauri, with state buttons, mood buttons, a 9-mood gallery strip, voice level slider, Claude/ChatGPT engine dot toggle, Reduced Motion toggle, Blink button, and Light/Dark wallpaper switch.
- **Tauri 2 native shell (`desktop/spikes/pill/src-tauri/`)**
  - **Windows (`src/platform/windows.rs`)**: `WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST` (removes `WS_EX_APPWINDOW`), `SetWindowDisplayAffinity(WDA_EXCLUDEFROMCAPTURE)`, Per-Monitor V2 DPI top-centre placement on the pointer's monitor (`GetCursorPos` → `MonitorFromPoint` → `GetDpiForMonitor`), event-driven `WH_MOUSE_LL` hook (0 polling timers) toggling `WS_EX_TRANSPARENT` outside the pill rect and emitting `pill:hover`, focus toggle only for `typing`, `WindowFromPoint` click-through probe, `BitBlt` state capture, and `CreateToolhelp32Snapshot` + `GetProcessTimes` + `K32GetProcessMemoryInfo` process-tree telemetry (including WebView2 children).
  - **Linux (`src/platform/linux.rs`)**: before GTK initializes, probes the Wayland registry directly (`wayland-client`) for `zwlr_layer_shell_v1`. Picks `layer-shell` (`GDK_BACKEND=wayland`) when advertised and `libgtk-layer-shell.so.0` loads (KDE Plasma 6, Hyprland, Sway), falls back to `xwayland` (`GDK_BACKEND=x11`) when Wayland lacks `zwlr_layer_shell_v1` (GNOME Wayland), or `x11` when no `WAYLAND_DISPLAY` is set. Logs the chosen backend and sets `WEBKIT_DISABLE_DMABUF_RENDERER=1` **only** when proprietary NVIDIA (`/sys/module/nvidia` or `/proc/driver/nvidia/version`) or a headless no-DRM environment (`/dev/dri/renderD*` absent) is detected, leaving Intel/AMD hardware DMA-BUF untouched. Uses `gtk_widget_input_shape_combine_region` (`XShapeCombineRegion` / `wl_surface` input region) for click-through outside the pill, `Layer::Overlay` + `exclusive_zone = -1` + `KeyboardMode::None` (`OnDemand` only for typing), `x11rb` focus/shape/capture probes on X11, `grim` capture on Sway, and `/proc` tree CPU/RSS telemetry.
  - **`--selftest` (`src/selftest.rs`)**: walks all states, checks focus preservation, runs click-through verification where possible, measures command → first painted frame of `listening` (`p50`/`p90` over 50 runs), measures 20 s idle CPU + RSS across all child processes + JS frame/timer counts, saves per-state PNGs, and writes `results.json` (recording `"not possible here (...)"` wherever the platform cannot observe something).
- **CI (`.github/workflows/spike-pill.yml`)**: three jobs — `windows` (`windows-2025`), `linux-x11` (`ubuntu-24.04` with `Xvfb` + `openbox` + `picom --backend xrender` + `xclock` focus target), and `linux-wayland-layer-shell` (`ubuntu-24.04` with headless `sway` + `WLR_BACKENDS=headless` + `WLR_RENDERER=pixman` + `grim`).

---

## 2. What Works Where — Separated by Evidence

| Area | Status | Evidence level | Details |
|---|---|---|---|
| Pill UI states & layout (all 10 states + 9 moods) | Works | **Ran and saw** | Built with `tsc --noEmit && vite build`, rendered 12 PNGs in `shots/` via headless Chromium (`chrome-headless-shell`), inspected each against the Mac Swift references (`hud.swift`, `zen-mascot.swift`, `notch-shape.swift`). |
| Zero idle animation / zero idle timers in web UI | Works | **Ran and saw** | Headless Chromium telemetry: 0 frames rendered and 0 active timers over 2.0 s at rest, and 0 frames over 1.5 s after returning from `listening` to `resting`. |
| Pure geometry & scaling unit tests (Rust) | Works | **Ran and saw** | `cargo test --lib`: 2/2 passed (`top_center_places_window_flush_at_top_center`, `pill_rect_scaling_and_hit_test`). |
| Windows Rust/Win32 backend (`x86_64-pc-windows-msvc`) | Compiles cleanly | **Compiles** (not yet run) | `cargo check --target x86_64-pc-windows-msvc`: 0 errors, 0 warnings in crate code. Runtime behaviour awaits CI (`windows-2025`) and real Windows 11 hardware. |
| Linux Rust backend (layer-shell + X11/XWayland) | API-audited against exact crates | **Read in crate sources** (not yet compiled on Linux) | Audited every `gtk 0.19`, `gdk 0.19`, `cairo-rs 0.22`, `wayland-client 0.31`, and `x11rb 0.13` signature against fetched crate sources; awaits `ubuntu-24.04` CI jobs. |
| Full-screen overlay, `WDA_EXCLUDEFROMCAPTURE`, NVIDIA, GNOME Wayland XWayland placement | Unproven locally | **Pending CI & real machines** | Cannot be observed on this Mac; see checklist in §5. |

### Visual fixes made after looking at the rendered shots
1. `typing.png`: programmatic input focus drew a rectangular blue outline inside the rounded composer pill. Moved focus styling to `.composer-row:focus-within` so the sky border hugs the rounded pill cleanly.
2. `moods.png`: at 1× DPR (`60px` canvas), `0.08` sprite cell overlap left faint hairlines between white sclera pixels. Increased overlap to `0.28` design units so pixel eyes are solid at 1× scaling too.
3. `moods.png`: changed frozen snapshot timestamp from `2.4` to `1.4` so `sleep`'s floating `Z` and `think`'s 3 ascending lilac dots are clearly visible in static captures.
4. `demo-light.png`: synced initial active preset highlight from `?state=` and tightened `.demo-btn` padding so all 10 state buttons sit cleanly on one row.

### Engineering findings discovered during the spike
1. **`gtk-layer-shell` Rust crate conflict with current Tauri 2**: `gtk-layer-shell = "0.8.2"` on crates.io is marked unmaintained and depends on `gtk 0.18` / `gdk-sys 0.18`. Current `tauri 2.13.1` upgraded to `gtk 0.19` / `gdk-sys 0.19`, causing a native `links = "gdk-3"` Cargo conflict (and letting Cargo resolve down to `tauri 2.11.6` hits an upstream `Error::UnexpectedMenuKind` compile bug inside `tauri 2.11.6`). Replacing the crate with ~90 lines of runtime `libc::dlopen("libgtk-layer-shell.so.0")` FFI resolves the version conflict **and** prevents startup linker crashes on X11/GNOME machines that don't have `libgtk-layer-shell` installed.
2. **`tao 0.38` Linux focus trap**: setting `"focus": false` alone in `tauri.conf.json` leaves `focusable: true`, which makes `tao` attach a `connect_draw` handler that re-enables `accept_focus(true)` after the first frame. Setting both `"focus": false` and `"focusable": false` in `tauri.conf.json` prevents this.
3. **Cross-checking Windows Tauri crates from macOS**: `tauri-build` panics inside `tauri-winres` (`NotAttempted("llvm-rc")`) after emitting all Cargo metadata when cross-checking from Unix without `llvm-rc`. Guarding only the `!cfg!(windows) && target.contains("windows")` path in `build.rs` allows `cargo check --target x86_64-pc-windows-msvc` on macOS while keeping strict resource embedding on real Windows builds.

---

## 3. Numbers

### Measured locally (macOS arm64, headless Chromium & Bun/Cargo)

| Metric | Measured value | Notes |
|---|---|---|
| UI JS bundle (`vite build`) | 47.53 KB raw / **15.26 KB gzip** | Plain TS + `@tauri-apps/api`, no React |
| UI CSS bundle | 11.56 KB raw / **3.05 KB gzip** | Includes VT323 `@font-face` + `?demo` dock |
| UI HTML | 0.40 KB raw / **0.27 KB gzip** | |
| Demo shots (`shots/*.png`, 12 files) | 31.9 KB – 126.8 KB each (~602 KB total) | `resting`, `peek`, `listening`, `working`, `confirm`, `reply`, `reply-scroll`, `notice`, `error`, `typing`, `moods`, `demo-light` |
| Web UI idle frames over 2.0 s (`resting`) | **0 frames**, `active_raf: false`, `active_timers: 0` | Ran and saw in headless Chromium |
| Web UI idle frames over 1.5 s after `listening → resting` | **0 frames**, `active_raf: false`, `active_timers: 0` | Confirms spring loop stops cleanly |
| `cargo check --target x86_64-pc-windows-msvc` | **0 errors, 0 code warnings** (2.28 s incremental) | Win32 backend type-checked cleanly |
| `cargo test --lib` | **2 passed, 0 failed** | Pure geometry & hit-test tests |

### Pending CI (`.github/workflows/spike-pill.yml`)

The numbers below require running the workflow on `windows-2025` and `ubuntu-24.04` (not fabricated here):

| Metric | Target (`CROSS-PLATFORM-PLAN.md §8`) | Windows 2025 CI | Ubuntu 24.04 X11 CI | Ubuntu 24.04 Sway Layer-Shell CI |
|---|---|---|---|---|
| Release binary size | small | _pending CI_ | _pending CI_ | _pending CI_ |
| Command → `listening` painted (`p50` / `p90`, 50 runs) | ≤ 150 ms Win / ≤ 200 ms Linux (p90) | _pending CI_ | _pending CI_ | _pending CI_ |
| Focused window unchanged | pass | _pending CI_ | _pending CI_ | _pending CI_ (`pill_is_active` only; Wayland hides foreign focus) |
| Click-through outside pill | pass | _pending CI_ (`WindowFromPoint`) | _pending CI_ (`XShapeGetRectangles`) | _not possible in client_ (applied via `wl_surface` input region) |
| 20 s idle CPU (all processes) | ≤ 0.5% | _pending CI_ | _pending CI_ | _pending CI_ |
| 20 s idle RSS (all processes) | — | _pending CI_ | _pending CI_ | _pending CI_ |

---

## 4. What Only a Real Machine Can Show (Checklist)

CI runners use virtual displays without GPUs, real multi-monitor scaling, or desktop-shell compositors like Mutter and KWin. Before locking in the Phase 2+ UI framework, run the built binary on real machines and verify:

### Windows 11 (real hardware)
- [ ] **Over full-screen apps**: pill appears cleanly over YouTube/Edge fullscreen, VS Code fullscreen, and borderless-fullscreen games without dropping the app out of fullscreen or flashing.
- [ ] **Screen capture exclusion**: `WDA_EXCLUDEFROMCAPTURE` hides the pill in Snipping Tool, OBS, Teams/Zoom screen share, and `Windows.Graphics.Capture` while staying visible on screen.
- [ ] **Click-through feel**: clicking tabs, window buttons, and text right underneath the transparent 560×520 canvas goes straight to the underlying app; hovering the resting pill smoothly wakes `peek`; clicking Stop / Skip / Allow responds on the first click without activating the pill.
- [ ] **Typing focus handoff**: clicking to type takes keyboard focus cleanly; pressing `Esc` or sending returns non-activating behaviour so the next mouse click stays in the user's app.
- [ ] **Multi-monitor + mixed DPI**: laptop (150%) + external display (100% or 200%) — pill sits flush at exact top-centre on the pointer's monitor and follows monitor plug/unplug and scaling changes.
- [ ] **Real idle cost**: Task Manager / `--selftest` shows ≤ 0.5% CPU and acceptable WebView2 memory over 20 s while resting.

### Linux (real hardware)
- [ ] **KDE Plasma 6 (Wayland)**: startup log reports `backend=layer-shell`; pill sits flush at `y = 0` over top panels and fullscreen apps; clicks outside the pill pass through; focus is never stolen except in `typing`.
- [ ] **Hyprland / Sway**: same `layer-shell` checks at 1× and fractional scaling (`1.25×` / `1.5×`).
- [ ] **GNOME Wayland (Ubuntu LTS / Fedora)**: startup log reports `backend=xwayland (GDK_BACKEND=x11)`. **Make-or-break check**: confirm whether Mutter allows the XWayland `Utility` window at `y = 0` over the GNOME top bar and fullscreen apps, or clamps it below the top bar. If Mutter clamps/blocks it, GNOME Wayland will need either a tiny GNOME Shell extension or a shortcut-opened window (`CROSS-PLATFORM-PLAN.md §10`).
- [ ] **NVIDIA proprietary driver (Wayland & X11)**: confirm startup log shows `WEBKIT_DISABLE_DMABUF_RENDERER=1 (NVIDIA proprietary driver detected)` and the transparent pill renders with no GBM crash, black box, or corruption.
- [ ] **Intel / AMD GPU**: confirm `WEBKIT_DISABLE_DMABUF_RENDERER` is **not** set and spring animations stay smooth at 60 fps.
- [ ] **Multi-monitor on Wayland**: verify behaviour with 2+ monitors (note: Wayland does not let an unhovered client query global pointer coordinates, so moving the pill to the monitor holding the pointer before hover is a known Wayland protocol limit).

---

## 5. Verdict

### Tauri on Windows: **YES** (provisional, pending CI numbers and real Windows 11 full-screen check)
- **Why**: WebView2 ships with Windows 11, keeping the installer small while giving Chromium-grade Canvas2D/SVG/font fidelity that matches the Mac closely (`15 KB` gzipped UI, `0` idle JS frames/timers). Win32 exposes every primitive the pill needs (`WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST`, `WDA_EXCLUDEFROMCAPTURE`, Per-Monitor V2 DPI, and event-driven `WH_MOUSE_LL` click-through without clipping shadows or polling).
- **What could still flip this to NO**: CI or real Windows 11 testing showing WebView2 idle CPU > 0.5%, `listening` p90 latency > 150 ms, or unacceptable visual flicker / z-order fighting over DirectX borderless fullscreen apps.

### Tauri on Linux: **CONDITIONAL YES** (keep Electron fallback on the table until CI + GNOME Wayland + NVIDIA hardware checks finish)
- **Why**: On KDE Plasma 6, Sway, Hyprland, and X11, Tauri 2 + WebKitGTK + direct `dlopen("libgtk-layer-shell.so.0")` gives a clean native `Overlay` surface with per-region click-through (`wl_surface` input region / `XShapeCombineRegion`), zero idle JS work, and a much smaller footprint than Electron.
- **Why conditional**: Three Linux-specific risks cannot be proven on this Mac and directly affect the Linux ship bar:
  1. **GNOME Wayland has no `zwlr_layer_shell_v1`**: XWayland (`GDK_BACKEND=x11`) is our fallback, and Mutter may clamp XWayland windows below the top bar or behind fullscreen Wayland apps. (Note: Electron has the exact same Wayland protocol restriction on GNOME — switching to Electron would NOT solve GNOME layer-shell, only a GNOME Shell extension or window-mode fallback would.)
  2. **WebKitGTK graphics reliability on NVIDIA**: our targeted `WEBKIT_DISABLE_DMABUF_RENDERER=1` check avoids slowing down Intel/AMD users, but WebKitGTK transparency + DMA-BUF regressions on NVIDIA must pass on real NVIDIA hardware. If WebKitGTK proves unstable across Linux GPUs or misses the 200 ms p90 / 0.5% idle CPU targets in CI, Electron remains the documented fallback for the Linux UI while keeping the Rust core (`CROSS-PLATFORM-PLAN.md §3`).
  3. **Unmaintained `gtk-layer-shell` Rust bindings**: resolved cleanly here with direct `dlopen` FFI (~90 lines), which is simple to own long-term as long as Tauri stays on GTK3 (and easy to port to `libgtk4-layer-shell` if Tauri moves to GTK4).

---

## 6. Found in review and fixed (not yet run on Windows or Linux)

1. **Windows could lock up.** The mouse hook changed the window's style while holding the geometry lock. That call waits for the main thread, which could be waiting for the same lock. The hook now only compares numbers; the main thread makes the change.
2. **Clicks may not have passed through.** Windows passes clicks to another app only when the window is layered as well as transparent. Both are now set together, as `tao` does.
3. **The empty area could keep blocking clicks after typing.** It is now released as soon as typing ends, and the keyboard goes back to the app that had it.
4. **The click-through check could pass wrongly.** WebView2's child windows belong to another process, so the check now compares the top-level window.
5. **CI stayed green when a check failed.** The self-test now exits 3 if the pill takes focus, blocks clicks, misses a paint or keeps drawing at rest. Speed and idle cost are recorded only, as a shared virtual machine can't judge them.
6. **Cards had an empty strip at the bottom.** They were measured before VT323 loaded. They are measured again once it has.

Still to do before this goes into the app: follow display and scaling changes on Windows while running (the position is set only at start), and set a content security policy (`csp` is `null` here).
