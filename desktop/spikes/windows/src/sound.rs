//! Run on one MTA thread. Poll during the hold to include new apps and devices.
use anyhow::{Result, ensure};
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeMap,
    fs::{self, File},
    path::{Path, PathBuf},
    thread,
    time::{Duration, Instant},
};
use windows::{
    Win32::{Media::Audio::*, System::Com::*},
    core::{Interface, PWSTR},
};

#[derive(Serialize, Deserialize)]
struct Saved {
    session: String,
    original: f32,
    lowered: f32,
}
struct Session {
    instance: String,
    session: String,
    volume: ISimpleAudioVolume,
}

fn take_string(ptr: PWSTR) -> Result<String> {
    // SAFETY: Session identifiers are null-terminated strings allocated
    // by COM for this caller. Free even if conversion fails.
    unsafe {
        let result = ptr.to_string();
        CoTaskMemFree(Some(ptr.0.cast()));
        Ok(result?)
    }
}

fn sessions() -> Result<(u32, Vec<Session>)> {
    // SAFETY: Every endpoint, manager and volume interface stays in this
    // apartment. The enumerators own their lists throughout the traversal.
    unsafe {
        let api: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
        let devices = api.EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE)?;
        let count = devices.GetCount()?;
        let mut found = Vec::new();
        for i in 0..count {
            let device = devices.Item(i)?;
            let manager: IAudioSessionManager2 = device.Activate(CLSCTX_ALL, None)?;
            let list = manager.GetSessionEnumerator()?;
            for j in 0..list.GetCount()? {
                let control: IAudioSessionControl2 = list.GetSession(j)?.cast()?;
                let pid = control.GetProcessId()?;
                if pid == 0
                    || pid == std::process::id()
                    || control.GetState()? == AudioSessionStateExpired
                {
                    continue;
                }
                found.push(Session {
                    instance: take_string(control.GetSessionInstanceIdentifier()?)?,
                    session: take_string(control.GetSessionIdentifier()?)?,
                    volume: control.cast()?,
                });
            }
        }
        Ok((count, found))
    }
}

type Journal = BTreeMap<String, Saved>;

fn save(path: &Path, entries: &Journal) -> Result<()> {
    if entries.is_empty() {
        if path.try_exists()? {
            fs::remove_file(path)?;
        }
    } else {
        let tmp = path.with_extension("new");
        let file = File::create(&tmp)?;
        serde_json::to_writer(&file, entries)?;
        file.sync_all()?;
        drop(file);
        fs::rename(tmp, path)?;
    }
    Ok(())
}

pub struct Ducker {
    path: PathBuf,
    saved: Journal,
}

impl Ducker {
    pub fn open(path: PathBuf) -> Result<Self> {
        let saved = if path.try_exists()? {
            serde_json::from_reader(File::open(&path)?)?
        } else {
            Journal::new()
        };
        Ok(Self { path, saved })
    }
    pub fn pending(&self) -> usize {
        self.saved.len()
    }

    /// Retain records for disconnected endpoints. A restarted session may
    /// inherit the old volume, so match its stable ID only when unambiguous.
    pub fn restore(&mut self) -> Result<usize> {
        if self.saved.is_empty() {
            return Ok(0);
        }
        let (_, live) = sessions()?;
        let mut restored = Vec::new();
        for (id, old) in &self.saved {
            let exact = live.iter().find(|s| &s.instance == id);
            let Some(s) = exact.or_else(|| {
                if self
                    .saved
                    .values()
                    .filter(|o| o.session == old.session)
                    .count()
                    != 1
                {
                    return None;
                }
                let mut candidates = live.iter().filter(|s| s.session == old.session);
                let first = candidates.next();
                first.filter(|_| candidates.next().is_none())
            }) else {
                continue;
            };
            // SAFETY: This thread still owns the enumerated volume. A null
            // event context is permitted. Undo only our own last write.
            unsafe {
                let now = s.volume.GetMasterVolume()?;
                if now == old.lowered {
                    s.volume.SetMasterVolume(old.original, std::ptr::null())?;
                    ensure!(
                        s.volume.GetMasterVolume()? == old.original,
                        "volume restore mismatch"
                    );
                }
            }
            restored.push(id.clone());
        }
        for id in &restored {
            self.saved.remove(id);
        }
        save(&self.path, &self.saved)?;
        Ok(restored.len())
    }

    pub fn lower(&mut self, duration: Duration) -> Result<(u32, usize, usize)> {
        ensure!(
            self.saved.is_empty(),
            "pending journal entries, retry restore first"
        );
        let start = Instant::now();
        let mut initial = None;
        loop {
            let (devices, live) = sessions()?;
            for s in live {
                if self.saved.contains_key(&s.instance) {
                    continue;
                }
                // SAFETY: All volumes are local COM interfaces. Scale an
                // existing normalized scalar and leave the mute bit untouched.
                unsafe {
                    let original = s.volume.GetMasterVolume()?;
                    if original == 0.0 {
                        continue;
                    }
                    let lowered = original * 0.25;
                    self.saved.insert(
                        s.instance,
                        Saved {
                            session: s.session,
                            original,
                            lowered,
                        },
                    );
                    save(&self.path, &self.saved)?;
                    s.volume.SetMasterVolume(lowered, std::ptr::null())?;
                    ensure!(
                        s.volume.GetMasterVolume()? == lowered,
                        "duck readback mismatch"
                    );
                }
            }
            let first = *initial.get_or_insert(self.saved.len());
            if start.elapsed() >= duration {
                return Ok((devices, first, self.saved.len() - first));
            }
            thread::sleep(Duration::from_millis(200));
        }
    }
}
impl Drop for Ducker {
    fn drop(&mut self) {
        if !self.saved.is_empty() {
            let _ = self.restore();
        }
    }
}
