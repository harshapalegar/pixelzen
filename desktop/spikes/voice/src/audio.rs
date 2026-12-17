//! Microphone capture and playback behind a testable trait (`cpal` + file-based fake).
//!
//! Includes `CapturePlan`, `FlapLimiter`, `SignalMeter`, and `CaptureSession` (ported from
//! `src/swift/audio/capture-plan.swift` and `audio-capture.swift`) so mid-listen device changes
//! (unplugged mic, default device switched, Bluetooth HFP sample-rate shift) are handled cleanly
//! and verified without any physical audio hardware.

use std::collections::{HashSet, VecDeque};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use hound::{SampleFormat, WavReader, WavSpec, WavWriter};

use crate::error::{Result, VoiceError};
use crate::resampler::{downmix_to_mono, resample_mono, AudioResampler, TARGET_SAMPLE_RATE};

/// Format of an audio capture or playback stream.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CaptureFormat {
    pub sample_rate: u32,
    pub channels: u16,
}

impl CaptureFormat {
    pub fn is_usable(self) -> bool {
        self.sample_rate > 0 && self.channels > 0
    }
}

/// Metadata describing an available audio device.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AudioDeviceInfo {
    pub id: String,
    pub name: String,
    pub is_input: bool,
    pub is_output: bool,
    pub is_built_in: bool,
    pub is_virtual: bool,
    pub is_bluetooth: bool,
    pub format: Option<CaptureFormat>,
}

/// Why capture stopped on its own (mirrors `AudioCapture.Failure` on Mac).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CaptureFailure {
    CouldNotOpen { name: String, reason: String },
    NoAudio { name: String },
    Unstable { name: String },
    Lost,
}

/// Decision for how an active capture session should react to a device/format change.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CaptureResponse {
    /// Nothing affecting capture changed.
    Keep,
    /// Same device, new sample rate or channel count (e.g. Bluetooth HFP switch).
    Reformat(CaptureFormat),
    /// Switch to a different device (preferred returned, default changed, or open device unplugged).
    Reopen(String),
    /// Device is mid-switch and temporarily reports no usable format; retry shortly.
    Wait,
    /// No input device remains.
    Lost,
}

/// Pure device-selection and change-response rules (ported from `CapturePlan` in Swift).
pub struct CapturePlan;

impl CapturePlan {
    pub const BUILT_IN_CHOICE: &'static str = "builtin";

    /// Choose which input device to open given user preference, available devices, system default,
    /// and a set of dead/avoided device IDs.
    pub fn target<'a>(
        choice: Option<&str>,
        devices: &'a [AudioDeviceInfo],
        default_input: Option<&str>,
        avoiding: &HashSet<String>,
    ) -> Option<&'a AudioDeviceInfo> {
        let inputs: Vec<&AudioDeviceInfo> = devices
            .iter()
            .filter(|d| d.is_input && !avoiding.contains(&d.id))
            .collect();

        if let Some(pref) = choice {
            if pref == Self::BUILT_IN_CHOICE {
                if let Some(d) = inputs.iter().copied().find(|d| d.is_built_in) {
                    return Some(d);
                }
            } else if let Some(d) = inputs.iter().copied().find(|d| d.id == pref) {
                return Some(d);
            }
        }

        if let Some(def_id) = default_input {
            if let Some(d) = inputs.iter().copied().find(|d| d.id == def_id) {
                return Some(d);
            }
        }

        // Prefer a physical microphone over a virtual loopback when no default is set.
        inputs
            .iter()
            .copied()
            .find(|d| !d.is_virtual)
            .or_else(|| inputs.first().copied())
    }

    /// Decide what an active capture session should do when devices or formats change.
    pub fn response(
        open_id: Option<&str>,
        open_format: CaptureFormat,
        target: Option<&AudioDeviceInfo>,
    ) -> CaptureResponse {
        let Some(target) = target else {
            return CaptureResponse::Lost;
        };
        if open_id != Some(target.id.as_str()) {
            return CaptureResponse::Reopen(target.id.clone());
        }
        match target.format {
            Some(fmt) if fmt.is_usable() => {
                if fmt == open_format {
                    CaptureResponse::Keep
                } else {
                    CaptureResponse::Reformat(fmt)
                }
            }
            _ => CaptureResponse::Wait,
        }
    }
}

/// Sliding-window rate limiter to detect a Bluetooth/USB device that keeps flapping.
#[derive(Debug, Clone)]
pub struct FlapLimiter {
    limit: usize,
    window: Duration,
    events: VecDeque<Instant>,
}

impl FlapLimiter {
    pub fn new(limit: usize, window: Duration) -> Self {
        Self {
            limit,
            window,
            events: VecDeque::new(),
        }
    }

    /// Record an event at `now`; returns `false` once more than `limit` occur inside `window`.
    pub fn record_at(&mut self, now: Instant) -> bool {
        while let Some(&front) = self.events.front() {
            if now.saturating_duration_since(front) >= self.window {
                self.events.pop_front();
            } else {
                break;
            }
        }
        self.events.push_back(now);
        self.events.len() <= self.limit
    }

