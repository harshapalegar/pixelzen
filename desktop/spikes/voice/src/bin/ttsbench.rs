//! TTS-only benchmark: time to first sound and real-time factor for one Kokoro model folder.
//! Usage: ttsbench <model_dir> [threads] [runs]
use std::path::PathBuf;
use std::time::Instant;
use zen_voice::tts::{KokoroTts, DEFAULT_VOICE};

const REPLY: &str = "Done. I moved fourteen screenshots into your Screenshots folder. Let me know if you want them sorted by date too.";

fn pct(v: &mut [f64], p: f64) -> f64 {
    v.sort_by(|a, b| a.partial_cmp(b).unwrap());
    v[((v.len() - 1) as f64 * p).round() as usize]
}

fn main() -> zen_voice::Result<()> {
    let mut args = std::env::args().skip(1);
    let dir = PathBuf::from(args.next().expect("model_dir"));
    let threads: i32 = args.next().map(|s| s.parse().unwrap()).unwrap_or(4);
    let runs: usize = args.next().map(|s| s.parse().unwrap()).unwrap_or(5);

    let t = Instant::now();
    let tts = KokoroTts::load(&dir, threads)?;
    println!("load {:.0} ms (threads={threads})", t.elapsed().as_secs_f64() * 1000.0);
    let _ = tts.synthesize_once("Hi.", DEFAULT_VOICE.sid, 1.0)?;

    let (mut ttfa, mut rtf) = (Vec::new(), Vec::new());
    for _ in 0..runs {
        let r = tts.synthesize_sentences(REPLY, DEFAULT_VOICE, 1.0, |_| {})?;
        ttfa.push(r.time_to_first_sound_ms);
        rtf.push(r.rtf);
    }
    println!(
        "first sound p50 {:.0} ms p90 {:.0} ms | RTF p50 {:.3} p90 {:.3}",
        pct(&mut ttfa.clone(), 0.5),
        pct(&mut ttfa, 0.9),
        pct(&mut rtf.clone(), 0.5),
        pct(&mut rtf, 0.9)
    );

    for short in ["Done.", "Got it, opening your calendar."] {
        let mut v = Vec::new();
        for _ in 0..runs {
            let t = Instant::now();
            let _ = tts.synthesize_once(short, DEFAULT_VOICE.sid, 1.0)?;
            v.push(t.elapsed().as_secs_f64() * 1000.0);
        }
        println!("{short:?} p50 {:.0} ms", pct(&mut v, 0.5));
    }

    // Dropped words: a word the lexicon lacks makes the clip shorter than the same sentence with a known word.
    for (a, b) in [("Open your downloads now.", "Open your documents now."), ("I sorted the screenshots.", "I sorted the pictures.")] {
        let la = tts.synthesize_once(a, DEFAULT_VOICE.sid, 1.0)?.len() as f64;
        let lb = tts.synthesize_once(b, DEFAULT_VOICE.sid, 1.0)?.len() as f64;
        let sr = tts.sample_rate() as f64;
        println!("{a:?} {:.2} s vs {b:?} {:.2} s", la / sr, lb / sr);
    }
    Ok(())
}
