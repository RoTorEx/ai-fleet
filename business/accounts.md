# Shared accounts and global provider login

An AI Fleet account is a labelled identity with a stable Greek badge (the first ten are α, β, γ, δ, ε, ζ, η, θ, ι, κ) and
zero or one association with each supported provider. A badge can group Claude,
Codex, Kimi, Qwen, Antigravity, GLM and Grok. Labels are app metadata.

## Account model and interface

A Greek badge identifies one real account, independent of provider or credential
storage. The menu's Providers tab groups provider rows under their account's
badge and name, and an account folds to one line there; Settings and the menu's
actions name a connection as `Provider (badge)`. One account may connect several different providers but
may contain at most one connection for each provider. Inside an account the Providers tab lists working
connections first and unavailable ones after them. Internal fallback metadata
is not a visible account and consumes no Greek badge. Letters express the
user's order: the first account is α, the next β, and so on. A new account takes
the next letter after the last; dragging an account in Settings → Accounts
renumbers every account to its new position, and removal closes the gap. Profiles,
logins and selections are keyed by account ID, never by letter.

Settings → Accounts lists every account as a block: drag handle, letter, name
(and email when it differs), then its connected providers with status and their
Sign In/Switch/Sign Out buttons. Add Account asks for an email and optional name,
and may connect a provider immediately or import a confirmed terminal login. Each
account's Connect Provider menu lists its unconnected enabled providers. In
Add Account, a unique matching email and a new provider connect that provider
to the existing account without changing its badge or name. Edit…
renames it (email only while no provider is connected). Remove Account… and
Disconnect… always ask for confirmation. Cancel creates nothing. Existing account IDs, associations, and labels remain
stored when hidden; provider visibility controls do not log out or delete data.

Codex saved authorizations belong to these same account IDs. There is no separate
user-facing profile list, Native/CLI account row, or second account editor. Each
Codex row's Sign in starts a private browser login for that account while
preserving standard terminal credentials and other account logins. Expected email
must match the authenticated email before quota or tokens are attributed to a
badge. The standard CLI credentials may supply read-only measurements to the
uniquely matching account until its independent login is connected. Once a saved
login is attached, its state controls that account, including explicit sign-out.
[Codex authorization](codex-profiles.md) owns isolation and storage details.

All providers use the same Switch action and [next-launch contract](provider-switching.md).
The action changes only that provider's default command account. In next-launch-only mode running agents continue under their existing credentials.
Codex and Claude stopping modes follow [Switch recovery](switch-recovery.md). New launches use native isolated homes;
Sign in remains a separate action and never silently changes the default. The
→ mark means default for the next launch, falling back to observed native identity
before integration. Independently measured accounts keep their own colors/limits.
The Providers tab orders accounts strictly by Greek badge and, inside an account, providers by tool name.
The [menu contract](../docs/contracts/menu-monitoring.md) owns folding and its remembered state.

Codex Save current login retains existing authorization without repeating browser
login. Its adapter and guarded internal recovery path are documented in
[Codex authorization](codex-profiles.md). Switching through the UI never invokes the old shared-file replacement; its
process policy determines whether it waits for or stops bound consumers.

The menu's Limits summary counts connections with current reported quota, not
signed-in accounts. A signed-in provider without a measurement is excluded;
stale and unknown measurements are excluded too. A current exhausted (0%) quota
is still reported data and counts. For two measured Codex accounts and an
authenticated Claude without quota, the summary reads `2/3 loaded`.
Account login progress, cancellation and errors appear beneath that provider's
own row, never as an unscoped banner beneath the application version. Each
message retains its account badge, including after a failed login completes.

Codex's shared cached credentials can change while an existing CLI, IDE or
app-server process still holds the previous identity. On subsequent refresh,
Codex may reject that process with the account-changed token error. Repeating
login does not retarget its already-running conversations. AI Fleet previously
allowed this transition without checking processes and deleted `auth.json`
directly on sign-out; those were app-side gaps, even though native Codex also
reports the same failure without AI Fleet. The user's October 28 incident
showed this error after account switching and a successful fresh request after
old processes exited. That supports the stale-process explanation, without
establishing the exact order of every overnight failure.

Changes to the shared CLI login remain protected internally by a conservative
current-user Codex process check. Account-specific browser logins do not change
that shared login and do not require terminating existing agents. Stopping Switch policies and manual process controls require explicit confirmation. Codex refresh
tokens are single-use, so spending a saved copy's older token signs the standard
login out. Whenever the standard home holds an account's identity, that home is
the only refresh consumer for it, whatever Fleet remembered: quota reads, explicit
launches and the terminal environment all use it, and the saved copy is only
checkpointed from it. While the standard login cannot be read (Codex may be
rewriting it), measurement waits, an explicit launch refuses, and terminals keep
their last routing; none of them falls back to the saved copy.
Login/logout and account-usage reads are exclusive within each credential home;
browser login additionally serializes the localhost callback across homes.
Login allows 600 seconds and logout 30 seconds. Cancel and app termination stop
only Fleet's owned authentication child. Failure never claims a completed login.
Account sign-out removes only that account's independent saved authorization;
removing account metadata preserves its credential directory and history.


