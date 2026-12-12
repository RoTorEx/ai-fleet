use crate::{
    iterm::{self, Pane},
    process::{self, Process, Provider},
};
use anyhow::{Result, bail};
use serde::Serialize;
use std::os::unix::fs::MetadataExt;
use std::{
    collections::HashMap,
    process::Command,
    time::{Duration, Instant},
};

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Session {
    pub id: String,
    pub pid: u32,
    pub started: u64,
    pub provider: Provider,
    pub cwd: Option<String>,
    pub project: String,
    pub status: &'static str,
    pub location: Option<Pane>,
    pub link_reason: Option<String>,
}

fn linked_agents<'a>(
    pane: &Pane,
    agents: &'a [Process],
    table: &'a [Process],
) -> impl Iterator<Item = &'a Process> {
    let device = std::fs::metadata(&pane.tty).ok().map(|m| m.rdev() as u32);
    let root_pid = pane.root_pid;
    agents
        .iter()
        .filter(move |p| Some(p.tty) == device && process::descendant(p.pid, root_pid, table))
}

#[derive(Default)]
struct PaneInventory {
    confirmed: HashMap<String, Pane>,
    pending: HashMap<String, Pane>,
    cursor: Option<iterm::PaneCursor>,
    incomplete: bool,
    warning: Option<String>,
    last_attempt: Option<Instant>,
}

impl PaneInventory {
    fn restart(&mut self) {
        self.pending.clear();
        self.cursor = None;
        self.incomplete = false;
    }

    fn apply(&mut self, page: Result<iterm::PanePage>) {
        self.last_attempt = Some(Instant::now());
        let page = match page {
            Ok(page) => page,
            Err(error) => {
                self.confirmed.extend(self.pending.drain());
                self.restart();
                self.warning = Some(format!("iTerm2 unavailable: {error}"));
                return;
            }
        };
        self.cursor = page.next;
        self.incomplete |= page.incomplete;
        self.pending
            .extend(page.panes.into_iter().map(|pane| (pane.id.clone(), pane)));
        if self.cursor.is_some() {
            return;
        }
        if self.incomplete {
            self.confirmed.extend(self.pending.drain());
            self.warning = Some("Some iTerm2 panes could not be checked. Fleet will retry.".into());
        } else {
            self.confirmed = std::mem::take(&mut self.pending);
            self.warning = None;
        }
        self.incomplete = false;
    }

    fn retry_due(&self) -> bool {
        self.warning.is_some()
            && self
                .last_attempt
                .is_some_and(|at| at.elapsed() >= Duration::from_secs(5))
    }
}

pub struct Collector {
    panes: PaneInventory,
    identities: Vec<(u32, u64)>,
    last_metadata: Option<Instant>,
    roots: HashMap<String, String>,
    metadata_interval: Duration,
    rediscover_panes: bool,
    codex_processes: Vec<(u32, u64)>,
}
impl Collector {
    pub fn new(metadata_seconds: u64) -> Self {
        Self {
            panes: PaneInventory::default(),
            identities: vec![],
            last_metadata: None,
            roots: HashMap::new(),
            metadata_interval: Duration::from_secs(metadata_seconds),
            rediscover_panes: false,
            codex_processes: Vec::new(),
        }
    }
    pub fn warning(&self) -> Option<&str> {
        self.panes.warning.as_deref()
    }

    pub fn linking(&self) -> bool {
        self.panes.cursor.is_some()
    }

    pub fn rediscover(&mut self) {
        self.rediscover_panes = true;
    }

    pub fn codex_processes(&self) -> &[(u32, u64)] {
        &self.codex_processes
    }

