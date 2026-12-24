# Project Changelog

Tracks real product and release progress.

## [Unreleased]

## [2.3.1] - 2026-12-24

- Fix the second "AI Fleet" that macOS listed while the app ran: the private session engine moved from `Contents/MacOS` to `Contents/Helpers`, so it no longer carries the app's identifier and Apple events addressed to AI Fleet reach the app.

## [2.3.0] - 2026-12-24

- Fix updating while AI Fleet runs: the installer's quit request was addressed to the app's identifier, which macOS could hand to the helper inside the app bundle, which never answers, so the app kept running and the update stopped with "quit the running AI Fleet app". The installer now asks the running process itself, and AI Fleet quits cleanly on the TERM signal, so later updates need no Apple events at all.
- The installer checks that the new version starts and stays up. If it does not, the previous version is put back and started again. It also quits and restarts only AI Fleet builds with the identifier it is installing.
- `ai-fleet status` now shows accounts by badge and name with their vendors, limits, reset times and what new sessions use; `--json` prints the same data, `--emails` adds account emails, and unknown options are errors.
- A badge letter given to `ai-fleet use` only ever means that badge and no longer falls back to the start of an email. Without one clear match nothing is switched and the choices are listed.
- The command switches through the same identity checks as the menu and says afterwards that running agents keep their accounts.
- Add an MCP server (`AIFleet --fleet-mcp`): agents can read accounts, vendors, limits and reset times without emails or login data, and can ask for a switch, which happens only after you confirm it in the app. No answer in two minutes means no switch.
- A switch that an agent or a script starts with the `ai-fleet` command waits for the same confirmation; your own terminal switches at once. **Settings → General → Ask before an agent switches an account** turns that question off until the app quits, and only the app can change it.
- Keep a local record of every switch: when, from, to, through the menu, the command or MCP, and who asked. `ai-fleet switches` prints it.

## [2.2.1] - 2026-12-23

- Add **Expand all** / **Collapse all** above the accounts in the Providers tab. The result is remembered like single folds.
- Let the menu grow with its content up to 90% of the visible height of the screen it is open on, measured on that screen. Below that nothing scrolls: no scroll bar, no movement under the wheel and no fade. Past it only the rows of the active tab scroll.
- Keep every folded account on one line, whatever it holds. When its providers do not all fit, the line keeps whole names, the providers in use and quota warnings first, and counts the rest as `+N`; unfolding shows them all.
- Fix saving a renewed Claude login to the Keychain: a save that succeeded could be reported as failed when its command was slow to be noticed, and each such case left a thread behind for the life of the app. The save now ends as soon as its command ends, a command that hangs is stopped, and the item read back decides whether the renewal was saved.
- Bound the wait for Antigravity's sign-in helper after it is stopped.
- When the installer cannot quit the running app, it now shows why the quit request failed.

## [2.2.0] - 2026-12-23

- Group the Providers tab by account: each account is a foldable row with its badge and name, and its vendors sit below it in the same rows as before. Accounts in use start open, the rest start folded.
- Show a folded account's vendors in one line, with the launch default marked and warnings for low quota, an expired login and a required sign-in.
- Remember which accounts are open or folded across menu openings and app restarts. A choice made by hand always wins.

## [2.1.4] - 2026-12-16

- Install provider CLI updates at once instead of waiting for running sessions to end: new sessions start on the new version, running sessions keep theirs, and a newer release can be installed again right away.

## [2.1.3] - 2026-12-10

- Rename the macOS app bundle to **AI Fleet.app** and set `CFBundleDisplayName` to `AI Fleet` (matching `AI Board.app`), with seamless migration from legacy `AIFleet.app` during install and in the `ai-fleet` shell function.

## [2.1.2] - 2026-12-10

- Remove the inline hover **Switch** button on provider rows so all provider actions stay inside the provider name dropdown menu.
- Move provider CLI update items to the bottom of the provider action dropdown menu (below **Remove…**).
- Remove the yellow full-row highlight on expiring one-time quota resets so only the hourglass icon turns yellow.

## [2.1.1] - 2026-12-10

- Auto-dismiss all agent notifications (`✅`, `💬`, `✋`, `⛔`) as soon as you view the session's iTerm2 pane (checked on every poll, not only every 5s screen read), and expire all agent alerts after **Auto-clear agent alerts** (default **10 min**).
- Auto-clear quota, sign-out, legacy `aifleet-drain-*`, and test notifications via a periodic delivered-notification TTL sweeper (**Auto-clear quota alerts**, default **30 min**), add 2% hysteresis to quota threshold re-arming, and clear delivered agent banners when agent alerts are turned off.

## [2.1.0] - 2026-12-09

- Add 1-click **Switch** button on hover in the Providers menu with toast confirmation, plus the `ai-fleet` CLI switcher in `ai-fleet.zsh` (`ai-fleet status`, `ai-fleet use <provider> <account>`, shorthand `ai-fleet <provider> <account>`) that updates the current shell immediately and syncs with the running app.
- Simplify account switching to a single **Next launch only** mode: remove `Wait`, `Stop gracefully`, `Force quit`, retired 1.7.x shims, the unused in-app updater, and legacy statistics cleanup. Manual Stop and Force Quit remain in **Processes**.
- Auto-checkpoint a uniquely matched native `~/.codex/auth.json` login during Codex Switch instead of requiring a manual Save Login step, and unify menu/Settings connection actions (restoring **Sign in again** for expired Claude credentials in the menu).
- Add full **Qwen Code** session monitoring and notifications (screen state detection plus bound `~/.qwen/sessions/<pid>.json` and `projects/*/chats/*.jsonl` transcript parsing for requests, replies, `ask_user_question`, and pending tool calls).
- Extract redacted approval prompt text across **Antigravity**, **Codex**, **Kimi**, and **Qwen** (and track Codex pending tool calls in transcripts) so `✋` approval notifications show the actual command or request instead of only the tab name.
- Fix cross-Space and cross-display notification reveal by skipping premature iTerm2 activation on background jumps, switching the target display's Space via SkyLight, raising the exact window with Accessibility fallback, and moving the pointer using fresh bounds.
- Reduce Notification Center clutter: add a **Notify when a reply finishes** toggle, auto-clear `✅` reply alerts after **10 minutes** by default (`5 / 10 / 30 min / Never`), skip `✅` banners for quick turns under 15 seconds, retire banners on `Idle`, replace quota and sign-out banners in place and withdraw them on quota reset or re-login, and prune orphaned banners on startup.
- Refactor internal architecture: split `StatusService` (`KimiQuota`, `CodexQuota`, `NotificationService`, `ProviderActions`) and `AIFleetMenuView` (`ProviderLimitRow`, `MenuChrome`, `MenuLegendView`, `FleetPalette`), unify polling cadence, and sync project documentation.

