# Local provider statistics

The shared [local statistics contract](../docs/contracts/local-statistics.md) owns
provider selection, local/report scope, price coverage, cache revisions and
formatting. Its backend supports Codex, Claude, Kimi and Qwen; design and combined
user acceptance are separate. Only standard roots are in scope.

Statistics reads retained local accounting history independently of login and
quota monitoring. Chosen providers share input/cache/output blocks, model and daily
tables, periods, and Activity. Days use the computer's time zone, from local
midnight to the next local midnight, including daylight-saving transitions.
Token Spend places the four summary cards above the compact By provider,
Models and Days row and Activity. By provider shows recorded tokens, the
API estimate and each provider's share of the selection's token total. Quota
History uses the same provider chips. Opening Statistics and switching tabs,
periods or provider chips uses saved aggregates. Scheduled scans and the normal
Refresh action reuse unchanged files and resume growing journals from verified
checkpoints. Control-click Refresh in Statistics to rebuild local token history
from all retained source files. Opening charts and moving their cursors read
saved measurements and aggregates. An empty Token Spend chart gives the saved
scan cutoff or shows that the first scan is pending. Refresh local tokens reads
new or changed journals for activity after the cutoff.

## Sources and accounting

- Kimi Code 2.x: `~/.kimi-code/sessions/**/agents/**/wire.jsonl`.
  `context.append_loop_event` records with `event.type = step.end` and usage
  represent completed model requests. Record `time` is Unix milliseconds.
  Count each event UUID once within its file. Track `modelAlias` from
  `profile.bind` and `config.update` in journal order; missing aliases read
  `Unknown model`. Usage input equals `inputOther + inputCacheRead +
  inputCacheCreation`; output is `output`. Check the event type before decoding
  usage and its UUID. Tool results can omit that UUID. Ignore observable status snapshots,
  turn/subagent summaries and context messages to prevent double counting.
- Legacy Kimi CLI: `~/.kimi/sessions/**/wire.jsonl` (also accepted under the
  current session root). Read timestamped `StatusUpdate` envelopes with
  `token_usage`, using Unix seconds. Deduplicate by message ID or turn/step.
  Input includes `input_other`, `input_cache_read`, and `input_cache_creation`.
  Context-usage percentages alone are not token accounting. Parent-wrapped
  subagent events are ignored; independently persisted agent wires are read.
- Qwen Code: `~/.qwen/projects/*/chats/**/*.jsonl`. Read assistant records with
  UUID, ISO timestamp, model and `usageMetadata`. Count each UUID once within
  its file, retaining the most complete sample. `promptTokenCount` already
  includes `cachedContentTokenCount`. `candidatesTokenCount` is output;
  `thoughtsTokenCount` is a recorded subset and is never added to output.
  The CLI may estimate thoughts; AI Fleet does not infer additional reasoning.
  Records without input/output breakdowns are skipped rather than inventing one.

Full paths identify files: every Kimi agent has the same `wire.jsonl` filename.
Do not deduplicate these by basename. Overlapping discovery roots resolve to
one physical file. Provider histories are separated before aggregation; they
must never enter Codex totals. New optional snapshot fields preserve older
Codex/Claude snapshots and the separate Kimi quota snapshot. Snapshot updates
for account usage or quota state preserve all provider histories.

Malformed or partial records are skipped. Negative counts are clamped to zero;
cache and reasoning subsets cannot exceed their parent totals. No prompts,
message content, tool results or credentials enter the aggregate cache.
Options → Logs shows the last scan time, how many files were reused, resumed or
read from the beginning, and source diagnostics grouped by provider. Statistics
shows the resulting usage and quota data.
Default local paths are supported; remote account history, custom CLI data
homes, Qwen legacy JSON snapshots and managed transcript formats are outside
this reader. Absence of usable records means no recorded local usage, not proof
of no account usage. Unknown model names remain visible without guessed rates.

## Costs and quotas

Kimi and Qwen token prices are unconfigured. The headline, model and daily cost
estimates show unavailable, never a fabricated charge or a claim of free usage.
Kimi quotas remain an independent account measurement. Their summary and detail
popover retain remaining percent, used/limit counts and reset times, independent
of local token periods. Empty quota state is unavailable. Local Qwen history
does not establish subscription availability.

