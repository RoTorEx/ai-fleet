//! Private JSON-lines bridge. Terminal activity comes from the local iTerm2 socket.
mod activity;
mod antigravity_metadata;
mod codex_metadata;
mod command;
mod content;
mod iterm;
mod model;
mod process;
mod session_data;

use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    collections::{HashMap, HashSet},
    io::{BufRead, Read, Write},
    sync::{Arc, Mutex, mpsc},
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Request {
    request_id: u64,
    command: String,
    #[serde(default)]
    force: bool,
    #[serde(default)]
    progressive: bool,
    session_id: Option<String>,
    /// A notification click fronts the window itself; the pane need not be in the key window.
    #[serde(default)]
    background: bool,
}

fn emit(output: &Mutex<std::io::Stdout>, request_id: u64, mut value: Value) {
    value["requestID"] = json!(request_id);
    value["protocol"] = json!(1);
    let mut out = output.lock().unwrap();
    let _ = writeln!(out, "{value}");
    let _ = out.flush();
}

fn timestamp(time: Option<SystemTime>) -> Option<f64> {
    time.and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map(|d| d.as_secs_f64())
}

fn row(session: &model::Session, progress: &activity::Progress) -> Value {
    json!({
        "id": session.id,
        "dataVersion": 1,
        "pid": session.pid,
        "processStarted": session.started,
        "cwd": session.cwd,
        "stateSource": "terminalHeuristic",
        "provider": session.provider,
        "project": session.project,
        "title": session.location.as_ref().map(|p| model::safe_text(&p.name))
            .filter(|s| !s.trim().is_empty()).unwrap_or_else(|| session.provider.to_string()),
        "location": session.location,
        "linkReason": session.link_reason,
        "state": progress.label(),
        "explanation": progress.explanation(),
        "model": progress.model,
        "reasoning": progress.reasoning,
        "request": progress.request,
        "answer": progress.text(),
        "waitingText": progress.waiting().0,
        "waitingID": progress.waiting().1,
        "updatedAt": timestamp(progress.updated_at),
        "requestedAt": if progress.native_metadata { timestamp(progress.requested_at) } else { None },
        "lastMessageAt": if progress.native_metadata { timestamp(progress.updated_at) } else { None },
    })
}

fn apply(
    snapshot: activity::Snapshot,
    sessions: &[model::Session],
    states: &mut HashMap<String, activity::Progress>,
) -> HashMap<String, &'static str> {
    // Bound-file evidence can disappear without the process exiting. Do not keep
    // old provider timestamps looking like fresh bindings after that happens.
    for (id, _) in &snapshot.sessions {
        if let Some(progress) = states.get_mut(id)
            && progress.native_metadata
            && !snapshot.metadata.contains_key(id)
        {
            clear_metadata(progress);
        }
    }
    let mut activity_states = HashMap::new();
    for (id, observation) in snapshot.sessions {
        let focused = sessions
            .iter()
            .find(|s| s.id == id)
            .and_then(|s| s.location.as_ref())
            .is_some_and(|p| snapshot.focused.as_ref() == Some(&p.id));
        let progress = states.entry(id.clone()).or_default();
        activity_states.insert(
            id,
            observe_activity(progress, observation.as_ref(), focused),
        );
    }
    for (id, metadata) in snapshot.metadata {
        let p = states.entry(id).or_default();
        p.native_metadata = true;
        p.model = metadata.model.or(p.model.take());
        p.reasoning = metadata.reasoning.or(p.reasoning.take());
        p.updated_at = metadata.updated_at;
        p.requested_at = metadata.requested_at;
        p.request = metadata.request.or(p.request.take());
        p.last_message = metadata.last_message;
        p.question = metadata.question;
        p.pending_tool = metadata.pending_tool;
        p.pending_tool_id = metadata.pending_tool_id;
        p.question_id = metadata.question_id;
    }
    // A user can open an unchanged pane without generating a screen update.
    if let Some(focused) = snapshot.focused
        && let Some(session) = sessions
            .iter()
            .find(|s| s.location.as_ref().is_some_and(|p| p.id == focused))
        && let Some(progress) = states.get_mut(&session.id)
    {
        progress.acknowledge();
    }
    activity_states
}