    pub fn reset(&mut self) {
        self.events.clear();
    }
}

/// Distinguishes no audio, exact digital silence (muted/dead mic), and live microphone sound.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SignalState {
    None,
    DigitalSilence,
    Live,
}

#[derive(Debug, Clone)]
pub struct SignalMeter {
    frames: usize,
    peak: f32,
    level: f32,
}

impl Default for SignalMeter {
    fn default() -> Self {
        Self {
            frames: 0,
            peak: 0.0,
            level: 0.0,
        }
    }
}

impl SignalMeter {
    /// About -120 dBFS: below the noise floor of any working physical microphone.
    pub const SILENCE_FLOOR: f32 = 1e-6;

    pub fn add(&mut self, samples: &[f32]) {
        if samples.is_empty() {
            return;
        }
        let mut sum = 0.0f32;
        let mut top = 0.0f32;
        for &s in samples {
            if s.is_finite() {
                sum += s * s;
                top = top.max(s.abs());
            }
        }
        let rms = (sum / samples.len() as f32).sqrt();
        self.frames += samples.len();
        self.peak = self.peak.max(top);
        self.level = (rms * 12.0).min(1.0).max(self.level * 0.7);
    }

    pub fn signal(&self) -> SignalState {
        if self.frames == 0 {
            SignalState::None
        } else if self.peak < Self::SILENCE_FLOOR {
            SignalState::DigitalSilence
        } else {
            SignalState::Live
        }
    }

    pub fn level(&self) -> f32 {
        self.level
    }

    pub fn reset(&mut self) {
        *self = Self::default();
    }
}

/// Handle to a running capture stream (dropping stops capture).
pub trait CaptureHandle: Send {
    fn device_id(&self) -> &str;
    fn format(&self) -> CaptureFormat;
    fn stop(self: Box<Self>);
}

/// Handle to a running playback stream (dropping stops playback).
pub trait PlaybackHandle: Send {
    fn sample_rate(&self) -> u32;
    fn write_samples(&mut self, samples_mono: &[f32], source_rate: u32) -> Result<()>;
    fn finish(self: Box<Self>) -> Result<()>;
}

/// Callback receiving 16 kHz mono f32 audio chunks from a capture stream.
pub type PcmCallback = Arc<dyn Fn(&[f32]) + Send + Sync>;

/// Abstraction over system audio I/O (`CpalBackend` in production, `FileAudioBackend` in tests).
pub trait AudioBackend: Send + Sync {
    fn list_devices(&self) -> Result<Vec<AudioDeviceInfo>>;
    fn default_input_id(&self) -> Result<Option<String>>;
    fn default_output_id(&self) -> Result<Option<String>>;

    /// Open a capture stream on `device_id`. Raw interleaved samples are downmixed to mono and
    /// resampled to 16 kHz before being passed to `on_pcm_16k`.
    fn open_capture(&self, device_id: &str, on_pcm_16k: PcmCallback) -> Result<Box<dyn CaptureHandle>>;

    /// Open a playback stream on `device_id` (or system default when `None`).
    fn open_playback(&self, device_id: Option<&str>) -> Result<Box<dyn PlaybackHandle>>;
}

/// Manages a live microphone capture session and reconciles device/format changes mid-listen.
pub struct CaptureSession {
    backend: Arc<dyn AudioBackend>,
    preferred_choice: Option<String>,
    avoiding: HashSet<String>,
    on_pcm_16k: PcmCallback,
    active: Option<Box<dyn CaptureHandle>>,
    flaps: FlapLimiter,
    pub reopens: usize,
    pub reformats: usize,
}

impl CaptureSession {
    pub fn new(
        backend: Arc<dyn AudioBackend>,
        preferred_choice: Option<String>,
        on_pcm_16k: PcmCallback,
    ) -> Self {
        Self {
            backend,
            preferred_choice,
            avoiding: HashSet::new(),
            on_pcm_16k,
            active: None,
            flaps: FlapLimiter::new(8, Duration::from_secs(10)),
            reopens: 0,
            reformats: 0,
        }
    }

    pub fn avoid(&mut self, device_id: impl Into<String>) {
        self.avoiding.insert(device_id.into());
    }

    pub fn active_device_id(&self) -> Option<&str> {
        self.active.as_ref().map(|h| h.device_id())
    }

    pub fn active_format(&self) -> Option<CaptureFormat> {
        self.active.as_ref().map(|h| h.format())
    }

    /// Start capturing from the highest-priority available input device.
    pub fn start(&mut self) -> Result<()> {
        let devices = self.backend.list_devices()?;
        let default_id = self.backend.default_input_id()?;
        let target = CapturePlan::target(
            self.preferred_choice.as_deref(),
            &devices,
            default_id.as_deref(),
            &self.avoiding,
        )
        .ok_or_else(|| VoiceError::Audio("no input microphone available".into()))?;
        let handle = self
            .backend
            .open_capture(&target.id, Arc::clone(&self.on_pcm_16k))?;
        self.active = Some(handle);
        self.flaps.reset();
        Ok(())
    }