### Qwen Token Plan quota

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
the rounded fraction is too coarse, and the estimate is omitted. Quota
history is not recorded yet: the CLI reports no account identity to scope it.

## Quota history

Click the chart icon on a supported provider row to open the compact popover.
Click the icon again to close it. Selecting a different provider in the same
menu updates the open popover and moves its pointer to the selected button.
The popover appears after measuring its content and stays aligned to the menu
where the pointer fits. The quota overview, hourly quota and local
hourly tokens form one compact stack in the popover and at the top of Quota
& Usage in Statistics. Provider reports follow the chart group. Claude, Codex
and Kimi share the layout. The Statistics account picker keeps the quota
readings and all three chart positions stable when quota data is missing.
Qwen shows unavailable quota states in those slots and opens only its local
token chart in the compact popover; its Token Plan quota appears in the menu row only.
The stack labels the account as the quota account and keeps cycle arrows at
the right. The overview shows the displayed window and used percentage beneath
its title. Each chart has one summary row. A reported five-hour account limit
appears as a percentage at the right of that row, with its reset time on hover.
This layout applies to weekly, monthly and current-only views. An expired or
stale percentage reads as the last reading. The quota overview retains its own
history.
Additional model limits are labelled separately and use live readings.
An archived cycle shows its own range and last measured usage. The charts use
Kimi's monthly limit when reported. Otherwise they use the account-wide weekly
limit when present, followed by the longest account window. Weekly Quota /
Account shows the selected weekly cycle. Quota Usage (per vendor) uses the
selected account's readings, as explained in its legend. Open in Statistics
carries the provider, account and local model
and category selection and includes the provider in the visible filter. The plots use a shared axis gutter and fixed heights so changing the
window width keeps all three charts in view at the default Statistics size.
Label sizes stay constant. Both hourly plots share a 3-, 5-, or 7-day range
with a 7-day default. One row above them holds the range control and the local
token model and category controls.
The plot dimensions stay fixed as the one-hour bins become denser. The six-hour grid follows local midnight,
with dates on a separate row and abbreviated labels when space is limited.
The charts use the current macOS light or dark appearance, with a soft-gray
plot surface in light mode. The highest
tick names the plot ceiling. Hourly quota uses a 1.0% ceiling until a measured
bin exceeds it. An off-scale sustainable rate is labelled below the chart title. Charts
keep the zero baseline and omit its label. Hover over the info icon at the
right edge of a chart header to see its legend inside the chart. Legends use
one mark and label per row. The weekly legend groups fill bands ahead of lines
and leads with the cycle dates. Hourly legends use a short gap after the source,
followed by a continuous list of marks and reference definitions. A gap in the
window background separates the two hourly charts. Quota headings show the window name.
The menu popover points at the clicked chart button and fits the charts and
footer up to 640 pt. It scrolls when the stack exceeds that limit or the
display's available height.

Use the device calendar and current time zone for hourly bins and date labels.
Keep the info icon on the title line. Use the same header height and the same
space below the final axis label on all three plots. The cursor opens a bordered
card beside the selected mark with the date, local time and readings. The card stays within the plot and clears
the selected bar and axes. Exact token counts and category shares fit when
space permits, with compact units at narrow widths.
The quota overview has its own cursor.
Observed daily-plan crossings display a red cross in the overview. A measured
100% reading at the start of each exhausted stretch displays the same cross on
the quota ceiling, including when the first saved reading was exhausted. Both types
of cross snap within six points of the visible mark on weekly and monthly plots,
including at the edge of the plot or next to a gap. Away from the mark, the timeline
snaps within 60 minutes on either side of a supported crossing. The two
hourly charts share the selected hour. Their bars use equal opacity at rest.
A diagonal hatch marks a partial hour on either plot. Both brighten only the
selected hour's bars. Each chart shows its own card for that hour.
A time with missing
evidence is labelled as such. Token hours beyond the last scan identify that
scan in the readout. Refresh local tokens in the popover reuses the background
log scan without starting a provider quota refresh. Statistics uses its existing
Refresh control. The local token chart stacks
uncached input, cache reads and writes, and output in distinct colors. Hover shows
the total on a separate line and each displayed category's count with its
share in parentheses. Select one category to inspect it on a scale fitted to its own values.

