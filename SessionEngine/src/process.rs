use anyhow::{Result, bail};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Provider {
    Codex,
    Claude,
    Kimi,
    Qwen,
    Grok,
    /// Antigravity CLI (`agy`), the successor of Gemini CLI.
    Antigravity,
}

impl std::fmt::Display for Provider {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::Codex => "Codex",
            Self::Claude => "Claude",
            Self::Kimi => "Kimi",
            Self::Qwen => "Qwen",
            Self::Grok => "Grok",
            Self::Antigravity => "Antigravity",
        })
    }
}

#[derive(Debug, Clone)]
pub struct Process {
    pub pid: u32,
    pub parent: u32,
    pub started: u64,
    pub tty: u32,
    pub stdin_tty: Option<u32>,
    pub cwd: Option<PathBuf>,
    pub provider: Option<Provider>,
    pub launcher: bool,
    pub is_codex: bool,
}

#[derive(Clone, Debug)]
pub struct WritableFile {
    pub path: PathBuf,
    pub device: u64,
    pub inode: u64,
}

fn named_provider(name: &str) -> Option<Provider> {
    match name {
        "codex" => Some(Provider::Codex),
        "claude" => Some(Provider::Claude),
        "kimi" | "kimi-code" => Some(Provider::Kimi),
        "qwen" | "qwen-code" => Some(Provider::Qwen),
        "grok" => Some(Provider::Grok),
        "antigravity" | "agy" => Some(Provider::Antigravity),
        _ => None,
    }
}

fn script_provider(path: &str) -> Option<Provider> {
    if !Path::new(path).is_absolute() {
        return None;
    }
    [
        ("/@openai/codex/", Provider::Codex),
        ("/@anthropic-ai/claude-code/", Provider::Claude),
        ("/@moonshot-ai/kimi-code/", Provider::Kimi),
        ("/@qwen-code/qwen-code/", Provider::Qwen),
        ("/@vibe-kit/grok-cli/", Provider::Grok),
    ]
    .into_iter()
    .find_map(|(package, provider)| path.contains(package).then_some(provider))
    .or_else(|| {
        Path::new(path)
            .file_name()
            .and_then(|s| s.to_str())
            .and_then(named_provider)
    })
}

fn script_runtime(name: &str) -> bool {
    matches!(name, "node" | "bun" | "python" | "python3") || name.starts_with("python3.")
}

