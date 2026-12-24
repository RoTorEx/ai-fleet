# Agents

## Workflow

The configured global shortcut opens AI Fleet. The menu has three tabs under
the header: Providers, Agents (grouped by collapsible location) and Processes.
Tabs split the full width and look like bookmarks: the active tab and its page
are one shape. Click a tab or press ← / →, which wrap around; the last tab is
remembered across openings and restarts. An amber dot on Agents flags a session waiting for approval or
an answer. The session engine runs while the menu is open or agent session
alerts are enabled. Processes reads the count when the menu opens and rescans
while its tab is selected. The menu grows with its content up to
90% of the visible height of the screen it is open on. Below that nothing
scrolls and no scroll bar appears; past that only the active tab scrolls, with
a terminal-style overlay scroller. No Command-A registration remains.

Each row shows the terminal session name without spinner glyphs or the iTerm
job suffix such as "(codex)"; provider and model sit on the second line. The
top-right time is an exact running stopwatch while the session works and a
rough one-unit age (~40s, ~5m, ~16h, ~3d) since the last message or observed
change otherwise. All / Needs you / Working / Idle / Unknown filters with counts sit above
the groups; the chosen filter persists while Fleet runs. Each card keeps its session color on its icon and provider
name; resting the pointer on a card shows the latest captured request and reply
with their times in a popover. Collapsed groups persist while Fleet runs. The list hides the scroller and fades
at the bottom edge when more rows follow.

The compact colorful view follows the user's IMG_1195.MP4 reference: project
headings, collapsible groups, stable session rows, provider/model when known,
explicit status, last-event time, rotating working indicators and indeterminate
activity stripes. All/Needs you/Working/Idle/Unknown filters support larger lists.
Reduced Motion disables repeating animation. Percent completion and parent/child
relationships are never guessed from a directory or title.

Click opens the exact existing iTerm2 window/tab/split and leaves the overview
open. Session Jump never sends text, approvals, stop commands or tab closure.
The Processes tab offers explicit process termination as described below.
Escape, outside click (unless disabled in General) or the global toggle closes
the menu. Ambiguous/exited links report an error rather than choosing a similar title.
Opening a pane does not prove the user read its response.

## Ownership and data

Fleet owns the whole session engine in `SessionEngine/`: discovery,
PID/start/TTY/ancestry identity, UUID Jump, activity parsing, the private
JSON-lines protocol, native UI, lifecycle and packaging. Parser and discovery
fixes are made there directly. The engine started as byte-for-byte copies of AI
Session Hub sources pinned by revision and checksum; every parser fix then took
a Hub commit, a copy and a re-pin, so since 1.6.0 the copies are ordinary Fleet
code and the pin is gone. AI Session Hub is a separate, deprecated project:
Fleet neither reads nor follows it. The presentation-independent
[session contract](../docs/contracts/agent-sessions.md) owns typed states, evidence,
identity and timing for future UI composition.

Local interactive Codex, Claude, Kimi, Qwen, Grok and Antigravity
sessions in iTerm2 are discoverable and support exact-pane Jump. SSH, tmux, GUI conversations and
other terminals remain outside this reader. Codex/Claude retain their verified
terminal-state and transcript parsers. Kimi Code 0.39.x uses its own moon/braille Working markers and explicit approval
choices, gated by native editor/footer chrome for work. With that chrome on
screen and no marker on its row (above the Todo block, or above the editor
without one) the session is Idle. When that row is out of the sampled screen,
because only Todo items are visible, the state stays Unknown rather than
implying Idle. Thinking-effort configuration does not mean Working. Kimi uses
visible speaker rows from the linked pane for dialogue previews. Antigravity CLI (`agy`, a binary named
`antigravity`) replaced Gemini CLI, which Google retired for individual accounts
in June 2026. Its state is read from the status bar on the last row of
Antigravity CLI 1.5.x: `? for shortcuts` is Idle, `esc to cancel` is Working, a
dialog opening with `Requesting permission for:` is Approval and a question
dialog (`enter Select · esc Skip`) is Idle. Request, reply, model and a pending
question come from its process-bound transcript, so its alerts carry the same
dialogue as Codex and Claude. Text typed into the prompt can replace the bar's
hint; the state is then Unknown. Its quota and sign-in belong to
[Antigravity](antigravity.md). Qwen uses its own working, idle and approval
markers and a uniquely bound transcript for reply and question evidence.
Grok stays Unknown. Unknown has its own filter and is
never counted as Idle. Running sessions are independent of quota-provider
visibility settings. Activity,
questions and blockers use visible terminal markers and are heuristic. Missing
markers remain Unknown. Provider metadata must be process-bound,
never selected by newest file or cwd. Codex 0.171 moved transcripts into a
shared app-server that records no client PID, which left every Codex session
without a transcript; there a live transcript is bound by the conversation name
in the pane's title, and only when one live transcript and one pane carry that
name. The [session contract](../docs/contracts/agent-sessions.md) owns the rule.
Global login badges are not assigned to already running agents.