The main menu reports remaining quota. The chart labels the used percentage,
calculated as 100 minus remaining. Quota readings retain the provider's reported
precision, including the percentage calculated from counters or ratios. Quota
labels display up to two decimal places and omit trailing zeros. Values that
would round to zero or 100% use an inequality so the display agrees with the
measured limit state. Older
saved whole-percent measurements retain their original values.
A current-only limit uses the reading from
the selected Providers row, marks stale readings and labels unavailable hourly
history. Kimi's five-hour window remains a live reading. Weekly and monthly
history and forecasts require a verified quota window with the corresponding inputs.
Reported quota is account-wide and reflects activity from devices sharing the
account. Its percentage and reset time carry no device attribution.

### Provider quota

Quota history follows the provider's verified account identity and reported
window. Kimi's managed profile endpoint identifies the login for the same
credential used to fetch quota. A digest of its region-scoped user ID keeps
history separate if the login changes. An available profile email must match
the labelled account. If the profile is unavailable, the current quota remains
visible. A window is weekly when the provider reports a seven-day duration or
explicitly identifies a model-specific weekly cap. Model caps retain independent
observations and appear among the current readings. A shorter or undated model
quota cannot stand in for an account's weekly one. The Kimi monthly overview
uses the tightest reported monthly cap, matching the menu reading.

- Account navigation keeps the quota scoped to the selected account. The
  Providers popover follows that account's chart button and reveals the row
  when needed. Statistics and the popover can each open the current charts in
  a standalone window with its own account selection and a remembered frame.
- Reuse existing quota measurements with their original timestamps. Record
  provider, stable account, window, a digest of the verified identity, reset
  time and used percent. Deduplicate repeated timestamps. Keep saved
  observations across resets without an age limit in
  `~/Library/Application Support/AI Fleet/weekly-quota-history.json`.
  The overview opens on the latest recorded cycle for the selected provider,
  account, and quota window. Its header shows Cycle or Past cycle between the
  arrows at the right, with the cycle dates on hover. The
  user can return to the previous verified account and see its recorded cycles.
  Opening a different account never substitutes another account's readings. The
  info legend shows the scheduled cycle dates. Overlapping schedules include
  clock times. Previous cycles display measured usage and the pacing plan. The two
  hourly charts remain on the selected recent range. Provider replies supply
  the current measurement and quota history starts at the first saved observation.
- The provider's reset times delimit the cycles. Up to 60 seconds of reset-time
  rounding can identify the same cycle. A passed reset time never implies a
  fresh balance. A decrease within one cycle breaks the plotted series and
  restarts the forecast evidence after the correction. A later reported reset
  and a lower usage reading can establish an early reset. The next window start,
  derived from its reset time, must precede the old scheduled reset and agree
  with the surrounding observations within the clock tolerance. The archived
  chart marks that start with an Early reset line, hatches the unused part of
  the old scheduled cycle across the height of the plot and dashes the plan
  through that part. Hover shows both reset times.
