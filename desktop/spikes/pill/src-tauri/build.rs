fn main() {
    let target = std::env::var("TARGET").unwrap_or_default();
    let cross_checking_windows_from_unix = !cfg!(windows) && target.contains("windows");

    if cross_checking_windows_from_unix {
        // tauri-build emits all cfg/env/permission metadata before invoking tauri-winres.
        // On a Unix host without llvm-rc (e.g. macOS running `cargo check --target x86_64-pc-windows-msvc`),
        // tauri-winres panics with NotAttempted("llvm-rc") after metadata generation is complete.
        if let Err(err) = std::panic::catch_unwind(tauri_build::build) {
            println!(
                "cargo:warning=skipped Windows resource embedding during Unix cross-check (llvm-rc unavailable): {err:?}"
            );
        }
    } else {
        tauri_build::build();
    }
}
