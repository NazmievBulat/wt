# `wt` — Worktree Orchestrator for Monorepo Development

**Date:** 2026-03-11
**Status:** Approved
**Author:** Bulat + Claude

## Problem

Managing multiple git worktrees across a large Nx monorepo (34 apps, 53 libraries) requires constant context-switching between terminals, manual dependency management, and no unified view of running dev servers or Claude Code agent sessions. Cursor's integrated terminal is buggy, driving a move to plain terminals.

## Solution

A Bash CLI (`wt`) + Zellij terminal multiplexer with a declarative layout. Three workload layers — daemons, agents, interactive — separated visually with a persistent status bar.

## Implementation Language

`wt` is a **Bash script** using:
- `jq` for JSON session files
- `yq` for YAML config parsing
- Zellij CLI actions for pane management
- Standard Unix tools (`curl`, `git`, `pnpm`)

No Node.js or compiled dependencies — keeps it lightweight and portable.

## Architecture

### Zellij Layout

```
┌──────────────────────────────────────────────────────────┐
│ STATUS BAR: 1-row pane running `watch wt status`         │
├──────────────────────────────────────────────────────────┤
│                                                            │
│                INTERACTIVE PANE (focused work)             │
│                                                            │
├──────────────┬──────────────┬────────────────────────────┤
│ daemon panes │ agent panes  │ (auto-created as needed)   │
└──────────────┴──────────────┴────────────────────────────┘
```

- **Status bar (top):** A 1-row command pane running `watch -n5 wt status`. Not a Zellij plugin — just a pane sized to 1 row. Always shows dev sync status, agent states, Claude/Zellij versions.
- **Interactive pane (middle):** Large. Where the user works. Clean.
- **Bottom strip:** Compact panes for daemons and agents. Real terminals with scrollable output.

### Pane Routing Strategy

Zellij cannot address panes by name via CLI. `wt` maintains a pane registry:

1. When `wt` creates a pane (`zellij run -- <cmd>`), it captures the new pane's ID
2. Pane IDs are stored in `~/.wt/sessions/<name>.json` alongside session metadata
3. To route a command to a specific pane: `zellij action focus-pane-with-id <id>` then `zellij action write-chars "<cmd>\n"`
4. If a pane ID becomes stale (pane was closed manually), `wt` detects this and re-creates the pane

Pane ID discovery: `zellij action dump-layout` outputs current layout with pane IDs. `wt` parses this to reconcile its registry on startup.

### Interaction Levels

| Level | What | How |
|-------|------|-----|
| Glance | One-line status per worktree/agent | Status bar (top pane), always visible |
| Peek | Full terminal output as overlay | `Ctrl+Alt+f` floating pane, `Esc` to dismiss |
| Focus | Full interactive terminal | Click or `Ctrl+Alt+N` to switch pane |
| Dashboard | Rich table of all worktrees | `Ctrl+Alt+d` floating pane |

### Keybinds

Custom Zellij config that avoids conflicts with Zellij defaults (`Alt+N` is tab switching):

| Key | Action |
|-----|--------|
| `Ctrl+Alt+d` | Toggle floating dashboard |
| `Ctrl+Alt+f` | Float-peek focused bottom pane |
| `Ctrl+Alt+1..9` | Focus bottom pane by index |
| `Esc` | Dismiss floating pane (Zellij native) |

## `wt` CLI Commands

### Worktree Lifecycle

| Command | Description |
|---------|-------------|
| `wt new <name>` | Fetch main, create worktree + branch `<name>` from `origin/main`, `pnpm install`, open Zellij pane |
| `wt rm <name>` | Full teardown (see below) |
| `wt list` | All worktrees with branch, ahead/behind, dep freshness |
| `wt update <name>` | Rebase onto main, install deps if lockfile changed, restart server if running |
| `wt update --all` | Update all worktrees |

**`wt new <name>` details:**
1. `git fetch origin main`
2. `git worktree add <worktree_dir>/<name> -b <name> origin/main`
3. If branch or directory already exists → error with message
4. `cd <worktree> && pnpm install`
5. Create Zellij pane, record pane ID in session file

**`wt rm <name>` teardown order:**
1. Stop dev server if running
2. Interrupt Claude Code agent if running
3. Confirm if dirty working tree (uncommitted or untracked files)
4. `git worktree remove --force <path>`
5. `git branch -D <name>`
6. Close Zellij pane
7. Delete `sessions/<name>.json`