fn classify(executable: &str, args: &[String]) -> Option<Provider> {
    let name = Path::new(executable).file_name()?.to_str()?;
    let argv0 = args
        .first()
        .and_then(|s| Path::new(s).file_name())
        .and_then(|s| s.to_str())
        .unwrap_or("");
    let runtime = script_runtime(name);
    let script = runtime
        .then(|| args.get(1).and_then(|s| script_provider(s)))
        .flatten();
    let provider = named_provider(name)
        .or_else(|| {
            executable
                .contains("/.local/share/claude/versions/")
                .then_some(Provider::Claude)
        })
        .or(script)
        // Some CLIs replace Node's argv with their process title, losing the script argument.
        .or_else(|| runtime.then(|| named_provider(argv0)).flatten())?;
    let offset = if script.is_some() { 2 } else { 1 };
    let tail = args.get(offset..).unwrap_or_default();
    let blocked: &[&str] = match provider {
        Provider::Codex => &[
            "exec",
            "e",
            "review",
            "app-server",
            "mcp-server",
            "mcp",
            "login",
            "logout",
            "completion",
            "debug",
            "apply",
        ],
        Provider::Claude => &[
            "mcp",
            "update",
            "install",
            "doctor",
            "auth",
            "agents",
            "gateway",
            "plugin",
            "plugins",
            "purge",
            "respawn",
            "rm",
            "logs",
            "stop",
            "kill",
            "ultrareview",
            "setup-token",
            "import",
            "upgrade",
            "auto-mode",
        ],
        Provider::Antigravity => &[
            "acp",
            "agent",
            "agents",
            "changelog",
            "help",
            "install",
            "mcp",
            "mic-serve",
            "models",
            "plugin",
            "plugins",
            "remote-control",
            "update",
            "usage",
        ],
        _ => &[
            "login",
            "logout",
            "auth",
            "acp",
            "web",
            "server",
            "serve",
            "mcp",
            "export",
            "provider",
            "doctor",
            "vis",
            "migrate",
            "upgrade",
            "update",
            "completion",
            "extensions",
            "plugins",
        ],
    };
    let mut i = 0;
    let mut first_positional = true;
    while i < tail.len() {
        let arg = &tail[i];
        if arg == "--" {
            break;
        }
        if arg.starts_with('-') {
            if matches!(arg.as_str(), "--help" | "-h" | "--version" | "-V")
                || (provider == Provider::Claude
                    && matches!(
                        arg.as_str(),
                        "-v" | "--bg" | "--background" | "--desktop" | "--cloud"
                    ))
                || (provider != Provider::Codex
                    && (matches!(
                        arg.as_str(),
                        "--print" | "--prompt" | "--headless" | "--acp" | "--wire" | "-p"
                    ) || arg.starts_with("--print=")
                        || arg.starts_with("--prompt=")
                        || (arg.starts_with("-p") && !arg.starts_with("--") && arg.len() > 2)))
            {
                return None;
            }
            let values: &[&str] = if provider == Provider::Codex {
                &[
                    "-m",
                    "--model",
                    "-c",
                    "--config",
                    "-C",
                    "--cd",
                    "-a",
                    "--ask-for-approval",
                    "-s",
                    "--sandbox",
                    "-p",
                    "--profile",
                    "-i",
                    "--image",
                    "--add-dir",
                ]
            } else if provider == Provider::Antigravity {
                &[
                    "--add-dir",
                    "--agent",
                    "--app_data_dir",
                    "--conversation",
                    "--effort",
                    "--gemini_dir",
                    "--input-format",
                    "--json-schema",
                    "--log-file",
                    "--mode",
                    "--model",
                    "--output-format",
                    "--print-timeout",
                    "--project",
                    "--settings",
                    "--prompt-interactive",
                    "-i",
                ]
            } else {
                &[
                    "-m",
                    "--model",
                    "--agent",
                    "--agents",
                    "--agent-file",
                    "--debug-file",
                    "--effort",
                    "--input-format",
                    "--output-format",
                    "--max-budget-usd",
                    "--fallback-model",
                    "--mcp-config",
                    "--plugin-dir",
                    "--json-schema",
                    "--setting-sources",
                    "--permission-mode",
                    "--system-prompt",
                    "--append-system-prompt",
                    "--settings",
                    "--allowedTools",
                    "--disallowedTools",
                    "--skills-dir",
                    "--add-dir",
                    "--prompt-interactive",
                    "-i",
                ]
            };
            if values.contains(&arg.as_str()) {
                i += 1;
            }
        } else {
            if first_positional && blocked.contains(&arg.as_str()) {
                return None;
            }
            first_positional = false;
        }
        i += 1;
    }
    Some(provider)
}

/// Use the kernel's launch executable only when an update unlinked the running image.
/// Permission errors must not be disguised as a successful executable lookup.
fn executable_path(live: Option<&str>, error: i32, launch: &str) -> Option<String> {
    live.map(str::to_owned).or_else(|| {
        (error == libc::ENOENT && Path::new(launch).is_absolute()).then(|| launch.to_owned())
    })
}

pub fn agents(table: &[Process]) -> Vec<Process> {
    let by_pid: HashMap<_, _> = table.iter().map(|p| (p.pid, p)).collect();
    table
        .iter()
        .filter(|p| {
            if p.provider.is_none() || p.tty == u32::MAX || p.stdin_tty != Some(p.tty) {
                return false;
            }
            if p.launcher
                && table.iter().any(|child| {
                    child.pid != p.pid
                        && !child.launcher
                        && child.provider == p.provider
                        && child.tty == p.tty
                        && descendant(child.pid, p.pid, table)
                })
            {
                return false;
            }
            let mut ancestor = p.parent;
            let mut visited = HashSet::new();
            while let Some(parent) = by_pid.get(&ancestor) {
                if !visited.insert(ancestor) {
                    return false;
                }
                if parent.provider == p.provider && parent.tty == p.tty && !parent.launcher {
                    return false;
                }
                ancestor = parent.parent;
            }
            true
        })
        .cloned()
        .collect()
}

pub fn descendant(pid: u32, ancestor: u32, table: &[Process]) -> bool {
    let mut cursor = pid;
    let mut visited = HashSet::new();
    while cursor != 0 && visited.insert(cursor) {
        if cursor == ancestor {
            return true;
        }
        let Some(p) = table.iter().find(|p| p.pid == cursor) else {
            return false;
        };
        cursor = p.parent;
    }
    false
}

