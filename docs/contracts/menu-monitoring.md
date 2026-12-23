# Menu monitoring and local builds

## Menu data

Enabled providers remain visible without an installed CLI or verified login.
The Providers tab lists labelled accounts in stable badge order. An account row
shows the badge and name and holds that account's provider rows: working ones
first, each half by provider name. A provider row inside an account omits the
badge; its actions and confirmations still name it. Setup rows have no saved
account, create no records and only open connection setup. Existing internal
native-default metadata remains readable without consuming a badge. Rows with
no labelled account follow the accounts and show `(Unassigned)`.

Account rows fold and unfold independently, in one step, without moving the
rows above them or the scroll position. A folded account lists its providers on
its own line with the marks of their rows: a launch default in the primary
color, low quota in amber or vermilion, and `×` or `?` for a provider that
needs sign-in or has no limits. A folded account always takes one line. When its
providers do not all fit, the line keeps whole names, first the launch defaults,
then quota warnings, then the rest in their order, and counts the others as
`+N`, in a warning's color when one of them has low quota. A long
account name gives way to that line. An account starts unfolded while one of its
providers is the launch default, signed in or not. A fold or unfold made by
hand is saved by account ID under `menu.accountFolds`, survives restarts and
always wins over the start rule. Within one menu opening the rule only
unfolds: an account opens once it is seen in use, and a Switch never folds an
account in an open menu. **Expand all** above the accounts unfolds every account, and reads
**Collapse all** once all are open; either is saved as a choice made by hand
for each account. A new account follows the start rule, and removing an
account drops its saved choice; hiding a provider or signed-out accounts does
not.

MonitoringSummary counts saved, labelled connections of enabled providers.
Setup and internal fallback rows are excluded. A current zero quota counts as
measured; stale/unavailable measurements do not. Last checked is the newest
saved-connection observation.

Each quota window uses the same three columns across providers. The period is
left-aligned, the remaining percentage is right-aligned in the same monospaced
font, and reset dates start at a shared position. The menu rounds the displayed
percentage to the nearest whole number, with halves rounded up. Availability,
blocking, and thresholds use the original measurement.

ProviderStatus carries an optional typed quotaFailure with conservative typed
fallbacks from authentication/quota state. Display text never determines the
failure kind. Account and profile adapters preserve the explicit reason. Native
Claude login remains independent of unavailable or expired usage credentials.
Antigravity verifies Google identity before attributing quota. Kimi
subscription percentages and Open Platform currency balances remain distinct.

Unexpected sign-out alerts observe the native credential source and verified
saved profiles during their existing checks. Unavailable observations and
synthetic menu rows cannot establish logout. Fleet remembers a confirmed login
across restarts and suppresses explicit sign-out from Fleet and from the
Claude, Codex and Kimi logout commands handled by its launchers. Native
commands outside Fleet expose authentication state without the user's intent.

QuotaResetState distinguishes Not reported, upcoming and Reset due. A passed
date never proves quota replenishment. Countdown helpers use injected time,
round positive fractions up to seconds and omit only leading zero d/h/m/s
components (`2h 0m 5s`, `1d 0h 0m 0s`). The menu shows Not reported as `—` and
Reset due as `due`; a reset today shows its time (`10:58`), other days add the
date (`9 Nov 10:58`). Hovering a date swaps the same fixed-width cell to a
live countdown without tooltip, animation or row movement.
The hourglass on a signed-in provider header uses the separately reported
one-time reset balance. Its `—` means the inventory is unconfirmed. Its `0`
comes from a confirmed empty inventory. The card uses the same fixed header
position across providers. It lists reported reset types and deadlines,
and the hover target stays confined to the hourglass and count.
MenuLegendSection provides semantic sections for future design composition.

## Stable account badges

The first ten real accounts use α β γ δ ε ζ η θ ι κ. Existing full-alphabet
support remains; ten is a tested capacity, not a maximum. Letters follow the
user's order: reordering renumbers, removal closes the gap, and restarts or
provider selection never renumber accounts.

## Menu preview

`make preview` builds and opens `AI Fleet Preview`, a separate app for judging
the Providers tab by hand. It is the same Providers views inside a copy of the
menu's header and footer, with invented accounts: 4 accounts, 8 accounts, or
every provider with long names. Its bundle ID is `dev.ai-fleet.preview`, its
menu-bar item carries the word Preview, and it lives under
`~/construction_side/<project>.noindex/preview`, never in `/Applications`.

The preview starts none of the real app's services: no login or provider
profile is read, no agent session, process or network request is made, and no
notification, update, login item or shortcut is registered. Its provider menu
lists the same entries, but only Switch does anything, and only to the invented
launch default. Settings are saved under its own bundle ID. The preview code is
compiled only with the `FLEET_PREVIEW` flag that `scripts/preview.sh` passes;
the invented fixture is compiled only in debug builds. Release builds contain
neither.

## Signing and permission diagnosis

`make signing-info` inspects the local bundle and `/Applications/AI Fleet.app`:
identifier, version, architectures, signing metadata, designated requirement
and strict verification. It does not launch the app or change privacy grants.

`make bundle-app CODE_SIGN_IDENTITY='<existing identity>'` selects a signer;
the default `-` is explicitly ad-hoc. Signing proceeds inside out and errors
abort the build. There is no fallback when the selected identity is unavailable.
Certificates, Keychain trust, Developer ID and notarization are separate work.

Observed installed/local ad-hoc bundles have different cdhash-based designated
requirements. This is a plausible contributor to renewed privacy prompts, not
a reproduced explanation for the reported incident. macOS uses designated
requirements to identify signed code across versions; see Apple's
[distribution signing guidance](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac/).

File access originates in local readers of provider history and the session
engine's process-bound transcript readers. A transcript/project can resolve
inside protected Documents/Desktop paths. iTerm integration in the session
engine uses Automation. These are distinct permissions under System Settings >
Privacy & Security > Files & Folders and Automation. Build tooling running under
a terminal has a different responsible process from the installed app. No TCC
reset, direct TCC database access, quarantine removal, broad disk grant or
protected-folder probe is part of diagnosis. Actual permission persistence
must be checked after a signing identity is available and installation is authorized.

## Distribution

Future releases contain only native arm64 application and engine executables,
packaged as aarch64 ZIP plus checksum and terminal installer. Intel is rejected
before release building and latest installation. Explicit historical Intel
installer versions remain available when their published asset exists. Old
releases are not modified. The updater rejects unsupported architectures before
network access. Stage five does not run a release, publish, install or relaunch.