**`wt update <name>` details:**
- Uses `git pull --rebase` (not `--ff-only`) to handle worktrees with local commits
- If rebase fails (conflicts), aborts rebase and notifies via status bar: `<name>: ⚠ rebase conflict`
- Checks `pnpm-lock.yaml` changes → runs `pnpm install` if needed
- Restarts dev server if one was running in this worktree

### Agents

| Command | Description |
|---------|-------------|
| `wt agent <name> "<prompt>"` | Launch Claude Code in worktree's Zellij pane with task |
| `wt agent <name>` | Launch interactive Claude Code session (no prompt) |
| `wt agent:status` | Show all agent sessions and states |

Agent sessions stay alive after completion (terminal remains open for review). Session metadata stored in `~/.wt/sessions/<name>.json`:

```json
{
  "worktree": "auth-e2e",
  "path": "/Users/bulat.nazmiev/monorepo/.claude/worktrees/auth-new-e2e-tests",
  "status": "done",
  "started": "2026-03-11T10:00:00Z",
  "prompt": "run e2e tests for auth",
  "session_id": "abc-123-def",
  "pane_id": 7
}
```

**Agent launch:** `wt agent <name> "<prompt>"` runs:
1. `zellij run --name "agent:<name>" -- claude -p "<prompt>" --cwd <worktree_path>`
2. Captures pane ID, writes session file
3. If prompt is omitted, launches interactive: `claude --cwd <worktree_path>`

**Agent resume:** `claude --resume` with stored `session_id`. If resume fails (session expired/corrupt), falls back to `claude --continue`. If both fail, logs error and notifies status bar: `agent:<name> ⚠ resume failed`.

### Daemons

| Command | Description |
|---------|-------------|
| `wt dev <name> [--port N]` | Start dev server in worktree (default: `auth` on `:3000`) |
| `wt dev:stop <name>` | Stop dev server |
| `wt dev:restart <name>` | Restart dev server |

The `dev` worktree runs `auth` on `:3000` by default. Other worktrees use different ports. Port assignments tracked in session metadata — if a port is in use, `wt dev` errors with: `Port :3000 in use by worktree "dev". Use --port to specify another.`

### Dashboard

| Command | Description |
|---------|-------------|
| `wt dashboard` | Open floating Zellij pane with rich status table |
| `wt status` | Print one-line summary (for status bar pane / scripts) |

Dashboard view:

```
┌──────────────────────────────────────────────────────────┐
│  WORKTREE DASHBOARD                                      │
│                                                          │
│  Name          Status    Branch       Port   Agent       │
│  ─────         ──────    ──────       ────   ─────       │
│  dev           ✓ idle    main         :3000  -           │
│  auth-e2e      ✓ done    auth-e2e     -      ✓ done     │
│  pr-fix        ⟳ running pr-fix       -      ⟳ running  │
│                                                          │
│  Main: 2 behind │ Deps: current                          │
│  Claude: v1.2 ✓ │ Zellij: v0.42 ✓                       │
│  [u]pdate  [k]ill  [f]ocus  [q]uit                     │
└──────────────────────────────────────────────────────────┘
```

### Tool Management

| Command | Description |
|---------|-------------|
| `wt claude:update` | Update Claude Code, gracefully stop agents, resume all sessions |
| `wt claude:version` | Show current vs latest version |
| `wt zellij:update` | Save session state, update Zellij, relaunch workspace |
| `wt zellij:version` | Show current vs latest version |
| `wt selfupdate` | Run both `claude:update` and `zellij:update` |

## `wt watch` — Background Daemon

Runs in a daemon pane. Three recurring checks:

### Git/Deps Monitor (every 5 minutes)

1. `git fetch origin main`
2. Compare each worktree's merge-base to `origin/main`
3. Check if `pnpm-lock.yaml` diverged
4. Update status bar: `dev: 3 behind ⚠ deps changed`
5. User runs `wt update <name>` when ready

### Claude Code Auto-Update (every 2 days)

`wt watch` calls `wt claude:update` internally:

1. Check current `claude --version` vs latest available
2. If no update → skip
3. Record all running agent sessions (worktree + session ID + pane ID)
4. Gracefully stop agents (wait for current tool call to finish)
5. Run `claude update`
6. Relaunch each agent with `claude --resume` in its original Zellij pane
7. If `--resume` fails, fall back to `--continue`. If both fail, log and notify status bar.
8. Update status bar

