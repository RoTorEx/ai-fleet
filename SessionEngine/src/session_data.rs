//! Optional metadata from a provider file bound to a live process, never by recency.
use crate::{
    model::Session,
    process::{Provider, WritableFile},
};
use serde_json::Value;
use std::{
    collections::HashMap,
    fs::{self, File, OpenOptions},
    io::{Read, Seek, SeekFrom},
    os::unix::fs::{MetadataExt, OpenOptionsExt},
    path::{Path, PathBuf},
    time::SystemTime,
};
use time::{OffsetDateTime, format_description::well_known::Rfc3339, macros::format_description};

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Metadata {
    pub model: Option<String>,
    pub reasoning: Option<String>,
    pub updated_at: Option<SystemTime>,
    pub requested_at: Option<SystemTime>,
    pub request: Option<String>,
    pub last_message: Option<String>,
    /// What the agent asked through its question tool and the user has not answered yet.
    pub question: Option<String>,
    /// The latest tool call still waiting for its result, as one line: what an approval approves.
    pub pending_tool: Option<String>,
    /// Provider IDs of the pending tool call and question, so a new request reads as new.
    pub pending_tool_id: Option<String>,
    pub question_id: Option<String>,
}

// A bounded tail keeps refresh work independent of the complete conversation size.
const TAIL_BYTES: u64 = 1_048_576;

const REGISTRATION_BYTES: u64 = 16_384;

pub fn read_claude(
    sessions: &[&Session],
    cache: &mut TranscriptCache,
) -> HashMap<String, Metadata> {
    let Some(home) = std::env::var_os("HOME").map(PathBuf::from) else {
        return HashMap::new();
    };
    let claude_roots = claude_roots(&home);
    sessions
        .iter()
        .filter_map(|s| {
            let (path, id) = unique_binding(
                claude_roots
                    .iter()
                    .filter_map(|root| claude_binding(s, root)),
            )?;
            let metadata = cache.read(&path, None, Provider::Claude, &id, |text| {
                parse(text, Provider::Claude, &id)
            })?;
            Some((s.id.clone(), metadata))
        })
        .collect()
}

/// Claude Code registers each session in `<config dir>/sessions/<pid>.json`. A terminal that
/// Switch pointed at a saved account runs with that account's config directory, so its sessions
/// live there, not in the default one. The PID and start-time check keeps any root unambiguous.
fn claude_roots(home: &Path) -> Vec<PathBuf> {
    // The default home always counts: an inherited override does not move native sessions.
    let mut roots: Vec<PathBuf> = std::env::var_os("CLAUDE_CONFIG_DIR")
        .map(PathBuf::from)
        .into_iter()
        .collect();
    roots.push(home.join(".claude"));
    let profiles = home.join("Library/Application Support/AI Fleet/ProviderProfiles/claude");
    if let Ok(entries) = std::fs::read_dir(profiles) {
        let mut found: Vec<_> = entries
            .flatten()
            .map(|e| e.path())
            .filter(|p| p.join("sessions").is_dir())
            .collect();
        found.sort();
        roots.extend(found);
    }
    let mut seen = std::collections::HashSet::new();
    roots.retain(|r| seen.insert(r.clone()));
    roots
}

/// One conversation across all roots. Roots may share `projects` through a link, so the same
/// transcript can be found twice; two different transcripts mean the binding is ambiguous.
fn unique_binding(found: impl Iterator<Item = (PathBuf, String)>) -> Option<(PathBuf, String)> {
    let mut distinct: Vec<(PathBuf, String)> = Vec::new();
    for (path, id) in found {
        let canonical = std::fs::canonicalize(&path).unwrap_or(path);
        if !distinct.iter().any(|(p, _)| p == &canonical) {
            distinct.push((canonical, id));
        }
    }
    (distinct.len() == 1).then(|| distinct.remove(0))
}

fn claude_binding(s: &Session, root: &Path) -> Option<(PathBuf, String)> {
    let (registry, info) = open_regular(&root.join("sessions").join(format!("{}.json", s.pid)))?;
    if info.len() > REGISTRATION_BYTES {
        return None;
    }
    let mut text = Vec::new();
    registry
        .take(REGISTRATION_BYTES + 1)
        .read_to_end(&mut text)
        .ok()?;
    if text.len() as u64 > REGISTRATION_BYTES {
        return None;
    }
    let v: Value = serde_json::from_slice(&text).ok()?;
    let start = OffsetDateTime::from_unix_timestamp((s.started / 1_000_000) as i64).ok()?;
    let format = format_description!(
        "[weekday repr:short] [month repr:short] [day padding:space] [hour]:[minute]:[second] [year]"
    );
    if v["pid"].as_u64()? != s.pid as u64
        || v["pidDomain"] != "darwin"
        || v["kind"] != "interactive"
        || v["procStart"].as_str()? != start.format(format).ok()?
    {
        return None;
    }
    let id = v["sessionId"].as_str()?;
    if id.len() != 36 || !id.chars().all(|c| c.is_ascii_hexdigit() || c == '-') {
        return None;
    }
    // Some profiles share the projects directory. Resolve that root once before applying containment.
    let projects = fs::canonicalize(root.join("projects")).ok()?;
    let mut matches = fs::read_dir(&projects).ok()?.flatten().filter_map(|entry| {
        let candidate = entry.path().join(format!("{id}.jsonl"));
        if !candidate.is_file() {
            return None;
        }
        let candidate = fs::canonicalize(candidate).ok()?;
        candidate.starts_with(&projects).then_some(candidate)
    });
    let path = matches.next()?;
    matches.next().is_none().then(|| (path, id.to_owned()))
}

pub fn read_qwen(sessions: &[&Session], cache: &mut TranscriptCache) -> HashMap<String, Metadata> {
    let Some(home) = std::env::var_os("HOME").map(PathBuf::from) else {
        return HashMap::new();
    };
    let roots = qwen_roots(&home);
    sessions
        .iter()
        .filter(|s| s.provider == Provider::Qwen)
        .filter_map(|s| {
            let (path, id) = unique_binding(roots.iter().filter_map(|root| qwen_binding(s, root)))?;
            let metadata = cache.read(&path, None, Provider::Qwen, &id, |text| {
                parse(text, Provider::Qwen, &id)
            })?;
            Some((s.id.clone(), metadata))
        })
        .collect()
}