    pub fn scan(
        &mut self,
        force: bool,
        preview: impl FnOnce(Vec<Session>),
    ) -> Result<Vec<Session>> {
        let table = process::scan()?;
        self.codex_processes.clear();
        self.codex_processes.extend(
            table
                .iter()
                .filter(|p| p.is_codex)
                .map(|p| (p.pid, p.started)),
        );
        let agents = process::agents(&table);
        if agents.is_empty() {
            self.panes = PaneInventory::default();
            self.identities.clear();
            self.last_metadata = None;
            self.roots.clear();
            self.rediscover_panes = false;
            return Ok(vec![]);
        }
        let mut ids: Vec<_> = agents.iter().map(|p| (p.pid, p.started)).collect();
        ids.sort_unstable();
        let changed = ids
            .iter()
            .any(|id| self.identities.binary_search(id).is_err());
        let due = self
            .last_metadata
            .is_none_or(|t| t.elapsed() >= self.metadata_interval);
        if force || changed {
            self.panes.restart();
        }
        if force
            || changed
            || due
            || self.rediscover_panes
            || self.panes.cursor.is_some()
            || self.panes.retry_due()
        {
            self.rediscover_panes = false;
            let panes: Vec<_> = self.panes.confirmed.values().cloned().collect();
            preview(assemble(
                &table,
                &agents,
                &panes,
                self.warning(),
                &self.roots,
            ));
            let mut devices: Vec<_> = agents.iter().map(|process| process.tty).collect();
            devices.sort_unstable();
            devices.dedup();
            self.panes.apply(iterm::panes(&devices, self.panes.cursor));
            if self.panes.cursor.is_none() {
                self.last_metadata = Some(Instant::now());
                if force || due {
                    self.roots.clear();
                }
            }
        }
        let project_deadline = Instant::now() + Duration::from_secs(2);
        for cwd in agents.iter().filter_map(|p| p.cwd.as_ref()) {
            let remaining = project_deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                break;
            }
            self.roots
                .entry(cwd.to_string_lossy().into_owned())
                .or_insert_with_key(|path| {
                    project_root(path, remaining.min(Duration::from_secs(1)))
                });
        }
        self.identities = ids;
        let panes: Vec<_> = self.panes.confirmed.values().cloned().collect();
        Ok(assemble(
            &table,
            &agents,
            &panes,
            self.warning(),
            &self.roots,
        ))
    }
}

fn assemble(
    table: &[Process],
    agents: &[Process],
    panes: &[Pane],
    error: Option<&str>,
    roots: &HashMap<String, String>,
) -> Vec<Session> {
    let mut matches: HashMap<u32, Vec<(bool, &Pane)>> = HashMap::new();
    for pane in panes {
        let mut linked = linked_agents(pane, agents, table).peekable();
        if let Some(first) = linked.next() {
            let ambiguous = linked.peek().is_some();
            matches
                .entry(first.pid)
                .or_default()
                .push((ambiguous, pane));
            for agent in linked {
                matches.entry(agent.pid).or_default().push((true, pane));
            }
        }
    }
    let mut sessions = Vec::new();
    for p in agents {
        let found = matches.get(&p.pid).map(Vec::as_slice).unwrap_or_default();
        let location = match found {
            [(false, pane)] => Some((*pane).clone()),
            _ => None,
        };
        let ambiguous = !found.is_empty() && location.is_none();
        let reason = if location.is_some() {
            None
        } else {
            Some(error.map(str::to_owned).unwrap_or_else(|| {
                if ambiguous {
                    "Ambiguous pane linkage"
                } else {
                    "No confirmed iTerm2 pane"
                }
                .into()
            }))
        };
        let cwd = p.cwd.as_ref().map(|c| c.to_string_lossy().into_owned());
        let project = cwd
            .as_ref()
            .map(|path| roots.get(path).unwrap_or(path).clone())
            .unwrap_or_else(|| "Unknown directory".into());
        sessions.push(Session {
            id: format!("{}-{}", p.pid, p.started),
            pid: p.pid,
            started: p.started,
            provider: p.provider.unwrap(),
            project,
            cwd,
            status: "Live",
            location,
            link_reason: reason,
        });
    }
    sessions.sort_by(|a, b| (&a.project, a.pid).cmp(&(&b.project, b.pid)));
    sessions
}

fn project_root(cwd: &str, timeout: Duration) -> String {
    let mut cmd = Command::new("/usr/bin/git");
    cmd.args(["-C", cwd, "rev-parse", "--show-toplevel"]);
    crate::command::output(cmd, timeout)
        .ok()
        .map(|s| s.trim_end_matches('\n').to_owned())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| cwd.into())
}

pub fn safe_text(s: &str) -> String {
    s.chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect()
}

pub fn validate(selected: &Session) -> Result<&Pane> {
    let pane = selected.location.as_ref().ok_or_else(|| {
        anyhow::anyhow!(
            "Unlinked: {}",
            selected.link_reason.as_deref().unwrap_or("Unknown pane")
        )
    })?;
    let table = process::scan()?;
    if !valid_identity(selected, pane, &table) {
        bail!("Session exited or linkage changed; refresh the list");
    }
    Ok(pane)
}

pub fn jump(selected: &Session, background: bool) -> Result<u32> {
    iterm::jump(validate(selected)?, background)
}

pub(crate) fn valid_identity(selected: &Session, pane: &Pane, table: &[Process]) -> bool {
    valid_link(selected, pane, &process::agents(table), table)
}