    /// Re-evaluate the open microphone after a device list, default, or format change.
    pub fn reconcile_device_change(&mut self, now: Instant) -> std::result::Result<CaptureResponse, CaptureFailure> {
        let devices = self
            .backend
            .list_devices()
            .map_err(|e| CaptureFailure::CouldNotOpen {
                name: "microphone".into(),
                reason: e.to_string(),
            })?;
        let default_id = self.backend.default_input_id().ok().flatten();
        let target = CapturePlan::target(
            self.preferred_choice.as_deref(),
            &devices,
            default_id.as_deref(),
            &self.avoiding,
        );

        let open_id = self.active.as_ref().map(|h| h.device_id().to_string());
        let open_fmt = self
            .active
            .as_ref()
            .map(|h| h.format())
            .unwrap_or(CaptureFormat {
                sample_rate: 0,
                channels: 0,
            });
        // Treat an unplugged open device as no longer alive.
        let open_alive = open_id
            .as_deref()
            .filter(|id| devices.iter().any(|d| d.id == *id && d.is_input));

        let resp = CapturePlan::response(open_alive, open_fmt, target);
        match &resp {
            CaptureResponse::Keep | CaptureResponse::Wait => Ok(resp),
            CaptureResponse::Lost => {
                self.stop();
                Err(CaptureFailure::Lost)
            }
            CaptureResponse::Reformat(_) => {
                if !self.flaps.record_at(now) {
                    let name = self
                        .active_device_id()
                        .unwrap_or("microphone")
                        .to_string();
                    self.stop();
                    return Err(CaptureFailure::Unstable { name });
                }
                let id = open_id.unwrap_or_default();
                self.stop();
                let handle = self
                    .backend
                    .open_capture(&id, Arc::clone(&self.on_pcm_16k))
                    .map_err(|e| CaptureFailure::CouldNotOpen {
                        name: id,
                        reason: e.to_string(),
                    })?;
                self.active = Some(handle);
                self.reformats += 1;
                Ok(resp)
            }
            CaptureResponse::Reopen(next_id) => {
                if !self.flaps.record_at(now) {
                    let name = self
                        .active_device_id()
                        .unwrap_or("microphone")
                        .to_string();
                    self.stop();
                    return Err(CaptureFailure::Unstable { name });
                }
                self.stop();
                let handle = self
                    .backend
                    .open_capture(next_id, Arc::clone(&self.on_pcm_16k))
                    .map_err(|e| CaptureFailure::CouldNotOpen {
                        name: next_id.clone(),
                        reason: e.to_string(),
                    })?;
                self.active = Some(handle);
                self.reopens += 1;
                Ok(resp)
            }
        }
    }

    pub fn stop(&mut self) {
        if let Some(handle) = self.active.take() {
            handle.stop();
        }
    }
}

// ---------------------------------------------------------------------------
// WAV helpers (shared by FileAudioBackend and bench)
// ---------------------------------------------------------------------------

/// Read a WAV file of any sample rate / channel count / int16 or f32 format into `(samples_mono, sample_rate)`.
pub fn read_wav_mono(path: &Path) -> Result<(Vec<f32>, u32)> {
    let mut reader =
        WavReader::open(path).map_err(|e| VoiceError::Audio(format!("{}: {e}", path.display())))?;
    let spec = reader.spec();
    let channels = spec.channels as usize;

    let interleaved: Vec<f32> = match (spec.sample_format, spec.bits_per_sample) {
        (SampleFormat::Float, 32) => reader
            .samples::<f32>()
            .collect::<std::result::Result<Vec<_>, _>>()
            .map_err(|e| VoiceError::Audio(e.to_string()))?,
        (SampleFormat::Int, 16) => reader
            .samples::<i16>()
            .map(|r| r.map(|s| f32::from(s) / 32768.0))
            .collect::<std::result::Result<Vec<_>, _>>()
            .map_err(|e| VoiceError::Audio(e.to_string()))?,
        (SampleFormat::Int, 24) => reader
            .samples::<i32>()
            .map(|r| r.map(|s| s as f32 / 8_388_608.0))
            .collect::<std::result::Result<Vec<_>, _>>()
            .map_err(|e| VoiceError::Audio(e.to_string()))?,
        (SampleFormat::Int, 32) => reader
            .samples::<i32>()
            .map(|r| r.map(|s| s as f32 / 2_147_483_648.0))
            .collect::<std::result::Result<Vec<_>, _>>()
            .map_err(|e| VoiceError::Audio(e.to_string()))?,
        (fmt, bits) => {
            return Err(VoiceError::Audio(format!(
                "unsupported WAV format {fmt:?} {bits}-bit in {}",
                path.display()
            )));
        }
    };

    Ok((downmix_to_mono(&interleaved, channels), spec.sample_rate))
}