## [2.0.12] - 2026-12-09

- Make Antigravity Switch change the login plain `agy` uses in every terminal. Fleet keeps the replaced login in its own account first and never replaces a login that no Fleet account holds. The options menu no longer has a separate Antigravity launch item.

- Make the CLI update marks quieter: a small gray arrow and dot, and a faint clock while a requested update waits for running sessions.
- Keep a failed CLI update visible as `Retry … · failed` with its error instead of letting a later success hide it, and never run an update check during an install.
- Let sessions left on an already removed cask version stop delaying the next update of that cask.
- Show `Google account needs verification` for an Antigravity login that Google has not yet cleared, instead of `Limits unavailable`.
- Give a CLI install up to four hours instead of 15 minutes, so Homebrew is never stopped while it rebuilds dependents of upgraded libraries.

## [2.0.11] - 2026-12-09

- Show when a newer provider CLI is available: a blue arrow on that provider's rows and a dot on the options button. Update it from the row's menu or from **CLI Updates** in the options menu. Homebrew formulae update at once and keep the previous version for running sessions; casks and npm packages wait until the sessions using their files end.
- Offer **Launch Antigravity in Terminal** in the options menu only for a separate Fleet profile, not for the native login that plain `agy` already opens.

## [2.0.10] - 2026-12-04

- Read the last 24 lines of each supported pane through iTerm2's local API. Enable the Python API in iTerm2 to read activity.
- Reduce background polling work and reuse unchanged transcript metadata. Resolve Codex and Antigravity transcript ownership through macOS file descriptors.
- Prevent duplicate engine starts during menu reopening, pace quota checks, and refresh the process list periodically while its tab is active.
- Bound provider responses and local command output, protect credential refreshes, and validate release assets before replacing the app.

## [2.0.9] - 2026-12-04

- Recognize Qwen Code API-key logins when the model's base URL is blank and show the native Qwen status under its single linked account.

## [2.0.8] - 2026-12-04

- Remove Gemini CLI from provider settings, account actions, quota checks, Agents and Processes. Antigravity continues to show quotas for its Gemini model pool.

## [2.0.7] - 2026-12-03

- Show one-time quota resets and expiries for Codex, Claude, GLM and Grok when the provider reports them.
- Sign in to separate Antigravity profiles, switch the next launch from AI Fleet, and see each linked account's quota and reset times. Launch, sign out and remove work on the chosen account.

## [2.0.6] - 2026-12-03

- Fix Switch for Codex accounts migrated from the original default login. New terminal launches use the selected account while running sessions keep their existing login.

## [2.0.5] - 2026-12-02

- Show numbered Codex reset deadlines inside the menu, using the same material and compact time format as other menu details.

## [2.0.4] - 2026-12-02

- Show reset expiries only while hovering over the Codex hourglass or count. Clicking a provider name opens its account actions on the first click.

## [2.0.3] - 2026-12-02

- Show Codex reset expiries as soon as the pointer enters the account header.

## [2.0.2] - 2026-12-02

- Align each Codex account's one-use reset count with the quota times. Hover to see each expiry. The account row turns yellow when a reset has less than five days left.

## [2.0.1] - 2026-12-02

- Show each Codex account's available one-use resets and earliest expiry beside its name in Providers. Hover for the exact deadline or click the account name for the reported expiry dates.
- Show Antigravity's native `agy /usage` quotas as `5h` and `7d` for Gemini and `5h (Claude)` and `7d (Claude)` for a shared Opus and Sonnet quota. All provider rows align whole percentages and reset dates in the same columns.
- Keep checking Antigravity while any model group has quota, so an exhausted Claude or Gemini group no longer delays alerts for the other.
- Show live processes in Agents before iTerm2 finishes linking and reading activity. Resume large scans across polls, keep confirmed pane links through partial failures, and track alert freshness per session.

## [2.0.0] - 2026-12-01

- Breaking: Fleet is now a session manager for this Mac and keeps no usage statistics. The Statistics window, the chart button beside each provider, quota history, token and cost reports, the daily statistics refresh setting and the Codex account token reports are gone; the menu keeps each account's current quota.
- On first launch Fleet deletes what earlier versions stored for statistics (`usage-analytics-cache.json`, `usage-analytics-files-cache.json`, `weekly-quota-history.json` and the statistics preferences). Accounts, logins and quota polling are unchanged.

## [1.7.18] - 2026-12-01

- Codex: Fleet no longer signs the main terminal login out. Quota reads, account launches and new terminals use `~/.codex` whenever it holds that account, instead of a saved copy whose refresh token Codex has already replaced; while Codex rewrites its login, Fleet waits instead of falling back to the copy.

## [1.7.17] - 2026-11-30

- Second review: Claude renewal proves the save with an unchanged trial write before spending a token, uses Claude Code's exact Keychain item, recovers abandoned locks, survives Quit, and offers Sign in again after a rejected token.
- Approval banners hide whole quoted secrets, wait for the request's own text, and a second approval between samples replaces the first; transcript binding requires one distinct transcript; a failed window reveal is reported.
- Qwen: login and quota use the same route; quota reads run only the real Bailian CLI, honor its 429 on stderr and its profiles; the estimate also matches the auth type; Sign in shows its /auth instruction in the menu.

- Claude token renewal checks that the result can be saved before spending a refresh token, keeps Claude Code's locks fresh and only removes its own, merges into the latest record, finishes even when a refresh is cancelled, and remembers rejected tokens across restarts.
- Approval text hides likely secrets in commands and addresses; empty approvals wait only for a fresh sample and survive unreadable ones.
- Agents panel clicks again require the session's window to be in front; only notification clicks front a background window. Notification reveal looks the window up by its exact number.
- Qwen: quota reads skip the Bailian CLI updater, follow the exact selected endpoint, recognize a missing console login reported on stderr, and are scoped to the console login; the tokens-left estimate counts only Token Plan models; Sign out refuses while an API key is active; a retired Switch selection no longer marks the current account.
- A cached Claude reading shown during a brief 429 passes the same account identity check as a fresh one, and the post-429 pace never extends past its two hours.

## [1.7.16] - 2026-11-30

- Claude approval and question banners wait up to 9 seconds for their text instead of arriving blank, and sessions started through Switch show their text too.
- Clicking an agent notification while another iTerm2 window has focus now opens the session's window.
- Renew the expired access token of a Claude account no session uses, so its limits stay visible; Fleet uses Claude Code's refresh lock and credential store.
- A short 429 pause on the selected account no longer lights the ⓘ attention indicator; its note stays in the ⓘ card.

## [1.7.15] - 2026-11-29