fn clear_metadata(progress: &mut activity::Progress) {
    progress.native_metadata = false;
    progress.requested_at = None;
    progress.updated_at = None;
    progress.question = None;
    progress.pending_tool = None;
    progress.pending_tool_id = None;
    progress.question_id = None;
}

fn observe_activity(
    progress: &mut activity::Progress,
    observation: Option<&activity::Observation>,
    focused: bool,
) -> &'static str {
    progress.observe(observation, false);
    let state = progress.label();
    if focused {
        progress.acknowledge();
    }
    state
}

fn reads_activity(provider: process::Provider) -> bool {
    matches!(
        provider,
        process::Provider::Codex
            | process::Provider::Claude
            | process::Provider::Kimi
            | process::Provider::Qwen
            | process::Provider::Antigravity
    )
}

fn working_elapsed(text: &str) -> Option<Duration> {
    let line = text.lines().rev().take(24).find(|line| {
        line.contains("esc to interrupt")
            || line.contains("ctrl+c to interrupt")
            || line.contains("esc to cancel")
    })?;
    let duration = line.rsplit_once('(')?.1.split(['•', '·']).next()?.trim();
    let mut number = String::new();
    let mut seconds = 0u64;
    let mut parts = 0;
    for c in duration.chars() {
        if c.is_ascii_digit() {
            number.push(c);
        } else if c.is_whitespace() {
            continue;
        } else {
            let factor = match c {
                'd' => 86400,
                'h' => 3600,
                'm' => 60,
                's' => 1,
                _ => return None,
            };
            let value: u64 = number.parse().ok()?;
            seconds = seconds.checked_add(value.checked_mul(factor)?)?;
            number.clear();
            parts += 1;
        }
    }
    (parts > 0 && number.is_empty()).then(|| Duration::from_secs(seconds))
}

fn work_timing(
    id: &str,
    progress: &activity::Progress,
    explicit: Option<SystemTime>,
    observed: &mut HashMap<String, SystemTime>,
    now: SystemTime,
) -> Option<(SystemTime, &'static str)> {
    if progress.label() != "Working" {
        observed.remove(id);
        return None;
    }
    let baseline = *observed.entry(id.to_owned()).or_insert(now);
    let request = progress
        .native_metadata
        .then_some(progress.requested_at)
        .flatten()
        .filter(|t| *t <= now);
    Some(if let Some(t) = explicit.filter(|t| *t <= now) {
        (t, "terminalTimer")
    } else if let Some(t) = request {
        (t, "providerRequest")
    } else {
        (baseline, "observed")
    })
}

#[derive(Default)]
struct ActivityCache {
    states: HashMap<String, activity::Progress>,
    samples: HashMap<String, (Instant, SystemTime)>,
    working_starts: HashMap<String, SystemTime>,
    observed_work: HashMap<String, SystemTime>,
    last_read: Option<Instant>,
    reader: iterm::screen::Reader,
    metadata: HashMap<String, session_data::Metadata>,
    metadata_at: Option<Instant>,
    transcripts: session_data::TranscriptCache,
    codex_bindings: codex_metadata::Bindings,
    warning: Option<String>,
}

impl ActivityCache {
    fn retain_linked(&mut self, sessions: &[model::Session]) {
        let linked: HashSet<_> = sessions
            .iter()
            .filter(|s| s.location.is_some())
            .map(|s| s.id.as_str())
            .collect();
        self.states.retain(|id, _| linked.contains(id.as_str()));
        self.samples.retain(|id, _| linked.contains(id.as_str()));
        self.working_starts
            .retain(|id, _| linked.contains(id.as_str()));
        self.observed_work
            .retain(|id, _| linked.contains(id.as_str()));
        self.metadata.retain(|id, _| linked.contains(id.as_str()));
    }