/// Read a WAV file and resample it cleanly to 16 kHz mono f32 via `rubato`.
pub fn read_wav_16k(path: &Path) -> Result<Vec<f32>> {
    let (mono, rate) = read_wav_mono(path)?;
    resample_mono(&mono, rate, TARGET_SAMPLE_RATE)
}

/// Write mono f32 samples in `[-1, 1]` to a 16-bit PCM WAV file.
pub fn write_wav_mono(path: &Path, samples: &[f32], sample_rate: u32) -> Result<()> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let spec = WavSpec {
        channels: 1,
        sample_rate,
        bits_per_sample: 16,
        sample_format: SampleFormat::Int,
    };
    let mut writer = WavWriter::create(path, spec)
        .map_err(|e| VoiceError::Audio(format!("{}: {e}", path.display())))?;
    for &s in samples {
        let q = (s.clamp(-1.0, 1.0) * 32767.0).round() as i16;
        writer
            .write_sample(q)
            .map_err(|e| VoiceError::Audio(e.to_string()))?;
    }
    writer
        .finalize()
        .map_err(|e| VoiceError::Audio(e.to_string()))?;
    Ok(())
}

// ---------------------------------------------------------------------------
// File-based fake backend (no audio hardware required)
// ---------------------------------------------------------------------------

#[derive(Debug, Clone)]
struct FakeInputSource {
    info: AudioDeviceInfo,
    /// Interleaved f32 frames at `info.format` pushed when `pump()` is called or on open.
    samples: Vec<f32>,
    cursor: usize,
}

struct FakeState {
    inputs: Vec<FakeInputSource>,
    default_input: Option<String>,
    output_rate: u32,
    recorded_playback: Vec<f32>,
    playback_wav_path: Option<std::path::PathBuf>,
}

/// Deterministic file/buffer-backed [`AudioBackend`] for headless CI and unit tests.
///
/// Supports multiple simulated microphones, mid-listen format changes, unplug/replug,
/// and capturing played TTS audio to an in-memory buffer or WAV file.
pub struct FileAudioBackend {
    state: Arc<Mutex<FakeState>>,
}

impl FileAudioBackend {
    pub fn new(output_rate: u32) -> Self {
        Self {
            state: Arc::new(Mutex::new(FakeState {
                inputs: Vec::new(),
                default_input: None,
                output_rate,
                recorded_playback: Vec::new(),
                playback_wav_path: None,
            })),
        }
    }

    pub fn set_playback_wav_path(&self, path: impl Into<std::path::PathBuf>) {
        self.state.lock().unwrap().playback_wav_path = Some(path.into());
    }

    pub fn add_input_samples(
        &self,
        info: AudioDeviceInfo,
        interleaved_samples: Vec<f32>,
        make_default: bool,
    ) {
        let mut st = self.state.lock().unwrap();
        if make_default || st.default_input.is_none() {
            st.default_input = Some(info.id.clone());
        }
        st.inputs.push(FakeInputSource {
            info,
            samples: interleaved_samples,
            cursor: 0,
        });
    }

    pub fn add_input_wav(
        &self,
        id: impl Into<String>,
        name: impl Into<String>,
        wav_path: &Path,
        make_default: bool,
    ) -> Result<()> {
        let (mono, rate) = read_wav_mono(wav_path)?;
        self.add_input_samples(
            AudioDeviceInfo {
                id: id.into(),
                name: name.into(),
                is_input: true,
                is_output: false,
                is_built_in: true,
                is_virtual: false,
                is_bluetooth: false,
                format: Some(CaptureFormat {
                    sample_rate: rate,
                    channels: 1,
                }),
            },
            mono,
            make_default,
        );
        Ok(())
    }

    /// Simulate unplugging an input device mid-listen.
    pub fn remove_input(&self, id: &str) {
        let mut st = self.state.lock().unwrap();
        st.inputs.retain(|i| i.info.id != id);
        if st.default_input.as_deref() == Some(id) {
            st.default_input = st.inputs.first().map(|i| i.info.id.clone());
        }
    }

    /// Simulate switching the system default microphone mid-listen.
    pub fn set_default_input(&self, id: Option<&str>) {
        self.state.lock().unwrap().default_input = id.map(str::to_string);
    }

    /// Simulate a sample-rate or channel-count change on an open device (e.g. Bluetooth HFP).
    pub fn change_input_format(
        &self,
        id: &str,
        new_format: Option<CaptureFormat>,
        new_samples: Option<Vec<f32>>,
    ) {
        let mut st = self.state.lock().unwrap();
        if let Some(src) = st.inputs.iter_mut().find(|i| i.info.id == id) {
            src.info.format = new_format;
            if let Some(s) = new_samples {
                src.samples = s;
                src.cursor = 0;
            }
        }
    }

