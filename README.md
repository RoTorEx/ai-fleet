# AI Fleet

<p align="center">
  <img src="docs/assets/ai-fleet-github.png" width="220" alt="AI Fleet — a formation of ships">
</p>

A tiny macOS menu-bar app that checks coding-provider status once per minute.

It sits in the menu bar as a ship icon and shows a simple dropdown:

- **Kimi** — Kimi Code usage from `~/.kimi-code`, falling back to Moonshot API balance.
- **Codex** — remaining usage percent from the ChatGPT backend.
- **Claude** — remaining 5h/7d subscription quota and native sign-in.
- **Gemini** — native Google login, email/plan, and model quota with reset times.
- **Antigravity** — the CLI that replaced Gemini CLI: email/plan and quota per model with reset times.
- **GLM** — remaining Z.ai Coding Plan quota and reset times for a connected API key.
- **Accounts** — shared α/β/γ badges across providers; email and plan on hover.

No dock icon. AI Fleet monitors and opens native sign-in for each provider’s global login.

## Requirements

- macOS 13 (Ventura) or later
- Swift 5.9 or later

## Agents

The **Agents** tab groups live Codex, Claude, Kimi, Qwen, Gemini, Grok and Antigravity sessions
by project, with filters, collapsible groups, observed statuses and working
indicators. Its list scrolls when the menu reaches 80% of the visible screen.
Click a row to open its exact iTerm2 window/tab/split; the overview stays open.
Escape or an outside click closes it. The engine ships inside the app; installed
releases need no separate tool or Rust toolchain. Source
builds also need the current stable Rust toolchain. iTerm2 access may require
macOS Automation permission; project metadata may require Documents access.

Only local interactive sessions in iTerm2 are supported. Codex/Claude retain
verified activity and transcript parsing. Kimi Code has its own parser for
busy, approval, finished and error screens; an unreadable screen stays Unknown. Qwen/Gemini/Grok remain
Unknown, with their own filter rather than an invented Idle state. CLI updates
that unlink an old executable no longer hide its still-running sessions.
Activity indicators do not claim a task-completion percentage.
See [Agents](business/agents.md).

## Run from source

```bash
make run
```

## Reinstall to /Applications

```bash
make reinstall
```

This builds `~/construction_side/ai-fleet.noindex/dist/AIFleet.app`, stops any running copy, replaces `/Applications/AIFleet.app`, and launches the new app.

## Setup

### Kimi

The app first reuses Kimi Code credentials from the login slot and region named in `~/.kimi-code/config.toml` (`credentials/kimi-code.json` when none is named).

As a fallback, it reads your Kimi API key from `~/Library/Application Support/AI Fleet/config.json`:

```bash
mkdir -p ~/Library/Application\ Support/AI\ Fleet
cat > ~/Library/Application\ Support/AI\ Fleet/config.json << 'EOF'
{
  "kimiApiKey": "sk-..."
}
EOF
chmod 600 ~/Library/Application\ Support/AI\ Fleet/config.json
```

You can also set the `KIMI_API_KEY` environment variable when running from a terminal.

### Codex

The app reads your ChatGPT OAuth token from `~/.codex/auth.json` (created automatically when you sign in with the Codex CLI). No extra setup is required.

### Gemini

Install the official CLI with `brew install gemini-cli`, then choose
**Gemini → … → Sign in** in AI Fleet and **Sign in with Google** in Terminal.
The first run opens native login; subsequent sign-ins reopen its `/auth login`
dialog. The standard global login is used. Corporate accounts may need the
provider’s Google Cloud project setup.

AI Fleet reads file-backed OAuth in `~/.gemini`, checks the actual email, and
retrieves the CLI’s model quota and plan. Quota updates are spaced five minutes
apart. API-key/Vertex and encrypted OAuth storage are outside this reader.
Expired or unconfirmed credentials show a gray **Sign in required** row with
no active arrow; cached tokens alone do not count as available. Use native Sign in
to renew access; AI Fleet does not rewrite Google tokens. See [Gemini integration](business/gemini.md).

