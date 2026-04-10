# `wt` Orchestrator Implementation Plan

> **For agentic workers:** REQUIRED: Use superpowers:subagent-driven-development (if subagents available) or superpowers:executing-plans to implement this plan. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a Bash CLI (`wt`) + Zellij layout + WezTerm config that orchestrates git worktrees, Claude Code agents, and dev servers for the Your Company monorepo.

**Architecture:** Single Bash script with subcommand dispatch. Config in YAML, session state in JSON. Zellij provides the visual workspace, WezTerm provides the terminal emulator. `wt watch` runs as a background loop in a daemon pane.

**Tech Stack:** Bash, jq, yq, Zellij (KDL layouts), WezTerm (Lua config), git, pnpm

**Spec:** `~/.wt/docs/specs/2026-03-11-wt-orchestrator-design.md`

---

## File Structure

```
~/.wt/
├── bin/wt                  # Main CLI script (Bash, ~500 lines)
├── config.yaml             # User configuration
├── layouts/monorepo.kdl    # Zellij layout definition
├── sessions/               # Runtime JSON files (gitignored)
├── logs/                   # Log files (gitignored)
├── docs/                   # Specs and plans
├── .gitignore              # Ignore sessions/ and logs/
└── test.sh                 # Integration test script
~/.wezterm.lua              # WezTerm config (auto-launches Zellij)
~/.config/zellij/config.kdl # Zellij keybinds (custom, avoids conflicts)
```

---

## Chunk 1: Foundation — Config, Logging, CLI Skeleton

### Task 1: Create config.yaml

**Files:**
- Create: `~/.wt/config.yaml`

- [ ] **Step 1: Write config file**

```yaml
monorepo: ~/monorepo
worktree_dir: ~/monorepo/.claude/worktrees
default_app: auth
default_port: 3000

watch:
  git_interval: 300        # seconds (5 min)
  claude_update_interval: 172800  # seconds (2 days)
  zellij_update_interval: 172800
  zellij_update_offset: 86400    # seconds (1 day)

zellij:
  layout: ~/.wt/layouts/monorepo.kdl
```

- [ ] **Step 2: Verify config parses**

Run: `yq '.monorepo' ~/.wt/config.yaml`
Expected: `~/monorepo`

- [ ] **Step 3: Commit**

```bash
cd ~/.wt && git add config.yaml && git commit -m "feat: add default config"
```

### Task 2: CLI skeleton with help and config loading

**Files:**
- Create: `~/.wt/bin/wt`

- [ ] **Step 1: Write the failing test**

Run: `~/.wt/bin/wt help`
Expected: Should fail — file doesn't exist yet

- [ ] **Step 2: Write CLI skeleton**

```bash
#!/usr/bin/env bash
set -euo pipefail

# ── Config ──────────────────────────────────────────────
WT_DIR="${HOME}/.wt"
WT_CONFIG="${WT_DIR}/config.yaml"
WT_SESSIONS="${WT_DIR}/sessions"
WT_LOGS="${WT_DIR}/logs"

_cfg() { yq -r "$1" "$WT_CONFIG"; }

MONOREPO="$(_cfg '.monorepo' | sed "s|~|${HOME}|")"
WORKTREE_DIR="$(_cfg '.worktree_dir' | sed "s|~|${HOME}|")"
DEFAULT_APP="$(_cfg '.default_app')"
DEFAULT_PORT="$(_cfg '.default_port')"

# ── Logging ─────────────────────────────────────────────
mkdir -p "$WT_LOGS" "$WT_SESSIONS"

_log() {
  local msg="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
  echo "$msg" >> "${WT_LOGS}/wt.log"
}

_info() { echo "  $*"; }
_warn() { echo "  ⚠ $*" >&2; }
_err()  { echo "  ✗ $*" >&2; _log "ERROR: $*"; exit 1; }

# ── Session helpers ─────────────────────────────────────
_session_file() { echo "${WT_SESSIONS}/${1}.json"; }

_session_read() {
  local f; f="$(_session_file "$1")"
  [[ -f "$f" ]] && cat "$f" || echo '{}'
}

_session_write() {
  local name="$1"; shift
  echo "$*" | jq '.' > "$(_session_file "$name")"
}

_session_update() {
  local name="$1" key="$2" value="$3"
  local f; f="$(_session_file "$name")"
  local data; data="$(_session_read "$name")"
  echo "$data" | jq --arg k "$key" --arg v "$value" '.[$k] = $v' > "$f"
}

_session_list() {
  find "$WT_SESSIONS" -name '*.json' -exec basename {} .json \; 2>/dev/null | sort
}

# ── Subcommand dispatch ─────────────────────────────────
_usage() {
  cat <<'USAGE'
wt — Worktree Orchestrator

Usage: wt <command> [args]

Worktrees:
  new <name>              Create worktree from main
  rm <name>               Remove worktree (full teardown)
  list                    List all worktrees with status
  update <name|--all>     Rebase onto main, install deps

Agents:
  agent <name> [prompt]   Launch Claude Code in worktree
  agent:status            Show all agent sessions

Daemons:
  dev <name> [--port N]   Start dev server
  dev:stop <name>         Stop dev server
  dev:restart <name>      Restart dev server

Dashboard:
  status                  One-line summary
  dashboard               Floating dashboard pane

Tools:
  claude:update           Update Claude Code + resume agents
  claude:version          Show Claude Code version info
  zellij:update           Update Zellij + relaunch workspace
  zellij:version          Show Zellij version info
  selfupdate              Update both tools
  watch                   Start background monitor daemon
USAGE
}

cmd="${1:-help}"
shift 2>/dev/null || true

case "$cmd" in
  help|--help|-h) _usage ;;
  *) _err "Unknown command: $cmd. Run 'wt help' for usage." ;;
esac
```

