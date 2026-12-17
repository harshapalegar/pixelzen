//! Text-to-speech via Kokoro-82M v1.0 int8 (`sherpa-onnx` 2.0, lexicon-only, no espeak-ng).
//!
//! Uses the exact default voice from the Mac (`af_heart`, speaker ID 3 in `kokoro-multi-lang-v1_0`)
//! and splits replies sentence-by-sentence (keeping the first chunk short, matching
//! `src/swift/text-to-speech/text-to-speech.swift`) so sound starts quickly.

use std::path::Path;
use std::time::{Duration, Instant};

use serde::Serialize;
use sherpa_onnx::{
    GenerationConfig, OfflineTts, OfflineTtsConfig, OfflineTtsKokoroModelConfig,
    OfflineTtsModelConfig,
};

use crate::error::{Result, VoiceError};

/// Curated Kokoro voices matching `src/swift/text-to-speech/providers/kokoro-text-to-speech.swift`,
/// with their verified speaker IDs in `kokoro-multi-lang-v1_0` / `kokoro-int8-multi-lang-v1_0`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct KokoroVoice {
    pub id: &'static str,
    pub label: &'static str,
    pub sid: i32,
}

/// Zen's default voice across macOS, Windows, and Linux (`af_heart`).
pub const DEFAULT_VOICE: KokoroVoice = KokoroVoice {
    id: "af_heart",
    label: "Zen (Heart)",
    sid: 3,
};

pub const ENGLISH_VOICES: &[KokoroVoice] = &[
    DEFAULT_VOICE,
    KokoroVoice { id: "af_bella", label: "Breeze (Bella)", sid: 2 },
    KokoroVoice { id: "am_fenrir", label: "Ember (Fenrir)", sid: 14 },
    KokoroVoice { id: "af_nicole", label: "Nicole", sid: 6 },
    KokoroVoice { id: "af_sarah", label: "Sarah", sid: 9 },
    KokoroVoice { id: "am_michael", label: "Michael", sid: 16 },
    KokoroVoice { id: "am_puck", label: "Puck", sid: 18 },
    KokoroVoice { id: "bf_emma", label: "Emma (British)", sid: 21 },
    KokoroVoice { id: "bm_george", label: "George (British)", sid: 26 },
    KokoroVoice { id: "bm_fable", label: "Fable (British)", sid: 25 },
];

pub fn voice_by_id(id: &str) -> Option<KokoroVoice> {
    ENGLISH_VOICES.iter().copied().find(|v| v.id == id)
}

/// One synthesized sentence chunk emitted during streaming synthesis.
#[derive(Debug, Clone)]
pub struct SynthesizedChunk {
    pub sentence_index: usize,
    pub text: String,
    pub samples: Vec<f32>,
    pub sample_rate: u32,
    pub synth_duration: Duration,
}

/// Timing summary for a multi-sentence synthesis pass.
#[derive(Debug, Clone, Serialize)]
pub struct TtsTimingReport {
    pub voice_id: String,
    pub sid: i32,
    pub sample_rate: u32,
    pub sentences: usize,
    pub time_to_first_sound_ms: f64,
    pub total_synth_ms: f64,
    pub audio_duration_secs: f64,
    pub rtf: f64,
    pub per_sentence_ms: Vec<f64>,
}

/// Kokoro-82M offline TTS engine wrapped for sentence-by-sentence synthesis.
pub struct KokoroTts {
    tts: OfflineTts,
    sample_rate: u32,
    num_speakers: i32,
}