fn qwen_roots(home: &Path) -> Vec<PathBuf> {
    let mut roots: Vec<PathBuf> = std::env::var_os("QWEN_HOME")
        .map(PathBuf::from)
        .into_iter()
        .collect();
    roots.push(home.join(".qwen"));
    let mut seen = std::collections::HashSet::new();
    roots.retain(|r| seen.insert(r.clone()));
    roots
}

fn qwen_binding(s: &Session, root: &Path) -> Option<(PathBuf, String)> {
    let (registry, info) = open_regular(&root.join("sessions").join(format!("{}.json", s.pid)))?;
    if info.len() > REGISTRATION_BYTES {
        return None;
    }
    let mut text = Vec::new();
    registry
        .take(REGISTRATION_BYTES + 1)
        .read_to_end(&mut text)
        .ok()?;
    if text.len() as u64 > REGISTRATION_BYTES {
        return None;
    }
    let v: Value = serde_json::from_slice(&text).ok()?;
    if v["pid"].as_u64()? != s.pid as u64 || v["kind"] != "tui" {
        return None;
    }
    // Verify the session file belongs to this live process, not a recycled PID from earlier.
    let started_ms = v["startedAt"].as_u64()?;
    let proc_ms = s.started / 1_000;
    if started_ms.abs_diff(proc_ms) > 60_000 {
        return None;
    }
    let id = v["sessionId"].as_str()?;
    if id.len() != 36 || !id.chars().all(|c| c.is_ascii_hexdigit() || c == '-') {
        return None;
    }
    let projects = fs::canonicalize(root.join("projects")).ok()?;
    let mut matches = fs::read_dir(&projects).ok()?.flatten().filter_map(|entry| {
        let candidate = entry.path().join("chats").join(format!("{id}.jsonl"));
        if !candidate.is_file() {
            return None;
        }
        let candidate = fs::canonicalize(candidate).ok()?;
        candidate.starts_with(&projects).then_some(candidate)
    });
    let path = matches.next()?;
    matches.next().is_none().then(|| (path, id.to_owned()))
}

pub fn open_regular(path: &Path) -> Option<(File, fs::Metadata)> {
    // Check the opened file and keep open() from waiting on a pipe.
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NONBLOCK | libc::O_NOFOLLOW)
        .open(path)
        .ok()?;
    let info = file.metadata().ok()?;
    info.is_file().then_some((file, info))
}

pub fn open_writable(file: &WritableFile) -> Option<(File, fs::Metadata)> {
    let (handle, info) = open_regular(&file.path)?;
    (info.dev() == file.device && info.ino() == file.inode).then_some((handle, info))
}

#[derive(PartialEq, Eq)]
pub struct FileVersion {
    device: u64,
    inode: u64,
    len: u64,
    modified: (i64, i64),
    changed: (i64, i64),
}

impl From<&fs::Metadata> for FileVersion {
    fn from(info: &fs::Metadata) -> Self {
        Self {
            device: info.dev(),
            inode: info.ino(),
            len: info.len(),
            modified: (info.mtime(), info.mtime_nsec()),
            changed: (info.ctime(), info.ctime_nsec()),
        }
    }
}

struct CachedTranscript {
    version: FileVersion,
    provider: Provider,
    id: String,
    metadata: Metadata,
    visited: bool,
}

#[derive(Default)]
pub struct TranscriptCache {
    entries: HashMap<PathBuf, CachedTranscript>,
}

impl TranscriptCache {
    pub fn read(
        &mut self,
        path: &Path,
        writable: Option<&WritableFile>,
        provider: Provider,
        id: &str,
        parse: impl FnOnce(&str) -> Metadata,
    ) -> Option<Metadata> {
        let (file, info) = if let Some(writable) = writable {
            open_writable(writable)?
        } else {
            open_regular(path)?
        };
        let version = FileVersion::from(&info);
        if let Some(entry) = self.entries.get_mut(path)
            && entry.version == version
            && entry.provider == provider
            && entry.id == id
        {
            entry.visited = true;
            return Some(entry.metadata.clone());
        }
        let text = tail(file, version.len)?;
        let metadata = parse(&text);
        self.entries.insert(
            path.to_owned(),
            CachedTranscript {
                version,
                provider,
                id: id.into(),
                metadata: metadata.clone(),
                visited: true,
            },
        );
        Some(metadata)
    }

    pub fn finish_pass(&mut self) {
        self.entries
            .retain(|_, entry| std::mem::take(&mut entry.visited));
    }
}

fn tail(mut file: File, len: u64) -> Option<String> {
    let start = len.saturating_sub(TAIL_BYTES);
    file.seek(SeekFrom::Start(start)).ok()?;
    let mut bytes = Vec::new();
    file.take(len - start).read_to_end(&mut bytes).ok()?;
    let text = String::from_utf8_lossy(&bytes);
    Some(if start > 0 {
        text.split_once('\n')?.1.to_owned()
    } else {
        text.into_owned()
    })
}

fn timestamp(v: &Value) -> Option<SystemTime> {
    Some(OffsetDateTime::parse(v.as_str()?, &Rfc3339).ok()?.into())
}
fn text(v: &Value) -> Option<String> {
    if let Some(s) = v.as_str() {
        return Some(s.chars().take(8192).collect());
    }
    let parts: Vec<_> = v
        .as_array()?
        .iter()
        .filter(|p| {
            matches!(
                p["type"].as_str(),
                Some("text" | "input_text" | "output_text")
            )
        })
        .filter_map(|p| p["text"].as_str())
        .collect();
    (!parts.is_empty()).then(|| parts.join("\n").chars().take(8192).collect())
}
/// Antigravity wraps what the user typed in `<USER_REQUEST>` and appends its own context.
fn user_request(content: &str) -> String {
    let inner = content
        .split_once("<USER_REQUEST>")
        .and_then(|(_, rest)| rest.split_once("</USER_REQUEST>"))
        .map_or(content, |(request, _)| request);
    inner.trim().chars().take(8192).collect()
}
/// A question tool call as text: each question, then its options as bullets. Codex names the
/// question `title` and lists options as strings; Claude names it `question` and labels options.
pub fn question_text(input: &Value) -> Option<String> {
    let questions: Vec<String> = input["questions"]
        .as_array()?
        .iter()
        .filter_map(|q| {
            let ask = q["question"].as_str().or_else(|| q["title"].as_str())?;
            let options = q["options"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|o| o.as_str().or_else(|| o["label"].as_str()))
                .map(|o| format!("• {}", o.trim()));
            (!ask.trim().is_empty()).then(|| {
                std::iter::once(ask.trim().to_owned())
                    .chain(options)
                    .collect::<Vec<_>>()
                    .join("\n")
            })
        })
        .collect();
    let numbered = questions.len() > 1;
    let text = questions
        .iter()
        .enumerate()
        .map(|(i, q)| {
            if numbered {
                format!("{}. {q}", i + 1)
            } else {
                q.clone()
            }
        })
        .collect::<Vec<_>>()
        .join("\n\n");
    (!text.is_empty()).then(|| text.chars().take(8192).collect())
}
const HIDDEN: &str = "•••";

