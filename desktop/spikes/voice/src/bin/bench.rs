//! Phase-1 voice benchmark binary for PixelZen (Windows, Linux, and macOS).
//!
//! Uses files and [`zen_voice::audio::FileAudioBackend`] exclusively — never opens a real
//! microphone or speaker.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use clap::Parser;
use serde::Serialize;
use sysinfo::{Pid, ProcessRefreshKind, ProcessesToUpdate, System};

use zen_voice::audio::{
    read_wav_16k, write_wav_mono, AudioBackend, CaptureSession, FileAudioBackend,
};
use zen_voice::models::{
    ensure_all_models, ensure_clip, ALL_MODELS, PUBLIC_CLIPS,
};
use zen_voice::resampler::{resample_mono, TARGET_SAMPLE_RATE};
use zen_voice::stt::{
    percentile, simulate_live_words, LiveSimulationReport, ParakeetStt,
};
use zen_voice::tts::{KokoroTts, TtsTimingReport, DEFAULT_VOICE};
use zen_voice::vad::{EndOfSpeech, SileroVad, VadConfig, SILERO_WINDOW_SAMPLES};
use zen_voice::wer::{compute_wer, WerReport};

#[derive(Parser, Debug)]
#[command(name = "bench", about = "PixelZen on-device voice spike benchmark")]
struct Args {
    /// Directory where models and temporary benchmark clips are downloaded and cached.
    #[arg(long, default_value = "./models")]
    models_dir: PathBuf,

    /// Path to write machine-readable benchmark results JSON.
    #[arg(long, default_value = "results.json")]
    out: PathBuf,

    /// Number of timed STT runs per clip for p50/p90 statistics.
    #[arg(long, default_value_t = 20)]
    runs: usize,

    /// Only download, verify SHA-256, and unpack models/clips without running benchmarks.
    #[arg(long)]
    download_only: bool,

    /// Skip downloading public LibriSpeech / Indian-English clips (offline mode).
    #[arg(long)]
    skip_public_clips: bool,
}

#[derive(Debug, Serialize)]
struct MachineInfo {
    os: String,
    arch: String,
    cpu_brand: String,
    physical_cores: usize,
    logical_cores: usize,
    total_memory_mb: u64,
}

#[derive(Debug, Serialize)]
struct MemorySnapshot {
    rss_baseline_mb: f64,
    rss_after_kokoro_mb: f64,
    rss_after_parakeet_mb: f64,
    rss_after_vad_mb: f64,
    rss_peak_mb: f64,
}

#[derive(Debug, Serialize)]
struct LoadTimesMs {
    kokoro_ms: f64,
    parakeet_default_ms: f64,
    silero_vad_ms: f64,
}

#[derive(Debug, Serialize)]
struct ClipBenchResult {
    clip_id: String,
    label: String,
    source: String,
    accent: String,
    license: String,
    audio_secs: f64,
    threads: i32,
    runs: usize,
    p50_ms: f64,
    p90_ms: f64,
    mean_ms: f64,
    min_ms: f64,
    max_ms: f64,
    rtf_p50: f64,
    rtf_p90: f64,
    reference: String,
    transcript: String,
    wer: WerReport,
}

#[derive(Debug, Serialize)]
struct ThreadSweepEntry {
    threads: i32,
    parakeet_load_ms: f64,
    clips: Vec<ClipBenchResult>,
}

#[derive(Debug, Serialize)]
struct LiveBenchEntry {
    clip_id: String,
    threads: i32,
    report: LiveSimulationReport,
    live_wer: WerReport,
}

#[derive(Debug, Serialize)]
struct VadBenchResult {
    chunks_processed: usize,
    chunk_window_samples: usize,
    mean_chunk_us: f64,
    p90_chunk_us: f64,
    segments_detected: usize,
    expected_segments: usize,
    detected_speech_secs: f64,
    end_of_speech_triggered: bool,
}

#[derive(Debug, Serialize)]
struct FakePipelineCheck {
    passed: bool,
    captured_16k_samples: usize,
    transcript: String,
    played_48k_samples: usize,
}

