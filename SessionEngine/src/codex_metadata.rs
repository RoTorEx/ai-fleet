//! Fleet-owned adaptation for current Codex headers and inherited helper logs.
//! A transcript belongs to a session when the validated interactive PID holds it open for
//! writing. Codex 0.171 moved transcripts into a shared app-server, which records no client
//! PID; there a live transcript is taken by the conversation name the pane's title carries,
//! and only when that name points at one transcript and one pane.
use crate::{
    model::Session,
    process::{self, Provider, WritableFile},
    session_data::{self, FileVersion, TranscriptCache},
};
use serde_json::Value;
use std::{
    collections::{HashMap, HashSet},
    fs::File,
    io::{BufRead, BufReader, Read, Seek, SeekFrom},
    path::{Path, PathBuf},
};

const BOUND: u64 = 1_048_576;

#[derive(Default)]
pub struct Bindings {
    headers: HashMap<PathBuf, (FileVersion, Option<Option<String>>)>,
    index: Option<(PathBuf, FileVersion, HashMap<String, String>)>,
}

pub fn read(
    bindings: &mut Bindings,
    sessions: &[&Session],
    titles: &[Option<String>],
    codex_processes: &[(u32, u64)],
    cache: &mut TranscriptCache,
) -> HashMap<String, session_data::Metadata> {
    let targets: Vec<_> = sessions
        .iter()
        .enumerate()
        .filter(|(_, s)| s.provider == Provider::Codex)
        .collect();
    if targets.is_empty() {
        *bindings = Bindings::default();
        return HashMap::new();
    }
    let Some(home) = std::env::var_os("HOME").map(PathBuf::from) else {
        return HashMap::new();
    };
    let home = std::env::var_os("CODEX_HOME")
        .map(PathBuf::from)
        .unwrap_or_else(|| home.join(".codex"));
    let Ok(root) = std::fs::canonicalize(home.join("sessions")) else {
        return HashMap::new();
    };
    let processes: HashMap<_, _> = codex_processes
        .iter()
        .copied()
        .chain(targets.iter().map(|(_, s)| (s.pid, s.started)))
        .collect();
    let mut files = HashMap::new();
    let mut complete = true;
    for (pid, started) in processes {
        if let Some(mut paths) = process::writable_files(pid, started) {
            paths.retain(|file| {
                file.path.starts_with(&root) && file.path.extension().is_some_and(|e| e == "jsonl")
            });
            let mut seen = HashSet::new();
            paths.retain(|file| seen.insert((file.device, file.inode)));
            files.insert(pid, paths);
        } else {
            complete = false;
        }
    }
    let by_path: HashMap<_, _> = files
        .values()
        .flatten()
        .map(|file| (file.path.as_path(), file))
        .collect();
    bindings
        .headers
        .retain(|path, _| by_path.contains_key(path.as_path()));
    let mut bound: HashMap<String, (PathBuf, String)> = targets
        .iter()
        .filter_map(|(_, s)| Some((s.id.clone(), bindings.primary(files.get(&s.pid)?)?)))
        .collect();
    let panes: Vec<_> = targets
        .iter()
        .filter_map(|(i, s)| {
            let title = titles.get(*i)?.as_deref()?;
            Some((s.id.clone(), title_parts(title, s)))
        })
        .collect();
    let active_pids: HashSet<_> = targets.iter().map(|(_, s)| s.pid).collect();
    let shared: HashSet<_> = files
        .iter()
        .filter(|(pid, _)| !active_pids.contains(pid))
        .flat_map(|(_, paths)| paths.iter().map(|file| file.path.as_path()))
        .collect();
    if complete && !shared.is_empty() && panes.iter().any(|(id, _)| !bound.contains_key(id)) {
        let mut seen = HashSet::new();
        let live: Vec<_> = files
            .values()
            .flatten()
            .filter(|file| seen.insert((file.device, file.inode)))
            .filter_map(|file| Some((file.path.clone(), bindings.header(file)??)))
            .collect();
        if let Some(names) = bindings.names(&home.join("session_index.jsonl")) {
            let named: Vec<_> = live
                .into_iter()
                .filter_map(|(path, id)| Some((names.get(&id)?.clone(), path, id)))
                .collect();
            let owners: HashSet<_> = bound.values().map(|(path, _)| path.clone()).collect();
            for (session, (path, id)) in by_name(&panes, &named) {
                if shared.contains(path.as_path()) && !owners.contains(&path) {
                    bound.entry(session).or_insert((path, id));
                }
            }
        }
    }
    bound
        .into_iter()
        .filter_map(|(session, (path, id))| {
            let metadata = cache.read(
                &path,
                Some(by_path.get(path.as_path())?),
                Provider::Codex,
                &id,
                |text| parse(text, &id),
            )?;
            Some((session, metadata))
        })
        .collect()
}

