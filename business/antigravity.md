# Antigravity CLI integration

Google moved consumer Gemini CLI accounts to Antigravity CLI in June 2026.
[Google's deprecation notice](https://developers.google.com/gemini-code-assist/docs/deprecations/code-assist-individuals)

Fleet identifies this provider as `antigravity`. Installation detection looks for `agy` or `antigravity`.
the Homebrew cask `antigravity-cli` installs `agy`, a wrapper around a binary
named `antigravity`. Its data lives in `~/.gemini/antigravity-cli`.

Session discovery, activity and alerts belong to [Agents](agents.md). This
module owns sign-in state and quota.

## Sign-in and identity

- Antigravity keeps its native Google sign-in in the login Keychain, service `gemini`,
  account `antigravity`. go-keyring writes it as `go-keyring-base64:` followed
  by Base64 of a JSON record with `token.access_token`, `token.refresh_token`,
  `token.expiry` and `id_token_email`. Fleet reads it through
  `/usr/bin/security`, the way it reads Claude's Keychain login. The item was
  written through that tool, so reading it raises no Keychain prompt.
- The access token lives for one hour. The CLI can renew it when reading
  usage. Fleet reads the login again after this command and verifies the account
  with Google before publishing the result. A changed account discards the
  observation. If renewal leaves an expired login, the row reads
  `Open agy to renew sign-in` for the native login or a scoped sign-in hint
  for a saved profile.
- No item (exit code 44) is signed out. Malformed data is unknown.
- Google can accept a login and still refuse the account with `Eligibility
  check failed: Your current account is not eligible for Antigravity. Verify
  your account to continue.` The row then reads `Google account needs
  verification`; the owner completes the browser verification the CLI links,
  for example by opening **Launch in Terminal** for that account. Sessions of
  that account fail the same way until then.
- `id_token_email` is a local display hint. Google OAuth userinfo verifies the
  actual email before quota is attributed.
- Tokens stay in memory and are never logged or stored in preferences.
  Redirects are rejected, so a bearer token cannot follow another host.
- **Sign in with Google** starts `agy acp` and asks for its advertised
  `oauth-personal` method. The CLI writes a file in a fresh Fleet profile. Fleet
  waits up to **600 seconds**, then stops its own authentication process. Cancel
  closes that process. Fleet adopts the profile after Google verifies the
  expected email. A failed, cancelled or wrong-account sign-in keeps the
  preceding connection. Older CLIs can sign in interactively with `agy` and
  import their native login.
- **Switch** makes the chosen account the native login, so plain `agy` in any
  terminal opens it. The CLI has no environment variable that selects a
  profile, and Fleet adds no wrapper, so Switch replaces the Keychain item
  (service `gemini`, account `antigravity`) with that account's login:
  1. Fleet reads the current item. The login it holds is saved first into its
     owner's Fleet file profile, which Fleet creates when that account only had
     the native login. A login that belongs to no Fleet account is never
     replaced; Switch asks to connect it first.
  2. Fleet writes the chosen account's saved login with `security -i`, which
     reads the command from standard input so the token never appears in the
     process list, and `-U`, which keeps the item the CLI created. It reads the
     item back and accepts only the expected email.
  3. Every account now has its own file profile. Quota for each comes from
     that profile; the Keychain item is the copy plain `agy` uses.
  Sessions already running keep the login they started with. An account
  without a saved login must use **Sign in with Google** first. A Fleet store
  for any home other than the user's own keeps the item in memory, so tests
  never touch the real login.
- **Launch in Terminal** on a row opens that account without changing the
  selection. It checks the login before starting the installed CLI.
- **Sign out** clears only the selected Fleet file login after earlier quota
  reads finish and the profile has no live Fleet session. For an imported
  native login it opens Antigravity's `/logout` flow in the configured terminal.
  The Keychain item belongs to the CLI.
- **Remove** disconnects the provider from the account. Refresh and restart
  respect the removal. **Import Antigravity** or an explicit successful sign-in
  restores the link. The CLI keeps its credentials and session history when a
  link is removed.

### File-backed profiles

The app data directory is `ProviderProfiles/antigravity/<uuid>/antigravity-cli`
under Fleet's Application Support directory. The CLI owns its owner-only
`antigravity-oauth-token` file, settings and conversations. Fleet passes
`--gemini_dir` and `--app_data_dir` to TUI and usage commands and their hyphenated
forms to ACP. It supplies `AGY_CLI_FORCE_FILE_TOKEN_STORAGE=1` only to these
scoped invocations and clears inherited authentication overrides.

The file storage option is a CLI implementation detail. Fleet verified it
with version 1.5.22. It requires the CLI's reported app data directory and
storage mode to match before starting separate login or accepting scoped
usage. Fleet checks the imported native account through Keychain separately.

## Quota contract

For saved profiles Fleet reads `agy usage --json` using the selected app data
directory. For the native login it reads `agy -p /usage --output-format json` using the detected native
executable. Version 1.5.20 is the first version verified here to return a
structured built-in report with zero model turns. Fleet enables slash commands
for this invocation so a user's print-mode preference cannot turn the command
into a model prompt. Older versions keep the HTTP reader described below.
The child inherits the app environment, including the login home where the CLI
reads its settings. Set `FLEET_TEST_LIVE_ANTIGRAVITY=1` for the opt-in Swift
test to exercise the signed-in native reader with an in-memory polling schedule.

The source is `command.data.groups[].buckets[]` in a successful `usage` report
with zero turns. Each group has separate five-hour and weekly windows. Each
valid remaining fraction in [0, 1] becomes a percentage. A missing fraction
is unmeasured, an explicit zero is exhausted, and the Unix epoch is an
unspecified reset. Disabled buckets are omitted. Groups keep their reported
order, with the short window first. An exhausted week blocks only that group's
short window.

The current report gives dates for individual quota windows. Antigravity
shows a dash in the menu's one-time resets column while the CLI supplies no
one-time reset count.

The default Gemini pool, including its Orchestrator variants, shows `5h` and
`7d`. Opus and Sonnet share the qualifier `(Claude)`. These labels also apply
to previously saved readings. Families come from the group's membership
description. A group that reports Claude and GPT members shows `(Claude, GPT)`.
The qualifier uses the same style as `7d (Fable)`. Hovering a long qualifier
shows its full label. Rows follow the [Providers menu layout](../docs/contracts/menu-monitoring.md#menu-data).

If the CLI supplies no membership list, the group name
identifies the quota pool. A failed optional plan lookup leaves valid native
quota visible. [Google's usage panel](https://antigravity.google/docs/cli/commands/usage)

### Older CLI versions

Antigravity CLI 1.5.15 calls `https://daily-cloudcode-pa.googleapis.com` and
Fleet uses the same host. These are the CLI's internal endpoints, not a stable
public API, and only reads are made:

1. `v1internal:loadCodeAssist` gives the plan (`paidTier` or `currentTier`) and
   the project. Both are labels; a failure other than 401 or 429 does not stop
   the quota read.
2. `v1internal:fetchAvailableModels`, with the project when known, returns a map
   of model id to details. Each model carries `displayName`, `disabled` and
   `quotaInfo` with `remainingFraction` in [0,1] and `resetTime`.

The response shape comes from the API descriptors embedded in the 1.5.15 binary
(`FetchAvailableModelsResponse`, `ModelDetails`, `QuotaInfo`) and from the
endpoints its log shows it calling. The tested personal Google login passed
identity verification and returned HTTP 403 for the quota request. The native
CLI listed models and completed a headless prompt for that login. Successful
quota responses have fixture coverage.

Rules:

- A model without `quotaInfo`, or with a fraction outside [0,1], is omitted
  instead of shown as 100%. A disabled model is omitted.
- The response is proto3 JSON, which leaves out a zero. A `quotaInfo` with a
  reset time and no fraction is therefore a spent quota, 0%. A `quotaInfo` with
  neither is no measurement.
- Thinking levels of one model, `Gemini 3.8 Flash (High)`, `(Medium)` and
  `(Low)`, draw on one quota. When they report the same percent and reset time
  they are one line named without the parenthetical; when they differ, each
  keeps its line.
- Model names take their own line above the bar. Lowest uses
  the lowest model. Threshold notifications track each window separately.

### Polling

Automatic requests for the same profile and hashed access token share a result. While any
measured group has quota in all its windows, the next automatic request is
eligible after five minutes. Fleet waits 20 minutes only when every group has
an exhausted five-hour or weekly window. On older CLIs each reported model has
its own quota. This keeps threshold alerts current for groups that can still run.
Manual Refresh bypasses the automatic interval. HTTP 429 pauses requests for at
least five minutes and honors a later Retry-After, including during Manual
Refresh. The schedule and cooldown survive app restart for the same credential.
HTTP 401 requires sign-in. HTTP 403, 429 and server or network errors keep signed-in status only
when userinfo already confirmed the identity in that request. A failure never
produces measurements.

## Checks

AntigravityQuotaTests covers native groups, membership, zero and missing
measurements, reset sentinels, account verification, cooldown and an optional
plan lookup failing with HTTP 403. It also covers the ACP sign-in exchange and the Keychain record (live, expired, empty,
malformed, plain JSON), the renew hint, model decoding (joined thinking levels,
zero by omitted fraction, skipped models), the request flow with and without a
plan, a rejected token, the provider's place in the catalog and Processes,
and the native session and sign-out launch arguments. The menu and account
tests cover the available actions and removal through restart and import.
