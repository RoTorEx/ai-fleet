//! Private JSON-lines bridge. No network, terminal writes, or daemon installation.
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
    io::{BufRead, Write},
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
            progress.native_metadata = false;
            progress.requested_at = None;
            progress.updated_at = None;
            progress.question = None;
            progress.pending_tool = None;
            progress.pending_tool_id = None;
            progress.question_id = None;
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
        if let Some(p) = states.get_mut(&id) {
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
    }
    activity_states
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

struct ActivityRead {
    snapshot: activity::Snapshot,
    working_starts: HashMap<String, SystemTime>,
    sampled_at: SystemTime,
    remaining: bool,
    stalled: bool,
    missing: bool,
}

fn read_activity(
    sessions: &[model::Session],
    last_samples: &HashMap<String, (Instant, SystemTime)>,
    round_started: Instant,
) -> anyhow::Result<ActivityRead> {
    let table = process::scan()?;
    let agents = process::agents(&table);
    let (mut valid, invalid): (Vec<_>, Vec<_>) = sessions
        .iter()
        .filter(|session| session.location.is_some())
        .partition(|s| model::valid_link(s, s.location.as_ref().unwrap(), &agents, &table));
    // An interrupted pass yields at the deadline. Visit the least recently
    // sampled panes first next time, including ones that have never been read.
    valid.sort_by_key(|s| last_samples.get(&s.id).map(|&(instant, _)| instant));
    let remaining = valid.partition_point(|session| {
        last_samples
            .get(&session.id)
            .is_none_or(|&(instant, _)| instant < round_started)
    });
    let panes: Vec<_> = valid[..remaining]
        .iter()
        .filter_map(|s| s.location.clone())
        .collect();
    let observed = iterm::observe(&panes)?;
    let sampled_at = SystemTime::now();
    let read = valid
        .iter()
        .zip(&observed.texts)
        .filter(|(_, text)| text.is_some());
    let sampled: HashSet<_> = read.clone().map(|(s, _)| s.id.as_str()).collect();
    let claude: Vec<_> = read
        .clone()
        .map(|(&s, _)| s)
        .filter(|s| s.provider == process::Provider::Claude)
        .collect();
    let sampled_sessions: Vec<_> = read.map(|(&s, _)| s).collect();
    let mut metadata = crate::session_data::read(&claude);
    metadata.extend(codex_metadata::read(&valid, &observed.titles, &sampled));
    metadata.extend(antigravity_metadata::read(&sampled_sessions));
    // Reject identity reuse during the file read.
    let mut working_starts = HashMap::new();
    let sessions = valid
        .iter()
        .zip(&observed.texts)
        .enumerate()
        .map(|(index, (session, text))| {
            let id = session.id.clone();
            if !process::matches_identity(session.pid, session.started) {
                metadata.remove(&id);
                return (id, None);
            }
            let observation = text.as_deref().map(|text| {
                let title = observed.titles.get(index).and_then(|t| t.as_deref());
                let bound = metadata.get(&id);
                let message = bound.and_then(|m| m.last_message.as_deref());
                let question = bound.is_some_and(|m| m.question.is_some());
                let observation = activity::Observation::parse(text, session.provider)
                    .with_transcript(message, question)
                    .with_title(title, session.provider);
                if observation.state == activity::State::Working
                    && let Some(start) =
                        working_elapsed(text).and_then(|d| sampled_at.checked_sub(d))
                {
                    working_starts.insert(id.clone(), start);
                }
                observation
            });
            (id, observation)
        })
        .chain(invalid.into_iter().map(|s| (s.id.clone(), None)))
        .collect();
    Ok(ActivityRead {
        snapshot: activity::Snapshot {
            sessions,
            focused: observed.focused,
            metadata,
        },
        working_starts,
        sampled_at,
        remaining: observed.texts.len() < remaining,
        stalled: observed.stalled,
        missing: observed.missing,
    })
}

fn working_elapsed(text: &str) -> Option<Duration> {
    let line =
        text.lines().rev().take(24).find(|line| {
            line.contains("esc to interrupt") || line.contains("ctrl+c to interrupt")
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
    round_started: Option<Instant>,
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
    }

    fn sample(
        &mut self,
        sessions: &[model::Session],
        collector: &mut model::Collector,
    ) -> HashMap<String, &'static str> {
        if sessions.iter().all(|session| session.location.is_none()) {
            self.last_read = Some(Instant::now());
            self.round_started = None;
            self.warning = None;
            return HashMap::new();
        }
        let round_started = *self.round_started.get_or_insert_with(Instant::now);
        let result = read_activity(sessions, &self.samples, round_started);
        let finished = Instant::now();
        self.last_read = Some(finished);
        let batch = match result {
            Ok(batch) => batch,
            Err(error) => {
                self.round_started = None;
                self.warning = Some(format!("iTerm2 activity unavailable: {error}"));
                self.working_starts.clear();
                self.observed_work.clear();
                return HashMap::new();
            }
        };
        if batch.missing {
            collector.rediscover();
        }
        self.round_started = batch.remaining.then_some(round_started);
        self.warning = batch
            .stalled
            .then(|| "Some iTerm2 activity reads timed out.".into());
        for (id, _) in &batch.snapshot.sessions {
            let previous = self
                .samples
                .insert(id.clone(), (finished, batch.sampled_at));
            if previous
                .is_some_and(|(time, _)| finished.duration_since(time) > Duration::from_secs(15))
            {
                self.observed_work.remove(id);
            }
            self.working_starts.remove(id);
        }
        self.working_starts.extend(batch.working_starts);
        apply(batch.snapshot, sessions, &mut self.states)
    }

    fn rows(
        &mut self,
        sessions: &[model::Session],
        fresh: &HashMap<String, &'static str>,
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
    let output = Arc::new(Mutex::new(std::io::stdout()));
    let sessions = Arc::new(Mutex::new(Vec::<model::Session>::new()));
    let (scan_tx, scan_rx) = mpsc::channel::<Request>();
    let (jump_tx, jump_rx) = mpsc::channel::<Request>();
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
                                    "sessions": activity.rows(&preview, &HashMap::new()),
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
                        || activity.round_started.is_some()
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
                                "sessions": activity.rows(&found, &HashMap::new()),
                                "observedAt": timestamp(Some(SystemTime::now())),
                                "warning": collector.warning(),
                                "linking": collector.linking(),
                            }),
                        );
                    }
                    let fresh = if should_sample {
                        activity.sample(&found, &mut collector)
                    } else {
                        HashMap::new()
                    };
                    Ok(json!({
                        "kind": "snapshot",
                        "sessions": activity.rows(&found, &fresh),
                        "observedAt": timestamp(Some(SystemTime::now())),
                        "warning": collector.warning().or(activity.warning.as_deref()),
                        "linking": collector.linking(),
                        "continueRefresh": collector.linking() || activity.round_started.is_some(),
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
    for line in std::io::stdin().lock().lines() {
        let Ok(line) = line else { break };
        match serde_json::from_str::<Request>(&line) {
            Ok(r) if r.command == "refresh" => {
                let _ = scan_tx.send(r);
            }
            Ok(r) if r.command == "jump" => {
                let _ = jump_tx.send(r);
            }
            Ok(r) => emit(
                &output,
                r.request_id,
                json!({"kind":"error", "error":"Unsupported command"}),
            ),
            Err(_) => emit(
                &output,
                0,
                json!({"kind":"error", "error":"Invalid request"}),
            ),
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
}
