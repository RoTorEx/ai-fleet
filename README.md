# AI Fleet

AI Fleet puts coding agent sessions and account quotas in the macOS menu bar.
Find a running session by project, check which agent needs your input and jump
back to its iTerm2 pane.

## Try AI Fleet

On an Apple Silicon Mac running macOS 13 or later, download the app from
[GitHub Releases](https://github.com/RoTorEx/ai-fleet/releases/latest).
Follow the [installation and signing notes](#releases), then open AI Fleet
and select **Agents**. Start an interactive coding session in iTerm2 and
click its row to return to the same pane. Jump requires Automation permission.

To build and test from source, install Xcode and stable Rust, then run

```sh
git clone https://github.com/RoTorEx/ai-fleet.git
cd ai-fleet
make check
```

## Provider status

- **Kimi** — Kimi Code usage from `~/.kimi-code`, falling back to Moonshot API balance.
- **Codex** — remaining usage percent from the ChatGPT backend.
- **Claude** — remaining 5h/7d subscription quota and native sign-in.
- **Antigravity** — Google login, plan when available, and remaining quota by model group and period.
- **GLM** — remaining Z.ai Coding Plan quota and reset times for a connected API key.
- **Accounts** — shared α/β/γ badges across providers; email and plan on hover.

No dock icon. AI Fleet monitors and opens native sign-in for each provider’s global login.

## Requirements

- macOS 13 (Ventura) or later
- Swift 5.9 or later

## Agents

The **Agents** tab groups live Codex, Claude, Kimi, Qwen, Grok and Antigravity sessions
by project, with filters, collapsible groups, observed statuses and working
indicators. Its list scrolls only when the menu reaches 90% of the visible screen.
Click a row to open its exact iTerm2 window/tab/split; the overview stays open.
Escape or an outside click closes it. The engine ships inside the app; installed
releases need no separate tool or Rust toolchain. Source
builds also need the current stable Rust toolchain. iTerm2 discovery and Jump
use macOS Automation permission. For activity, enable **Settings → General →
Magic → Enable Python API** in iTerm2. Fleet uses this local API directly.
Project metadata may require Documents access.

Only local interactive sessions in iTerm2 are supported. Codex, Claude, Kimi, Qwen and Antigravity
all report live status (Working, Approval, Question, Blocked, New reply, Idle) and redacted
approval/question context from their bound transcripts and screens. Grok remains discovery-only
with its own Unknown filter rather than an invented Idle state. CLI updates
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

This builds `~/construction_side/ai-fleet.noindex/dist/AI Fleet.app` and verifies
the bundle before preparing the replacement. It waits for the running app to
quit, replaces `/Applications/AI Fleet.app`, and launches the new app.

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

### Antigravity

Install the CLI with `brew install --cask antigravity-cli`. With **agy 1.5.22** or a
compatible newer release, connect an account in **Settings → Accounts** and use
**Sign in with Google** to create its own Antigravity login. **Switch** makes
that account the login plain `agy` uses in every terminal; Fleet keeps the
previous login in its own account first. Use **Launch in Terminal** on an
account row to open a specific account without switching.

The Providers tab shows each account's five-hour
and weekly percentages and reset times. The Gemini pool uses `5h` and `7d`.
For example, `5h (Claude)` is the five-hour quota shared by Opus and Sonnet.
Inside `agy`, open `/usage` to see the same groups. Automatic reads are spaced
at least five minutes apart.

**Sign out** clears the selected saved login or opens the CLI's `/logout` flow
for an imported native login. **Remove** disconnects the account from AI Fleet
and keeps its login and sessions. Use **Import Antigravity** in Accounts to link
the native login again.
See [Antigravity integration](business/antigravity.md).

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

Use **Switch** (from the account dropdown or the `ai-fleet` CLI) to change the default for new ordinary commands, including `codex resume`, in terminals that load AI Fleet's shell hook. **Launch in Terminal** opens one session with that account and preserves the default. Switching is always **Next launch only**: running sessions keep the credentials they started with. To stop or force-quit running processes manually, use the **Processes** tab.

AI Fleet never changes `PATH`, shell startup files or provider executables:
`codex`, `claude` and the other commands always run the vendor installation.
Switch reaches terminals only through each CLI's documented home variable
(`CODEX_HOME`, `CLAUDE_CONFIG_DIR`, `KIMI_CODE_HOME`). Add this line to your own zsh configuration once:

```sh
[[ ! -r "$HOME/Library/Application Support/AI Fleet/Shell/ai-fleet.zsh" ]] || source "$HOME/Library/Application Support/AI Fleet/Shell/ai-fleet.zsh"
```

Sourcing `ai-fleet.zsh` also provides the `ai-fleet` CLI helper directly in your shell:

```sh
ai-fleet status                # accounts, vendors, limits, reset times and what new sessions use
ai-fleet status --json         # the same as JSON; --emails adds account emails
ai-fleet use codex b           # switch Codex to β and update current shell immediately
ai-fleet claude a              # shorthand for `ai-fleet use claude a`
ai-fleet agy work@example.com  # switch Antigravity Keychain login by email or badge
ai-fleet switches              # the local record of switches: when, from, to, how and who asked
```

A badge only ever means that badge: without one clear match nothing is switched
and the choices are listed. A switch changes new sessions only; running agents
keep their accounts. Typed in your own terminal, the command switches at once;
when an agent or a script runs it, the switch waits for your confirmation in
the app. Agents can read the same status and ask for a switch
through the MCP server, where every switch waits for your confirmation in the
app: see [the command and MCP contract](docs/contracts/command-and-mcp.md).

Before each prompt the hook exports the selected accounts' homes and unsets
them again for a native default, so open terminals follow a later Switch at
their next prompt. A value you export yourself is left alone, and running
programs keep the environment they started with. Without the line, Switch is
saved but terminals keep the native default; Launch in Terminal still works.
Credentials stay account-specific while history, settings, instructions and
skills remain shared. Each Codex home has its own background server.

**Processes** lists recognized Codex, Claude, Kimi, Qwen, Antigravity and Grok
processes, including detached servers and helpers. Use
**Stop**, **Force Quit**, or **Stop all background processes…** after reviewing
the confirmation. The app verifies process identity and checks exit.

The menu shows each account's remaining 5h/7d limits in aligned columns. One
mark leads a row when it says something: → a signed-in current account,
↓ the lowest positive quota among signed-in current accounts, × sign-in required
and ? limits unavailable (gray even with a configured CLI login). Other saved
logins have no arrow. Switch is hidden for the current signed-in account in
both the menu and Settings. Important account notes
appear in the Status section of the ⓘ card.
The Providers tab groups providers under their account. Click an account row to
fold or unfold it: accounts in use start unfolded, and the menu remembers what
you fold or unfold by hand, also after a restart. A folded account still shows
its providers with their marks and low-quota colors.
The header shows whether AI Fleet monitoring is Active or Paused, with Refresh
(⌘R) and Options (⋯) on the right. Click the
Providers, Agents and Processes tabs or use ← / → to switch. Providers displays a
`measured/saved` count such as `1/6`.
Options contains Integrations, Logs, Settings (⌘,) and Quit (⌘Q).
The footer shows the
last refresh and the version. Hover ⓘ next to the status for the legend, which groups
Monitoring, Quota (normal/low/critical), Access (ready/sign in/unavailable),
Marks and Keys.
A wrong browser email is reported instead of showing another account's quota.

Claude and Kimi use the same **Switch** behavior: the next ordinary provider
command uses the selected account and running sessions keep the login they started with.
Sign in is separate. New profiles
need their own native login. Complete Qwen sign-in inside its CLI. Explicit directory/API-key/remote
invocations keep their native scope. See [Provider switching](business/provider-switching.md)
for adapter boundaries and verification coverage. Provider visibility
hides rows without deleting logins or metadata. Hover an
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

**Agent session alerts** follow the same scheme across Codex, Claude, Kimi, Qwen and Antigravity:
a type glyph (✋ approval, 💬 question, ⛔ blocked, ✅ reply ready), the provider and the project in
the title and the session name on the next line. The text reads as a short dialogue or redacted
approval/question preview, ending with the window and tab. Click an alert to jump straight to that
exact iTerm2 pane, switching Spaces and moving the pointer onto the window's display if needed.
Alerts disappear automatically once you view the session's pane in iTerm2, the agent returns
to idle or starts new work, or after the configured **Auto-clear agent alerts** timeout
(default **10 min** for all agent alerts). Quota and sign-out banners replace previous banners
in place, withdraw on reset/re-login, and auto-clear after **Auto-clear quota alerts**
(default **30 min**). Fast turns under 15 seconds skip `✅` banners, and you can toggle
**Notify when a reply finishes** or **Show message text in alerts** independently in Settings.

In **Settings → General → Notifications**, choose or preview a shared sound
for Reply ready, Needs you and Quota warning. Silent keeps that event's banner
quiet. The picker includes local agent sounds and macOS sounds.
If the active macOS Focus silences Fleet, add AI Fleet under its Allowed Apps
to receive banners during that Focus.

The menu shows the remaining quota and reset time for each limit window.
An hourglass in the time column shows a signed-in account's available one-time
resets. Fleet reads them from Codex, Claude, GLM and Grok when the account's
source returns them. `—` means the balance is unknown. Hover over the hourglass
or count to see expiry dates and reported reset types inside the menu.
Click the provider name to open its account actions.
The hourglass turns yellow when a reset has less than five days left.
For Codex it intentionally shows only the main account limits; separate
model-specific limits such as Spark are omitted.
[Reset sources and eligibility](business/provider-quota.md#one-time-quota-resets)

## Menu View

Click the menu-bar icon or press `⌘⇧I` to toggle the status view.

Under **Options → Integrations**, Lens opens in the terminal selected in
**Settings → General → Open terminal in**. Choose **System Default** or
**iTerm2**. Grist opens in the default browser. Fleet can start an installed Grist on its default
loopback port when it is closed.

Click a connected provider's row and choose **Launch in Terminal** to start its
CLI under that account. The action uses the same terminal setting and keeps the
default account for future commands.

AI Fleet keeps no usage statistics: no token history, quota history, cost
estimates or statistics window. **Options → Logs** lists current app issues. See
[Provider quota](business/provider-quota.md).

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

The default destination is `~/Applications/AI Fleet.app`. Pass `--system` to
select `/Applications` when the current user can write there, or
`--version MAJOR.MINOR.PATCH` to install one exact release.

An update needs nobody at the Mac. The installer asks the running AI Fleet to
quit the way its own Quit command does, so a login renewal already sent is
saved first; running agents are separate programs and are not touched. It then
replaces the app, starts it and checks that it stays up. If the new version does
not start, the previous one is put back and started again. A running app that
does not quit within a minute stops the update with nothing changed.

Maintainers prepare a release locally and publish it through the tag-triggered
GitHub Actions workflow:

```bash
make release
make release-push
```

`make release` accepts `VERSION=MAJOR.MINOR.PATCH` or prompts for the exact numeric bundle version, verifies the
repository, updates `AppBundle/Info.plist` and `CHANGELOG.md`, creates a release
commit, and adds the annotated `vMAJOR.MINOR.PATCH` tag. `make release-push`
pushes `main` and the tag; CI builds, verifies, and attaches the release assets.

## Security and privacy

AI Fleet reads credentials from the configured provider's local login or
Keychain. It sends them over HTTPS only to that provider's endpoints.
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

## License

[MIT](LICENSE)