- [ ] **Step 3: Make executable and verify**

```bash
chmod +x ~/.wt/bin/wt
```

Run: `~/.wt/bin/wt help`
Expected: Prints usage text

Run: `~/.wt/bin/wt bogus`
Expected: Error "Unknown command: bogus"

- [ ] **Step 4: Symlink to PATH**

```bash
ln -sf ~/.wt/bin/wt /usr/local/bin/wt
```

Run: `wt help`
Expected: Same usage text from anywhere

- [ ] **Step 5: Commit**

```bash
cd ~/.wt && git add bin/wt && git commit -m "feat: CLI skeleton with config, logging, session helpers"
```

---

## Chunk 2: Read-Only Commands — `status` and `list`

### Task 3: `wt status` — one-line summary

**Files:**
- Modify: `~/.wt/bin/wt`

- [ ] **Step 1: Define expected output**

Run: `wt status`
Expected: `dev: ✓ main@abc1234 | claude: v1.2.3 ✓ | zellij: 0.43.1 ✓`

- [ ] **Step 2: Implement `_cmd_status`**

Add before the `case` dispatch:

```bash
_cmd_status() {
  local out=""

  # Dev worktree status
  local dev_path="${WORKTREE_DIR}/dev"
  if [[ -d "$dev_path" ]]; then
    local sha; sha="$(git -C "$dev_path" rev-parse --short HEAD 2>/dev/null || echo '???')"
    local branch; branch="$(git -C "$dev_path" branch --show-current 2>/dev/null || echo '?')"
    local behind; behind="$(git -C "$dev_path" rev-list --count HEAD..origin/main 2>/dev/null || echo '?')"
    if [[ "$behind" == "0" ]]; then
      out+="dev: ✓ ${branch}@${sha}"
    else
      out+="dev: ${behind} behind ${branch}@${sha}"
    fi
  else
    out+="dev: not created"
  fi

  # Agent statuses
  for sf in "${WT_SESSIONS}"/*.json; do
    [[ -f "$sf" ]] || continue
    local name; name="$(basename "$sf" .json)"
    local status; status="$(jq -r '.status // "unknown"' "$sf")"
    local agent; agent="$(jq -r '.agent // "false"' "$sf")"
    [[ "$agent" == "true" ]] || continue
    case "$status" in
      running) out+=" | ${name} ⟳" ;;
      done)    out+=" | ${name} ✓" ;;
      failed)  out+=" | ${name} ⚠" ;;
    esac
  done

  # Claude version
  local cv; cv="$(claude --version 2>/dev/null | head -1 || echo '?')"
  out+=" | claude: ${cv}"

  # Zellij version
  local zv; zv="$(zellij --version 2>/dev/null | awk '{print $2}' || echo '?')"
  out+=" | zellij: ${zv}"

  echo "$out"
}
```

Add to case dispatch:

```bash
  status) _cmd_status ;;
```

- [ ] **Step 3: Verify**

Run: `wt status`
Expected: One-line output with dev status, Claude version, Zellij version

- [ ] **Step 4: Commit**

```bash
cd ~/.wt && git add bin/wt && git commit -m "feat: wt status one-line summary"
```

### Task 4: `wt list` — worktree listing

**Files:**
- Modify: `~/.wt/bin/wt`

- [ ] **Step 1: Define expected output**

Run: `wt list`
Expected:
```
NAME             BRANCH                      AHEAD  BEHIND  DEPS
dev              main                        0      0       ✓
auth-new-e2e     worktree-auth-new-e2e-tests 7      51      ?
```

- [ ] **Step 2: Implement `_cmd_list`**

```bash
_cmd_list() {
  printf "%-20s %-35s %5s  %6s  %s\n" "NAME" "BRANCH" "AHEAD" "BEHIND" "DEPS"
  printf "%-20s %-35s %5s  %6s  %s\n" "────" "──────" "─────" "──────" "────"

  for wt_path in "${WORKTREE_DIR}"/*/; do
    [[ -d "$wt_path/.git" || -f "$wt_path/.git" ]] || continue
    local name; name="$(basename "$wt_path")"
    local branch; branch="$(git -C "$wt_path" branch --show-current 2>/dev/null || echo 'detached')"
    local ahead; ahead="$(git -C "$wt_path" rev-list --count origin/main..HEAD 2>/dev/null || echo '?')"
    local behind; behind="$(git -C "$wt_path" rev-list --count HEAD..origin/main 2>/dev/null || echo '?')"

    # Check if node_modules exists and pnpm-lock matches main
    local deps="?"
    if [[ -d "${wt_path}/node_modules" ]]; then
      deps="✓"
      # Check if lockfile differs from worktree's own lockfile
      local lock_diff; lock_diff="$(git -C "$wt_path" diff HEAD -- pnpm-lock.yaml 2>/dev/null | head -1)"
      [[ -n "$lock_diff" ]] && deps="⚠ changed"
    else
      deps="✗ missing"
    fi

    printf "%-20s %-35s %5s  %6s  %s\n" "$name" "$branch" "$ahead" "$behind" "$deps"
  done
}
```

Add to case dispatch:

```bash
  list|ls) _cmd_list ;;
```

- [ ] **Step 3: Verify**

Run: `wt list`
Expected: Table listing all worktrees in `~/.claude/worktrees/`

