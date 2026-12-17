//! Model manifest, resumable HTTP downloads, SHA-256 verification, and safe archive unpacking.
//!
//! Every model archive is verified against a pinned SHA-256 before unpacking or loading.
//! Archive extraction rejects absolute paths, `..` traversal, Windows drive prefixes, symlinks,
//! hardlinks, and special device entries so a tampered archive cannot escape the target folder.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::path::{Component, Path, PathBuf};

use bzip2::read::BzDecoder;
use serde::Serialize;
use sha2::{Digest, Sha256};
use tar::Archive;

use crate::error::{Result, VoiceError};

/// How an artifact is stored on disk after download and SHA-256 verification.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub enum ArtifactKind {
    /// A `.tar.bz2` archive unpacked into `models_dir/<install_dir>`.
    TarBz2,
    /// A single file placed at `models_dir/<filename>`.
    SingleFile,
}

/// A pinned, hash-verified voice model artifact.
#[derive(Debug, Clone, Serialize)]
pub struct ModelSpec {
    pub id: &'static str,
    pub name: &'static str,
    pub url: &'static str,
    pub filename: &'static str,
    /// Subdirectory expected after unpacking (for `TarBz2`) or relative file name (for `SingleFile`).
    pub install_rel: &'static str,
    /// Exact archive or file size in bytes.
    pub size_bytes: u64,
    /// Lowercase hex SHA-256 of the downloaded artifact (`filename`).
    pub sha256: &'static str,
    pub license: &'static str,
    pub attribution: &'static str,
    pub kind: ArtifactKind,
}

/// A public-domain or CC benchmark audio clip downloaded on demand (never committed to git).
#[derive(Debug, Clone, Serialize)]
pub struct ClipSpec {
    pub id: &'static str,
    pub label: &'static str,
    pub accent: &'static str,
    pub url: &'static str,
    pub filename: &'static str,
    pub size_bytes: u64,
    pub sha256: &'static str,
    pub reference_text: &'static str,
    pub license: &'static str,
    pub attribution: &'static str,
}

/// Official sherpa-onnx release models for PixelZen's cross-platform voice stack.
///
/// SHA-256 digests and byte sizes are computed directly from the real downloaded release artifacts.
pub const PARAKEET_V3_INT8: ModelSpec = ModelSpec {
    id: "parakeet-tdt-0.6b-v3-int8",
    name: "NVIDIA Parakeet TDT 0.6B v3 (int8, sherpa-onnx)",
    url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2",
    filename: "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8.tar.bz2",
    install_rel: "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8",
    size_bytes: 488_251_891,
    sha256: "a2bc508667e1016024d4a335627c1f3d866a0b9e70a2279fed299b18e756e3d1",
    license: "CC-BY-4.0 (model weights by NVIDIA); Apache-2.0 (sherpa-onnx export scripts)",
    attribution: "NVIDIA Parakeet TDT 0.6B v3 (https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3), exported by k2-fsa/sherpa-onnx",
    kind: ArtifactKind::TarBz2,
};

/// Kokoro-82M v1.0 multilingual int8 (contains `af_heart` at speaker id 3 — Zen's Mac voice —
/// plus all 10 English voices from `src/swift/text-to-speech/providers/kokoro-text-to-speech.swift`
/// and `lexicon-us-en.txt` / `lexicon-gb-en.txt` for espeak-ng-free phonemization in sherpa-onnx 2.0).
pub const KOKORO_V1_0_INT8: ModelSpec = ModelSpec {
    id: "kokoro-int8-multi-lang-v1_0",
    name: "Kokoro-82M v1.0 Multilingual (int8, sherpa-onnx)",
    url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-int8-multi-lang-v1_0.tar.bz2",
    filename: "kokoro-int8-multi-lang-v1_0.tar.bz2",
    install_rel: "kokoro-int8-multi-lang-v1_0",
    size_bytes: 132_353_410,
    sha256: "72c347230107ef8a31098ec4d468a605244beef5f1ed00db97efa13518800653",
    license: "Apache-2.0 (Kokoro-82M weights and sherpa-onnx export)",
    attribution: "hexgrad/Kokoro-82M (Apache-2.0), packaged by k2-fsa/sherpa-onnx",
    kind: ArtifactKind::TarBz2,
};

