use crate::Finding;
use anyhow::{Context, Result, ensure};
use serde_json::json;
use std::{
    env, fs, os::unix::process::CommandExt, process::Command, thread::sleep, time::Duration,
};

fn prctl(option: i32, arg: i32) -> std::io::Result<()> {
    // SAFETY: both options used here take an integer and three zero arguments.
    if unsafe {
        libc::prctl(
            option,
            arg as libc::c_ulong,
            0 as libc::c_ulong,
            0 as libc::c_ulong,
            0 as libc::c_ulong,
        )
    } == -1
    {
        return Err(std::io::Error::last_os_error());
    }
    Ok(())
}

// The intermediate process simulates the app crashing. Run on its long-lived
// main thread: Linux ties the death signal to the thread that created the child.
pub fn parent() -> Result<()> {
    let pid = std::process::id();
    let mut cmd = Command::new("sleep");
    cmd.arg("20").process_group(0);
    // SAFETY: after fork, only raw Linux syscalls and allocation-free errors.
    unsafe {
        cmd.pre_exec(move || {
            prctl(libc::PR_SET_PDEATHSIG, libc::SIGKILL)?;
            if libc::getppid() as u32 != pid {
                return Err(std::io::Error::from_raw_os_error(libc::ESRCH));
            }
            Ok(())
        });
    }
    let mut child = cmd.spawn()?;
    let id = child.id() as i32;
    // SAFETY: only query the live child.
    ensure!(
        unsafe { libc::getpgid(id) } == id,
        "child is not group leader"
    );
    fs::write(crate::runner::runtime("pid")?, id.to_string())?;
    let _ = child.wait();
    Ok(())
}

pub fn check() -> Finding {
    prctl(libc::PR_SET_CHILD_SUBREAPER, 1)?;
    let path = crate::runner::runtime("pid")?;
    let _ = fs::remove_file(&path);
    let mut app = Command::new(env::current_exe()?).arg("--parent").spawn()?;
    for _ in 0..150 {
        if path.exists() && fs::metadata(&path)?.len() > 0 {
            break;
        }
        sleep(Duration::from_millis(10));
    }
    app.kill()?;
    app.wait()?;
    let id: i32 = fs::read_to_string(path)
        .context("parent did not report brain pid")?
        .parse()?;
    ensure!(id > 1);
    let mut status = 0;
    for _ in 0..100 {
        // SAFETY: waitpid writes to a live integer. Only reap our adopted child.
        let result = unsafe { libc::waitpid(id, &mut status, libc::WNOHANG) };
        if result == id {
            ensure!(
                libc::WIFSIGNALED(status) && libc::WTERMSIG(status) == libc::SIGKILL,
                "unexpected exit {status}"
            );
            return Ok(json!(
                "group leader reaped after app SIGKILL; descendants not covered"
            ));
        }
        ensure!(result == 0, "waitpid failed");
        sleep(Duration::from_millis(10));
    }
    // SAFETY: the unreaped leader pins this private process group.
    unsafe {
        libc::kill(-id, libc::SIGKILL);
        libc::waitpid(id, &mut status, 0);
    }
    anyhow::bail!("child survived parent death")
}
