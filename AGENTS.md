# AGENTS.md

This file should be a router, not an encyclopedia.

## Local routing

Read these only when the task requires them:

- For product behavior or domain logic, read `BUSINESS.md` and only the relevant
  module from `business/*`.
- `TASK.md` — task queue (process tasks in order; remove completed task sections).
- `CHANGELOG.md` — release progress (update on releases).
- `README.md` — quickstart, docs map, current product surface.
- `docs/architecture/*` — design truth (agents choose scope; keep schemas/diagrams/relationships up to date).
- `docs/contracts/*` — stable contracts and boundaries.
- `docs/features/*` — accepted feature behavior.
- `docs/ideas/*` — idea triage only.
- `design/*` — HTML design boards per surface; a proposal until the user accepts it, then the visual reference (see `design/README.md`).
- `docs/reports/*` — reports/history only when relevant.

## Local rules

- Write authored code, comments, docs, plans, generated labels, and commit text in English; keep original-language source data and behavior-bearing fixtures unchanged.
- Account switching must never change how or from where provider executables run. Do not add PATH entries, command shims, wrappers or shell-startup edits; select accounts only through the provider's documented environment or configuration. See `business/provider-switching.md`.

## Rule priority

1. Application/platform rules and hard safety/security/boundary constraints
2. Current user instruction
3. Project truth docs
4. General best practices
