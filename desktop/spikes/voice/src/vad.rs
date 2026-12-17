//! Voice activity detection (Silero VAD) on 16 kHz chunks and end-of-speech rules.
//!
//! Mirrors the Mac's `src/swift/audio/voice-activity.swift`:
//! - 16 kHz mono float chunks fed to Silero VAD (`silero_vad.onnx`, MIT) via `sherpa-onnx`
//! - RMS quiet gate (`QUIET_GATE = 0.0025`, `QUIET_GRACE = 3`) to avoid burning CPU in silence
//! - Punctuation-aware `EndOfSpeech` rules so hands-free turns wait longer when a user pauses
//!   mid-thought ("and...", "um...", trailing comma, or unpunctuated open words).

use std::path::Path;
use std::time::Duration;

use sherpa_onnx::{SileroVadModelConfig, VadModelConfig, VoiceActivityDetector};

use crate::error::{Result, VoiceError};

/// Standard Silero VAD window at 16 kHz (512 samples = 32 ms).
pub const SILERO_WINDOW_SAMPLES: usize = 512;
pub const VAD_SAMPLE_RATE: i32 = 16_000;

/// About -52 dBFS. Quiet rooms stay below this; nearby speech is well above it.
pub const QUIET_GATE: f32 = 0.0025;
/// Consecutive quiet windows still forwarded to Silero so soft syllables and end-of-speech
/// transitions aren't cut off prematurely.
pub const QUIET_GRACE: usize = 3;

/// Configuration for [`SileroVad`].
#[derive(Debug, Clone)]
pub struct VadConfig {
    pub threshold: f32,
    pub min_silence_duration: f32,
    pub min_speech_duration: f32,
    pub max_speech_duration: f32,
    pub window_size: i32,
    pub num_threads: i32,
    /// When true, sustained digital/room quiet skips running Silero inference.
    pub skip_quiet: bool,
}

impl Default for VadConfig {
    fn default() -> Self {
        Self {
            threshold: 0.5,
            min_silence_duration: 0.5,
            min_speech_duration: 0.25,
            max_speech_duration: 30.0,
            window_size: SILERO_WINDOW_SAMPLES as i32,
            num_threads: 1,
            skip_quiet: false,
        }
    }
}

/// Output from feeding a chunk of 16 kHz audio into [`SileroVad`].
#[derive(Debug, Clone)]
pub struct VadChunkEvent {
    /// True while speech is currently active.
    pub is_speech: bool,
    /// RMS loudness of the chunk in `[0, 1]`.
    pub rms: f32,
    /// Any completed speech segments that ended on silence during this chunk.
    pub finished_segments: Vec<SpeechSegmentSamples>,
    /// True if silence after speech just triggered end-of-speech on this chunk.
    pub ended_speech: bool,
    /// Number of 512-sample windows skipped by the quiet gate on this chunk.
    pub quiet_windows_skipped: usize,
}

#[derive(Debug, Clone)]
pub struct SpeechSegmentSamples {
    pub start_sample: i64,
    pub samples: Vec<f32>,
}

/// Root-mean-square loudness of a slice of f32 samples.
pub fn rms(samples: &[f32]) -> f32 {
    if samples.is_empty() {
        return 0.0;
    }
    let sum: f32 = samples.iter().map(|&s| s * s).sum();
    (sum / samples.len() as f32).sqrt()
}

/// Streaming Silero VAD wrapper over `sherpa-onnx`.
pub struct SileroVad {
    detector: VoiceActivityDetector,
    config: VadConfig,
    pending: Vec<f32>,
    quiet_run: usize,
    was_speech: bool,
    has_heard_speech: bool,
    speech_windows: usize,
    silence_windows_since_speech: usize,
    total_windows: usize,
}

impl SileroVad {
    /// Load `silero_vad.onnx` from disk.
    pub fn load(model_path: &Path, config: VadConfig) -> Result<Self> {
        if !model_path.is_file() {
            return Err(VoiceError::Model {
                path: model_path.to_path_buf(),
                reason: "Silero VAD model file not found".into(),
            });
        }
        let vad_cfg = VadModelConfig {
            silero_vad: SileroVadModelConfig {
                model: Some(model_path.to_string_lossy().into_owned()),
                threshold: config.threshold,
                min_silence_duration: config.min_silence_duration,
                min_speech_duration: config.min_speech_duration,
                window_size: config.window_size,
                max_speech_duration: config.max_speech_duration,
            },
            sample_rate: VAD_SAMPLE_RATE,
            num_threads: config.num_threads,
            provider: Some("cpu".into()),
            debug: false,
            ..Default::default()
        };
        let detector = VoiceActivityDetector::create(&vad_cfg, 60.0).ok_or_else(|| {
            VoiceError::Vad(format!(
                "failed to create Silero VAD from {}",
                model_path.display()
            ))
        })?;
        Ok(Self {
            detector,
            config,
            pending: Vec::with_capacity(SILERO_WINDOW_SAMPLES * 4),
            quiet_run: 0,
            was_speech: false,
            has_heard_speech: false,
            speech_windows: 0,
            silence_windows_since_speech: 0,
            total_windows: 0,
        })
    }

