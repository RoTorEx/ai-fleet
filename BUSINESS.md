# AI Fleet Product Rules

AI Fleet is a native macOS menu-bar session manager for AI coding agents on
this Mac: it shows each provider account's current quota, switches accounts for
new provider commands, and lists and jumps to live agent sessions. It keeps no
usage statistics (no token history, quota history or cost estimates; see
[Provider quota](business/provider-quota.md)). It does not proxy prompts or
bill users.

## Actors and flows

- The developer sees live local provider sessions in the Agents block under
  the providers of the main menu, reviews them and jumps to an exact iTerm2 pane without
  closing the overview. [Agents](business/agents.md) owns this integration.

- A local developer reads quota state from the menu and receives threshold
  notifications for individual provider windows such as `5h` and `7d`.

## Invariants

- Enabled-provider visibility, saved-connection measurement counts, typed quota
  failures and reset states follow the [menu monitoring contract](docs/contracts/menu-monitoring.md).
  The first ten stable account badges are α β γ δ ε ζ η θ ι κ.

- Greek letters identify real accounts. One account can own several providers,
  with at most one connection per provider. Provider rows and Settings
  use the same `Provider (badge)` identity. Internal credential homes and the
  standard CLI login are not separate visible accounts. Connect provider chooses
  an existing or new account before login; hidden providers retain stored data.
- Each Codex account can keep an independent saved browser login. Its quota
  remains available when another account signs in, without changing the
  authorization of running terminals. Expected email must match before quota is
  attributed. A matching standard CLI login may supply read-only data until an
  independent login is attached. [Saved Codex login](business/codex-profiles.md) owns storage.