Claude removes the native `Claude Code-credentials` Keychain item,
`~/.claude/.credentials.json`, and only `oauthAccount` in `~/.claude.json`.
Kimi and Qwen remove monitored file-backed credentials. When Qwen Code's
settings select an API-key provider, Sign out refuses before touching anything and
points to `/auth` in Qwen Code: deleting OAuth files would leave the key working
and remove a dormant subscription login. Kimi also clears Fleet's fallback API
key. An inherited `KIMI_API_KEY` blocks sign-out until removed and the app
restarted. Redirected credential paths are rejected. External API keys and
stores outside these integrations remain outside local sign-out. Supported
browser-capable CLI login runs directly. Antigravity uses the CLI's ACP browser
login. Qwen sign-in uses `/auth` inside Qwen Code; Sign in only shows that
instruction, in Settings and in the menu's ⓘ card. GLM uses a connection-specific
API key saved to Keychain.

Status checks read only one native default connection per provider, regardless
of the number of registered identities. A reported email matches a unique label
case-insensitively. A confirmed login with a new email registers a new badge
and provider association. Duplicate email labels are ambiguous: no badge is
marked current and no row is given that quota. The provider summary still shows
the native status. With no reported email, status belongs to the native-default
connection’s existing owner as a label fallback, without claiming verified
identity. The single native Qwen login can use an explicit connection to one
labelled account as its scope. If several labelled accounts connect Qwen, the
unassigned native link retains the status until the connection is unambiguous.
Historical manual selections do not determine status or login.

Authentication and limit measurement remain independent internally. Each menu
row has exactly one leading mark. Provider rows and legend marks use one
12 pt medium monospaced font, matching the provider name's size. The right arrow
is the down-arrow glyph rotated, with no scaling or context-specific size.
The provider-name font owns the mark's layout height and baseline, including
when empty. Glyphs may extend outside that slot inside the shared provider page;
they never enlarge a row or shift neighboring providers:

- ↓ the lowest positive current quota among signed-in accounts selected for
  the next provider command; this also identifies that provider's current account;
- → any other signed-in current account, including single-account providers.
  Current means the account the next ordinary provider command uses after
  terminal integration, not the identity of existing processes;
- no mark on any other connection with current limits (including 0%);
- × sign-in required; ? limits unavailable or unknown.
Unavailable marks win over arrows. Saved signed-in accounts that are not selected
never receive an arrow. Switch is hidden for the signed-in current account in
both the menu and Settings; another saved login remains switchable.
Claude's provider color and lowest-quota comparison use its tightest
account-wide window. Model caps such as Fable display their own percentage
and window color.
Any connection without current limits is gray, even if its CLI reports a configured login; a missing measurement never
looks ready. The exception is a short HTTP 429 pause: while the last successful
reading is at most 30 minutes old, the row keeps its color, mark and place among
its provider's accounts. A rate limit says nothing about the account, and
greying the active account and moving it below other providers for a few
minutes read as a failure. Older readings turn gray as before. Quota summaries,
alerts and the Lowest recommendation still treat the paused reading as stale. The pause note still appears in the ⓘ card, but
as information: it does not light the ⓘ or the menu-bar indicator. Quota rows sit in shared columns (period, right-aligned remaining,
reset) indented slightly inside the provider name; the reset date keeps a clear
gap from the value. An unavailable row shows its short reason on one line.
"Login status unknown" means the login check gave no answer; "Sign in required"
means the CLI confirmed no login. Provider blocks are separated by one equal
spacing, never lines; a block grows only by its own content.
The provider name and badge form one target (the mark is excluded): hovering it
highlights it, and clicking it opens a native menu anchored below the name, so a
second click on the name closes it. The menu lists the email, then the plan in
parentheses, a separator, Sign in or Sign out, then Switch to (Set up connection
for setup rows).
Remove… follows Switch directly in the provider-name menu and remains available
when Switch is hidden. The native menu can extend below the Providers panel. Choosing
Remove… opens a confirmation above the panel, which stays open after Cancel or
Remove. Confirming removes only that provider link through the same scoped
disconnect flow as Settings. It preserves credentials, history and running
sessions. An explicitly removed native link stays removed
across refresh and restart; an explicit native import or reconnect restores it.
Removing the last saved connection leaves a setup row for an enabled provider.
Every Providers row shows its account scope in parentheses. The setup row shows
`(Unassigned)` until connected to a labelled account.
There are no per-row ellipsis buttons or overlapping hover popups. Saving the
current terminal login stays in Settings → Accounts; a failed sign-out is
retried with the same Sign out.
Row-level notes are not shown under rows: important notes (quota notices,
sign-in/switch failures, terminal rehash) appear in the Status section of the ⓘ
card. ⓘ pulses red for errors and orange for warnings (static under Reduce
Motion) and stays still otherwise. The card ends with an Accounts section in Greek badge order: each
badge with its email and a bullet per provider with its plan. Sign-in progress
with Cancel stays in the header detail line. Login actions retain actual
authentication state. Account-specific errors cannot borrow another account's limits or tokens.
Old shared session history is not split by badge.