    /// Feed arbitrary-length 16 kHz mono f32 audio chunks and return speech/end-of-speech state.
    pub fn accept_chunk(&mut self, samples_16k: &[f32]) -> VadChunkEvent {
        let chunk_rms = rms(samples_16k);
        self.pending.extend_from_slice(samples_16k);

        let win = self.config.window_size as usize;
        let mut finished_segments = Vec::new();
        let mut quiet_skipped = 0usize;
        let mut ended_speech = false;

        while self.pending.len() >= win {
            let frame: Vec<f32> = self.pending.drain(..win).collect();
            self.total_windows += 1;

            let frame_rms = rms(&frame);
            if frame_rms < QUIET_GATE {
                self.quiet_run += 1;
            } else {
                self.quiet_run = 0;
            }

            let is_speech = if self.config.skip_quiet && self.quiet_run > QUIET_GRACE {
                quiet_skipped += 1;
                false
            } else {
                self.detector.accept_waveform(&frame);
                self.detector.detected()
            };

            if is_speech {
                self.has_heard_speech = true;
                self.speech_windows += 1;
                self.silence_windows_since_speech = 0;
            } else if self.has_heard_speech {
                self.silence_windows_since_speech += 1;
            }

            if self.was_speech && !is_speech {
                ended_speech = true;
            }
            self.was_speech = is_speech;

            while !self.detector.is_empty() {
                if let Some(seg) = self.detector.front() {
                    finished_segments.push(SpeechSegmentSamples {
                        start_sample: seg.start(),
                        samples: seg.samples().to_vec(),
                    });
                }
                self.detector.pop();
            }
        }

        VadChunkEvent {
            is_speech: self.was_speech,
            rms: chunk_rms,
            finished_segments,
            ended_speech,
            quiet_windows_skipped: quiet_skipped,
        }
    }

    /// Flush any remaining buffered speech at end-of-stream.
    pub fn flush(&mut self) -> Vec<SpeechSegmentSamples> {
        if !self.pending.is_empty() {
            let win = self.config.window_size as usize;
            let mut pad = std::mem::take(&mut self.pending);
            pad.resize(win, 0.0);
            self.detector.accept_waveform(&pad);
        }
        self.detector.flush();
        let mut segments = Vec::new();
        while !self.detector.is_empty() {
            if let Some(seg) = self.detector.front() {
                segments.push(SpeechSegmentSamples {
                    start_sample: seg.start(),
                    samples: seg.samples().to_vec(),
                });
            }
            self.detector.pop();
        }
        segments
    }

    pub fn reset(&mut self) {
        self.detector.reset();
        self.pending.clear();
        self.quiet_run = 0;
        self.was_speech = false;
        self.has_heard_speech = false;
        self.speech_windows = 0;
        self.silence_windows_since_speech = 0;
        self.total_windows = 0;
    }

    pub fn has_heard_speech(&self) -> bool {
        self.has_heard_speech
    }

    pub fn speech_duration(&self) -> Duration {
        let secs =
            (self.speech_windows * self.config.window_size as usize) as f64 / VAD_SAMPLE_RATE as f64;
        Duration::from_secs_f64(secs)
    }

    pub fn silence_since_speech(&self) -> Duration {
        let secs = (self.silence_windows_since_speech * self.config.window_size as usize) as f64
            / VAD_SAMPLE_RATE as f64;
        Duration::from_secs_f64(secs)
    }
}

/// Pure, model-free end-of-speech rules ported from `src/swift/audio/voice-activity.swift`.
///
/// Decides how long a silence pause must last before ending a hands-free turn:
/// - Finished sentence (`.`, `?`, `!`): uses `base`.
/// - Unfinished sentence (Parakeet output with no terminal punctuation): longer pause.
/// - Mid-thought trailing words ("and", "um", comma, ellipsis, stranded prepositions): longest pause.
pub struct EndOfSpeech;

impl EndOfSpeech {
    pub const MID_THOUGHT_PAUSE_SECS: f64 = 2.4;
    pub const UNFINISHED_PAUSE_SECS: f64 = 1.6;