- Keep a rate-limited account's last-known limits in place and in color for up to 30 minutes instead of greying it and moving it below other providers.
- After an HTTP 429, check that account's quota every 15 minutes for two hours instead of every 5, so Fleet stops competing with the provider's own CLI.

## [1.7.14] - 2026-11-29

- Hover the Qwen Token Plan percentage to see an estimate of the plan's tokens left, scaled from this Mac's Qwen Code usage; the value swaps in place without moving the row.

## [1.7.13] - 2026-11-29

- Show the monthly quota of a Qwen Code Alibaba Model Studio Token Plan key through Alibaba's Bailian CLI (`bl usage token-plan`), with install and sign-in hints when the CLI or its login is missing.
- Remove Switch from Qwen rows: one Qwen login is expected, and an API-key setup is not per account. A stored Qwen selection no longer exports `QWEN_HOME`.
- Detect Qwen Code API-key logins from `settings.json` instead of requiring qwen.ai credentials.
- Show the tool call a Claude approval asks for in its alert and Agents row, so approvals no longer arrive without text.
- Bring an alert's iTerm2 window and its Space forward when the alert is clicked, and move the pointer into it, even when macOS does not switch Spaces on activation.
- Stop treating Claude background-task notices, messages from other sessions and compacted-conversation summaries as user requests.

## [1.7.12] - 2026-11-29

- Switch accounts for terminals through each CLI's own home variable and a zsh hook you source yourself. AI Fleet no longer changes PATH, writes `~/.zlogin` or wraps provider commands, so `codex`, `claude` and the other CLIs always start their native installation.
- Remove the 1.7.11 command shims and `~/.zlogin` line on launch. They could loop endlessly with another `codex` launcher in PATH, so `codex` never started.

## [1.7.11] - 2026-11-29

- Keep Switch and one-off Launch in Terminal available as separate account actions.
- Offer one-time terminal setup from Switch when a native installer owns the command. Use Fleet's own command directory without replacing native commands.
- Prefill the selected address for Claude sign-in and report when the browser returns a different account.
- Keep removed account cards out of Settings when a native fallback already exists.
- Notify once when a confirmed account login is unexpectedly lost and open Accounts from the banner.
- Keep agent tracking and reply alerts working when iTerm2 has a window without a current tab.
- Poll exhausted accounts every 20 minutes, including after an app restart. Refresh requests current quotas across enabled accounts immediately when the server cooldown allows it.

## [1.7.10] - 2026-11-27

- Mark measured quota exhaustion with a red cross at 100% in the quota overview.
- Snap the cursor to nearby quota limit and daily plan crosses on weekly and monthly charts.
- Cancel a browser sign-in started by Fleet from Accounts or the menu.
- Remove the list of accounts from the menu legend and match the chart button hover to Refresh.
- Show the local scan cutoff when the Token Spend chart is empty.
- Set quota and agent polling intervals with sliders in General settings.
- Preserve fractional provider quota through history and display up to two decimal places without trailing zeros.
- Use native iTerm automation in the session engine and read panes only for observed agents.
- Reuse verified Claude authorization for unchanged credentials, serialize native quota CLI work, and load Codex token reports when Statistics requests them.

## [1.7.9] - 2026-11-27

- Show captured Kimi requests and replies in the shared agent notification format.

## [1.7.8] - 2026-11-27

- Launch a signed-in provider directly from its row in the menu. Use that account and the selected terminal for this launch while keeping the default account and running sessions.
- Poll two independent Codex or private Claude credential homes at a time. Share near-simultaneous reads of the same Codex credential and pause only the affected credential when the provider rate-limits it.
- Choose System Default or iTerm2 for new terminal integrations in General settings. Connect a new provider to an existing account directly from Add Account by entering its email.
- Order Options as Integrations, Statistics, Logs, Settings and Quit. Show the native shortcuts for Settings and Quit. Label the charts Weekly Quota / Account and Quota Usage (per vendor).

- Plot the Kimi monthly quota cycle with daily pacing, forecasts and saved account history while keeping the five-hour reading in view.
- Name the charts Weekly Quota or Monthly Quota, Quota Usage, and Token Spend. Connect changed readings across quota gaps with a dotted line and show both measurements on hover.

- Align weekly quota date labels and grid lines with local midnight while keeping the daily plan tied to the provider reset. Keep flat usage visible through gaps with matching readings and show the last known value when readings differ.
- Keep the Providers panel open and show a confirmation when Remove is selected from a provider action menu that extends outside the panel.
- Move Statistics and Integrations into Options, leaving Refresh and Options in the header. Show shortcuts next to Settings and Quit only and place Remove directly below the preceding provider action.

## [1.7.7] - 2026-11-26

- Open quota charts from Statistics or the Providers popover in a movable, resizable window with its own account selection.
- Browse quota accounts with arrows. The Providers popover follows the selected account's chart button.
- Add an opt-in setting to hide signed-out accounts from the Providers tab.
- Label past quota cycles between the navigation arrows and hatch the inactive part after an early reset.

## [1.7.6] - 2026-11-26

- Add direct Statistics and Integrations buttons in the menu header. Open Lens in Terminal or Grist in the default browser from Integrations.
- Pick, preview or mute global sounds for ready replies, requests for attention and quota warnings in General settings, including the local agent sound set.
- Keep each quota threshold and its percent sign together in Settings, with an aligned add control.
- Match the muted icon color across the four menu header controls.
- Show the Lens terminal interface in color when launched through Integrations.
- Keep Lens and Grist visible but disabled when their executables are unavailable.

## [1.7.5] - 2026-11-26

- Update local token history with metadata checks, streaming parsers, and verified append checkpoints. Offer a separate rebuild in the Statistics refresh menu.
- Mark partial hours with hatching, reserve brightness for the selected hour, and show when the local cache stops covering new activity.
- Keep the provider chart popover in one window while switching accounts and place it after measuring the chart stack.
- Offer 3-, 5-, and 7-day ranges in both hourly charts with a 7-day default, and match the active light or dark appearance.
- Group hourly filters above both hourly plots, and place dated cycle navigation above the weekly chart. Keep all saved quota observations across resets.
- Keep cycle arrows with the quota account selector and show the current or archived quota under the overview title.
- Show seven daily pace ceilings, reaching 100% on day seven. Mark observed early resets on archived cycles and dash the plan after the reset.
- Draw complete-hour average and median guides on both hourly charts. Show definitions in the legend and numeric summaries below the titles.
- Link the selected hour across the two hourly charts and brighten its bars. Keep weekly readings independent, and label partial-hour observations and local token scope.
- Keep observed quota use for a partial hour that contains a reset. Explain unscanned token hours and offer a local log refresh in the chart popover.
- Lead chart legends with their data source or cycle dates. Separate the hourly charts with window background spacing and show token shares in parentheses.
- Mark observed daily-plan crossings with a red cross and snap the weekly cursor within 60 minutes on either side of a crossing.
- Keep the hourly range and local token filters together above the hourly charts. Label the Statistics tab Quota & Usage and use softer light-mode chart surfaces.
- Show hover readings in bordered cards beside the selected marks. Match the vertical spacing across the three plots, align the info icons with the titles, and explain local token scope in the info legend.
- Use one summary line per chart. Show the current five-hour quota as a right-aligned percentage for providers that report it.
- Distinguish the weekly and trailing 24-hour quota forecasts, including when their lines overlap. Show both in the hover readout when available.
- Label both hourly charts every six local hours and keep the Statistics charts in place when switching accounts with different quota coverage.