The header status reflects AI Fleet's monitoring lifecycle: Active while periodic
monitoring is enabled, Paused after monitoring stops. Authentication of a named
account appears as a detail line below it; a manual refresh (button or ⌘R)
spins the Refresh icon; the 60-second quota poll and the refresh on open stay quiet. Provider measurement problems belong to their own rows and never become an
unscoped app error. The `measured/saved` count counts current measurements; the
footer names the last provider check. Account authentication errors remain under
their named provider.
Expired or missing access is described without the generic "sign in again"
suffix; the account's existing Sign in action remains available.

Claude Code renews an account's access token (about eight hours) only while a
session uses that account, so a saved account nobody uses would lose its limits
a few hours after its last session. When a signed-in Claude account's access
token has expired, Fleet renews it the way Claude Code does, in the store the
quota reader used (the profile's Keychain item or its `.credentials.json`):
- The Keychain item is the one Claude Code itself uses: its service and the
  account `$USER` (or the login name; `claude-code-user` when that has characters
  Claude Code rejects). The quota reader looks it up the same way.
- It takes Claude Code's own refresh locks (`<config dir>/.oauth_refresh.lock` and
  the legacy `<config dir>.lock`), refreshes their timestamps every five seconds
  while it works, never takes over a live lock, recovers one left without a
  heartbeat for over 60 seconds (as proper-lockfile does), and removes each only
  while it is still its own.
- Under the lock, before spending the refresh token, it proves the save works by
  writing the item back unchanged: the real destination, its permissions and its
  size limit (the secret goes hex-encoded on one `security -i` stdin line, never
  in argv; a redirected credential file is refused).
- It then sends that refresh token to Claude's token endpoint and saves only if it
  still holds the locks and the item still carries the exchanged token. The reply
  is merged into the latest record, so every other field survives. The item is
  re-read just before the save; a login removed in the moments between that read
  and the write could be restored, which is the remaining gap.
- The exchange runs detached from the refresh cycle. Account sign-in and sign-out
  wait for it, and Quit waits up to 45 seconds for it while no new exchange
  starts: once a token is spent its replacement is saved.
- Running sessions re-read the item before renewing, so they pick up the new token.
- It tries at most once per account every five minutes. A refresh token Claude
  rejects with `invalid_grant` is remembered by fingerprint (one preference key
  each), also across restarts, and never sent again. The row then reads
  `Limits access expired · sign in again`, and Settings offers Sign in again next
  to Sign out while the native login itself stays signed in.

## Storage and preservation

- `fleet.accounts` and `fleet.nextBadge` store labels, stable IDs, and provider
  associations. A `globalAssociation` connection is metadata with a unique row
  ID and no custom configuration directory. Badge indexes are positions and are
  renumbered on reorder and removal.
- Exactly one native-default connection per provider is retained unless its link
  was explicitly removed (`accounts.dismissedNativeProviders`). Removing an
  account keeps an existing native fallback or moves the link into the unassigned
  fallback when it has room. If the fallback has a separate scoped link, the
  native link stays removed until explicitly imported. Removing an account
  never creates a labelled replacement card. Legacy `fleet.selections` is
  retained for recovery, but is not the active-login source.
- Existing isolated paths, credential files, session history, and legacy Claude
  profile metadata remain intact. They are not polled or launched by this UI.
  Removing metadata does not delete credentials. Internal scoped readers and
  command generation remain covered by compatibility tests for recovery.
- Native selectors are `CLAUDE_CONFIG_DIR`, `CODEX_HOME`, `KIMI_CODE_HOME`, and
  `QWEN_HOME`. Global login removes inherited values without writing shell
  startup files or bypassing native policies. Explicit Codex save retains credentials; selecting a default updates only the next-launch preference.
- Claude’s native Keychain service is `Claude Code-credentials`. Native auth
  status and OAuth quota checks retain the existing hashed account/credential
  cache keys, cooldowns, no-redirect requests, and token secrecy. Polling rules
  are owned by BUSINESS.md. A changed native identity cannot reuse another
  subscription’s quota cache.