    fn acknowledge_focused(&mut self, sessions: &[model::Session], focused: Option<&str>) {
        let Some(focused) = focused else { return };
        if let Some(session) = sessions
            .iter()
            .find(|s| s.location.as_ref().is_some_and(|p| p.id == focused))
            && let Some(progress) = self.states.get_mut(&session.id)
        {
            progress.acknowledge();
        }
    }

    fn sample(
        &mut self,
        sessions: &[model::Session],
        collector: &mut model::Collector,
        force: bool,
        changed: bool,
    ) -> (HashMap<String, &'static str>, Option<String>) {
        // Collector already checked TTY and ancestry using this refresh's
        // process table. A second full enumeration would repeat that work.
        let linked: Vec<_> = sessions
            .iter()
            .filter(|s| reads_activity(s.provider) && s.location.is_some())
            .collect();
        let panes: Vec<_> = linked.iter().filter_map(|s| s.location.as_ref()).collect();
        let mut batch = self.reader.sample(&panes);
        if batch.missing {
            collector.rediscover();
        }
        self.warning = batch.warning.map(str::to_owned);
        let sampled_at = SystemTime::now();
        let sampled_instant = Instant::now();
        let titles: Vec<_> = panes.iter().map(|p| batch.titles.remove(&p.id)).collect();
        let mut fresh_metadata = HashMap::new();
        if force
            || changed
            || self
                .metadata_at
                .is_none_or(|at| at.elapsed() >= Duration::from_secs(8))
        {
            let claude: Vec<_> = linked
                .iter()
                .copied()
                .filter(|s| s.provider == process::Provider::Claude)
                .collect();
            if !claude.is_empty() {
                fresh_metadata.extend(session_data::read_claude(&claude, &mut self.transcripts));
            }
            fresh_metadata.extend(codex_metadata::read(
                &mut self.codex_bindings,
                &linked,
                &titles,
                collector.codex_processes(),
                &mut self.transcripts,
            ));
            fresh_metadata.extend(antigravity_metadata::read(&linked, &mut self.transcripts));
            fresh_metadata.extend(session_data::read_qwen(&linked, &mut self.transcripts));
            self.transcripts.finish_pass();
            fresh_metadata.retain(|id, _| {
                linked
                    .iter()
                    .any(|s| s.id == *id && process::matches_identity(s.pid, s.started))
            });
            for id in self.metadata.keys() {
                if !fresh_metadata.contains_key(id)
                    && let Some(progress) = self.states.get_mut(id)
                {
                    clear_metadata(progress);
                }
            }
            self.metadata.clone_from(&fresh_metadata);
            self.metadata_at = Some(Instant::now());
        }

        let mut observations = Vec::new();
        for ((session, pane), title) in linked.iter().zip(panes).zip(titles) {
            let Some(text) = batch.texts.remove(&pane.id) else {
                continue;
            };
            if !process::matches_identity(session.pid, session.started) {
                self.metadata.remove(&session.id);
                fresh_metadata.remove(&session.id);
                self.samples.remove(&session.id);
                self.states.remove(&session.id);
                self.working_starts.remove(&session.id);
                self.observed_work.remove(&session.id);
                continue;
            }
            let id = &session.id;
            let bound = self.metadata.get(id);
            let observation = activity::Observation::parse(&text, session.provider)
                .with_transcript(
                    bound.and_then(|m| m.last_message.as_deref()),
                    bound.is_some_and(|m| m.question.is_some()),
                )
                .with_title(title.as_deref(), session.provider);
            if let Some(metadata) = bound {
                fresh_metadata
                    .entry(id.clone())
                    .or_insert_with(|| metadata.clone());
            }
            let previous = self
                .samples
                .insert(id.clone(), (sampled_instant, sampled_at));
            if previous.is_some_and(|(time, _)| {
                sampled_instant.duration_since(time) > Duration::from_secs(15)
            }) {
                self.observed_work.remove(id);
            }
            self.working_starts.remove(id);
            if observation.state == activity::State::Working
                && let Some(start) = working_elapsed(&text).and_then(|d| sampled_at.checked_sub(d))
            {
                self.working_starts.insert(id.clone(), start);
            }
            observations.push((id.clone(), Some(observation)));
        }
        self.last_read = Some(Instant::now());
        let focused = (!linked.is_empty()).then(iterm::focused).flatten();
        let fresh = apply(
            activity::Snapshot {
                sessions: observations,
                focused: focused.clone(),
                metadata: fresh_metadata,
            },
            sessions,
            &mut self.states,
        );
        (fresh, focused)
    }

