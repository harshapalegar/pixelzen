# Voice Spike (Phase 1) — Result

> Status: native Apple M4 benchmark and cross-platform typechecks completed 16 Dec 2026. Windows x64, Windows arm64, and Ubuntu x64 runtime numbers await `.github/workflows/spike-voice.yml` CI execution.

## 1. Verdict against the plan

Target from `docs/zen/CROSS-PLATFORM-PLAN.md` §8: **Key up to final words, 5 s of speech, mid-range laptop: 700 ms.**

| Component | Target / Assumption | Measured on Apple M4 CPU (4 threads, ONNX Runtime CPU, no Neural Engine) | Verdict |
|---|---|---|---|
| **Parakeet TDT 0.6B v3 int8 (STT)** | 5 s speech → final words in **≤ 700 ms** on a mid-range laptop (plan §6 cited 17–30× RT on desktop CPUs) | **RTF 0.107–0.165** (~6.1×–9.3× real time): 4.40 s Kokoro clip = **725.2 ms p50** (769.7 ms p90); 4.83 s LibriSpeech 8k = **708.5 ms p50** (844.0 ms p90); 6.62 s LibriSpeech = **710.3 ms p50** (1080.9 ms p90). Note: host Mac was shared with other builders (`uptime` load avg ~9.4–11.8). | **Tight / likely misses 700 ms on a mid-range x86/ARM laptop.** On an Apple M4 under load, 5 s lands right around **540–825 ms**. A mid-range Windows/Linux laptop without AVX-512 will likely sit in the **0.8–1.5 s** range unless tail-only finalization from live reads is used (see §7) or a smaller model (`parakeet-tdt-0.6b-redux-int8` or `parakeet_tdt_transducer_110m-en-36000-int8`) is offered as a fallback. |
| **Kokoro-82M v1.0 int8 (TTS)** | Sentence-by-sentence, fast TTFA (Mac Core ML budget is < 400 ms) | Through `sherpa-onnx 2.0.4`: **RTF 1.2–1.7**, "Done." ~1.4 s. **Same model straight through ONNX Runtime 1.32: RTF 0.16–0.24, "Done." 217–324 ms** (see §7a). Lexicon-only tokenizing **silently drops words** (`downloads`, `screenshots`). | **Kokoro int8 is fine; sherpa-onnx's bundled runtime is the problem.** Phase 2 runs Kokoro through the `ort` crate and does its own tokenizing with a fallback for missing words. |
| **Silero VAD** | 16 kHz chunks, end of speech, ≤ 0.5% idle CPU | **11.0 ms** load, **141.0 µs mean / 143.6 µs p90** per 32 ms (512-sample) chunk (**0.44% of one core** active; ~0% with `QUIET_GATE`), **2/2 segments detected**, `EndOfSpeech` triggered cleanly. | **Pass.** |
| **Audio I/O (`cpal` + `rubato`)** | Trait + file-based fake, clean resampling, mid-listen device changes | 29/29 unit tests pass with `FileAudioBackend` (no hardware touched); 8 kHz → 16 kHz (`librispeech-8k`) achieved **0.000 WER**; 48 kHz → 16 kHz (`indian-en-1`) achieved **0.000 WER**; mid-listen format change, unplug fallback, loss, and flapping all tested. | **Pass** (real hardware devices remain unproven until tested on Windows/Linux machines). |

---

## 2. Verified models and public clips

### Models (verified from real downloaded files)

**Does Parakeet v3 int8 exist in sherpa-onnx format?** **Yes.** `k2-fsa/sherpa-onnx` publishes `sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2` under the `asr-models` release tag (and mirrors it at `csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8` on Hugging Face). It contains `encoder.int8.onnx` (653 MB), `decoder.int8.onnx` (11.8 MB), `joiner.int8.onnx` (6.4 MB), `tokens.txt` (94 KB), and `bpe.vocab`, and runs with `model_type = "nemo_transducer"`.

**Which Kokoro build has Zen's Mac voice?** `src/swift/text-to-speech/providers/kokoro-text-to-speech.swift` sets `defaultVoice = "af_heart"` ("Zen"), plus `af_bella` ("Breeze"), `am_fenrir` ("Ember"), and 7 other English voices. `kokoro-en-v0_19` does **not** include `af_heart` (it was added in Kokoro v1.0). `kokoro-int8-multi-lang-v1_0.tar.bz2` includes all 53+ voices with `af_heart` at **`sid = 3`**, `af_bella` at `sid = 2`, `am_fenrir` at `sid = 14`, and bundles `lexicon-us-en.txt` / `lexicon-gb-en.txt`.