- [ ] **Step 4: Commit**

```bash
cd ~/.wt && git add bin/wt && git commit -m "feat: wt list worktree table"
```

---

## Chunk 3: Zellij Layout + WezTerm Config

### Task 5: Zellij layout

**Files:**
- Create: `~/.wt/layouts/monorepo.kdl`

- [ ] **Step 1: Write layout file**

```kdl
layout {
    // Status bar — 1 row at top running wt status on loop
    pane size=1 borderless=true {
        command "watch"
        args "-n" "5" "-t" "wt" "status"
    }

    // Main interactive pane — where the user works
    pane focus=true

    // Bottom strip for daemons/agents — starts with wt watch
    pane size=8 split_direction="vertical" {
        pane {
            name "watch"
            command "wt"
            args "watch"
        }
    }
}
```

- [ ] **Step 2: Verify layout loads**

Run: `zellij --layout ~/.wt/layouts/monorepo.kdl --dry-run 2>&1 || echo "dry-run not supported, will test live later"`
Note: Zellij may not have --dry-run. We'll verify live in Task 7.

- [ ] **Step 3: Commit**

```bash
cd ~/.wt && git add layouts/monorepo.kdl && git commit -m "feat: Zellij layout with status bar, interactive pane, daemon strip"
```

### Task 6: Zellij keybinds config

**Files:**
- Create: `~/.config/zellij/config.kdl`

- [ ] **Step 1: Check if config exists**

Run: `ls ~/.config/zellij/config.kdl 2>/dev/null && echo "EXISTS" || echo "SAFE TO CREATE"`

- [ ] **Step 2: Write keybinds config**

```kdl
// Custom keybinds for wt orchestrator
// Avoids conflicts with Zellij defaults (Alt+N = tab switching)
keybinds {
    shared {
        // Ctrl+Alt+d — toggle floating dashboard
        bind "Ctrl Alt d" {
            Run "wt" "dashboard" {
                in_place true
            }
        }
    }
}

// Theme
theme "default"
```

Note: Zellij 0.43 keybind syntax. `Ctrl+Alt+f` (float-peek) and `Ctrl+Alt+1..9` (focus pane) use Zellij's built-in pane focus actions — we configure those after testing the base layout.

- [ ] **Step 3: Commit**

```bash
cd ~/.wt && git add -f ~/.config/zellij/config.kdl 2>/dev/null || true
git commit -m "feat: Zellij keybinds config" --allow-empty
```

Note: config.kdl lives outside `~/.wt` repo. We track it manually or document it.

### Task 7: WezTerm config

**Files:**
- Create: `~/.wezterm.lua`

- [ ] **Step 1: Check if config exists**

Run: `ls ~/.wezterm.lua 2>/dev/null && echo "EXISTS — backup first" || echo "SAFE TO CREATE"`

- [ ] **Step 2: Write WezTerm config**

```lua
local wezterm = require 'wezterm'
local config = wezterm.config_builder()

-- Auto-launch Zellij with monorepo layout
config.default_prog = { 'zellij', '--layout', os.getenv('HOME') .. '/.wt/layouts/monorepo.kdl' }

-- Font
config.font = wezterm.font('JetBrains Mono', { weight = 'Medium' })
config.font_size = 13.0

-- Window
config.window_decorations = 'RESIZE'
config.window_padding = { left = 4, right = 4, top = 4, bottom = 4 }

-- Colors — dark theme
config.color_scheme = 'Catppuccin Mocha'

-- Clickable file paths (enabled by default, just confirming)
config.hyperlink_rules = wezterm.default_hyperlink_rules()

return config
```

- [ ] **Step 3: Verify**

Open WezTerm from Applications. Expected: Zellij launches automatically with the monorepo layout (status bar, interactive pane, daemon strip).

Note: `wt watch` will fail in the daemon pane since we haven't implemented it yet. That's expected.

- [ ] **Step 4: Commit**

```bash
cd ~/.wt && git commit --allow-empty -m "docs: WezTerm config created at ~/.wezterm.lua (external to repo)"
```

---

## Chunk 4: Worktree Lifecycle — `new`, `rm`, `update`

### Task 8: `wt new <name>`

**Files:**
- Modify: `~/.wt/bin/wt`

- [ ] **Step 1: Define expected behavior**

Run: `wt new test-feature`
Expected:
```
  Fetching origin/main...
  Creating worktree test-feature...
  Installing deps...
  ✓ Worktree test-feature ready at ~/monorepo/.claude/worktrees/test-feature
```

- [ ] **Step 2: Implement `_cmd_new`**

```bash
_cmd_new() {
  local name="${1:?Usage: wt new <name>}"
  local wt_path="${WORKTREE_DIR}/${name}"

  [[ -d "$wt_path" ]] && _err "Worktree '${name}' already exists at ${wt_path}"
  git -C "$MONOREPO" show-ref --verify --quiet "refs/heads/${name}" 2>/dev/null && \
    _err "Branch '${name}' already exists"

  _info "Fetching origin/main..."
  git -C "$MONOREPO" fetch origin main --quiet
  _log "Fetched origin/main"

  _info "Creating worktree ${name}..."
  git -C "$MONOREPO" worktree add "$wt_path" -b "$name" origin/main --quiet
  _log "Created worktree ${name} at ${wt_path}"

  _info "Installing deps..."
  (cd "$wt_path" && pnpm install --frozen-lockfile 2>&1 | tail -3)
  _log "Installed deps for ${name}"

  # Write session file
  _session_write "$name" "$(jq -n \
    --arg worktree "$name" \
    --arg path "$wt_path" \
    --arg status "idle" \
    --arg started "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg agent "false" \
    '{worktree: $worktree, path: $path, status: $status, started: $started, agent: $agent}'
  )"

  # Open Zellij pane if inside Zellij
  if [[ -n "${ZELLIJ:-}" ]]; then
    zellij run --name "$name" --direction down -- bash -c "cd '$wt_path' && exec bash"
    local pane_id; pane_id="$(_get_focused_pane_id)"
    _session_update "$name" "pane_id" "$pane_id"
  fi

  _info "✓ Worktree ${name} ready at ${wt_path}"
}

# Helper to get current focused pane ID from Zellij
_get_focused_pane_id() {
  zellij action dump-layout 2>/dev/null | grep -o 'pane_id=[0-9]*' | tail -1 | cut -d= -f2 || echo ""
}
```