impl KokoroTts {
    /// Load Kokoro v1.0 int8 from `model_dir` using `lexicon-us-en.txt` (no `espeak-ng` needed).
    pub fn load(model_dir: &Path, num_threads: i32) -> Result<Self> {
        let model = if model_dir.join("model.int8.onnx").is_file() {
            model_dir.join("model.int8.onnx")
        } else {
            model_dir.join("model.onnx")
        };
        let voices = model_dir.join("voices.bin");
        let tokens = model_dir.join("tokens.txt");
        let lexicon = model_dir.join("lexicon-us-en.txt");

        for p in [&model, &voices, &tokens, &lexicon] {
            if !p.is_file() {
                return Err(VoiceError::Model {
                    path: p.clone(),
                    reason: "required Kokoro model file missing".into(),
                });
            }
        }

        let config = OfflineTtsConfig {
            model: OfflineTtsModelConfig {
                kokoro: OfflineTtsKokoroModelConfig {
                    model: Some(model.to_string_lossy().into_owned()),
                    voices: Some(voices.to_string_lossy().into_owned()),
                    tokens: Some(tokens.to_string_lossy().into_owned()),
                    lexicon: Some(lexicon.to_string_lossy().into_owned()),
                    length_scale: 1.0,
                    ..Default::default()
                },
                num_threads: num_threads.max(1),
                provider: Some("cpu".into()),
                debug: std::env::var_os("ZEN_TTS_DEBUG").is_some(),
                ..Default::default()
            },
            max_num_sentences: 1,
            ..Default::default()
        };

        let tts = OfflineTts::create(&config).ok_or_else(|| {
            VoiceError::Tts(format!(
                "sherpa-onnx failed to initialize Kokoro TTS from {}",
                model_dir.display()
            ))
        })?;

        let sample_rate = tts.sample_rate().max(1) as u32;
        let num_speakers = tts.num_speakers();

        Ok(Self {
            tts,
            sample_rate,
            num_speakers,
        })
    }

    pub fn sample_rate(&self) -> u32 {
        self.sample_rate
    }

    pub fn num_speakers(&self) -> i32 {
        self.num_speakers
    }

    /// Synthesize a single short phrase or sentence.
    pub fn synthesize_once(&self, text: &str, sid: i32, speed: f32) -> Result<Vec<f32>> {
        let clamped_speed = speed.clamp(0.75, 1.5);
        let gen_cfg = GenerationConfig {
            sid,
            speed: clamped_speed,
            silence_scale: 0.2,
            ..Default::default()
        };
        let audio = self
            .tts
            .generate_with_config(text, &gen_cfg, None::<fn(&[f32], f32) -> bool>)
            .ok_or_else(|| VoiceError::Tts(format!("Kokoro returned no audio for {text:?}")))?;
        Ok(audio.samples().to_vec())
    }

    /// Synthesize `text` sentence-by-sentence, invoking `on_chunk` as soon as each sentence is
    /// ready so playback can start on the first sentence without waiting for the whole reply.
    pub fn synthesize_sentences<F>(
        &self,
        text: &str,
        voice: KokoroVoice,
        speed: f32,
        mut on_chunk: F,
    ) -> Result<TtsTimingReport>
    where
        F: FnMut(SynthesizedChunk),
    {
        let parts = split_sentences(text, 80, 140);
        if parts.is_empty() {
            return Err(VoiceError::Tts("nothing to synthesize after text cleanup".into()));
        }

        let overall_start = Instant::now();
        let mut ttfa_ms = 0.0;
        let mut total_samples = 0usize;
        let mut per_sentence_ms = Vec::with_capacity(parts.len());

        for (idx, part) in parts.iter().enumerate() {
            let sent_start = Instant::now();
            let samples = self.synthesize_once(part, voice.sid, speed)?;
            let sent_dur = sent_start.elapsed();
            let sent_ms = sent_dur.as_secs_f64() * 1000.0;
            per_sentence_ms.push(sent_ms);

            if idx == 0 {
                ttfa_ms = overall_start.elapsed().as_secs_f64() * 1000.0;
            }
            total_samples += samples.len();

            on_chunk(SynthesizedChunk {
                sentence_index: idx,
                text: part.clone(),
                samples,
                sample_rate: self.sample_rate,
                synth_duration: sent_dur,
            });
        }

        let total_synth_ms = overall_start.elapsed().as_secs_f64() * 1000.0;
        let audio_duration_secs = total_samples as f64 / f64::from(self.sample_rate);
        let rtf = if audio_duration_secs > 0.0 {
            (total_synth_ms / 1000.0) / audio_duration_secs
        } else {
            0.0
        };

        Ok(TtsTimingReport {
            voice_id: voice.id.to_string(),
            sid: voice.sid,
            sample_rate: self.sample_rate,
            sentences: parts.len(),
            time_to_first_sound_ms: ttfa_ms,
            total_synth_ms,
            audio_duration_secs,
            rtf,
            per_sentence_ms,
        })
    }
}

