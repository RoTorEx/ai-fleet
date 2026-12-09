//! Observed terminal activity and opening of newly completed responses.
//! Opening a pane is not proof that its contents were read.
use crate::{
    content::{self, Role},
    process,
};
use std::hash::{DefaultHasher, Hash, Hasher};
use std::time::SystemTime;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum State {
    Working,
    Idle,
    Approval,
    #[default]
    Unknown,
}
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Attention {
    Question,
    Blocked,
    #[default]
    None,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Observation {
    pub state: State,
    pub answer: Option<u64>,
    pub attention: Attention,
    pub request: Option<String>,
    pub model: Option<String>,
    pub reasoning: Option<String>,
    pub last_message: Option<String>,
    /// Screen-extracted approval request text (redacted).
    pub approval: Option<String>,
    /// An idle reading that ends work only once a second sample agrees.
    pub settling: bool,
}
impl Observation {
    /// Kimi uses the linked pane's visible response as reply evidence. A provider error is a
    /// blocker. One idle sample alone does not end the turn.
    fn kimi(text: &str) -> Self {
        let screen = content::kimi(text);
        let state = match screen.state {
            "Working" => State::Working,
            "Waiting for input" => State::Idle,
            "Needs approval" => State::Approval,
            _ => State::Unknown,
        };
        Self {
            state,
            answer: (!screen.screen.is_empty()).then(|| answer_hash(&screen.screen)),
            attention: if state == State::Idle && screen.error.is_some() {
                Attention::Blocked
            } else {
                Attention::None
            },
            request: screen.request,
            model: None,
            reasoning: None,
            last_message: screen.error.or(screen.reply),
            approval: screen.approval,
            settling: true,
        }
    }
    pub fn parse(text: &str, provider: process::Provider) -> Self {
        if provider == process::Provider::Kimi {
            return Self::kimi(text);
        }
        let c = content::parse(text, provider);
        let state = match c.state {
            "Working" => State::Working,
            "Waiting for input" => State::Idle,
            "Needs approval" => State::Approval,
            _ => State::Unknown,
        };
        let message = c
            .messages
            .iter()
            .rev()
            .take_while(|m| m.role != Role::You)
            .find(|m| m.role == Role::Agent);
        let answer = message.map(|m| answer_hash(&m.text));
        let attention = if state == State::Idle {
            message.map_or(Attention::None, |m| attention(&m.text))
        } else {
            Attention::None
        };
        Self {
            state,
            answer,
            attention,
            request: c
                .messages
                .iter()
                .rev()
                .find(|m| m.role == Role::You)
                .map(|m| m.text.clone()),
            model: c.model.clone(),
            reasoning: c.reasoning.clone(),
            last_message: message.map(|m| m.text.clone()),
            approval: c.approval,
            settling: false,
        }
    }
    /// The bound transcript's latest agent message replaces the visible one. The screen sample
    /// is 24 rows, so the marker of any longer reply is above it: such a reply was never seen
    /// as new, and a question closing it was missed. A question asked through the provider's
    /// question tool is pending until answered, whatever the agent wrote after it.
    pub fn with_transcript(mut self, message: Option<&str>, question: bool) -> Self {
        if let Some(message) = message {
            self.answer = Some(answer_hash(message));
            if self.state == State::Idle {
                self.attention = attention(message);
            }
        }
        if question && self.state == State::Idle {
            self.attention = Attention::Question;
        }
        self
    }
    /// Codex writes its own status into the terminal title: a braille spinner while a turn
    /// runs, "Action Required" while it waits for the user. Screen markers misread both: the
    /// status line is hidden while a message streams mid-turn, and a queued question leaves
    /// "Working" on screen. A recognized approval screen keeps priority.
    pub fn with_title(mut self, title: Option<&str>, provider: process::Provider) -> Self {
        let Some(title) = title.map(str::trim_start) else {
            return self;
        };
        if provider != process::Provider::Codex || self.state == State::Approval {
            return self;
        }
        if title.starts_with(|c| ('\u{2800}'..='\u{28ff}').contains(&c)) {
            self.state = State::Working;
            self.attention = Attention::None;
        } else if title.starts_with('[') && title.contains("Action Required") {
            self.state = State::Idle;
            if self.attention == Attention::None {
                self.attention = Attention::Question;
            }
        }
        self
    }
}
fn answer_hash(text: &str) -> u64 {
    let mut h = DefaultHasher::new();
    text.split_whitespace().collect::<Vec<_>>().hash(&mut h);
    h.finish()
}
fn attention(text: &str) -> Attention {
    let text = text.to_lowercase();
    let tail = text.lines().rev().take(8).collect::<Vec<_>>().join("\n");
    if [
        "i am blocked",
        "i'm blocked",
        "blocked by",
        "blocker:",
        "cannot proceed",
        "can't proceed",
        "unable to proceed",
        "заблокирован",
        "блокер:",
        "не могу продолжить",
    ]
    .iter()
    .any(|p| tail.contains(p))
    {
        Attention::Blocked
    } else if [
        "please provide",
        "please choose",
        "please confirm",
        "please tell me",
        "waiting for your",
        "i need your",
        "уточни, пожалуйста",
        "подтверди, пожалуйста",
        "нужен твой",
        "нужно твоё",
        "жду от тебя",
        "пришли, пожалуйста",
    ]
    .iter()
    .any(|p| tail.contains(p))
        || text
            .lines()
            .rev()
            .find(|line| !line.trim().is_empty())
            .is_some_and(|line| {
                let line = line.trim();
                line.ends_with('?') && !line.starts_with(['>', '`'])
            })
    {
        Attention::Question
    } else {
        Attention::None
    }
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Progress {
    pub state: State,
    working: bool,
    baseline: Option<u64>,
    last_answer: Option<u64>,
    ready: bool,
    opened: bool,
    idle_pending: bool,
    attention: Attention,
    pub updated_at: Option<SystemTime>,
    pub requested_at: Option<SystemTime>,
    pub request: Option<String>,
    pub model: Option<String>,
    pub reasoning: Option<String>,
    observed: bool,
    last_state: Option<State>,
    pub last_message: Option<String>,
    /// The pending question from the bound transcript.
    pub question: Option<String>,
    /// The tool call awaiting its result in the bound transcript.
    pub pending_tool: Option<String>,
    /// Screen-extracted approval prompt text when a transcript has not yet recorded the pending tool.
    pub screen_approval: Option<String>,
    pub pending_tool_id: Option<String>,
    pub question_id: Option<String>,
    pub native_metadata: bool,
}
impl Progress {
    /// The agent's text for the row: its pending question while the session waits on it, the
    /// tool call or screen prompt it asks to approve, otherwise its latest message.
    pub fn text(&self) -> Option<&str> {
        let label = self.label();
        self.question
            .as_deref()
            .filter(|_| label == "Question")
            .or(self
                .pending_tool
                .as_deref()
                .or(self.screen_approval.as_deref())
                .filter(|_| label == "Approval"))
            .or(self.last_message.as_deref())
    }

    /// What the session waits on, without the latest-message fallback: the question or the
    /// tool call, and its provider ID when known. An alert uses it to tell a request that has
    /// no text yet from one that does, and one request from the next.
    pub fn waiting(&self) -> (Option<&str>, Option<&str>) {
        match self.label() {
            "Question" => (self.question.as_deref(), self.question_id.as_deref()),
            "Approval" => (
                self.pending_tool
                    .as_deref()
                    .or(self.screen_approval.as_deref()),
                self.pending_tool_id.as_deref(),
            ),
            _ => (None, None),
        }
    }
}
impl Progress {
    pub fn observe(&mut self, observation: Option<&Observation>, focused: bool) {
        let held;
        let observation = match observation {
            Some(o)
                if o.settling && o.state == State::Idle && self.working && !self.idle_pending =>
            {
                self.idle_pending = true;
                held = Observation {
                    state: State::Working,
                    attention: Attention::None,
                    ..o.clone()
                };
                Some(&held)
            }
            other => {
                if other.is_some_and(|o| o.state != State::Idle) {
                    self.idle_pending = false;
                }
                other
            }
        };
        let now = SystemTime::now();
        if let Some(o) = observation {
            if o.settling && o.state == State::Working && !self.working {
                self.request = None;
                self.requested_at = None;
            }
            if !self.native_metadata
                && self.observed
                && (self
                    .last_state
                    .is_some_and(|s| s != o.state && o.state != State::Unknown)
                    || (o.answer.is_some() && self.last_answer != o.answer)
                    || o.request
                        .as_ref()
                        .is_some_and(|r| self.request.as_ref() != Some(r)))
            {
                self.updated_at = Some(now);
            }
            if let Some(request) = &o.request
                && !self.native_metadata
            {
                if self.observed && self.request.as_ref().is_some_and(|r| r != request) {
                    self.requested_at = Some(now);
                }
                self.request = Some(request.clone());
            }
            if o.model.is_some() {
                self.model.clone_from(&o.model);
            }
            if o.reasoning.is_some() {
                self.reasoning.clone_from(&o.reasoning);
            }
            if !self.native_metadata {
                self.last_message.clone_from(&o.last_message);
            }
            self.screen_approval = if o.state == State::Approval {
                o.approval.clone()
            } else {
                None
            };
            self.last_state = Some(o.state);
            self.observed = true;
        } else {
            self.screen_approval = None;
        }
        self.state = observation.map_or(State::Unknown, |o| o.state);
        self.attention = observation.map_or(Attention::None, |o| o.attention);
        if let Some(o) = observation {
            if o.state == State::Working && !self.working {
                self.working = true;
                self.baseline = self.last_answer;
                self.ready = false;
                self.opened = false;
            } else if o.state == State::Idle && self.working {
                self.ready = o.answer.is_some() && o.answer != self.baseline;
                self.working = false;
            }
            if self.opened && o.answer.is_some() && o.answer != self.last_answer {
                self.opened = false;
            }
            if o.answer.is_some() {
                self.last_answer = o.answer;
            }
        }
        if focused && self.state == State::Idle {
            self.acknowledge();
        }
    }
    pub fn acknowledge(&mut self) {
        if self.state == State::Idle {
            self.ready = false;
            self.opened = true;
        }
    }
    pub fn label(&self) -> &'static str {
        match self.state {
            State::Working => "Working",
            State::Approval => "Approval",
            State::Unknown => "Unknown",
            State::Idle if self.attention == Attention::Blocked => "Blocked",
            State::Idle if self.attention == Attention::Question => "Question",
            State::Idle if self.ready => "New reply",
            State::Idle if self.opened => "Opened",
            State::Idle => "Untracked",
        }
    }
    pub fn explanation(&self) -> &'static str {
        match self.label() {
            "New reply" => "New response · not opened since it arrived",
            "Opened" => "Idle · pane opened · reading not confirmed",
            "Untracked" => "Idle · opening unknown",
            "Working" => "Working",
            "Approval" => "Needs approval",
            "Question" => "Idle · question or action requested from you",
            "Blocked" => "Idle · agent reported a blocker",
            _ => "Live · activity unknown",
        }
    }
}
pub struct Snapshot {
    pub sessions: Vec<(String, Option<Observation>)>,
    pub focused: Option<String>,
    pub metadata: std::collections::HashMap<String, crate::session_data::Metadata>,
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn timing_records_changes_without_treating_initial_or_failed_samples_as_events() {
        let mut p = Progress::default();
        let idle = o(State::Idle, Some(1));
        p.observe(Some(&idle), false);
        assert!(p.updated_at.is_none());
        p.observe(None, false);
        p.observe(Some(&idle), false);
        assert!(p.updated_at.is_none());
        p.observe(Some(&o(State::Working, Some(1))), false);
        let changed = p.updated_at;
        assert!(changed.is_some());
        p.observe(None, false);
        p.observe(Some(&o(State::Working, Some(1))), false);
        assert_eq!(p.updated_at, changed);
        let mut request = o(State::Working, Some(1));
        request.request = Some("First visible request".into());
        p.observe(Some(&request), false);
        assert!(p.requested_at.is_none());
        request.request = Some("A different submitted request".into());
        p.observe(Some(&request), false);
        assert!(p.requested_at.is_some());
    }
    fn o(state: State, answer: Option<u64>) -> Observation {
        Observation {
            state,
            answer,
            attention: Attention::None,
            request: None,
            model: None,
            reasoning: None,
            last_message: None,
            approval: None,
            settling: false,
        }
    }
    #[test]
    fn only_new_observed_completion_can_be_ready_and_opening_acknowledges_it() {
        let mut p = Progress::default();
        p.observe(Some(&o(State::Idle, Some(1))), false);
        assert_eq!(p.label(), "Untracked");
        p.observe(Some(&o(State::Working, Some(1))), false);
        p.observe(Some(&o(State::Idle, Some(2))), false);
        assert_eq!(p.label(), "New reply");
        p.observe(None, true);
        assert_eq!(p.label(), "Unknown");
        p.observe(Some(&o(State::Idle, Some(2))), false);
        assert_eq!(p.label(), "New reply");
        p.observe(Some(&o(State::Idle, Some(2))), true);
        assert_eq!(p.label(), "Opened");
        p.observe(Some(&o(State::Idle, Some(3))), false);
        assert_eq!(p.label(), "Untracked");
        p.observe(Some(&o(State::Idle, Some(2))), false);
        p.observe(Some(&o(State::Working, Some(2))), true);
        assert_eq!(p.label(), "Working");
        p.observe(Some(&o(State::Approval, Some(2))), false);
        assert_eq!(p.label(), "Approval");
        p.observe(Some(&o(State::Idle, Some(2))), false);
        assert_eq!(p.label(), "Untracked");
    }
    #[test]
    fn opening_initial_idle_is_recorded_and_missing_response_markers_do_not_erase_it() {
        let mut p = Progress::default();
        p.observe(Some(&o(State::Idle, Some(1))), false);
        assert_eq!(p.label(), "Untracked");
        p.acknowledge();
        assert_eq!(p.label(), "Opened");
        p.observe(Some(&o(State::Idle, None)), false);
        assert_eq!(p.label(), "Opened");
        p.observe(Some(&o(State::Idle, Some(1))), false);
        assert_eq!(p.label(), "Opened");
        let mut first_visit = Progress::default();
        first_visit.observe(Some(&o(State::Idle, Some(1))), true);
        assert_eq!(first_visit.label(), "Opened");
    }