Add to case dispatch:

```bash
  new) _cmd_new "$@" ;;
```

- [ ] **Step 3: Test — create a test worktree**

Run: `wt new test-wt-feature`
Expected: Worktree created, deps installed, session file written

Run: `cat ~/.wt/sessions/test-wt-feature.json | jq .`
Expected: JSON with worktree, path, status fields

Run: `ls ~/monorepo/.claude/worktrees/test-wt-feature/package.json`
Expected: File exists

- [ ] **Step 4: Commit**

```bash
cd ~/.wt && git add bin/wt && git commit -m "feat: wt new — create worktree from main"
```

### Task 9: `wt rm <name>`

**Files:**
- Modify: `~/.wt/bin/wt`

- [ ] **Step 1: Implement `_cmd_rm`**

```bash
_cmd_rm() {
  local name="${1:?Usage: wt rm <name>}"
  local wt_path="${WORKTREE_DIR}/${name}"

  [[ -d "$wt_path" ]] || _err "Worktree '${name}' not found at ${wt_path}"

  # Check for dirty working tree
  local dirty; dirty="$(git -C "$wt_path" status --short 2>/dev/null | wc -l | tr -d ' ')"
  if [[ "$dirty" -gt 0 ]]; then
    _warn "Worktree '${name}' has ${dirty} uncommitted changes."
    read -rp "  Remove anyway? [y/N] " confirm
    [[ "$confirm" =~ ^[Yy]$ ]] || { _info "Aborted."; return 0; }
  fi

  # Stop dev server if running
  local port; port="$(jq -r '.port // empty' "$(_session_file "$name")" 2>/dev/null)"
  if [[ -n "$port" ]]; then
    _info "Stopping dev server on :${port}..."
    _kill_port "$port"
  fi

  # Close Zellij pane if running
  local pane_id; pane_id="$(jq -r '.pane_id // empty' "$(_session_file "$name")" 2>/dev/null)"
  if [[ -n "$pane_id" && -n "${ZELLIJ:-}" ]]; then
    zellij action close-pane --pane-id "$pane_id" 2>/dev/null || true
  fi

  _info "Removing worktree ${name}..."
  git -C "$MONOREPO" worktree remove "$wt_path" --force 2>/dev/null
  _log "Removed worktree ${name}"

  # Delete branch (only if it's not checked out elsewhere)
  git -C "$MONOREPO" branch -D "$name" 2>/dev/null && _log "Deleted branch ${name}" || true

  # Clean session
  rm -f "$(_session_file "$name")"
  _info "✓ Worktree ${name} removed"
}

_kill_port() {
  local port="$1"
  lsof -ti :"$port" | xargs kill -9 2>/dev/null || true
}
```

Add to case dispatch:

```bash
  rm|remove) _cmd_rm "$@" ;;
```

- [ ] **Step 2: Test — remove the test worktree**

Run: `wt rm test-wt-feature`
Expected: `✓ Worktree test-wt-feature removed`

Run: `ls ~/monorepo/.claude/worktrees/test-wt-feature 2>/dev/null && echo "STILL EXISTS" || echo "GONE"`
Expected: `GONE`

Run: `cat ~/.wt/sessions/test-wt-feature.json 2>/dev/null && echo "STILL EXISTS" || echo "GONE"`
Expected: `GONE`

- [ ] **Step 3: Commit**

```bash
cd ~/.wt && git add bin/wt && git commit -m "feat: wt rm — full worktree teardown"
```

### Task 10: `wt update <name>`

**Files:**
- Modify: `~/.wt/bin/wt`

- [ ] **Step 1: Implement `_cmd_update`**

```bash
_cmd_update() {
  local name="${1:?Usage: wt update <name|--all>}"

  if [[ "$name" == "--all" ]]; then
    for wt_path in "${WORKTREE_DIR}"/*/; do
      [[ -d "$wt_path/.git" || -f "$wt_path/.git" ]] || continue
      _cmd_update "$(basename "$wt_path")"
    done
    return
  fi

  local wt_path="${WORKTREE_DIR}/${name}"
  [[ -d "$wt_path" ]] || _err "Worktree '${name}' not found"

  _info "Updating ${name}..."

  # Fetch latest
  git -C "$wt_path" fetch origin main --quiet 2>/dev/null

  # Check if lockfile will change
  local lock_before; lock_before="$(md5 -q "${wt_path}/pnpm-lock.yaml" 2>/dev/null || echo 'none')"

  # Rebase onto main
  if ! git -C "$wt_path" pull --rebase origin main --quiet 2>/dev/null; then
    git -C "$wt_path" rebase --abort 2>/dev/null || true
    _warn "${name}: ⚠ rebase conflict — aborted"
    _session_update "$name" "status" "conflict"
    return 1
  fi
  _log "Rebased ${name} onto main"

  # Check lockfile change
  local lock_after; lock_after="$(md5 -q "${wt_path}/pnpm-lock.yaml" 2>/dev/null || echo 'none')"
  if [[ "$lock_before" != "$lock_after" ]]; then
    _info "  Lockfile changed, installing deps..."
    (cd "$wt_path" && pnpm install --frozen-lockfile 2>&1 | tail -3)
    _log "Reinstalled deps for ${name}"
  fi

  # Restart dev server if running
  local port; port="$(jq -r '.port // empty' "$(_session_file "$name")" 2>/dev/null)"
  if [[ -n "$port" ]]; then
    _info "  Restarting dev server on :${port}..."
    _cmd_dev_restart "$name"
  fi

  _session_update "$name" "status" "idle"
  _info "✓ ${name} updated"
}
```