    /// Return all mono playback samples written to the fake output stream at `output_rate`.
    pub fn played_samples(&self) -> Vec<f32> {
        self.state.lock().unwrap().recorded_playback.clone()
    }
}

struct FakeCaptureHandle {
    device_id: String,
    format: CaptureFormat,
}

impl CaptureHandle for FakeCaptureHandle {
    fn device_id(&self) -> &str {
        &self.device_id
    }

    fn format(&self) -> CaptureFormat {
        self.format
    }

    fn stop(self: Box<Self>) {}
}

struct FakePlaybackHandle {
    state: Arc<Mutex<FakeState>>,
    out_rate: u32,
}

impl PlaybackHandle for FakePlaybackHandle {
    fn sample_rate(&self) -> u32 {
        self.out_rate
    }

    fn write_samples(&mut self, samples_mono: &[f32], source_rate: u32) -> Result<()> {
        let converted = resample_mono(samples_mono, source_rate, self.out_rate)?;
        self.state
            .lock()
            .unwrap()
            .recorded_playback
            .extend_from_slice(&converted);
        Ok(())
    }

    fn finish(self: Box<Self>) -> Result<()> {
        let st = self.state.lock().unwrap();
        if let Some(ref path) = st.playback_wav_path {
            write_wav_mono(path, &st.recorded_playback, self.out_rate)?;
        }
        Ok(())
    }
}

impl AudioBackend for FileAudioBackend {
    fn list_devices(&self) -> Result<Vec<AudioDeviceInfo>> {
        let st = self.state.lock().unwrap();
        let mut out: Vec<AudioDeviceInfo> = st.inputs.iter().map(|i| i.info.clone()).collect();
        out.push(AudioDeviceInfo {
            id: "fake-output".into(),
            name: "Fake Speaker".into(),
            is_input: false,
            is_output: true,
            is_built_in: true,
            is_virtual: true,
            is_bluetooth: false,
            format: Some(CaptureFormat {
                sample_rate: st.output_rate,
                channels: 1,
            }),
        });
        Ok(out)
    }

    fn default_input_id(&self) -> Result<Option<String>> {
        Ok(self.state.lock().unwrap().default_input.clone())
    }

    fn default_output_id(&self) -> Result<Option<String>> {
        Ok(Some("fake-output".into()))
    }

    fn open_capture(
        &self,
        device_id: &str,
        on_pcm_16k: PcmCallback,
    ) -> Result<Box<dyn CaptureHandle>> {
        let (format, raw_chunk) = {
            let mut st = self.state.lock().unwrap();
            let src = st
                .inputs
                .iter_mut()
                .find(|i| i.info.id == device_id)
                .ok_or_else(|| VoiceError::Audio(format!("fake input {device_id} not found")))?;
            let fmt = src
                .info
                .format
                .filter(|f| f.is_usable())
                .ok_or_else(|| VoiceError::Audio(format!("fake input {device_id} has no usable format")))?;
            let slice = src.samples[src.cursor..].to_vec();
            src.cursor = src.samples.len();
            (fmt, slice)
        };

        if !raw_chunk.is_empty() {
            let mono = downmix_to_mono(&raw_chunk, format.channels as usize);
            let mut resampler = AudioResampler::new(format.sample_rate, TARGET_SAMPLE_RATE)?;
            // Deliver in ~40 ms chunks to exercise streaming resampling.
            let chunk_frames = ((format.sample_rate as usize) / 25).max(1);
            for block in mono.chunks(chunk_frames) {
                let pcm16k = resampler.push(block)?;
                if !pcm16k.is_empty() {
                    on_pcm_16k(&pcm16k);
                }
            }
            let tail = resampler.flush()?;
            if !tail.is_empty() {
                on_pcm_16k(&tail);
            }
        }

        Ok(Box::new(FakeCaptureHandle {
            device_id: device_id.to_string(),
            format,
        }))
    }

    fn open_playback(&self, _device_id: Option<&str>) -> Result<Box<dyn PlaybackHandle>> {
        let out_rate = self.state.lock().unwrap().output_rate;
        Ok(Box::new(FakePlaybackHandle {
            state: Arc::clone(&self.state),
            out_rate,
        }))
    }
}

// ---------------------------------------------------------------------------
// Production cpal backend (Windows WASAPI / Linux ALSA+PipeWire / macOS CoreAudio)
// ---------------------------------------------------------------------------

/// Live audio backend powered by `cpal` 0.18.
///
/// Never instantiated by unit tests or the Mac benchmark (`FileAudioBackend` is used instead).
pub struct CpalBackend {
    host: cpal::Host,
}

impl Default for CpalBackend {
    fn default() -> Self {
        Self::new()
    }
}

impl CpalBackend {
    pub fn new() -> Self {
        Self {
            host: cpal::default_host(),
        }
    }

    fn device_id_string(device: &cpal::Device) -> String {
        device
            .id()
            .map(|id| id.to_string())
            .or_else(|_| device.description().map(|d| d.name().to_string()))
            .unwrap_or_else(|_| "unknown".into())
    }