    #[test]
    fn parser_requires_provider_state_and_an_agent_response() {
        let o = Observation::parse(
            "› task\n• New answer\n› draft\n70% context left",
            process::Provider::Codex,
        );
        assert_eq!(o.state, State::Idle);
        assert!(o.answer.is_some());
        let o = Observation::parse(
            "› task\n• Ran tests\n› draft\n70% context left",
            process::Provider::Codex,
        );
        assert!(o.answer.is_none());
        let o = Observation::parse(
            "› old task\n• Which branch?\n› new task\n• Ran tests\n› draft\n70% context left",
            process::Provider::Codex,
        );
        assert_eq!(o.attention, Attention::None);
        assert!(o.answer.is_none());
        assert_eq!(
            Observation::parse("plain output", process::Provider::Claude).state,
            State::Unknown
        );
    }
    #[test]
    fn kimi_turn_ends_on_the_second_idle_sample_and_an_error_is_a_blocker() {
        let kimi = process::Provider::Kimi;
        let screen = |body: &str| {
            format!(
                "{body}\n╭──────────────────╮\n  draft\n╰──────────────────╯\nauto K3.1 Pro thinking: high\n"
            )
        };
        let working = Observation::parse(
            &screen("● Reading the report\n  40 lines\n🌖 Working"),
            kimi,
        );
        let done = Observation::parse(
            &screen("● Reading the report\n  40 lines\nThe report is ready."),
            kimi,
        );
        let failed = Observation::parse(
            &screen(
                "● Ran a command\n  ok\n  Error: [provider.api_error] 429 You've reached your 5-hour usage limit.",
            ),
            kimi,
        );
        let mut p = Progress::default();
        p.observe(Some(&working), false);
        p.observe(Some(&done), false);
        assert_eq!(
            p.label(),
            "Working",
            "One idle sample may be a gap between steps"
        );
        p.observe(Some(&working), false);
        p.observe(Some(&done), false);
        assert_eq!(p.label(), "Working");
        p.observe(Some(&done), false);
        assert_eq!(p.label(), "New reply");

        let mut p = Progress::default();
        p.observe(Some(&working), false);
        p.observe(Some(&failed), false);
        p.observe(Some(&failed), false);
        assert_eq!(p.label(), "Blocked");
        assert_eq!(
            p.last_message.as_deref(),
            Some("Error: [provider.api_error] 429 You've reached your 5-hour usage limit.")
        );
    }

