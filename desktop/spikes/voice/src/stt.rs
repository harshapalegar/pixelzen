//! Speech-to-text (Parakeet TDT 0.6B v3 int8 via `sherpa-onnx`) and live-words scheduling.
//!
//! Parakeet TDT is an offline transducer: it transcribes a complete buffer at once rather than
//! carrying streaming encoder state across frames. To show live words while the user speaks,
//! [`LiveReads`] mirrors the Mac's `src/swift/speech-to-text/providers/parakeet-speech-to-text.swift`:
//! re-transcribe the active stretch every `interval_secs`, and once the stretch exceeds
//! `stretch_secs`, cut at the quietest 0.3 s pause between words, commit the prefix once, and
//! keep re-transcribing only the tail.

use std::path::Path;
use std::time::{Duration, Instant};

use serde::Serialize;
use sherpa_onnx::{
    OfflineModelConfig, OfflineRecognizer, OfflineRecognizerConfig, OfflineTransducerModelConfig,
};

use crate::error::{Result, VoiceError};
use crate::vad::{rms, QUIET_GATE};

pub const STT_SAMPLE_RATE: i32 = 16_000;

/// Parakeet needs at least ~300–400 ms of 16 kHz audio; pad shorter utterances ("yes", "no")
/// with silence so they never fail (matches Mac's `ParakeetEngine.minimumSamples`).
pub const MINIMUM_SAMPLES: usize = 16_000 * 2 / 5;

/// Output of one Parakeet transcription call.
#[derive(Debug, Clone, Serialize)]
pub struct TranscriptResult {
    pub text: String,
    pub tokens: Vec<String>,
    pub timestamps: Vec<f32>,
    pub inference_ms: f64,
}

/// Offline Parakeet TDT 0.6B v3 int8 recognizer backed by `sherpa-onnx`.
pub struct ParakeetStt {
    recognizer: OfflineRecognizer,
    num_threads: i32,
}

impl ParakeetStt {
    /// Load `encoder.int8.onnx`, `decoder.int8.onnx`, `joiner.int8.onnx`, and `tokens.txt`
    /// from `model_dir`.
    pub fn load(model_dir: &Path, num_threads: i32) -> Result<Self> {
        let encoder = model_dir.join("encoder.int8.onnx");
        let decoder = model_dir.join("decoder.int8.onnx");
        let joiner = model_dir.join("joiner.int8.onnx");
        let tokens = model_dir.join("tokens.txt");

        for p in [&encoder, &decoder, &joiner, &tokens] {
            if !p.is_file() {
                return Err(VoiceError::Model {
                    path: p.clone(),
                    reason: "required Parakeet v3 int8 file missing".into(),
                });
            }
        }

        let threads = num_threads.max(1);
        let config = OfflineRecognizerConfig {
            model_config: OfflineModelConfig {
                transducer: OfflineTransducerModelConfig {
                    encoder: Some(encoder.to_string_lossy().into_owned()),
                    decoder: Some(decoder.to_string_lossy().into_owned()),
                    joiner: Some(joiner.to_string_lossy().into_owned()),
                },
                tokens: Some(tokens.to_string_lossy().into_owned()),
                num_threads: threads,
                provider: Some("cpu".into()),
                model_type: Some("nemo_transducer".into()),
                debug: false,
                ..Default::default()
            },
            decoding_method: Some("greedy_search".into()),
            ..Default::default()
        };

        let recognizer = OfflineRecognizer::create(&config).ok_or_else(|| {
            VoiceError::Stt(format!(
                "sherpa-onnx failed to initialize Parakeet recognizer from {}",
                model_dir.display()
            ))
        })?;

        Ok(Self {
            recognizer,
            num_threads: threads,
        })
    }

    pub fn num_threads(&self) -> i32 {
        self.num_threads
    }