    fn device_name_string(device: &cpal::Device) -> String {
        device
            .description()
            .map(|d| d.name().to_string())
            .unwrap_or_else(|_| "Unknown audio device".into())
    }

    fn find_input(&self, id: &str) -> Result<cpal::Device> {
        let devices = self
            .host
            .input_devices()
            .map_err(|e| VoiceError::Audio(e.to_string()))?;
        for dev in devices {
            if Self::device_id_string(&dev) == id {
                return Ok(dev);
            }
        }
        Err(VoiceError::Audio(format!("cpal input device {id} not found")))
    }

    fn find_output(&self, id: Option<&str>) -> Result<cpal::Device> {
        if let Some(target_id) = id {
            let devices = self
                .host
                .output_devices()
                .map_err(|e| VoiceError::Audio(e.to_string()))?;
            for dev in devices {
                if Self::device_id_string(&dev) == target_id {
                    return Ok(dev);
                }
            }
            return Err(VoiceError::Audio(format!(
                "cpal output device {target_id} not found"
            )));
        }
        self.host
            .default_output_device()
            .ok_or_else(|| VoiceError::Audio("no default output audio device".into()))
    }
}

struct CpalCaptureHandle {
    device_id: String,
    format: CaptureFormat,
    _stream: cpal::Stream,
}

// `cpal::Stream` is `!Send` on some targets; wrap operations behind our own stop handle on Unix/Win.
#[allow(clippy::non_send_fields_in_send_ty)]
unsafe impl Send for CpalCaptureHandle {}

impl CaptureHandle for CpalCaptureHandle {
    fn device_id(&self) -> &str {
        &self.device_id
    }

    fn format(&self) -> CaptureFormat {
        self.format
    }

    fn stop(self: Box<Self>) {
        drop(self._stream);
    }
}

struct CpalPlaybackHandle {
    sample_rate: u32,
    channels: usize,
    queue: Arc<Mutex<VecDeque<f32>>>,
    _stream: cpal::Stream,
}

#[allow(clippy::non_send_fields_in_send_ty)]
unsafe impl Send for CpalPlaybackHandle {}

impl PlaybackHandle for CpalPlaybackHandle {
    fn sample_rate(&self) -> u32 {
        self.sample_rate
    }

    fn write_samples(&mut self, samples_mono: &[f32], source_rate: u32) -> Result<()> {
        let resampled = resample_mono(samples_mono, source_rate, self.sample_rate)?;
        let mut q = self.queue.lock().unwrap();
        for s in resampled {
            for _ in 0..self.channels {
                q.push_back(s);
            }
        }
        Ok(())
    }

    fn finish(self: Box<Self>) -> Result<()> {
        // Wait briefly for buffered samples to drain before dropping the stream.
        while !self.queue.lock().unwrap().is_empty() {
            std::thread::sleep(Duration::from_millis(10));
        }
        drop(self._stream);
        Ok(())
    }
}

impl AudioBackend for CpalBackend {
    fn list_devices(&self) -> Result<Vec<AudioDeviceInfo>> {
        let mut out = Vec::new();
        if let Ok(inputs) = self.host.input_devices() {
            for dev in inputs {
                let name = Self::device_name_string(&dev);
                let lower = name.to_ascii_lowercase();
                let format = dev.default_input_config().ok().map(|c| CaptureFormat {
                    sample_rate: c.sample_rate(),
                    channels: c.channels(),
                });
                out.push(AudioDeviceInfo {
                    id: Self::device_id_string(&dev),
                    name,
                    is_input: true,
                    is_output: false,
                    is_built_in: lower.contains("built-in") || lower.contains("internal"),
                    is_virtual: lower.contains("virtual")
                        || lower.contains("blackhole")
                        || lower.contains("loopback"),
                    is_bluetooth: lower.contains("bluetooth") || lower.contains("airpods"),
                    format,
                });
            }
        }
        Ok(out)
    }

    fn default_input_id(&self) -> Result<Option<String>> {
        Ok(self
            .host
            .default_input_device()
            .map(|d| Self::device_id_string(&d)))
    }

    fn default_output_id(&self) -> Result<Option<String>> {
        Ok(self
            .host
            .default_output_device()
            .map(|d| Self::device_id_string(&d)))
    }