/// An address without user info, query or fragment: signed URLs and tokens live there, and the
/// banner can reach the lock screen.
fn redact_url(url: &str) -> String {
    let Some(scheme_end) = url.find("://") else {
        return url.to_owned();
    };
    let (scheme, rest) = url.split_at(scheme_end + 3);
    let rest = rest.split(['?', '#']).next().unwrap_or("");
    let authority_end = rest.find('/').unwrap_or(rest.len());
    let (authority, path) = rest.split_at(authority_end);
    let host = authority.rsplit('@').next().unwrap_or(authority);
    format!("{scheme}{host}{path}")
}

/// Shell words with quotes and escapes resolved; None when quoting is unbalanced.
fn shell_words(command: &str) -> Option<Vec<String>> {
    let mut words = Vec::new();
    let mut word = String::new();
    let mut in_word = false;
    let mut chars = command.chars();
    while let Some(c) = chars.next() {
        match c {
            '\'' => {
                in_word = true;
                loop {
                    match chars.next()? {
                        '\'' => break,
                        q => word.push(q),
                    }
                }
            }
            '"' => {
                in_word = true;
                loop {
                    match chars.next()? {
                        '"' => break,
                        '\\' => word.push(chars.next()?),
                        q => word.push(q),
                    }
                }
            }
            '\\' => {
                in_word = true;
                word.push(chars.next()?);
            }
            c if c.is_whitespace() => {
                if in_word {
                    words.push(std::mem::take(&mut word));
                    in_word = false;
                }
            }
            c => {
                in_word = true;
                word.push(c);
            }
        }
    }
    if in_word {
        words.push(word);
    }
    Some(words)
}

/// A shell command with likely secrets hidden, judged per whole shell argument so a quoted
/// multi-word value is hidden entirely: values after `Bearer`/`Basic` and credential flags,
/// auth headers, `NAME=value` pairs whose name says key, token, secret, password or auth,
/// well-known token prefixes, and URL user info or query strings. None when the command
/// cannot be parsed safely; the banner then names only the tool.
fn redact_command(command: &str) -> Option<String> {
    const NAMES: [&str; 7] = [
        "token",
        "secret",
        "password",
        "passwd",
        "auth",
        "credential",
        "key",
    ];
    const FLAGS: [&str; 9] = [
        "bearer",
        "basic",
        "-u",
        "--user",
        "--password",
        "--token",
        "--api-key",
        "--apikey",
        "--secret",
    ];
    const HEADERS: [&str; 5] = [
        "authorization:",
        "proxy-authorization:",
        "cookie:",
        "x-api-key:",
        "api-key:",
    ];
    const PREFIXES: [&str; 12] = [
        "sk-",
        "sk_",
        "ghp_",
        "gho_",
        "ghs_",
        "ghu_",
        "github_pat_",
        "glpat-",
        "xoxb-",
        "xoxp-",
        "AKIA",
        "AIza",
    ];
    let mut previous = String::new();
    let mut out = Vec::new();
    for word in shell_words(command)? {
        let lower = word.to_lowercase();
        let lower_previous = previous.to_lowercase();
        let scheme = ["bearer", "basic"].contains(&lower.as_str());
        let after_flag = FLAGS.contains(&lower_previous.as_str())
            || HEADERS.iter().any(|h| lower_previous.ends_with(h));
        let header = HEADERS
            .iter()
            .find(|h| lower.starts_with(*h) && lower.len() > h.len());
        let secret_prefix = PREFIXES.iter().any(|p| word.starts_with(p))
            || (word.starts_with("eyJ") && word.len() > 20);
        let shown = if (after_flag && !scheme) || secret_prefix {
            HIDDEN.to_owned()
        } else if let Some(header) = header {
            format!("{}: {HIDDEN}", &word[..header.len() - 1])
        } else if let Some((name, _)) = word.split_once('=').filter(|(n, v)| {
            let n = n.trim_start_matches('-').to_lowercase();
            !v.is_empty() && NAMES.iter().any(|w| n.contains(w))
        }) {
            format!("{name}={HIDDEN}")
        } else if word.contains("://") {
            redact_url(&word)
        } else {
            word.clone()
        };
        previous = word;
        out.push(if shown.contains(char::is_whitespace) {
            format!("\"{shown}\"")
        } else {
            shown
        });
    }
    Some(out.join(" "))
}

