# The `ai-fleet` command and the MCP server

Both are other ways into what the Providers tab does. They run as their own
short processes from the app's executable (`AIFleet --fleet-cli …`,
`AIFleet --fleet-mcp`) and never start a second app.

## What the running app saves for them

Limits, reset times and login states live in the running app. Whenever the
Providers tab would change, the app saves its rows to
`~/Library/Application Support/AI Fleet/Status/providers.json` (mode 0600).
The file holds what the menu shows, including account emails, and no token,
key or login file. It also names the process that wrote it. While that process
runs, the snapshot is live; once the app has quit, it is only "as of" its time
and feeds no Switch check.

## `ai-fleet status`

`ai-fleet status` (also `list`, `ls`, or no command) prints the accounts in
badge order with their names, each vendor's limits, reset times and one-time
resets, and what new sessions use: `→`, or `↓` for the lowest quota among
them, `×` sign in required, `?` unavailable. Accounts and the stored choice for
new sessions are read at once; limits and logins come from the snapshot, and
the output says so when the app is not running. `--json` prints the same data.
Emails appear only with `--emails`; an account without a name is titled by its
email, as in the menu. Any other option is an error with exit code 2.

## `ai-fleet use <provider> <account>`

Providers: `codex`, `claude`, `agy` (`antigravity`), `kimi`. The shorthand
`ai-fleet <provider> <account>` and the word `switch` mean the same.

The account is a badge (`β`, `b`, `beta`, `2`), an account name, an email or
the unique start of an email. A badge only ever means that badge: when the
account with that badge holds no login for the vendor, nothing matches. A
single character is never read as the start of an email. Without one clear
match nothing is switched and the choices are listed (exit code 1).

The command switches through the same function as the menu
(`FleetActions.switchAccount`), with the same identity checks. Those checks
read what the running app observes, so the command passes them the live
snapshot. Without a running app it switches only Codex, which validates its own
saved login, and Claude or Kimi accounts whose own profile is already saved;
anything else is refused with the advice to open AI Fleet. After a switch it
says that new sessions use the account and that running agents keep theirs.

### A command that a program starts

The command reads from macOS which programs started it. When only shells stand
between it and a terminal app, the person typed it, and it switches at once.
In every other case (an agent such as Claude or Codex, a script, an editor's
terminal, tmux, ssh, or no terminal at all) it does not switch by itself: it
files a request with the running app and waits, as the MCP server does, and
the person sees the same confirmation window, which names the command and the
programs that started it. Declined, unanswered and failed requests end with
exit code 1. Without a running app nobody can confirm, so nothing is asked or
switched.

**Settings → General → Ask before an agent switches an account** turns the
question for the command off: its requests are then performed at once and
still recorded with the programs that asked. The choice is kept in the running
app's memory only. No file or preference holds it, the command and the MCP
server have no way to change it, and every start of the app asks again.
Requests through MCP are always asked about.

The terminal apps it knows are iTerm2, Terminal, Ghostty, WezTerm, kitty,
Alacritty and Warp. A shell in any other terminal app is asked about.

This keeps agents from switching by the ordinary route. It is not a security
boundary: a program can have a terminal app run the command for it, which then
counts as typed, and see the end of the MCP section.

`ai-fleet switches [--json]` prints the record below.

## The record of switches

Every Switch appends one line to
`~/Library/Application Support/AI Fleet/Switches/log.jsonl` (mode 0600): when,
vendor, from which account, to which, through `menu`, `cli` or `mcp`, the
outcome (`switched`, `failed`, `declined`, `expired`) and who asked. It holds
account IDs, badges and names, and no email or login data.

Who asked is two things. `processes` is the asking process and the programs
that started it; `processesConfirmed` is true only when the app read them from
macOS itself, as it does for MCP requests. `statedName` is what the asking
program called itself, and nothing confirms it.

## MCP server

`AIFleet --fleet-mcp` speaks MCP over standard input and output. It serves both
protocol eras: the `initialize` handshake (2025-11-25 and earlier) and the
per-request metadata of 2026-07-28, including `server/discover`.

- `fleet_status` returns the `status --json` data from the snapshot: accounts,
  vendors, limits, reset times and what new sessions use. No emails, tokens,
  keys or login data.
- `fleet_request_switch` (`provider`, `account`, optional `requested_by`)
  asks the person to switch. It accepts a badge or an account name, never an
  email. It files a request and waits for the answer.

The server process has no code that switches an account or answers a request.
A request is a file under
`~/Library/Application Support/AI Fleet/SwitchRequests/`, announced by a
notification named after the app's bundle ID, so a preview build never reaches
the installed app. The running app accepts a request only from its own
executable, reads from macOS which programs started that server, and shows a
confirmation window: the vendor, the account in use now and the one asked for,
the asking programs, the name the client gave marked as unconfirmed, and that
running agents keep their accounts. The default button declines. Only **Switch**
performs it, through the shared Switch. A request lives for two minutes; no
answer means no switch. Declined and expired requests are recorded too.

An update of AI Fleet leaves running MCP servers alone: they belong to agent
sessions. A server started before the update keeps answering status. Its Switch
requests are refused, because it is no longer the installed app's own
executable, until its client starts it again.

This confirms requests made through MCP and through the command. It does not
stop a program that runs as the same user from writing Fleet's selection files
itself: Fleet has no store that such a program cannot write.

### Registering the server

Only after a build that contains the MCP server is installed: an earlier build
does not know `--fleet-mcp` and would start as a second app.

```sh
claude mcp add ai-fleet -- "/Applications/AI Fleet.app/Contents/MacOS/AIFleet" --fleet-mcp
codex mcp add ai-fleet -- "/Applications/AI Fleet.app/Contents/MacOS/AIFleet" --fleet-mcp
```

Fleet never edits an agent client's settings.