    /// Transcribe 16 kHz mono f32 audio in `[-1.0, 1.0]`.
    pub fn transcribe(&self, samples_16k: &[f32]) -> Result<TranscriptResult> {
        let padded = pad_if_short(samples_16k);
        let started = Instant::now();
        let stream = self.recognizer.create_stream();
        stream.accept_waveform(STT_SAMPLE_RATE, &padded);
        self.recognizer.decode(&stream);
        let elapsed_ms = started.elapsed().as_secs_f64() * 1000.0;

        let res = stream
            .get_result()
            .ok_or_else(|| VoiceError::Stt("Parakeet stream returned no result".into()))?;

        Ok(TranscriptResult {
            text: res.text.trim().to_string(),
            tokens: res.tokens,
            timestamps: res.timestamps.unwrap_or_default(),
            inference_ms: elapsed_ms,
        })
    }
}

/// Pad short audio clips to [`MINIMUM_SAMPLES`] with trailing silence.
pub fn pad_if_short(samples: &[f32]) -> Vec<f32> {
    if samples.len() >= MINIMUM_SAMPLES {
        samples.to_vec()
    } else {
        let mut out = Vec::with_capacity(MINIMUM_SAMPLES);
        out.extend_from_slice(samples);
        out.resize(MINIMUM_SAMPLES, 0.0);
        out
    }
}

/// Pure live-words scheduling state machine ported from `LiveReads` in
/// `src/swift/speech-to-text/providers/parakeet-speech-to-text.swift`.
#[derive(Debug, Clone, PartialEq)]
pub struct LiveReads {
    pub interval_samples: usize,
    pub stretch_samples: usize,
    kept: String,
    anchor: usize,
    latest: String,
    has_read: bool,
    is_reading: bool,
    read_at: usize,
    has_sound_since: bool,
    owes_read: bool,
}

/// A live re-transcription job scheduled by [`LiveReads::heard`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct LiveReadJob {
    /// Start sample index of the current active stretch.
    pub anchor: usize,
    /// Total samples captured so far.
    pub end: usize,
    /// True once the stretch exceeds `stretch_samples`: freeze prefix up to a quiet pause.
    pub keeps_start: bool,
}

impl LiveReads {
    pub const DEFAULT_INTERVAL_SECS: f64 = 0.4;
    pub const DEFAULT_STRETCH_SECS: f64 = 10.0;

    pub fn new(interval_secs: f64, stretch_secs: f64) -> Self {
        Self {
            interval_samples: secs_to_samples(interval_secs),
            stretch_samples: secs_to_samples(stretch_secs),
            kept: String::new(),
            anchor: 0,
            latest: String::new(),
            has_read: false,
            is_reading: false,
            read_at: 0,
            has_sound_since: false,
            owes_read: false,
        }
    }

    pub fn text(&self) -> String {
        match (self.kept.is_empty(), self.latest.is_empty()) {
            (true, true) => String::new(),
            (false, true) => self.kept.clone(),
            (true, false) => self.latest.clone(),
            (false, false) => format!("{} {}", self.kept, self.latest),
        }
    }

    pub fn anchor(&self) -> usize {
        self.anchor
    }

    pub fn has_read(&self) -> bool {
        self.has_read
    }

    /// Notify that `total_samples` have been captured and whether the latest chunk held sound.
    /// Returns a job when a live read is due (never schedules two concurrently).
    pub fn heard(&mut self, total_samples: usize, is_sound: bool) -> Option<LiveReadJob> {
        if is_sound {
            self.has_sound_since = true;
        }
        if self.is_reading
            || !(self.has_sound_since || self.owes_read)
            || total_samples.saturating_sub(self.read_at) < self.interval_samples
        {
            return None;
        }
        self.owes_read = self.has_sound_since;
        self.has_sound_since = false;
        self.is_reading = true;
        self.read_at = total_samples;
        Some(LiveReadJob {
            anchor: self.anchor,
            end: total_samples,
            keeps_start: total_samples.saturating_sub(self.anchor) > self.stretch_samples,
        })
    }