Add to case dispatch:

```bash
  update) _cmd_update "$@" ;;
```

- [ ] **Step 2: Test with dev worktree**

Run: `wt update dev`
Expected: Fetches, rebases (or "already up to date"), checks lockfile

- [ ] **Step 3: Commit**

```bash
cd ~/.wt && git add bin/wt && git commit -m "feat: wt update — rebase + deps + server restart"
```

---

## Chunk 5: Daemons — `dev`, `dev:stop`, `dev:restart`

### Task 11: Dev server management

**Files:**
- Modify: `~/.wt/bin/wt`

- [ ] **Step 1: Implement dev commands**

```bash
_cmd_dev() {
  local name="${1:-dev}"
  local port="$DEFAULT_PORT"

  # Parse --port flag
  shift 2>/dev/null || true
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --port) port="$2"; shift 2 ;;
      *) shift ;;
    esac
  done

  local wt_path="${WORKTREE_DIR}/${name}"
  [[ -d "$wt_path" ]] || _err "Worktree '${name}' not found"

  # Check port collision
  local port_owner; port_owner="$(_who_owns_port "$port")"
  if [[ -n "$port_owner" && "$port_owner" != "$name" ]]; then
    _err "Port :${port} in use by worktree '${port_owner}'. Use --port to specify another."
  fi

  _info "Starting ${DEFAULT_APP} dev server in ${name} on :${port}..."

  if [[ -n "${ZELLIJ:-}" ]]; then
    zellij run --name "daemon:${name}" --direction down -- \
      bash -c "cd '${wt_path}' && pnpm nx dev ${DEFAULT_APP} --port ${port}"
  else
    (cd "$wt_path" && pnpm nx dev "$DEFAULT_APP" --port "$port") &
  fi

  _session_update "$name" "port" "$port"
  _session_update "$name" "daemon" "true"
  _log "Started dev server for ${name} on :${port}"
  _info "✓ Dev server running at http://localhost:${port}"
}

_cmd_dev_stop() {
  local name="${1:?Usage: wt dev:stop <name>}"
  local port; port="$(jq -r '.port // empty' "$(_session_file "$name")" 2>/dev/null)"
  [[ -n "$port" ]] || _err "No dev server tracked for '${name}'"

  _kill_port "$port"
  _session_update "$name" "port" ""
  _session_update "$name" "daemon" "false"
  _info "✓ Dev server stopped for ${name}"
}

_cmd_dev_restart() {
  local name="${1:?Usage: wt dev:restart <name>}"
  local port; port="$(jq -r '.port // empty' "$(_session_file "$name")" 2>/dev/null)"
  [[ -n "$port" ]] || _err "No dev server tracked for '${name}'"

  _cmd_dev_stop "$name"
  sleep 1
  _cmd_dev "$name" --port "$port"
}

_who_owns_port() {
  local port="$1"
  for sf in "${WT_SESSIONS}"/*.json; do
    [[ -f "$sf" ]] || continue
    local p; p="$(jq -r '.port // empty' "$sf")"
    if [[ "$p" == "$port" ]]; then
      basename "$sf" .json
      return
    fi
  done
}
```

Add to case dispatch:

```bash
  dev) _cmd_dev "$@" ;;
  dev:stop) _cmd_dev_stop "$@" ;;
  dev:restart) _cmd_dev_restart "$@" ;;
```

- [ ] **Step 2: Test**

Run: `wt dev dev --port 3099`
Expected: Starts auth dev server on :3099 (use a non-standard port for testing)

Run: `curl -s http://localhost:3099 | head -1`
Expected: Some HTML or response from the auth app

Run: `wt dev:stop dev`
Expected: Server killed

- [ ] **Step 3: Commit**

```bash
cd ~/.wt && git add bin/wt && git commit -m "feat: wt dev/dev:stop/dev:restart — daemon management"
```

---

## Chunk 6: Agents — `agent`, `agent:status`

### Task 12: Claude Code agent management

**Files:**
- Modify: `~/.wt/bin/wt`

- [ ] **Step 1: Implement agent commands**