### Antigravity

Install the CLI with `brew install --cask antigravity-cli`, then choose
**Antigravity → Sign in with Google** and complete Google's browser flow. AI
Fleet reads that sign-in from the login Keychain, checks the actual email, and
shows the plan and model quotas. Quota updates are spaced five minutes apart.

The CLI renews its access token hourly and only while it runs. With `agy`
closed for longer, the row turns gray and reads **Open agy to renew sign-in**;
start `agy` and refresh. AI Fleet does not rewrite Google tokens, and sign-out
stays in the CLI. See [Antigravity integration](business/antigravity.md).

### Qwen

Install Qwen Code with `npm install -g @qwen-code/qwen-code@latest`, then start
`qwen` and use `/auth`. Qwen Account with Subscription requires an active Plus
or Pro subscription. Qwen Code also accepts API keys for supported providers.
Fleet detects local Qwen subscription credentials and reads local token history.
For an Alibaba Model Studio Token Plan key, Fleet shows the monthly plan quota
through Alibaba's Bailian CLI: `npm install -g bailian-cli`, then
`bl auth login --console --console-site international` (omit the site for China).

### GLM

Choose **GLM → Set up connection** in Providers, select an account and save its
Z.ai Coding Plan API key. Fleet stores the key in Keychain and shows the reported
5h and 7d model quota windows. Use a supported coding client to run GLM. See
[GLM Coding Plan monitoring](business/glm.md).

### Accounts

Each Greek letter identifies an account. The same letter follows every provider
connected to it: for example **Codex (α)** and **Claude (α)** belong to the same
account. One account can connect each provider only once.

Open **Settings → Accounts → Add Account**, enter the email, and optionally pick
a provider to connect; an existing account's **Connect Provider** menu adds more.
Drag accounts to reorder them; the letters follow the order. Codex **Sign in** saves authorization
for the selected account through its own browser flow. Sign in once per account
to retain each account's remaining quota while using another. Running terminal
sessions keep their current authorization. **Sign out** clears only the selected
account's saved Codex login, and is refused while its Fleet sessions are running.

Use **Save current login** to retain an already authenticated Codex account.
**Switch** changes the provider's default for new ordinary commands, including
`codex resume`, in terminals that load AI Fleet's shell hook. **Launch in Terminal**
opens one session with that account and preserves the default. Codex and Claude use the policy selected in Settings → General: Next launch
only (default), Wait for exit, Stop gracefully, or Force quit. Stopping policies
show the affected PIDs and require confirmation. Unverified account ownership
requires manual review in Processes. See [Switch recovery](business/switch-recovery.md).
AI Fleet never changes `PATH`, shell startup files or provider executables:
`codex`, `claude` and the other commands always run the vendor installation.
Switch reaches terminals only through each CLI's documented home variable
(`CODEX_HOME`, `CLAUDE_CONFIG_DIR`, `KIMI_CODE_HOME`, `QWEN_HOME`,
`GEMINI_CLI_HOME`). Add this line to your own zsh configuration once:

```sh
[[ ! -r "$HOME/Library/Application Support/AI Fleet/Shell/ai-fleet.zsh" ]] || source "$HOME/Library/Application Support/AI Fleet/Shell/ai-fleet.zsh"
```

Before each prompt the hook exports the selected accounts' homes and unsets
them again for a native default, so open terminals follow a later Switch at
their next prompt. A value you export yourself is left alone, and running
programs keep the environment they started with. Without the line, Switch is
saved but terminals keep the native default; Launch in Terminal still works.
Credentials stay account-specific while history, settings, instructions and
skills remain shared. Each Codex home has its own background server.

On launch, AI Fleet 1.7.12 removes the command shims and the `~/.zlogin` PATH
line that 1.7.11 created. Only files carrying Fleet's own marker and that exact
line are removed.

