use anyhow::{Context, Result, bail};
use std::{
    io::{self, Read},
    os::fd::AsRawFd,
    process::{ChildStdout, Command, Stdio},
    thread,
    time::{Duration, Instant},
};

pub fn output(mut command: Command, timeout: Duration) -> Result<String> {
    let mut child = command
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .context("Cannot start helper")?;
    let deadline = Instant::now() + timeout;
    let result = (|| {
        let output = read_output(
            child.stdout.take().context("Missing helper stdout")?,
            deadline,
        )?;
        loop {
            if let Some(status) = child.try_wait()? {
                if !status.success() {
                    bail!("Helper failed: {status}");
                }
                return String::from_utf8(output).context("Invalid helper output");
            }
            let remaining = deadline
                .checked_duration_since(Instant::now())
                .context("Helper timed out")?;
            thread::sleep(remaining.min(Duration::from_millis(5)));
        }
    })();
    if result.is_err() {
        let _ = child.kill();
        let _ = child.wait();
    }
    result
}

fn read_output(mut stdout: ChildStdout, deadline: Instant) -> Result<Vec<u8>> {
    const LIMIT: usize = 32_768;
    let fd = stdout.as_raw_fd();
    let flags = unsafe { libc::fcntl(fd, libc::F_GETFL) };
    if flags < 0 || unsafe { libc::fcntl(fd, libc::F_SETFL, flags | libc::O_NONBLOCK) } < 0 {
        return Err(io::Error::last_os_error().into());
    }
    let mut bytes = Vec::new();
    let mut chunk = [0; 4096];
    let mut event = libc::pollfd {
        fd,
        events: libc::POLLIN,
        revents: 0,
    };
    loop {
        let remaining = deadline
            .checked_duration_since(Instant::now())
            .context("Helper timed out")?;
        match stdout.read(&mut chunk) {
            Ok(0) => return Ok(bytes),
            Ok(count) => {
                if bytes.len() + count > LIMIT {
                    bail!("Helper output exceeds its size limit");
                }
                bytes.extend_from_slice(&chunk[..count]);
            }
            Err(error) if error.kind() == io::ErrorKind::Interrupted => continue,
            Err(error) if error.kind() == io::ErrorKind::WouldBlock => {
                let millis = remaining.as_millis().clamp(1, i32::MAX as u128) as i32;
                let ready = unsafe { libc::poll(&mut event, 1, millis) };
                if ready == 0 {
                    bail!("Helper timed out");
                }
                if ready < 0 {
                    let error = io::Error::last_os_error();
                    if error.kind() != io::ErrorKind::Interrupted {
                        return Err(error.into());
                    }
                }
            }
            Err(error) => return Err(error.into()),
        }
    }
}
