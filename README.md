# wt — tmux Multi-Agent Orchestrator

A Bash CLI that manages parallel [Claude Code](https://claude.ai/code) agent sessions across git worktrees, each in its own tmux window. Designed for large monorepos where you want multiple AI agents working on independent branches simultaneously.

---

## Quick Start

```bash
# Start the tmux session
o start

# Create a worktree + Claude tab for a new task
o new my-feature

# Check what all agents are doing
o list

# See what an agent is outputting
o peek my-feature

# Remove a worktree when done
o rm my-feature
```

---

## Prerequisites

| Tool | Purpose | Install |
|------|---------|---------|
| [tmux](https://github.com/tmux/tmux) ≥ 3.3 | Terminal multiplexer (session/windows) | `brew install tmux` |
| [jq](https://jqlang.github.io/jq/) | JSON session file parsing | `brew install jq` |
| [yq](https://github.com/mikefarah/yq) | YAML config parsing | `brew install yq` |
| [git](https://git-scm.com/) | Worktree management | macOS built-in |
| [claude](https://claude.ai/code) | Claude Code CLI | `npm install -g @anthropic-ai/claude-code` |

---

## Installation

1. **Clone this repo** into `~/.wt`:
   ```bash
   git clone https://github.com/NazmievBulat/wt ~/.wt
   ```

2. **Add the `bin/` directory to your PATH** (in `~/.zshrc` or `~/.bashrc`):
   ```bash
   export PATH="$HOME/.wt/bin:$PATH"
   source ~/.zshrc
   ```

3. **Create your config** from the example:
   ```bash
   cp ~/.wt/config.yaml.example ~/.wt/config.yaml
   ```
   Then edit `~/.wt/config.yaml` to set your repo path and app name (see [Configuration](#configuration)).

4. **Start the session** — this runs a preflight check first:
   ```bash
   o start
   ```
   If anything is missing (wrong paths, missing tools, old tmux), it will tell you exactly what to fix.

> **Note:** `o new` runs `pnpm install --frozen-lockfile` after creating a worktree. If you use a different package manager, edit the `_cmd_new` function in `bin/o`.

---

## Configuration

> **⚠ You must edit `config.yaml` before first use.** The defaults point to a specific project — set them to your own.

```yaml
# ~/.wt/config.yaml

monorepo: ~/monorepo              # Path to your git repo
worktree_dir: ~/monorepo/.claude/worktrees  # Where worktrees are created
default_app: your-app-name        # App name used by `o dev` (your project's app)
default_port: 3000                # Port used by `o dev`

watch:
  git_interval: 300               # Seconds between git fetch cycles (background watch)
  claude_update_interval: 172800  # Seconds between Claude CLI auto-update checks

tmux:
  session: o                      # tmux session name
  conf: ~/.wt/tmux/orchestrator.conf  # tmux config file path
```

| Field | Description | Example |
|-------|-------------|---------|
| `monorepo` | Root of your git repository | `~/work/myrepo` |
| `worktree_dir` | Where `o new` creates worktrees | `~/work/myrepo/.worktrees` |
| `default_app` | App started by `o dev <name>` | `web`, `api`, `frontend` |
| `default_port` | Port for the dev server | `3000`, `8080` |
| `watch.git_interval` | How often `o watch` fetches origin/main | `300` (5 min) |
| `watch.claude_update_interval` | How often to auto-update Claude CLI | `172800` (2 days) |

---

## Usage

### Worktree Commands

| Command | Description |
|---------|-------------|
| `o new [name]` | Fetch origin/main, create worktree + branch, install deps, open Claude tab |
| `o rm <name>` | Full teardown: kill dev server, close tab, remove worktree + branch |
| `o list` | List all worktrees with branch, ahead/behind counts, status |
| `o update <name\|--all>` | Rebase onto main, reinstall deps if lockfile changed |

**`o new <name>` workflow:**
1. `git fetch origin main`
2. `git worktree add <worktree_dir>/<name> -b <name> origin/main`
3. `pnpm install --frozen-lockfile` (or your package manager's equivalent, configure as needed)
4. Opens a new tmux window with Claude Code running inside the worktree

### Agent Commands

| Command | Description |
|---------|-------------|
| `o peek <name>` | Print last 50 lines of the agent's tmux pane |
| `o focus <name>` | Switch to that agent's tmux window |
| `o unfocus` | Switch back to the main (window 0) tab |
| `o status` | One-line summary: `N worktrees: N running, N done, N failed` |
| `o dashboard` | Interactive fullscreen dashboard (press `q` to exit) |
| `o reopen` | Re-open Claude tabs for worktrees whose windows were closed |

### Dev Server Commands

| Command | Description |
|---------|-------------|
| `o dev [name] [--port N]` | Start the dev server in the worktree's tmux window (split pane) |
| `o dev:stop <name>` | Kill the dev server pane and free the port |
| `o dev:restart <name>` | Stop then restart the dev server |

Each worktree can run one dev server. Ports are tracked in the session file — `o dev` will error if the port is already owned by another worktree.

### Session Management

| Command | Description |
|---------|-------------|
| `o start` | Create the tmux session (or attach if already running) |
| `o attach` | Attach to an existing session |
| `o watch` | Start a background daemon that fetches origin/main and auto-updates Claude CLI |
| `o selfupdate` | Update Claude CLI and tmux via Homebrew |

---

## Architecture

### One Window Per Worktree

```
tmux session "o"
├── window 0: main          ← your shell / orchestrator
├── window 1: my-feature    ← Claude Code in ~/repo/.worktrees/my-feature
├── window 2: bug-fix       ← Claude Code in ~/repo/.worktrees/bug-fix
└── window 3: experiment    ← Claude Code in ~/repo/.worktrees/experiment
         └── (split pane)   ← dev server (when `o dev` is used)
```

Each worktree gets:
- A **git worktree** on a fresh branch from `origin/main`
- A **tmux window** with Claude Code running inside it
- A **session JSON file** at `~/.wt/sessions/<name>.json` tracking: path, win_idx, status, port

### Tab Status Icons

The `o-status-loop` daemon runs in the background, watching each window's pane and updating its name and color every 3 seconds:

| Icon | Color | Meaning |
|------|-------|---------|
| `>>>` | Yellow | Claude is actively processing (saw "esc to interrupt") |
| `...` | White | Claude is idle, waiting for input |
| `DEV` | Cyan | Dev server is running in this window |
| `OK` | Green | Claude exited cleanly (session complete) |
| `ERR` | Red | Session failed or exited with error |

### Session Files

```json
// ~/.wt/sessions/my-feature.json
{
  "worktree": "my-feature",
  "path": "/Users/you/repo/.worktrees/my-feature",
  "status": "running",
  "started": "2026-04-10T17:00:00Z",
  "win_idx": "2",
  "port": ""
}
```

---

## Tmux Keybindings

The orchestrator loads `~/.wt/tmux/orchestrator.conf` which sets:

| Key | Action |
|-----|--------|
| `Ctrl+A` | Prefix key (replaces default `Ctrl+B`) |
| `prefix + Left/Right` | Navigate between windows (tabs) |
| `prefix + d` | Open dashboard popup (`o dashboard`) |
| `prefix + p` | Peek popup — pick a worktree to inspect |
| `prefix + n` | Prompt for a new worktree name (`o new`) |
| `prefix + z` | Zoom/unzoom current pane |
| Mouse | Click tabs in status bar to switch windows |

---

## License

MIT — see [LICENSE](LICENSE).
