pub mod config;
pub mod platform;
pub mod selftest;

use std::sync::Arc;
use tauri::{Manager, State, WebviewWindow};

use crate::config::{IdleTelemetry, PillRect, SelftestArgs};
use crate::platform::{PlatformHandle, StartupReport};
use crate::selftest::{spawn_selftest, SelftestSync};

struct AppState {
    platform: Arc<PlatformHandle>,
    sync: Arc<SelftestSync>,
}

/// `painted`: whether the page saw two animation frames first. A window the system doesn't paint (hidden, occluded,
/// a runner without a desktop) still says it's ready after a second, so the selftest reports why instead of waiting.
#[tauri::command]
fn pill_ready(state: State<'_, AppState>, painted: Option<bool>) {
    eprintln!("[pill] page ready, painted={painted:?}");
    state.sync.mark_ready();
}

/// Errors from the page, which otherwise go nowhere in a release build.
#[tauri::command]
fn pill_log(message: String) {
    eprintln!("[pill page] {message}");
}

#[tauri::command]
fn set_pill_bounds(window: WebviewWindow, state: State<'_, AppState>, bounds: PillRect) {
    state.sync.update_bounds(bounds);
    state.platform.update_pill_bounds(&window, bounds);
}

#[tauri::command]
fn set_pill_focusable(window: WebviewWindow, state: State<'_, AppState>, focusable: bool) {
    state.platform.set_focusable(&window, focusable);
}

#[tauri::command]
fn pill_action(action: String, payload: Option<String>) {
    eprintln!("[pill] action={action} payload={payload:?}");
}

#[tauri::command]
fn selftest_painted(state: State<'_, AppState>, seq: u64) {
    state.sync.mark_painted(seq);
}

#[tauri::command]
fn selftest_idle_report(state: State<'_, AppState>, seq: u64, telemetry: IdleTelemetry) {
    state.sync.record_idle(seq, telemetry);
}

pub fn run(startup: StartupReport, selftest_args: SelftestArgs) {
    let sync = Arc::new(SelftestSync::new());

    tauri::Builder::default()
        .setup(move |app| {
            let window = app
                .get_webview_window("pill")
                .ok_or_else(|| "pill webview window not found".to_string())?;

            let (platform, window_setup) = PlatformHandle::attach(&window, &startup)?;
            let platform = Arc::new(platform);
            platform.reposition_to_pointer_monitor(&window);

            app.manage(AppState {
                platform: platform.clone(),
                sync: sync.clone(),
            });

            if selftest_args.enabled {
                spawn_selftest(
                    app.handle().clone(),
                    window,
                    platform,
                    sync,
                    startup,
                    window_setup,
                    selftest_args,
                );
            }

            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            pill_ready,
            pill_log,
            set_pill_bounds,
            set_pill_focusable,
            pill_action,
            selftest_painted,
            selftest_idle_report,
        ])
        .run(tauri::generate_context!())
        .expect("error while running pixelzen pill spike");
}