#[cfg(target_os = "macos")]
fn read_info<T>(pid: i32, flavor: i32) -> Option<T> {
    use std::mem::{size_of, zeroed};
    // The libproc structures used by the caller are C POD with an exact size.
    let mut info: T = unsafe { zeroed() };
    let count = unsafe {
        libc::proc_pidinfo(
            pid,
            flavor,
            0,
            (&mut info as *mut T).cast(),
            size_of::<T>() as i32,
        )
    };
    (count == size_of::<T>() as i32).then_some(info)
}

#[cfg(target_os = "macos")]
fn process_start(info: &libc::proc_bsdinfo) -> u64 {
    info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
}

#[cfg(target_os = "macos")]
pub fn matches_identity(pid: u32, started: u64) -> bool {
    read_info::<libc::proc_bsdinfo>(pid as i32, libc::PROC_PIDTBSDINFO)
        .is_some_and(|info| info.pbi_status != 5 && process_start(&info) == started)
}

#[cfg(not(target_os = "macos"))]
pub fn matches_identity(_: u32, _: u64) -> bool {
    false
}

#[cfg(target_os = "macos")]
#[repr(C)]
struct FileInfo {
    flags: u32,
    status: u32,
    offset: i64,
    kind: i32,
    reserved: i32,
}

#[cfg(target_os = "macos")]
#[repr(C)]
struct FdPath {
    file: FileInfo,
    vnode: libc::vnode_info_path,
}

#[cfg(target_os = "macos")]
fn fd_path(pid: i32, fd: i32) -> Option<FdPath> {
    let mut path: FdPath = unsafe { std::mem::zeroed() };
    // PROC_PIDFDVNODEPATHINFO from the macOS sys/proc_info.h.
    let size = size_of::<FdPath>() as i32;
    let count =
        unsafe { libc::proc_pidfdinfo(pid, fd, 2, (&mut path as *mut FdPath).cast(), size) };
    (count == size).then_some(path)
}

#[cfg(target_os = "macos")]
fn vnode_path(info: &libc::vnode_info_path) -> PathBuf {
    use std::{ffi::OsString, os::unix::ffi::OsStringExt};
    let bytes = info
        .vip_path
        .iter()
        .flatten()
        .map(|&c| c as u8)
        .take_while(|&c| c != 0)
        .collect();
    PathBuf::from(OsString::from_vec(bytes))
}

/// Enumerate writable regular files for an owned process and discard an incomplete snapshot.
#[cfg(target_os = "macos")]
pub fn writable_files(pid: u32, started: u64) -> Option<Vec<WritableFile>> {
    const FWRITE: u32 = 0x02; // sys/fcntl.h
    const MAX_FDS: usize = 8192;
    let info = read_info::<libc::proc_bsdinfo>(pid as i32, libc::PROC_PIDTBSDINFO)?;
    if info.pbi_uid != unsafe { libc::getuid() }
        || process_start(&info) != started
        || info.pbi_status == 5
    {
        return None;
    }

    let bytes = unsafe {
        libc::proc_pidinfo(
            pid as i32,
            libc::PROC_PIDLISTFDS,
            0,
            std::ptr::null_mut(),
            0,
        )
    };
    if bytes <= 0 {
        return None;
    }
    let size = size_of::<libc::proc_fdinfo>();
    let reported = bytes as usize / size;
    if reported > MAX_FDS {
        return None;
    }
    // Leave room for descriptors opened between the sizing call and the snapshot.
    let mut descriptors: Vec<libc::proc_fdinfo> =
        vec![unsafe { std::mem::zeroed() }; (reported + 32).min(MAX_FDS)];
    let capacity = descriptors.len() * size;
    let bytes = unsafe {
        libc::proc_pidinfo(
            pid as i32,
            libc::PROC_PIDLISTFDS,
            0,
            descriptors.as_mut_ptr().cast(),
            capacity as i32,
        )
    };
    if bytes <= 0 || bytes as usize >= capacity || !(bytes as usize).is_multiple_of(size) {
        return None;
    }
    descriptors.truncate(bytes as usize / size);
    let files = descriptors
        .into_iter()
        .filter(|fd| fd.proc_fdtype == libc::PROX_FDTYPE_VNODE as u32)
        .filter_map(|fd| {
            let file = fd_path(pid as i32, fd.proc_fd)?;
            let stat = &file.vnode.vip_vi.vi_stat;
            if file.file.flags & FWRITE == 0
                || u32::from(stat.vst_mode) & libc::S_IFMT as u32 != libc::S_IFREG as u32
            {
                return None;
            }
            let path = vnode_path(&file.vnode);
            path.is_absolute().then_some(WritableFile {
                path,
                device: u64::from(stat.vst_dev),
                inode: stat.vst_ino,
            })
        })
        .collect();
    matches_identity(pid, started).then_some(files)
}