pub const SILERO_VAD: ModelSpec = ModelSpec {
    id: "silero-vad",
    name: "Silero VAD (sherpa-onnx)",
    url: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx",
    filename: "silero_vad.onnx",
    install_rel: "silero_vad.onnx",
    size_bytes: 643_854,
    sha256: "9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6",
    license: "MIT",
    attribution:
        "Silero Team (https://github.com/snakers4/silero-vad, MIT), mirrored by k2-fsa/sherpa-onnx",
    kind: ArtifactKind::SingleFile,
};

pub const ALL_MODELS: &[ModelSpec] = &[PARAKEET_V3_INT8, KOKORO_V1_0_INT8, SILERO_VAD];

/// Public-domain / CC recordings downloaded in CI and local bench (never committed).
pub const PUBLIC_CLIPS: &[ClipSpec] = &[
    ClipSpec {
        id: "librispeech-0",
        label: "LibriSpeech test-clean sample 0 (16 kHz)",
        accent: "en-US (LibriSpeech)",
        url: "https://huggingface.co/csukuangfj/sherpa-onnx-whisper-tiny.en/resolve/main/test_wavs/0.wav",
        filename: "librispeech_0.wav",
        size_bytes: 212_044,
        sha256: "6bc58a4efdf20daac252b6b1502632601a71efe0308f6757dc1eda34891a7e4f",
        reference_text: "AFTER EARLY NIGHTFALL THE YELLOW LAMPS WOULD LIGHT UP HERE AND THERE THE SQUALID QUARTER OF THE BROTHELS",
        license: "CC-BY-4.0",
        attribution: "LibriSpeech ASR corpus (Panayotov et al., OpenSLR SLR12, CC-BY-4.0), mirrored in csukuangfj/sherpa-onnx-whisper-tiny.en",
    },
    ClipSpec {
        id: "librispeech-1",
        label: "LibriSpeech test-clean sample 1 (16 kHz, long)",
        accent: "en-US (LibriSpeech)",
        url: "https://huggingface.co/csukuangfj/sherpa-onnx-whisper-tiny.en/resolve/main/test_wavs/1.wav",
        filename: "librispeech_1.wav",
        size_bytes: 534_924,
        sha256: "5143a6ba93c4b274e2c4ac22deb75c2c48936c853f0519add1de828b6c79cc5a",
        reference_text: "GOD AS A DIRECT CONSEQUENCE OF THE SIN WHICH MAN THUS PUNISHED HAD GIVEN HER A LOVELY CHILD WHOSE PLACE WAS ON THAT SAME DISHONOURED BOSOM TO CONNECT HER PARENT FOR EVER WITH THE RACE AND DESCENT OF MORTALS AND TO BE FINALLY A BLESSED SOUL IN HEAVEN",
        license: "CC-BY-4.0",
        attribution: "LibriSpeech ASR corpus (Panayotov et al., OpenSLR SLR12, CC-BY-4.0), mirrored in csukuangfj/sherpa-onnx-whisper-tiny.en",
    },
    ClipSpec {
        id: "librispeech-8k",
        label: "LibriSpeech test-clean sample (8 kHz resampled)",
        accent: "en-US (LibriSpeech 8 kHz)",
        url: "https://huggingface.co/csukuangfj/sherpa-onnx-whisper-tiny.en/resolve/main/test_wavs/8k.wav",
        filename: "librispeech_8k.wav",
        size_bytes: 77_244,
        sha256: "f6f3c8b33e2534cdc154fe773ad2750f1f6a2ca5096179cdf037ae782456613e",
        reference_text: "YET THESE THOUGHTS AFFECTED HESTER PRYNNE LESS WITH HOPE THAN APPREHENSION",
        license: "CC-BY-4.0",
        attribution: "LibriSpeech ASR corpus (Panayotov et al., OpenSLR SLR12, CC-BY-4.0), mirrored in csukuangfj/sherpa-onnx-whisper-tiny.en",
    },
    ClipSpec {
        id: "indian-en-1",
        label: "Lingua Libre Indian English phrase 1",
        accent: "en-IN (Indian English)",
        url: "https://upload.wikimedia.org/wikipedia/commons/b/ba/LL-Q1860_%28eng%29-HimSha3008-adaptation_to_global_warming.wav",
        filename: "indian_en_1.wav",
        size_bytes: 252_716,
        sha256: "d5da1b30f9bb3830b0dfd1ef97d6e7896a97809866b0ef4057de91b479035e99",
        reference_text: "adaptation to global warming",
        license: "CC0-1.0",
        attribution: "Wikimedia Commons / Lingua Libre (Indian English pronunciation, CC0-1.0)",
    },
    ClipSpec {
        id: "indian-en-2",
        label: "Lingua Libre Indian English phrase 2",
        accent: "en-IN (Indian English)",
        url: "https://upload.wikimedia.org/wikipedia/commons/4/43/LL-Q1860_%28eng%29-Kasyap-HDFC_Bank_Tellapur_branch.wav",
        filename: "indian_en_2.wav",
        size_bytes: 244_012,
        sha256: "91e3cd9709ca734e615f65430ced83004a6a265446081c95f89d3b2c75e82a6d",
        reference_text: "HDFC Bank Tellapur branch",
        license: "CC0-1.0",
        attribution: "Wikimedia Commons / Lingua Libre (Indian English pronunciation, CC0-1.0)",
    },
];