#[derive(Debug, Serialize)]
struct BenchReport {
    schema_version: u32,
    machine: MachineInfo,
    models: Vec<serde_json::Value>,
    load_times_ms: LoadTimesMs,
    memory_mb: MemorySnapshot,
    tts_three_sentences: TtsTimingReport,
    stt_thread_sweep: Vec<ThreadSweepEntry>,
    stt_public_clips: Vec<ClipBenchResult>,
    live_words_sweep: Vec<LiveBenchEntry>,
    vad_bench: VadBenchResult,
    fake_pipeline_check: FakePipelineCheck,
}

struct PreparedClip {
    id: String,
    label: String,
    source: String,
    accent: String,
    license: String,
    reference: String,
    samples_16k: Vec<f32>,
}

fn current_rss_mb(sys: &mut System, pid: Pid) -> f64 {
    sys.refresh_processes_specifics(
        ProcessesToUpdate::Some(&[pid]),
        true,
        ProcessRefreshKind::nothing().with_memory(),
    );
    sys.process(pid)
        .map(|p| p.memory() as f64 / (1024.0 * 1024.0))
        .unwrap_or(0.0)
}

fn collect_machine_info(sys: &mut System) -> MachineInfo {
    sys.refresh_cpu_all();
    sys.refresh_memory();
    let cpu_brand = sys
        .cpus()
        .first()
        .map(|c| c.brand().trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "unknown".into());
    let logical_cores = sys.cpus().len().max(1);
    let physical_cores = System::physical_core_count().unwrap_or(logical_cores);
    MachineInfo {
        os: std::env::consts::OS.to_string(),
        arch: std::env::consts::ARCH.to_string(),
        cpu_brand,
        physical_cores,
        logical_cores,
        total_memory_mb: sys.total_memory() / (1024 * 1024),
    }
}

fn thread_sweep_counts(logical_cores: usize) -> Vec<i32> {
    let all = (logical_cores as i32).max(1);
    let mut counts = Vec::new();
    for candidate in [2, 4, all] {
        let clamped = candidate.min(all).max(1);
        if !counts.contains(&clamped) {
            counts.push(clamped);
        }
    }
    counts
}

fn synthesize_clip_16k(tts: &KokoroTts, text: &str) -> zen_voice::Result<Vec<f32>> {
    let mut samples_24k = Vec::new();
    tts.synthesize_sentences(text, DEFAULT_VOICE, 1.0, |chunk| {
        samples_24k.extend_from_slice(&chunk.samples);
    })?;
    resample_mono(&samples_24k, tts.sample_rate(), TARGET_SAMPLE_RATE)
}

fn bench_clip(
    stt: &ParakeetStt,
    clip: &PreparedClip,
    runs: usize,
) -> zen_voice::Result<ClipBenchResult> {
    let audio_secs = clip.samples_16k.len() as f64 / f64::from(TARGET_SAMPLE_RATE);
    // Warm up once before timing so ONNX Runtime memory arenas are initialized.
    let warmup = stt.transcribe(&clip.samples_16k)?;
    let mut times_ms = Vec::with_capacity(runs);
    let mut last_text = warmup.text;

    for _ in 0..runs.max(1) {
        let res = stt.transcribe(&clip.samples_16k)?;
        times_ms.push(res.inference_ms);
        last_text = res.text;
    }

    let p50 = percentile(&times_ms, 50.0);
    let p90 = percentile(&times_ms, 90.0);
    let mean = times_ms.iter().sum::<f64>() / times_ms.len() as f64;
    let min = times_ms.iter().copied().fold(f64::INFINITY, f64::min);
    let max = times_ms.iter().copied().fold(0.0f64, f64::max);
    let wer = compute_wer(&clip.reference, &last_text);

    Ok(ClipBenchResult {
        clip_id: clip.id.clone(),
        label: clip.label.clone(),
        source: clip.source.clone(),
        accent: clip.accent.clone(),
        license: clip.license.clone(),
        audio_secs,
        threads: stt.num_threads(),
        runs: times_ms.len(),
        p50_ms: p50,
        p90_ms: p90,
        mean_ms: mean,
        min_ms: min,
        max_ms: max,
        rtf_p50: if audio_secs > 0.0 {
            (p50 / 1000.0) / audio_secs
        } else {
            0.0
        },
        rtf_p90: if audio_secs > 0.0 {
            (p90 / 1000.0) / audio_secs
        } else {
            0.0
        },
        reference: clip.reference.clone(),
        transcript: last_text,
        wer,
    })
}

