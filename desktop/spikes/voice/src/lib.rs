//! On-device voice pipeline for PixelZen on Windows and Linux.
//!
//! Designed to move directly into `desktop/crates/zen-voice`:
//! - [`models`]: resumable model downloads, SHA-256 verification, and safe unpacking.
//! - [`resampler`]: streaming and batch sample-rate conversion backed by `rubato`.
//! - [`audio`]: microphone capture and playback behind a testable trait (`cpal` + file fake).
//! - [`vad`]: Silero VAD on 16 kHz chunks and punctuation-aware end-of-speech rules.
//! - [`stt`]: NVIDIA Parakeet TDT 0.6B v3 int8 via `sherpa-onnx` plus live-words scheduling.
//! - [`tts`]: Kokoro-82M sentence-by-sentence synthesis with `af_heart` (Zen's voice).
//! - [`wer`]: normalized word error rate for accuracy evaluation.

pub mod audio;
pub mod error;
pub mod models;
pub mod resampler;
pub mod stt;
pub mod tts;
pub mod vad;
pub mod wer;

pub use error::{Result, VoiceError};
