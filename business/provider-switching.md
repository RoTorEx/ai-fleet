# Provider-independent account switching

## User contract

Switch changes the provider-wide default for future ordinary CLI commands in
terminals that load Fleet's shell hook. Codex and
Claude additionally support explicit wait, graceful-stop and force-quit policies;
[Switch recovery](switch-recovery.md) owns their scope, defaults and deadlines.
Next-launch-only mode retains existing sessions and credential homes. Other
providers retain next-launch-only behavior. For Antigravity the selection
applies to the launch command in Fleet's options menu. Sign in connects a
login and Sign out remains separate.

Qwen has no Switch: a single Qwen login is expected, and an API-key setup in
Qwen's `settings.json` is not per account. Qwen keeps Sign in and Launch in
Terminal, and a stored Qwen selection never exports `QWEN_HOME` to the shell.

Launch in Terminal is a separate, one-off action. It starts the native CLI for a signed-in Codex, Claude, Kimi,
Qwen, Gemini or Antigravity row with a bound login. It uses the General setting
for the terminal and leaves the default account and running sessions in place.
The launcher rechecks Codex and Claude identity and keeps Kimi, Qwen and Gemini
inside the chosen credential home. Antigravity rechecks the linked login's
email and opens the corresponding saved or native profile.

The default selection and lowest-quota recommendation are independent. Neither
quota measurement nor account sign-in changes the selection automatically.

## Command integration and adapters

**Invariant: switching never changes how or from where a provider executable
runs.** Fleet adds no `PATH` entries, command shims or wrappers and edits no
shell startup file. `which codex` and `which claude` always resolve to the
vendor installation, which keeps its own updates. Shell selections use the
CLI's documented home variable. Antigravity uses the installed CLI's per-launch
profile options through Fleet. In 1.7.11 Fleet shims went
first in `PATH`; together with another `codex` launcher each skipped only
itself, so they exec'd each other forever and `codex` never started.

Every shell selection change rewrites
`~/Library/Application Support/AI Fleet/Shell/launch.env` (mode 0600) with one
`KEY=absolute-path` line per non-native selection. A native default writes no
line. App launch also writes the hook `Shell/ai-fleet.zsh`. The user sources it
from their own zsh configuration; Fleet shows the line but never writes it. The
hook runs before every prompt. It exports only the listed home variables, ignores
anything else in the file, and records each exported value in an
`AI_FLEET_SET_<KEY>` variable. On a later prompt it updates or unsets only values
it set itself, including values inherited from a parent shell. A value the user
exported or changed is left alone. Running programs keep the environment they
started with. The hook marks `Shell/.hook-loaded` the first time it loads. Until
then, Switch explains the setup line and still saves the selection.

Ordinary commands therefore get no Fleet-side identity validation, session
marker or argument injection. The native CLI reports a missing or expired login
in the selected home. Launch in Terminal keeps those checks. On launch, Fleet
removes the retired shims (only files carrying its marker in
`~/.local/share/ai-fleet/bin` and `~/.local/bin`) and the exact `~/.zlogin`
PATH line. The legacy `--fleet-codex` and `--fleet-provider` entry points run the
native CLI unchanged. Redirected credential paths still fail validation.

The Codex adapter is owned by [Codex authorization](codex-profiles.md). Other
adapters store no-secret selection records under
~/Library/Application Support/AI Fleet/ProviderLaunch/<provider>.json and profile
metadata under terminal.providerProfiles/terminal.providerSelections preferences.
Account IDs must be UUIDs or the reserved legacy `default` ID. A migrated
labelled account can retain `default`; its Sign in and Switch use the same
validation as other accounts. Directories are derived locally, never accepted
from a selection file. Arbitrary names and path fragments remain invalid.
The configuration root for an independent account is
~/Library/Application Support/AI Fleet/ProviderProfiles/<provider>/<account-ID>.

- Claude uses CLAUDE_CONFIG_DIR directly. Native Claude handles the matching
  profile-specific Keychain login; Fleet never clones another Keychain entry.
  Its original default home keeps the selector unset: explicitly supplying even
  ~/.claude changes the Keychain service and would hide the existing login.
- Kimi uses KIMI_CODE_HOME directly. Config and OAuth storage remain native.
- Qwen uses QWEN_HOME directly. Explicit QWEN_RUNTIME_DIR stays an intentional
  override; normal profile launches keep their native runtime under that home.
