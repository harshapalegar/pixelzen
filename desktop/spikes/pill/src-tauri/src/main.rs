#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use pixelzen_pill_spike::config::SelftestArgs;
use pixelzen_pill_spike::platform::prepare_startup_env;

fn main() {
    // Must run BEFORE Tauri/GTK initializes so Linux can select GDK_BACKEND (layer-shell vs XWayland)
    // and set WEBKIT_DISABLE_DMABUF_RENDERER=1 only on NVIDIA or no-DRM headless environments.
    let startup = prepare_startup_env();
    let selftest_args = SelftestArgs::from_env();
    pixelzen_pill_spike::run(startup, selftest_args);
}