/// Resolved local paths for the three installed models.
#[derive(Debug, Clone)]
pub struct InstalledModels {
    pub parakeet_dir: PathBuf,
    pub kokoro_dir: PathBuf,
    pub silero_vad_path: PathBuf,
}

impl InstalledModels {
    pub fn from_root(models_dir: &Path) -> Self {
        Self {
            parakeet_dir: models_dir.join(PARAKEET_V3_INT8.install_rel),
            kokoro_dir: models_dir.join(KOKORO_V1_0_INT8.install_rel),
            silero_vad_path: models_dir.join(SILERO_VAD.install_rel),
        }
    }
}

/// Ensure all three models are downloaded (with resume), SHA-256 verified, and safely unpacked.
pub fn ensure_all_models(models_dir: &Path) -> Result<InstalledModels> {
    fs::create_dir_all(models_dir)?;
    for spec in ALL_MODELS {
        ensure_model(spec, models_dir)?;
    }
    Ok(InstalledModels::from_root(models_dir))
}

/// Download (resuming partial transfers), verify SHA-256, and safely unpack a single model.
pub fn ensure_model(spec: &ModelSpec, models_dir: &Path) -> Result<PathBuf> {
    fs::create_dir_all(models_dir)?;
    let installed_path = models_dir.join(spec.install_rel);
    let marker_path = models_dir.join(format!(".{}.sha256", spec.id));

    if installed_path.exists() {
        if let Ok(saved) = fs::read_to_string(&marker_path) {
            if saved.trim() == spec.sha256 {
                return Ok(installed_path);
            }
        }
        // Single-file artifacts can be verified directly even without a marker file.
        if spec.kind == ArtifactKind::SingleFile && installed_path.is_file() {
            if let Ok(actual) = sha256_file(&installed_path) {
                if actual == spec.sha256 {
                    let _ = fs::write(&marker_path, format!("{actual}\n"));
                    return Ok(installed_path);
                }
            }
        }
    }

    let archive_path = models_dir.join(spec.filename);
    download_with_resume(spec.url, &archive_path, Some(spec.size_bytes))?;
    verify_sha256(&archive_path, spec.sha256)?;

    match spec.kind {
        ArtifactKind::SingleFile => {
            if archive_path != installed_path {
                fs::rename(&archive_path, &installed_path)?;
            }
        }
        ArtifactKind::TarBz2 => {
            let staging = models_dir.join(format!(".staging-{}", spec.id));
            if staging.exists() {
                fs::remove_dir_all(&staging)?;
            }
            fs::create_dir_all(&staging)?;
            unpack_tar_bz2_safely(&archive_path, &staging)?;

            let staged_target = staging.join(spec.install_rel);
            if !staged_target.is_dir() {
                let _ = fs::remove_dir_all(&staging);
                return Err(VoiceError::Archive(format!(
                    "expected directory {} inside {}",
                    spec.install_rel, spec.filename
                )));
            }
            // Legacy sherpa-onnx 1.x Kokoro tarballs still carry an unused `espeak-ng-data/`
            // folder. Remove it so sherpa-onnx 2.0 lexicon-only mode runs with zero espeak-ng
            // data on disk.
            let legacy_espeak = staged_target.join("espeak-ng-data");
            if legacy_espeak.exists() {
                let _ = fs::remove_dir_all(&legacy_espeak);
            }
            if installed_path.exists() {
                fs::remove_dir_all(&installed_path)?;
            }
            fs::rename(&staged_target, &installed_path)?;
            let _ = fs::remove_dir_all(&staging);
            // Keep disk usage low by removing the compressed archive once unpacked & verified.
            let _ = fs::remove_file(&archive_path);
        }
    }

    fs::write(&marker_path, format!("{}\n", spec.sha256))?;
    Ok(installed_path)
}