    fn rows(
        &mut self,
        sessions: &[model::Session],
        fresh: &HashMap<String, &'static str>,
        focused: Option<&str>,
    ) -> Vec<Value> {
        let empty = activity::Progress::default();
        sessions
            .iter()
            .map(|s| {
                let progress = self
                    .states
                    .get(&s.id)
                    .filter(|_| s.location.is_some())
                    .unwrap_or(&empty);
                let mut value = row(s, progress);
                value["focused"] = json!(focused.is_some_and(|pane_id| {
                    s.location.as_ref().is_some_and(|p| p.id == pane_id)
                }));
                let sampled_at = self
                    .samples
                    .get(&s.id)
                    .filter(|_| s.location.is_some())
                    .map(|&(_, wall)| wall);
                value["activityObservedAt"] = json!(timestamp(sampled_at));
                if let Some(state) = fresh.get(&s.id) {
                    value["activityState"] = json!(state);
                }
                let timing = if fresh.contains_key(&s.id) || self.observed_work.contains_key(&s.id)
                {
                    work_timing(
                        &s.id,
                        progress,
                        self.working_starts.get(&s.id).copied(),
                        &mut self.observed_work,
                        SystemTime::now(),
                    )
                } else {
                    None
                };
                if let Some((start, basis)) = timing {
                    value["workStartedAt"] = json!(timestamp(Some(start)));
                    value["workTimeSource"] = json!(basis);
                }
                value["workingStartedAt"] = if progress.label() == "Working" {
                    json!(timestamp(self.working_starts.get(&s.id).copied()))
                } else {
                    Value::Null
                };
                value
            })
            .collect()
    }
}