Bounded request/answer observations stay in memory. Hover exposes a last request
and location. Fleet persists, uploads and logs no session text, and makes no model
requests for Agents. The one exit is the opt-in alert text handed to macOS
notifications, described under Lifecycle and defaults.

## Lifecycle and defaults

One private fleet-session-engine ships inside Contents/Helpers, where macOS does
not count it as a second AI Fleet. Protocol-1 JSON
lines travel over pipes with request IDs. Commands are refresh and jump. The
engine connects directly to iTerm2's local API socket for activity.

General → Monitoring sets the inventory interval from 1 to 10 seconds in
whole-second steps. The 2-second default keeps discovery responsive. Inventory
runs while the menu is open or agent session alerts are enabled. A slower
interval reduces background scans and may delay alerts. Changing the interval
reschedules active observation without restarting the engine. Opening the menu
reuses observation when alerts are already running. Fleet shows the process
inventory before reading pane locations, and shows confirmed links before
reading activity. While discovery is in progress, unmatched rows say
`Linking…`. An unlinked row exposes its reason on hover, and iTerm2 errors
appear above the list and in Logs.

Window and Git mapping is cached for 30 seconds and refreshed on new identities
or manual refresh. Discovery uses a five-second budget, narrows Apple Events to
the TTYs of observed agents, and resumes at the next poll. When a tab vanishes
or a lookup times out, Fleet keeps the successful locations and any prior links
still supported by process evidence. A failed discovery retries on a regular
poll after a five-second pause. A complete discovery replaces the cache.
Jump uses its own worker and revalidates the exact pane before selecting it.

Activity is checked on observation start, manual refresh, and inventory
changes, with at least five seconds between ordinary reads. Fleet requests
the last 24 lines from iTerm2's authenticated local API and limits the
resulting text to 8 KiB per pane. It handles up to 48 panes in a two-second
batch after connecting and prioritizes panes it attempted least recently.
Grok requires no pane text. Provider metadata has its own cadence and
requires a verified process binding. Codex and Antigravity use native
file descriptor lookups and unchanged transcript versions reuse parsed metadata.
Short screen events can fall between polls.
If the iTerm2 API is unavailable, process inventory and Jump remain available.
New panes show Unknown and cached activity ages until observation recovers.

Visible Agents keeps updating after loss of keyboard focus; the standalone TUI's
60-second user-idle sleep does not apply here. Closing the menu with alerts off,
turning alerts off with the menu closed, or quitting sends EOF. Workers finish
bounded in-flight work. A replacement engine waits for the previous worker to
exit. A pending scan or pane activity older than 15 seconds is marked stale.
An unconfirmed Jump after 8 seconds
becomes retryable. Those deadlines bound UI uncertainty rather than establish
process death. Replies must match request ID and connection generation. Failed
scans retain and mark the last snapshot stale; activity animations stop.

**Agent session alerts** in Settings → General → Notifications are off by default.
With macOS notification permission, Fleet alerts when a session newly requests
approval, asks a question, or reports a blocker. With reply alerts enabled,
Fleet also alerts on newly observed replies after work. When the start time
is known, turns shorter than 15 seconds skip the reply alert. Requests for
help have no minimum turn duration. Each session starts from a silent baseline, including
after enabling alerts, app restart or a gap of over 15 seconds in that pane's
samples. Cached samples and
repeated waiting states stay quiet. CLI exit and long-running work generate no
alert. Codex and Claude use the existing heuristic activity reader. Kimi
notifies for recognized approvals, for a finished turn and for a turn that
stopped on a provider error. Short events between samples may be missed.