### Zellij Auto-Update (every 2 days, offset by 1 day from Claude)

`wt watch` calls `wt zellij:update` internally:

1. Check current `zellij --version` vs `brew info zellij --json | jq .versions.stable`
2. If no update → skip
3. Save current workspace state:
   - Dump running sessions: `zellij list-sessions`
   - Record all pane IDs + their worktrees from `~/.wt/sessions/`
   - Record all running daemon commands (dev servers, watchers)
   - Record all agent session IDs for resume
4. Gracefully stop all agents (same as claude:update)
5. `brew upgrade zellij`
6. Relaunch: `zellij --layout ~/.wt/layouts/monorepo.kdl`
7. Restart daemons: `wt dev dev`, `wt watch` (re-enters itself)
8. Resume agents: iterate saved sessions, call `wt agent <name>` with resume
9. Log everything to `~/.wt/logs/zellij-update.log`

**Why offset by 1 day:** Avoid updating both tools simultaneously. If Claude updates on day 1, Zellij updates on day 2. Reduces risk of double-downtime.

## Shared API Principle

Both the user and Claude Code CLI use the same `wt` commands. When Claude Code orchestrates work, it calls `wt new`, `wt agent`, `wt dev` — identical to what the user types. One interface for humans and AI.

## Alternatives Considered

**Claude Code's native `--worktree` flag:** Creates worktrees but does not integrate with Zellij layouts, shared daemon management, or multi-agent orchestration. `wt` wraps these primitives into a unified workflow.

**tmux + tmuxinator:** Viable but worse UX — no floating panes, more complex config syntax, weaker pane naming. Zellij's declarative KDL layouts and CLI actions are a better fit.

## Configuration

`~/.wt/config.yaml`:

```yaml
monorepo: ~/monorepo
worktree_dir: ~/monorepo/.claude/worktrees
default_app: auth
default_port: 3000

watch:
  git_interval: 5m
  claude_update_interval: 2d
  zellij_update_interval: 2d
  zellij_update_offset: 1d  # offset from claude update cycle

zellij:
  layout: ~/.wt/layouts/monorepo.kdl
```

## Logging

All `wt` commands log to `~/.wt/logs/`:

| Log file | Content |
|----------|---------|
| `wt.log` | All CLI command invocations and results |
| `watch.log` | `wt watch` daemon output (git checks, update triggers) |
| `claude-update.log` | Claude Code update + agent resume results |
| `zellij-update.log` | Zellij update + workspace relaunch results |

Errors surface in the status bar with `⚠` indicators. Full details in logs.

## File Structure

```
~/.wt/
├── bin/wt                  # Bash CLI (symlinked to PATH)
├── layouts/monorepo.kdl    # Zellij layout definition
├── config.yaml             # Defaults
├── sessions/               # Agent/pane session tracking (gitignored)
├── logs/                   # Log files (gitignored)
├── docs/specs/             # This spec
└── .gitignore
```

## Dependencies

- **WezTerm** — `brew install --cask wezterm` (terminal emulator, cmd+click on file paths)
- **Zellij** — `brew install zellij` (terminal multiplexer)
- **jq** — `brew install jq` (JSON parsing)
- **yq** — `brew install yq` (YAML parsing)
- **Claude Code** — already installed
- **pnpm, git, node** — already installed

## Terminal Stack

```
WezTerm (terminal emulator)
  └── Zellij (multiplexer, layouts, panes)
       ├── status bar pane
       ├── interactive pane
       └── daemon/agent panes
```

**WezTerm** provides: GPU rendering, cmd+click on file paths/URLs/stack traces, ligatures, Lua config.
**Zellij** provides: pane management, layouts, floating panes, session persistence.

WezTerm config at `~/.wezterm.lua` — minimal, just sets font/theme. All workspace management is Zellij's job.

## Launch

```bash
# Open WezTerm, then inside it:
zellij --layout ~/.wt/layouts/monorepo.kdl
```

Or create a WezTerm shortcut that auto-launches Zellij:

```lua
-- ~/.wezterm.lua
local config = {}
config.default_prog = { 'zellij', '--layout', os.getenv('HOME') .. '/.wt/layouts/monorepo.kdl' }
return config
```

With this, opening WezTerm drops you straight into the full workspace: status bar, interactive pane, daemon strip. `wt watch` starts automatically as a daemon pane defined in the layout.