fn main() {
    const REQUEST_BYTES: u64 = 65_536;
    let output = Arc::new(Mutex::new(std::io::stdout()));
    let sessions = Arc::new(Mutex::new(Vec::<model::Session>::new()));
    let (scan_tx, scan_rx) = mpsc::sync_channel::<Request>(1);
    let (jump_tx, jump_rx) = mpsc::sync_channel::<Request>(1);
    let scan = {
        let output = output.clone();
        let sessions = sessions.clone();
        thread::spawn(move || {
            let mut collector = model::Collector::new(30);
            let mut activity = ActivityCache::default();
            for request in scan_rx {
                let result = (|| -> anyhow::Result<Value> {
                    let found = collector.scan(request.force, |preview| {
                        if request.progressive {
                            emit(
                                &output,
                                request.request_id,
                                json!({
                                    "kind": "inventory",
                                    "sessions": activity.rows(&preview, &HashMap::new(), None),
                                    "observedAt": timestamp(Some(SystemTime::now())),
                                    "linking": true,
                                }),
                            );
                        }
                    })?;
                    let changed = {
                        let mut last = sessions.lock().unwrap();
                        let changed = *last != found;
                        *last = found.clone();
                        changed
                    };
                    activity.retain_linked(&found);
                    let should_sample = request.force
                        || changed
                        || activity
                            .last_read
                            .is_none_or(|t| t.elapsed() >= Duration::from_secs(5));
                    if request.progressive
                        && should_sample
                        && changed
                        && found.iter().any(|s| s.location.is_some())
                    {
                        emit(
                            &output,
                            request.request_id,
                            json!({
                                "kind": "inventory",
                                "sessions": activity.rows(&found, &HashMap::new(), None),
                                "observedAt": timestamp(Some(SystemTime::now())),
                                "warning": collector.warning(),
                                "linking": collector.linking(),
                            }),
                        );
                    }
                    let (fresh, focused) = if should_sample {
                        activity.sample(&found, &mut collector, request.force, changed)
                    } else {
                        let focused = found
                            .iter()
                            .any(|s| s.location.is_some())
                            .then(iterm::focused)
                            .flatten();
                        activity.acknowledge_focused(&found, focused.as_deref());
                        (HashMap::new(), focused)
                    };
                    Ok(json!({
                        "kind": "snapshot",
                        "sessions": activity.rows(&found, &fresh, focused.as_deref()),
                        "observedAt": timestamp(Some(SystemTime::now())),
                        "warning": collector.warning().or(activity.warning.as_deref()),
                        "linking": collector.linking(),
                        "continueRefresh": collector.linking(),
                    }))
                })();
                if result.is_err() {
                    activity = ActivityCache::default();
                }
                emit(
                    &output,
                    request.request_id,
                    result.unwrap_or_else(|e| json!({"kind":"snapshot", "error":e.to_string()})),
                );
            }
            // EOF closes the scan worker after its bounded native request.
        })
    };
    let jump = {
        let output = output.clone();
        let sessions = sessions.clone();
        thread::spawn(move || {
            for request in jump_rx {
                let selected = sessions
                    .lock()
                    .unwrap()
                    .iter()
                    .find(|s| Some(&s.id) == request.session_id.as_ref())
                    .cloned();
                let result = selected
                    .ok_or_else(|| anyhow::anyhow!("Session exited; refresh Agents"))
                    .and_then(|s| model::jump(&s, request.background));
                emit(
                    &output,
                    request.request_id,
                    match result {
                        Ok(window) => {
                            json!({"kind":"jump", "sessionID":request.session_id, "windowID":window})
                        }
                        Err(e) => {
                            json!({"kind":"jump", "sessionID":request.session_id, "error":e.to_string()})
                        }
                    },
                );
            }
        })
    };
    let mut input = std::io::stdin().lock();
    let mut line = Vec::new();
    loop {
        line.clear();
        let Ok(size) = (&mut input)
            .take(REQUEST_BYTES + 1)
            .read_until(b'\n', &mut line)
        else {
            break;
        };
        if size == 0 {
            break;
        }
        if size as u64 > REQUEST_BYTES {
            emit(
                &output,
                0,
                json!({"kind":"error", "error":"Request exceeds the protocol size limit"}),
            );
            break;
        }
        let Ok(request) = serde_json::from_slice::<Request>(&line) else {
            emit(
                &output,
                0,
                json!({"kind":"error", "error":"Invalid request"}),
            );
            continue;
        };
        let (worker, kind) = match request.command.as_str() {
            "refresh" => (&scan_tx, "snapshot"),
            "jump" => (&jump_tx, "jump"),
            _ => {
                emit(
                    &output,
                    request.request_id,
                    json!({"kind":"error", "error":"Unsupported command"}),
                );
                continue;
            }
        };
        let id = request.request_id;
        if worker.try_send(request).is_err() {
            emit(
                &output,
                id,
                json!({"kind":kind, "error":"Session worker is busy. Retry the request."}),
            );
        }
    }
    drop(scan_tx);
    drop(jump_tx);
    let _ = scan.join();
    let _ = jump.join();
}

