# Provider CLI updates

Fleet tells the user when a newer version of an installed provider CLI exists
and installs it on request. Homebrew and npm own the installation; Fleet only
runs their documented commands. Fleet never changes how or from where a
provider executable runs, and it does not update itself here.

## Packages

| Provider | Packages Fleet checks |
| --- | --- |
| Codex | cask `codex`, formula `codex`, npm `@openai/codex` |
| Claude | casks `claude-code` and `claude-code@latest`, npm `@anthropic-ai/claude-code` |
| Kimi | formula `kimi-code`, npm `@moonshot-ai/kimi-code` |
| Qwen | formula `qwen-code`, npm `@qwen-code/qwen-code` |
| Antigravity | cask `antigravity-cli` |
| Grok | npm `@vibe-kit/grok-cli` |

Every installed package of a provider is offered separately, so updating all
of them reaches every copy the package managers know about. All accounts of a
provider run the same installed CLI, so one update serves every account.
Native self-updating installs outside these managers are not offered.

## Finding updates

- `brew outdated --json=v2 --greedy` lists outdated formulae and casks. Brew
  refreshes its package data on its own schedule. Pinned formulae are skipped.
- `npm outdated --global --json` lists the global npm packages of the first
  `npm` on Fleet's executable search path.
- Fleet checks at launch, every three hours, and on manual Refresh when the
  last check is older than ten minutes. Output that cannot be read offers
  nothing. Only enabled providers are shown.

## Presentation

- A small gray arrow follows the provider name on each of its rows. Its help
  shows the installed and available versions. While a requested update
  installs or waits its turn, a faint clock replaces the arrow. The row's action menu lists
  **Update <Provider> <installed> → <available>** at the bottom, below the account actions.
- The options button carries a small gray dot. A **CLI Updates (n)** submenu
  leads the options menu with each update and, for more than one, **Update All**.
- While an update runs, the header shows `Updating <Provider> …`. A finished
  update reports the new version. A failure keeps the package manager's last
  error line in the header and marks its item `Retry … · failed` until a retry
  succeeds or a later check no longer lists the update; another update's
  success never hides it.

## Running sessions

An update installs as soon as it is requested and never stops or waits for a
running session. Sessions started afterwards run the new version; running
sessions keep the version they started with, so the user can update again
whenever a newer release appears.

- Formulae upgrade with `HOMEBREW_NO_INSTALL_CLEANUP=1`, which keeps the
  previous keg that running sessions still read.
- A cask upgrade removes the previous version's directory, and npm replaces
  the package directory. A running session keeps its loaded executable, but a
  helper it starts later from those files can be missing (Codex starts
  `codex-exec-server` from its cask directory). Such a session may then fail a
  tool call; resuming it starts the new version. Fleet does not copy or keep
  versions itself, since the package managers own the installation.
- Updates run one at a time, and a check never runs during an install, since
  Homebrew holds one lock.
- A formula upgrade also upgrades the dependencies Homebrew requires and the
  installed dependents it rebuilds, which can include large toolchains such as
  `rust` with `llvm`. Fleet allows an install four hours: stopping Homebrew
  midway leaves upgraded libraries with unlinked dependents. Fleet checks again after the queue empties.

## Checks

VendorUpdateTests covers brew and npm parsing, pinned and unrelated packages,
malformed output, upgrade commands and the kept formula keg. MenuContractTests covers the options submenu. Set
`FLEET_TEST_LIVE_UPDATES=1` to read the installed Homebrew and npm without
installing anything.
