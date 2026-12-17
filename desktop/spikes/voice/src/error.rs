use std::path::PathBuf;
use thiserror::Error;

#[derive(Debug, Error)]
pub enum VoiceError {
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),

    #[error("HTTP download failed for {url}: {reason}")]
    Download { url: String, reason: String },

    #[error("SHA-256 mismatch for {file}: expected {expected}, got {actual}")]
    HashMismatch {
        file: String,
        expected: String,
        actual: String,
    },

    #[error("unsafe archive entry in {archive}: {entry} ({reason})")]
    UnsafeArchiveEntry {
        archive: String,
        entry: String,
        reason: String,
    },

    #[error("archive error: {0}")]
    Archive(String),

    #[error("model missing or invalid at {path}: {reason}")]
    Model { path: PathBuf, reason: String },

    #[error("speech-to-text error: {0}")]
    Stt(String),

    #[error("text-to-speech error: {0}")]
    Tts(String),

    #[error("voice activity detection error: {0}")]
    Vad(String),

    #[error("audio error: {0}")]
    Audio(String),

    #[error("resampler error: {0}")]
    Resample(String),
}

pub type Result<T> = std::result::Result<T, VoiceError>;