## [1.7.4] - 2026-11-26

- Use the device time zone for chart hour bins, axes, reset times, and hover readouts.
- Give local token series distinct colors, show per-category counts on hover, and let each category use its own scale when selected.

## [1.7.3] - 2026-11-25

- Fit the quota overview, hourly quota and local hourly tokens in one compact chart group in the provider popover and Statistics. Use the same layout for Claude, Codex and Kimi, including current readings and unavailable history.
- Reveal each chart legend inside its plot on hover over the title's info icon. Omit the zero labels on the vertical axes.
- Remove the duplicate Token Spend action from provider account rows.
- Open Statistics from its menu or chart action and exclude the window from launch restoration.
- Show quota windows together above the charts. Align the hourly time axes, label their upper bounds, and add a hover readout to the weekly quota plot.

## [1.7.2] - 2026-11-25

- Open provider quota popovers on click and fit them to the measured chart content.
- Put Token Spend and Quota History under the shared Statistics filters. Show provider token shares next to Models and Days, with Activity below.
- Enlarge chart labels and add compact provider token summaries alongside the chart buttons in the menu.

## [1.7.1] - 2026-11-25

- Use Claude's account-wide quota for the provider color and lowest-balance indicator. Keep Fable's model quota visible on its own line.
- Retain 90 days of local provider quota observations across weekly resets.
- Show provider quota and local tokens together and attach the popover arrow to the clicked provider chart button. Mark four-hour intervals on the hourly charts, with labels at local midnight and noon.
- Keep the chart's 100% limit at the top and stop projections at the estimated limit crossing. Show partial coverage while hourly quota history accumulates.
- Render both native chart surfaces from the VPM-40 plot coordinates. Scale the reference proportions, tick and legend placement, grid and line styles together.

## [1.7.0] - 2026-11-25

- Open Logs from Options to review scan diagnostics and current app errors. Statistics keeps its usage panels clear of diagnostics. Fix false Kimi partial-accounting warnings from tool results without event UUIDs.
- Open the full weekly quota and hourly charts in Statistics or from the chart button on a provider row. Hover to preview and click to keep the charts open. Weekly quota shows a stepped daily budget, headroom and two forecasts when enough fresh observations exist. Local tokens shows hourly input, cache and output by model.

## [1.6.8] - 2026-11-25

- Start Antigravity's native Google browser sign-in from the Providers menu and Settings.
- Detect Qwen Code's current subscription login alongside legacy OAuth credentials.
- Add GLM Coding Plan quota tracking using per-connection API keys in the macOS Keychain.
- Show account scope on every Providers row, including unassigned connections.

## [1.6.7] - 2026-11-23

- Stop the Fleet menu from flashing open and closed when you click a session alert. macOS delivers the click as a relaunch too, and a relaunch shows the menu; it now waits 0.3 s and stays closed when a banner click came with it.

## [1.6.6] - 2026-11-23

- Add Antigravity as a provider: its email, plan and quota per model with reset times on the Providers tab, and its processes on the Processes tab. The sign-in is read from the login Keychain. The CLI renews its token hourly and only while it runs, so with `agy` closed for longer the row reads **Open agy to renew sign-in**.

## [1.6.5] - 2026-11-23

- Show Antigravity CLI (`agy`) sessions on the Agents tab, with Jump, working, approval, idle and question states, and alerts that carry the request, the reply or the question. Antigravity replaced Gemini CLI and its sessions were not listed at all. Quota, accounts and the Processes tab still cover Gemini CLI only.

## [1.6.4] - 2026-11-23

- Show the question itself in a 💬 alert when an agent asks through its question tool: the question and its options, read from the session's transcript. A Codex alert carried the interface hint `Queued follow-up inputs ? 1 question ⇧← to answer` instead, and a Claude Code question dialog raised no alert at all.
- Read Codex transcripts again. Codex 0.171 keeps them in a shared background process, which left every Codex session without one, so alerts and rows fell back to the visible screen. A transcript is now matched by the conversation name in the tab title, only when exactly one open conversation and one tab carry it; a session without a name keeps using the screen.

## [1.6.3] - 2026-11-22

- Drop the project path from the last line of an alert; the project already stands in the title. The line is now the window and tab, for example `Personal AI — tab 8`.

## [1.6.2] - 2026-11-22

- Alert for Kimi Code when a turn finishes (✅) or stops on a provider error such as an exhausted quota (⛔, with the error line). Kimi sessions had no idle state and only ever alerted for approvals.
- Lay out alert text as a dialogue with air: `👤:` a line of your request and `🤖:` the reply as separate paragraphs for Done, the agent alone for a question, blocker or approval.
- Rework the last line of an alert: the window name when you named the window, then the tab and the project path, for example `Personal AI — tab 8 · ~`.

## [1.6.1] - 2026-11-22

- Rebuild session alerts on one scheme shared with quota alerts and sized to what a macOS banner shows (three lines closed, ten open): glyph, provider and project in the title, the session name on its own line, then the agent's reply, your request and the tab. The reply now leads, so the closed banner shows the news instead of your own request.
- Turn **Show message text in alerts** on by default.
- Remove the alert buttons and the History list on the Agents tab: a click on the banner opens the pane, and the notification holds everything the list repeated.
- Show a full battery (🔋) on quota alerts above 25% left.

## [1.6.0] - 2026-11-22

- Make the session engine Fleet's own code. Discovery, pane Jump and activity reading no longer come as pinned copies of AI Session Hub sources, so a fix is one change in one repository. Behaviour is unchanged; the app no longer bundles the Hub license file.

## [1.5.3] - 2026-11-22

- Alert when a Claude Code or Codex reply is longer than the visible tail of its pane: whether a reply is new now comes from the session's transcript. Until now most Claude replies raised no Done alert, and a question closing a long reply raised none either.
- Stop the false Done alert while a Codex turn is still running, and alert a question Codex queues mid-turn as `💬 Question`. Fleet now reads the status Codex writes into its terminal title (spinner, `Action Required`) together with the screen.

