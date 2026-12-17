#[cfg(target_os = "linux")]
#[tokio::main(flavor = "current_thread")]
async fn main() -> anyhow::Result<()> {
    linux_control::runner::run().await
}

#[cfg(not(target_os = "linux"))]
fn main() {
    eprintln!("The desktop probes require Linux.");
    std::process::exit(2);
}
