//! Linux control experiments. See RESULT.md for the scope of each measurement.
#[cfg(target_os = "linux")]
pub mod accessibility;
#[cfg(any(target_os = "linux", test))]
pub mod audio;
#[cfg(target_os = "linux")]
pub mod brain;
#[cfg(target_os = "linux")]
pub mod capture;
#[cfg(target_os = "linux")]
pub mod input;
pub mod privacy;
#[cfg(target_os = "linux")]
pub mod runner;
#[cfg(target_os = "linux")]
pub mod shortcuts;
pub mod takeover;

pub const SAMPLE: &str = "aé नमस्ते 日本語 🦀";
pub type Finding = anyhow::Result<serde_json::Value>;

#[derive(Debug)]
pub struct Unavailable(pub String);
impl std::fmt::Display for Unavailable {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}
impl std::error::Error for Unavailable {}
pub fn unavailable(reason: impl ToString) -> anyhow::Error {
    Unavailable(reason.to_string()).into()
}
