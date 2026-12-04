# Provider quota

Fleet 2.0 is a session manager for this Mac. It keeps no usage statistics:
there is no token history, quota history, cost estimate or statistics window.
The only provider data it shows is each account's current quota, as the
provider reports it, in the Providers tab of the menu.

Fleet 2.0 deletes what earlier versions stored for statistics on its first
launch: `usage-analytics-cache.json`, `usage-analytics-files-cache.json` and
`weekly-quota-history.json` in `~/Library/Application Support/AI Fleet/`, and
the `analytics.*`, `statistics.period` and `quotaHistory.hourlyDays`
preferences. Accounts, logins, quota polling and provider logs are untouched.

## Quota readings

A reading belongs to the provider's verified account identity and reported
window. Kimi's managed profile endpoint identifies the login for the same
credential used to fetch quota; an available profile email must match the
labelled account, and if the profile is unavailable the current quota remains
visible. A window is weekly when the provider reports a seven-day duration or
explicitly identifies a model-specific weekly cap; Kimi also reports a monthly
cap. Kimi and Qwen token prices are unconfigured, and Fleet never shows a cost.

## One-time quota resets

A provider can grant an account one or more one-time resets. An expiry is the
deadline to use a grant. Regular quota windows have their own refresh dates.

In Providers, the signed-in account's header aligns an hourglass and the
available count with the quota time column. A reported zero displays as `0`.
An unknown balance displays as `—`, including after a reported expiry passes
while Fleet waits for a new reading. Moving the pointer onto the hourglass or
count immediately opens an expiry card. Leaving the counter closes it.
Clicking the provider name opens its account actions. The card and VoiceOver list
each upcoming reset in expiry order with its local date and time, and give
the number of unreported expiries. The account header turns yellow when any known future
expiry is less than five days away. Quota percentages, Lowest and threshold
notifications use the main quota windows.

The card sits inside the menu and uses the same material as the status legend.
It shows each grant's expiry in local time, soonest first, with its kind and
remaining uses when the provider reports them. It
opens above the count when space below is limited. Long lists scroll with
the pointer on the count. VoiceOver reads the full dates.

| Provider | Source for one-time resets |
| --- | --- |
| Codex | `wham/usage` and optional `wham/rate-limit-reset-credits` for the same login and workspace. [Codex backend client](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/backend-client/src/client/rate_limit_resets.rs) |
| Claude | `cedar_ember.grants` in the OAuth usage response for the existing verified CLI profile. Fleet requests the optional inventory with the installed Claude Code version. The server controls eligibility. `gives_back_weekly` identifies Fable grants when their reported type is `full`. [Claude reset evidence](https://github.com/tddworks/ClaudeBar/blob/main/docs/providers/claude/design.md#limit-resets) |
| GLM | Z.ai's personal Coding Plan reset list with the linked API key. It reports five-hour and weekly cards. Card dates without a zone use UTC+08:00. [Vendor card behavior](https://zcode.z.ai/en/docs/usage-stats) · [Reset list schema](https://github.com/cogine-ai/OpenUsageCN/blob/main/docs/providers/zai.md) |
| Grok | Consumer `GetRemainingResets` gRPC-Web read with the native Grok account's bearer. The account must have one usable native consumer credential. [Grok reset protocol](https://github.com/steipete/CodexBar/blob/main/docs/grok.md#mapping-to-usagesnapshot) |
| Kimi, Antigravity, Qwen | The current sources report ordinary quota windows or balances. Fleet has no verified source for an account's one-time reset inventory. |

The Codex details count takes precedence when the service caps the list. The
five-second optional request has its own cooldown and honors `Retry-After`.
[Codex timeout and fallback](https://github.com/openai/codex/blob/rust-v0.172.0/codex-rs/app-server/src/request_processors/account_processor/rate_limit_resets.rs)
The standard login follows General → Monitoring → Quota checks (1–10 minutes).
Saved logins use the longer of that interval or five minutes after the last
sweep completes. [Saved login polling](codex-profiles.md#measurement-and-accounting)

Fleet reads the Claude inventory on the normal quota check. If the optional
query is rejected, the ordinary quota request still works. GLM and Grok's
optional reads use separate per-credential polling and honor their own 429
cooldowns. Missing data, disallowed clients and failed reads display `—`.
An explicit empty inventory displays `0`. Hovering uses the most recent
confirmed response. Applying a one-time reset takes place in the provider's UI.

## Qwen Token Plan quota

Qwen Code's API key does not expose its plan quota, and qwen.ai subscriptions
have no quota source, so only an Alibaba Model Studio Token Plan reports one.
Fleet treats Qwen as a Token Plan when the route Qwen Code uses calls a
`token-plan.*.aliyuncs.com` endpoint: in `~/.qwen/settings.json`, the
API-key provider entry whose id is `model.name` and, when `model.baseUrl` is nonblank,
whose base URL matches it (Qwen's picker tells same-named models on different
endpoints apart that way). An unmatched model is not a Token Plan. Login state
uses the same route, so the key checked is the key of the endpoint read. It then runs the Bailian CLI's read-only
`bl usage token-plan --output json` at the ordinary quota interval, with
`NO_UPDATE_NOTIFIER=1` so a quota read never checks for or installs a CLI update.
The reading belongs to the Bailian console login, not to the Qwen key; Fleet
cannot verify they are the same account. Cached readings are scoped to a hash of
the CLI's effective configuration (`BAILIAN_CONFIG_DIR`, else `~/.bailian`), so a
profile switch or a new login never shows the old quota. Fleet runs only a `bl` or
`bailian` that resolves into the Bailian CLI, skipping another tool with the same
name. A Bailian error with HTTP status 429 (on stdout or stderr) enters the shared
quota cooldown.
`per1MonthPercentage` is the used fraction (0.02 is the CLI's "2% used") and
`per1MonthResetTime` the reset in epoch milliseconds; Fleet shows one monthly
`1m` window. `bl` is a Node script, so Fleet starts the Node installed beside it
(or the first `node` it finds) with the script; it never edits PATH. The CLI
needs its own browser login, `bl auth login --console` (with
`--console-site international` for international accounts); a missing login
(exit code 3, with the error on stdout or stderr) reads `Run bl auth login --console for limits` and a missing CLI
`Install Bailian CLI (bl) for limits`, while Qwen itself stays signed in.
Hovering the percentage shows an estimate of the plan's tokens left in its
place, such as `≈157M`, like the reset date turns into a countdown; the
estimate overlays the value, so no column moves. The plan reports weighted
credits, not tokens, so Fleet scales the tokens Qwen Code recorded on this Mac
since the cycle began (`~/.qwen/usage/token-usage-*.jsonl`, requests under the
selected API-key type to models whose every configured route is a Token Plan endpoint, from 31 days before
the reset; the journal records the model but not the endpoint, so a model also
configured on another endpoint is left out) by the used fraction: left ≈ local tokens ×
(1 − used) / used. It ignores other devices and per-model weights. Below 1% used
the rounded fraction is too coarse, and the estimate is omitted.
Fleet skips monthly journals older than the estimate's interval and reuses the
totals for unchanged files. It reads only appended records from a growing
journal. Exhausted plans also skip the estimate.

Automatic Kimi checks share the configured quota interval across the menu and
background timer. Manual refresh keeps its own request and honors provider
cooldown. Hiding Codex stops the timer for saved Codex quota profiles.
