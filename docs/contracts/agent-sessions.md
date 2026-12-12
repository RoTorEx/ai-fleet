# Agent session data contract

Fleet owns this additive protocol-1 extension and the Swift AgentSessionContract.
It prepares data for a future UI; it specifies no layout, labels, colors, icons,
animations or grouping controls. Existing wire fields and consumers remain valid.
Row dataVersion is 1. New fields are optional on decode so older engines remain
readable. Unknown raw states map to unknown rather than implying completion.

## Identity and evidence

Session id identifies PID plus process start, not a conversation or account.
`pid` is the local PID; `processStarted` is the engine's integer microseconds
since Unix epoch and must not be rounded for identity comparison. `project` is the
project grouping path; optional `cwd` is the observed working directory. Neither
path nor title establishes account, parent/child agent relationships or transcript
ownership. `originalTitle` retains the safe original terminal title. No display
cleanup is applied to the source and no account is borrowed from global login.

Exact pane linkage and process identity are checked before metadata collection
and process identity is checked again after it. A metadata refresh can update
message and request fields independently of a screen read. Codex metadata requires a unique
writable primary JSONL transcript beneath the canonical session root; helper logs
cannot replace it. Large session headers are bounded at 1 MiB, matching the tail
read bound, so pathological files become unknown rather than unbounded work.
Codex binds open files by their device and inode. Cached transcript metadata
requires the same file version, provider and conversation identifier.
Unsupported, ambiguous or missing data stays absent; newest file, mtime and cwd
are never transcript selection rules. Claude retains its process-binding and
sidechain exclusion contract.

Codex 0.171 keeps every transcript open in one shared app-server process and
records no client PID, so the interactive PID holds no transcript. For such a
session the one exception to "a title establishes nothing" applies: a primary
transcript that a Codex process holds open for writing is bound to the pane
whose freshly read title carries its conversation name, taken from Codex's own
`session_index.jsonl`. The name must match a whole part of the title between
` | `, be carried by exactly one live transcript and be shown by exactly one
Codex pane; the folder part is never a name. A session without a name, with a
name shared by two live conversations, or with a title Codex shortened stays
unbound. A transcript held by the session's own PID still takes precedence.

Antigravity CLI holds `presence/<conversation>.lock` under
`~/.gemini/antigravity-cli` or the current Fleet profile's `antigravity-cli`
directory open for writing while it shows that conversation.
That lock, held by the session's own PID, binds
`brain/<conversation>/.system_generated/logs/transcript.jsonl`, where the CLI
appends each finished step as it happens. Two locks under one PID bind nothing.
The SQLite store beside them lags by up to half a minute and is not read.

Kimi dialogue uses the visible speaker markers of its verified pane. The
request may carry across samples within the observed turn. A preview from the
pane supplies no provider message timestamps.

A question asked through the provider's question tool (`request_user_input` and
`request_user_input_async` in Codex, `AskUserQuestion` in Claude, `ask_question`
in Antigravity, pending until the next transcript record) is read from
the bound transcript as its question text and options. It is pending until its
result arrives or the user sends a new message; the asynchronous Codex tool
returns `{"accepted":true}` at once, which is not an answer. A pending question
makes an idle session `question`, and `answer` then carries the question instead
of the latest agent message.
For Claude, the latest `tool_use` without its `tool_result` is the pending tool
call; while the session is `approval`, `answer` carries it as one line (`Bash:
<command>`, `Edit: <file name>`, `WebFetch: <url>`, or the tool name) instead of
the latest agent message. A new request clears it. A Claude `user` record is a
request only without `toolUseResult`, `isMeta` or `isCompactSummary`, and with no
`origin.kind` or `origin.kind` `human`. A Bash command is shown with likely
secrets replaced by `•••`, judged per shell argument; an unparsable command shows
only `Bash`. A WebFetch address drops user info, query and fragment.

Each row also carries `waitingText` and `waitingID`: the pending question (while
`question`) or tool call (while `approval`) without the latest-message fallback,
and its provider call ID. Both are null in other states or when the transcript
has not recorded the request yet. Alerts use them to wait for a request's text
and to tell one request from the next.

A `jump` request may set `"background": true` (notification clicks). The pane then
counts as selected once it is current in its own window, and the app fronts that
window itself. Without it (panel clicks) the pane must also be in iTerm2's current
window.

## States

The typed states are working, idle, ready, question, approval, error, unknown,
stale and unlinked. The actual engine labels New reply, Opened, Untracked and
Blocked normalize to ready, idle, idle and error. Ready means an observed new
completed response not yet opened. Opening is not proof of reading. Terminal
activity and blockers are heuristic evidence; stateSource explicitly says so.

Stale scan/connection state takes precedence over an old activity state; an
unlinked pane cannot expose live work timing. The current service supplies this
freshness context through `contracts`, alongside the legacy raw sessions. Stopping
observation disables live work timing without deleting the retained snapshot.

An optional `activityState` carries the engine label from a fresh activity
sample before focus acknowledges a completed response. `activityObservedAt`
retains the last successful screen sample time. A metadata refresh leaves that
time unchanged. Inventory replies and
rows outside the latest activity batch omit it. Session alerts consume this
field and the timestamp of that pane's sample. A sample from one pane cannot
advance another pane's alert baseline. A pending question or approval waiting
for its text can only fire on another fresh sample from the linked session.
Losing the link or a gap longer than 15 seconds discards the pending alert.
The displayed row continues using the normal state.

## Independent clocks

All optional wall-clock fields use Unix epoch seconds, except processStarted.
`observedAt` is successful inventory or snapshot collection time.
`activityObservedAt` is the row's last activity sample, which can be older
during cached inventory polls or while other panes are sampled.
Neither is a message timestamp. Legacy updatedAt remains a change observation.

`lastMessageAt` comes only from bound provider message records (user or assistant).
`requestedAt` is the provider's latest recorded user request. Neither is inferred
from process age or file mtime. Loss of binding clears previous provider times.

`workStartedAt` and `workTimeSource` form one timing observation. Precedence is
validated terminal elapsed time, bound provider request time, then continuous
observed working time. The last is a lower-bound observation, not actual turn age.
Polling and intermediate messages do not reset it. Leaving Working, scan failure
or engine restart resets that observation. Future/invalid timestamps are rejected
by the typed Swift contract. Duration is unavailable while stale, idle or unlinked.

## Verification boundary

Rust tests cover current Codex response items, large headers, helper ambiguity,
explicit terminal durations, binding loss and stable observed timing. Swift tests
cover real engine labels, typed identity, independent timestamps, invalid dates
and stale/unlinked timing. Existing pipe, request-generation, Jump and layout
regressions run through make check. Actual terminal/provider-version acceptance
remains part of the combined user review after design, not proof from fixtures.