    fn open_capture(
        &self,
        device_id: &str,
        on_pcm_16k: PcmCallback,
    ) -> Result<Box<dyn CaptureHandle>> {
        let device = self.find_input(device_id)?;
        let supported = device
            .default_input_config()
            .map_err(|e| VoiceError::Audio(e.to_string()))?;
        let sample_format = supported.sample_format();
        let config: cpal::StreamConfig = supported.into();
        let format = CaptureFormat {
            sample_rate: config.sample_rate,
            channels: config.channels,
        };
        let channels = config.channels as usize;
        let resampler = Arc::new(Mutex::new(AudioResampler::new(
            config.sample_rate,
            TARGET_SAMPLE_RATE,
        )?));

        let err_fn = |err| {
            eprintln!("cpal capture stream error: {err}");
        };

        let make_handler = move |mono: &[f32],
                                 resampler: &Arc<Mutex<AudioResampler>>,
                                 cb: &PcmCallback| {
            if let Ok(mut r) = resampler.lock() {
                if let Ok(pcm16k) = r.push(mono) {
                    if !pcm16k.is_empty() {
                        cb(&pcm16k);
                    }
                }
            }
        };

        let stream = match sample_format {
            cpal::SampleFormat::F32 => {
                let resampler = Arc::clone(&resampler);
                let cb = Arc::clone(&on_pcm_16k);
                device
                    .build_input_stream(
                        config,
                        move |data: &[f32], _| {
                            let mono = downmix_to_mono(data, channels);
                            make_handler(&mono, &resampler, &cb);
                        },
                        err_fn,
                        None,
                    )
                    .map_err(|e| VoiceError::Audio(e.to_string()))?
            }
            cpal::SampleFormat::I16 => {
                let resampler = Arc::clone(&resampler);
                let cb = Arc::clone(&on_pcm_16k);
                device
                    .build_input_stream(
                        config,
                        move |data: &[i16], _| {
                            let floats: Vec<f32> =
                                data.iter().map(|&s| f32::from(s) / 32768.0).collect();
                            let mono = downmix_to_mono(&floats, channels);
                            make_handler(&mono, &resampler, &cb);
                        },
                        err_fn,
                        None,
                    )
                    .map_err(|e| VoiceError::Audio(e.to_string()))?
            }
            other => {
                return Err(VoiceError::Audio(format!(
                    "unsupported cpal input sample format {other:?}"
                )));
            }
        };

        stream
            .play()
            .map_err(|e| VoiceError::Audio(e.to_string()))?;

        Ok(Box::new(CpalCaptureHandle {
            device_id: device_id.to_string(),
            format,
            _stream: stream,
        }))
    }