| Model | URL | Size (bytes) | SHA-256 (computed from real file) | Licence |
|---|---|---|---|---|
| **Parakeet TDT 0.6B v3 int8** | `https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2` | 488,251,891 (465.6 MiB) | `a2bc508667e1016024d4a335627c1f3d866a0b9e70a2279fed299b18e756e3d1` | CC-BY-4.0 (NVIDIA weights); Apache-2.0 (sherpa-onnx export) |
| **Kokoro-82M v1.0 int8 (multilingual)** | `https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-int8-multi-lang-v1_0.tar.bz2` | 132,353,410 (126.2 MiB) | `72c347230107ef8a31098ec4d468a605244beef5f1ed00db97efa13518800653` | Apache-2.0 (hexgrad/Kokoro-82M weights & sherpa-onnx export) |
| **Silero VAD** | `https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx` | 643,854 (628.8 KiB) | `9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6` | MIT (Silero Team) |

### Public benchmark clips (downloaded on demand in CI/bench, never committed)

| Clip ID | Format & Length | Source & Licence | Size (bytes) | SHA-256 |
|---|---|---|---|---|
| `librispeech-0` | 16 kHz mono WAV, 6.62 s | LibriSpeech test-clean (Panayotov et al., OpenSLR SLR12, **CC-BY-4.0**), mirrored in `csukuangfj/sherpa-onnx-whisper-tiny.en/test_wavs/0.wav` | 212,044 | `6bc58a4efdf20daac252b6b1502632601a71efe0308f6757dc1eda34891a7e4f` |
| `librispeech-1` | 16 kHz mono WAV, 16.71 s | LibriSpeech test-clean (**CC-BY-4.0**), mirrored in `csukuangfj/sherpa-onnx-whisper-tiny.en/test_wavs/1.wav` | 534,924 | `5143a6ba93c4b274e2c4ac22deb75c2c48936c853f0519add1de828b6c79cc5a` |
| `librispeech-8k` | 8 kHz mono WAV, 4.83 s | LibriSpeech test-clean (**CC-BY-4.0**), mirrored in `csukuangfj/sherpa-onnx-whisper-tiny.en/test_wavs/8k.wav` | 77,244 | `f6f3c8b33e2534cdc154fe773ad2750f1f6a2ca5096179cdf037ae782456613e` |
| `indian-en-1` | 48 kHz mono WAV, 2.63 s | Wikimedia Commons / Lingua Libre Indian English (`adaptation to global warming`, **CC0-1.0**) | 252,716 | `d5da1b30f9bb3830b0dfd1ef97d6e7896a97809866b0ef4057de91b479035e99` |
| `indian-en-2` | 48 kHz mono WAV, 2.54 s | Wikimedia Commons / Lingua Libre Indian English (`HDFC Bank Tellapur branch`, **CC0-1.0**) | 244,012 | `91e3cd9709ca734e615f65430ced83004a6a265446081c95f89d3b2c75e82a6d` |

---

## 3. Benchmark numbers by machine

### Apple M4 (ran natively — files only, never mic or speakers)

- **Hardware**: Apple M4, 10 physical / 10 logical cores (4 P-cores + 6 E-cores), 16,384 MB RAM, macOS `aarch64`
- **Host caveat**: Shared build Mac; `uptime` load average was `9.42–11.75` during the run (another process held ~4 cores).
- **Binary size**: `target/release/bench` = **31 MiB** unstripped, statically linked (verified via `otool -L`: zero non-system dylibs).
- **Model load times**: Kokoro-82M `1160.4 ms`, Parakeet v3 int8 (4 threads) `1455.7 ms`, Silero VAD `11.0 ms`.
- **Process RSS memory**: baseline `15.6 MB` → after Kokoro `409.0 MB` → after Parakeet `1133.9 MB` → after VAD `870.9 MB` → peak `1265.2 MB`.

#### Parakeet TDT 0.6B v3 int8 — Thread sweep (20 runs each, Kokoro synthetic clips)