## [1.5.2] - 2026-11-22

- Give the alert title to the session name: the type word moves to the meta line next to the project and tab, Codex status prefixes and the trailing project folder are dropped from names, and the fixed sentence that only repeated the type is gone.

## [1.5.1] - 2026-11-22

- Recognize idle Claude Code sessions whose footer shows the permission-mode line (for example `auto mode on`) instead of the shortcuts hint. They were reported as Unknown, so a finished Claude session raised no Done alert.

## [1.5.0] - 2026-11-22

- Add opt-in macOS alerts when an iTerm2 agent finishes a reply or needs input, including while the Fleet menu is closed. Click an alert to jump to the exact pane.
- Redesign every notification so its type is the first word: `✋ Approval`, `💬 Question`, `⛔ Blocked`, `✅ Done`, `🪫` quota and `🔔` test, with the session name beside it and one line for project, tab and provider. A session keeps a single alert, alerts stack by project, and needs-you and Done alerts sound different.
- Add **Show message text in alerts** (off by default) to include the start of the request and reply, and an in-memory alert History on the Agents tab, reachable from an alert's History button. Quota alerts now open Providers.
- Withdraw a session alert from the screen, Notification Center and History once its session is opened, starts new work or ends, so stale alerts no longer pile up.

## [1.4.7] - 2026-11-15

- Add confirmed Remove… below Switch in the provider menu, preserving credentials/history and keeping removed native links disconnected across refresh/restart.
- Recognize Kimi Code native Working and approval indicators instead of always showing Unknown; missing markers retain Unknown rather than implying Idle.

## [1.4.6] - 2026-11-14

- Keep live agents and Processes rows visible after a CLI update unlinks their old executable; preserve UID/start/TTY validation and reject permission-error fallbacks.
- Discover interactive Kimi, Qwen, Gemini and Grok sessions in iTerm2, including Node process-title rewrites and package entrypoints; exclude one-shot/auth/server commands.
- Add an Unknown agent filter instead of counting unverified activity as Idle; retain verified status/transcript parsing for Codex and Claude.

## [1.4.5] - 2026-11-13

- Always use kimi.ai (`--region global`) for Kimi Sign in, without a site-selection dialog.

- Allow Sign in and Switch for migrated provider accounts retaining the reserved `default` ID, while continuing to reject arbitrary profile IDs and redirected paths.

## [1.4.4] - 2026-11-13

- Recognize rejected Kimi refresh tokens (`400 invalid_grant`) as Sign in required; distinguish refresh rate limits, server failures, invalid responses and network errors without deleting saved credentials.

- Use one 12 pt arrow font in provider rows and the legend, rotating the same glyph without enlarging row height.
- Apply the selected Amber / Vermilion palette (option 03) consistently to warnings and critical/error indicators in both appearances.

- Keep provider blocks in place when switching accounts by preserving the leading mark’s height and baseline even when no arrow is shown.

## [1.4.3] - 2026-11-11

- Hide Switch for the current signed-in account in both the provider menu and Settings; other saved accounts remain switchable.

## [1.4.2] - 2026-11-11

- Restrict both account arrows to signed-in current accounts; the down arrow marks the lowest positive quota among those accounts only.
- Disable Switch for the already current signed-in account in both the provider menu and Settings, while keeping other saved logins switchable.

## [1.4.1] - 2026-11-09

- Select an Xcode with the macOS 26 SDK in release CI so the native glass menu can compile.
- Default account switching to Next launch only, preserving running sessions and explicitly saved policies.
- Clear resolved process-blocking switch errors automatically without retrying the switch.
- Show warning/error attention in the menu bar and replace the header info icon with an exclamation mark, keeping details in the existing status card.

## [1.4.0] - 2026-11-09

- Show Claude model-specific weekly limits such as `7d (Fable)` and drop the 5h line when the provider does not report that window.
- Read Kimi Code region-scoped login slots and show its monthly limit as `1m`.
- Add optional Grok detection and sign-in, hidden by default.
- List working providers before unavailable ones and mark the current account of every provider, including single-account ones.
- Use one set of account action labels: Sign in, Sign out, Switch to Provider (badge) and Set up connection.
- List Kimi, Qwen, Gemini and Grok in Processes with per-provider filters for running providers.
- Keep the Codex command on the running app after it moves.
- Remove the square backdrop behind the glass menu and stop tab titles from shifting.
- Price Claude Fable 5, Fable 5.1 and Haiku 5.5, and estimate Codex Auto Review at GPT-6.1 Sol rates.
- Resolve Claude quota credentials from the requested profile when native auth omits its directory.
- Drain CLI auth output during execution and bound cleanup of owned Codex usage helpers that ignore termination.
- Reject unrepresentable quota counts without crashing.
- Replace the menu popover with an instant borderless blurred panel without an arrow.
- Add a General setting to keep the menu open on outside clicks.
- Compress the menu summary into one status line with a measured/saved count, Refresh and an Options menu.
- Move last refresh and version into a footer, show a grouped legend on ⓘ hover, and remove the Update command.
- Lead each provider row with one mark (• → ↓ × ?) and align quota periods, values and reset dates in shared columns.
- Move account notes and errors from under rows into the ⓘ card; keep sign-in progress with Cancel in the header.
- Route menu shortcuts through the panel key monitor instead of hidden buttons.
- Show a live countdown on reset-date hover in a fixed cell; shorten dates to `10:58` today or `9 Nov 10:58`.
- Keep unavailable reasons visible on one line with equal spacing between provider blocks.
- Open account actions below the provider name with email and plan on top; highlight the name on hover; remove per-row ellipsis buttons and badge popups.
- Pulse ⓘ red or orange when notes need attention and list accounts with plans at the bottom of its card.
- Draw the reset countdown over the date so hovering never resizes the menu.
- Embed live Agents under the providers; only the Agents list scrolls once the menu reaches 80% of the screen height; remove the Command-A screen toggle and the provider scroll area.
- Draw → as the turned ↓ glyph, unscale legend text, space reset dates from values, and rename unknown login to "Login status unknown".
- Show agent session names without spinner glyphs or the provider job suffix; tick an exact stopwatch while working and a rough `~5m` age otherwise.
- Sort accounts in the ⓘ card by Greek badge.
- Stop SwiftUI from opening Settings at launch; launching the running app again shows the menu.
- Spin Refresh only for a manual refresh, hide the focus ring on open, and draw agent stopwatch and rough age in one style.
- Organize the menu into Providers, Agents and Processes tabs (click or ← / →, last tab remembered, orange dot when an agent needs you); move Processes out of Options; move the count from the header to the Providers tab.
- Draw tabs as full-width bookmarks joined to their page; ← / → wrap around; slim Processes into three-line rows with a ⋯ action menu, click-to-copy paths, provider filters, start-time sort and one bulk-stop menu.
- Shrink process rows to two lines with a copyable PID, hover highlights, a copy notice and path/account details in the ⋯ menu; add All / Needs you / Working / Idle filters to Agents.
- Give providers, agents and processes one block style; show an agent's last request and reply in a hover popover; give processes a hover-revealed, copyable path icon, seconds in start times and a small Stop/Force Quit menu; show state icons; use terminal-style overlay scrollers with a bottom fade.
- Show the process count on the Processes tab and tighten the provider name hover highlight.
- Shorten process kinds to "Codex terminal" / "Codex detached".
- Rebuild Settings: General as a grouped form (menu, providers, switching, notifications, statistics); Accounts as draggable blocks with providers, Add Account, Connect Provider and confirmed removal.
- Make Greek letters follow the account order: dragging renumbers and removal closes the gap.
- Drop the working dot from provider rows, make tabs outrank provider names, keep a Claude 5h row with a blank value when the API omits it, unbox provider rows, and return focus to the previous app on Esc or the toggle.
- Open Statistics with ⌘S from the menu.
- Add Grok as a provider, hidden by default: local login detection and the native CLI login, with no quota or per-account Switch yet.
- Name account commands consistently: Sign in, Sign out and Switch to Provider (badge), without ellipses.
- Show the monthly Kimi limit beside its rolling windows.
- List working providers first and sink unavailable ones to the bottom of the Providers tab.
- Detect Kimi Code logins stored in region-scoped credential slots and use that region's quota and refresh hosts.
- Price Claude Fable 5.1, Fable 5 and Haiku 5.5 in Statistics estimates.
- Merge Statistics into one screen in the menu's block style: provider chips, shared totals, By provider bars, models, days, Activity and separate Provider reports.
- Fix routed Codex launches writing state to a relative `\/Users\/…/.codex` folder in the working directory: `sqlite_home` no longer carries JSON slash escapes.
- Cut idle CPU: run the ⓘ attention pulse in Core Animation and unload menu content while the panel is closed.


