//! High-quality streaming and batch sample-rate conversion using `rubato`.
//!
//! All speech models (Parakeet, Silero VAD) expect 16 kHz mono f32 audio in `[-1.0, 1.0]`,
//! while microphones and playback devices commonly run at 44.1 kHz, 48 kHz, 96 kHz, or 8 kHz
//! (Bluetooth HFP). Keeping the resampler stateful across chunks avoids clicks at block edges.

use rubato::audioadapter_buffers::direct::InterleavedSlice;
use rubato::{
    Async, Fft, FixedAsync, FixedSync, Indexing, Resampler, SincInterpolationParameters,
    SincInterpolationType, WindowFunction,
};

use crate::error::{Result, VoiceError};

/// Target sample rate for ASR and VAD.
pub const TARGET_SAMPLE_RATE: u32 = 16_000;

/// Downmix interleaved multi-channel audio into mono by averaging channels.
pub fn downmix_to_mono(interleaved: &[f32], channels: usize) -> Vec<f32> {
    if channels <= 1 {
        return interleaved.to_vec();
    }
    let frames = interleaved.len() / channels;
    let inv = 1.0 / channels as f32;
    let mut mono = Vec::with_capacity(frames);
    for frame in interleaved.chunks_exact(channels) {
        let sum: f32 = frame.iter().copied().sum();
        mono.push(sum * inv);
    }
    mono
}

/// Convert mono f32 samples in `[-1, 1]` to signed 16-bit PCM.
pub fn f32_to_i16(samples: &[f32]) -> Vec<i16> {
    samples
        .iter()
        .map(|&s| (s.clamp(-1.0, 1.0) * 32767.0).round() as i16)
        .collect()
}

/// Convert signed 16-bit PCM to mono f32 samples in `[-1, 1]`.
pub fn i16_to_f32(samples: &[i16]) -> Vec<f32> {
    samples.iter().map(|&s| f32::from(s) / 32768.0).collect()
}

enum Engine {
    Passthrough,
    Fft(Box<Fft<f32>>),
    Sinc(Box<Async<f32>>),
}

/// Stateful mono sample-rate converter.
///
/// Uses `rubato`'s synchronous FFT resampler when the ratio is clean and chunk-friendly,
/// falling back to a Blackman-Harris windowed sinc resampler for arbitrary ratios.
pub struct AudioResampler {
    in_rate: u32,
    out_rate: u32,
    engine: Engine,
    pending: Vec<f32>,
    chunk_frames: usize,
    output_scratch: Vec<f32>,
    delay_remaining: usize,
    total_in_frames: usize,
    total_out_frames: usize,
}

impl AudioResampler {
    /// Create a stateful mono resampler from `in_rate` Hz to `out_rate` Hz.
    pub fn new(in_rate: u32, out_rate: u32) -> Result<Self> {
        if in_rate == 0 || out_rate == 0 {
            return Err(VoiceError::Resample(format!(
                "sample rates must be non-zero (in={in_rate}, out={out_rate})"
            )));
        }

        if in_rate == out_rate {
            return Ok(Self {
                in_rate,
                out_rate,
                engine: Engine::Passthrough,
                pending: Vec::new(),
                chunk_frames: 0,
                output_scratch: Vec::new(),
                delay_remaining: 0,
                total_in_frames: 0,
                total_out_frames: 0,
            });
        }

        // Synchronous FFT resampler gives near-ideal stopband attenuation and low CPU cost
        // for standard desktop/Bluetooth sample rates (8k, 16k, 22.05k, 24k, 44.1k, 48k, 96k).
        let chunk_size = ((in_rate as usize) / 25).clamp(256, 4096);
        if let Ok(fft) = Fft::<f32>::new(
            in_rate as usize,
            out_rate as usize,
            chunk_size,
            1,
            FixedSync::Input,
        ) {
            let chunk_frames = fft.input_frames_next();
            let max_out = fft.output_frames_max();
            let delay = fft.output_delay();
            return Ok(Self {
                in_rate,
                out_rate,
                engine: Engine::Fft(Box::new(fft)),
                pending: Vec::with_capacity(chunk_frames * 2),
                chunk_frames,
                output_scratch: vec![0.0; max_out],
                delay_remaining: delay,
                total_in_frames: 0,
                total_out_frames: 0,
            });
        }

        let params = SincInterpolationParameters {
            sinc_len: 128,
            f_cutoff: Some(0.95),
            interpolation: SincInterpolationType::Cubic,
            oversampling_factor: 128,
            window: WindowFunction::BlackmanHarris2,
        };
        let ratio = f64::from(out_rate) / f64::from(in_rate);
        let sinc = Async::<f32>::new_sinc(ratio, 1.1, &params, chunk_size, 1, FixedAsync::Input)
            .map_err(|e| VoiceError::Resample(e.to_string()))?;
        let chunk_frames = sinc.input_frames_next();
        let max_out = sinc.output_frames_max();
        let delay = sinc.output_delay();
        Ok(Self {
            in_rate,
            out_rate,
            engine: Engine::Sinc(Box::new(sinc)),
            pending: Vec::with_capacity(chunk_frames * 2),
            chunk_frames,
            output_scratch: vec![0.0; max_out],
            delay_remaining: delay,
            total_in_frames: 0,
            total_out_frames: 0,
        })
    }