| Threads | Parakeet Load | Clip | Audio (s) | p50 (ms) | p90 (ms) | RTF (p50) | WER |
|---:|---:|---|---:|---:|---:|---:|---:|
| 2 | 1710.8 ms | `kokoro-2s` | 1.58 | 428.7 | 442.6 | 0.272 | 0.000 |
| 2 | 1710.8 ms | `kokoro-5s` | 4.40 | 1172.0 | 1289.1 | 0.266 | 0.000 |
| 2 | 1710.8 ms | `kokoro-15s` | 16.08 | 4201.7 | 4318.7 | 0.261 | 0.038 |
| **4** | **1455.7 ms** | **`kokoro-2s`** | **1.58** | **273.0** | **306.4** | **0.173** | **0.000** |
| **4** | **1455.7 ms** | **`kokoro-5s`** | **4.40** | **725.2** | **769.7** | **0.165** | **0.000** |
| **4** | **1455.7 ms** | **`kokoro-15s`** | **16.08** | **2483.9** | **2683.7** | **0.154** | **0.038** |
| 10 (all) | 1605.5 ms | `kokoro-2s` | 1.58 | 971.2 | 1191.5 | 0.616 | 0.000 |
| 10 (all) | 1605.5 ms | `kokoro-5s` | 4.40 | 1366.3 | 2236.0 | 0.310 | 0.000 |
| 10 (all) | 1605.5 ms | `kokoro-15s` | 16.08 | 3322.8 | 4472.9 | 0.207 | 0.038 |

> **Key thread finding**: `threads = 10` (all cores) was **2×–3.5× slower** than `threads = 4` on Apple M4's heterogeneous P+E cores. Defaulting to `min(physical_cores, 4)` avoids intra-op barrier contention on both Apple Silicon and Intel hybrid P+E laptops.

#### Parakeet TDT 0.6B v3 int8 — Public recordings (20 runs each, 4 threads)

| Clip | Accent / Rate | Audio (s) | p50 (ms) | p90 (ms) | RTF (p50) | WER | Transcript |
|---|---|---:|---:|---:|---:|---:|---|
| `librispeech-0` | en-US, 16 kHz | 6.62 | 710.3 | 1080.9 | 0.107 | **0.000** | *"After early nightfall the yellow lamps would light up here and there the squalid quarter of the brothels."* |
| `librispeech-1` | en-US, 16 kHz | 16.71 | 1789.1 | 1852.3 | 0.107 | **0.021** | Only diff: US *"dishonored"* vs UK *"dishonoured"* (1/48 words) |
| `librispeech-8k` | en-US, 8 kHz → 16 kHz (`rubato`) | 4.83 | 708.5 | 844.0 | 0.147 | **0.000** | *"Yet these thoughts affected Hester Prynne less with hope than apprehension."* |
| `indian-en-1` | en-IN, 48 kHz → 16 kHz (`rubato`) | 2.63 | 367.4 | 447.6 | 0.140 | **0.000** | *"Adaptation to global warming."* |
| `indian-en-2` | en-IN, 48 kHz → 16 kHz (`rubato`) | 2.54 | 366.8 | 420.9 | 0.144 | **1.000** | *"H. D F Bank Tallapur Branch."* vs *"HDFC Bank Tellapur branch"* (acronym + regional proper noun) |

#### Kokoro-82M v1.0 int8 — Three sentences (4 threads, `af_heart` sid=3, zero `espeak-ng-data` on disk)

- Text (split by `split_sentences(80, 140)` into chunk 0 = sentence 1 alone, chunk 1 = sentences 2+3 merged):
  - Chunk 0 (43 chars): **4040.0 ms** (**TTFA = 4040.0 ms**)
  - Chunk 1 (119 chars): **10136.4 ms**
  - Total: **14176.4 ms** for **8.21 s** of 24 kHz audio (**RTF = 1.727**)
- **OOV observation (first benchmark run)**: with `lexicon-us-en.txt` only and no `espeak-ng`, `sherpa-onnx` logged `OOV word skipped: 'screenshots'` and `OOV word skipped: 'downloads'` and omitted those words from speech.

#### Live-words re-transcription sweep (4 threads, `stretch_secs = 10.0`)

| Clip | Audio (s) | Interval `N` | Ticks | Stretch cuts | Total compute (ms) | CPU duty cycle | Tick p50 (ms) | Tick p90 (ms) | Final live WER |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `kokoro-5s` | 4.40 | 400 ms | 11 | 0 | 4435.1 | **1.01×** | 405.5 | 602.7 | 0.000 |
| `kokoro-5s` | 4.40 | 600 ms | 7 | 0 | 2808.9 | 0.64× | 445.7 | 571.7 | 0.000 |
| `kokoro-5s` | 4.40 | 800 ms | 5 | 0 | 2311.1 | 0.52× | 502.2 | 715.4 | 0.000 |
| `kokoro-5s` | 4.40 | 1000 ms | 4 | 0 | 1519.1 | **0.35×** | 329.1 | 559.3 | 0.000 |
| `kokoro-15s` | 16.08 | 400 ms | 40 | 2 | 39145.8 | **2.43×** | 1051.2 | 1494.2 | 0.019 |
| `kokoro-15s` | 16.08 | 600 ms | 26 | 2 | 26201.5 | 1.63× | 1086.3 | 1566.1 | 0.019 |
| `kokoro-15s` | 16.08 | 800 ms | 20 | 2 | 19139.1 | 1.19× | 964.2 | 1433.2 | 0.019 |
| `kokoro-15s` | 16.08 | 1000 ms | 16 | 2 | 16252.4 | **1.01×** | 1089.7 | 1546.9 | 0.019 |