/// Split reply text into Kokoro-sized chunks, keeping the first chunk under `first_limit` chars
/// so audio playback starts quickly (ported from `SpeechText.split` on Mac).
pub fn split_sentences(text: &str, first_limit: usize, limit: usize) -> Vec<String> {
    let cleaned = clean_for_speech(text);
    if cleaned.is_empty() {
        return Vec::new();
    }

    let mut raw_sentences = Vec::new();
    let mut current = String::new();
    let chars: Vec<char> = cleaned.chars().collect();
    for (i, &ch) in chars.iter().enumerate() {
        current.push(ch);
        let is_terminal = matches!(ch, '.' | '?' | '!');
        let next_is_boundary = chars
            .get(i + 1)
            .is_none_or(|&n| n.is_whitespace() || n == '"' || n == '\'' || n == ')');
        if is_terminal && next_is_boundary {
            let trimmed = current.trim();
            if !trimmed.is_empty() {
                raw_sentences.push(trimmed.to_string());
            }
            current.clear();
        }
    }
    let tail = current.trim();
    if !tail.is_empty() {
        raw_sentences.push(tail.to_string());
    }

    // Merge short adjacent sentences up to `first_limit` (first chunk) or `limit` (subsequent).
    let mut parts: Vec<String> = Vec::new();
    let mut acc = String::new();
    for sentence in raw_sentences {
        let cap = if parts.is_empty() { first_limit } else { limit };
        if acc.is_empty() {
            acc = sentence;
        } else if acc.len() + 1 + sentence.len() <= cap {
            acc.push(' ');
            acc.push_str(&sentence);
        } else {
            parts.push(std::mem::take(&mut acc));
            acc = sentence;
        }
    }
    if !acc.is_empty() {
        parts.push(acc);
    }
    parts
}

/// Strip markdown backticks, fenced blocks, and extra whitespace for spoken output.
pub fn clean_for_speech(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut in_fence = false;
    for line in text.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with("```") {
            in_fence = !in_fence;
            continue;
        }
        if in_fence {
            continue;
        }
        let stripped = trimmed
            .trim_start_matches(['#', '>', '-', '*', '•'])
            .trim()
            .replace('`', "");
        if stripped.is_empty() {
            continue;
        }
        if !out.is_empty() {
            if !out.ends_with(['.', '?', '!', ',', ';', ':']) {
                out.push('.');
            }
            out.push(' ');
        }
        out.push_str(&stripped);
    }
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_voice_matches_mac_af_heart() {
        assert_eq!(DEFAULT_VOICE.id, "af_heart");
        assert_eq!(DEFAULT_VOICE.sid, 3);
        assert_eq!(voice_by_id("af_bella").unwrap().sid, 2);
        assert_eq!(voice_by_id("am_fenrir").unwrap().sid, 14);
    }

    #[test]
    fn sentence_splitter_keeps_first_chunk_short() {
        let text = "Done. I moved fourteen screenshots into your Screenshots folder. Let me know if you want them sorted by date too.";
        let parts = split_sentences(text, 80, 140);
        assert_eq!(parts.len(), 2);
        assert_eq!(
            parts[0],
            "Done. I moved fourteen screenshots into your Screenshots folder."
        );
        assert!(parts[0].len() <= 80);
        assert_eq!(
            parts[1],
            "Let me know if you want them sorted by date too."
        );
    }

    #[test]
    fn cleans_markdown_and_code_fences() {
        let raw = "# Summary\n- Checked `Cargo.toml`\n```rust\nfn main() {}\n```\nAll green.";
        assert_eq!(clean_for_speech(raw), "Summary. Checked Cargo.toml. All green.");
    }
}