/// Download a public benchmark clip with resume and SHA-256 verification into `clips_dir`.
pub fn ensure_clip(spec: &ClipSpec, clips_dir: &Path) -> Result<PathBuf> {
    fs::create_dir_all(clips_dir)?;
    let dest = clips_dir.join(spec.filename);
    if dest.is_file() {
        if let Ok(actual) = sha256_file(&dest) {
            if actual == spec.sha256 {
                return Ok(dest);
            }
        }
    }
    let expected_size = (spec.size_bytes > 0).then_some(spec.size_bytes);
    download_with_resume(spec.url, &dest, expected_size)?;
    verify_sha256(&dest, spec.sha256)?;
    Ok(dest)
}

/// Download `url` to `dest` using a `.part` staging file and HTTP `Range` resume.
pub fn download_with_resume(url: &str, dest: &Path, expected_size: Option<u64>) -> Result<()> {
    if dest.is_file() {
        if let Some(size) = expected_size {
            if fs::metadata(dest)?.len() == size {
                return Ok(());
            }
        }
    }

    let part_path = dest.with_file_name(format!(
        "{}.part",
        dest.file_name()
            .and_then(|s| s.to_str())
            .unwrap_or("download")
    ));
    let mut existing = if part_path.is_file() {
        fs::metadata(&part_path)?.len()
    } else {
        0
    };

    if let Some(size) = expected_size {
        if existing == size {
            fs::rename(&part_path, dest)?;
            return Ok(());
        }
        if existing > size {
            // Partial file grew larger than expected (corrupted); start cleanly.
            let _ = fs::remove_file(&part_path);
            existing = 0;
        }
    }

    // The build has only native-tls (no C crypto build on Windows); ureq defaults to Rustls and panics without it.
    let agent = ureq::Agent::config_builder()
        .tls_config(
            ureq::tls::TlsConfig::builder()
                .provider(ureq::tls::TlsProvider::NativeTls)
                .build(),
        )
        .http_status_as_error(false)
        .user_agent("PixelZenVoiceSpike/0.1 (https://pixelzen.app)")
        .build()
        .new_agent();

    let mut req = agent.get(url);
    if existing > 0 {
        req = req.header("Range", &format!("bytes={existing}-"));
    }

    let response = req.call().map_err(|e| VoiceError::Download {
        url: url.to_string(),
        reason: e.to_string(),
    })?;
    let status = response.status().as_u16();

    let mut file = match status {
        206 if existing > 0 => OpenOptions::new().append(true).open(&part_path)?,
        200 => {
            // Server ignored Range or we started from 0: overwrite cleanly.
            File::create(&part_path)?
        }
        416 if existing > 0 => {
            // Range not satisfiable: either already complete or stale partial file.
            if expected_size.is_some_and(|s| existing == s) {
                fs::rename(&part_path, dest)?;
                return Ok(());
            }
            let _ = fs::remove_file(&part_path);
            return download_with_resume(url, dest, expected_size);
        }
        other => {
            return Err(VoiceError::Download {
                url: url.to_string(),
                reason: format!("unexpected HTTP status {other}"),
            });
        }
    };

    let mut reader = response.into_body().into_reader();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = reader.read(&mut buf)?;
        if n == 0 {
            break;
        }
        file.write_all(&buf[..n])?;
    }
    file.flush()?;
    file.sync_all()?;
    drop(file);

    fs::rename(&part_path, dest)?;
    Ok(())
}