/// What a Codex pane title can name: its parts between " | ", without the spinner Codex puts
/// first while a turn runs. The folder closes the title and is not a conversation name.
fn title_parts(title: &str, session: &Session) -> Vec<String> {
    let folder = |path: &str| {
        Path::new(path)
            .file_name()
            .map(|name| name.to_string_lossy().into_owned())
    };
    let folders = [
        folder(&session.project),
        session.cwd.as_deref().and_then(folder),
    ];
    title
        .split(" | ")
        .map(|part| {
            part.trim()
                .trim_start_matches(|c| ('\u{2800}'..='\u{28ff}').contains(&c))
                .trim()
                .to_owned()
        })
        .filter(|part| !part.is_empty() && !folders.contains(&Some(part.clone())))
        .collect()
}

/// Conversation names from Codex's own index; a rename appends a row, so the last one wins.
fn thread_names(mut file: File, len: u64) -> HashMap<String, String> {
    let mut names = HashMap::new();
    let start = len.saturating_sub(BOUND);
    let mut bytes = Vec::new();
    if file.seek(SeekFrom::Start(start)).is_err()
        || file.take(len - start).read_to_end(&mut bytes).is_err()
    {
        return names;
    }
    for line in String::from_utf8_lossy(&bytes)
        .lines()
        .skip(usize::from(start > 0))
    {
        let Ok(row) = serde_json::from_str::<Value>(line) else {
            continue;
        };
        if let (Some(id), Some(name)) = (row["id"].as_str(), row["thread_name"].as_str())
            && !name.trim().is_empty()
        {
            names.insert(id.to_owned(), name.trim().to_owned());
        }
    }
    names
}

/// Binds a pane to a live transcript by conversation name. A name carried by two live
/// transcripts or shown by two panes says nothing about which is which, and binds neither.
fn by_name(
    panes: &[(String, Vec<String>)],
    live: &[(String, PathBuf, String)],
) -> HashMap<String, (PathBuf, String)> {
    panes
        .iter()
        .filter_map(|(session, parts)| {
            let mut named = live.iter().filter(|(name, _, _)| parts.contains(name));
            let (name, path, id) = named.next()?;
            let shown = panes.iter().filter(|(_, p)| p.contains(name)).count();
            (named.next().is_none() && shown == 1)
                .then(|| (session.clone(), (path.clone(), id.clone())))
        })
        .collect()
}

/// Current Codex writes conversation messages as response items; preserve their
/// chronological order alongside older event messages for the pinned parser. A question is a
/// call of a `request_user_input` tool. The asynchronous one returns `{"accepted":true}` at
/// once and is answered by a later user message; any other result is the answer itself.
fn parse(source: &str, id: &str) -> session_data::Metadata {
    let records = source
        .lines()
        .filter_map(|line| serde_json::from_str::<Value>(line).ok())
        .map(|mut value| {
            if value["type"] != "response_item" {
                return value;
            }
            let payload = &value["payload"];
            let event = match payload["type"].as_str() {
                Some("message") => {
                    let kind = match payload["role"].as_str() {
                        Some("user") => "user_message",
                        Some("assistant") => "agent_message",
                        _ => return value,
                    };
                    serde_json::json!({"type":kind,"message":payload["content"]})
                }
                Some("function_call")
                    if payload["name"]
                        .as_str()
                        .is_some_and(|name| name.starts_with("request_user_input")) =>
                {
                    let asked = payload["arguments"]
                        .as_str()
                        .and_then(|a| serde_json::from_str::<Value>(a).ok())
                        .and_then(|a| session_data::question_text(&a));
                    let Some(asked) = asked else {
                        return value;
                    };
                    serde_json::json!({"type":"question","message":asked,"call":payload["call_id"]})
                }
                Some("function_call_output") => {
                    let accepted = payload["output"]
                        .as_str()
                        .and_then(|o| serde_json::from_str::<Value>(o).ok())
                        .is_some_and(|o| o["accepted"] == true);
                    if accepted {
                        return value;
                    }
                    serde_json::json!({"type":"question_answered","call":payload["call_id"]})
                }
                _ => return value,
            };
            value["type"] = serde_json::json!("event_msg");
            value["payload"] = event;
            value
        });
    session_data::parse_records(records, Provider::Codex, id)
}

