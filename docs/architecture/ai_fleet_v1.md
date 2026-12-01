# AI Fleet v1 Architecture

## Overview

AI Fleet is a tiny native macOS menu-bar application built with SwiftUI. It shows the current status and remaining limit for installed AI coding-provider lanes — Codex, Kimi, Claude, Qwen, and Gemini — and refreshes once per minute.

## Components

```
┌─────────────────────────────────────────┐
│        NSStatusItem + FleetMenuPanel    │
│ (StatusBarController + Menu SwiftUI)    │
└─────────────────┬───────────────────────┘
│  @EnvironmentObject
▼
┌─────────────────────────────────────────┐
│           StatusService                 │
│   (@Published ProviderStatus × 5)       │
└─────────────────┬───────────────────────┘
│  URLSession polling
▼
┌─────────────────────────────────────────┐
│  Kimi: api.kimi.com/coding/v1/usages    │
│        or api.moonshot.ai/v1/users/me/  │
│        /balance                         │
│  Codex: chatgpt.com/backend-api/wham/   │
│         /usage                          │
│  Claude: api.anthropic.com/api/oauth/   │
│          usage                          │
│  Qwen: local install + auth detection   │
└─────────────────────────────────────────┘
```

## Data flow

1. `AppDelegate` sets `NSApplication` activation policy to `.accessory` so no dock icon appears.
2. `StatusService.start()` begins refreshing provider state every 60 seconds.
3. `StatusBarController` owns the menu-bar icon and hosts `AIFleetMenuView` inside `FleetMenuPanel`, a borderless non-animated `NSPanel` with `.menu` blur, centered under the icon and clamped to the visible screen.
   `FleetIcon.menuBarImage()` draws the original clipper as an 18-point native
   vector template; macOS supplies its appearance color. Application PNGs live
   in `AppBundle/Assets.xcassets/AppIcon.appiconset`. Approved sources and previous
   icons are retained in [the icon collection](../assets/icon-collection/README.md).
4. `GlobalHotKey` registers `⌘⇧I` to toggle the same menu panel as clicking the menu-bar icon.
5. Each provider returns a `ProviderStatus` with `ok`, `limited`, `offline`, `noKey`, or `notInstalled` state.
6. `AIFleetMenuView` observes `StatusService` and re-renders on every change.
7. `UpdateService` resolves the latest GitHub Release for the current CPU,
   verifies the published checksum and application bundle, atomically replaces
   the installed app, and relaunches it.

## Models

- `CodexMonitoringStore` — persistent UUID/label metadata, independent protected
  CODEX_HOME directories, browser login/logout/cancel, and in-memory quota
  measurements. A 60-second timer checks a 300-second refresh interval.
  Credential consumer locks are keyed by home; browser login additionally shares
  one callback lock. `accountProviderRows` builds the same account/badge identity for compact quotas.
  The standard CLI home is an internal read-only source for its matching account, not an extra row. [Profile contract](../../business/codex-profiles.md).

- `ProviderStatus` — subscription row ID, provider ID, display name, state,
  quota windows, optional account metadata, and an account notification scope.
- `AccountStore` — provider-independent accounts with stable badges, provider
  associations, and preserved legacy connection paths/selections. Global
  associations have unique row IDs without credential directories. Native
  credentials remain with the provider CLI.
- `ClaudeQuotaPoller` — actor that coalesces in-flight usage requests, caches
  successful quota measurements, and persists per-identity retry cooldowns.
  `ProviderStatus.quotaNotice` distinguishes last-known/paused quota from login
  or connectivity failures; stale measurements are excluded from notifications
  and the compact menu's Lowest selection.
- `GeminiLoginSnapshot` / `GeminiQuota` — native file-backed Google OAuth,
  verified email, Code Assist project/tier and per-model quota. `GeminiQuotaPoller`
  coalesces reads and caches by hashed access credential for five minutes. It
  respects Retry-After in memory. Native CLI owns Google credential renewal;
  API/Vertex and encrypted storage remain outside the integration.
- `KimiCodeUsageResponse` — Kimi Code subscription usage payload.
- `KimiBalanceResponse` — Moonshot balance fallback payload.
- `CodexUsageResponse` — ChatGPT WHAM usage payload.
- `CodexAuth` — minimal `~/.codex/auth.json` shape.
- `ProviderCatalog` — supported provider list, executable names, and local credential paths used for install/login detection.

`ProviderStatus` carries independent authentication and quota states alongside
its existing transport/threshold state. Native login confirmation survives usage
endpoint failure; explicit credential rejection requires sign-in. All profile,
connection, account, and notice transformations preserve the independent fields.
`hasCurrentQuota` gates Lowest and notifications, excluding unknown, unsupported,
stale, unauthenticated, and unavailable measurements. StatusService checks one canonical global connection per provider, then matches
the reported email through AccountStore. Its globalAccountIDs maps observed
identity to badges; legacy manual selections do not control the current login.
Inactive associations receive no quota or reported identity. Ambiguous labels
receive no current row; the provider summary retains the actual native status.

## UI