```bash
_cmd_agent() {
  local name="${1:?Usage: wt agent <name> [prompt]}"
  shift
  local prompt="${*:-}"
  local wt_path="${WORKTREE_DIR}/${name}"

  [[ -d "$wt_path" ]] || _err "Worktree '${name}' not found"

  _info "Launching Claude Code in ${name}..."

  local claude_cmd
  if [[ -n "$prompt" ]]; then
    claude_cmd="claude -p '${prompt}' --cwd '${wt_path}'"
  else
    claude_cmd="claude --cwd '${wt_path}'"
  fi

  if [[ -n "${ZELLIJ:-}" ]]; then
    zellij run --name "agent:${name}" --direction down -- \
      bash -c "cd '${wt_path}' && ${claude_cmd}; echo '── Agent session ended. Terminal stays open. ──'; exec bash"
  else
    eval "cd '${wt_path}' && ${claude_cmd}"
  fi

  _session_write "$name" "$(jq -n \
    --arg worktree "$name" \
    --arg path "$wt_path" \
    --arg status "running" \
    --arg started "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg prompt "$prompt" \
    --arg agent "true" \
    '{worktree: $worktree, path: $path, status: $status, started: $started, prompt: $prompt, agent: $agent}'
  )"

  _log "Launched agent in ${name}: ${prompt:-interactive}"
}

_cmd_agent_status() {
  printf "%-20s %-10s %-25s %s\n" "NAME" "STATUS" "STARTED" "PROMPT"
  printf "%-20s %-10s %-25s %s\n" "────" "──────" "───────" "──────"

  for sf in "${WT_SESSIONS}"/*.json; do
    [[ -f "$sf" ]] || continue
    local agent; agent="$(jq -r '.agent // "false"' "$sf")"
    [[ "$agent" == "true" ]] || continue

    local name; name="$(basename "$sf" .json)"
    local status; status="$(jq -r '.status // "?"' "$sf")"
    local started; started="$(jq -r '.started // "?"' "$sf")"
    local prompt; prompt="$(jq -r '.prompt // "-"' "$sf" | head -c 40)"

    local icon
    case "$status" in
      running) icon="⟳" ;;
      done)    icon="✓" ;;
      failed)  icon="⚠" ;;
      *)       icon="?" ;;
    esac

    printf "%-20s %-10s %-25s %s\n" "$name" "${icon} ${status}" "$started" "$prompt"
  done
}
```

Add to case dispatch:

```bash
  agent) _cmd_agent "$@" ;;
  agent:status) _cmd_agent_status ;;
```

- [ ] **Step 2: Test**

Run: `wt agent:status`
Expected: Empty table (no agents running yet)

Run: `wt agent dev "say hello and exit"`
Expected: Opens Claude Code in dev worktree (if in Zellij, new pane; if not, interactive)

- [ ] **Step 3: Commit**

```bash
cd ~/.wt && git add bin/wt && git commit -m "feat: wt agent — Claude Code session management"
```

---

## Chunk 7: Dashboard

### Task 13: `wt dashboard`

**Files:**
- Modify: `~/.wt/bin/wt`

- [ ] **Step 1: Implement dashboard**

```bash
_cmd_dashboard() {
  if [[ -n "${ZELLIJ:-}" ]]; then
    zellij run --floating --name "dashboard" -- wt _dashboard_render
  else
    _dashboard_render
  fi
}

_dashboard_render() {
  clear
  echo "┌──────────────────────────────────────────────────────────┐"
  echo "│  WORKTREE DASHBOARD                                      │"
  echo "├──────────────────────────────────────────────────────────┤"
  printf "│  %-16s %-10s %-14s %-6s %-10s │\n" "Name" "Status" "Branch" "Port" "Agent"
  printf "│  %-16s %-10s %-14s %-6s %-10s │\n" "────" "──────" "──────" "────" "─────"

  for wt_path in "${WORKTREE_DIR}"/*/; do
    [[ -d "$wt_path/.git" || -f "$wt_path/.git" ]] || continue
    local name; name="$(basename "$wt_path")"
    local branch; branch="$(git -C "$wt_path" branch --show-current 2>/dev/null | head -c 14)"
    local port; port="$(jq -r '.port // "-"' "$(_session_file "$name")" 2>/dev/null)"
    local agent; agent="$(jq -r '.agent // "false"' "$(_session_file "$name")" 2>/dev/null)"
    local status; status="$(jq -r '.status // "idle"' "$(_session_file "$name")" 2>/dev/null)"

    local s_icon="✓"
    [[ "$status" == "conflict" ]] && s_icon="⚠"

    local a_icon="-"
    if [[ "$agent" == "true" ]]; then
      local a_status; a_status="$(jq -r '.status // "?"' "$(_session_file "$name")" 2>/dev/null)"
      case "$a_status" in
        running) a_icon="⟳ running" ;;
        done)    a_icon="✓ done" ;;
        failed)  a_icon="⚠ failed" ;;
      esac
    fi

    [[ "$port" == "null" || "$port" == "" ]] && port="-"
    [[ "$port" != "-" ]] && port=":${port}"

    printf "│  %-16s %-10s %-14s %-6s %-10s │\n" "$name" "${s_icon} ${status}" "$branch" "$port" "$a_icon"
  done

  echo "├──────────────────────────────────────────────────────────┤"
  local cv; cv="$(claude --version 2>/dev/null | head -1 || echo '?')"
  local zv; zv="$(zellij --version 2>/dev/null | awk '{print $2}' || echo '?')"
  echo "│  Claude: ${cv}  │  Zellij: ${zv}                        │"
  echo "│  [q]uit                                                  │"
  echo "└──────────────────────────────────────────────────────────┘"

  # Wait for keypress
  read -rsn1 key
  case "$key" in
    q|Q) return 0 ;;
    *) _dashboard_render ;;  # redraw
  esac
}
```

Add to case dispatch:

```bash
  dashboard) _cmd_dashboard ;;
  _dashboard_render) _dashboard_render ;;
```

- [ ] **Step 2: Test**

Run: `wt dashboard`
Expected: Renders dashboard table. Press `q` to quit.