/// The conversation id of a primary transcript, or `Some(None)` for a subagent's helper log.
/// Only the first line is read, up to the bound: a daemon holds many transcripts, some of
/// them tens of megabytes.
fn header(file: File) -> Option<Option<String>> {
    let mut line = Vec::new();
    BufReader::new(file.take(BOUND))
        .read_until(b'\n', &mut line)
        .ok()?;
    let header: Value = serde_json::from_slice(&line).ok()?;
    if header["type"] != "session_meta" {
        return None;
    }
    let source = &header["payload"]["source"];
    if source
        .as_object()
        .is_some_and(|value| value.contains_key("subagent"))
        || source == "subagent"
    {
        return Some(None);
    }
    let id = header["payload"]["id"].as_str()?;
    (id.len() == 36
        && id.bytes().enumerate().all(|(i, c)| {
            if [8, 13, 18, 23].contains(&i) {
                c == b'-'
            } else {
                c.is_ascii_hexdigit()
            }
        }))
    .then(|| Some(id.to_owned()))
}

impl Bindings {
    fn header(&mut self, file: &WritableFile) -> Option<Option<String>> {
        let (handle, info) = session_data::open_writable(file)?;
        let version = FileVersion::from(&info);
        if let Some((previous, header)) = self.headers.get(&file.path)
            && *previous == version
        {
            return header.clone();
        }
        let header = header(handle);
        self.headers
            .insert(file.path.clone(), (version, header.clone()));
        header
    }

    fn primary(&mut self, files: &[WritableFile]) -> Option<(PathBuf, String)> {
        let mut candidate = None;
        for file in files {
            let Some(id) = self.header(file)? else {
                continue;
            };
            if candidate.is_some() {
                return None;
            }
            candidate = Some((file.path.clone(), id));
        }
        candidate
    }