General → Notifications assigns one sound per event across providers. Reply
ready and Needs you use the installed agent sound set's Felt Fifth and Chirp Pair
when present, with Glass and Funk as fallbacks. Quota warnings use the system
default unless changed. The picker includes previews, Silent, the installed
agent set, and sounds from the user's and system sound directories. Fleet hands
the chosen sound to macOS with its notification. Silent keeps the banner and
omits the sound. While macOS checks permission, a newer alert for the same
session supersedes the pending one. Withdrawing the alert or disabling alerts
cancels pending delivery. Fleet does not start a client hook or play a fallback
when it is closed, unavailable or disabled. Independently installed hooks are
outside Fleet's control. Grok and GLM lack Fleet session alerts.
macOS Focus can silence a banner after Notification Center has accepted it.
The active Focus can allow notices from AI Fleet under System Settings → Focus.

For Codex the reader also takes the status Codex writes into its terminal title,
read with the screen: a spinner means the turn is still running, `Action
Required` means it waits for the user. Screen markers alone raised a false Done
when Codex hid its status line while streaming a message mid-turn, and showed a
queued question as Working. `Action Required` without a recognized approval
screen alerts as Question.

A question asked through the provider's question tool is read from the bound
transcript and stays pending until it is answered. While the session waits on
it, the alert and the row show the question and its options, `Which branch? •
main • develop`, numbered when there are several, instead of the agent's last
message: an alert should carry what the agent wants, not how to operate its
interface. Codex queues such a question under its status line as `Queued
follow-up inputs · 1 question · ⇧← to answer` and never prints the question
itself; through 1.6.3 that block was read as the agent's reply and became the
alert text. It is now skipped as chrome. Claude's question dialog replaces the
status line and the prompt, so it read as Unknown and raised no alert; its key
hints on the last row now read as Idle. A Codex session that cannot be bound to
its transcript shows the agent's last visible message.

A reply counts as new by the latest agent message in the session's bound
transcript (Codex, Claude). The screen sample is 24 rows, so the marker that
opens a longer reply is above it; judged from the screen alone, most Claude
replies raised no Done and a closing question no Question. Sessions without a
bound transcript still use the visible reply.

Kimi uses the linked pane as reply evidence. A turn that ends with the changed
screen raises Done and shows any captured request and reply from that turn.
The preview excludes the editor draft, known tool output and Todo rows. A request
captured while working stays available if the answer scrolls it off screen.
A provider error closing the response, such as
`Error: [provider.api_error] 429 …` on an exhausted quota, raises Blocked with
that line as the agent's text. Whether Kimi hides its marker between steps is
not verified, so its turn ends only when two samples in a row read Idle: its
alerts arrive about five seconds later than the others. Until 1.6.1 Kimi had no
Idle state at all and went from Working to Unknown, so it never raised Done.

Alert layout follows the board in `design/notifications/` and one scheme shared
with quota alerts: glyph, provider, then the specifics. The title is the type
glyph, the provider and the project folder: `✅ Claude · ai-fleet`. The glyph
alone is the type (✋ approval, 💬 question, ⛔ blocked, ✅ done); no type word is
spelled. The home folder is not shown as a project, because sessions start there
by default and it identifies nothing. The subtitle is the session name on its
own bold line: terminal session name, then tab title, without a Codex status
prefix such as `[ ! ] Action Required |` or a trailing project folder. It is
omitted when it says no more than the project. Each session keeps one banner: a
newer alert replaces the older one, and banners stack by project. Needs you and Reply ready use the separate sound selections described above.

The body is sized to what macOS shows, measured on macOS 26: title and subtitle
take one line of about 40 characters each, the body three lines (about 115
characters) while the banner is closed and ten lines (about 390) once it is
opened with its chevron. Ten lines is the ceiling: a longer or styled view needs
a notification content extension, which Fleet's build does not produce.