- `AIFleetMenuView` — one row per connected account/provider pair, sorted by
  tool, then strictly Greek badge regardless of selection. Parenthesized badges follow
  the provider name; aligned left columns show current, lowest, and measurement
  availability markers. `MenuConnectionState` determines ○/×/? and gray from
  current limit availability independently of configured authentication.
  Each row reports its own missing-limit reason, login progress and errors.
  Name-click actions (native `ActionMenu`) preserve actual login state and per-account
  Codex isolation. The menu opens below the name and starts with email and plan. `MenuOperationStatus` combines the actual monitoring lifecycle
  (Active/Paused) with transient operations and update errors; Checked shows the last check and Limits counts
  current measurements. The legend uses Capacity, Access and Marks, with shared rotated vector arrows.
  Commands remain compact; the menu panel's blur mask owns the corners;
  content stays transparent. Long connection lists use a measured bounded scroll
  area; short lists retain natural height. [Accounts](../../business/accounts.md)
  owns presentation and matching semantics.
- `SettingsNavigation` — shared, transient tab/add-provider navigation, including
  requests delivered while the existing Settings window is already open.
- `AccountsSettingsView` — account editor in the existing Settings window's
  Accounts tab. Its inline email/provider form adds and signs in; cancellation
  does not create metadata. New associations do not create credential folders. It
  renames labels, removes metadata, opens native CLI sign-in, and owns global
  provider visibility controls. The editor picker never changes the working
  account. Codex saved login uses its own home; activation replaces standard credentials;
  other provider sign-ins retain their canonical native-default connection.
  Folder imports are deferred. Codex save/switch updates only credentials and
  preserves standard state; no terminal launch is exposed. Legacy files are preserved.
  General has no provider/account controls. There is no
  account-management window. Settings has a bounded 500 × 640 point layout with
  scrolling so SwiftUI fitting-size changes cannot collapse it to a narrow strip.

## Configuration

- Kimi Code credentials: the slot and region named in `~/.kimi-code/config.toml`, else `~/.kimi-code/credentials/kimi-code.json`.
- Kimi API key fallback: `~/Library/Application Support/AI Fleet/config.json` (`kimiApiKey`) or `KIMI_API_KEY` environment variable.
- Codex token: read automatically from `~/.codex/auth.json`.
- Statistics: none since 2.0. `StatisticsRemoval` deletes the caches and
  preferences earlier versions kept for them on launch.
- Claude login detection: `claude auth status` JSON plus its exit code, executed
  off the UI thread with a 10-second timeout. The CLI resolves the active auth
  source (including macOS Keychain); `.claude.json` is not login evidence.
- Qwen login detection: parsed OAuth token fields in local credential files
  such as `~/.qwen/oauth_creds.json`. Expired access needs a refresh token;
  these credentials are not validated with the server.
- Claude quota retrieval: `GET https://api.anthropic.com/api/oauth/usage` with the
  existing CLI profile's OAuth token and `anthropic-beta: oauth-2025-04-20`.
  `ClaudeQuota.swift` reads the active profile's `.credentials.json`, falling
  back to the selected profile's scoped Keychain service through
  `/usr/bin/security`. It never refreshes or writes Claude credentials. Only the
  main 5h/7d subscription windows are displayed; redirects are rejected.
  Source reference: https://github.com/steipete/CodexBar/blob/main/docs/claude.md.
- Qwen quota retrieval is unsupported. Login and quota errors remain separate
  in both the menu and Settings; opening either surface requests a fresh check.
- Codex authentication: `CodexAuthentication.swift` provides a current-user
  command-name process inventory and a nonblocking credential-consumer gate.
  AccountStore runs native browser login with pending/cancel state; ProviderLogout
  delegates Codex logout to that CLI. Running Codex processes or failed inventory
  refuse mutation. CodexAccountUsageReader holds the same gate for the full
  app-server lifetime and removes inherited account/home overrides. Native auth
  output is discarded; only generic failures and PID-only refusal are displayed.
- Local sign-out: `ProviderLogout.swift` delegates Codex to native logout and otherwise deletes only the monitored global
  credential stores and cached identity fields. Claude uses Security.framework
  to delete and verify its native Keychain item, without executing its CLI.
  `StatusService` serializes refresh lifetimes, blocks new refreshes/sign-in
  during logout, waits for outstanding token renewal, then clears the target
  provider's displayed auth/quota. Failure becomes unknown auth with an explicit
  error and retry action. File-backed and external-store limits are documented
  in [Accounts](../../business/accounts.md). Tests use temporary homes, injected
  Keychain operations, and a delayed credential write to verify cancellation.
- Claude profile and launch boundaries:
  [business/accounts.md](../../business/accounts.md).

## Delivery and updates

- Annotated `vMAJOR.MINOR.PATCH` tags trigger native Apple Silicon
  builds in GitHub Actions.
- Release ZIPs and their SHA-256 files are attached to GitHub Releases.
- In-app update checks follow the public HTTPS latest-release redirect and
  validate the exact repository/tag destination, avoiding the unauthenticated
  GitHub API rate limit. Downloads use fixed architecture-specific asset names;
  check and download failures retain their actual stage and HTTP status.
- In-app updates accept only HTTPS assets from `RoTorEx/ai-fleet`, require the
  expected architecture-specific filenames, verify SHA-256, bundle identifier,
  release version, and code signature, then replace the running app.
- The updater never removes macOS quarantine attributes. Developer ID signing
  and notarization remain required for frictionless public distribution.

## Extension points

- Add more lanes by extending `StatusService` and `AIFleetMenuView`.
- Make the refresh interval configurable.
- Surface errors inline or via notifications.