**Processes** lists recognized Codex, Claude, Kimi, Qwen, Gemini, Antigravity and Grok
processes, including detached servers and helpers. Use
**Stop**, **Force Quit**, or **Stop all background processes…** after reviewing
the confirmation. The app verifies process identity and checks exit. Account
selection follows the chosen Switch policy; stopping requires confirmation.

The menu shows each account's remaining 5h/7d limits in aligned columns. One
mark leads a row when it says something: → a signed-in current account,
↓ the lowest positive quota among signed-in current accounts, × sign-in required
and ? limits unavailable (gray even with a configured CLI login). Other saved
logins have no arrow. Switch is hidden for the current signed-in account in
both the menu and Settings. Important account notes
appear in the Status section of the ⓘ card.
The header shows whether AI Fleet monitoring is Active or Paused, with Refresh
(⌘R) and Options (⋯) on the right. Click the
Providers, Agents and Processes tabs or use ← / → to switch. Providers displays a
`measured/saved` count such as `1/6`.
Options contains Integrations, Statistics, Logs, Settings (⌘,) and Quit (⌘Q).
The footer shows the
last refresh and the version. Hover ⓘ next to the status for the legend, which groups
Monitoring, Quota (normal/low/critical), Access (ready/sign in/unavailable),
Marks and Keys. **Statistics → Provider reports** compares Codex tokens and
quotas under the same account letters for the chosen period. These account totals come from provider-reported dates;
shared local model history and cost estimates are not split between accounts.
A wrong browser email is reported instead of showing another account's quota.

Claude, Kimi, Qwen and Gemini use the same **Switch** behavior: the next ordinary
provider command uses the selected account; next-launch-only mode keeps running sessions. Claude also follows the configured
stop policy. Sign in is separate. New profiles need their own native login. Gemini and Qwen may
complete that login on the first CLI launch. Explicit directory/API-key/remote
invocations keep their native scope. See [Provider switching](business/provider-switching.md)
for adapter boundaries and verification coverage. Provider visibility
hides rows and statistics tabs without deleting logins or metadata. Hover an
account badge to see its email and plan. Removing an account preserves credential
files and history; sign out first when credentials should also be cleared.
See [Accounts](business/accounts.md) and [Codex authorization](business/codex-profiles.md).

## Refresh

Provider limits are refreshed quietly every 60 seconds and on menu open. Agents
refresh while the menu is open or **Agent session alerts** are enabled in
**Settings → General → Notifications**. **Refresh** (⌘R) also checks local
login immediately. Claude quota requests reuse measurements for five minutes;
opening views or refreshing does not bypass that interval or a server cooldown.
If Claude limits quota updates, the app keeps the login visible, shows any last
measurement with its time, and displays the next retry time.

## Notifications

Settings lets you manage remaining-quota thresholds such as `50`, `25`, `10`,
`5`, and `0` percent. Thresholds are sorted automatically, can be added or
removed, and fire when a provider crosses that remaining percentage from above.
Notifications name the account, threshold and quota window, for example
`🪫 Codex A · 5% left` over `7d window`; the battery is full (🔋) above 25% left. Each threshold fires once per quota
window and becomes eligible again after that window resets above it. When reset
data is available, the body includes both forms: `Resets in 2h 14m · Aug 24 at 06:00`.

**Agent session alerts** follow the same scheme: a type glyph (✋ approval,
💬 question, ⛔ blocked, ✅ done), the provider and the project in the title and
the session name on the next line. The text reads as a short dialogue: `👤:` a
line of your request, `🤖:` the start of the agent's reply. The last line says
where: the window if you named it, and the tab. Open a banner
with its chevron to read up to ten lines. Click an alert to open that exact
iTerm2 pane. An alert disappears by itself once you open its session or the
agent starts new work. **Show message text in alerts** is on by default; turn
it off to keep session text out of macOS notifications.

In **Settings → General → Notifications**, choose or preview a shared sound
for Reply ready, Needs you and Quota warning. Silent keeps that event's banner
quiet. The picker includes local agent sounds and macOS sounds.

