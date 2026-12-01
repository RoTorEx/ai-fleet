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

## Qwen Token Plan quota

Qwen Code's API key does not expose its plan quota, and qwen.ai subscriptions
have no quota source, so only an Alibaba Model Studio Token Plan reports one.
Fleet treats Qwen as a Token Plan when the route Qwen Code uses calls a
`token-plan.*.aliyuncs.com` endpoint: in `~/.qwen/settings.json`, the
API-key provider entry whose id is `model.name` and, when `model.baseUrl` is set,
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
