use anyhow::{Result, ensure};
use std::{
    fs::File,
    io::{BufRead, BufReader, Write},
    os::windows::{
        ffi::OsStrExt,
        io::{AsRawHandle, FromRawHandle, OwnedHandle},
    },
    path::Path,
};
use windows::{
    Win32::{
        Foundation::*,
        System::{JobObjects::*, Threading::*},
    },
    core::{PCWSTR, PWSTR},
};

fn inherit(source: impl AsRawHandle) -> Result<OwnedHandle> {
    let mut dest = HANDLE::default();
    // SAFETY: DuplicateHandle creates one new owned handle in this process.
    // The pipe end passed by value closes after duplication.
    unsafe {
        let p = GetCurrentProcess();
        DuplicateHandle(
            p,
            HANDLE(source.as_raw_handle()),
            p,
            &mut dest,
            0,
            true,
            DUPLICATE_SAME_ACCESS,
        )?;
        Ok(OwnedHandle::from_raw_handle(dest.0))
    }
}

struct Attributes(LPPROC_THREAD_ATTRIBUTE_LIST);
impl Drop for Attributes {
    fn drop(&mut self) {
        // SAFETY: Only constructed after successful initialization. Storage
        // remains in the caller's scope until after this guard is dropped.
        unsafe {
            DeleteProcThreadAttributeList(self.0);
        }
    }
}

pub struct Brain {
    job: OwnedHandle,
    process: OwnedHandle,
    input: std::io::PipeWriter,
    output: BufReader<std::io::PipeReader>,
}

impl Brain {
    /// Start in the job atomically, so even a child spawned from main's
    /// first instruction belongs to it. Only the three pipe ends are inherited.
    pub fn spawn(exe: &Path, args: &[&str]) -> Result<Self> {
        let (read, input) = std::io::pipe()?;
        let (output, write) = std::io::pipe()?;
        let stdin = inherit(read)?;
        let stdout = inherit(write)?;
        let stderr = inherit(File::options().write(true).open("NUL")?)?;
        let handles = [&stdin, &stdout, &stderr].map(|h| HANDLE(h.as_raw_handle()));
        let app: Vec<_> = exe.as_os_str().encode_wide().chain([0]).collect();
        let mut cmd = vec![34u16];
        cmd.extend_from_slice(&app[..app.len() - 1]);
        cmd.push(34);
        for arg in args {
            ensure!(
                !arg.contains(['"', '\0']) && !arg.ends_with('\\'),
                "invalid child argument"
            );
            cmd.extend(format!(" \"{arg}\"").encode_utf16());
        }
        cmd.push(0);
        // SAFETY: All attribute values, pointer-aligned storage, mutable command
        // line and extended startup info outlive CreateProcessW. Successful
        // creation transfers ownership of both returned handles to us.
        unsafe {
            let job = CreateJobObjectW(None, None)?;
            let owner = OwnedHandle::from_raw_handle(job.0);
            let mut info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
            info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
            SetInformationJobObject(
                job,
                JobObjectExtendedLimitInformation,
                (&raw const info).cast(),
                size_of_val(&info) as u32,
            )?;
            let mut bytes = 0;
            let _ = InitializeProcThreadAttributeList(None, 2, None, &mut bytes);
            ensure!(bytes > 0, "attribute size query failed");
            let mut storage = vec![0usize; bytes.div_ceil(size_of::<usize>())];
            let list = LPPROC_THREAD_ATTRIBUTE_LIST(storage.as_mut_ptr().cast());
            InitializeProcThreadAttributeList(Some(list), 2, None, &mut bytes)?;
            let _guard = Attributes(list);
            for (id, values) in [
                (PROC_THREAD_ATTRIBUTE_HANDLE_LIST, handles.as_slice()),
                (PROC_THREAD_ATTRIBUTE_JOB_LIST, std::slice::from_ref(&job)),
            ] {
                UpdateProcThreadAttribute(
                    list,
                    0,
                    id as usize,
                    Some(values.as_ptr().cast()),
                    size_of_val(values),
                    None,
                    None,
                )?;
            }
            let si = STARTUPINFOEXW {
                StartupInfo: STARTUPINFOW {
                    cb: size_of::<STARTUPINFOEXW>() as u32,
                    dwFlags: STARTF_USESTDHANDLES,
                    hStdInput: handles[0],
                    hStdOutput: handles[1],
                    hStdError: handles[2],
                    ..Default::default()
                },
                lpAttributeList: list,
            };
            let mut pi = PROCESS_INFORMATION::default();
            CreateProcessW(
                PCWSTR(app.as_ptr()),
                Some(PWSTR(cmd.as_mut_ptr())),
                None,
                None,
                true,
                EXTENDED_STARTUPINFO_PRESENT | CREATE_NO_WINDOW,
                None,
                None,
                &si.StartupInfo,
                &mut pi,
            )?;
            drop(OwnedHandle::from_raw_handle(pi.hThread.0));
            Ok(Self {
                job: owner,
                process: OwnedHandle::from_raw_handle(pi.hProcess.0),
                input,
                output: BufReader::new(output),
            })
        }
    }
    pub fn request(&mut self, message: &serde_json::Value) -> Result<serde_json::Value> {
        writeln!(self.input, "{message}")?;
        self.input.flush()?;
        let mut line = String::new();
        ensure!(self.output.read_line(&mut line)? > 0, "child closed stdout");
        Ok(serde_json::from_str(&line)?)
    }

    pub fn check_kill(self) -> Result<()> {
        // SAFETY: The process handle stays open through both waits. Keep stdin
        // open too, so EOF cannot masquerade as job termination.
        unsafe {
            let process = HANDLE(self.process.as_raw_handle());
            ensure!(
                WaitForSingleObject(process, 0) == WAIT_TIMEOUT,
                "child exited early"
            );
            drop(self.job);
            ensure!(
                WaitForSingleObject(process, 3000) == WAIT_OBJECT_0,
                "child survived job close"
            );
        }
        Ok(())
    }
}