    fn names(&mut self, index: &Path) -> Option<&HashMap<String, String>> {
        // Fleet's saved Codex homes link the conversation index into the shared history.
        let index = index.canonicalize().ok()?;
        let (file, info) = session_data::open_regular(&index)?;
        let version = FileVersion::from(&info);
        if self
            .index
            .as_ref()
            .is_none_or(|(path, previous, _)| *path != index || *previous != version)
        {
            self.index = Some((index, version, thread_names(file, info.len())));
        }
        self.index.as_ref().map(|(_, _, entries)| entries)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    #[test]
    fn response_messages_preserve_timestamps_and_chronological_order() {
        let raw = r#"{"type":"response_item","timestamp":"2026-11-03T09:00:00Z","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Request"}]}}
{"type":"response_item","timestamp":"2026-11-03T09:01:00Z","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Answer"}]}}
{"type":"event_msg","timestamp":"2026-11-03T09:02:00Z","payload":{"type":"user_message","message":"Next"}}"#;
        let metadata = parse(raw, "session");
        assert_eq!(metadata.request.as_deref(), Some("Next"));
        assert_eq!(metadata.updated_at, metadata.requested_at);
        assert!(metadata.last_message.is_none());
        let metadata = parse(
            &raw.lines().take(2).collect::<Vec<_>>().join("\n"),
            "session",
        );
        assert_eq!(metadata.last_message.as_deref(), Some("Answer"));
        assert!(metadata.updated_at > metadata.requested_at);
    }

    #[test]
    fn asynchronous_question_stays_pending_until_the_user_writes() {
        let call = |name: &str| {
            json!({"type":"response_item","payload":{"type":"function_call","name":name,"call_id":"call_1",
                "arguments":json!({"questions":[{"title":"Connect the drive?","options":["Connected","Later"]}]}).to_string()}})
            .to_string()
        };
        let output = |output: &str| {
            json!({"type":"response_item","payload":{"type":"function_call_output","call_id":"call_1","output":output}}).to_string()
        };
        let said = |role: &str, text: &str| {
            json!({"type":"response_item","payload":{"type":"message","role":role,"content":[{"type":"output_text","text":text}]}}).to_string()
        };
        let asked = [
            call("request_user_input_async"),
            output(r#"{"accepted":true}"#),
            said("assistant", "Meanwhile I keep checking."),
        ]
        .join("\n");
        let metadata = parse(&asked, "session");
        assert_eq!(
            metadata.question.as_deref(),
            Some("Connect the drive?\n• Connected\n• Later")
        );
        assert_eq!(
            metadata.last_message.as_deref(),
            Some("Meanwhile I keep checking.")
        );
        let answered = format!("{asked}\n{}", said("user", "Connected"));
        assert!(parse(&answered, "session").question.is_none());
        // The synchronous tool returns the answer as its result.
        let sync = [
            call("request_user_input"),
            output(r#"{"answers":["Later"]}"#),
        ]
        .join("\n");
        assert!(parse(&sync, "session").question.is_none());
        assert!(
            parse(&call("request_user_input"), "session")
                .question
                .is_some()
        );
    }

    #[test]
    fn a_shared_transcript_binds_only_by_a_name_one_pane_and_one_transcript_carry() {
        let session = |project: &str| Session {
            id: "s".into(),
            pid: 1,
            started: 1,
            provider: Provider::Codex,
            cwd: Some(project.into()),
            project: project.into(),
            status: "",
            location: None,
            link_reason: None,
        };
        let parts = |title: &str| title_parts(title, &session("/Users/me/fleet"));
        assert_eq!(
            parts("[ ! ] Action Required | Audit the drive | fleet (codex)"),
            ["[ ! ] Action Required", "Audit the drive", "fleet (codex)"]
        );
        assert_eq!(parts("⠹ Audit the drive | fleet"), ["Audit the drive"]);
        assert!(parts("fleet").is_empty());

        let live = |name: &str, id: &str| (name.to_owned(), PathBuf::from(id), id.to_owned());
        let pane = |id: &str, title: &str| (id.to_owned(), parts(title));
        let threads = [live("Audit the drive", "a"), live("Fix the build", "b")];
        let bound = by_name(
            &[
                pane("one", "⠹ Audit the drive | fleet (codex)"),
                pane("two", "Unnamed | fleet (codex)"),
            ],
            &threads,
        );
        assert_eq!(bound.len(), 1);
        assert_eq!(bound["one"].1, "a");
        // Two panes showing one name, or two live transcripts sharing it, bind nothing.
        let twice = [
            pane("one", "Audit the drive | fleet (codex)"),
            pane("two", "Audit the drive | other (codex)"),
        ];
        assert!(by_name(&twice, &threads).is_empty());
        let same = [live("Audit the drive", "a"), live("Audit the drive", "c")];
        assert!(by_name(&twice[..1], &same).is_empty());
    }

    #[test]
    fn large_headers_and_helper_logs_do_not_hide_or_replace_the_primary() {
        use std::os::unix::fs::MetadataExt;
        let root = std::env::temp_dir().join(format!("fleet-metadata-{}", std::process::id()));
        std::fs::create_dir_all(&root).unwrap();
        let main = root.join("main.jsonl");
        let helper = root.join("helper.jsonl");
        let id = "00000000-0000-0000-0000-000000000001";
        let header = json!({"type":"session_meta", "payload":{"id":id,"source":"cli","base_instructions":"x".repeat(30000)}});
        std::fs::write(&main, format!("{header}\n")).unwrap();
        let header = json!({"type":"session_meta", "payload":{"id":"00000000-0000-0000-0000-000000000002","source":{"subagent":"review"}}});
        std::fs::write(&helper, format!("{header}\n")).unwrap();
        let descriptor = |path: &PathBuf| {
            let info = path.metadata().unwrap();
            WritableFile {
                path: path.clone(),
                device: info.dev(),
                inode: info.ino(),
            }
        };
        let mut bindings = Bindings::default();
        assert_eq!(
            bindings
                .primary(&[descriptor(&helper), descriptor(&main)])
                .unwrap()
                .0,
            main
        );
        assert_eq!(
            bindings
                .primary(&[descriptor(&main), descriptor(&helper)])
                .unwrap()
                .1,
            id
        );
        assert!(bindings.primary(&[descriptor(&helper)]).is_none());
        let invalid = root.join("invalid.jsonl");
        std::fs::write(&invalid, "incomplete header").unwrap();
        assert!(
            bindings
                .primary(&[descriptor(&main), descriptor(&invalid)])
                .is_none()
        );
        let other = root.join("other.jsonl");
        std::fs::copy(&main, &other).unwrap();
        assert!(
            bindings
                .primary(&[descriptor(&main), descriptor(&other)])
                .is_none()
        );
        let shared_index = root.join("shared-index.jsonl");
        let index = root.join("session_index.jsonl");
        std::fs::write(
            &shared_index,
            format!("{}\n", json!({"id":id, "thread_name":"Shared thread"})),
        )
        .unwrap();
        std::os::unix::fs::symlink(&shared_index, &index).unwrap();
        assert_eq!(
            bindings.names(&index).unwrap().get(id).map(String::as_str),
            Some("Shared thread")
        );
        std::fs::remove_dir_all(root).unwrap();
    }
}