- [ ] **Step 3: Commit**

```bash
cd ~/.wt && git add bin/wt && git commit -m "feat: wt dashboard — floating rich status table"
```

---

## Chunk 8: Watch Daemon + Auto-Updates

### Task 14: `wt watch` — background monitor

**Files:**
- Modify: `~/.wt/bin/wt`

- [ ] **Step 1: Implement watch + tool version commands**

```bash
_cmd_watch() {
  _info "Starting wt watch daemon..."
  _log "Watch daemon started"

  local git_interval; git_interval="$(_cfg '.watch.git_interval')"
  local claude_interval; claude_interval="$(_cfg '.watch.claude_update_interval')"
  local zellij_interval; zellij_interval="$(_cfg '.watch.zellij_update_interval')"

  local last_claude_check=0
  local last_zellij_check=0

  while true; do
    local now; now="$(date +%s)"

    # Git/deps check
    _watch_git_check

    # Claude auto-update check
    if (( now - last_claude_check >= claude_interval )); then
      _watch_claude_check
      last_claude_check="$now"
    fi

    # Zellij auto-update check (offset)
    local zellij_offset; zellij_offset="$(_cfg '.watch.zellij_update_offset')"
    if (( now - last_zellij_check >= zellij_interval )); then
      _watch_zellij_check
      last_zellij_check="$now"
    fi

    sleep "$git_interval"
  done
}

_watch_git_check() {
  git -C "$MONOREPO" fetch origin main --quiet 2>/dev/null || return 0

  for wt_path in "${WORKTREE_DIR}"/*/; do
    [[ -d "$wt_path/.git" || -f "$wt_path/.git" ]] || continue
    local name; name="$(basename "$wt_path")"
    local behind; behind="$(git -C "$wt_path" rev-list --count HEAD..origin/main 2>/dev/null || echo 0)"

    if [[ "$behind" -gt 0 ]]; then
      _session_update "$name" "behind" "$behind"
    fi
  done

  _log "Git check complete"
}

_watch_claude_check() {
  # Check if update available by comparing versions
  local current; current="$(claude --version 2>/dev/null | head -1 || echo 'unknown')"
  _log "Claude version check: ${current}"
  # Auto-update: call wt claude:update
  _cmd_claude_update
}

_watch_zellij_check() {
  local current; current="$(zellij --version 2>/dev/null | awk '{print $2}' || echo 'unknown')"
  _log "Zellij version check: ${current}"
  # Auto-update: call wt zellij:update
  _cmd_zellij_update
}

_cmd_claude_version() {
  local current; current="$(claude --version 2>/dev/null | head -1 || echo 'unknown')"
  echo "Claude Code: ${current}"
}

_cmd_zellij_version() {
  local current; current="$(zellij --version 2>/dev/null | awk '{print $2}' || echo 'unknown')"
  local latest; latest="$(brew info zellij --json=v2 2>/dev/null | jq -r '.formulae[0].versions.stable' || echo '?')"
  echo "Zellij: ${current} (latest: ${latest})"
}

_cmd_claude_update() {
  local current; current="$(claude --version 2>/dev/null | head -1 || echo '')"
  _log "Claude update check: current=${current}"

  # Attempt update
  if claude update 2>/dev/null; then
    local updated; updated="$(claude --version 2>/dev/null | head -1 || echo '')"
    if [[ "$current" != "$updated" ]]; then
      _log "Claude updated: ${current} -> ${updated}"
      _info "✓ Claude Code updated to ${updated}"
      # Resume agents
      _resume_all_agents
    else
      _log "Claude already up to date: ${current}"
    fi
  else
    _log "Claude update failed or not available"
  fi
}

_cmd_zellij_update() {
  local current; current="$(zellij --version 2>/dev/null | awk '{print $2}' || echo '')"
  local latest; latest="$(brew info zellij --json=v2 2>/dev/null | jq -r '.formulae[0].versions.stable' || echo '')"

  [[ -n "$latest" && "$current" != "$latest" ]] || { _log "Zellij up to date"; return 0; }

  _log "Zellij update: ${current} -> ${latest}"
  _info "Updating Zellij ${current} -> ${latest}..."

  # Save state
  local state_file="${WT_LOGS}/zellij-restore.json"
  _save_session_state "$state_file"

  # Stop agents gracefully
  _stop_all_agents

  # Update
  brew upgrade zellij 2>&1 | tail -3
  _log "Zellij updated to $(zellij --version 2>/dev/null)"

  _info "✓ Zellij updated. Relaunch workspace with: zellij --layout ~/.wt/layouts/monorepo.kdl"
  # Note: can't relaunch Zellij from within Zellij. User must restart.
}

_cmd_selfupdate() {
  _cmd_claude_update
  _cmd_zellij_update
}

_save_session_state() {
  local out="$1"
  local sessions="[]"
  for sf in "${WT_SESSIONS}"/*.json; do
    [[ -f "$sf" ]] || continue
    sessions="$(echo "$sessions" | jq --slurpfile s "$sf" '. + $s')"
  done
  echo "$sessions" > "$out"
  _log "Session state saved to ${out}"
}

_stop_all_agents() {
  for sf in "${WT_SESSIONS}"/*.json; do
    [[ -f "$sf" ]] || continue
    local agent; agent="$(jq -r '.agent // "false"' "$sf")"
    local status; status="$(jq -r '.status // ""' "$sf")"
    [[ "$agent" == "true" && "$status" == "running" ]] || continue
    local pane_id; pane_id="$(jq -r '.pane_id // empty' "$sf")"
    if [[ -n "$pane_id" && -n "${ZELLIJ:-}" ]]; then
      zellij action close-pane --pane-id "$pane_id" 2>/dev/null || true
    fi
    local name; name="$(basename "$sf" .json)"
    _session_update "$name" "status" "stopped"
  done
}

_resume_all_agents() {
  for sf in "${WT_SESSIONS}"/*.json; do
    [[ -f "$sf" ]] || continue
    local agent; agent="$(jq -r '.agent // "false"' "$sf")"
    local status; status="$(jq -r '.status // ""' "$sf")"
    [[ "$agent" == "true" && "$status" == "stopped" ]] || continue
    local name; name="$(basename "$sf" .json)"
    local wt_path; wt_path="$(jq -r '.path' "$sf")"
    local session_id; session_id="$(jq -r '.session_id // empty' "$sf")"

    _info "Resuming agent ${name}..."
    if [[ -n "$session_id" ]]; then
      if [[ -n "${ZELLIJ:-}" ]]; then
        zellij run --name "agent:${name}" --direction down -- \
          bash -c "cd '${wt_path}' && claude --resume '${session_id}' || claude --continue || echo 'Resume failed'; exec bash"
      fi
    fi
    _session_update "$name" "status" "running"
    _log "Resumed agent ${name}"
  done
}
```

