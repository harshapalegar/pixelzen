use anyhow::{Context, Result, ensure};
use serde::{Deserialize, Serialize};
use serde_json::Value;

#[derive(Debug, Serialize, Deserialize, PartialEq, Eq, Clone)]
struct Stream {
    index: u64,
    serial: String,
    client: String,
    channels: Vec<String>,
    volumes: Vec<u64>,
}
impl Stream {
    fn parse(s: &Value) -> Result<Self> {
        let prop = &s["properties"];
        let channels: Vec<_> = s["channel_map"]
            .as_str()
            .context("channel map")?
            .split(',')
            .map(|x| x.trim().to_string())
            .collect();
        let volumes = channels
            .iter()
            .map(|ch| s["volume"][ch]["value"].as_u64().context("missing channel"))
            .collect::<Result<_>>()?;
        ensure!(!channels.is_empty());
        Ok(Self {
            index: s["index"].as_u64().context("index")?,
            serial: prop["object.serial"]
                .as_str()
                .context("PipeWire stream serial")?
                .into(),
            client: prop["application.process.id"]
                .as_str()
                .context("stream PID")?
                .into(),
            channels,
            volumes,
        })
    }
    fn ducked(&self) -> Self {
        Self {
            volumes: self.volumes.iter().map(|v| v / 4).collect(),
            ..self.clone()
        }
    }
    fn may_restore(&self, current: &Self) -> bool {
        self.ducked() == *current
    }
}

#[cfg(target_os = "linux")]
pub mod pulse {
    use super::*;
    use crate::{Finding, runner::runtime, unavailable};
    use std::{env, fs, process::Command, thread::sleep, time::Duration};

    fn read() -> Result<Stream> {
        let result = Command::new("pactl")
            .args(["-f", "json", "list", "sink-inputs"])
            .output()
            .map_err(unavailable)?;
        ensure!(result.status.success(), "pactl list failed");
        let inputs: Vec<Value> = serde_json::from_slice(&result.stdout)?;
        let pid = env::var("ZEN_AUDIO_PID").map_err(unavailable)?;
        let s = inputs
            .iter()
            .find(|v| {
                v["properties"]["application.process.id"] == pid
                    && v["properties"]["media.name"] == "ZenSpike"
            })
            .context("private test stream missing")
            .map_err(unavailable)?;
        Stream::parse(s).map_err(unavailable)
    }
    fn write(s: &Stream) -> Result<()> {
        let status = Command::new("pactl")
            .arg("set-sink-input-volume")
            .arg(s.index.to_string())
            .args(s.volumes.iter().map(u64::to_string))
            .status()?;
        ensure!(status.success(), "pactl write failed");
        for _ in 0..20 {
            if read()? == *s {
                return Ok(());
            }
            sleep(Duration::from_millis(20));
        }
        anyhow::bail!("server did not reproduce exact per-channel integers")
    }
    fn lower() -> Result<()> {
        let original = read()?;
        ensure!(original.ducked() != original, "stream already silent");
        let mut file = fs::File::create_new(runtime("volumes")?)?;
        serde_json::to_writer(&mut file, &original)?;
        file.sync_all()?;
        write(&original.ducked())
    }
    fn recover() -> Result<Stream> {
        let path = runtime("volumes")?;
        let original: Stream = serde_json::from_slice(&fs::read(&path)?)?;
        let current = read()?;
        if current != original {
            ensure!(
                original.may_restore(&current),
                "stream replaced or volume changed; refused overwrite"
            );
            write(&original)?;
        }
        fs::remove_file(path)?;
        Ok(original)
    }
    pub fn crash() -> Result<()> {
        lower()?;
        // SAFETY: simulate a hard crash of this worker only.
        unsafe {
            libc::raise(libc::SIGKILL);
        }
        anyhow::bail!("SIGKILL returned")
    }
    pub fn check(crashed: bool) -> Finding {
        use std::os::unix::process::ExitStatusExt;
        let original = read()?;
        if crashed {
            let status = Command::new(env::current_exe()?)
                .arg("--duck-crash")
                .status()?;
            ensure!(
                status.signal() == Some(libc::SIGKILL),
                "duck worker didn't reach crash"
            );
        } else {
            lower()?
        }
        let low = read()?;
        let restored = recover()?;
        ensure!(original == restored && original.may_restore(&low) && original == read()?);
        Ok(
            serde_json::json!({"before_and_after":original.volumes,"during":low.volumes,"crash":crashed}),
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn preserve_channel_order_and_skip_conflicts() {
        let s=Stream::parse(&serde_json::json!({"index":1,"channel_map":"right,left","volume":{"left":{"value":65535},"right":{"value":46001}},"properties":{"object.serial":"21","application.process.id":"3"}})).unwrap();
        assert_eq!(s.volumes, [46001, 65535]);
        let mut now = s.ducked();
        assert!(s.may_restore(&now));
        now.serial = "22".into();
        assert!(!s.may_restore(&now));
        now = s.ducked();
        now.volumes[1] += 1;
        assert!(!s.may_restore(&now));
    }
}