The body reads as a dialogue in paragraphs separated by a blank line, because a
run of unbroken text was hard to read. Done answers a request, so it shows a
little of the request on one line, marked `👤:` and cut at 32 characters, then
the reply marked `🤖:`, cut at 190. A question, a blocker and an approval are
the agent speaking alone: only the `🤖:` paragraph, up to 250 characters. Quota
alerts carry no dialogue. Blank lines count against the budget: a closed Done
banner shows the request and the first reply line, an open one shows it all.
Markdown marks are dropped and whitespace collapsed.
A waiting state is read from the pane but its text from the transcript, which
Claude Code can write a moment later. An approval or question that has no text
yet waits up to 9 seconds for it instead of sounding as a blank banner. The text
that counts is the request's own (the pending tool call or question the engine
reports as `waitingText`), not the previous reply the row may show. Only a
fresh pane sample decides: the alert fires once the session still shows the
request with its text, or still shows it at the limit; Unknown samples keep it
waiting; it is dropped once the session shows it moved on. Done and blockers
never wait. A second approval or question raised between two samples keeps the
state but changes the provider ID of what the session waits on (`waitingID`); it
replaces the first banner, while a first ID arriving is not treated as new.
Approval text hides likely secrets, judged per whole shell argument so a quoted
multi-word value is hidden entirely; a command that cannot be parsed shows only
the tool name. It hides Bash values after `Bearer` or
`Basic`, auth headers and credential flags, `NAME=value` pairs whose name says
key, token, secret, password or auth, well-known token prefixes, and URL user
info and query strings; WebFetch shows the address without its query. Claude sessions started through
Switch register in their saved account's config directory
(`ProviderProfiles/claude/<id>/sessions`), so Fleet looks there as well as in
`~/.claude` (and an inherited `CLAUDE_CONFIG_DIR`) to find their transcript. The
binding needs exactly one distinct transcript across those roots; the same file
reached through a linked `projects` folder counts once.

The place is the last paragraph, out of the header because a click already
opens the exact pane: `Personal AI — tab 8`. It names the window only when the
user named it; an unnamed iTerm2 window shows the title of whichever session is
active, which would point at the wrong session. The engine tells the two apart
by comparing the window title with its active tab and session. Then come the tab
number and the pane number for a split. The project path was tried there in
1.6.2 and removed: the project already stands in the title.

**Show message text in alerts** is on by default: without the text an alert says
only that something happened, and the switch went unnoticed while it was off.
With text off or when no dialogue is captured, the body is the place alone. macOS
stores notification text and can show it on the lock screen and during screen
sharing, which is why the switch remains. A Claude approval shows the tool call
it approves, read from the bound transcript as the latest call without a result:
`Bash: git commit -q -F -`, `Edit: App.swift`, or the tool name alone. Claude often
calls a tool without writing anything first, and its permission dialog hides the
reply, so the last message left such alerts with the place alone. Without a
pending call, Approval shows the agent's last message. Claude records that the
user did not type, such as background-task notices, messages from other sessions
and the summary continuing a compacted conversation, are not requests. The request comes from the bounded tail of the transcript, so a long
turn can leave it unavailable; the reply is then shown alone.

An alert lasts only while it is still true and unread. Fleet withdraws it from the screen
and Notification Center once a later scan shows that the user focused its pane in iTerm2
(its pane is current while iTerm2 is frontmost), or the session started new work, returned
to idle, raised a different request, or ended. Unknown and Untracked states prove nothing
and keep the alert while unfocused. Every agent alert (`✅`, `💬`, `✋`, `⛔`) also expires
after the configured **Auto-clear agent alerts** TTL (default **10 minutes**), and quota and
sign-out alerts expire after **Auto-clear quota alerts** (default **30 minutes**), swept from
Notification Center even across restarts. An alert is judged from the scan after the one that
fired it, so a reply landing in the pane being watched still sounds and then leaves.

