# Session engine

A private executable bundled in `Contents/Helpers` and built for each release
architecture. It discovers running interactive Codex, Claude, Kimi, Qwen,
Grok and Antigravity sessions in iTerm2, selects an exact pane on request (Jump) and reads
activity. Activity parsing is verified for Codex, Claude and Antigravity, and for Kimi work,
approvals, finished turns and provider errors; other providers keep an explicit
Unknown state.

All of it is Fleet code and is changed here directly:

| File | Owns |
| --- | --- |
| `src/main.rs` | JSON-lines protocol, scan and Jump workers, row assembly |
| `src/process.rs`, `src/command.rs` | provider process discovery and identity |
| `src/model.rs` | sessions, pane linkage, Jump validation |
| `src/iterm.rs`, `src/iterm_bridge.m` | native iTerm2 pane discovery, focus, API authorization, Jump |
| `src/iterm_api.rs` | bounded screen and title reads over iTerm2's local WebSocket |
| `src/content.rs`, `src/activity.rs` | screen parsing, state and reply/attention tracking |
| `src/session_data.rs`, `src/codex_metadata.rs`, `src/antigravity_metadata.rs` | transcript binding, messages and pending questions |

The discovery, Jump and activity modules began as copies of AI Session Hub
(MIT, same author) at revision `690bad1`. Since Fleet 1.6.0 they are ordinary
Fleet code; AI Session Hub is deprecated and is not a source of updates.

Input (one JSON object per line):

```json
{"requestId":1,"command":"refresh","force":true,"progressive":true}
{"requestId":2,"command":"jump","sessionId":"PID-START"}
```

Responses contain protocol: 1, requestID, kind and optional error. Snapshots
contain sessions and observedAt in epoch seconds. A successful jump adds
windowID, the selected iTerm2 window's macOS window number. Sessions retain process
identity, project, terminal-derived name, optional location, observed activity
and optional bound provider metadata. Errors are not empty successful snapshots.
With `progressive: true`, a refresh may emit interim `inventory` responses
with the same request ID before its final `snapshot`. Inventory responses
carry no fresh activity. A nonfatal `warning` describes unavailable iTerm2
data, `linking` indicates a discovery pass still in progress, and
`continueRefresh` indicates a discovery pass that can resume on the next poll.
Requests have a 64 KiB limit and each worker has room for one queued request.
EOF joins workers and drops their helpers. There is no accepted terminal text or
shell command. Product/lifecycle contract: business/agents.md in the parent.

The API client uses the peer PID and a single-use Apple Events cookie to
connect to iTerm2. It issues request-driven reads using the
[iTerm2 v3.7.9 protocol](https://github.com/gnachman/iTerm2/blob/v3.7.9/proto/api.proto).
Each screen request specifies a 24-line tail before iTerm2 constructs the reply.

Additive row dataVersion 1 exposes process identity, activity sample time,
provider message/request times and a work-time source. The complete meanings,
precedence and unknown/stale behavior are owned by
[Agent session contract](../docs/contracts/agent-sessions.md).