/// Compute lowercase hex SHA-256 of a file on disk.
pub fn sha256_file(path: &Path) -> Result<String> {
    let mut file = File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(hex_lower(&hasher.finalize()))
}

/// Verify that `path` matches `expected_hex` (case-insensitive).
pub fn verify_sha256(path: &Path, expected_hex: &str) -> Result<()> {
    let actual = sha256_file(path)?;
    let expected = expected_hex.to_ascii_lowercase();
    if actual != expected {
        return Err(VoiceError::HashMismatch {
            file: path.display().to_string(),
            expected,
            actual,
        });
    }
    Ok(())
}

/// Unpack a `.tar.bz2` archive into `dest_dir`, rejecting any path traversal or unsafe entry type.
pub fn unpack_tar_bz2_safely(archive_path: &Path, dest_dir: &Path) -> Result<()> {
    let file = File::open(archive_path)?;
    let decoder = BzDecoder::new(file);
    unpack_tar_reader_safely(decoder, &archive_path.display().to_string(), dest_dir)
}

/// Safe tar extractor shared by `.tar.bz2` extraction and unit tests on raw tar streams.
pub fn unpack_tar_reader_safely<R: Read>(
    reader: R,
    archive_label: &str,
    dest_dir: &Path,
) -> Result<()> {
    fs::create_dir_all(dest_dir)?;
    let canonical_dest = fs::canonicalize(dest_dir)?;
    let mut archive = Archive::new(reader);

    let entries = archive
        .entries()
        .map_err(|e| VoiceError::Archive(e.to_string()))?;

    for entry_res in entries {
        let mut entry = entry_res.map_err(|e| VoiceError::Archive(e.to_string()))?;
        let entry_type = entry.header().entry_type();

        // Skip PAX/GNU metadata headers handled automatically by the `tar` crate.
        if entry_type.is_pax_global_extensions()
            || entry_type.is_pax_local_extensions()
            || entry_type.is_gnu_longname()
            || entry_type.is_gnu_longlink()
        {
            continue;
        }

        let raw_path = entry
            .path()
            .map_err(|e| VoiceError::Archive(e.to_string()))?
            .into_owned();

        // Reject symlinks, hardlinks, device files, and FIFOs to eliminate link-escape attacks.
        if !(entry_type.is_file() || entry_type.is_dir()) {
            return Err(VoiceError::UnsafeArchiveEntry {
                archive: archive_label.to_string(),
                entry: raw_path.display().to_string(),
                reason: format!("disallowed entry type: {entry_type:?}"),
            });
        }

        let clean_rel = sanitize_relative_path(&raw_path, archive_label)?;
        if clean_rel.as_os_str().is_empty() {
            continue;
        }

        let target = canonical_dest.join(&clean_rel);

        if entry_type.is_dir() {
            fs::create_dir_all(&target)?;
            ensure_within(&target, &canonical_dest, archive_label, &raw_path)?;
        } else {
            if let Some(parent) = target.parent() {
                fs::create_dir_all(parent)?;
                ensure_within(parent, &canonical_dest, archive_label, &raw_path)?;
            }
            let mut out = File::create(&target)?;
            io::copy(&mut entry, &mut out)?;
            ensure_within(&target, &canonical_dest, archive_label, &raw_path)?;
        }
    }

    Ok(())
}