The menu shows the remaining quota and reset time for each limit window.
For Codex it intentionally shows only the main account limits; separate
model-specific limits such as Spark are omitted.
Detailed usage data remains available in **Statistics**.

## Menu View

Click the menu-bar icon or press `⌘⇧I` to toggle the status view.

Under **Options → Integrations**, Lens opens in the terminal selected in
**Settings → General → Open terminal in**. Choose **System Default** or
**iTerm2**. Grist opens in the default browser. Fleet can start an installed Grist on its default
loopback port when it is closed.

Click a connected provider's row and choose **Launch in Terminal** to start its
CLI under that account. The action uses the same terminal setting and keeps the
default account for future commands.

**Options → Statistics** has Token Spend and Quota & Usage tabs below the shared
provider filters and `7d`, `30d`, `90d`, and all-time ranges. Option-click a chip
to see one provider. Token Spend includes summary cards, By provider with each
provider's share of selected tokens, Models, Days and Activity. Kimi reads `wire.jsonl`
under `~/.kimi-code/sessions` and legacy `~/.kimi/sessions`; Qwen reads JSONL
chat records under `~/.qwen/projects/*/chats`. Refresh scans retained logs;
opening Statistics or changing chips uses the cache. **Options → Logs** contains
scan diagnostics and current app issues. API prices are not
configured for Kimi and Qwen, so a total that includes them shows its priced part
as `≥ $…`. Kimi's quota windows appear under **Provider reports**. Local token statistics do not provide Qwen subscription quotas.
See [provider statistics](business/provider-statistics.md) for format support.

Click the chart icon on a supported Providers row to open **Quota history**.
Click it again to close the popover. The **Quota & Usage** tab in Statistics
starts with the same compact stack of quota overview, hourly quota and local
hourly tokens. The arrows next to the account name switch accounts. The
popover arrow follows the selected account's chart button. Use **Open in
separate window** from either view to keep the charts in a movable, resizable
window with its own account selection.

Claude, Codex and Kimi list their current limits together and
plot the primary account quota. A reported five-hour account limit appears on
the right of the summary row, with its reset time on hover. A current reading
appears when the primary window has no hourly history. **Weekly Quota / Account** and
Kimi's **Monthly Quota** follow the verified account and its reported cycle.
**Quota Usage** and **Token Spend** share a 3-, 5- or 7-day range and use the device's
time zone. Token Spend shows input, cache and output from the selected
provider's logs on this Mac. Account ownership is unknown for those records.
The account quota plot uses saved provider readings. The local token plot uses
the last scan's saved totals. A hatched bar represents a partial hour. Hover
brightens the selected hour on both hourly plots. The normal Refresh action
updates the local cache incrementally. Control-click Refresh in Statistics and
choose **Rebuild Local Token History** to read all retained local journals again.
Hover over a plot to open a card with measurements beside the cursor, or select a token
category to fit that plot's scale to the chosen series. The quota overview shows
the daily budget, observations and the projection based on average pace since
the cycle began.
The 24-hour projection and quota bars appear as measurements accumulate.

Choose **Claude** for local Claude Code tokens, input/cache/output breakdowns,
standard API-equivalent estimates, models, daily totals, and Activity. This reads
`~/.claude/projects` including subagent transcripts, with repeated content-block
usage counted once per API message in each file. It covers history retained on
this Mac, independently of your current login. Unknown model prices show no
estimate; estimates exclude tool charges and pricing premiums and are not
subscription bills. Click refresh to scan your history for the first time.

On the **Codex** tab:
The all-time Total comes from the signed-in ChatGPT account, with its Estimate
extrapolated using the blended API-equivalent cost per token in local logs.
Days, Activity, and the `7d`, `30d`, and `90d` totals and estimates use active and
archived local sessions. Each event belongs to the day from midnight to midnight
in the computer's current time zone, including daylight-saving changes. This
shows today's recorded activity even when account daily reports are delayed.
Daily history covers logs retained on this Mac. Input, Output, cache, reasoning,
Models, Events, and Files also use local logs. `Account` and `Local` badges
identify the source. Click refresh to include new activity or rebuild daily
aggregates after changing the computer's time zone.