#### Silero VAD & Fake-Audio Pipeline

- **Silero VAD**: 294 × 512-sample (32 ms) chunks, **141.0 µs mean / 143.6 µs p90** per chunk, **2/2** speech segments detected, `end_of_speech_triggered = true`.
- **Fake audio pipeline (`FileAudioBackend`, 48 kHz WAV → `rubato` 16 kHz → Parakeet → Kokoro → 48 kHz playback)**: `passed = true`, captured 25,206 samples, transcript `"Turn on dark mode right now."`, played 40,544 samples.

### Windows x64 (`windows-2025`), Windows arm64 (`windows-11-arm`), Linux x64 (`ubuntu-24.04`)

- **Cross-check status (ran locally on Mac)**:
  - `DOCS_RS=1 cargo check --target x86_64-pc-windows-msvc --all-targets`: **passed**
  - `DOCS_RS=1 cargo check --target aarch64-pc-windows-msvc --all-targets`: **passed**
  - `x86_64-unknown-linux-gnu` check requires Linux `libasound2-dev` (`alsa-sys`) + OpenSSL headers; tested natively in CI (`ubuntu-24.04`).
- **Runtime benchmark numbers**: **not yet run** (builders never push; run `.github/workflows/spike-voice.yml` to collect `results-linux-x64.json`, `results-windows-x64.json`, and `results-windows-arm64.json` with exact runner CPU model and core counts).

---

## 4. Crate comparison: `sherpa-onnx` vs `transcribe-rs` / `ort`

All version, licence, target, and prebuilt archive facts below were verified directly from crates.io tarballs, `k2-fsa/sherpa-onnx` release `v2.0.4`, and `ort-sys 2.0.0-rc.15` `dist.tsv` / CDN `HEAD` requests on 16 Dec 2026.