- Provider installation, login, and quota support are separate states. Claude
  login comes from the CLI's structured `auth status` result, never from
  `.claude.json` settings. Qwen follows `security.auth.selectedType` in its
  `settings.json`: an API-key type is signed in when its key is configured,
  otherwise Fleet reads the native subscription and legacy OAuth token records. Expired access without a refresh token requires sign-in.
  Qwen's local check does not validate credentials with the server. Confirmed
  missing login reads `Sign in required` in both Settings and the menu; failed
  or unrecognized local checks read `Auth status unknown`. A Qwen Code key on an
  Alibaba Model Studio Token Plan (a `token-plan.*.aliyuncs.com` endpoint) shows
  the plan's monthly quota as `1m`, read with Alibaba's Bailian CLI command
  `bl usage token-plan` under its own console login; Fleet stores no Bailian
  token. Without the CLI or its login the row names the missing step. Other
  Qwen logins read `Signed in · quota unsupported`. See
  [Provider quota](business/provider-quota.md#qwen-token-plan-quota). Claude subscription quotas reuse that CLI profile's OAuth token
  from its credentials file or its profile-specific Claude Code Keychain item.
  Tokens stay in memory and are never logged; credentials are removed only by an explicit local Sign out action.
  Requests go to Anthropic's usage endpoint and, to renew an expired access token of an idle account, to Claude's
  OAuth token endpoint (see [Accounts](business/accounts.md)); neither follows redirects.
  The main `five_hour` and `seven_day` windows display remaining percentages
  and reset times using the existing quota and notification rules. Missing or
  invalid measurements never become 100% remaining. API-key login or unavailable
  OAuth credentials show the reason limits cannot be loaded; quota/network errors
  stay distinct from missing login. Reported weekly model caps have their own
  windows. Paid extra usage is outside this integration.
- The provider header has a read-only count and expiry card for one-time quota
  resets. Codex, Claude, GLM and Grok can report these when the configured
  account and source are eligible. Each provider's regular quota reset dates
  keep their own meaning. [Reset sources](business/provider-quota.md#one-time-quota-resets)
- Gemini uses native file-backed Google OAuth and the CLI’s Code Assist model
  quota endpoint. Its email/plan and quota belong to the measured login home; API/Vertex
  and encrypted OAuth monitoring are unsupported. A refresh token or cached
  email cannot establish signed-in status: expired/unconfirmed credentials read
  Sign in required with ?, a gray row and no availability count. A selected
  next-launch default remains separate from authentication state.
  Only successful server identity verification confirms auth; explicit credential
  rejection uses ×. Token renewal stays with the native CLI. [Gemini](business/gemini.md) owns its auth, endpoint, model-bucket,
  request-gating and error rules.
- Antigravity CLI, the successor of Gemini CLI, is a separate provider. Fleet
  verifies each saved or native Google login and reads the CLI's built-in usage report
  for five-hour and weekly quotas. The default Gemini pool shows the period
  alone. Other pools show their model family in parentheses. Fleet can start
  Google's browser sign-in through the CLI's Agent Client Protocol. Fleet checks
  the CLI's file-backed storage before using an isolated login. Switch chooses
  the default for Antigravity launches from Fleet. Ordinary `agy` commands use
  the native login. Launch in Terminal opens the chosen account's verified login.
  Remove disconnects the link until the next explicit import or sign-in.
  [Antigravity](business/antigravity.md) owns these rules.
- GLM shows Z.ai Coding Plan quota for each explicitly linked API key. Its
  [monitoring contract](business/glm.md) owns credential storage, account
  attribution and reported quota windows.
- Opening the menu or Settings refreshes provider status so a login completed
  outside AI Fleet is picked up without waiting for the next periodic poll.
- Accounts are provider-independent labelled identities with stable α, β, γ
  badges. Menu rows sort by tool name, then strictly by Greek badge within each tool.
  Switch changes the provider-wide default account used by ordinary CLI launches
  or, for Antigravity, by new launches from Fleet.
  The → marker identifies the default account for the next provider command after
  terminal integration, or the standard credential account before setup. Selection changes the launch preference; next-launch-only mode retains running
  sessions. Codex and Claude additionally support explicit stopping policies
  described in [Switch recovery](business/switch-recovery.md).
  Shared credential replacement remains a guarded internal recovery path.
  Launch in Terminal is an independent action. It opens the selected row's CLI once
  in the configured terminal and preserves the global default account and running sessions.
  Independent saved Codex logins retain their
  own quota and normal colors. Signing into one does not switch running sessions
  or change their shared CLI authorization. Claude, Kimi, Qwen and Gemini use account-specific launch profiles under the
  [universal Switch contract](business/provider-switching.md); Qwen has no Switch; native browser login
  remains separate. Shared Codex credential replacement stays blocked while Codex runs. Explicit,
  confirmed Stop/Force Quit controls are available in the Processes tab,
  independently of account selection.
  Management stays in Settings → Accounts: draggable account blocks in Greek-letter
  order with their providers, Add Account, and confirmed removal. Small parenthesized
  badges follow the provider name; clicking the name opens email, plan and
  account actions below it; hovering highlights it. One leading mark per row:
  ↓ current account with the lowest positive quota among current accounts,
  → other signed-in current accounts, none on other saved logins, ×/? unavailable.
  Switch is hidden for an already current signed-in account in both menu and Settings.
  For another eligible account it stays visible when terminal integration needs setup.
  Legacy isolated files and metadata remain preserved. See
  [Accounts](business/accounts.md) for matching, ordering and storage rules.

- Quota notifications title the account and the crossed threshold, for example
  `🪫 Codex A · 25% left` (`🔋` above 25% left, where a drained battery would read
  as an alarm), and name the exact window in the subtitle; no separate
  remaining value follows the threshold. When the provider supplies a reset
  timestamp, the body shows both the compact time remaining and the exact local
  reset time, so the alert is glanceable without losing precision; otherwise it
  says the reset time is unknown. Clicking a quota alert opens Providers.
  Each threshold fires once per quota window, rearms when that window resets above
  it, and threshold-setting changes clear every provider/window notification marker.
- Unexpected sign-out is a separate macOS notification for an enabled provider.
  A confirmed login arms it for that credential source, including a saved
  account not selected for commands. It fires once when a later check confirms
  the login is lost. A newly confirmed login rearms it. A quota cooldown,
  unavailable check, account switch, or explicit sign-out observed by Fleet
  does not fire it. The banner uses the provider and account badge, and a click
  opens Settings → Accounts. The notification has its own sound choice.
- Codex quota status shows only the account's main `rate_limit` primary and
  secondary windows. Model-specific `additional_rate_limits`, including Spark,
  are intentionally ignored; they must never stand in for a missing main 5h
  window. If Codex returns the main 5h window again, the existing primary/secondary
  parsing displays it automatically. The Codex account header shows the available
  one-use reset count. Hovering over the hourglass or count reveals each reported expiry. [Provider quota](business/provider-quota.md#codex-reset-credits)
- All windows follow the current macOS light or dark appearance.
- The menu header starts with Active/Paused and ⓘ, followed by Refresh (⌘R) and
  Options, whose icons use the same muted color. The Providers tab below carries
  `measured/saved` (for example `1/6`: saved accounts
  with a current limit out of all saved accounts of enabled providers) and the
  Agents and Processes tabs show their counts.
  General settings can hide rows that require sign-in in the Providers tab.
  The switch is off by default. Accounts with an unknown login stay visible.
  Sign-in progress and errors add one detail line below it; a manual refresh spins the
  Refresh icon (scheduled quota polls stay quiet) instead of replacing the status.
  Integrations opens the installed Lens in color in the terminal selected in
  General settings or Grist in the default browser. The terminal choices are
  System Default and iTerm2. System Default follows the handler for shell
  command files. Grist starts on demand at its local port if
  needed. Each integration stays disabled when its executable is unavailable.
  The native Options menu contains the Integrations submenu, Logs,
  Settings… and Quit in that order. Only Settings and Quit display keyboard shortcuts in
  this menu. Logs shows current app issues.
  The menu grows to 80% of the screen's visible
  height, after which only the active tab scrolls (header, tabs and footer never scroll). The menu has no Update command. The footer shows
  `Last refresh` on the left and the version on the right. The legend is not
  permanent: hovering the status indicator shows it as a card over the menu,
  grouping Monitoring, Quota, Access, Marks and Keys under aligned titles.
- The menu is a borderless panel below the menu-bar icon: no arrow, no open or
  close animation, 12 pt corners and the native menu glass on macOS 26+ (menu
  blur with a hairline outline on older systems), matching native menu-bar
  menus. Clicking the icon again closes it. The panel owns the surface; menu content does
  not draw a second background or rounded panel. Outside clicks close it by
  default; General can turn that off so it stays open until Esc, the icon or the
  shortcut. Esc always closes it. Quota availability counts current measurements independently of
  login. Account notes and errors live in the status card's Status section; missing
  limits use ? and gray even when a CLI login is configured. See Accounts for the full contract.
- Remaining-quota color states in the compact menu are red at `10%` or below,
  amber above `10%` through `25%`, and normal above `25%`.
  Thresholds compare the measured percentage before formatting the display.
  The boundaries make the warning band more visible before an account becomes
  critically low; they apply consistently to both provider rows and individual
  quota windows.

## Decision-bearing defaults

- General → Monitoring sets the automatic quota interval from 1 to 10 minutes
  in whole-minute steps. The 1-minute default keeps quota state timely. Slower
  polling reduces background requests and delays new measurements and alerts.
  A changed interval reschedules the active timer. Claude's automatic requests
  have a five-minute floor. [Saved Codex logins](business/codex-profiles.md) keep
  their minimum interval. All enabled accounts with a verified zero balance
  have a 20-minute interval between automatic quota requests. This applies to
  account limits and Kimi's pay-as-you-go balance. Antigravity uses the
  20-minute interval only when every measured model group has an exhausted
  window. While a group can still run, its five-minute polling floor applies.
  A model-only cap such as Fable does not set the account's interval.
  Passing the reported reset time does not shorten the interval.
  A verified positive balance restores normal polling.
  Manual Refresh requests current limits for all enabled accounts, including
  saved logins, and bypasses the automatic interval. Concurrent requests and
  repeated checks of the same login during the same Refresh share one result.
  HTTP 429 pauses quota updates even during Manual Refresh.
  Retries double from `300 seconds` up to `3600 seconds` (one hour), and a later
  server `Retry-After` deadline takes precedence. A missing/zero/invalid header
  never causes immediate repeated requests. Automatic intervals and HTTP 429
  cooldowns survive app restart for the same credential. Claude and Codex show
  their last successful quota with its measurement and retry times while paused.
  Stale quota cannot generate threshold alerts or become the Lowest recommendation.
  Successful updates clear the retry state. A 429 also starts a two-hour caution
  period for that credential: after the pause, automatic checks run every
  `15 minutes` instead of every 5, and another 429 restarts the period. The
  provider's own CLI polls the same endpoint with the same credential, so
  Fleet backs off instead of competing; Manual Refresh is not slowed. Tests in `ClaudeQuotaPollerTests`
  protect request counts, cancellation, restart, recovery, and account isolation.
- Claude's local auth check runs off the UI thread and times out after
  `10 seconds`, terminating the owned CLI process so a hung check cannot stall
  subsequent provider refreshes. This bound is shorter than the polling period;
  timeout is an unknown auth state, not proof that sign-in is missing.
  Fleet reuses a verified Claude identity for up to `300 seconds` when the same
  profile and native executable still have the same unexpired OAuth credential
  in the same source. The credential is re-read before reuse. Login, logout,
  server rejection, expiry, a changed credential or manual Refresh require native
  verification. One shared slot bounds the native Claude and Codex quota workers
  while HTTP polls retain independent account concurrency.

## Code map

- Quota and notifications: `Sources/AIFleet/StatusService.swift`
- Claude subscription usage: `Sources/AIFleet/ClaudeQuota.swift`
- Gemini model quota and native OAuth: `Sources/AIFleet/GeminiQuota.swift`
- Antigravity model quota and Keychain sign-in: `Sources/AIFleet/AntigravityQuota.swift`
- GLM Coding Plan quota and keys: `Sources/AIFleet/GLMCodingPlan.swift`
- Local login detection: `Sources/AIFleet/LocalProviderAuth.swift`
- Shared accounts, provider connections, and launch: `Sources/AIFleet/Accounts.swift`
- Next-launch provider selection and isolation: `Sources/AIFleet/ProviderTerminalLaunch.swift`
  and [Provider switching](business/provider-switching.md)
- Claude configuration/Keychain selectors: `Sources/AIFleet/ClaudeProfiles.swift`
- Account management inside Settings: `Sources/AIFleet/UI/AccountsSettingsView.swift`
- Refresh preferences: `Sources/AIFleet/AppSettings.swift`
- Removal of storage left by earlier statistics: `Sources/AIFleet/StatisticsRemoval.swift`
- User interfaces: `Sources/AIFleet/UI/*`

Warnings and errors replace the menu header's ⓘ with an amber or vermilion
exclamation mark in a circle. The menu-bar Fleet icon also shows a static,
color-matched exclamation mark, including while the menu is closed. Both use
the same current status notes, with errors taking precedence over warnings;
info-only notes do not request attention. Details remain in the existing status
card, with no additional error banner. Resolved process blocking clears after
an authoritative process recheck, without selecting an account automatically.