fn sanitize_relative_path(raw: &Path, archive_label: &str) -> Result<PathBuf> {
    let mut clean = PathBuf::new();
    for comp in raw.components() {
        match comp {
            Component::Normal(part) => clean.push(part),
            Component::CurDir => {}
            Component::ParentDir => {
                return Err(VoiceError::UnsafeArchiveEntry {
                    archive: archive_label.to_string(),
                    entry: raw.display().to_string(),
                    reason: "parent directory traversal ('..') is forbidden".into(),
                });
            }
            Component::RootDir | Component::Prefix(_) => {
                return Err(VoiceError::UnsafeArchiveEntry {
                    archive: archive_label.to_string(),
                    entry: raw.display().to_string(),
                    reason: "absolute or prefixed path is forbidden".into(),
                });
            }
        }
    }
    Ok(clean)
}

fn ensure_within(
    path: &Path,
    canonical_root: &Path,
    archive_label: &str,
    raw_entry: &Path,
) -> Result<()> {
    let canonical = fs::canonicalize(path)?;
    if !canonical.starts_with(canonical_root) {
        return Err(VoiceError::UnsafeArchiveEntry {
            archive: archive_label.to_string(),
            entry: raw_entry.display().to_string(),
            reason: format!(
                "resolved path {} escapes destination {}",
                canonical.display(),
                canonical_root.display()
            ),
        });
    }
    Ok(())
}