| Criterion | Official `sherpa-onnx` (`2.0.4`) | `transcribe-rs` (`0.3.12`) + `ort` (`2.0.0-rc.15`) |
|---|---|---|
| **Maintenance** | Actively maintained by Xiaomi / k2-fsa (updated 2026-12-09, 1.14M downloads, CI tests Linux/macOS/Windows x64 & arm64 static builds). | `ort` is very active (31M downloads, updated 2026-10-19, still `2.0.0-rc.15`). `transcribe-rs` (by Handy's author, 407k downloads, updated 2026-10-02) is focused on STT only. |
| **Models covered** | **All three** in one crate and one ONNX Runtime instance: Parakeet TDT v3 int8 STT, Kokoro-82M v1.0 TTS, and Silero VAD. | STT (`parakeet`, `whisper`, `moonshine`, `canary`, etc.) + Silero VAD only. **No Kokoro TTS** — requires a separate TTS crate/runtime and phonemizer. |
| **Static linking** | **Default** (`features = ["static"]`). Verified on macOS arm64: 31 MiB release binary with zero external non-system dylibs. Also offers `features = ["shared"]`. | `ort-sys` supports static and dynamic linking via `download-binaries` (prebuilts from `cdn.pyke.io`). |
| **Windows arm64 (`aarch64-pc-windows-msvc`)** | **Supported out of the box** (`sherpa-onnx-v2.0.4-win-arm64-static-MT-Release-lib.tar.bz2`, verified in `sherpa-onnx-sys/build.rs` and upstream CI on `windows-11-arm`). | **Supported** via `ort-sys` (`aarch64-pc-windows-msvc+directml.tar.lzma2`), though `transcribe-rs`'s `parakeet` implementation marks `languages: &["en"]` and has no built-in Kokoro TTS. |
| **Linux arm64 (`aarch64-unknown-linux-gnu`)** | **Supported out of the box** (`sherpa-onnx-v2.0.4-linux-aarch64-static-lib.tar.bz2`). | **Supported** via `ort-sys` (`aarch64-unknown-linux-gnu.tar.lzma2`). |
| **Prebuilt library download size (build time)** | Static: `linux-x64` 25.4 MB, `linux-aarch64` 23.9 MB, `osx-arm64` 23.0 MB, `win-x64` 130.4 MB, `win-arm64` 155.0 MB. Shared: 8.3–13.6 MB across all desktop targets. | `ort-sys` (`ms@1.31.0`): `linux-x64` 10.7 MB, `linux-arm64` 11.3 MB, `osx-arm64+coreml` 9.7 MB, `win-x64+dml` 32.5 MB, `win-arm64+dml` 34.3 MB. |
| **GPU / DirectML option** | Prebuilt `sherpa-onnx-sys` Rust crate ships CPU static libs by default (DirectML requires custom `SHERPA_ONNX_LIB_DIR` or upstream `-directml` Windows build). | `ort` includes **DirectML** right in the default Windows prebuilt binaries (`ort-directml` feature), which could accelerate Kokoro / Parakeet on Windows iGPUs. |
| **Licences** | `sherpa-onnx` + `sherpa-onnx-sys`: **Apache-2.0**. Bundled `onnxruntime`: **MIT**. No GPL code compiled in as of v2.0.0 (see §5). | `transcribe-rs`: **MIT**; `ort` + `ort-sys`: **MIT OR Apache-2.0**; `onnxruntime`: **MIT**. |

**Recommended crate**: **`sherpa-onnx = "2.0.4"`** (static linking on Linux/macOS, static or shared on Windows) for Phase 2 because it unifies Parakeet v3 int8, Kokoro-82M, and Silero VAD behind one maintained Apache-2.0 C/Rust API with native Windows arm64 and Linux arm64 support and zero `espeak-ng` linkage. **Caveat**: if Windows CI confirms Kokoro int8 CPU RTF > 1.0 even on x86_64/arm64, evaluating `kokoro-multi-lang-v1_0` (fp32) on `sherpa-onnx` or DirectML via `ort` / custom `SHERPA_ONNX_LIB_DIR` is the immediate lever.

---

## 5. `espeak-ng` (GPL-3.0) and PixelZen's licence — facts, not legal advice

1. **What changed in `sherpa-onnx 2.0.0+` (verified in source code AND binary symbols)**:
   - Prior to `v2.0.0` (`sherpa-onnx 1.x`), `SHERPA_ONNX_ENABLE_TTS=ON` compiled `piper-phonemize` (MIT wrapper) and **`espeak-ng` (GPL-3.0-or-later)** into `sherpa-onnx-core`.
   - In **`sherpa-onnx 2.0.0` through `2.0.4`**, `espeak-ng` and `piper-phonemize` were **removed from `sherpa-onnx` completely**.
   - **Verified facts**:
     - `cmake/` in `k2-fsa/sherpa-onnx` at tag `v2.0.4` contains no `espeak-ng.cmake` or `piper-phonemize.cmake`.
     - `sherpa-onnx/csrc/offline-tts-kokoro-model.cc:152` states: `// has_espeak is legacy metadata and is unused: espeak-ng is no longer...`.
     - Runtime warning observed on `2.0.4`: `WARNING: --kokoro-lang is deprecated and ignored in sherpa-onnx >= v2.0.0. espeak-ng is no longer used. Language is determined by the lexicon files you provide.`
     - `nm` run across all 17 `.a` archives in `sherpa-onnx-v2.0.4-osx-arm64-static-lib/lib/` returned **0 `espeak` or `piper_phonemize` symbols**.
   - **Legacy archive note**: `kokoro-int8-multi-lang-v1_0.tar.bz2` (built during the 1.x era) still contains an unused `espeak-ng-data/` directory inside the tarball. Our `models.rs` removes `espeak-ng-data/` during staging; Kokoro ran and synthesized all clips with **zero `espeak-ng-data` files on disk**. (Alternatively, the 4 Apache-2.0 files `model.int8.onnx`, `voices.bin`, `tokens.txt`, and `lexicon-us-en.txt` can be downloaded directly from `csukuangfj/kokoro-int8-multi-lang-v1_0` on Hugging Face without fetching `espeak-ng-data/` at all.)
2. **Licences involved (factual summary)**:
   - PixelZen's desktop app (Rust/Tauri): **AGPL-3.0-only** (`LICENSE`), with an AGPL-3.0 §7 additional permission (`NOTICE`) for `@anthropic-ai/claude-agent-sdk`.
   - `zen-brain` (Bun binary): separate OS process communicating with the Rust app over stdin/stdout JSON lines; `@anthropic-ai/claude-agent-sdk` is linked only into `zen-brain`, not into the Rust voice binary.
   - `sherpa-onnx 2.0.4` (default build): **Apache-2.0** (plus MIT `onnxruntime`, BSD/Apache Kaldi/OpenFST/kissfft/utf8proc components). **No GPL-3.0 code is compiled in.**
   - `espeak-ng` (if opted into separately via the optional `piper-phonemize` crate): **GPL-3.0-or-later**. FSF's GPL-3.0 §13 and AGPL-3.0 §13 contain explicit text permitting combination of GPL-3.0 and AGPL-3.0 code into a single covered work (with AGPL-3.0 §13 network-interaction obligations remaining on the AGPL portions), while keeping the separate `zen-brain` process outside that binary.
3. **Is there a way without `espeak-ng`?**
   - **Yes — and it is now `sherpa-onnx 2.0.4`'s default.** Passing `lexicon-us-en.txt` works with zero `espeak-ng`.
   - **Operational catch we observed**: `lexicon-us-en.txt` is a static dictionary and silently skips OOV words (`screenshots`, `downloads`). To handle OOV words **without** pulling in GPL-3.0 `espeak-ng`, `sherpa-onnx 2.0.4` exposes `GenerationConfig.phoneme_codepoints` and `GenerationConfig.tokens`, so PixelZen can run a permissive English G2P fallback (e.g., CMUdict + rule/neural G2P such as an Apache-2.0/MIT Misaki/DeepPhonemizer model or a small custom word supplement for tech/app words like `PixelZen`, `screenshots`, `downloads`, `Tauri`) only when a word is missing from `lexicon-us-en.txt`.

---

## 6. Echo cancellation: LocalVQE vs Windows native vs PipeWire

### Source audit of LocalVQE (`localai-org/LocalVQE`, Apache-2.0)

Inspected `ggml/CMakeLists.txt`, `ggml/localvqe_api.h`, `ggml/localvqe_graph.cpp`, `ggml/localvqe_api.cpp`, `ggml/daf_frontend.cpp`, and `ggml/model_hash.cpp`:
- **C ABI for Rust FFI**: Clean, flat, ABI-stable C API (`localvqe_new`, `localvqe_options_*`, `localvqe_process_frame_f32` on 256-sample / 16 ms hops at 16 kHz, `localvqe_reset`, `localvqe_free`). Already has `#ifdef _WIN32` `__declspec(dllexport)` / `__declspec(dllimport)` in `localvqe_api.h` and `#if defined(_WIN32)` guards in `localvqe_graph.cpp` (avoiding `<dlfcn.h>` and `<sched.h>`).
- **Two concrete MSVC build traps found in source audit**:
  1. `ggml/CMakeLists.txt` sets `COMPILE_OPTIONS "-ffp-contract=off"` unconditionally on `daf_frontend.cpp` (GCC/Clang flag; MSVC rejects it).
  2. `ggml/daf_frontend.cpp:17` uses `M_PI` after `#include <cmath>` without `#define _USE_MATH_DEFINES` (fails to compile on MSVC unless `/D_USE_MATH_DEFINES` is passed).
- **CI probe**: `.github/workflows/spike-voice.yml` includes a `localvqe-msvc-probe` job on `windows-2025` that tests both the unpatched upstream CMake build and a 2-flag MSVC-guarded build, checks `dumpbin /EXPORTS` on `localvqe.dll`, and uploads `localvqe-msvc-result.json` + logs.
- **Model options (Apache-2.0, GGUF)**: `localvqe-v1.4-aec-2.7K` (17 KB, linear adaptive filter only), `localvqe-pi-aec-v1-49k` (2.3 MB, GTCRN-AEC, ~0.78 ms/hop on Pi 5), `localvqe-v1.4-aec-200K` (3 MB, 0.83 ms/hop on Ryzen 9 7900), `localvqe-v1.3-4.8M` (19 MB, 3.2 ms/hop).

### Comparison

| Approach | How it works | Pros | Cons / Risks |
|---|---|---|---|
| **LocalVQE (C++/GGML via FFI) + system loopback** | Capture mic + system loopback (WASAPI loopback on Windows, PipeWire monitor on Linux), align timestamps, feed 16 ms hops to `localvqe_process_frame_f32` (mirrors Mac's `LiveEcho`). | Identical cross-platform quality; cancels **all** system audio (YouTube, Spotify, Zen's own TTS); Apache-2.0; compact models (2.3–3 MB) run far faster than real time on CPU. | Must compile & ship `localvqe` (plus 2 small MSVC fixes until upstreamed); must build & align loopback capture on Windows/Linux (including clock drift and warm-up like Mac's `LiveEcho`). |
| **Windows native (`AudioCategory_Communications` + `IAcousticEchoCancellationControl` / Voice Processing APO)** | Open WASAPI capture via `wasapi`/`windows-rs` in communications mode and bind render endpoint reference via `IAcousticEchoCancellationControl`. | Zero extra model download; zero user-space CPU when hardware/driver APO handles it. | Not exposed by `cpal` (requires direct WASAPI COM code); **highly OEM/driver-dependent** (many USB mics and Bluetooth headsets lack hardware AEC APOs, or only cancel communications streams and ignore browser/media audio; some APOs aggressively gate speech). |
| **PipeWire `libpipewire-module-echo-cancel` (`aec/libspa-aec-webrtc`)** | PipeWire loads WebRTC AEC3 module with `monitor.mode = true`, exposing an echo-cancelled virtual source (`echo_cancel_source`). | Ships with modern PipeWire (Ubuntu 26.04, Fedora, KDE); zero extra download; good WebRTC AEC3 quality across system audio. | Not enabled by default on stock desktops (requires user/app PipeWire config or programmatic PipeWire module loading); unavailable on PulseAudio/ALSA-only systems; virtual node routing can confuse users' desktop audio settings. |

**Recommendation**: Keep the plan's Phase 1 / first-release boundary (**mute/pause listening while Zen speaks through speakers**). For Phase 7 ("talking over Zen" / echo removal), use **LocalVQE (`localvqe-v1.4-aec-200K` or `localvqe-pi-aec-v1-49k`)** with WASAPI loopback / PipeWire monitor for predictable, driver-independent behavior matching the Mac, once the `localvqe-msvc-probe` CI job confirms clean MSVC builds.

---

## 7. Recommended settings and live-words design

### Recommended settings (Phase 2 starting point)
- **Crate**: `sherpa-onnx = "2.0.4"` (static linking; `ureq` with `native-tls` so Windows x64/arm64 builds need no `aws-lc-sys` C/NASM crypto build).
- **STT threads**: `num_threads = physical_cores.clamp(2, 4)` (never all logical cores on hybrid P+E CPUs).
- **VAD**: Silero VAD (`silero_vad.onnx`, 1 thread, 512-sample / 32 ms window, `threshold = 0.5`, `QUIET_GATE = 0.0025`, `QUIET_GRACE = 3`, plus Mac's `EndOfSpeech` rules).
- **Audio I/O**: `cpal 0.18` behind `AudioBackend` + `rubato 5.1` (`Fft::<f32>` stateful streaming resampler, sinc fallback) + `CaptureSession` / `CapturePlan` / `FlapLimiter`.

### Live-words design for CPU-only Parakeet TDT
On Apple's Neural Engine, `LiveReads` re-transcribes up to 10 s every 400 ms because a read costs ~100 ms. On CPU, our sweep proved that a fixed 400 ms interval exceeds 100% CPU duty cycle on 5 s clips (`1.01×`) and hits `2.43×` on 15 s clips (`tick_p50 = 1051 ms`).

Recommended CPU adaptation of `LiveReads`:
1. **Adaptive interval**: `interval_ms = (last_inference_ms * 2.0).clamp(600.0, 1500.0)`. Keeps background CPU duty cycle capped near **≤ 0.50×** on fast and slow laptops alike without ever overlapping reads (`!is_reading`).
2. **Shorter stretch cut**: cut and freeze the prefix at a quiet 0.3 s pause once the active stretch passes **6.0 s** (instead of 10.0 s on Mac). Bounds worst-case per-tick latency to **< 1 s** even during long dictation.
3. **Incremental key-up finalization (helps hit the 700 ms target)**: when the user releases the talk key, if `LiveReads` already committed `kept` up to `anchor`, only run final Parakeet on `samples[anchor..end]` (padded with 0.3 s pre-roll if needed) rather than re-reading a 15 s utterance from `t = 0`. For a 5 s utterance where live words ran at `t = 4.5 s`, a fast follow-up option is to show the final words immediately once `anchor..end` completes, or to offer `parakeet-tdt-0.6b-redux-int8` (328 MB) / `parakeet_tdt_transducer_110m-en-36000-int8` (108 MB) in Settings → Voice for older laptops.

---

## 7a. Review re-measurement (16 Dec 2026, Opus)

The "slower than real time" Kokoro figure above was one run on a Mac with load average ~10. Re-measured with `src/bin/ttsbench.rs` (TTS only) and `scripts/kokoro_ort_direct.py` (the same `.onnx` file straight through ONNX Runtime, no sherpa-onnx), Apple M4, 6 threads, 5–7 runs, back to back so both see the same load (load average 7–16, another project's speech test using ~2.5 cores):

| Kokoro v1.0, `af_heart` | sherpa-onnx 2.0.4 (static, bundled ORT) | ONNX Runtime 1.32 directly |
|---|---|---|
| int8, "Done." | 1250–1518 ms | **217–324 ms** |
| int8, "Got it, opening your calendar." | 2202–3213 ms | **477–677 ms** |
| int8, three-sentence reply RTF | 1.21–1.40 | **0.17–0.22** |
| fp32, "Done." | 995 ms | 540 ms |
| fp32, three-sentence reply RTF | 0.51–0.77 | 0.37–0.60 |

Findings:
1. **The int8 model is not the problem; sherpa-onnx's runtime is.** The same int8 file is 5–7× faster on stock ONNX Runtime, and int8 beats fp32 there, as expected. The sherpa-onnx static library bundles its own ONNX Runtime build (`libonnxruntime.a`, strings show 1.28.2); either that build or sherpa's session setup loses the int8 fast paths. Not traced further: the fix does not depend on which.
2. **Words are silently dropped.** `lexicon-us-en.txt` (178,401 entries) has `download`, `screenshot`, `files`, `folders` but not `downloads` or `screenshots`; sherpa logs `OOV word skipped` and says the sentence without them ("Open your downloads now." 0.95 s vs "Open your documents now." 1.42 s). Zen would say "I moved fourteen into your folder." Not acceptable for release.
3. **Parakeet probably has the same loss.** Its sherpa-onnx numbers (RTF 0.11–0.17) pass, but they run on the same bundled runtime. Measure Parakeet on `ort` (for example via `transcribe-rs`) before choosing.

Decision for Phase 2 (replaces §4's recommendation for TTS):
- Run Kokoro int8 through the **`ort` crate** (ONNX Runtime 1.31+, prebuilt for Windows x64/arm64 with DirectML, Linux x64/arm64, macOS).
- Do our own tokenizing: lexicon first, then suffix rules (`-s`, `-es`, `-ed`, `-ing`, `'s`) on a lexicon stem, then a permissive letter-to-sound fallback; never drop a word. A test lists every word Zen's own prompts and tool names use and fails if any would be skipped.
- Make the first spoken chunk as short as the Mac's (a short first sentence or clause), since time to first sound grows with chunk length.
- Re-run both scripts in `spike-voice.yml` on Windows and Linux to confirm the gap there.

## 8. What is still unproven

1. **Windows x64, Windows arm64, and Linux x64 runtime speeds**: only cross-checked (`cargo check` on Windows x64/arm64) so far; real runtime latency, RSS, and CI runner CPU numbers await `.github/workflows/spike-voice.yml`.
2. **Uncontended mid-range laptop speed**: this Mac was running under heavy shared load (`load avg ~10`) during the benchmark, and Apple M4 single-core performance is higher than a typical mid-range Windows/Linux laptop. Real-machine measurements on an idle mid-range x86_64 laptop (e.g., Core i5 / Ryzen 5) and a Snapdragon X Windows arm64 laptop are still needed.
3. **Kokoro on Windows/Linux CPUs through `ort`**: answered on Apple M4 (§7a: RTF ~0.2 int8 on stock ONNX Runtime); still to measure on the CI runners and a mid-range laptop.
4. **Kokoro OOV G2P fallback**: lexicon-only `sherpa-onnx 2.0.4` silently dropped `screenshots` and `downloads`; an Apache-2.0/MIT OOV G2P fallback feeding `GenerationConfig.phoneme_codepoints` has not been built or measured yet.
5. **LocalVQE MSVC compilation**: source-audited and wired into `.github/workflows/spike-voice.yml` (`localvqe-msvc-probe`), not yet executed on a Windows MSVC runner.
6. **Real audio hardware**: `CpalBackend` compiles for macOS, Windows x64, and Windows arm64, but real microphones, speakers, WASAPI device-change notifications, Bluetooth HFP profile switching, and PipeWire/ALSA coexistence have not been tested on physical hardware.
7. **Conversational Indian-English WER**: `indian-en-1` (0.000 WER) and `indian-en-2` (1.000 WER on `"HDFC Bank Tellapur branch"`) are short Lingua Libre phrases (2.5 s). Longer conversational Indian-English sentences (e.g., AI4Bharat Svarah, gated on Hugging Face) remain untested.