- Keep enabled providers visible without a CLI and expose setup-only rows without creating accounts.
- Prepare typed monitoring counts, quota failure reasons, reset states and legend sections for design.
- Verify ten stable Greek account badges across restart and deletion without recycling.
- Make bundle signing explicit and fail on signing errors; add read-only signing diagnostics.
- Restrict future release assets to Apple Silicon while preserving explicit historical Intel installation.


### Added

- Prepare shared local statistics for Codex, Claude, Kimi and Qwen with persisted
  independent selection, separate identity-bound reports and explicit price coverage.
- Read Codex models from structured chronological metadata, invalidate legacy
  parser/catalog/timezone caches and retain unavailable historical sources.
- Preserve independent log names, deduplicate proven copies, diagnose partial
  accounting and move formatting/book-scale computation out of UI layout code.


### Added

- Prepare a typed, presentation-independent agent session contract with process
  identity, explicit heuristic state provenance and independent message/work clocks.
- Adapt current process-bound Codex response items and large transcript headers;
  clear lost binding timestamps and keep observed work duration stable across polls.
- Preserve existing Agents UI and pinned Session Hub vendor sources.


### Added

- Verify Codex/Claude connection identities on native import; preserve explicit
  removal across refresh/restart and support explicit reimport.
- Isolate account-targeted login candidates, verify identity before adopting the
  credential home and retain previous credentials on failure.
- Add provider disconnect without logout and retain stable IDs/badges and legacy
  credential paths. User acceptance of technical stages follows design.


### Added

- Add per-provider next-launch, wait, graceful and force Switch policies for
  Codex and Claude, verified account ownership markers and launch exclusion.
- Extend manual Processes recovery to native Claude and provider-wide bulk
  Stop/Force Quit with explicit confirmations. Real-account stage acceptance
  remains outstanding.

## [1.3.12] - 2026-11-03

### Changed

- Standardize Switch across Codex, Claude, Kimi, Qwen and Gemini: each provider's
  next ordinary command uses the selected account; running agents keep their own
  credential homes. Native sign-in remains separate from account selection.
- Monitor independent provider profiles separately and reject mismatched reported
  identities instead of attributing another account's quota.
- Reject dangling credential links as well as redirects to existing files.

### Added

- Select the account used by the next ordinary Codex command without changing
  existing session credentials or stopping background processes. Preserve shared
  history/settings through a native CLI shim; existing terminals need rehash once.
- Manage Codex processes in Agents: current-user sessions, background servers and
  helpers, confirmed Stop/Force Quit, background-only stop and verified process exit.


## [1.3.11] - 2026-10-31

### Fixed

- Present a switch blocked by running Codex processes as a compact neutral notice
  with expandable details, preserving the process guard and current account limits.

## [1.3.10] - 2026-10-28

### Fixed

- Split the authentication status expression for production compiler compatibility.
  Includes the credential-switch repair prepared in 1.3.9, whose build did not publish.

## [1.3.9] - 2026-10-28

### Fixed

- Remove the rejected terminal/session launcher and launch-account selection.
  Save current login without repeating browser authentication; switch saved
  Codex credentials atomically while retaining standard history and settings.
  Save outgoing credentials, prevent parallel active-account refresh consumers,
  and refuse shared-login changes while Codex processes or its daemon are running.
- Provider login actions no longer create Terminal windows.

## [1.3.8] - 2026-10-28

### Fixed

- Keep account rows strictly in Greek badge order within each tool, independent
  of selected/working account. Disclose shared-login dependencies and retain
  confirmed historical limits after external login changes without claiming
  live access or copying credentials.

### Added

- Select a saved Codex account for future sessions, launch a project in a new terminal,
  or copy a launcher command for an existing terminal. Use that account's own
  native home and --no-daemon so global console login changes cannot retarget
  Fleet-launched tasks. Refuse Fleet login/logout while its account has a
  registered running session. Preserve existing shared-home history in place.

## [1.3.7] - 2026-10-28

### Fixed

- Scale legend arrows to its 10.5-point text while retaining equal arrow lengths
  and the existing provider-row mark size.

## [1.3.6] - 2026-10-28

### Fixed

- Replace color-name and mixed-state legend rows with Capacity, Access and Marks.
  Describe capacity as Enough/Low/Critical and render both arrows from one
  rotated vector with equal lengths. Remove generic "sign in again" suffixes.
- Show the monitoring lifecycle (Active/Paused) in Status instead of Idle;
  preserve transient operations and errors, and keep successful version checks
  from replacing the monitor state.

## [1.3.5] - 2026-10-28

### Fixed