    const TRAILING_WORDS: &'static [&'static str] = &[
        "and", "but", "or", "because", "uh", "uhh", "um", "umm", "uhm", "er", "erm", "ah", "hmm",
        "hm", "the", "a", "an", "if", "my", "your",
    ];

    const STRANDED_WORDS: &'static [&'static str] = &[
        "so", "to", "of", "with", "for", "like", "then", "is", "are", "in", "on", "at", "about",
    ];

    const OPEN_WORDS: &'static [&'static str] = &[
        "can", "could", "would", "should", "will", "must", "i", "we", "they", "what", "which",
        "where", "when", "who", "how", "why", "that's", "it's", "i'm", "you're", "we're",
        "they're", "from", "into", "by", "as", "than", "also", "just",
    ];

    /// Last word of `transcript` (lowercased, curly apostrophe normalized).
    pub fn last_word(transcript: &str) -> String {
        transcript
            .to_lowercase()
            .replace('\u{2019}', "'")
            .split(|c: char| !c.is_alphabetic() && c != '\'')
            .rfind(|s| !s.is_empty())
            .unwrap_or("")
            .to_string()
    }

    /// True if `transcript` ends with `.`, `?`, or `!` (excluding `...`).
    pub fn ends_sentence(transcript: &str) -> bool {
        let trimmed = transcript.trim();
        if trimmed.ends_with("...") {
            return false;
        }
        matches!(trimmed.chars().last(), Some('.' | '?' | '!'))
    }

    /// True if the speaker appears to have paused mid-thought.
    pub fn is_mid_thought(transcript: &str, is_punctuated: bool) -> bool {
        let trimmed = transcript.trim();
        let last = Self::last_word(trimmed);
        if trimmed.ends_with(',')
            || trimmed.ends_with('\u{2026}')
            || trimmed.ends_with("...")
            || Self::TRAILING_WORDS.contains(&last.as_str())
        {
            return true;
        }
        if Self::STRANDED_WORDS.contains(&last.as_str()) {
            return !(is_punctuated && (trimmed.ends_with('?') || trimmed.ends_with('!')));
        }
        false
    }

    /// Silence pause required to end the turn for `transcript`.
    pub fn pause_secs(transcript: &str, base_secs: f64, is_punctuated: bool) -> f64 {
        let last = Self::last_word(transcript);
        if Self::is_mid_thought(transcript, is_punctuated)
            || (is_punctuated
                && !Self::ends_sentence(transcript)
                && Self::OPEN_WORDS.contains(&last.as_str()))
        {
            return (base_secs * 2.0).max(Self::MID_THOUGHT_PAUSE_SECS);
        }
        if is_punctuated && !Self::ends_sentence(transcript) {
            return (base_secs * 1.5).max(Self::UNFINISHED_PAUSE_SECS);
        }
        base_secs
    }

    /// True when speech was heard and silence has lasted at least the required pause.
    pub fn is_done(
        has_heard_speech: bool,
        silence_secs: f64,
        transcript: &str,
        base_secs: f64,
        is_punctuated: bool,
    ) -> bool {
        has_heard_speech && silence_secs >= Self::pause_secs(transcript, base_secs, is_punctuated)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn complete_sentence_uses_base_pause() {
        assert_eq!(EndOfSpeech::pause_secs("Open the calendar.", 0.8, true), 0.8);
        assert_eq!(
            EndOfSpeech::pause_secs("What can you help me with?", 0.8, true),
            0.8
        );
    }

    #[test]
    fn mid_thought_waits_longer() {
        assert_eq!(
            EndOfSpeech::pause_secs("Book a table for", 0.8, true),
            EndOfSpeech::MID_THOUGHT_PAUSE_SECS
        );
        assert_eq!(
            EndOfSpeech::pause_secs("Open Chrome and", 0.8, true),
            EndOfSpeech::MID_THOUGHT_PAUSE_SECS
        );
        assert_eq!(
            EndOfSpeech::pause_secs("Well, um...", 0.8, true),
            EndOfSpeech::MID_THOUGHT_PAUSE_SECS
        );
    }

    #[test]
    fn unfinished_parakeet_sentence_uses_unfinished_pause() {
        assert_eq!(
            EndOfSpeech::pause_secs("Open my last Downloads PDF", 0.8, true),
            EndOfSpeech::UNFINISHED_PAUSE_SECS
        );
    }

    #[test]
    fn is_done_requires_speech_and_sufficient_silence() {
        assert!(!EndOfSpeech::is_done(false, 5.0, "Done.", 0.8, true));
        assert!(!EndOfSpeech::is_done(true, 0.5, "Done.", 0.8, true));
        assert!(EndOfSpeech::is_done(true, 0.85, "Done.", 0.8, true));
        assert!(!EndOfSpeech::is_done(true, 1.0, "Open Chrome and", 0.8, true));
        assert!(EndOfSpeech::is_done(true, 2.5, "Open Chrome and", 0.8, true));
    }

    #[test]
    fn rms_of_silence_and_unit_tone() {
        assert_eq!(rms(&[]), 0.0);
        assert_eq!(rms(&[0.0; 512]), 0.0);
        assert!((rms(&[0.5; 512]) - 0.5).abs() < 1e-6);
    }
}