    fn open_playback(&self, device_id: Option<&str>) -> Result<Box<dyn PlaybackHandle>> {
        let device = self.find_output(device_id)?;
        let supported = device
            .default_output_config()
            .map_err(|e| VoiceError::Audio(e.to_string()))?;
        let sample_format = supported.sample_format();
        let config: cpal::StreamConfig = supported.into();
        let sample_rate = config.sample_rate;
        let channels = config.channels as usize;
        let queue: Arc<Mutex<VecDeque<f32>>> = Arc::new(Mutex::new(VecDeque::new()));
        let err_fn = |err| {
            eprintln!("cpal playback stream error: {err}");
        };

        let stream = match sample_format {
            cpal::SampleFormat::F32 => {
                let q = Arc::clone(&queue);
                device
                    .build_output_stream(
                        config,
                        move |out: &mut [f32], _| {
                            let mut guard = q.lock().unwrap();
                            for slot in out.iter_mut() {
                                *slot = guard.pop_front().unwrap_or(0.0);
                            }
                        },
                        err_fn,
                        None,
                    )
                    .map_err(|e| VoiceError::Audio(e.to_string()))?
            }
            cpal::SampleFormat::I16 => {
                let q = Arc::clone(&queue);
                device
                    .build_output_stream(
                        config,
                        move |out: &mut [i16], _| {
                            let mut guard = q.lock().unwrap();
                            for slot in out.iter_mut() {
                                let s = guard.pop_front().unwrap_or(0.0);
                                *slot = (s.clamp(-1.0, 1.0) * 32767.0).round() as i16;
                            }
                        },
                        err_fn,
                        None,
                    )
                    .map_err(|e| VoiceError::Audio(e.to_string()))?
            }
            other => {
                return Err(VoiceError::Audio(format!(
                    "unsupported cpal output sample format {other:?}"
                )));
            }
        };

        stream
            .play()
            .map_err(|e| VoiceError::Audio(e.to_string()))?;

        Ok(Box::new(CpalPlaybackHandle {
            sample_rate,
            channels,
            queue,
            _stream: stream,
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::f32::consts::PI;
    use tempfile::TempDir;

    fn sine(rate: u32, secs: f32) -> Vec<f32> {
        let n = (rate as f32 * secs).round() as usize;
        (0..n)
            .map(|i| (2.0 * PI * 440.0 * i as f32 / rate as f32).sin() * 0.4)
            .collect()
    }

    #[test]
    fn file_backend_captures_48k_wav_to_16k_and_plays_24k_to_wav() {
        let dir = TempDir::new().unwrap();
        let in_wav = dir.path().join("mic_48k.wav");
        let out_wav = dir.path().join("speaker_48k.wav");
        write_wav_mono(&in_wav, &sine(48_000, 0.5), 48_000).unwrap();

        let backend = Arc::new(FileAudioBackend::new(48_000));
        backend
            .add_input_wav("mic-1", "Test Mic", &in_wav, true)
            .unwrap();
        backend.set_playback_wav_path(&out_wav);

        let captured = Arc::new(Mutex::new(Vec::<f32>::new()));
        let captured_clone = Arc::clone(&captured);
        let mut session = CaptureSession::new(
            backend.clone(),
            None,
            Arc::new(move |pcm| captured_clone.lock().unwrap().extend_from_slice(pcm)),
        );
        session.start().unwrap();
        let got = captured.lock().unwrap().len();
        assert!((got as isize - 8_000).abs() <= 64, "got {got} samples");
        session.stop();

        // Simulate 24 kHz Kokoro TTS playback into a 48 kHz output stream.
        let mut pb = backend.open_playback(None).unwrap();
        pb.write_samples(&sine(24_000, 0.25), 24_000).unwrap();
        pb.finish().unwrap();

        let (played, rate) = read_wav_mono(&out_wav).unwrap();
        assert_eq!(rate, 48_000);
        assert!((played.len() as isize - 12_000).abs() <= 64);
    }

    #[test]
    fn capture_session_handles_format_change_unplug_and_loss() {
        let backend = Arc::new(FileAudioBackend::new(48_000));
        backend.add_input_samples(
            AudioDeviceInfo {
                id: "bt-headset".into(),
                name: "Bluetooth Headset".into(),
                is_input: true,
                is_output: false,
                is_built_in: false,
                is_virtual: false,
                is_bluetooth: true,
                format: Some(CaptureFormat {
                    sample_rate: 48_000,
                    channels: 2,
                }),
            },
            sine(48_000, 0.2),
            true,
        );
        backend.add_input_samples(
            AudioDeviceInfo {
                id: "builtin-mic".into(),
                name: "Built-in Microphone".into(),
                is_input: true,
                is_output: false,
                is_built_in: true,
                is_virtual: false,
                is_bluetooth: false,
                format: Some(CaptureFormat {
                    sample_rate: 44_100,
                    channels: 1,
                }),
            },
            sine(44_100, 0.2),
            false,
        );

        let captured = Arc::new(Mutex::new(Vec::<f32>::new()));
        let cb_buf = Arc::clone(&captured);
        let mut session = CaptureSession::new(
            backend.clone(),
            None,
            Arc::new(move |pcm| cb_buf.lock().unwrap().extend_from_slice(pcm)),
        );
        session.start().unwrap();
        assert_eq!(session.active_device_id(), Some("bt-headset"));

        // 1. Bluetooth headset drops into 16 kHz mono HFP profile mid-listen.
        let t0 = Instant::now();
        backend.change_input_format(
            "bt-headset",
            Some(CaptureFormat {
                sample_rate: 16_000,
                channels: 1,
            }),
            Some(sine(16_000, 0.2)),
        );
        let r1 = session.reconcile_device_change(t0).unwrap();
        assert_eq!(
            r1,
            CaptureResponse::Reformat(CaptureFormat {
                sample_rate: 16_000,
                channels: 1
            })
        );
        assert_eq!(session.reformats, 1);

        // 2. Bluetooth headset is unplugged -> session switches automatically to built-in mic.
        backend.remove_input("bt-headset");
        let r2 = session
            .reconcile_device_change(t0 + Duration::from_millis(200))
            .unwrap();
        assert_eq!(r2, CaptureResponse::Reopen("builtin-mic".into()));
        assert_eq!(session.active_device_id(), Some("builtin-mic"));
        assert_eq!(session.reopens, 1);

        // 3. Last microphone disappears -> CaptureFailure::Lost.
        backend.remove_input("builtin-mic");
        let err = session
            .reconcile_device_change(t0 + Duration::from_millis(400))
            .unwrap_err();
        assert_eq!(err, CaptureFailure::Lost);
        assert!(session.active_device_id().is_none());
        // Audio from all three stretches was delivered seamlessly as 16 kHz mono.
        assert!(captured.lock().unwrap().len() > 6_000);
    }

    #[test]
    fn flap_limiter_stops_unstable_device() {
        let mut flaps = FlapLimiter::new(3, Duration::from_secs(10));
        let t = Instant::now();
        assert!(flaps.record_at(t));
        assert!(flaps.record_at(t + Duration::from_secs(1)));
        assert!(flaps.record_at(t + Duration::from_secs(2)));
        assert!(!flaps.record_at(t + Duration::from_secs(3)));
        // After window elapses, events expire.
        assert!(flaps.record_at(t + Duration::from_secs(15)));
    }

    #[test]
    fn signal_meter_distinguishes_silence_from_live_audio() {
        let mut meter = SignalMeter::default();
        assert_eq!(meter.signal(), SignalState::None);
        meter.add(&[0.0; 256]);
        assert_eq!(meter.signal(), SignalState::DigitalSilence);
        meter.add(&[0.01; 256]);
        assert_eq!(meter.signal(), SignalState::Live);
        assert!(meter.level() > 0.0);
    }
}
