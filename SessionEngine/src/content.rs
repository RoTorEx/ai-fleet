//! Parses a bounded sample of a pane's visible screen into state and conversation turns.
//! It never supplies process identity or authorizes navigation.
use crate::{model, process::Provider, session_data};

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Role {
    You,
    Agent,
    Action,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Message {
    pub role: Role,
    pub text: String,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Content {
    pub state: &'static str,
    pub messages: Vec<Message>,
    pub context: String,
    pub model: Option<String>,
    pub reasoning: Option<String>,
    /// Screen-extracted approval prompt text (redacted), used when a transcript has not yet recorded the pending tool.
    pub approval: Option<String>,
}
fn clean(line: &str) -> String {
    model::safe_text(line).trim_end().to_owned()
}

pub fn parse(text: &str, provider: Provider) -> Content {
    // Discovery/Jump support does not imply a verified terminal-state grammar.
    if provider == Provider::Kimi {
        return Content {
            state: kimi_state(text),
            ..Content::default()
        };
    }
    if provider == Provider::Antigravity {
        return antigravity(text);
    }
    if provider == Provider::Qwen {
        return qwen(text);
    }
    if !matches!(provider, Provider::Codex | Provider::Claude) {
        return Content {
            state: "Live · activity unknown",
            context: text.chars().take(8192).collect(),
            ..Content::default()
        };
    }
    let lines: Vec<_> = text.lines().map(clean).collect();
    let tail = lines
        .iter()
        .rev()
        .take(24)
        .cloned()
        .collect::<Vec<_>>()
        .join("\n");
    // Claude Code's selection dialog, such as a question with options, replaces the status line
    // and the prompt, so its key hints are the last row.
    let choosing = provider == Provider::Claude
        && lines
            .iter()
            .rev()
            .find(|line| !line.trim().is_empty())
            .is_some_and(|line| line.contains("Enter to select") && line.contains("Esc to cancel"));
    let state = if tail.contains("Would you like to run")
        || tail.contains("Do you trust")
        || tail.contains("Do you want to proceed")
        || tail.contains("Yes, proceed")
    {
        "Needs approval"
    } else if choosing {
        "Waiting for input"
    } else if tail.contains("esc to interrupt") || tail.contains("ctrl+c to interrupt") {
        "Working"
    } else if tail.contains("context left")
        || tail.contains("? for shortcuts")
        || tail.contains("bypass permissions")
        // Claude Code replaces the shortcuts hint with its permission-mode line.
        || tail.contains("shift+tab to cycle")
    {
        "Waiting for input"
    } else {
        "Live · activity unknown"
    };
    let mut messages = Vec::new();
    let mut current: Option<Message> = None;
    for line in &lines {
        let trimmed = line.trim_start();
        // Status/footer and the current input/draft are not conversation turns.
        if trimmed.contains("esc to interrupt")
            || trimmed.contains("context left")
            || trimmed.starts_with("tab to queue")
            || trimmed.contains("? for shortcuts")
        {
            continue;
        }
        // Codex lists what waits for the user under its status line: "Queued follow-up inputs",
        // a count and a key hint. The block is chrome, not something the agent said.
        if provider == Provider::Codex
            && trimmed
                .strip_prefix('•')
                .is_some_and(|rest| rest.trim() == "Queued follow-up inputs")
        {
            if let Some(previous) = current.take() {
                push(&mut messages, previous);
            }
            continue;
        }
        let marker = match provider {
            Provider::Codex if trimmed.starts_with('›') => {
                Some((Role::You, trimmed.trim_start_matches('›').trim()))
            }
            Provider::Claude if trimmed.starts_with('❯') || trimmed.starts_with('>') => {
                Some((Role::You, trimmed.trim_start_matches(['❯', '>']).trim()))
            }
            Provider::Codex if trimmed.starts_with('•') => {
                let text = trimmed.trim_start_matches('•').trim();
                let action = [
                    "Ran ",
                    "Running ",
                    "Read ",
                    "Edited ",
                    "Updated ",
                    "Searched ",
                    "Explored ",
                ]
                .iter()
                .any(|p| text.starts_with(p));
                Some((if action { Role::Action } else { Role::Agent }, text))
            }
            Provider::Claude if trimmed.starts_with('⏺') => {
                let body = trimmed.trim_start_matches('⏺').trim();
                let action = [
                    "Read(", "Bash(", "Write(", "Edit(", "Update(", "Grep(", "Glob(",
                ]
                .iter()
                .any(|prefix| body.starts_with(prefix));
                Some((if action { Role::Action } else { Role::Agent }, body))
            }
            _ => None,
        };
        if let Some((role, body)) = marker {
            if let Some(previous) = current.take() {
                push(&mut messages, previous);
            }
            current = Some(Message {
                role,
                text: body.to_owned(),
            });
        } else if let Some(message) = current.as_mut()
            && message.text.len() < 8192
        {
            message.text.push('\n');
            message.text.push_str(trimmed);
        }
    }
    // An unanswered bottom prompt can be an unsubmitted draft/queued message.
    // Do not label it as a request that the agent has already received.
    if let Some(last) = current
        && last.role != Role::You
    {
        push(&mut messages, last);
    }
    if messages.len() > 32 {
        messages.drain(..messages.len() - 32);
    }
    let context = if messages.is_empty() {
        lines
            .iter()
            .rev()
            .take(32)
            .rev()
            .cloned()
            .collect::<Vec<_>>()
            .join("\n")
    } else {
        String::new()
    };
    let approval = (state == "Needs approval" && provider == Provider::Codex)
        .then(|| extract_prompt_approval(&lines))
        .flatten();
    Content {
        state,
        messages,
        context,
        model: metadata(text, "model"),
        reasoning: metadata(text, "reasoning").or_else(|| metadata(text, "effort")),
        approval,
    }
}
/// What a Kimi Code screen shows, including dialogue with visible speaker markers.
#[derive(Default)]
pub struct Kimi {
    pub state: &'static str,
    /// Response rows above the status row; empty unless the state is known.
    pub screen: String,
    pub error: Option<String>,
    pub request: Option<String>,
    pub reply: Option<String>,
    pub approval: Option<String>,
}
fn kimi_state(text: &str) -> &'static str {
    kimi(text).state
}
/// Kimi Code's editor and status chrome are distinct from response text and thinking configuration.
pub fn kimi(text: &str) -> Kimi {
    let state = |state| Kimi {
        state,
        ..Kimi::default()
    };
    let rows: Vec<_> = text
        .lines()
        .rev()
        .take(24)
        .collect::<Vec<_>>()
        .into_iter()
        .rev()
        .collect();
    let lines: Vec<_> = rows.iter().map(|line| line.trim()).collect();
    let choice = |line: &str| {
        let line = line.trim_start_matches(['❯', '●', '○', ' ']);
        let line =
            line.trim_start_matches(|c: char| c.is_ascii_digit() || matches!(c, '.' | ')' | ' '));
        matches!(
            line,
            "Approve once" | "Approve for this session" | "Reject" | "Reject with feedback"
        )
    };
    if lines.iter().filter(|line| choice(line)).count() >= 2 {
        let first_choice = lines.iter().position(|line| choice(line)).unwrap_or(0);
        let approval = extract_lines_above(&lines[..first_choice]);
        return Kimi {
            state: "Needs approval",
            approval,
            ..Kimi::default()
        };
    }
    let border = |line: &&str| {
        line.chars().count() >= 8
            && line
                .chars()
                .all(|c| matches!(c, '─' | '━' | '╭' | '╮' | '╰' | '╯' | '┌' | '┐' | '└' | '┘'))
    };
    let borders: Vec<_> = lines
        .iter()
        .enumerate()
        .filter(|(_, line)| border(line))
        .map(|(index, _)| index)
        .collect();
    let Some(&bottom) = borders.last() else {
        return state("Live · activity unknown");
    };
    let Some(&top) = borders.iter().rev().nth(1) else {
        return state("Live · activity unknown");
    };
    // Require the actual editor frame and the model/mode footer below it.
    // A prose quote or a model's configured thinking effort is not live work.
    let chrome = bottom - top <= 8
        && lines[bottom + 1..].iter().any(|line| {
            line.contains(" thinking")
                || line
                    .split_whitespace()
                    .next()
                    .is_some_and(|s| matches!(s, "auto" | "yolo" | "plan" | "swarm" | "tower"))
        });
    if !chrome {
        return state("Live · activity unknown");
    }
    let active = lines[..top].iter().any(|line| {
        let mut chars = line.chars();
        let Some(first) = chars.next() else {
            return false;
        };
        let tail = chars.as_str().trim_start_matches('\u{fe0f}');
        let separated = tail.is_empty() || tail.starts_with(char::is_whitespace);
        if !separated {
            return false;
        }
        if "🌑🌒🌓🌔🌕🌖🌗🌘".contains(first) {
            return true;
        }
        "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏".contains(first)
            && (tail.trim_start().starts_with("thinking...")
                || tail.trim_start().starts_with("working..."))
    });
    // The working marker sits on the row above the Todo block, or above the editor without one.
    let separator = borders
        .iter()
        .rev()
        .nth(2)
        .copied()
        .filter(|&i| i + 1 == top || lines.get(i + 1).is_some_and(|line| *line == "Todo"));
    let end = separator.unwrap_or(top);
    let reply = &lines[..end];
    let gutter = &rows[top][..rows[top].len() - rows[top].trim_start().len()];
    // Without a visible separator, rows of bullets alone may be the tail of a tall Todo list with
    // the marker row scrolled off. Then nothing proves the turn is over.
    let marker_row_visible = match separator {
        Some(row) => row > 0,
        None => reply
            .iter()
            .any(|line| !line.is_empty() && !line.starts_with(['●', '○', '✓'])),
    };
    if active {
        return Kimi {
            request: kimi_dialogue(&rows[..end], gutter, false).0,
            ..state("Working")
        };
    }
    if !marker_row_visible {
        return state("Live · activity unknown");
    }
    let shown: Vec<_> = reply.iter().filter(|line| !line.is_empty()).collect();
    let (request, reply) = kimi_dialogue(&rows[..end], gutter, true);
    Kimi {
        state: "Waiting for input",
        screen: shown
            .iter()
            .map(|line| **line)
            .collect::<Vec<_>>()
            .join("\n"),
        error: shown
            .iter()
            .rev()
            .take(6)
            .find(|line| line.starts_with("Error: ["))
            .map(|line| (**line).to_owned()),
        request,
        reply,
        approval: None,
    }
}

fn kimi_dialogue(rows: &[&str], gutter: &str, idle: bool) -> (Option<String>, Option<String>) {
    // The renderer puts speakers on the editor gutter and indents wrapped lines by two spaces.
    // A response can outlast the visible prompt, so its preview is useful on its own.
    let prompt = rows.iter().rposition(|row| {
        row.strip_prefix(gutter)
            .is_some_and(|row| row.starts_with("❯ "))
    });
    let request = prompt.and_then(|index| kimi_message(&rows[index..], gutter, "❯ "));
    let reply = idle
        .then(|| {
            let rows = &rows[prompt.map_or(0, |i| i + 1)..];
            let index = rows.iter().rposition(|row| {
                row.strip_prefix(gutter)
                    .is_some_and(|row| row.starts_with("● "))
            })?;
            kimi_message(&rows[index..], gutter, "● ")
        })
        .flatten();
    (request, reply)
}

fn kimi_message(rows: &[&str], gutter: &str, marker: &str) -> Option<String> {
    let first = rows
        .first()?
        .strip_prefix(gutter)?
        .strip_prefix(marker)?
        .trim();
    if marker == "● "
        && [
            "Ran a command",
            "Running a command",
            "Used ",
            "Using ",
            "Truncated ",
            "Read TodoList",
            "Collected your answers",
            "Waiting for your input",
        ]
        .iter()
        .any(|prefix| first.starts_with(prefix))
    {
        return None;
    }
    let mut text = model::safe_text(first);
    for row in &rows[1..] {
        if row.trim().is_empty() {
            continue;
        }
        let Some(line) = row
            .strip_prefix(gutter)
            .and_then(|line| line.strip_prefix("  "))
        else {
            break;
        };
        let line = line.trim();
        if line.starts_with(['⎿', '│', '├', '└']) || line.starts_with("Error: [") {
            return None;
        }
        if !text.is_empty() {
            text.push('\n');
        }
        text.push_str(&model::safe_text(line));
    }
    (!text.is_empty()).then_some(text)
}

/// Antigravity CLI 1.5.x keeps a status bar on the last row: "? for shortcuts" while the prompt
/// waits, "esc to cancel" while a turn runs or a dialog is open. A permission dialog opens with
/// "Requesting permission for:" or "Allow access to this file?"; a question dialog ends with its
/// "enter Select · esc Skip" hints on the row above the bar.
fn antigravity(text: &str) -> Content {
    let lines: Vec<_> = text
        .lines()
        .map(clean)
        .filter(|line| !line.trim().is_empty())
        .collect();
    let tail_start = lines.len().saturating_sub(24);
    let tail = &lines[tail_start..];
    let last = tail.last().map(|s| s.trim());
    let second_last = tail
        .len()
        .checked_sub(2)
        .and_then(|i| tail.get(i))
        .map(|s| s.trim())
        .unwrap_or("");
    let permission_idx = tail.iter().rposition(|row| {
        let t = row.trim();
        t.starts_with("Requesting permission for:") || t.starts_with("Allow access to this file?")
    });
    let state = match last {
        Some(bar) if bar.starts_with("? for shortcuts") => "Waiting for input",
        Some(bar) if bar.starts_with("esc to cancel") => {
            if permission_idx.is_some() {
                "Needs approval"
            } else if second_last.contains("enter Select") && second_last.contains("esc Skip") {
                "Waiting for input"
            } else {
                "Working"
            }
        }
        _ if permission_idx.is_some() => "Needs approval",
        _ => "Live · activity unknown",
    };
    let approval = if state == "Needs approval" {
        permission_idx.and_then(|idx| extract_antigravity_approval(&tail[idx..]))
    } else {
        None
    };
    Content {
        state,
        approval,
        ..Content::default()
    }
}

/// Qwen Code TUI status bar and dialog parser.
fn qwen(text: &str) -> Content {
    let lines: Vec<_> = text.lines().map(clean).collect();
    let tail_start = lines.len().saturating_sub(24);
    let tail = &lines[tail_start..];
    let trimmed: Vec<_> = tail.iter().map(|s| s.trim()).collect();
    let joined = trimmed.join("\n");
    let is_approval = trimmed.iter().any(|line| {
        line.contains("Yes, allow once")
            || line.contains("Allow execution of:")
            || line.contains("Apply this change?")
            || line.contains("Launch this agent?")
            || line.contains("Approval options")
            || line.contains("Allow All Edits")
            || line.contains("Always allow in this project")
            || line.contains("Do you want to proceed")
    });
    let state = if is_approval {
        "Needs approval"
    } else if joined.contains("Enter to select") {
        "Waiting for input"
    } else if joined.contains("esc to cancel") || joined.contains("Press Esc again to stop") {
        "Working"
    } else if joined.contains("% context used")
        || joined.contains("? for shortcuts")
        || joined.contains("Type your message")
        || joined.contains("Type a message")
        || joined.contains("auto-accept edits")
        || joined.contains("Ask permissions")
        || joined.contains("plan mode")
        || joined.contains("YOLO mode")
        || joined.contains("shift+tab")
    {
        "Waiting for input"
    } else {
        "Live · activity unknown"
    };
    let approval = if state == "Needs approval" {
        extract_qwen_approval(&trimmed)
    } else {
        None
    };
    Content {
        state,
        approval,
        ..Content::default()
    }
}

fn is_box_border(line: &str) -> bool {
    let trimmed = line.trim();
    !trimmed.is_empty()
        && trimmed.chars().all(|c| {
            matches!(
                c,
                '─' | '━'
                    | '═'
                    | '╭'
                    | '╮'
                    | '╰'
                    | '╯'
                    | '┌'
                    | '┐'
                    | '└'
                    | '┘'
                    | '│'
                    | '┃'
                    | ' '
            )
        })
}

fn is_option_or_footer(line: &str) -> bool {
    let t = line.trim();
    if t.is_empty() || is_box_border(t) {
        return true;
    }
    let stripped = t.trim_start_matches(['>', '❯', '›', '●', '○', '▸', '•', ' ']);
    let after_num = stripped
        .trim_start_matches(|c: char| c.is_ascii_digit())
        .trim_start_matches(['.', ')', ' ']);
    let lower = after_num.to_lowercase();
    t.starts_with("esc to ")
        || t.starts_with("? for shortcuts")
        || t.contains("↑/↓")
        || t.contains("enter Select")
        || t.contains("Enter to select")
        || t.contains("Esc to cancel")
        || t.contains("Press enter")
        || lower.starts_with("yes,")
        || lower == "yes"
        || lower == "no"
        || lower == "allow"
        || lower == "allow once"
        || lower.starts_with("allow for ")
        || lower.starts_with("allow all")
        || lower.starts_with("always allow")
        || lower.starts_with("approve ")
        || lower.starts_with("deny")
        || lower.starts_with("reject")
        || lower.starts_with("cancel")
        || lower.starts_with("no, ")
}

fn extract_antigravity_approval(rows: &[String]) -> Option<String> {
    let mut collected = Vec::new();
    for (idx, row) in rows.iter().enumerate() {
        let t = row.trim().trim_matches(['│', '┃', ' ']);
        if idx == 0 {
            if let Some(rest) = t.strip_prefix("Requesting permission for:") {
                let rest = rest.trim();
                if !rest.is_empty() {
                    collected.push(rest.to_owned());
                }
            } else if !t.is_empty() {
                collected.push(t.to_owned());
            }
            continue;
        }
        if is_option_or_footer(t) {
            if !collected.is_empty() {
                break;
            }
            continue;
        }
        collected.push(t.to_owned());
        if collected.len() >= 4 {
            break;
        }
    }
    let joined = session_data::redact_preview(&collected.join("\n"));
    (!joined.is_empty()).then_some(joined)
}

fn extract_qwen_approval(lines: &[&str]) -> Option<String> {
    if let Some(idx) = lines.iter().rposition(|l| {
        l.contains("Allow execution of:")
            || l.contains("Apply this change?")
            || l.contains("Launch this agent?")
            || l.contains("Do you want to proceed")
    }) {
        let mut collected = Vec::new();
        for row in &lines[idx..] {
            let t = row.trim().trim_matches(['│', '┃', ' ']);
            if !collected.is_empty() && is_option_or_footer(t) {
                break;
            }
            if !t.is_empty() && !is_box_border(t) {
                collected.push(t.to_owned());
                if collected.len() >= 4 {
                    break;
                }
            }
        }
        let joined = session_data::redact_preview(&collected.join("\n"));
        if !joined.is_empty() {
            return Some(joined);
        }
    }
    let choice_idx = lines
        .iter()
        .position(|l| l.contains("Yes, allow once") || l.contains("Allow All Edits"))
        .unwrap_or(lines.len());
    extract_lines_above(&lines[..choice_idx])
}

fn extract_prompt_approval(lines: &[String]) -> Option<String> {
    let tail_start = lines.len().saturating_sub(24);
    let tail = &lines[tail_start..];
    let idx = tail.iter().rposition(|line| {
        line.contains("Would you like to run")
            || line.contains("Do you trust")
            || line.contains("Do you want to proceed")
    })?;
    let mut collected = Vec::new();
    for row in &tail[idx..] {
        let t = row.trim().trim_matches(['│', '┃', ' ']);
        if !collected.is_empty() && is_option_or_footer(t) {
            break;
        }
        if !t.is_empty() && !is_box_border(t) {
            collected.push(t.to_owned());
            if collected.len() >= 4 {
                break;
            }
        }
    }
    let joined = session_data::redact_preview(&collected.join("\n"));
    (!joined.is_empty()).then_some(joined)
}

fn extract_lines_above(lines: &[&str]) -> Option<String> {
    let mut collected = Vec::new();
    for row in lines.iter().rev() {
        let t = row.trim().trim_matches(['│', '┃', ' ']);
        if t.is_empty() || is_box_border(t) {
            if !collected.is_empty() {
                break;
            }
            continue;
        }
        if is_option_or_footer(t) {
            continue;
        }
        collected.push(t.to_owned());
        if collected.len() >= 4 {
            break;
        }
    }
    collected.reverse();
    let joined = session_data::redact_preview(&collected.join("\n"));
    (!joined.is_empty()).then_some(joined)
}

fn metadata(text: &str, label: &str) -> Option<String> {
    text.lines().find_map(|line| {
        let line = line.trim().trim_matches(['│', ' ']);
        let (key, value) = line.split_once(':')?;
        (key.trim().eq_ignore_ascii_case(label) && !value.trim().is_empty())
            .then(|| value.trim().to_owned())
    })
}

fn push(messages: &mut Vec<Message>, mut message: Message) {
    message.text = message.text.trim().chars().take(8192).collect();
    if !message.text.is_empty() {
        messages.push(message);
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn kimi_uses_its_own_active_chrome_and_does_not_confuse_thinking_configuration() {
        let screen = |body: &str| {
            format!(
                "{body}\n╭──────────────────╮\n  draft\n╰──────────────────╯\nauto K2.8 Preview thinking: high\n"
            )
        };
        for spinner in ["🌑", "🌒", "🌘", "⠋ thinking...", "⠹ working..."] {
            assert_eq!(parse(&screen(spinner), Provider::Kimi).state, "Working");
        }
        assert_eq!(
            parse(&screen("✓ Finished"), Provider::Kimi).state,
            "Live · activity unknown"
        );
        assert_eq!(
            parse(&screen("quoted 🌑 work\n> ⠋ thinking..."), Provider::Kimi).state,
            "Waiting for input",
            "A quoted marker is not live work, and the marker row is in sight"
        );
        assert_eq!(
            parse("🌑\nno editor", Provider::Kimi).state,
            "Live · activity unknown"
        );
        assert_eq!(
            parse("unrecognized output", Provider::Kimi).state,
            "Live · activity unknown"
        );
        assert_eq!(
            parse(
                &screen("🌑\n❯ Approve once\n  Approve for this session\n  Reject"),
                Provider::Kimi
            )
            .state,
            "Needs approval"
        );
        // Taken from a session that stopped on its usage limit, Todo block above the editor.
        let stopped = kimi(&screen(
            "● Ran a command\n  ALL_CHECKS_PASSED\n  Error: [provider.api_error] 429 You've reached your 5-hour usage limit.\n  If this persists, run `/export-debug-zip`.\n\n──────────────────\n  Todo\n  ● Check the patches\n  ○ Prepare the package",
        ));
        assert_eq!(stopped.state, "Waiting for input");
        assert!(
            stopped.screen.ends_with("run `/export-debug-zip`."),
            "The Todo block is not response text"
        );
        assert_eq!(
            stopped.error.as_deref(),
            Some("Error: [provider.api_error] 429 You've reached your 5-hour usage limit.")
        );
        assert_eq!(
            kimi(&screen(
                "● Check the patches\n○ Prepare the package\n✓ Read the report"
            ))
            .state,
            "Live · activity unknown",
            "Todo items alone may hide the marker row above the sample"
        );
        assert_eq!(
            kimi(&screen(
                "🌖 Working\n──────────────────\n  Todo\n  ● Check the patches"
            ))
            .state,
            "Working"
        );
        let content = parse(&screen("🌑"), Provider::Kimi);
        assert!(
            content.messages.is_empty(),
            "State evidence cannot invent a transcript"
        );
    }

    #[test]
    fn kimi_dialogue_uses_speaker_rows_without_tool_output_or_editor_drafts() {
        let screen = |body| {
            format!(
                "{body}\n ╭──────────────────╮\n │ ❯ draft          │\n ╰──────────────────╯\n auto K2.8 thinking: high"
            )
        };
        let done = kimi(&screen(
            " ❯ Review the\n   report\n ● Ran a command · $ inspect\n   └ sample tool output\n ● The report is ready.\n   The checks passed.\n  Worked for 3s",
        ));
        assert_eq!(done.request.as_deref(), Some("Review the\nreport"));
        assert_eq!(
            done.reply.as_deref(),
            Some("The report is ready.\nThe checks passed.")
        );
        let tool_only = kimi(&screen(
            " ❯ Review the report\n ● Used ReadFile\n   RENDERED TOOL OUTPUT",
        ));
        assert!(tool_only.reply.is_none());
        let clipped = kimi(&screen(
            "   tail of earlier output\n ● A visible answer.\n  Worked for 3s",
        ));
        assert!(clipped.request.is_none());
        assert_eq!(clipped.reply.as_deref(), Some("A visible answer."));
        let working = kimi(&screen(" ❯ New task\n ● Still streaming\n 🌖 Working"));
        assert_eq!(working.request.as_deref(), Some("New task"));
        assert!(working.reply.is_none());
    }

    #[test]
    fn new_provider_screens_cannot_borrow_codex_or_claude_activity() {
        for provider in [Provider::Kimi, Provider::Qwen, Provider::Grok] {
            let content = parse(
                "• old quoted answer\ncontext left\nesc to interrupt",
                provider,
            );
            assert_eq!(content.state, "Live · activity unknown");
            assert!(content.messages.is_empty());
        }
    }
    #[test]
    fn reads_visible_turns_actions_and_status_without_treating_draft_as_request() {
        let c = parse(
            "› Fix this\n  please\n• Ran cargo test\n  all passed\n• Fixed it\n• Working (1s • esc to interrupt)\n› unsent draft\n69% context left",
            Provider::Codex,
        );
        assert_eq!(c.state, "Working");
        assert_eq!(c.messages.len(), 3);
        assert_eq!(c.messages[0].text, "Fix this\nplease");
        assert_eq!(c.messages[1].role, Role::Action);
        assert_eq!(c.messages[2].text, "Fixed it");
    }
    #[test]
    fn antigravity_state_comes_from_its_status_bar_and_dialogs() {
        // Rows taken from Antigravity CLI 1.5.15; box-drawing and separator glyphs left out.
        let bar = |hint: &str| format!("{hint}                 auto · Gemini 3.8 Flash · high");
        let screen = |body: &str, hint: &str| format!("{body}\n> \n\n{}\n", bar(hint));
        let state = |text: String| parse(&text, Provider::Antigravity).state;
        assert_eq!(
            state(screen("  The command completed.", "? for shortcuts")),
            "Waiting for input"
        );
        assert_eq!(
            state(screen("> Run it\n  Generating...", "esc to cancel")),
            "Working"
        );
        let permission = "Command\nRequesting permission for:\n   sleep 6 && echo ok\n\nRun this command?\n> 1. Yes, run command\n  4. No, cancel\n  ↑/↓ Navigate · tab Amend · ctrl+g edit/expand command";
        let approval_content = parse(
            &format!("{permission}\n{}", bar("esc to cancel")),
            Provider::Antigravity,
        );
        assert_eq!(approval_content.state, "Needs approval");
        assert_eq!(
            approval_content.approval.as_deref(),
            Some("sleep 6 && echo ok\nRun this command?")
        );
        let question = "Question\nQuestion 1/1: How would you like to proceed?\n> 1. Continue\n  2. Explore\n  3. Write-in...\n  ↑/↓ Navigate · enter Select · esc Skip";
        assert_eq!(
            state(format!("{question}\n{}", bar("esc to cancel"))),
            "Waiting for input"
        );
        // A quoted hint is not the status bar, and a draft can hide the bar's hint.
        assert_eq!(
            state(screen(
                "  Press esc to cancel\n? for shortcuts",
                "draft text"
            )),
            "Live · activity unknown"
        );
        assert!(
            parse("x\n? for shortcuts", Provider::Antigravity)
                .messages
                .is_empty()
        );
    }
    #[test]
    fn claude_selection_dialog_waits_for_input_only_as_the_last_row() {
        let dialog = "⏺ Done so far.\n────\n ☐ Branch\n│ Which branch?\n❯ 1. main\n  2. develop\n────\n\nEnter to select · ↑/↓ to navigate · Esc to cancel\n";
        assert_eq!(parse(dialog, Provider::Claude).state, "Waiting for input");
        assert_eq!(
            parse(dialog, Provider::Codex).state,
            "Live · activity unknown"
        );
        let quoted =
            "⏺ The dialog says: Enter to select · Esc to cancel\n\n✻ Cooking… (esc to interrupt)";
        assert_eq!(parse(quoted, Provider::Claude).state, "Working");
    }
    #[test]
    fn approval_has_priority_and_unrecognized_screens_remain_unknown() {
        assert_eq!(
            parse(
                "Do you trust this folder?\n? for shortcuts",
                Provider::Claude
            )
            .state,
            "Needs approval"
        );
        let c = parse("unrecognized output", Provider::Claude);
        assert_eq!(c.state, "Live · activity unknown");
        assert_eq!(c.context, "unrecognized output");
    }
    #[test]
    fn claude_permission_mode_footer_is_idle_until_work_is_in_progress() {
        let screen = |footer: &str| {
            format!("❯ Task\n⏺ Done.\n❯ \n──────\n  user@host:repo [Model]\n  {footer}")
        };
        let idle = parse(
            &screen("⏵⏵ auto mode on (shift+tab to cycle)"),
            Provider::Claude,
        );
        assert_eq!(idle.state, "Waiting for input");
        assert_eq!(idle.messages.last().unwrap().text, "Done.");
        assert_eq!(
            parse(
                &screen("⏵⏵ auto mode on (shift+tab to cycle) · esc to interrupt"),
                Provider::Claude
            )
            .state,
            "Working"
        );
    }
    #[test]
    fn qwen_screen_parser_detects_working_idle_and_approval_with_command() {
        let idle = "● Done.\n╭──────────────────────╮\n│ Type a message       │\n╰──────────────────────╯\n12.5% context used · auto-accept edits";
        assert_eq!(parse(idle, Provider::Qwen).state, "Waiting for input");

        let working = "⠙ Thinking… (esc to cancel · 8s)";
        assert_eq!(parse(working, Provider::Qwen).state, "Working");

        let approval = "Allow execution of: 'run_shell_command'?\n  git status --short\n❯ 1. Yes, allow once\n  2. Always allow in this project\n  3. Reject";
        let parsed = parse(approval, Provider::Qwen);
        assert_eq!(parsed.state, "Needs approval");
        assert_eq!(
            parsed.approval.as_deref(),
            Some("Allow execution of: run_shell_command?\ngit status --short")
        );
    }
    #[test]
    fn kimi_approval_extracts_command_above_choices() {
        let screen = "╭────────────────────╮\n│ Run: npm test      │\n╰────────────────────╯\n❯ 1. Approve once\n  2. Approve for this session\n  3. Reject";
        let parsed = kimi(screen);
        assert_eq!(parsed.state, "Needs approval");
        assert_eq!(parsed.approval.as_deref(), Some("Run: npm test"));
    }
}