- Separate app-operation Status from provider limit availability; use Checked,
  Limits and Current labels. Mark missing/stale limits gray with ? independently
  of configured login, and explain expired Claude access instead of showing a
  misleading signed-in success indicator. Retain actual login actions.
- Report update failures once in Status with retry and the correct failing stage.
  Check the public latest-release redirect instead of the rate-limited GitHub
  API; retain checksum, version, signature and repository validation.

## [1.3.4] - 2026-10-28

### Fixed

- Remove the duplicate menu panel behind native popover corners and tighten
  command spacing. Replace Connections with Quota and count only current quota
  measurements. Show login progress and errors beneath their own account row,
  with the correct sign-in/sign-out action and account badge.

## [1.3.3] - 2026-10-28

### Fixed

- Sort menu connections by tool name, current CLI account first within each
  tool, then Greek account badge. Keep other saved Codex logins available.
- Unify Codex saved logins with existing account badges across the menu, Settings
  and account statistics. Remove the separate Native row and profile list.
  Connect providers to an existing or new account, prevent duplicate providers,
  and preserve per-account Codex quota when the working CLI account changes.
  Reject mismatched browser identities instead of borrowing their quota. Internal
  fallback metadata no longer consumes a Greek badge; provider visibility also
  hides statistics tabs without deleting logins or account data.

## [1.3.2] - 2026-10-28

### Added

- Keep multiple independent Codex monitoring accounts signed in without changing
  native CLI sessions. Add per-profile browser login/logout/cancel in Settings,
  compact menu quota rows, and Statistics → Codex → Accounts with period-filtered
  account tokens and 5h/7d remaining quotas. Isolate credentials and refresh locks;
  preserve existing global auth and never borrow shared local history or cost.

## [1.3.1] - 2026-10-28

### Fixed

- Refuse Codex account changes while CLI or IDE/desktop Codex processes are
  running, preserving their login and showing PID/exit/resume recovery guidance.
  Use native Codex browser login with pending/cancel controls and native logout
  instead of deleting auth.json. Serialize account-statistics app-server reads
  with auth changes, remove inherited account overrides, and preserve displayed
  identity/quota when a change is refused.

### Added

- Add Kimi and Qwen local token history to Statistics, including cache categories,
  model/day tables, periods, and Activity using computer-local day boundaries.
  Preserve Kimi quota usage/reset details and existing Codex/Claude caches.
  Label missing history and leave unconfigured cost estimates unavailable.

## [1.3.0] - 2026-10-27

### Added

- Add Agents after Refresh now. Command-A toggles the main menu and a colorful
  live project-grouped session overview, including after a terminal Jump.
- Embed the AI Session Hub core in the application: no standalone CLI required.
  Click to jump to the exact existing iTerm2 pane while keeping the overview open.
  Include status filters, collapsible groups, model metadata when available,
  animated working indicators, stale/error handling and visibility-based cleanup.

### Fixed

- Group Codex Days, Activity, and date-filtered totals by local session timestamps
  in the computer's time zone, so delayed account reports cannot hide today's
  activity. Keep the all-time account headline separate and rebuild per-file
  day aggregates on refresh when the computer's time zone changes.

## [1.2.13] - 2026-10-27

### Added

- Add Claude to Statistics with local token/cache accounting, model/day tables,
  period filtering, an Activity heatmap, and standard API-equivalent estimates.
  Include nested subagent logs, deduplicate repeated content-block usage, and
  reuse unchanged files during manual or scheduled background refreshes.
  Preserve existing Codex caches and hide incomplete unknown-model estimates.

## [1.2.12] - 2026-10-19

### Added

- Add Sign out to the active provider row in the menu and Accounts settings.
  Remove monitored local credentials without launching provider commands, wait
  for in-flight refreshes, and clear the provider's displayed identity and quota
  while preserving other logins, settings, and session history.

## [1.2.11] - 2026-10-12

### Changed

- Restore the original clipper in the menu bar and application icon. Keep the
  front-facing ship v4 and the original icon set in the collection for reuse.

## [1.2.10] - 2026-10-09

### Changed

- Replace the application and menu-bar icons with the approved front-facing
  ship: curved hull, clearer bridge, and a wave that clips the lowered bow.
  Keep the previous application assets and exact native menu drawing in the
  project's icon collection for reuse.

## [1.2.9] - 2026-10-08

### Fixed

- Keep the menu compact when adding a fourth account/provider row. Measure the
  actual row content before applying the scroll-height cap, and resize when
  rows or quota windows change instead of reserving an empty 340-point area.

## [1.2.8] - 2026-10-08

### Fixed

- Stop showing Gemini as active/available solely because a refresh token exists.
  Expired or unconfirmed login is gray, with Sign in required and no active arrow;
  only verified server identity can confirm sign-in. Keep quota-only errors
  distinct from failed identity verification.

## [1.2.7] - 2026-10-07

### Added

- Gemini CLI provider with global native sign-in, email/plan, model quota and
  reset times. Detect file-backed OAuth, keep login distinct from quota errors,
  and coalesce/cache quota reads with Retry-After support. Unsupported auth and
  expired credentials show explicit states without fabricated percentages.

- Shared identities with stable α/β/γ badges, provider associations, and immediate
  email/plan hover inside the existing Settings/menu surfaces.

### Changed

- Make Sign in the only provider-row action and use the standard global native
  login. Remove Open, Use this account, and Add account from the ellipsis menu.
- Detect the current account by native email instead of legacy manual selection;
  poll only one global connection per provider. Inactive accounts are gray and
  cannot receive another account’s quota or plan. Preserve legacy isolated files
  and metadata; selective sessions are deferred.
- Keep compact parenthesized badges, tightly grouped left-side markers, and the
  Color/Auth/Selection/Quota legend. Selection now describes the global login.
- Settings → Accounts manages labels, associations, inline additions and global
  sign-in; General contains only application-wide settings. New associations
  create no isolated credential directory; cancel creates no metadata.
- Separate authentication from quota availability. Quota errors retain confirmed
  native auth; stale or unauthenticated measurements cannot drive Lowest/alerts.

### Fixed

- Stop retrying Claude usage requests on every menu open or one-minute poll;
  coalesce requests, cache successful measurements, respect Retry-After, and
  persist increasing cooldowns after HTTP 429 across app restarts.
- Keep authenticated Claude accounts visible during rate limits, explicitly
  label last-known quota, and suppress alerts based on stale measurements.

## [1.2.6] - 2026-10-06

### Fixed

- Read Claude subscription quota windows from the signed-in CLI account and
  refresh provider status when opening the menu or Settings; preserve a visible
  signed-in state when quota credentials cannot be read.

## [1.2.5] - 2026-10-06

### Fixed