    pub fn in_rate(&self) -> u32 {
        self.in_rate
    }

    pub fn out_rate(&self) -> u32 {
        self.out_rate
    }

    /// Feed a chunk of mono samples and return any resampled output frames produced so far.
    pub fn push(&mut self, mono_samples: &[f32]) -> Result<Vec<f32>> {
        if mono_samples.is_empty() {
            return Ok(Vec::new());
        }
        self.total_in_frames += mono_samples.len();
        if matches!(self.engine, Engine::Passthrough) {
            self.total_out_frames += mono_samples.len();
            return Ok(mono_samples.to_vec());
        }

        self.pending.extend_from_slice(mono_samples);
        let mut out = Vec::new();

        while self.pending.len() >= self.chunk_frames {
            let block: Vec<f32> = self.pending.drain(..self.chunk_frames).collect();
            let produced = self.process_block(&block, None)?;
            self.append_trimming_delay(&produced, &mut out);
        }

        self.total_out_frames += out.len();
        Ok(out)
    }

    /// Flush remaining buffered samples at the end of a stream, trimming filter delay.
    pub fn flush(&mut self) -> Result<Vec<f32>> {
        if matches!(self.engine, Engine::Passthrough) {
            self.reset();
            return Ok(Vec::new());
        }

        let expected_total_out = ((self.total_in_frames as f64) * f64::from(self.out_rate)
            / f64::from(self.in_rate))
        .round() as usize;
        let remaining_out_needed = expected_total_out.saturating_sub(self.total_out_frames);

        let mut out = Vec::with_capacity(remaining_out_needed);

        if !self.pending.is_empty() {
            let valid = self.pending.len();
            let mut block = std::mem::take(&mut self.pending);
            block.resize(self.chunk_frames, 0.0);
            let indexing = Indexing {
                input_offset: 0,
                output_offset: 0,
                partial_len: Some(valid),
                active_channels_mask: None,
            };
            let produced = self.process_block(&block, Some(&indexing))?;
            self.append_trimming_delay(&produced, &mut out);
        }

        if out.len() < remaining_out_needed {
            let zeros = vec![0.0f32; self.chunk_frames];
            let mut safety = 0;
            while out.len() < remaining_out_needed && safety < 16 {
                let produced = self.process_block(&zeros, None)?;
                self.append_trimming_delay(&produced, &mut out);
                safety += 1;
            }
        }
        out.truncate(remaining_out_needed);

        self.reset();
        Ok(out)
    }

    /// Reset internal filter state (e.g. after switching audio devices).
    pub fn reset(&mut self) {
        self.pending.clear();
        self.total_in_frames = 0;
        self.total_out_frames = 0;
        match &mut self.engine {
            Engine::Passthrough => {}
            Engine::Fft(r) => {
                r.reset();
                self.delay_remaining = r.output_delay();
            }
            Engine::Sinc(r) => {
                r.reset();
                self.delay_remaining = r.output_delay();
            }
        }
    }