#[cfg(not(target_os = "macos"))]
pub fn writable_files(_: u32, _: u64) -> Option<Vec<WritableFile>> {
    None
}

#[cfg(target_os = "macos")]
pub fn scan() -> Result<Vec<Process>> {
    use std::mem::size_of;
    fn c_text(bytes: &[libc::c_char]) -> String {
        let data: Vec<_> = bytes
            .iter()
            .take_while(|&&c| c != 0)
            .map(|&c| c as u8)
            .collect();
        String::from_utf8_lossy(&data).into_owned()
    }
    fn argv(pid: i32) -> Option<(String, Vec<String>)> {
        let mut mib = [libc::CTL_KERN, libc::KERN_PROCARGS2, pid];
        let mut len = 0;
        if unsafe {
            libc::sysctl(
                mib.as_mut_ptr(),
                3,
                std::ptr::null_mut(),
                &mut len,
                std::ptr::null_mut(),
                0,
            )
        } != 0
            || !(4..=1_048_576).contains(&len)
        {
            return None;
        }
        let mut bytes = vec![0u8; len];
        if unsafe {
            libc::sysctl(
                mib.as_mut_ptr(),
                3,
                bytes.as_mut_ptr().cast(),
                &mut len,
                std::ptr::null_mut(),
                0,
            )
        } != 0
        {
            return None;
        }
        bytes.truncate(len);
        let argc = i32::from_ne_bytes(bytes.get(..4)?.try_into().ok()?);
        if !(1..=4096).contains(&argc) {
            return None;
        }
        let mut pos = 4;
        while *bytes.get(pos)? != 0 {
            pos += 1;
        }
        let launch = String::from_utf8_lossy(&bytes[4..pos]).into_owned();
        while bytes.get(pos) == Some(&0) {
            pos += 1;
        }
        let mut args = Vec::new();
        for _ in 0..argc {
            let end = bytes.get(pos..)?.iter().position(|&b| b == 0)? + pos;
            args.push(String::from_utf8_lossy(&bytes[pos..end]).into_owned());
            pos = end + 1;
        }
        Some((launch, args))
    }
    let count = unsafe { libc::proc_listallpids(std::ptr::null_mut(), 0) };
    if count <= 0 {
        bail!(
            "Cannot enumerate processes: {}",
            std::io::Error::last_os_error()
        );
    }
    let mut pids = vec![0i32; count as usize + 256];
    let n = unsafe {
        libc::proc_listallpids(
            pids.as_mut_ptr().cast(),
            (pids.len() * size_of::<i32>()) as i32,
        )
    };
    if n <= 0 {
        bail!("Cannot read process snapshot");
    }
    let uid = unsafe { libc::getuid() };
    let mut table = Vec::new();
    for pid in pids.into_iter().take(n as usize) {
        let Some(info) = read_info::<libc::proc_bsdinfo>(pid, libc::PROC_PIDTBSDINFO) else {
            continue;
        };
        if info.pbi_status == 5 {
            continue;
        }
        let mut p = Process {
            pid: pid as u32,
            parent: info.pbi_ppid,
            started: process_start(&info),
            tty: info.e_tdev,
            stdin_tty: None,
            cwd: None,
            provider: None,
            launcher: false,
            // Includes the shared server, which is deliberately not an interactive agent.
            is_codex: info.pbi_uid == uid && c_text(&info.pbi_comm).starts_with("codex"),
        };
        if p.tty != u32::MAX && info.pbi_uid == uid {
            let mut path = [0i8; 4096];
            let len =
                unsafe { libc::proc_pidpath(pid, path.as_mut_ptr().cast(), path.len() as u32) };
            let error = if len > 0 {
                0
            } else {
                std::io::Error::last_os_error().raw_os_error().unwrap_or(0)
            };
            let live = (len > 0).then(|| c_text(&path));
            let candidate = live.as_ref().is_some_and(|path| {
                Path::new(path)
                    .file_name()
                    .and_then(|name| name.to_str())
                    .is_some_and(|name| named_provider(name).is_some() || script_runtime(name))
                    || path.contains("/.local/share/claude/versions/")
            });
            if (candidate || error == libc::ENOENT)
                && let Some((launch, args)) = argv(pid)
                && let Some(executable) = executable_path(live.as_deref(), error, &launch)
            {
                p.provider = classify(&executable, &args);
                p.launcher = Path::new(&executable)
                    .file_name()
                    .is_some_and(|s| s == "node" || s == "bun");
            }
            if p.provider.is_some() {
                p.stdin_tty = fd_path(pid, 0).map(|fd| fd.vnode.vip_vi.vi_stat.vst_rdev);
                if let Some(cwd) =
                    read_info::<libc::proc_vnodepathinfo>(pid, libc::PROC_PIDVNODEPATHINFO)
                {
                    // Kernel provides a NUL-terminated MAXPATHLEN buffer.
                    let path = vnode_path(&cwd.pvi_cdir);
                    if path.is_absolute() {
                        p.cwd = Some(path);
                    }
                }
            }
        }
        table.push(p);
    }
    Ok(table)
}