fn hex_lower(bytes: &[u8]) -> String {
    let mut s = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        use std::fmt::Write as _;
        let _ = write!(&mut s, "{b:02x}");
    }
    s
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;
    use std::net::TcpListener;
    use std::thread;
    use tar::{Builder, EntryType, Header};
    use tempfile::TempDir;

    fn make_tar_bytes(entries: &[(&str, EntryType, &[u8], Option<&str>)]) -> Vec<u8> {
        let mut buf = Vec::new();
        {
            let mut builder = Builder::new(&mut buf);
            for &(path, kind, data, link) in entries {
                let mut header = Header::new_gnu();
                header.set_entry_type(kind);
                header.set_size(data.len() as u64);
                header.set_mode(0o644);
                // Write raw path directly into the GNU header bytes so we can test adversarial paths
                // (`..` and leading `/`) that `tar::Builder::append_data` refuses to construct.
                let name_bytes = path.as_bytes();
                let raw = header.as_gnu_mut().unwrap();
                raw.name[..name_bytes.len()].copy_from_slice(name_bytes);
                if let Some(target) = link {
                    let link_bytes = target.as_bytes();
                    raw.linkname[..link_bytes.len()].copy_from_slice(link_bytes);
                }
                header.set_cksum();
                builder.append(&header, Cursor::new(data)).unwrap();
            }
            builder.finish().unwrap();
        }
        buf
    }

    #[test]
    fn safe_unpack_extracts_valid_files() {
        let dir = TempDir::new().unwrap();
        let tar_bytes = make_tar_bytes(&[
            ("model/tokens.txt", EntryType::Regular, b"hello 1\n", None),
            ("model/sub/data.bin", EntryType::Regular, b"abc", None),
        ]);
        unpack_tar_reader_safely(Cursor::new(tar_bytes), "valid.tar", dir.path()).unwrap();
        assert_eq!(
            fs::read_to_string(dir.path().join("model/tokens.txt")).unwrap(),
            "hello 1\n"
        );
        assert_eq!(
            fs::read(dir.path().join("model/sub/data.bin")).unwrap(),
            b"abc"
        );
    }

    #[test]
    fn safe_unpack_rejects_parent_traversal() {
        let dir = TempDir::new().unwrap();
        let tar_bytes = make_tar_bytes(&[("../escape.txt", EntryType::Regular, b"pwn", None)]);
        let err =
            unpack_tar_reader_safely(Cursor::new(tar_bytes), "evil.tar", dir.path()).unwrap_err();
        assert!(matches!(err, VoiceError::UnsafeArchiveEntry { .. }));
        assert!(!dir.path().parent().unwrap().join("escape.txt").exists());
    }

    #[test]
    fn safe_unpack_rejects_absolute_path() {
        let dir = TempDir::new().unwrap();
        let tar_bytes =
            make_tar_bytes(&[("/tmp/abs_escape.txt", EntryType::Regular, b"pwn", None)]);
        let err =
            unpack_tar_reader_safely(Cursor::new(tar_bytes), "abs.tar", dir.path()).unwrap_err();
        assert!(matches!(err, VoiceError::UnsafeArchiveEntry { .. }));
    }

    #[test]
    fn safe_unpack_rejects_symlink() {
        let dir = TempDir::new().unwrap();
        let tar_bytes =
            make_tar_bytes(&[("model/link", EntryType::Symlink, b"", Some("/etc/passwd"))]);
        let err =
            unpack_tar_reader_safely(Cursor::new(tar_bytes), "sym.tar", dir.path()).unwrap_err();
        assert!(matches!(err, VoiceError::UnsafeArchiveEntry { .. }));
    }

    #[test]
    fn sha256_verification_catches_corruption() {
        let dir = TempDir::new().unwrap();
        let file = dir.path().join("sample.bin");
        fs::write(&file, b"pixelzen-voice").unwrap();
        let good = sha256_file(&file).unwrap();
        verify_sha256(&file, &good).unwrap();
        let err = verify_sha256(
            &file,
            "0000000000000000000000000000000000000000000000000000000000000000",
        )
        .unwrap_err();
        assert!(matches!(err, VoiceError::HashMismatch { .. }));
    }

    #[test]
    fn download_with_resume_continues_partial_file() {
        let payload = b"0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".to_vec();
        let server_payload = payload.clone();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();

        let handle = thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut req_buf = [0u8; 1024];
            let n = stream.read(&mut req_buf).unwrap();
            let req_text = String::from_utf8_lossy(&req_buf[..n]);
            let range_start = req_text
                .lines()
                .find(|l| l.to_ascii_lowercase().starts_with("range: bytes="))
                .and_then(|l| l.split('=').nth(1))
                .and_then(|r| r.split('-').next())
                .and_then(|s| s.trim().parse::<usize>().ok())
                .unwrap_or(0);
            let slice = &server_payload[range_start..];
            let resp = format!(
                "HTTP/1.1 206 Partial Content\r\nContent-Length: {}\r\nContent-Range: bytes {}-{}/{}\r\nConnection: close\r\n\r\n",
                slice.len(),
                range_start,
                server_payload.len() - 1,
                server_payload.len()
            );
            stream.write_all(resp.as_bytes()).unwrap();
            stream.write_all(slice).unwrap();
        });

        let dir = TempDir::new().unwrap();
        let dest = dir.path().join("model.bin");
        let part = dir.path().join("model.bin.part");
        // Seed the first 10 bytes as if an earlier download was interrupted.
        fs::write(&part, &payload[..10]).unwrap();

        let url = format!("http://{addr}/model.bin");
        download_with_resume(&url, &dest, Some(payload.len() as u64)).unwrap();
        handle.join().unwrap();

        assert_eq!(fs::read(&dest).unwrap(), payload);
        assert!(!part.exists());
    }
}