- The pacing plan divides the quota across the cycle's days. Weekly cycles
  have seven 24-hour steps, starting at about 14.29%. Kimi refreshes monthly
  on the subscription cycle. The API provides the upcoming reset, so the
  monthly plot estimates the start by subtracting one UTC calendar month.
  That yields 28–31 daily steps and preserves the reset's clock time. The
  allowance reaches 100% at the start of the last day and holds through reset.
  The plot spans the quota cycle. The
  calendar grid and date labels follow the device's local midnights, including
  daylight-saving transitions. The monthly plot skips labels when space is
  limited and retains the midnight grid. The gray plan steps are 24 hours apart from the
  cycle start. Headroom is the current day's plan minus observed usage, in
  percentage points. Blue steps show reported cumulative use, with green fill
  below the plan and red fill above it. See [Kimi billing-cycle rules](https://www.kimi.com/en/help/membership/membership-update-rules).
- A current sample is at most 15 minutes old, which covers the largest
  10-minute automatic quota interval. Each Mac saves its own observations
  of the shared provider account quota. If readings on
  both sides of a longer gap agree in the same cycle, the overview stays flat
  at the reported percentage. If they differ, a dotted connector joins the
  measured endpoints and hover lists both values and timestamps.
  These gaps leave hourly coverage unknown. Hover beyond the present time
  shows the plan and available forecasts.
- Once one hour of the cycle has elapsed, the window projection uses the
  reported cumulative percent divided by elapsed cycle time. After a downward
  correction it waits for an hour of observations. The second projection uses
  two observations about 24 hours apart, with the earlier observation no more
  than 15 minutes before the target. Keep the quota overview on a fixed percentage
  scale with the 100% limit at its top edge. A hover shows the observed use or
  each available forecast at that time, along with the budget. The gold
  forecast uses the cycle average and the coral forecast uses the last 24
  hours. Complementary dash patterns preserve both colors when the paths
  coincide. Each ends at reset or at the projected limit crossing, whichever
  comes first. The legend identifies the history needed for an unavailable
  forecast while the latest reading is fresh.
- A complete hourly bin requires coverage across the whole hour and a single
  quota cycle. A nonzero change spanning an hour boundary cannot identify the
  spend in either hour. Measured subintervals can still contribute to a partial
  bar. A reset or downward correction inside an hour starts a new subtotal, so
  the bar represents observed use in the latest segment. A measured zero and an
  uncovered hour have distinct treatment. The current hour uses a partial bar
  for the elapsed observed portion. The mint bars show measured hourly changes
  for the selected account. The vertical axis labels the percentage of its plotted
  quota. Average and median describe completely observed hours in the selected
  range, including measured zeroes. Both appear as horizontal guides, with
  color-matched values left-aligned below the title alongside the sustainable rate. The dashed amber
  sustainable rate is remaining quota divided by hours to reset. Old data can still be
  viewed, and the pace and forecast guides require a fresh measurement.

### Local tokens

Token Spend uses timestamps from the retained session records.
Its consecutive hour buckets include the current hour and retain
both occurrences of a repeated local hour at daylight-saving transitions.
Choose a provider and recorded model, with an input, cache and output breakdown.
Standard session roots are shared across logins. The chart groups recordings by
provider and its legend identifies the source on this Mac. Users can change
credentials and continue one session, so a session ID
cannot establish which account handled an individual request. Local counts
cannot assign a portion of account quota to a machine.
The cache aggregates up to seven days of token events by their timestamps.
Elapsed time advances the displayed hourly range. It does not initiate journal
reads. An hour after the last scan's coverage stays empty until a scan supplies
data. The average and median follow the selected model and token series across
available local logs. Both guides use complete scanned hours, including hours
with zero recorded tokens. A scan covers the period through its start, when the
earliest files can be read. Observed events beyond that boundary can appear in
a partial hour. The scan completion time is reported separately.

`QuotaHistoryTests` covers native cap and hourly mark geometry, separate
accounts and model windows, deduplication, freshness, projections, spikes,
gaps, corrections, resets and the repeated local hour.
`WeeklyQuotaPacingTests` covers selection, budget and reset states.

## Evidence and checks

The installed Kimi Code 2.1.1 package supplies the current journal contract:
`packages/agent-core-v2/src/agent/loop`, wire records and profile operations in
its bundled `dist/main.mjs`. Upstream references:

- [Kimi session storage](https://github.com/MoonshotAI/kimi-code/blob/main/docs/en/guides/sessions.md)
- [Legacy Kimi wire records](https://github.com/MoonshotAI/kimi-cli/blob/main/src/kimi_cli/wire/file.py)
- [Legacy Kimi usage fields](https://github.com/MoonshotAI/kimi-cli/blob/main/packages/kosong/src/kosong/chat_provider/__init__.py)
- [Qwen recording contract](https://github.com/QwenLM/qwen-code/blob/main/packages/core/src/services/chatRecordingService.ts)
- [Qwen storage paths](https://github.com/QwenLM/qwen-code/blob/main/packages/core/src/config/storage.ts)
- [Qwen usage conversion](https://github.com/QwenLM/qwen-code/blob/main/packages/core/src/core/openaiContentGenerator/converter.ts)

`ProviderUsageAnalyticsTests` protects request deduplication, cache/reasoning
subsets, model changes, local midnight, malformed records, nested discovery,
provider separation, aggregate-cache reuse and backward-compatible snapshots.
Run `make check` for these and existing provider checks. On a machine without
retained Kimi/Qwen logs, fixtures establish parser behavior; real usage totals
cannot be verified until a CLI has written accounting records.