- Codex reads native `~/.codex/auth.json`; JWT email/plan are display hints, not
  proof of authorization. Keychain-only/ephemeral storage remains outside this
  reader. Kimi retains native credential refresh and balance fallback. OAuth
  `400 invalid_grant` means the saved refresh token is no longer accepted and
  requires sign-in; it is not a network error. Rate limiting, server failures,
  malformed responses and transport failures retain their distinct quota reasons.
  Failed refreshes preserve the saved credentials. Qwen
  reads the native subscription and legacy OAuth token records. Qwen quota is
  available only for an Alibaba Model Studio Token Plan key, through the Bailian
  CLI (see [Provider quota](provider-quota.md)); other Qwen logins remain unsupported.
- `codex.activeAccountID` tracks the saved checkpoint of the standard credentials.
  It follows the identity in the standard home and never decides on its own which
  copy refreshes.
  `codex.nextLaunchAccountID` mirrors the account selected in CodexLaunch/default.json;
  it never claims that already running processes changed identity.
- `codex.sharedLimitSnapshots` retains only confirmed numeric windows, email and
  measurement time for a uniquely matched shared-login account. After a global
  account change, these remain explicitly historical: unknown authentication,
  stale quota, gray rows, no Lowest/count/alerts, and no account token attribution.
  They survive restart but are discarded when identity metadata changes or the
  account is forgotten. No credentials are copied or reconstructed.
- Alerts retain the existing global-provider scope, with connection and
  reported account/organization identity. Independently measured profiles may
  display quotas without becoming that global notification source.
- The Codex Usage dashboard keeps the standard global scope. Its Accounts view
  compares independent monitoring profiles using only provider-reported totals;
  old common local history is not attributed to them.

Upgrading from a build with Gemini CLI drops that provider's links and launch
selections from Fleet's active accounts. Account identities, other connections,
and Gemini CLI credential and history files are preserved.

## Verification

GlobalAccountsTests covers observed login overriding legacy manual selection,
case-insensitive matching, new-email discovery, ambiguous labels, restart and
association removal, no quota leakage, native login commands, and preservation
of legacy credential files. Scoped reader/command compatibility tests remain.
CodexAuthenticationTests protects process detection, fail-closed preflight,
non-launch/non-mutation on refusal, native command/environment selection,
login-renewal/auth exclusion, preserved status after refusal, pending/cancel,
failure/timeout/retry and saved history. Real corporate browser/SSO login requires the user’s authentication and is not
established by fixtures; development checks do not change live provider login.

## Verified connections and isolated reauthentication

For Codex and Claude, automatic native-login import requires signed-in status and
an observed nonempty email. Email matching trims whitespace and ignores case.
Unknown identity, duplicate labels and conflicting known organization/workspace
identity do not bind or receive another account's measurements. Explicitly detached
or removed provider/email pairs persist in accounts.dismissedImports; Refresh and
restart do not recreate them. Import login explicitly removes that suppression.
Other providers retain their existing matching behavior.

Connection metadata optionally records verifiedIdentity. Old records retain their
IDs, badges and paths and acquire identity only after observation. A connected
account's email cannot be edited into another identity; disconnect first. Names
remain editable. First verified login may fill an empty email.

Account-targeted Codex and Claude Sign in uses a separate candidate credential
home. Claude prefills the selected account's email when one is known. If the
browser returns a different account, Fleet identifies the mismatch and asks the
user to select the expected address. Pending home UUIDs persist across failed retries. A verified matching result
changes the connection's profile pointer without moving its files. Claude Keychain
selectors therefore retain the exact native login path. Failure, cancellation,
wrong identity or lost association cannot replace the previous connection.
Credentials and history in the previous home are retained. Sign in does not change
the existing command selection; Switch explicitly selects the refreshed connection.

ProviderLaunchProfile.credentialHomeID and CodexMonitoringProfile.credentialHomeID
are optional UUIDs; absent values retain legacy account/profile directories. Codex
launch selection uses the credential-home UUID, while ownership markers retain the
real account UUID. New paths remain inside existing protected provider roots.

Disconnect forgets that association and its command selection. Remove
account does so for its connections; neither performs logout or terminates sessions.
Sign out remains a separate native operation. Authentication and removal respect
the existing Switch/busy guards. Real-account acceptance is deferred until after
design and does not block subsequent technical stages.

Menu visibility and measurement counts follow the [monitoring contract](../docs/contracts/menu-monitoring.md).

The selected palette is option 03, Amber / Vermilion, from the user's color
comparison. Light glass uses warning #915400 and critical #A12D24; dark glass
uses warning #FFB347 and critical #FF665B. Thresholds and quota meaning stay
unchanged. Provider names, marks, values, legend, menu-bar attention and other
warning/error messages share the same semantic tokens; provider identity/chart
colors remain separate. Appearance variants preserve each selected color family.