/// Redacts secrets and URL queries from screen-extracted text while tolerating prose punctuation
/// (such as English contractions) that would fail strict shell-word quoting.
pub fn redact_preview(text: &str) -> String {
    text.lines()
        .map(|line| {
            let trimmed = line.trim();
            if trimmed.is_empty() {
                return String::new();
            }
            if let Some(redacted) = redact_command(trimmed) {
                return redacted;
            }
            trimmed
                .split_whitespace()
                .map(|word| {
                    if word.contains("://") {
                        redact_url(word)
                    } else if let Some((name, val)) = word.split_once('=')
                        && !val.is_empty()
                        && [
                            "token",
                            "secret",
                            "password",
                            "passwd",
                            "auth",
                            "credential",
                            "key",
                        ]
                        .iter()
                        .any(|w| name.to_lowercase().contains(w))
                    {
                        format!("{name}={HIDDEN}")
                    } else if [
                        "sk-",
                        "sk_",
                        "ghp_",
                        "gho_",
                        "ghs_",
                        "ghu_",
                        "github_pat_",
                        "glpat-",
                        "xoxb-",
                        "xoxp_",
                        "AKIA",
                        "AIza",
                    ]
                    .iter()
                    .any(|p| word.starts_with(p))
                        || (word.starts_with("eyJ") && word.len() > 20)
                    {
                        HIDDEN.to_owned()
                    } else {
                        word.to_owned()
                    }
                })
                .collect::<Vec<_>>()
                .join(" ")
        })
        .filter(|line| !line.is_empty())
        .collect::<Vec<_>>()
        .join("\n")
        .chars()
        .take(1024)
        .collect()
}