#[cfg(not(target_os = "macos"))]
pub fn scan() -> Result<Vec<Process>> {
    bail!("The AI Fleet session engine supports macOS only")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    #[cfg(target_os = "macos")]
    fn enumerates_writable_files_for_the_exact_process() {
        use std::{fs, os::unix::fs::MetadataExt};
        let pid = std::process::id();
        let started = process_start(&read_info(pid as i32, libc::PROC_PIDTBSDINFO).unwrap());
        let root = std::env::temp_dir().join(format!("fleet-native-fds-{pid}"));
        fs::create_dir(&root).unwrap();
        struct Cleanup(PathBuf);
        impl Drop for Cleanup {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }
        let _cleanup = Cleanup(root.clone());
        let output = root.join("output.jsonl");
        let _writer = fs::File::create(&output).unwrap();
        let input = root.join("input.jsonl");
        fs::write(&input, b"fixture").unwrap();
        let _reader = fs::File::open(&input).unwrap();
        let info = output.metadata().unwrap();
        let paths = writable_files(pid, started).unwrap();
        assert!(
            paths
                .iter()
                .any(|file| file.path == output.canonicalize().unwrap()
                    && file.inode == info.ino()
                    && file.device == info.dev())
        );
        assert!(
            !paths
                .iter()
                .any(|file| file.path == input.canonicalize().unwrap())
        );
        assert!(writable_files(pid, started + 1).is_none());
    }

    fn agent(pid: u32, parent: u32) -> Process {
        Process {
            pid,
            parent,
            started: 1,
            tty: 7,
            stdin_tty: Some(7),
            cwd: None,
            provider: Some(Provider::Codex),
            launcher: false,
            is_codex: true,
        }
    }
    #[test]
    fn unlinked_images_use_only_kernel_launch_paths_and_only_for_enoent() {
        for path in [
            "/old/codex",
            "/old/.local/share/claude/versions/1.2.3",
            "/old/node",
            "/old/kimi",
        ] {
            assert_eq!(
                executable_path(None, libc::ENOENT, path).as_deref(),
                Some(path)
            );
            assert_eq!(executable_path(None, libc::EPERM, path), None);
            assert_eq!(executable_path(None, libc::EACCES, path), None);
        }
        assert_eq!(executable_path(None, libc::ENOENT, "codex"), None);
        assert_eq!(
            executable_path(Some("/live/codex"), 0, "/old/codex").as_deref(),
            Some("/live/codex")
        );
    }

    #[test]
    fn recognizes_all_providers_without_counting_one_shot_or_server_modes() {
        for (name, provider) in [
            ("kimi", Provider::Kimi),
            ("kimi-code", Provider::Kimi),
            ("qwen", Provider::Qwen),
            ("grok", Provider::Grok),
        ] {
            let parse = |tail: &[&str]| {
                let args: Vec<_> = std::iter::once(name)
                    .chain(tail.iter().copied())
                    .map(str::to_owned)
                    .collect();
                classify(&format!("/bin/{name}"), &args)
            };
            assert_eq!(parse(&[]), Some(provider));
            assert_eq!(parse(&["--model", "login"]), Some(provider));
            for tail in [
                &["login"][..],
                &["acp"],
                &["--prompt", "fixture"],
                &["-pfixture"],
                &["--help"],
                &["--headless"],
            ] {
                assert_eq!(parse(tail), None, "{name}: {tail:?}");
            }
        }
        let args = |s: &[&str]| s.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        // Antigravity CLI: the cask's `agy` wrapper execs a binary named `antigravity`.
        let agy = |tail: &[&str]| {
            let argv: Vec<_> = std::iter::once("antigravity")
                .chain(tail.iter().copied())
                .collect();
            classify(
                "/opt/homebrew/Caskroom/antigravity-cli/1.5.15/antigravity",
                &args(&argv),
            )
        };
        for tail in [
            &[][..],
            &["--mode", "plan"],
            &[
                "--gemini_dir",
                "/tmp/Account A",
                "--app_data_dir",
                "antigravity-cli",
            ],
            &["-i", "mcp"],
            &["--continue"],
        ] {
            assert_eq!(agy(tail), Some(Provider::Antigravity), "{tail:?}");
        }
        for tail in [
            &["mcp"][..],
            &["models"],
            &["usage", "--json"],
            &["--print", "x"],
            &["-p", "x"],
            &["--help"],
        ] {
            assert_eq!(agy(tail), None, "{tail:?}");
        }
        assert_eq!(
            classify(
                "/bin/node",
                &args(&["node", "/pkg/@moonshot-ai/kimi-code/cli.js"])
            ),
            Some(Provider::Kimi)
        );
        assert_eq!(
            classify("/bin/node", &args(&["kimi-code"])),
            Some(Provider::Kimi)
        );
        assert_eq!(classify("/bin/gemini", &args(&["gemini"])), None);
        assert_eq!(
            classify(
                "/bin/node",
                &args(&["node", "/pkg/@google/gemini-cli/index.js"])
            ),
            None
        );
        assert_eq!(
            classify(
                "/bin/node",
                &args(&["node", "/pkg/@qwen-code/qwen-code/cli.js"])
            ),
            Some(Provider::Qwen)
        );
        assert_eq!(
            classify("/bin/node", &args(&["node", "/unrelated/gemini.js"])),
            None
        );
        assert_eq!(classify("/bin/vim", &args(&["codex"])), None);
    }

    #[test]
    fn keeps_independent_instances_but_excludes_helpers_and_piped_commands() {
        let mut piped = agent(4, 0);
        piped.stdin_tty = None;
        assert_eq!(
            agents(&[agent(1, 0), agent(2, 1), agent(3, 0), piped])
                .iter()
                .map(|p| p.pid)
                .collect::<Vec<_>>(),
            vec![1, 3]
        );
    }
    #[test]
    fn recognizes_interactive_resume_and_excludes_noninteractive_modes() {
        let args = |s: &str| s.split_whitespace().map(str::to_owned).collect::<Vec<_>>();
        assert_eq!(
            classify("/bin/codex", &args("codex resume")),
            Some(Provider::Codex)
        );
        assert_eq!(classify("/bin/codex", &args("codex exec")), None);
        assert_eq!(classify("/bin/claude", &args("claude --print hi")), None);
        assert_eq!(
            classify("/bin/claude", &args("claude")),
            Some(Provider::Claude)
        );
        assert_eq!(
            classify("/bin/codex", &args("codex --model review resume")),
            Some(Provider::Codex)
        );
        assert_eq!(
            classify("/bin/codex", &args("codex --model model exec")),
            None
        );
        assert_eq!(classify("/bin/claude", &args("claude --print=hello")), None);
        assert_eq!(
            classify("/bin/claude", &args("claude -c --print hello")),
            None
        );
        assert_eq!(
            classify(
                "/bin/claude",
                &args("claude --output-format json --print hello")
            ),
            None
        );
        assert_eq!(classify("/bin/claude", &args("claude -phello")), None);
        assert_eq!(classify("/bin/claude", &args("claude --background")), None);
    }
    #[test]
    fn ancestry_crosses_unclassified_login_but_never_an_unrelated_root() {
        let mut login = agent(1, 0);
        login.provider = None;
        let mut shell = agent(2, 1);
        shell.provider = None;
        let table = [login, shell, agent(3, 2)];
        assert!(descendant(3, 1, &table));
        assert!(!descendant(3, 9, &table));
        assert_eq!(agents(&table).len(), 1);
    }
    #[test]
    fn native_child_replaces_node_launcher_without_duplicate_or_wrong_cwd() {
        let mut launcher = agent(1, 0);
        launcher.launcher = true;
        launcher.cwd = Some("/launcher".into());
        let mut native = agent(2, 1);
        native.cwd = Some("/agent".into());
        let found = agents(&[launcher, native]);
        assert_eq!(found.len(), 1);
        assert_eq!(found[0].pid, 2);
        assert_eq!(found[0].cwd.as_deref(), Some(Path::new("/agent")));
    }
}