#[cfg(test)]
mod bridge_tests {
    use super::*;
    #[test]
    fn qwen_activity_exposes_reply_and_help_events() {
        let provider = process::Provider::Qwen;
        assert!(reads_activity(provider));
        let mut progress = activity::Progress::default();
        let working = "⠙ Thinking… (esc to cancel · 8s)";
        let idle = "● Done.\n│ Type a message       │\n12.5% context used · auto-accept edits";
        let prompt = "Allow execution of: 'run_shell_command'?\n  git status --short\n❯ 1. Yes, allow once\n  2. Always allow in this project\n  3. Reject";
        for (screen, message, question, expected) in [
            (working, None, false, "Working"),
            (idle, Some("Done."), false, "New reply"),
            (idle, Some("Done."), true, "Question"),
            (prompt, None, false, "Approval"),
        ] {
            let observation =
                activity::Observation::parse(screen, provider).with_transcript(message, question);
            assert_eq!(
                observe_activity(&mut progress, Some(&observation), false),
                expected
            );
        }
    }

    #[test]
    fn focused_pane_exposes_reply_before_opening_it() {
        let mut progress = activity::Progress::default();
        let mut observation = activity::Observation {
            state: activity::State::Working,
            answer: None,
            attention: activity::Attention::None,
            request: None,
            model: None,
            reasoning: None,
            last_message: None,
            approval: None,
            settling: false,
        };
        assert_eq!(
            observe_activity(&mut progress, Some(&observation), true),
            "Working"
        );
        observation.state = activity::State::Idle;
        observation.answer = Some(1);
        assert_eq!(
            observe_activity(&mut progress, Some(&observation), true),
            "New reply"
        );
        assert_eq!(progress.label(), "Opened");
        assert_eq!(
            observe_activity(&mut progress, Some(&observation), true),
            "Opened"
        );
    }

    #[test]
    fn repeated_polling_and_messages_do_not_restart_observed_work() {
        let mut p = activity::Progress::default();
        p.state = activity::State::Working;
        let mut observed = HashMap::new();
        let first = UNIX_EPOCH + Duration::from_secs(100);
        assert_eq!(
            work_timing("pid-start", &p, None, &mut observed, first),
            Some((first, "observed"))
        );
        p.last_message = Some("intermediate response".into());
        assert_eq!(
            work_timing(
                "pid-start",
                &p,
                None,
                &mut observed,
                first + Duration::from_secs(20)
            ),
            Some((first, "observed"))
        );
        p.state = activity::State::Idle;
        assert!(work_timing("pid-start", &p, None, &mut observed, first).is_none());
        p.state = activity::State::Working;
        let next = first + Duration::from_secs(30);
        assert_eq!(
            work_timing("pid-start", &p, None, &mut observed, next),
            Some((next, "observed"))
        );
    }

    #[test]
    fn missing_binding_discards_old_provider_times() {
        let mut states = HashMap::new();
        let mut progress = activity::Progress::default();
        progress.native_metadata = true;
        progress.updated_at = Some(UNIX_EPOCH);
        progress.requested_at = Some(UNIX_EPOCH);
        states.insert("pid-start".into(), progress);
        states.insert("unsampled".into(), states["pid-start"].clone());
        apply(
            activity::Snapshot {
                sessions: vec![("pid-start".into(), None)],
                focused: None,
                metadata: HashMap::new(),
            },
            &[],
            &mut states,
        );
        let p = &states["pid-start"];
        assert!(!p.native_metadata);
        assert!(p.updated_at.is_none());
        assert!(states["unsampled"].native_metadata);
        assert_eq!(states["unsampled"].updated_at, Some(UNIX_EPOCH));
        assert!(p.requested_at.is_none());
    }