    #[test]
    fn kimi_finished_turn_keeps_its_own_request_when_the_prompt_scrolls_off() {
        let observe = |p: &mut Progress, body| {
            let screen = format!(
                "{body}\n╭──────────────────╮\n╰──────────────────╯\nauto K2.8 thinking: high"
            );
            p.observe(
                Some(&Observation::parse(&screen, process::Provider::Kimi)),
                false,
            );
        };
        let mut progress = Progress::default();
        observe(&mut progress, "❯ Review the report\n🌖 Working");
        for _ in 0..2 {
            observe(&mut progress, "● The report is ready.\n Worked for 3s");
        }
        assert_eq!(progress.label(), "New reply");
        assert_eq!(progress.request.as_deref(), Some("Review the report"));
        assert_eq!(progress.text(), Some("The report is ready."));

        observe(&mut progress, "🌖 Working");
        for _ in 0..2 {
            observe(&mut progress, "● The changes are verified.\n Worked for 8s");
        }
        assert_eq!(progress.label(), "New reply");
        assert_eq!(progress.request, None);
        assert_eq!(progress.text(), Some("The changes are verified."));
    }
    #[test]
    fn transcript_reply_counts_when_its_marker_is_above_the_sampled_rows() {
        let claude = process::Provider::Claude;
        // The tail of a long reply: no reply marker within the sampled rows.
        let working = "3. third point\n\n✻ Cooking… (esc to interrupt)\n❯\n⏵⏵ auto mode on (shift+tab to cycle)";
        let idle =
            "3. third point\n\nShould I continue?\n\n❯\n⏵⏵ auto mode on (shift+tab to cycle)";
        let mut p = Progress::default();
        p.observe(Some(&Observation::parse(working, claude)), false);
        p.observe(Some(&Observation::parse(idle, claude)), false);
        assert_eq!(p.label(), "Untracked");

        let read = |text, message| Observation::parse(text, claude).with_transcript(message, false);
        let mut p = Progress::default();
        p.observe(Some(&read(idle, Some("Old reply."))), false);
        p.observe(Some(&read(working, None)), false);
        p.observe(
            Some(&read(idle, Some("1. first\n2. second\n3. third point"))),
            false,
        );
        assert_eq!(p.label(), "New reply");
        p.observe(Some(&read(working, None)), false);
        p.observe(
            Some(&read(idle, Some("3. third point\n\nShould I continue?"))),
            false,
        );
        assert_eq!(p.label(), "Question");
        // An interrupted turn adds no reply.
        p.observe(Some(&read(working, None)), false);
        p.observe(Some(&read(idle, None)), false);
        assert_eq!(p.label(), "Untracked");
    }
    #[test]
    fn codex_title_outranks_screen_markers_that_misread_a_running_turn() {
        let codex = process::Provider::Codex;
        // The status line is hidden while a message streams mid-turn.
        let streaming = "› Task\n• Part of the answer\n\n› Ask Codex to do anything\n\n  ← for agents · ? for shortcuts";
        // A queued question leaves the running status on screen.
        let queued = "› Task\n• Now I need the drive.\n\n• Working (20m 42s • esc to interrupt)\n\n• Queued follow-up inputs\n  ? 1 question\n    ⇧← to answer\n\n› Ask Codex to do anything\n\n  ← for agents · ? for shortcuts";
        assert_eq!(
            Observation::parse(queued, codex).last_message.as_deref(),
            Some("Now I need the drive."),
            "The queue block is Codex chrome, not the agent's words"
        );
        let read = |text, title| Observation::parse(text, codex).with_title(Some(title), codex);
        assert_eq!(Observation::parse(streaming, codex).state, State::Idle);
        assert_eq!(
            read(streaming, "⠹ Task | project (codex)").state,
            State::Working
        );
        assert_eq!(read(streaming, "Task | project (codex)").state, State::Idle);

        let mut p = Progress::default();
        p.observe(Some(&read(queued, "⠹ Task | project (codex)")), false);
        p.observe(Some(&read(streaming, "⠹ Task | project (codex)")), false);
        assert_eq!(p.label(), "Working");
        p.observe(
            Some(&read(
                queued,
                "[ . ] Action Required | Task | project (codex)",
            )),
            false,
        );
        assert_eq!(p.label(), "Question");
        p.observe(Some(&read(streaming, "Task | project (codex)")), false);
        assert_eq!(p.label(), "New reply");

        let approval = "Would you like to run this command?\n  Yes, proceed";
        assert_eq!(
            read(approval, "[ ! ] Action Required | Task | project (codex)").state,
            State::Approval
        );
        let claude = process::Provider::Claude;
        let idle = "❯ Task\n⏺ Done.\n❯ draft\n? for shortcuts";
        assert_eq!(
            Observation::parse(idle, claude)
                .with_title(Some("⠹ Task (claude)"), claude)
                .state,
            State::Idle
        );
    }
    #[test]
    fn approval_shows_the_tool_call_it_approves() {
        let claude = process::Provider::Claude;
        let prompt = " Bash command\n\n   git commit -q -F -\n   Commit the fix\n\n Do you want to proceed?\n ❯ 1. Yes\n   2. No";
        let mut p = Progress {
            native_metadata: true,
            last_message: Some("Both tests pass.".into()),
            pending_tool: Some("Bash: git commit -q -F -".into()),
            ..Progress::default()
        };
        p.observe(Some(&Observation::parse(prompt, claude)), false);
        assert_eq!(p.label(), "Approval");
        assert_eq!(p.text(), Some("Bash: git commit -q -F -"));
        // Without a pending call the latest message still speaks for the session.
        p.pending_tool = None;
        assert_eq!(p.text(), Some("Both tests pass."));
    }
    #[test]
    fn pending_tool_question_is_the_text_while_the_session_waits_on_it() {
        let claude = process::Provider::Claude;
        // Taken from Claude Code's question dialog: no status line, key hints on the last row.
        let dialog = "⏺ I need one decision.\n────────\n ☐ Branch\n\n│ Which branch should I use?\n\n❯ 1. main\n     The default branch\n  2. develop\n  3. Type something.\n────────\n  4. Chat about this\n\nEnter to select · ↑/↓ to navigate · Esc to cancel";
        let working =
            "⏺ Reading.\n\n✻ Cooking… (esc to interrupt)\n❯\n⏵⏵ auto mode on (shift+tab to cycle)";
        assert_eq!(Observation::parse(dialog, claude).state, State::Idle);
        let read = |text, question| {
            Observation::parse(text, claude).with_transcript(Some("I need one decision."), question)
        };
        // A bound transcript owns the text, as it does once the engine applies a snapshot.
        let mut p = Progress {
            native_metadata: true,
            ..Progress::default()
        };
        p.observe(Some(&read(working, false)), false);
        p.observe(Some(&read(dialog, true)), false);
        p.last_message = Some("I need one decision.".into());
        p.question = Some("Which branch should I use?\n• main\n• develop".into());
        assert_eq!(p.label(), "Question");
        assert_eq!(p.text(), p.question.as_deref());
        // A question still queued while the agent works on is not what the row shows.
        p.observe(Some(&read(working, true)), false);
        assert_eq!(p.label(), "Working");
        assert_eq!(p.text(), Some("I need one decision."));
    }
    #[test]
    fn distinguishes_questions_blockers_approval_and_working_from_idle() {
        assert_eq!(
            Observation::parse(
                "❯ Task\n⏺ Please confirm the target branch.\n❯ draft\n? for shortcuts",
                process::Provider::Claude
            )
            .attention,
            Attention::Question
        );
        assert_eq!(
            Observation::parse(
                "❯ Task\n⏺ I cannot proceed without access.\n❯ draft\n? for shortcuts",
                process::Provider::Claude
            )
            .attention,
            Attention::Blocked
        );
        for (response, expected) in [
            ("Which branch should I use?", Attention::Question),
            (
                "Please provide the missing credentials.",
                Attention::Question,
            ),
            ("I am blocked by missing access.", Attention::Blocked),
            ("Не могу продолжить без доступа.", Attention::Blocked),
            ("Everything is done.", Attention::None),
            ("What caused it?\nThe bug is fixed now.", Attention::None),
        ] {
            let text = format!("› Task\n• {response}\n› draft\n70% context left");
            assert_eq!(
                Observation::parse(&text, process::Provider::Codex).attention,
                expected
            );
            let text = format!("{text}\nWorking (esc to interrupt)");
            assert_eq!(
                Observation::parse(&text, process::Provider::Codex).attention,
                Attention::None
            );
        }
        let c = Observation::parse(
            "Do you want to proceed?\n70% context left",
            process::Provider::Codex,
        );
        assert_eq!(c.state, State::Approval);
        let mut p = Progress::default();
        p.observe(Some(&o(State::Working, None)), false);
        let question = Observation {
            state: State::Idle,
            answer: Some(1),
            attention: Attention::Question,
            request: None,
            model: None,
            reasoning: None,
            last_message: None,
            approval: None,
            settling: false,
        };
        p.observe(Some(&question), false);
        assert_eq!(p.label(), "Question");
        p.observe(Some(&question), true);
        assert_eq!(p.label(), "Question");
    }
}