pub(crate) fn valid_link(
    selected: &Session,
    pane: &Pane,
    agents: &[Process],
    table: &[Process],
) -> bool {
    let mut linked = linked_agents(pane, agents, table);
    linked
        .next()
        .is_some_and(|p| p.pid == selected.pid && p.started == selected.started)
        && linked.next().is_none()
}
#[cfg(test)]
mod tests {
    use super::*;
    fn agent(pid: u32) -> Process {
        let tty = std::fs::metadata("/dev/null").unwrap().rdev() as u32;
        Process {
            pid,
            parent: 7,
            started: 99,
            tty,
            stdin_tty: Some(tty),
            cwd: None,
            provider: Some(Provider::Codex),
            launcher: false,
            is_codex: true,
        }
    }
    fn pane() -> Pane {
        Pane {
            id: "uuid".into(),
            tty: "/dev/null".into(),
            root_pid: 7,
            window_id: 1,
            window: String::new(),
            window_named: false,
            tab: String::new(),
            tab_index: 0,
            pane_index: 0,
            name: String::new(),
        }
    }
    fn root() -> Process {
        let mut p = agent(7);
        p.parent = 1;
        p.provider = None;
        p
    }

    #[test]
    fn discovery_pages_preserve_confirmed_links_until_the_round_finishes() {
        let mut inventory = PaneInventory::default();
        let previous = pane();
        inventory.confirmed.insert(previous.id.clone(), previous);
        let mut new_pane = pane();
        new_pane.id = "new".into();
        inventory.apply(Ok(iterm::PanePage {
            panes: vec![new_pane.clone()],
            next: Some(serde_json::from_str(r#"{"window":0,"tab":1,"pane":0}"#).unwrap()),
            incomplete: false,
        }));
        assert!(inventory.confirmed.contains_key("uuid"));
        assert!(!inventory.confirmed.contains_key("new"));
        inventory.apply(Err(anyhow::anyhow!("iTerm2 did not respond in time")));
        assert!(inventory.confirmed.contains_key("uuid"));
        assert!(inventory.confirmed.contains_key("new"));
        assert!(inventory.warning.is_some());
        assert!(!inventory.retry_due());
        inventory.last_attempt = Some(Instant::now() - Duration::from_secs(5));
        assert!(inventory.retry_due());

        inventory.apply(Ok(iterm::PanePage {
            panes: vec![new_pane.clone()],
            next: None,
            incomplete: true,
        }));
        assert!(inventory.confirmed.contains_key("uuid"));
        assert!(inventory.confirmed.contains_key("new"));
        assert!(inventory.warning.is_some());

        inventory.apply(Ok(iterm::PanePage {
            panes: vec![new_pane],
            next: None,
            incomplete: false,
        }));
        assert!(!inventory.confirmed.contains_key("uuid"));
        assert!(inventory.confirmed.contains_key("new"));
        assert!(inventory.warning.is_none());
    }
    #[test]
    fn original_session_still_identifies_its_pane_after_a_directory_rename() {
        let mut process = agent(8);
        let pane = pane();
        let snapshot = |p: &Process| {
            assemble(
                &[root(), p.clone()],
                std::slice::from_ref(p),
                std::slice::from_ref(&pane),
                None,
                &HashMap::new(),
            )
            .remove(0)
        };
        process.cwd = Some("/work/original".into());
        let original = snapshot(&process);
        process.cwd = Some("/work/renamed".into());
        let renamed = snapshot(&process);
        assert_eq!(original.id, renamed.id);
        assert_eq!(renamed.project, "/work/renamed");
        assert_eq!(renamed.location, original.location);
        assert!(valid_identity(&original, &pane, &[root(), process]));
    }

    #[test]
    fn fast_jump_rejects_pid_reuse_and_changed_root() {
        let p = agent(8);
        let pane = pane();
        let table = vec![root(), p.clone()];
        let s = assemble(
            &table,
            std::slice::from_ref(&p),
            std::slice::from_ref(&pane),
            None,
            &HashMap::new(),
        )
        .remove(0);
        assert!(valid_identity(&s, &pane, &table));
        assert!(!valid_identity(&s, &pane, &[root(), agent(8), agent(9)]));
        let mut reused = p;
        reused.started += 1;
        assert!(!valid_identity(&s, &pane, &[root(), reused]));
        let mut other = pane;
        other.root_pid = 100;
        assert!(!valid_identity(&s, &other, &table));
    }
    #[test]
    fn multiple_independent_agents_in_one_pane_remain_unlinked() {
        let agents = vec![agent(8), agent(9)];
        let mut table = agents.clone();
        table.push(root());
        let sessions = assemble(&table, &agents, &[pane()], None, &HashMap::new());
        assert_eq!(sessions.len(), 2);
        assert!(
            sessions.iter().all(|s| s.location.is_none()
                && s.link_reason.as_deref() == Some("Ambiguous pane linkage"))
        );
    }
}