fn qwen_parts_text(parts: &Value, skip_thought: bool) -> Option<String> {
    let lines: Vec<_> = parts
        .as_array()?
        .iter()
        .filter(|p| !skip_thought || p["thought"] != true)
        .filter_map(|p| p["text"].as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .collect();
    (!lines.is_empty()).then(|| lines.join("\n").chars().take(8192).collect())
}

fn qwen_tool_text(call: &Value) -> Option<String> {
    let name = call["name"].as_str().filter(|n| !n.is_empty())?;
    let args = &call["args"];
    let file = |key: &str| {
        args[key]
            .as_str()
            .and_then(|p| Path::new(p).file_name())
            .map(|n| n.to_string_lossy().into_owned())
    };
    let subject = match name {
        "run_shell_command" | "bash" | "shell" => args["command"].as_str().and_then(redact_command),
        "edit" | "write_file" | "read_file" | "replace" => {
            file("file_path").or_else(|| file("path"))
        }
        "web_fetch" => args["url"].as_str().map(redact_url),
        "web_search" => args["query"].as_str().map(str::to_owned),
        _ => None,
    }
    .map(|s| s.split_whitespace().collect::<Vec<_>>().join(" "))
    .filter(|s| !s.is_empty());
    let text = subject.map_or_else(|| name.to_owned(), |s| format!("{name}: {s}"));
    Some(text.chars().take(1024).collect())
}

fn codex_tool_text(payload: &Value) -> Option<String> {
    let name = payload["name"]
        .as_str()
        .or_else(|| payload["tool_name"].as_str())
        .filter(|n| !n.is_empty())?;
    let args = payload["arguments"]
        .as_str()
        .and_then(|raw| serde_json::from_str::<Value>(raw).ok())
        .or_else(|| {
            payload["input"]
                .is_object()
                .then(|| payload["input"].clone())
        });
    let subject = args
        .as_ref()
        .and_then(|a| {
            if let Some(cmd) = a["cmd"].as_str().or_else(|| a["command"].as_str()) {
                redact_command(cmd)
            } else if let Some(path) = a["path"].as_str().or_else(|| a["file_path"].as_str()) {
                Path::new(path)
                    .file_name()
                    .map(|n| n.to_string_lossy().into_owned())
            } else {
                None
            }
        })
        .map(|s| s.split_whitespace().collect::<Vec<_>>().join(" "))
        .filter(|s| !s.is_empty());
    let text = subject.map_or_else(|| name.to_owned(), |s| format!("{name}: {s}"));
    Some(text.chars().take(1024).collect())
}

/// A Claude tool call as the one line its permission prompt is about: the tool, then the
/// command, file, address or query it acts on.
fn tool_text(call: &Value) -> Option<String> {
    let name = call["name"].as_str().filter(|n| !n.is_empty())?;
    let input = &call["input"];
    let file = |key: &str| {
        input[key]
            .as_str()
            .and_then(|p| Path::new(p).file_name())
            .map(|n| n.to_string_lossy().into_owned())
    };
    let subject = match name {
        "Bash" => input["command"].as_str().and_then(redact_command),
        "Edit" | "MultiEdit" | "Write" | "Read" => file("file_path"),
        "NotebookEdit" => file("notebook_path"),
        "WebFetch" => input["url"].as_str().map(redact_url),
        "WebSearch" => input["query"].as_str().map(str::to_owned),
        _ => None,
    }
    .map(|s| s.split_whitespace().collect::<Vec<_>>().join(" "))
    .filter(|s| !s.is_empty());
    let text = subject.map_or_else(|| name.to_owned(), |s| format!("{name}: {s}"));
    Some(text.chars().take(1024).collect())
}
pub fn parse(source: &str, provider: Provider, session_id: &str) -> Metadata {
    parse_records(
        source
            .lines()
            .filter_map(|line| serde_json::from_str::<Value>(line).ok()),
        provider,
        session_id,
    )
}

pub fn parse_records(
    records: impl Iterator<Item = Value>,
    provider: Provider,
    session_id: &str,
) -> Metadata {
    let mut result = Metadata::default();
    // The call that asked the pending question; its answer names the same call.
    let mut pending: Option<String> = None;
    // Claude tool calls without a result yet, oldest first.
    let mut tools: Vec<(String, String)> = Vec::new();
    if !matches!(
        provider,
        Provider::Codex | Provider::Claude | Provider::Antigravity | Provider::Qwen
    ) {
        return result;
    }
    for v in records {
        let time = timestamp(&v["timestamp"]).or_else(|| timestamp(&v["created_at"]));
        let mut request = None;
        let mut message = None;
        let mut asked: Option<(Option<String>, String)> = None;
        let mut answered = false;
        match provider {
            Provider::Codex => {
                if v["type"] == "turn_context" {
                    result.model = v["payload"]["model"]
                        .as_str()
                        .map(str::to_owned)
                        .or(result.model);
                    result.reasoning = v["payload"]["effort"]
                        .as_str()
                        .or_else(|| v["payload"]["reasoning_effort"].as_str())
                        .map(str::to_owned)
                        .or(result.reasoning);
                }
                let p = &v["payload"];
                if v["type"] == "response_item" {
                    match p["type"].as_str() {
                        Some("function_call" | "custom_tool_call") => {
                            if let Some(id) = p["call_id"].as_str()
                                && let Some(label) = codex_tool_text(p)
                            {
                                tools.push((id.to_owned(), label));
                            }
                        }
                        Some("function_call_output" | "custom_tool_call_output") => {
                            if let Some(id) = p["call_id"].as_str() {
                                tools.retain(|(existing, _)| existing != id);
                            }
                        }
                        _ => {}
                    }
                    continue;
                }
                if v["type"] != "event_msg" {
                    continue;
                }
                let call = || p["call"].as_str().map(str::to_owned);
                match p["type"].as_str() {
                    Some("user_message") => request = text(&p["message"]),
                    Some("agent_message") => message = text(&p["message"]),
                    Some("question") => asked = text(&p["message"]).map(|t| (call(), t)),
                    Some("question_answered") => answered = pending.is_some() && call() == pending,
                    _ => {}
                }
            }
            Provider::Claude => {
                if v["sessionId"].as_str() != Some(session_id) || v["isSidechain"] == true {
                    continue;
                }
                let content = &v["message"]["content"];
                let parts = || content.as_array().into_iter().flatten();
                if v["type"] == "assistant" {
                    result.model = v["message"]["model"]
                        .as_str()
                        .filter(|m| *m != "<synthetic>")
                        .map(str::to_owned)
                        .or(result.model);
                    result.reasoning = v["perTurnEffort"]
                        .as_str()
                        .or_else(|| v["effort"].as_str())
                        .map(str::to_owned)
                        .or(result.reasoning);
                    message = text(content);
                    asked = parts()
                        .find(|p| p["type"] == "tool_use" && p["name"] == "AskUserQuestion")
                        .and_then(|p| {
                            Some((
                                p["id"].as_str().map(str::to_owned),
                                question_text(&p["input"])?,
                            ))
                        });
                    tools.extend(
                        parts()
                            .filter(|p| p["type"] == "tool_use" && p["name"] != "AskUserQuestion")
                            .filter_map(|p| Some((p["id"].as_str()?.to_owned(), tool_text(p)?))),
                    );
                } else if v["type"] == "user" {
                    // Background-task notices, messages from other sessions and the summary
                    // that continues a compacted conversation are not something the user typed.
                    let human = v["origin"]["kind"].as_str().is_none_or(|k| k == "human");
                    if v.get("toolUseResult").is_none()
                        && v["isMeta"] != true
                        && v["isCompactSummary"] != true
                        && human
                    {
                        request = text(content);
                    }
                    let results: Vec<_> = parts()
                        .filter(|p| p["type"] == "tool_result")
                        .filter_map(|p| p["tool_use_id"].as_str())
                        .collect();
                    tools.retain(|(id, _)| !results.contains(&id.as_str()));
                    answered = pending.is_some()
                        && results.iter().any(|id| Some(*id) == pending.as_deref());
                }
            }
            // Antigravity writes one record per finished step. A question is an `ask_question`
            // tool call closing a planner response; the next record is its result.
            Provider::Antigravity => match v["type"].as_str() {
                Some("USER_INPUT") => request = v["content"].as_str().map(user_request),
                Some("PLANNER_RESPONSE") => {
                    result.model = v["model"].as_str().map(str::to_owned).or(result.model);
                    message = text(&v["content"]).filter(|m| !m.trim().is_empty());
                    asked = v["tool_calls"]
                        .as_array()
                        .into_iter()
                        .flatten()
                        .find(|call| call["name"] == "ask_question")
                        .and_then(|call| call["args"]["questions"].as_str())
                        .and_then(|raw| serde_json::from_str::<Value>(raw).ok())
                        .and_then(|questions| {
                            question_text(&serde_json::json!({ "questions": questions }))
                        })
                        .map(|text| (None, text));
                    answered = asked.is_none();
                }
                _ => answered = true,
            },
            Provider::Qwen => {
                let parts = &v["message"]["parts"];
                match v["type"].as_str() {
                    Some("user") if v["provenance"].as_str() != Some("system") => {
                        request = qwen_parts_text(parts, false);
                    }
                    Some("assistant") => {
                        result.model = v["model"].as_str().map(str::to_owned).or(result.model);
                        message = qwen_parts_text(parts, true);
                        for part in parts.as_array().into_iter().flatten() {
                            let fc = &part["functionCall"];
                            if !fc.is_object() {
                                continue;
                            }
                            if fc["name"] == "ask_user_question" {
                                if let Some(q) = question_text(&fc["args"]) {
                                    asked = Some((fc["id"].as_str().map(str::to_owned), q));
                                }
                            } else if let Some(id) = fc["id"].as_str()
                                && let Some(label) = qwen_tool_text(fc)
                            {
                                tools.push((id.to_owned(), label));
                            }
                        }
                    }
                    Some("tool_result") => {
                        let results: Vec<_> = parts
                            .as_array()
                            .into_iter()
                            .flatten()
                            .filter_map(|p| p["functionResponse"]["id"].as_str())
                            .collect();
                        tools.retain(|(id, _)| !results.contains(&id.as_str()));
                        answered = pending.is_some()
                            && results.iter().any(|id| Some(*id) == pending.as_deref());
                    }
                    _ => {}
                }
            }
            _ => continue,
        }
        if request.is_some() || message.is_some() || asked.is_some() {
            result.updated_at = time.or(result.updated_at);
        }
        // A new request also answers whatever was asked before it.
        if answered || request.is_some() {
            result.question = None;
            pending = None;
        }
        if let Some(request) = request {
            tools.clear();
            result.request = Some(request);
            result.requested_at = time;
            result.last_message = None;
        }
        if message.is_some() {
            result.last_message = message;
        }
        if let Some((call, text)) = asked {
            result.question = Some(text);
            pending = call;
        }
    }
    if let Some((id, text)) = tools.pop() {
        result.pending_tool = Some(text);
        result.pending_tool_id = Some(id);
    }
    result.question_id = result.question.as_ref().and(pending);
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn claude_binding_rejects_stale_pid_and_ambiguous_transcripts() {
        let root = std::env::temp_dir().join(format!("ai-fleet-binding-{}", std::process::id()));
        struct Cleanup(PathBuf);
        impl Drop for Cleanup {
            fn drop(&mut self) {
                let _ = std::fs::remove_dir_all(&self.0);
            }
        }
        std::fs::create_dir(&root).unwrap();
        let _cleanup = Cleanup(root.clone());
        std::fs::create_dir(root.join("sessions")).unwrap();
        std::fs::create_dir_all(root.join("projects/one")).unwrap();
        let id = "12345678-1234-1234-1234-123456789abc";
        let registry = serde_json::json!({"pid": 42, "sessionId": id, "pidDomain": "darwin", "kind": "interactive", "procStart": "Tue Oct 20 09:00:00 2026"});
        std::fs::write(root.join("sessions/42.json"), registry.to_string()).unwrap();
        let path = root.join("projects/one").join(format!("{id}.jsonl"));
        std::fs::write(&path, "").unwrap();
        let mut session = Session {
            id: "42-start".into(),
            pid: 42,
            started: 1792486800 * 1_000_000,
            provider: Provider::Claude,
            cwd: None,
            project: "irrelevant".into(),
            status: "Live",
            location: None,
            link_reason: None,
        };
        // Derive the fixture epoch rather than depending on the machine timezone.
        session.started = OffsetDateTime::parse("2026-10-20T09:00:00Z", &Rfc3339)
            .unwrap()
            .unix_timestamp() as u64
            * 1_000_000;
        assert_eq!(
            claude_binding(&session, &root).unwrap().0,
            path.canonicalize().unwrap()
        );
        session.started += 1_000_000;
        assert!(claude_binding(&session, &root).is_none());
        session.started -= 1_000_000;
        std::fs::create_dir(root.join("projects/two")).unwrap();
        std::fs::write(root.join("projects/two").join(format!("{id}.jsonl")), "").unwrap();
        assert!(claude_binding(&session, &root).is_none());
    }

    #[test]
    fn claude_uses_real_requests_and_excludes_tools_sidechains_and_other_sessions() {
        let data = parse(
            r#"
{"type":"user","sessionId":"a","timestamp":"2026-10-20T09:00:00Z","message":{"content":[{"type":"text","text":"Fix layout"}]}}
{"type":"assistant","sessionId":"a","timestamp":"2026-10-20T09:00:10Z","effort":"high","message":{"model":"claude-sonnet","content":[{"type":"text","text":"Working on it"}]}}
{"type":"user","sessionId":"a","timestamp":"2026-10-20T09:00:20Z","toolUseResult":{},"message":{"content":[{"type":"tool_result","content":"done"}]}}
{"type":"user","sessionId":"other","timestamp":"2026-10-20T09:01:00Z","message":{"content":"Wrong request"}}
{"type":"assistant","sessionId":"a","isSidechain":true,"message":{"model":"wrong"}}
{"type":"assistant","sessionId":"a","timestamp":"2026-10-20T09:00:30Z","message":{"model":"claude-sonnet","content":[{"type":"text","text":"Fixed"}]}}
incomplete json
"#,
            Provider::Claude,
            "a",
        );
        assert_eq!(data.request.as_deref(), Some("Fix layout"));
        assert_eq!(data.last_message.as_deref(), Some("Fixed"));
        assert_eq!(data.model.as_deref(), Some("claude-sonnet"));
        assert_eq!(data.reasoning.as_deref(), Some("high"));
        assert!(data.updated_at.unwrap() > data.requested_at.unwrap());
    }

    #[test]
    fn approval_text_hides_likely_secrets() {
        // Built from parts so the public-source audit does not read the fixtures as secrets.
        let userinfo = |scheme: &str, rest: &str| format!("{scheme}://u:{}@{rest}", "p");
        let curl = format!(
            r#"curl -H "Authorization: Bearer abc.def" {}"#,
            userinfo("https", "api.example.test/v1?sig=xyz")
        );
        let cases = [
            (
                curl.as_str(),
                Some(r#"curl -H "Authorization: •••" https://api.example.test/v1"#),
            ),
            (
                "OPENAI_API_KEY=sk-live123 npm run deploy --token tkn",
                Some("OPENAI_API_KEY=••• npm run deploy --token •••"),
            ),
            (
                "gh auth login --with-token ghp_abcdef",
                Some("gh auth login --with-token •••"),
            ),
            (
                r#"mysql --password "two words" -e 'select 1'"#,
                Some(r#"mysql --password ••• -e "select 1""#),
            ),
            (r#"export TOKEN="x y z""#, Some("export TOKEN=•••")),
            (r#"echo "unbalanced"#, None),
            ("git commit -q -F -", Some("git commit -q -F -")),
            ("make check SORT=asc", Some("make check SORT=asc")),
        ];
        for (raw, shown) in cases {
            assert_eq!(redact_command(raw).as_deref(), shown, "{raw}");
        }
        assert_eq!(
            redact_url(&userinfo("https", "example.test/a/b?token=1#x")),
            "https://example.test/a/b"
        );
    }

    #[test]
    fn a_transcript_found_through_two_roots_binds_but_two_copies_do_not() {
        let root = std::env::temp_dir().join(format!("ai-fleet-unique-{}", std::process::id()));
        std::fs::create_dir_all(root.join("shared")).unwrap();
        let real = root.join("shared/s.jsonl");
        std::fs::write(&real, "{}").unwrap();
        let copy = root.join("copy.jsonl");
        std::fs::write(&copy, "{}").unwrap();
        std::os::unix::fs::symlink(root.join("shared"), root.join("linked")).unwrap();
        let id = || "s".to_owned();
        let same =
            unique_binding([(real.clone(), id()), (root.join("linked/s.jsonl"), id())].into_iter());
        let twice = unique_binding([(real.clone(), id()), (copy, id())].into_iter());
        let _ = std::fs::remove_dir_all(&root);
        assert!(
            same.is_some(),
            "One transcript reached through a linked projects folder"
        );
        assert!(twice.is_none(), "Two copies are ambiguous");
    }

    #[test]
    fn claude_roots_include_saved_account_config_dirs_with_sessions() {
        let home = std::env::temp_dir().join(format!("ai-fleet-roots-{}", std::process::id()));
        let profiles = home.join("Library/Application Support/AI Fleet/ProviderProfiles/claude");
        std::fs::create_dir_all(profiles.join("b/sessions")).unwrap();
        std::fs::create_dir_all(profiles.join("a/sessions")).unwrap();
        std::fs::create_dir_all(profiles.join("never-launched")).unwrap();
        let roots = claude_roots(&home);
        let _ = std::fs::remove_dir_all(&home);
        assert!(
            roots.contains(&home.join(".claude")),
            "The default home is always searched"
        );
        assert!(roots.ends_with(&[profiles.join("a"), profiles.join("b")]));
        assert!(!roots.contains(&profiles.join("never-launched")));
    }

    #[test]
    fn claude_pending_tool_call_names_what_an_approval_approves() {
        let call = |id: &str, name: &str, input: &str| {
            format!(
                r#"{{"type":"assistant","sessionId":"a","message":{{"content":[{{"type":"tool_use","id":"{id}","name":"{name}","input":{input}}}]}}}}"#
            )
        };
        let result = |id: &str| {
            format!(
                r#"{{"type":"user","sessionId":"a","toolUseResult":{{}},"message":{{"content":[{{"type":"tool_result","tool_use_id":"{id}"}}]}}}}"#
            )
        };
        let said = r#"{"type":"assistant","sessionId":"a","message":{"content":[{"type":"text","text":"Both tests pass, committing."}]}}"#;
        let bash = call(
            "t1",
            "Bash",
            r#"{"command":"git commit -q\n  -F -","description":"Commit"}"#,
        );
        let data = parse(&format!("{said}\n{bash}"), Provider::Claude, "a");
        assert_eq!(
            data.pending_tool.as_deref(),
            Some("Bash: git commit -q -F -")
        );
        assert_eq!(
            data.pending_tool_id.as_deref(),
            Some("t1"),
            "The call ID tells this approval from the next one"
        );
        assert_eq!(
            data.last_message.as_deref(),
            Some("Both tests pass, committing.")
        );
        let unparsable = call("t9", "Bash", r#"{"command":"echo \"open"}"#);
        assert_eq!(
            parse(&unparsable, Provider::Claude, "a")
                .pending_tool
                .as_deref(),
            Some("Bash"),
            "A command that cannot be parsed safely shows only the tool"
        );
        assert!(
            parse(&format!("{bash}\n{}", result("t1")), Provider::Claude, "a")
                .pending_tool
                .is_none()
        );
        let edit = call("t2", "Edit", r#"{"file_path":"/repo/Sources/App.swift"}"#);
        let data = parse(
            &format!("{bash}\n{}\n{edit}", result("t1")),
            Provider::Claude,
            "a",
        );
        assert_eq!(data.pending_tool.as_deref(), Some("Edit: App.swift"));
        let mcp = call("t3", "mcp__tracker__save", "{}");
        assert_eq!(
            parse(&mcp, Provider::Claude, "a").pending_tool.as_deref(),
            Some("mcp__tracker__save")
        );
        let request = r#"{"type":"user","sessionId":"a","origin":{"kind":"human"},"message":{"content":"Stop"}}"#;
        assert!(
            parse(&format!("{bash}\n{request}"), Provider::Claude, "a")
                .pending_tool
                .is_none()
        );
    }

    #[test]
    fn claude_requests_are_what_the_user_typed() {
        let typed = r#"{"type":"user","sessionId":"a","origin":{"kind":"human"},"message":{"content":"Fix layout"}}"#;
        let said = r#"{"type":"assistant","sessionId":"a","message":{"content":[{"type":"text","text":"Fixed"}]}}"#;
        for other in [
            r#"{"type":"user","sessionId":"a","origin":{"kind":"task-notification"},"message":{"content":"<task-notification>done</task-notification>"}}"#,
            r#"{"type":"user","sessionId":"a","origin":{"kind":"peer"},"message":{"content":"Another Claude session sent a message"}}"#,
            r#"{"type":"user","sessionId":"a","isCompactSummary":true,"message":{"content":"This session is being continued"}}"#,
        ] {
            let data = parse(&format!("{typed}\n{said}\n{other}"), Provider::Claude, "a");
            assert_eq!(data.request.as_deref(), Some("Fix layout"));
            assert_eq!(data.last_message.as_deref(), Some("Fixed"));
        }
    }

    #[test]
    fn claude_question_tool_is_pending_until_its_result_or_a_new_request() {
        let asked = r#"{"type":"assistant","sessionId":"a","message":{"content":[{"type":"text","text":"I need one decision."}]}}
{"type":"assistant","sessionId":"a","message":{"content":[{"type":"tool_use","id":"toolu_1","name":"AskUserQuestion","input":{"questions":[{"question":"Which branch should I use?","header":"Branch","options":[{"label":"main","description":"The default"},{"label":"develop","description":"Work in progress"}]}]}}]}}"#;
        let data = parse(asked, Provider::Claude, "a");
        assert_eq!(
            data.question.as_deref(),
            Some("Which branch should I use?\n• main\n• develop")
        );
        assert_eq!(data.last_message.as_deref(), Some("I need one decision."));
        let other = r#"{"type":"user","sessionId":"a","toolUseResult":{},"message":{"content":[{"type":"tool_result","tool_use_id":"toolu_other"}]}}"#;
        assert!(
            parse(&format!("{asked}\n{other}"), Provider::Claude, "a")
                .question
                .is_some(),
            "Another tool's result answers nothing"
        );
        let answer = r#"{"type":"user","sessionId":"a","toolUseResult":{},"message":{"content":[{"type":"tool_result","tool_use_id":"toolu_1"}]}}"#;
        let request =
            r#"{"type":"user","sessionId":"a","message":{"content":"Never mind, use main"}}"#;
        for closing in [answer, request] {
            let data = parse(&format!("{asked}\n{closing}"), Provider::Claude, "a");
            assert!(data.question.is_none());
        }
    }
    #[test]
    fn antigravity_transcript_gives_request_reply_model_and_pending_question() {
        // Record shapes from Antigravity CLI 1.5.15's transcript.jsonl.
        let turn = r#"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-11-23T12:19:10Z","content":"<USER_REQUEST>\nRun the tests\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nlocal time\n</ADDITIONAL_METADATA>"}
{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T12:19:11Z","model":"gemini-3.8-flash-high","thinking":"Plan.","tool_calls":[{"name":"run_command","args":{"CommandLine":"\"make test\""}}]}
{"step_index":2,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-11-23T12:19:17Z","content":"Completed"}
{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T12:20:02Z","model":"gemini-3.8-flash-high","content":"All tests pass."}"#;
        let data = parse(turn, Provider::Antigravity, "a");
        assert_eq!(data.request.as_deref(), Some("Run the tests"));
        assert_eq!(data.last_message.as_deref(), Some("All tests pass."));
        assert_eq!(data.model.as_deref(), Some("gemini-3.8-flash-high"));
        assert!(data.updated_at > data.requested_at);
        assert!(data.question.is_none());
        let asked = format!(
            "{turn}\n{}",
            r#"{"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-11-23T12:20:20Z","tool_calls":[{"name":"ask_question","args":{"questions":"[{\"is_multi_select\":false,\"options\":[\"Continue\",\"Explore\"],\"question\":\"How to proceed?\"}]"}}]}"#
        );
        let data = parse(&asked, Provider::Antigravity, "a");
        assert_eq!(
            data.question.as_deref(),
            Some("How to proceed?\n• Continue\n• Explore")
        );
        assert_eq!(data.last_message.as_deref(), Some("All tests pass."));
        let result = r#"{"step_index":5,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-11-23T12:22:04Z","content":"A1: User Skipped"}"#;
        assert!(
            parse(&format!("{asked}\n{result}"), Provider::Antigravity, "a")
                .question
                .is_none()
        );
    }
    #[test]
    fn several_questions_are_numbered_and_codex_options_are_plain_strings() {
        let input = serde_json::json!({"questions":[
            {"title":"Release 0.2.2?","options":["Yes","Keep it in the repository"]},
            {"title":"Anything else?","options":null},
            {"title":"  "}
        ]});
        assert_eq!(
            question_text(&input).as_deref(),
            Some("1. Release 0.2.2?\n• Yes\n• Keep it in the repository\n\n2. Anything else?")
        );
        assert!(question_text(&serde_json::json!({"questions":[]})).is_none());
    }
    #[test]
    fn codex_uses_turn_context_and_submitted_events_and_clears_previous_answer() {
        let data = parse(
            r#"
{"type":"turn_context","payload":{"model":"gpt-6.1-sol","effort":"medium"}}
{"type":"event_msg","timestamp":"2026-10-20T09:00:00Z","payload":{"type":"user_message","message":"First"}}
{"type":"event_msg","timestamp":"2026-10-20T09:00:10Z","payload":{"type":"agent_message","message":"Done"}}
{"type":"event_msg","timestamp":"2026-10-20T09:00:20Z","payload":{"type":"user_message","message":"Next"}}
{"type":"event_msg","timestamp":"2026-10-20T09:00:30Z","payload":{"type":"token_count"}}
"#,
            Provider::Codex,
            "a",
        );
        assert_eq!(data.request.as_deref(), Some("Next"));
        assert!(data.last_message.is_none());
        assert_eq!(data.updated_at, data.requested_at);
        assert_eq!(data.model.as_deref(), Some("gpt-6.1-sol"));
        assert_eq!(data.reasoning.as_deref(), Some("medium"));
    }
    #[test]
    fn qwen_transcript_extracts_request_reply_question_and_pending_tool() {
        let log = r#"
{"type":"user","provenance":"real_user","timestamp":"2026-12-09T13:30:33.866Z","message":{"role":"user","parts":[{"text":"Fix the bug"}]}}
{"type":"assistant","provenance":"assistant_output","model":"qwen4-max","timestamp":"2026-12-09T13:30:40.000Z","message":{"role":"model","parts":[{"text":"Internal thinking","thought":true},{"text":"Running tests now."},{"functionCall":{"id":"call_1","name":"run_shell_command","args":{"command":"npm test --token sk-secret123"}}}]}}
"#;
        let pending = parse(log, Provider::Qwen, "s1");
        assert_eq!(pending.request.as_deref(), Some("Fix the bug"));
        assert_eq!(pending.last_message.as_deref(), Some("Running tests now."));
        assert_eq!(pending.model.as_deref(), Some("qwen4-max"));
        assert_eq!(
            pending.pending_tool.as_deref(),
            Some("run_shell_command: npm test --token •••")
        );
        assert_eq!(pending.pending_tool_id.as_deref(), Some("call_1"));

        let asked = format!(
            "{log}\n{}\n{}",
            r#"{"type":"tool_result","timestamp":"2026-12-09T13:30:45.000Z","message":{"role":"user","parts":[{"functionResponse":{"id":"call_1","name":"run_shell_command","response":{"output":"ok"}}}]}}"#,
            r#"{"type":"assistant","provenance":"assistant_output","model":"qwen4-max","timestamp":"2026-12-09T13:30:50.000Z","message":{"role":"model","parts":[{"functionCall":{"id":"call_2","name":"ask_user_question","args":{"questions":[{"question":"Which branch?","options":[{"label":"main"},{"label":"dev"}]}]}}}]}}"#
        );
        let with_question = parse(&asked, Provider::Qwen, "s1");
        assert!(with_question.pending_tool.is_none());
        assert_eq!(
            with_question.question.as_deref(),
            Some("Which branch?\n• main\n• dev")
        );
        assert_eq!(with_question.question_id.as_deref(), Some("call_2"));
    }
    #[test]
    fn codex_tracks_pending_tool_calls_until_output_arrives() {
        let open = r#"
{"type":"response_item","timestamp":"2026-10-21T13:16:11.335Z","payload":{"type":"function_call","call_id":"c1","name":"exec_command","arguments":"{\"cmd\":\"git push origin main\"}"}}
"#;
        let data = parse(open, Provider::Codex, "s1");
        assert_eq!(
            data.pending_tool.as_deref(),
            Some("exec_command: git push origin main")
        );
        assert_eq!(data.pending_tool_id.as_deref(), Some("c1"));

        let done = format!(
            "{open}\n{}",
            r#"{"type":"response_item","timestamp":"2026-10-21T13:16:12.000Z","payload":{"type":"function_call_output","call_id":"c1","output":"ok"}}"#
        );
        assert!(parse(&done, Provider::Codex, "s1").pending_tool.is_none());
    }
}