    /// Record completion of a live read job.
    pub fn finished(&mut self, words: Option<&str>, keeping: Option<(&str, usize)>) {
        self.is_reading = false;
        if let Some((kept_words, cut)) = keeping {
            let trimmed = kept_words.trim();
            if !trimmed.is_empty() {
                if !self.kept.is_empty() {
                    self.kept.push(' ');
                }
                self.kept.push_str(trimmed);
            }
            self.anchor = cut;
            self.latest.clear();
        }
        if let Some(w) = words {
            self.latest = w.trim().to_string();
            self.has_read = true;
        }
    }

    /// True if a 16 kHz mono f32 block is loud enough to contain speech.
    pub fn is_sound(samples: &[f32]) -> bool {
        rms(samples) > QUIET_GATE
    }

    /// Find the quietest 0.3 s window between `start + 2.0 s` and `end - 1.5 s`, returning its
    /// midpoint sample index so a long utterance is split cleanly at a pause between words.
    pub fn find_cut(samples: &[f32], start: usize, end: usize) -> usize {
        let end = end.min(samples.len());
        let window = secs_to_samples(0.3);
        let hop = secs_to_samples(0.05).max(1);
        let first = start.saturating_add(secs_to_samples(2.0));
        let last = end.saturating_sub(secs_to_samples(1.5) + window);
        if last <= first {
            return start.max(end.saturating_sub(secs_to_samples(1.5)));
        }

        let mut best = first;
        let mut quietest = f64::INFINITY;
        let mut at = first;
        while at <= last {
            let energy: f64 = samples[at..(at + window)]
                .iter()
                .map(|&s| {
                    let v = f64::from(s);
                    v * v
                })
                .sum();
            if energy < quietest {
                quietest = energy;
                best = at;
            }
            at += hop;
        }
        best + window / 2
    }
}

/// Metrics collected when simulating live-words re-transcription over a growing recording.
#[derive(Debug, Clone, Serialize)]
pub struct LiveSimulationReport {
    pub interval_ms: u64,
    pub stretch_secs: f64,
    pub audio_secs: f64,
    pub num_ticks: usize,
    pub num_stretch_cuts: usize,
    pub total_compute_ms: f64,
    /// Total STT compute time divided by audio duration (> 1.0 means CPU cannot keep up in real time).
    pub cpu_duty_cycle: f64,
    pub tick_p50_ms: f64,
    pub tick_p90_ms: f64,
    pub tick_max_ms: f64,
    pub final_live_text: String,
}

/// Simulate live-words transcription by feeding `samples_16k` in 40 ms microphone chunks
/// (matching the Mac's `AudioCapture.drainInterval = 0.04 s`) and invoking `stt` whenever
/// [`LiveReads`] schedules a job.
pub fn simulate_live_words(
    stt: &ParakeetStt,
    samples_16k: &[f32],
    interval_ms: u64,
    stretch_secs: f64,
) -> Result<LiveSimulationReport> {
    let mut live = LiveReads::new(interval_ms as f64 / 1000.0, stretch_secs);
    let mut captured: Vec<f32> = Vec::with_capacity(samples_16k.len());
    let chunk_size = secs_to_samples(0.04); // 640 samples = 40 ms

    let mut tick_latencies = Vec::new();
    let mut total_compute = Duration::ZERO;
    let mut num_cuts = 0usize;

    for chunk in samples_16k.chunks(chunk_size) {
        captured.extend_from_slice(chunk);
        let sound = LiveReads::is_sound(chunk);
        if let Some(job) = live.heard(captured.len(), sound) {
            let tick_start = Instant::now();
            let mut from = job.anchor;
            let mut keeping: Option<(String, usize)> = None;

            if job.keeps_start {
                let cut = LiveReads::find_cut(&captured, job.anchor, job.end);
                let kept_res = stt.transcribe(&captured[job.anchor..cut])?;
                keeping = Some((kept_res.text, cut));
                from = cut;
                num_cuts += 1;
            }

            let tail_res = stt.transcribe(&captured[from..job.end])?;
            let tick_dur = tick_start.elapsed();
            total_compute += tick_dur;
            tick_latencies.push(tick_dur.as_secs_f64() * 1000.0);

            live.finished(
                Some(&tail_res.text),
                keeping.as_ref().map(|(w, c)| (w.as_str(), *c)),
            );
        }
    }

    let audio_secs = samples_16k.len() as f64 / f64::from(STT_SAMPLE_RATE);
    let total_compute_ms = total_compute.as_secs_f64() * 1000.0;

    Ok(LiveSimulationReport {
        interval_ms,
        stretch_secs,
        audio_secs,
        num_ticks: tick_latencies.len(),
        num_stretch_cuts: num_cuts,
        total_compute_ms,
        cpu_duty_cycle: if audio_secs > 0.0 {
            (total_compute_ms / 1000.0) / audio_secs
        } else {
            0.0
        },
        tick_p50_ms: percentile(&tick_latencies, 50.0),
        tick_p90_ms: percentile(&tick_latencies, 90.0),
        tick_max_ms: tick_latencies
            .iter()
            .copied()
            .fold(0.0f64, f64::max),
        final_live_text: live.text(),
    })
}

