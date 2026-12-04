# Security

## Credential boundary

AI Fleet reads existing provider credentials from the current user's home
directory. Kimi and Codex credentials are used only for HTTPS requests to the
corresponding provider endpoints documented in the architecture. Claude
credentials also provide subscription quota status; Qwen credentials are used
for local auth detection. Explicit Sign out
uses native `codex logout` for Codex after a current-user process preflight;
other providers remove monitored credentials locally without launching their CLI; see [Accounts](business/accounts.md) for exact stores and
limitations. Ordinary status polling does not remove credentials. Tokens are
not logged or shown in the UI.

The optional Kimi API key fallback lives at
`~/Library/Application Support/AI Fleet/config.json`. AI Fleet uses mode `0700`
for its configuration directory and `0600` for saved credentials. Quota
requests use the provider's HTTPS endpoint with bounded response bodies. Keep
real credentials, auth files and environment files outside this repository.

## Independent Codex profiles

Monitoring credentials are created directly by native Codex in separate
`~/Library/Application Support/AI Fleet/CodexProfiles/<UUID>` homes. Explicit save/switch can checkpoint credentials from `~/.codex`; config and history are never copied. Login, logout and account usage always select that exact
home and file credential storage. Directories use 0700 and successful auth files
0600. Redirected auth/config paths are refused. UserDefaults contains only
account IDs, profile IDs, labels and the active credential-account association. Confirmed shared-login
numeric windows may persist with their measurement time and email as explicitly
stale history; credentials and tokens never enter that cache. Explicit credential switching uses process preflight, private outgoing checkpoints,
identity/path validation and atomic mode-0600 replacement. Active-account polling
uses only the shared home, avoiding parallel refresh consumers. See
[business/codex-profiles.md](business/codex-profiles.md) for isolation and retention.

## Local session overview

Agents reads a bounded tail of the iTerm2 screen and process-bound local
provider metadata through its bundled session engine. The screen API uses a local
Unix socket and a single-use authorization kept in the engine's memory.
Codex and Antigravity file ownership comes from macOS process descriptors.
The engine only reads bounded tails of regular transcripts and caches parsed
metadata while the file version and binding still match. Request and answer
text stays in memory. Jump only selects a
freshly validated existing pane. It never types into terminals. See
[business/agents.md](business/agents.md) for data and lifecycle boundaries.

## Updates

The GitHub repository is the release trust source. The updater and terminal
installer verify the SHA-256 digest of the named archive, enforce size limits
and check the bundle identity, version and code signature before replacement.
Archive extraction uses macOS tar's path and symlink protections.

## Public-source check

Run `make public-audit` before pushing. The audit rejects tracked credential
filenames and searches the working tree and reachable Git history for common
private-key and access-token formats. It reports locations only, never matched
secret values.

## Reporting a vulnerability

Please report vulnerabilities privately through GitHub's private vulnerability
reporting feature in the repository's Security tab. Do not open a public issue
containing credentials, exploit details, or other sensitive data.