    fn process_block(&mut self, block: &[f32], indexing: Option<&Indexing>) -> Result<Vec<f32>> {
        let in_adapter = InterleavedSlice::new(block, 1, block.len())
            .map_err(|e| VoiceError::Resample(e.to_string()))?;
        let out_frames_cap = self.output_scratch.len();
        let mut out_adapter =
            InterleavedSlice::new_mut(&mut self.output_scratch, 1, out_frames_cap)
                .map_err(|e| VoiceError::Resample(e.to_string()))?;

        let (_, written) = match &mut self.engine {
            Engine::Passthrough => unreachable!(),
            Engine::Fft(r) => r
                .process_into_buffer(&in_adapter, &mut out_adapter, indexing)
                .map_err(|e| VoiceError::Resample(e.to_string()))?,
            Engine::Sinc(r) => r
                .process_into_buffer(&in_adapter, &mut out_adapter, indexing)
                .map_err(|e| VoiceError::Resample(e.to_string()))?,
        };
        Ok(self.output_scratch[..written].to_vec())
    }

    fn append_trimming_delay(&mut self, produced: &[f32], out: &mut Vec<f32>) {
        if self.delay_remaining >= produced.len() {
            self.delay_remaining -= produced.len();
        } else if self.delay_remaining > 0 {
            out.extend_from_slice(&produced[self.delay_remaining..]);
            self.delay_remaining = 0;
        } else {
            out.extend_from_slice(produced);
        }
    }
}

/// Convenience one-shot resample of a complete mono clip from `in_rate` to `out_rate`.
pub fn resample_mono(samples: &[f32], in_rate: u32, out_rate: u32) -> Result<Vec<f32>> {
    if in_rate == out_rate || samples.is_empty() {
        return Ok(samples.to_vec());
    }
    let mut r = AudioResampler::new(in_rate, out_rate)?;
    let mut out = r.push(samples)?;
    out.extend(r.flush()?);
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::f32::consts::PI;

    fn sine_wave(freq_hz: f32, sample_rate: u32, seconds: f32) -> Vec<f32> {
        let n = (sample_rate as f32 * seconds).round() as usize;
        (0..n)
            .map(|i| (2.0 * PI * freq_hz * i as f32 / sample_rate as f32).sin() * 0.5)
            .collect()
    }

    fn rms(samples: &[f32]) -> f32 {
        if samples.is_empty() {
            return 0.0;
        }
        let sum: f32 = samples.iter().map(|s| s * s).sum();
        (sum / samples.len() as f32).sqrt()
    }

    #[test]
    fn passthrough_is_exact() {
        let input = sine_wave(440.0, 16_000, 0.25);
        let output = resample_mono(&input, 16_000, 16_000).unwrap();
        assert_eq!(input, output);
    }

    #[test]
    fn downsamples_48k_and_44100_preserving_duration_and_energy() {
        for &rate in &[48_000u32, 44_100, 24_000, 8_000] {
            let input = sine_wave(440.0, rate, 1.0);
            let output = resample_mono(&input, rate, 16_000).unwrap();
            let diff = (output.len() as isize - 16_000isize).abs();
            assert!(
                diff <= 64,
                "rate={rate}: expected ~16000 samples, got {}",
                output.len()
            );
            // Measure RMS over the steady middle half to ignore edge fade-in/out.
            let mid = &output[4000..12000];
            let in_rms = rms(&input);
            let out_rms = rms(mid);
            assert!(
                (in_rms - out_rms).abs() < 0.02,
                "rate={rate}: RMS drifted (in={in_rms:.4}, out={out_rms:.4})"
            );
        }
    }

    #[test]
    fn streaming_matches_batch_without_discontinuity() {
        let input = sine_wave(523.25, 48_000, 0.5);
        let batch = resample_mono(&input, 48_000, 16_000).unwrap();

        let mut streaming = AudioResampler::new(48_000, 16_000).unwrap();
        let mut out = Vec::new();
        for chunk in input.chunks(480) {
            out.extend(streaming.push(chunk).unwrap());
        }
        out.extend(streaming.flush().unwrap());

        assert_eq!(batch.len(), out.len());
        let max_err = batch
            .iter()
            .zip(out.iter())
            .map(|(a, b)| (a - b).abs())
            .fold(0.0f32, f32::max);
        assert!(max_err < 1e-5, "max streaming vs batch error: {max_err}");
    }

    #[test]
    fn downmix_stereo_averages_channels() {
        let stereo = [1.0f32, 0.0, -0.5, 0.5, 0.25, 0.75];
        let mono = downmix_to_mono(&stereo, 2);
        assert_eq!(mono, vec![0.5, 0.0, 0.5]);
    }
}