Add to case dispatch:

```bash
  watch)           _cmd_watch ;;
  claude:update)   _cmd_claude_update ;;
  claude:version)  _cmd_claude_version ;;
  zellij:update)   _cmd_zellij_update ;;
  zellij:version)  _cmd_zellij_version ;;
  selfupdate)      _cmd_selfupdate ;;
```

- [ ] **Step 2: Test version commands**

Run: `wt claude:version`
Expected: Shows Claude Code version

Run: `wt zellij:version`
Expected: Shows current + latest Zellij version

- [ ] **Step 3: Test watch (manual, short run)**

Run: `timeout 10 wt watch; echo "Watch ran for 10s"`
Expected: Starts, runs one git check cycle, exits after timeout

- [ ] **Step 4: Commit**

```bash
cd ~/.wt && git add bin/wt && git commit -m "feat: wt watch + auto-updates for Claude Code and Zellij"
```

---

## Chunk 9: Integration Test + Final Polish

### Task 15: End-to-end smoke test

**Files:**
- Create: `~/.wt/test.sh`

- [ ] **Step 1: Write integration test script**

```bash
#!/usr/bin/env bash
set -euo pipefail

echo "=== wt Integration Tests ==="
PASS=0; FAIL=0

assert() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then
    echo "  ✓ ${desc}"; ((PASS++))
  else
    echo "  ✗ ${desc}"; ((FAIL++))
  fi
}

assert "wt help exits 0"          wt help
assert "wt status produces output" bash -c '[[ -n "$(wt status)" ]]'
assert "wt list produces output"   bash -c '[[ -n "$(wt list)" ]]'
assert "wt claude:version works"   wt claude:version
assert "wt zellij:version works"   wt zellij:version
assert "wt agent:status works"     wt agent:status

# Lifecycle test
assert "wt new creates worktree"   wt new _test_smoke
assert "session file created"      bash -c '[[ -f ~/.wt/sessions/_test_smoke.json ]]'
assert "worktree directory exists"  bash -c '[[ -d ~/monorepo/.claude/worktrees/_test_smoke ]]'
assert "wt rm removes worktree"    wt rm _test_smoke
assert "session file removed"      bash -c '[[ ! -f ~/.wt/sessions/_test_smoke.json ]]'
assert "worktree directory gone"    bash -c '[[ ! -d ~/monorepo/.claude/worktrees/_test_smoke ]]'

echo ""
echo "Results: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]] && echo "All tests passed ✓" || exit 1
```

- [ ] **Step 2: Run tests**

```bash
chmod +x ~/.wt/test.sh && ~/.wt/test.sh
```

Expected: All tests pass

- [ ] **Step 3: Fix any failures, re-run until green**

- [ ] **Step 4: Commit**

```bash
cd ~/.wt && git add test.sh bin/wt && git commit -m "test: integration smoke tests + fixes"
```

### Task 16: Update .gitignore and final commit

**Files:**
- Modify: `~/.wt/.gitignore`

- [ ] **Step 1: Ensure gitignore is complete**

```
sessions/
logs/
*.log
```

- [ ] **Step 2: Final commit**

```bash
cd ~/.wt && git add -A && git status
# If anything to commit:
git commit -m "chore: final polish"
```

- [ ] **Step 3: Verify everything works**

Run: `wt help` — usage text
Run: `wt status` — one-line summary
Run: `wt list` — worktree table
Run: `wt dashboard` — rich table (press q to exit)

---

## Summary

| Chunk | Tasks | Delivers |
|-------|-------|----------|
| 1 | 1-2 | Config, logging, CLI skeleton, PATH |
| 2 | 3-4 | `status`, `list` (read-only) |
| 3 | 5-7 | Zellij layout, keybinds, WezTerm config |
| 4 | 8-10 | `new`, `rm`, `update` (worktree lifecycle) |
| 5 | 11 | `dev`, `dev:stop`, `dev:restart` (daemons) |
| 6 | 12 | `agent`, `agent:status` (Claude Code) |
| 7 | 13 | `dashboard` (floating rich table) |
| 8 | 14 | `watch`, `claude:update`, `zellij:update`, `selfupdate` |
| 9 | 15-16 | Integration tests + polish |

Each chunk produces a working, testable increment. Earlier chunks are required by later ones.
