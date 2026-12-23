# AI Fleet Architecture

## Overview

AI Fleet is a native macOS menu-bar application (SwiftUI + AppKit) paired with a bundled Rust `SessionEngine` helper. It monitors account quotas across Codex, Claude, Antigravity, Kimi, Qwen, GLM, and Grok, provides next-launch account switching from both the menu bar and the `ai-fleet` zsh CLI, tracks live local agent sessions in iTerm2, and delivers low-noise macOS notifications with cross-Space window reveal.

## Core Modules (`Sources/AIFleet/`)

- **Lifecycle & Shell Integration**
  - `App.swift`: `.accessory` app entry point, `--fleet-cli` / `--fleet-launch` routing, hotkey registration, `DistributedNotificationCenter` sync for CLI switches, and unified quota/agent polling coordination.
  - `FleetCLI.swift`: Non-interactive CLI invoked via `ai-fleet` in `ai-fleet.zsh` (`status [--json]`, `use <provider> <account>`, shorthand `<provider> <account>`, `switches`).
  - `FleetSnapshot.swift`: The Providers rows the running app saves for the command and the MCP server, and the status report built from them.
  - `FleetMCP.swift`: MCP server over standard input and output (`--fleet-mcp`): read-only status and Switch requests. It cannot switch or confirm.
  - `FleetSwitching.swift`: The record of switches, Switch requests from the MCP server or from a command a program started, and the confirmation the running app shows for them.
  - `ShellLaunchEnvironment.swift`: Generates `~/Library/Application Support/AI Fleet/Shell/ai-fleet.zsh` and `launch.env` using documented provider home variables (`CODEX_HOME`, `CLAUDE_CONFIG_DIR`, `KIMI_CODE_HOME`) without modifying `PATH` or wrapping binaries.
  - `FileSafety.swift`, `ShellUtils.swift`: Shared atomic writes, symlink containment checks, exclusive transition locks, and shell/AppleScript escaping.

- **Status, Quota & Notifications**
  - `StatusService.swift`: Thin polling coordinator for all 7 providers and account-scoped statuses; drives `CodexMonitoringStore.refresh()` on the same unified cadence.
  - `KimiQuota.swift`: Kimi Code subscription usage + Moonshot balance fallback client.
  - `CodexQuota.swift` & `CodexMonitoring.swift`: ChatGPT WHAM usage client, Codex isolated credential profiles, and automatic native-login checkpointing on Switch.
  - `ClaudeQuota.swift` & `ClaudeProfiles.swift`: Claude OAuth usage poller with cooldowns, single-flight coalescing, and token refresh.
  - `AntigravityQuota.swift`, `AntigravityNativeLogin.swift`, `AntigravityUsage.swift`: Antigravity (`agy`) Keychain swap, ACP Google sign-in, and model-group quota parser.
  - `QwenTokenPlan.swift`, `GLMCodingPlan.swift`, `LocalProviderAuth.swift`, `ProviderCatalog.swift`: Qwen local auth & Bailian token-plan quota, GLM Keychain API keys & Z.ai quota, and provider metadata.
  - `NotificationService.swift`, `AccountSignOutAlerts.swift`, `NotificationSounds.swift`: Deterministic quota/sign-out/agent banners, auto-withdraw on quota reset or re-login, and startup orphan pruning.

- **Accounts & Actions**
  - `Accounts.swift`: Provider-independent accounts with stable Greek badges (`α..κ`).
  - `ProviderActions.swift`: Unified `FleetActions` + `ConnectionActionPolicy` shared by menu rows and Settings (eliminating duplicated busy/auth/switch logic).
  - `ProviderTerminalLaunch.swift`: Isolated provider profiles, next-launch selection, and one-off Launch in Terminal.

- **Agent Sessions & Window Reveal**
  - `AgentSessions.swift` & `AgentAlerts.swift`: Communicates with bundled `fleet-session-engine` over newline-delimited JSON, tracks state transitions with a 15-second short-turn filter for `✅ Reply ready`, 10-minute default TTL auto-expiration, and immediate retirement on `Opened`/`Idle`/`Working`.
  - `WindowReveal.swift`: Cross-Space and cross-display reveal via SkyLight (`SLSManagedDisplaySetCurrentSpace` + `_SLPSSetFrontProcessWithOptions` + `SLPSPostEventRecordTo`), Accessibility `AXRaise` fallback, and pointer warp onto the target display.

- **UI (`Sources/AIFleet/UI/`)**
  - `StatusBarController.swift`: `NSStatusItem` + borderless `FleetMenuPanel` (native macOS 26+ glass / visual effect blur).
  - `AIFleetMenuView.swift`: Main menu container, header, tab container, toast overlay, footer, and Options menu.
  - `ProviderLimitRow.swift`: Provider row with 1-click hover `Switch`, quota windows, reset countdowns, and `ActionMenu`.
  - `MenuChrome.swift`, `MenuLegendView.swift`, `FleetPalette.swift`: Reusable chrome, bookmark tabs, overlay scrollers, help legend, and semantic palette.
  - `MenuAgentsSection.swift`, `CodexProcessesView.swift`, `SettingsView.swift`, `AccountsSettingsView.swift`, `LogsView.swift`.

## Bundled Rust Session Engine (`SessionEngine/`)

- `process.rs` & `model.rs`: Kernel process table + TTY ancestry + iTerm2 pane matching.
- `iterm.rs`, `iterm_api.rs`, `iterm_bridge.m`: iTerm2 local socket screen reader and ScriptingBridge pane jumper (skips early `[app activate]` on background notification jumps so `WindowReveal` owns Space switching).
- `content.rs` & `activity.rs`: Per-vendor screen state parsers and redacted screen approval extraction for **Codex, Claude, Antigravity, Kimi, and Qwen**.
- `session_data.rs`, `codex_metadata.rs`, `antigravity_metadata.rs`: Process-bound transcript parsers (Claude `sessions/<pid>.json`, Codex writable JSONL + `session_index.jsonl`, Antigravity `presence/<uuid>.lock` + `transcript.jsonl`, Qwen `sessions/<pid>.json` + `projects/*/chats/<id>.jsonl`) extracting requests, replies, pending questions, and pending tool calls.