pub fn percentile(values: &[f64], p: f64) -> f64 {
    if values.is_empty() {
        return 0.0;
    }
    let mut sorted = values.to_vec();
    sorted.sort_by(|a, b| a.total_cmp(b));
    let rank = ((p / 100.0) * (sorted.len() as f64)).ceil() as usize;
    let idx = rank.saturating_sub(1).min(sorted.len() - 1);
    sorted[idx]
}

fn secs_to_samples(secs: f64) -> usize {
    (secs * f64::from(STT_SAMPLE_RATE)).round().max(0.0) as usize
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pads_short_clips_to_minimum_samples() {
        let short = vec![0.25f32; 1000];
        let padded = pad_if_short(&short);
        assert_eq!(padded.len(), MINIMUM_SAMPLES);
        assert_eq!(&padded[..1000], &short[..]);
        assert!(padded[1000..].iter().all(|&s| s == 0.0));
    }

    #[test]
    fn live_reads_schedules_at_interval_and_cuts_long_stretches() {
        let mut live = LiveReads::new(0.4, 10.0);
        // Too short for first read.
        assert!(live.heard(3200, true).is_none());
        // At 0.4 s with sound -> first job.
        let job1 = live.heard(6400, true).unwrap();
        assert_eq!(
            job1,
            LiveReadJob {
                anchor: 0,
                end: 6400,
                keeps_start: false,
            }
        );
        // Never schedules concurrently while in flight.
        assert!(live.heard(12_800, true).is_none());
        live.finished(Some("Hello"), None);
        assert_eq!(live.text(), "Hello");

        // Jump past 10 s stretch -> requests keeping start.
        let job2 = live.heard(176_000, true).unwrap();
        assert!(job2.keeps_start);
        live.finished(Some("world."), Some(("Hello there,", 120_000)));
        assert_eq!(live.anchor(), 120_000);
        assert_eq!(live.text(), "Hello there, world.");
    }

    #[test]
    fn find_cut_picks_quiet_pause_between_speech() {
        // 12 seconds of audio: loud everywhere except a quiet gap from 5.0 s to 5.6 s.
        let mut samples = vec![0.4f32; 16_000 * 12];
        for s in &mut samples[(16_000 * 5)..(16_000 * 5 + 9_600)] {
            *s = 0.0001;
        }
        let cut = LiveReads::find_cut(&samples, 0, samples.len());
        let cut_secs = cut as f64 / 16_000.0;
        assert!(
            (4.9..=5.7).contains(&cut_secs),
            "expected cut in quiet gap 5.0..5.6 s, got {cut_secs:.2} s"
        );
    }
}