fn run_vad_bench(
    vad_path: &Path,
    clip_2s: &[f32],
    clip_5s: &[f32],
) -> zen_voice::Result<(f64, VadBenchResult)> {
    let load_start = Instant::now();
    let mut vad = SileroVad::load(vad_path, VadConfig::default())?;
    let load_ms = load_start.elapsed().as_secs_f64() * 1000.0;

    // Compose: 1.0 s silence + 2 s speech + 1.2 s silence + 5 s speech + 1.2 s silence.
    let mut stream = Vec::new();
    stream.resize(16_000, 0.0);
    stream.extend_from_slice(clip_2s);
    stream.resize(stream.len() + 19_200, 0.0);
    stream.extend_from_slice(clip_5s);
    stream.resize(stream.len() + 19_200, 0.0);

    let mut chunk_times_us = Vec::new();
    let mut segments = Vec::new();
    let mut ended_speech_count = 0usize;

    for chunk in stream.chunks(SILERO_WINDOW_SAMPLES) {
        let t0 = Instant::now();
        let ev = vad.accept_chunk(chunk);
        chunk_times_us.push(t0.elapsed().as_secs_f64() * 1_000_000.0);
        if ev.ended_speech {
            ended_speech_count += 1;
        }
        segments.extend(ev.finished_segments);
    }
    segments.extend(vad.flush());

    let eos_ok = ended_speech_count >= 1
        && EndOfSpeech::is_done(
            vad.has_heard_speech(),
            vad.silence_since_speech().as_secs_f64(),
            "Open my last downloads document.",
            0.8,
            true,
        );

    let mean_us = chunk_times_us.iter().sum::<f64>() / chunk_times_us.len().max(1) as f64;
    let p90_us = percentile(&chunk_times_us, 90.0);

    Ok((
        load_ms,
        VadBenchResult {
            chunks_processed: chunk_times_us.len(),
            chunk_window_samples: SILERO_WINDOW_SAMPLES,
            mean_chunk_us: mean_us,
            p90_chunk_us: p90_us,
            segments_detected: segments.len(),
            expected_segments: 2,
            detected_speech_secs: vad.speech_duration().as_secs_f64(),
            end_of_speech_triggered: eos_ok,
        },
    ))
}