Clicking an alert selects that exact iTerm2 window, tab and pane by session ID.
It then brings that window's Space forward, even when macOS is set not to switch
Spaces on app activation, and moves the pointer into the window when it is
outside, so the window's display takes keyboard and mouse input. Activation alone
cannot change Spaces with that setting off, so Fleet fronts the window through
the private SkyLight call window switchers use; if a future macOS removes it, the
pane is still selected and only the Space change is lost. For a notification
click the pane counts as selected once it is current in its own window, even
while another iTerm2 window keeps focus; requiring iTerm2's key window made a
click from another window fail before the window could be fronted. The window is
looked up by its exact number, and the pointer moves only after the window came
forward and became key. If the window cannot be brought forward, Fleet opens
Agents with that error instead of closing silently. A row click in the Agents panel never changes Spaces, so it still
requires the pane to be in iTerm2's front window.
If the session has ended or the pane cannot be verified, Fleet opens Agents with
the reason. A successful click never shows Fleet's own menu. macOS activates the
app to deliver a click, and that activation also arrives as a relaunch, which
since 1.4 shows the menu; through 1.6.6 the menu therefore flashed open and
closed on every click. A relaunch now waits **0.3 seconds** before showing the
menu and shows nothing when a banner click came within **1 second** before it or
during the wait, because the two arrive in either order. The wait is the price a
real relaunch from Finder or Spotlight pays; shorter risks the flash returning on
a busy machine, longer makes the relaunch feel slow. Both values are estimates,
not measurements. `testRelaunchBelongsToABannerClick…` protects the rule. Alerts have no buttons, and Fleet keeps no alert history of its own:
1.5 had both, but the list only repeated the banner inside the app, while
everything needed is meant to be read in the notification. Notification Center
is the list of alerts still open.

The engine's Rust tests protect identity replacement, ambiguity, noninteractive
exclusion, state precedence and provider binding. Swift tests exercise real pipe
framing, grouping, failed Jump, missing engine and light/dark layout. Release
smoke checks require the helper in both architecture archives. Installed
checks cover shortcuts, live Jump, menu retention and helper cleanup.

## Process controls

Process rows are two thin lines: kind on the left; on the right a folder icon in
a fixed column and the PID pressed against a small ⋯ menu for Stop and Force Quit.
The folder and PID share one hover card with the value and "Click to copy", and
copy on click. The second line has account on the left and start time with
seconds on the right. A short "Copied …" notice confirms each copy.
Agents and processes share one neutral block style; provider rows are unboxed. All and per-provider filters (only providers with a running process) and newest/oldest sort
sit above the list; provider-wide and background stops are in one ⋯ menu.
The Processes tab lists the current user's recognized provider executables,
including native version-named Claude binaries, known package entrypoints and
rewritten Node provider titles such as kimi-code.
Detached processes can remain after terminals close; their exact role/account
remains unknown without evidence, so rows say only "terminal" or "detached". Native libproc discovery uses
executable paths, UID, controlling-terminal presence and microsecond start identity;
A failed executable lookup with ENOENT may use the kernel-recorded absolute
launch executable, so an update cannot hide a process still using an unlinked
old binary. Permission failures never use that fallback. Prompts and environment
are not exported or logged; only executable/initial runtime arguments are retained
for process recognition. UID and start identity are checked around collection. The visible list
refreshes every 3 seconds while Processes is selected to show exits and restarts.
Changing tabs or closing the menu stops the timer.

Each row offers Stop (SIGTERM) and Force Quit (SIGKILL), with confirmation naming
the selected PIDs and the effect on conversations/tools. Stop all background
processes snapshots only the visible background rows and uses SIGTERM; it never
escalates automatically. Before every signal the UID, executable, PID and start
identity are re-read. PID reuse, another owner, an exited process, and Fleet itself
are refused. Actual exit is observed for up to 2 seconds (ten 200-ms checks); a
survivor remains visible with an explicit Force Quit choice. Unknown observation
never claims successful exit. A client may restart its daemon; the next inventory
shows that new process rather than chasing and terminating it automatically.
Credentials, history and terminal tabs remain intact. Interrupted in-flight work
may need resuming. Switch process policies are owned by [Switch recovery](switch-recovery.md);
manual and switching controls remain separate from session discovery.
CodexProcessesTests covers ownership, PID replacement and real SIGTERM/SIGKILL
against only task-owned fixture processes.

## Backend preparation before design

The Agents service exposes typed contracts alongside legacy sessions. UI files
are unchanged in this stage. Current Codex response items and larger primary
transcript headers are adapted in Fleet-owned sources without changing the pin.
Terminal state remains explicitly heuristic. Provider message/request timestamps,
terminal timers and continuous observed duration have distinct provenance.
Backend preparation does not approve the prior experimental design; the future
interface can compose these fields independently. Combined user acceptance follows
design and does not block technical stages.