- Distinguish missing login, unknown auth status, and unsupported quota retrieval
  for Claude and Qwen; stop treating settings files as proof of login and keep
  sign-in guidance visible in Settings.

### Changed

- Extended the compact menu's orange remaining-quota warning range through 25%.

## [1.2.4] - 2026-08-25

### Added

- Added a second quota-notification line with both the relative wait and exact
  local reset time when the provider supplies a reset timestamp.

### Fixed

- Kept Codex quota status limited to the main account windows and excluded
  model-specific `additional_rate_limits` such as Spark.
- Reset notification threshold history for every provider quota window, so
  editing alert thresholds reliably rearms notifications after window-scoped
  tracking was introduced.
- Standardized all Statistics numbers to use spaces for thousands and a dot for
  fractional digits, realigned the compact period control, and reduced dashboard
  height enough to expose Activity as a scroll cue.
- Displayed Total in billions while keeping Input and Output in millions, used
  two-decimal millions in heatmap hover values, and aligned metric-card typography.
- Replaced the vertically scrolling Statistics page with arrow-controlled
  `Models + Days` and `Activity` pages, eliminating table-to-page scroll chaining;
  heatmap hover now also shows the day's API-equivalent cost estimate.
- Extended Activity through the first vibecoding anniversary and thereafter
  through the current month, sized a full year to the window, opened long
  histories at the newest month, and removed unused heatmap panel height.
- Increased the aligned second summary row so Input accounting details no longer
  collide with the card boundary.

## [1.2.3] - 2026-08-23

### Changed

- Rearranged the aligned Statistics summary grid to place Estimate above
  Sources and let Total span the two columns above Input and Output.
- Clarified in Estimate help that preset ranges use Codex account daily totals
  before applying the locally observed blended rate.
- Removed the Custom period control, centered month labels over their heatmap
  cells, and replaced unreliable native cell tooltips with explicit hover
  popovers showing the exact date and token count.
- Moved the period selector beneath refresh status and replaced SwiftUI's
  uneven spanning-grid sizing with explicit three-column widths and equal card
  heights across both summary rows.

## [1.2.2] - 2026-08-23

### Changed

- Made Codex Total, Days, and period filtering use account-wide usage reported
  by Codex, while clearly labeling the local input/output/model detail scope and
  retaining local data as an offline fallback.
- Added a final GitHub-style activity heatmap with exact hover values and
  horizontal history scrolling; grouped cells into spaced months so labels stay
  horizontal and readable.
- Based headline and daily cost estimates on account tokens using the blended
  API-equivalent rate observed in local sessions, with the extrapolation stated
  directly in help text.
- Aligned both summary rows to one three-column grid so card boundaries no
  longer drift between rows.
- Forced the menu-bar popover closed before Statistics opens and when the user
  clicks an already-open Statistics window.

## [1.2.1] - 2026-08-23

### Changed

- Reset and centered the Statistics window within the visible screen on every
  open, closed the menu popover before showing it, removed Activity, and
  replaced the model/day tables with fixed-width rows that cannot scroll
  horizontally.
- Included `~/.codex/archived_sessions` in incremental analytics so all-time
  covers the complete locally retained history instead of only active sessions.
- Labeled refresh progress as session files, omitted zero-activity dates from
  Days, kept Dataset & accounting compact at larger window sizes, and made the
  total-token help cycle through 15 real-book comparisons using natural
  copy-based wording instead of a visible words-per-token formula.
- Clarified that Total tokens is all model-read Input plus generated Output,
  including cached context and reported internal reasoning—not only user text.
- Added separately calculated book-scale paragraphs to the Total, Input, and
  Output help popovers and tightened their native explanatory copy.
- Rounded book comparisons to natural whole-copy counts with no decimal tail.
- Reorganized the summary into semantic cards: Total and Dataset share the first
  row, while Input, Output, and Estimate own their details on the second row.
- Top-aligned the second-row summary content so cards with fewer detail rows no
  longer appear vertically displaced.
- Moved the app version from the menu footer into the final `Version` row of the
  top status summary.
- Flattened and tightened the Statistics layout so period controls and complete
  table headers fit without an outer scroll, while accounting values are grouped
  into clear Data, Input, Output, and Estimate columns.
- Added explanations to the four summary metrics and clarified why per-model
  reasoning is shown while keeping the daily table compact.

## [1.2.0] - 2026-08-22

### Changed

- Rebuilt Statistics as a resizable Codex/Kimi view with all-time and custom
  ranges, a no-outer-scroll compact layout, native table scrolling, per-model
  reasoning totals, adaptive panels, and a square GitHub-style activity heatmap
  that opens on the full history.
- Made Codex analytics refresh low-priority and incremental, stopped rescanning
  session logs when Statistics opens, and added a configurable daily local-time
  refresh enabled at 12:00 by default.
- Simplified quota notifications to sentences such as
  `Codex reached 5% threshold (7d).` and tracked thresholds per quota window.
- Made menu, Settings, and Statistics colors follow the macOS light/dark theme.
- Added fleet artwork with multiple ships to the GitHub README.
- Removed redundant used-quota values from the compact menu.
- Routed Swift build output to the disposable
  `~/construction_side/ai-fleet.noindex/swift-build` tree.

## [1.1.2] - 2026-08-22

- Fixed the terminal installer on macOS `sh` when printing the selected
  architecture before downloading a release.

## [1.1.1] - 2026-08-22

- Kept Statistics data visible from a local cache while Codex usage refreshes
  continue in the background after closing the Statistics window.
- Simplified the Statistics overview into direct Codex token/cost and Kimi
  quota answers, with detailed provider breakdowns kept on their own tabs.

## [1.1.0] - 2026-08-22

- Added the standard tag-driven release flow: interactive version preparation,
  macOS Apple Silicon and Intel artifacts, checksums, smoke checks, and automatic
  GitHub Release publication.
- Added the application version to the menu footer.
- Added an in-app updater that downloads the latest architecture-specific GitHub
  Release, verifies its checksum and application identity, installs it, and
  relaunches AI Fleet.
- Added a terminal installer for verified latest or exact-version GitHub
  Releases, defaulting to `~/Applications` without `sudo`.
- Added editable remaining-quota notification thresholds and burned quota stats
  in the menu.
- Hardened local Kimi API key permissions and added a repository-history secret
  audit for public-source safety.
- Added the working kernel-sync Make targets and removed the fake lint target.
- Tiny macOS menu-bar app with a ship icon.
- No CLI wrapper, install script, or `~/.x-cli-ai-fleet` setup.
- Polls Kimi Code (`api.kimi.com/coding/v1/usages`, with Moonshot balance fallback) and Codex (`chatgpt.com/backend-api/wham/usage`) directly every 60 seconds.
- Simple menu showing only Kimi and Codex status.
- Session Supervisor window.
