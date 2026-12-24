# Design

Visual and interaction design for AI Fleet lives here, next to the code it
describes, so a design change and its implementation can land together.

Each surface gets a folder with a self-contained `index.html` board: no build
step, no external assets, opened straight from disk. A board shows every state
of the surface on realistic data, names the rules that produce those states,
and lists the decisions still open.

A board is a proposal until the user accepts it. Implementation starts only
after acceptance; the accepted behavior is then recorded in `business/*` or
`docs/features/*`, which remain the source of truth. The board stays as the
visual reference and is updated when the design changes.

| Surface | Board | Status |
| --- | --- | --- |
| App prototype | [`app/index.html`](app/index.html) | Proposal for workflow review |
| Notifications | [`notifications/index.html`](notifications/index.html) | Revision 4 accepted 2026-11-22 |
| Providers menu | [`providers/round-3/index.html`](providers/round-3/index.html) | "In use open" released in 2.2.0 |
| Switch confirmation | [Pictures of the built window](#switch-confirmation) | Released in 2.3.0 |

## App prototype

Open [the prototype](app/index.html) in a browser. The review bar switches
screens, themes, and fixtures. **Reset demo** restores the example data.
Example accounts, sign-in, terminal jumps, process actions, and notification
banners run inside the page. Changes live in memory until reset or reload.

- In **Agents**, select **Needs you**, open a session's **Context**, and jump
  to its pane. In **Processes**, cancel a stop, then confirm it on the same
  example process.
- From **Settings → Accounts**, add an example account and try its sign-in
  flow. Use a provider's status button to open scoped **Logs** or
  **Notifications** to follow a banner to its destination.

Its quota chart, Token Spend and Quota History screens predate Fleet 2.0, which
removed statistics; they are no longer a proposal.
The [roadmap](../ROADMAP.md) tracks the proposed native changes.

## Notifications

Open the board with `open design/notifications/index.html`. Append
`?theme=light` or `?theme=dark` to force a theme.

The board approximates the macOS banner. To judge the real system rendering of
the proposed texts (truncation, line count, font weights), run
`design/notifications/preview.sh`; its header lists the options.

## Providers menu

Three rounds of sketches, drawn on 23 December 2026 with invented accounts:
[round 1](providers/index.html), [round 2](providers/round-2/index.html) and
[round 3](providers/round-3/index.html). The menu follows
[In use open](providers/round-3/02-in-use-open.html) from round 3.

- [Built against the menu of 2.1.4](providers/build-02-in-use-open/index.html)
  compares both at the menu's real width.
- [`build-03-menu-2.2.1/`](providers/build-03-menu-2.2.1) shows the menu with
  **Expand all** / **Collapse all** and folded accounts on one line.

## Switch confirmation

The question AI Fleet asks before a program switches an account, as built:

- [asked through MCP](providers/build-04-mcp-confirmation/confirmation-window.webp)
- [asked through the `ai-fleet` command](providers/build-05-command-confirmation/confirmation-window-command.webp)
- [the setting that turns the command's question off](providers/build-05-command-confirmation/settings-account-switching.webp)