    #[test]
    fn working_clock_reads_only_explicit_live_status_durations() {
        assert_eq!(
            working_elapsed("• Working (12m 5s • esc to interrupt)"),
            Some(Duration::from_secs(725))
        );
        assert_eq!(
            working_elapsed("Working (1h 2m 3s · esc to interrupt)"),
            Some(Duration::from_secs(3723))
        );
        assert_eq!(
            working_elapsed("Working (0s • esc to interrupt)"),
            Some(Duration::ZERO)
        );
        assert_eq!(working_elapsed("Worked for 12m 5s"), None);
        assert_eq!(working_elapsed("A response mentions 12m 5s"), None);
        assert_eq!(
            working_elapsed("Working (unknown • esc to interrupt)"),
            None
        );
    }
    #[test]
    fn malformed_requests_cannot_become_jumps_and_rows_keep_unknown_state() {
        assert!(serde_json::from_str::<Request>(r#"{"command":"jump","sessionID":"1"}"#).is_err());
        let session = model::Session {
            id: "1-2".into(),
            pid: 1,
            started: 2,
            provider: process::Provider::Codex,
            cwd: None,
            project: "/project".into(),
            status: "Live",
            location: None,
            link_reason: Some("No confirmed iTerm2 pane".into()),
        };
        let value = row(&session, &activity::Progress::default());
        assert_eq!(value["state"], "Unknown");
        assert!(value["location"].is_null());
        assert!(value["updatedAt"].is_null());
        assert!(value["requestedAt"].is_null());
        assert!(value["lastMessageAt"].is_null());
        let mut observed = activity::Progress::default();
        observed.updated_at = Some(UNIX_EPOCH + Duration::from_secs(60));
        observed.requested_at = Some(UNIX_EPOCH + Duration::from_secs(30));
        assert!(row(&session, &observed)["lastMessageAt"].is_null());
        observed.native_metadata = true;
        assert_eq!(row(&session, &observed)["requestedAt"], json!(30.0));
        assert_eq!(row(&session, &observed)["lastMessageAt"], json!(60.0));
        assert!(value.get("percent").is_none());
    }

    #[test]
    fn focused_pane_is_flagged_and_acknowledged_between_screen_samples() {
        let pane = iterm::Pane {
            id: "pane-1".into(),
            tty: "/dev/ttys001".into(),
            root_pid: 1,
            window_id: 1,
            window: "Work".into(),
            window_named: false,
            tab: "Tab".into(),
            tab_index: 0,
            pane_index: 0,
            name: "Claude".into(),
        };
        let session = model::Session {
            id: "1-2".into(),
            pid: 1,
            started: 2,
            provider: process::Provider::Claude,
            cwd: None,
            project: "/project".into(),
            status: "Live",
            location: Some(pane),
            link_reason: None,
        };
        let mut cache = ActivityCache::default();
        let mut progress = activity::Progress::default();
        progress.observe(
            Some(&activity::Observation {
                state: activity::State::Working,
                answer: None,
                attention: activity::Attention::None,
                request: None,
                model: None,
                reasoning: None,
                last_message: None,
                approval: None,
                settling: false,
            }),
            false,
        );
        progress.observe(
            Some(&activity::Observation {
                state: activity::State::Idle,
                answer: Some(1),
                attention: activity::Attention::None,
                request: None,
                model: None,
                reasoning: None,
                last_message: Some("Done.".into()),
                approval: None,
                settling: false,
            }),
            false,
        );
        assert_eq!(progress.label(), "New reply");
        cache.states.insert(session.id.clone(), progress);

        let unfocused = cache.rows(std::slice::from_ref(&session), &HashMap::new(), None);
        assert_eq!(unfocused[0]["focused"], json!(false));
        assert_eq!(unfocused[0]["state"], json!("New reply"));

        cache.acknowledge_focused(std::slice::from_ref(&session), Some("pane-1"));
        let focused = cache.rows(
            std::slice::from_ref(&session),
            &HashMap::new(),
            Some("pane-1"),
        );
        assert_eq!(focused[0]["focused"], json!(true));
        assert_eq!(focused[0]["state"], json!("Opened"));
    }
}