- Gemini uses GEMINI_CLI_HOME as a parent directory: its actual files are under
  <parent>/.gemini. The quota reader uses that same actual directory.

If an observed signed-in native email uniquely matches the account, its existing
home can remain that account's source. Otherwise a separate profile is prepared.
No existing credential is copied and Switch does not claim that a fresh profile
is signed in. Native CLI sign-in may be required on its first launch. A native
Claude account identity that has changed externally is rejected before dispatch.
Other integrations retain their own identity-validation limits.

Explicit authentication/directory environment overrides and explicit server
management commands retain native scope; Fleet never silently replaces a user's
chosen custom backend or remote-server connection. Help/version/update commands
remain available independently of account selection. Ordinary API-key overrides
are intentional native authentication, not another Fleet subscription login.

## Login, history and measurements

Claude and Kimi browser login run the unmodified native CLI with the selected
private home and sanitized authentication overrides. Fleet always starts Kimi
login with `--region global` for `kimi.ai`; there is no site chooser. The native
CLI writes that region’s config and credential slot, which quota monitoring
then reads from the same home. Existing other-region credentials are preserved,
never relabelled as global credentials. The current default is not
changed. Cancel sign-in in Accounts or Cancel in the menu stops the native login
started by Fleet. A failed or cancelled login cannot replace an existing profile
association. Gemini
completes interactive native sign-in on the first command after Switch;
Fleet does not create a terminal for that step. Real browser/SSO completion is
not established by fixture tests.

Known session/history/skills paths reference existing native data when available.
Existing independent files are preserved. Authentication files, Claude's mixed
account settings, and provider-specific authentication configuration are never
linked or copied across accounts. Independent account settings remain native;
this is not a promise that every provider-specific preference is shared. Codex
has the broader explicit shared-state contract documented in its adapter.

The quota loop measures private connections independently. At most two private
Claude accounts are checked at the same time, after the standard-login phase.
Claude's quota endpoint uses a five-minute automatic minimum per isolated
login, or 20 minutes when its account balance is zero. Manual Refresh rechecks
all saved logins that aren't in a server cooldown. Fleet checks local CLI
authentication before reusing a cached quota response. Claude's
native status and Gemini's server identity must match an expected email before
quota is attributed. Qwen remains local-auth-only with quota unsupported. Kimi's
reader retains its documented format/identity limits; isolated launch support
alone does not establish compatibility with every new credential format.
Measurements for another identity are suppressed, never reassigned. A global
refresh or sign-out cannot overwrite an independently measured account's limits.
Authentication changes join earlier refreshes so a token refresh cannot restore
credentials after a private sign-out.

Terminal session markers bind PID and start identity. Private login/logout refuses
while that home has a registered live consumer; ordinary Switch remains allowed.
Sign-out clears only the selected profile. Removing an account clears its default
selection before forgetting metadata, while preserving credentials/history.

An explicit `CLAUDE_CONFIG_DIR` in a shell selects that Claude profile without
changing Fleet's next-launch default. Each independently opened iTerm2 tab,
split or window must use the intended iTerm2 profile or set the variable itself.
Existing shells keep their inherited environment.

## Verification and sources

ProviderTerminalLaunchTests runs the same Switch contract for all four adapters
with synthetic accounts and a live task-owned process, verifies unchanged old
process environment, per-provider persistence, Gemini's parent-home distinction,
explicit overrides, unchanged credentials/settings and identity-safe measurement.
CodexTerminalLaunchTests covers the Codex adapter. Installed checks verify command
resolution, native version passthrough and the Switch action. These do not prove
cross-account model execution or browser sign-in for every provider. Qwen is not
installed on the current verification Mac.

Primary contracts:

- [Claude environment variables](https://code.claude.com/docs/en/env-vars)
- [Kimi environment variables](https://moonshotai.github.io/kimi-code/en/configuration/env-vars.html)
- [Qwen settings and directories](https://qwenlm.github.io/qwen-code-docs/en/users/configuration/settings/)
- [Gemini configuration](https://geminicli.com/docs/reference/configuration/)

The installed Claude, Kimi and Gemini entry points were inspected. Gemini's
getGlobalGeminiDir appends .gemini to its environment-selected parent; treating
GEMINI_CLI_HOME as the credential directory itself would monitor the wrong login.