The dashboard scrolls vertically to the final Activity block. The heatmap uses
separate month grids with centered abbreviated labels and spacing, an exact
date/token hover popover, and horizontal scrolling for long histories. The two tables scroll their rows only
vertically without horizontal scrolling. Days omits dates with no activity. On
each hover, the total-token help
cycles through 15 approximate comparisons with well-known English fantasy and
science-fiction books or complete series. The same help explains that Total is
all model-read Input plus generated Output, including repeated cache context and
reported internal reasoning—not only text typed by the user. Total, Input, and
Output each show their own comparison in a separate paragraph. The window
resets to its compact size and opens centered on the visible screen.
The summary uses one three-column grid: Estimate sits above Sources in the first
column, while Total spans the two columns above Input and Output. Both rows use
equal card heights. The period selector sits under the refresh information at
the upper right.

Opening Statistics performs only a lightweight account-usage sync and never
starts a session-log scan. Manual refresh remains
available, and Settings can enable a low-priority daily refresh at a chosen
local time (12:00 by default). Unchanged Codex and Claude session files are reused from an
incremental local cache.

## Quit

Choose **Quit** from the menu.

## Releases

Published versions are available from
[GitHub Releases](https://github.com/RoTorEx/ai-fleet/releases). Each release
will contain a native macOS application ZIP for Apple Silicon plus its SHA-256
checksum. Historical releases may also contain Intel builds. New releases require
Apple Silicon; explicit historical Intel versions remain installable when their
assets exist. The application is ad-hoc signed; it is not currently notarized by
Apple.

Install or update the latest release from Terminal without `sudo`:

```bash
curl -fsSLo /tmp/ai-fleet-install.sh \
  https://github.com/RoTorEx/ai-fleet/releases/latest/download/ai-fleet-install.sh
sh /tmp/ai-fleet-install.sh
```

The default destination is `~/Applications/AIFleet.app`. Pass `--system` to
select `/Applications` when the current user can write there, or
`--version MAJOR.MINOR.PATCH` to install one exact release.

Update failures appear in the top Status with a **Retry update…** action.
Version checks use the public release redirect without a GitHub API token.
Choose **Update…** in the menu to download the newest compatible release,
verify its SHA-256 checksum, bundle identity, version, and code signature,
replace the installed application, and relaunch it. Updates do not bypass macOS
quarantine or Gatekeeper.

Maintainers prepare a release locally and publish it through the tag-triggered
GitHub Actions workflow:

```bash
make release
make release-push
```

`make release` prompts for the exact `MAJOR.MINOR.PATCH` version, verifies the
repository, updates `AppBundle/Info.plist` and `CHANGELOG.md`, creates a release
commit, and adds the annotated `vMAJOR.MINOR.PATCH` tag. `make release-push`
pushes `main` and the tag; CI builds, verifies, and attaches the release assets.

## Kernel sync

```bash
make vibe-kernel-set
make vibe-pull
```

## Security and privacy

AI Fleet reads credentials only from the local paths documented above and sends
them only over HTTPS to the corresponding Kimi, Moonshot, or ChatGPT endpoint.
It does not log tokens or include them in status messages. The Kimi fallback
configuration is restricted to the current macOS user when the app loads it.

Before publishing or contributing, run `make public-audit`. See
[`SECURITY.md`](SECURITY.md) for the credential boundary and vulnerability
reporting guidance.

## Account connections

Codex and Claude terminal logins with confirmed identities import on Refresh.
Disconnect keeps credentials and history; **Add Account → Import** explicitly
restores an intentionally removed native terminal login.
A second account's Sign in uses an isolated credential home. A wrong browser
identity or failed login preserves the previous connection. After successful
sign-in, use Switch to select that connection for ordinary commands.

Local signing and menu data contracts: [monitoring and builds](docs/contracts/menu-monitoring.md).