fn run_fake_pipeline_check(
    models_dir: &Path,
    stt: &ParakeetStt,
    tts: &KokoroTts,
    clip_2s_16k: &[f32],
) -> zen_voice::Result<FakePipelineCheck> {
    // Write a 48 kHz WAV to simulate a desktop microphone, capture via FileAudioBackend,
    // transcribe with Parakeet, synthesize reply with Kokoro, and play into FileAudioBackend.
    let tmp_wav = models_dir.join("_fake_mic_48k.wav");
    let mic_48k = resample_mono(clip_2s_16k, TARGET_SAMPLE_RATE, 48_000)?;
    write_wav_mono(&tmp_wav, &mic_48k, 48_000)?;

    let backend = Arc::new(FileAudioBackend::new(48_000));
    backend.add_input_wav("fake-mic-0", "Simulated USB Mic", &tmp_wav, true)?;

    let captured = Arc::new(Mutex::new(Vec::<f32>::new()));
    let cap_clone = Arc::clone(&captured);
    let mut session = CaptureSession::new(
        backend.clone(),
        None,
        Arc::new(move |pcm| cap_clone.lock().unwrap().extend_from_slice(pcm)),
    );
    session.start()?;
    session.stop();
    let _ = fs::remove_file(&tmp_wav);

    let captured_samples = captured.lock().unwrap().clone();
    let transcript = stt.transcribe(&captured_samples)?.text;

    let mut playback = backend.open_playback(None)?;
    tts.synthesize_sentences("Got it. Done.", DEFAULT_VOICE, 1.0, |chunk| {
        let _ = playback.write_samples(&chunk.samples, chunk.sample_rate);
    })?;
    playback.finish()?;
    let played = backend.played_samples();

    Ok(FakePipelineCheck {
        passed: !transcript.is_empty() && !played.is_empty(),
        captured_16k_samples: captured_samples.len(),
        transcript,
        played_48k_samples: played.len(),
    })
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args = Args::parse();
    let mut sys = System::new_all()?;
    let pid = Pid::from_u32(std::process::id());
    let machine = collect_machine_info(&mut sys);

    println!(
        "PixelZen voice spike bench | {} {} | {} ({} phys / {} logical cores, {} MB RAM)",
        machine.os,
        machine.arch,
        machine.cpu_brand,
        machine.physical_cores,
        machine.logical_cores,
        machine.total_memory_mb
    );

    println!("Ensuring models in {} ...", args.models_dir.display());
    let installed = ensure_all_models(&args.models_dir)?;

    let clips_dir = args.models_dir.join("clips");
    let mut downloaded_public_clips = Vec::new();
    if !args.skip_public_clips {
        for clip in PUBLIC_CLIPS {
            println!("Ensuring public clip {} ({}) ...", clip.id, clip.license);
            match ensure_clip(clip, &clips_dir) {
                Ok(path) => downloaded_public_clips.push((clip, path)),
                Err(err) => {
                    eprintln!("warning: could not fetch public clip {}: {err}", clip.id);
                }
            }
        }
    }

    if args.download_only {
        println!("Download and verification complete.");
        return Ok(());
    }

    let rss_baseline_mb = current_rss_mb(&mut sys, pid);
    let mut rss_peak_mb = rss_baseline_mb;
    let default_threads = (machine.logical_cores as i32).clamp(1, 4);

    // 1. Load Kokoro-82M v1.0 int8 and benchmark sentence-by-sentence TTS (3 sentences).
    println!("Loading Kokoro-82M (threads={default_threads}) ...");
    let t_kokoro = Instant::now();
    let tts = KokoroTts::load(&installed.kokoro_dir, default_threads)?;
    let kokoro_load_ms = t_kokoro.elapsed().as_secs_f64() * 1000.0;
    let rss_after_kokoro_mb = current_rss_mb(&mut sys, pid);
    rss_peak_mb = rss_peak_mb.max(rss_after_kokoro_mb);

    // Warm up Kokoro once before timing TTFA.
    let _ = tts.synthesize_once("Hi.", DEFAULT_VOICE.sid, 1.0)?;

    let three_sentences = "Done moving your files into the new folder. Your calendar is clear until two o'clock this afternoon. Let me know if you want me to send the summary email now.";
    let tts_report = tts.synthesize_sentences(three_sentences, DEFAULT_VOICE, 1.0, |_| {})?;
    println!(
        "Kokoro TTS (af_heart, sid={}, sentences={}): TTFA={:.1} ms | total={:.1} ms | audio={:.2} s | RTF={:.3}",
        tts_report.sid,
        tts_report.sentences,
        tts_report.time_to_first_sound_ms,
        tts_report.total_synth_ms,
        tts_report.audio_duration_secs,
        tts_report.rtf
    );

    // 2. Synthesize ~2 s, ~5 s, and ~15 s synthetic benchmark clips with Kokoro itself
    //    (in-vocabulary words so WER reflects Parakeet accuracy rather than Kokoro lexicon OOV).
    let text_2s = "Turn on dark mode right now.";
    let text_5s = "Open my last document and summarize the key budget numbers for the fourth quarter.";
    let text_15s = "Move all images on my desktop into a new folder called Archive, then check my calendar for tomorrow morning. Find direct flights to Bangalore next Friday in Chrome, and remember that I prefer window seats whenever they are available. Finally, reply to the team email saying I will be there at six.";

    let synth_specs = [
        ("kokoro-2s", "Kokoro synthetic ~2 s", text_2s),
        ("kokoro-5s", "Kokoro synthetic ~5 s", text_5s),
        ("kokoro-15s", "Kokoro synthetic ~15 s", text_15s),
    ];

    let mut synth_clips = Vec::new();
    for (id, label, text) in synth_specs {
        let samples_16k = synthesize_clip_16k(&tts, text)?;
        let secs = samples_16k.len() as f64 / f64::from(TARGET_SAMPLE_RATE);
        println!("Synthesized {id}: {secs:.2} s ({} samples @ 16 kHz)", samples_16k.len());
        synth_clips.push(PreparedClip {
            id: id.to_string(),
            label: label.to_string(),
            source: "kokoro-int8-multi-lang-v1_0 (af_heart)".into(),
            accent: "en-US (synthetic)".into(),
            license: "Apache-2.0".into(),
            reference: text.to_string(),
            samples_16k,
        });
    }

    // 3. Load and resample public-domain / CC recordings.
    let mut public_prepared = Vec::new();
    for (spec, path) in &downloaded_public_clips {
        match read_wav_16k(path) {
            Ok(samples_16k) => {
                let secs = samples_16k.len() as f64 / f64::from(TARGET_SAMPLE_RATE);
                println!("Loaded public clip {}: {secs:.2} s", spec.id);
                public_prepared.push(PreparedClip {
                    id: spec.id.to_string(),
                    label: spec.label.to_string(),
                    source: spec.attribution.to_string(),
                    accent: spec.accent.to_string(),
                    license: spec.license.to_string(),
                    reference: spec.reference_text.to_string(),
                    samples_16k,
                });
            }
            Err(err) => {
                eprintln!("warning: failed reading public clip {}: {err}", spec.id);
            }
        }
    }

    // 4. STT thread sweep: 2, 4, and all logical cores on the 2 s, 5 s, and 15 s clips (20 runs each).
    let sweep_threads = thread_sweep_counts(machine.logical_cores);
    let mut stt_thread_sweep = Vec::new();
    let mut parakeet_default_load_ms = 0.0;
    let mut rss_after_parakeet_mb = rss_after_kokoro_mb;

    for &threads in &sweep_threads {
        println!("Loading Parakeet v3 int8 (threads={threads}) ...");
        let t_load = Instant::now();
        let stt = ParakeetStt::load(&installed.parakeet_dir, threads)?;
        let load_ms = t_load.elapsed().as_secs_f64() * 1000.0;
        let rss_now = current_rss_mb(&mut sys, pid);
        rss_peak_mb = rss_peak_mb.max(rss_now);
        if threads == default_threads || parakeet_default_load_ms == 0.0 {
            parakeet_default_load_ms = load_ms;
            rss_after_parakeet_mb = rss_now;
        }

        let mut clip_results = Vec::new();
        for clip in &synth_clips {
            let res = bench_clip(&stt, clip, args.runs)?;
            println!(
                "  [t={threads}] {:12} ({:5.2} s) | p50={:6.1} ms | p90={:6.1} ms | RTF={:.3} | WER={:.3}",
                res.clip_id, res.audio_secs, res.p50_ms, res.p90_ms, res.rtf_p50, res.wer.wer
            );
            clip_results.push(res);
        }

        stt_thread_sweep.push(ThreadSweepEntry {
            threads,
            parakeet_load_ms: load_ms,
            clips: clip_results,
        });
    }

    // 5. Public clips + live-words sweep + fake audio pipeline check at `default_threads`.
    let stt_default = ParakeetStt::load(&installed.parakeet_dir, default_threads)?;
    rss_peak_mb = rss_peak_mb.max(current_rss_mb(&mut sys, pid));

    let mut stt_public_clips = Vec::new();
    for clip in &public_prepared {
        let res = bench_clip(&stt_default, clip, args.runs)?;
        println!(
            "  [public t={default_threads}] {:14} ({:5.2} s) | p50={:6.1} ms | p90={:6.1} ms | RTF={:.3} | WER={:.3} | text={:?}",
            res.clip_id, res.audio_secs, res.p50_ms, res.p90_ms, res.rtf_p50, res.wer.wer, res.transcript
        );
        stt_public_clips.push(res);
    }

    // 6. Live-words re-transcription sweep on 5 s and 15 s clips every N ms.
    let mut live_words_sweep = Vec::new();
    for clip in [&synth_clips[1], &synth_clips[2]] {
        for &interval_ms in &[400u64, 600, 800, 1000] {
            let report = simulate_live_words(&stt_default, &clip.samples_16k, interval_ms, 10.0)?;
            let live_wer = compute_wer(&clip.reference, &report.final_live_text);
            println!(
                "  [live {:10} N={:4} ms] ticks={:2} cuts={} total={:6.1} ms duty={:.2}x tick_p50={:5.1} ms tick_p90={:5.1} ms WER={:.3}",
                clip.id,
                interval_ms,
                report.num_ticks,
                report.num_stretch_cuts,
                report.total_compute_ms,
                report.cpu_duty_cycle,
                report.tick_p50_ms,
                report.tick_p90_ms,
                live_wer.wer
            );
            live_words_sweep.push(LiveBenchEntry {
                clip_id: clip.id.clone(),
                threads: default_threads,
                report,
                live_wer,
            });
        }
    }

    // 7. Silero VAD benchmark.
    let (silero_vad_load_ms, vad_bench) = run_vad_bench(
        &installed.silero_vad_path,
        &synth_clips[0].samples_16k,
        &synth_clips[1].samples_16k,
    )?;
    let rss_after_vad_mb = current_rss_mb(&mut sys, pid);
    rss_peak_mb = rss_peak_mb.max(rss_after_vad_mb);
    println!(
        "Silero VAD: load={:.1} ms | chunks={} | mean={:.1} us/chunk | p90={:.1} us/chunk | segments={}/{} | eos={}",
        silero_vad_load_ms,
        vad_bench.chunks_processed,
        vad_bench.mean_chunk_us,
        vad_bench.p90_chunk_us,
        vad_bench.segments_detected,
        vad_bench.expected_segments,
        vad_bench.end_of_speech_triggered
    );

    // 8. End-to-end fake audio pipeline check (never touches real mic/speakers).
    let fake_pipeline_check =
        run_fake_pipeline_check(&args.models_dir, &stt_default, &tts, &synth_clips[0].samples_16k)?;
    println!(
        "Fake audio pipeline: passed={} | captured={} samples | played={} samples | transcript={:?}",
        fake_pipeline_check.passed,
        fake_pipeline_check.captured_16k_samples,
        fake_pipeline_check.played_48k_samples,
        fake_pipeline_check.transcript
    );

    let report = BenchReport {
        schema_version: 1,
        machine,
        models: ALL_MODELS
            .iter()
            .map(|m| serde_json::to_value(m).unwrap())
            .collect(),
        load_times_ms: LoadTimesMs {
            kokoro_ms: kokoro_load_ms,
            parakeet_default_ms: parakeet_default_load_ms,
            silero_vad_ms: silero_vad_load_ms,
        },
        memory_mb: MemorySnapshot {
            rss_baseline_mb,
            rss_after_kokoro_mb,
            rss_after_parakeet_mb,
            rss_after_vad_mb,
            rss_peak_mb,
        },
        tts_three_sentences: tts_report,
        stt_thread_sweep,
        stt_public_clips,
        live_words_sweep,
        vad_bench,
        fake_pipeline_check,
    };

    if let Some(parent) = args.out.parent() {
        if !parent.as_os_str().is_empty() {
            fs::create_dir_all(parent)?;
        }
    }
    fs::write(&args.out, serde_json::to_string_pretty(&report)?)?;
    println!("Wrote benchmark results to {}", args.out.display());
    Ok(())
}
