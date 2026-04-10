# tmux Orchestrator Rewrite — Implementation Plan

> **For agentic workers:** REQUIRED: Use superpowers:subagent-driven-development (if subagents available) or superpowers:executing-plans to implement this plan. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rewrite the `wt` orchestrator from Zellij to tmux with a left-sidebar layout showing agents/daemons/status, where the main work pane is on the right.

**Architecture:** A Bash CLI (`o`) manages tmux panes in a sidebar layout. Left side shows stacked agent/daemon panes with status indicators in pane borders. Right side is the large interactive workspace. Session state persists in JSON files so Claude Code can orchestrate via the same CLI.

**Tech Stack:** Bash, tmux 3.6, jq, yq, git worktrees, Claude Code CLI, WezTerm

---

## File Structure

```
~/.wt/
├── bin/o                    # Main CLI (RENAME from wt to o)
├── bin/o-status-loop        # Tiny script: loops + updates pane titles with status
├── tmux/orchestrator.conf   # tmux config: layout, keybinds, theme
├── config.yaml              # User config (monorepo path, defaults)
├── sessions/                # Per-worktree JSON state (gitignored)
├── logs/                    # Log files (gitignored)
├── docs/specs/              # Design specs
├── docs/plans/              # This plan
├── test.sh                  # Integration tests
└── .gitignore
```

**Files to create:**
- `bin/o` — full CLI rewrite (tmux instead of Zellij)
- `bin/o-status-loop` — background status updater
- `tmux/orchestrator.conf` — tmux config

**Files to modify:**
- `config.yaml` — replace zellij section with tmux section
- `test.sh` — update tests for new CLI name and tmux
- `.gitignore` — unchanged

**Files to delete:**
- `layouts/monorepo.kdl` — Zellij layout (no longer needed)

---

## Chunk 1: Foundation — tmux config + CLI skeleton + basic pane management

### Task 1: Install tmux and create tmux config

**Files:**
- Create: `~/.wt/tmux/orchestrator.conf`

- [ ] **Step 1: Install tmux**

Run: `brew install tmux`
Expected: tmux 3.6a installed

- [ ] **Step 2: Create tmux config with sidebar layout and theme**

```bash
# ~/.wt/tmux/orchestrator.conf

# ── General ──────────────────────────────────────────
set -g default-terminal "tmux-256color"
set -ga terminal-overrides ",xterm-256color:RGB"
set -g mouse on
set -g base-index 1
setw -g pane-base-index 1
set -g status-position bottom
set -g history-limit 50000
set -g escape-time 0

# ── Catppuccin Mocha theme (matches WezTerm) ────────
set -g status-style "bg=#1e1e2e,fg=#cdd6f4"
set -g pane-border-style "fg=#313244"
set -g pane-active-border-style "fg=#89b4fa"
set -g message-style "bg=#313244,fg=#cdd6f4"

# ── Pane border with titles (shows agent name + status) ──
set -g pane-border-status top
set -g pane-border-format " #{pane_title} "

# ── Status bar ───────────────────────────────────────
set -g status-left "#[fg=#89b4fa,bold] O "
set -g status-right "#[fg=#a6adc8] #(~/.wt/bin/o status-line) "
set -g status-right-length 120
set -g status-interval 5

# ── Keybinds ─────────────────────────────────────────
# Prefix: Ctrl+a (easier than Ctrl+b)
set -g prefix C-a
unbind C-b
bind C-a send-prefix

# Swap sidebar pane to main (focus an agent)
bind f display-popup -E "~/.wt/bin/o pick-focus"

# Peek at a sidebar pane output
bind p display-popup -w 80% -h 80% -E "~/.wt/bin/o pick-peek"

# New worktree (creates pane in sidebar)
bind n command-prompt -p "worktree name:" "run-shell '~/.wt/bin/o new %%'"

# Dashboard
bind d display-popup -w 80% -h 80% -E "~/.wt/bin/o dashboard"

# Quick switch: Alt+1..9 focuses sidebar pane by index
bind -n M-1 select-pane -t 1
bind -n M-2 select-pane -t 2
bind -n M-3 select-pane -t 3
bind -n M-4 select-pane -t 4
bind -n M-5 select-pane -t 5
bind -n M-6 select-pane -t 6
bind -n M-7 select-pane -t 7
bind -n M-8 select-pane -t 8
bind -n M-9 select-pane -t 9
```

- [ ] **Step 3: Verify tmux loads the config**

Run: `tmux -f ~/.wt/tmux/orchestrator.conf new-session -d -s test && tmux kill-session -t test && echo "OK"`
Expected: OK (no errors)

- [ ] **Step 4: Commit**

```bash
git -C ~/.wt add tmux/orchestrator.conf
git -C ~/.wt commit -m "feat: tmux config with sidebar layout, Catppuccin theme, keybinds"
```

---

### Task 2: Rename CLI from `wt` to `o` and strip Zellij code

**Files:**
- Create: `~/.wt/bin/o`
- Delete: `~/.wt/layouts/monorepo.kdl`

- [ ] **Step 1: Create `bin/o` with config, logging, and session helpers (no Zellij)**

```bash
#!/usr/bin/env bash
set -euo pipefail

# ── Config ──────────────────────────────────────────────
O_DIR="${HOME}/.wt"
O_CONFIG="${O_DIR}/config.yaml"
O_SESSIONS="${O_DIR}/sessions"
O_LOGS="${O_DIR}/logs"
O_TMUX_CONF="${O_DIR}/tmux/orchestrator.conf"
O_SESSION_NAME="o"

_cfg() { yq -r "$1" "$O_CONFIG"; }

MONOREPO="$(_cfg '.monorepo' | sed "s|~|${HOME}|")"
WORKTREE_DIR="$(_cfg '.worktree_dir' | sed "s|~|${HOME}|")"
DEFAULT_APP="$(_cfg '.default_app')"
DEFAULT_PORT="$(_cfg '.default_port')"

# ── Logging ─────────────────────────────────────────────
mkdir -p "$O_LOGS" "$O_SESSIONS"

_log() {
  local msg="[$(date '+%Y-%m-%d %H:%M:%S')] $*"
  echo "$msg" >> "${O_LOGS}/o.log"
}

_info() { echo "  $*"; }
_warn() { echo "  ⚠ $*" >&2; }
_err()  { echo "  ✗ $*" >&2; _log "ERROR: $*"; exit 1; }

# ── Session helpers ─────────────────────────────────────
_session_file() { echo "${O_SESSIONS}/${1}.json"; }

_session_read() {
  local f; f="$(_session_file "$1")"
  [[ -f "$f" ]] && cat "$f" || echo '{}'
}

_session_write() {
  local name="$1"; shift
  local f; f="$(_session_file "$name")"
  local tmp="${f}.tmp"
  echo "$*" | jq '.' > "$tmp" && mv "$tmp" "$f"
}

_session_update() {
  local name="$1" key="$2" value="$3"
  local f; f="$(_session_file "$name")"
  local tmp="${f}.tmp"
  local data; data="$(_session_read "$name")"
  echo "$data" | jq --arg k "$key" --arg v "$value" '.[$k] = $v' > "$tmp" && mv "$tmp" "$f"
}

_session_list() {
  find "$O_SESSIONS" -name '*.json' -exec basename {} .json \; 2>/dev/null | sort
}

# ── tmux helpers ────────────────────────────────────────
# Sidebar is the left column. Main pane is the right (largest) pane.
# Convention: pane at index 0 in the window is the "main" pane (right side).
# Sidebar panes are all other panes, stacked vertically on the left.

_tmux_running() {
  tmux has-session -t "$O_SESSION_NAME" 2>/dev/null
}

_tmux_cmd() {
  tmux "$@"
}

# Get the main (rightmost/largest) pane ID
_main_pane_id() {
  tmux list-panes -t "$O_SESSION_NAME" -F '#{pane_id} #{pane_width}' | sort -k2 -rn | head -1 | awk '{print $1}'
}

# Add a new pane to the left sidebar by splitting an existing sidebar pane vertically
_sidebar_add_pane() {
  local title="$1"; shift
  local cmd="$*"
  local main_id; main_id="$(_main_pane_id)"

  # Find first sidebar pane (any pane that isn't main)
  local sidebar_pane; sidebar_pane="$(tmux list-panes -t "$O_SESSION_NAME" -F '#{pane_id}' | grep -v "$main_id" | head -1)"

  local new_pane_id
  if [[ -n "$sidebar_pane" ]]; then
    # Split existing sidebar pane horizontally (stack below)
    new_pane_id="$(tmux split-window -t "$sidebar_pane" -v -l 15% -P -F '#{pane_id}' "$cmd")"
  else
    # No sidebar yet — split main pane to create sidebar on the left
    new_pane_id="$(tmux split-window -t "$main_id" -h -b -l 25% -P -F '#{pane_id}' "$cmd")"
  fi

  # Set pane title
  tmux select-pane -t "$new_pane_id" -T "$title"

  echo "$new_pane_id"
}

# Update a pane's title (for status changes)
_pane_set_title() {
  local pane_id="$1" title="$2"
  tmux select-pane -t "$pane_id" -T "$title" 2>/dev/null || true
}

# Read pane content (for peeking/monitoring)
_pane_capture() {
  local pane_id="$1"
  local lines="${2:-50}"
  tmux capture-pane -t "$pane_id" -p -S "-${lines}" 2>/dev/null
}

# Check if a pane is still alive
_pane_alive() {
  tmux list-panes -t "$O_SESSION_NAME" -F '#{pane_id}' 2>/dev/null | grep -qx "$1"
}

# Swap a sidebar pane with the main pane
_pane_swap_to_main() {
  local pane_id="$1"
  local main_id; main_id="$(_main_pane_id)"
  tmux swap-pane -s "$pane_id" -t "$main_id"
}

# ── Subcommand dispatch (placeholder) ──────────────────
_usage() {
  cat <<'USAGE'
o — Orchestrator

Usage: o <command> [args]

Worktrees:
  new [name]              Create worktree + Claude pane in sidebar
  rm <name>               Remove worktree (full teardown)
  list                    List all worktrees with status
  update <name|--all>     Rebase onto main, install deps

Agents:
  peek <name>             Show last 50 lines of agent output
  focus <name>            Swap agent pane to main screen
  unfocus                 Swap back

Daemons:
  dev [name] [--port N]   Start dev server in sidebar
  dev:stop <name>         Stop dev server
  dev:restart <name>      Restart dev server

Dashboard:
  status                  One-line summary (for scripts)
  status-line             Compact status for tmux status bar
  dashboard               Popup dashboard

Launch:
  start                   Start tmux session with sidebar layout
  attach                  Attach to running session

Tools:
  claude:update           Update Claude Code
  selfupdate              Update all tools
  watch                   Start background monitor daemon
USAGE
}

cmd="${1:-help}"
shift 2>/dev/null || true

case "$cmd" in
  help|--help|-h)  _usage ;;
  *)               _err "Unknown command: $cmd. Run 'o help' for usage." ;;
esac
```

- [ ] **Step 2: Make executable and add to PATH**

Run: `chmod +x ~/.wt/bin/o`

Then ensure `~/.wt/bin` is on PATH. Add to `~/.zshrc` if not already present:
```bash
grep -q '\.wt/bin' ~/.zshrc || echo 'export PATH="$HOME/.wt/bin:$PATH"' >> ~/.zshrc
source ~/.zshrc
```
Expected: `o help` prints usage

- [ ] **Step 3: Verify skeleton works**

Run: `o help`
Expected: Usage output with all commands listed

- [ ] **Step 4: Commit**

```bash
git -C ~/.wt add bin/o
git -C ~/.wt rm layouts/monorepo.kdl
git -C ~/.wt commit -m "feat: CLI skeleton 'o' with tmux helpers, remove Zellij layout"
```

---

### Task 3: `o start` — Launch tmux session with sidebar layout

**Files:**
- Modify: `~/.wt/bin/o` (add `_cmd_start` and `_cmd_attach`)

- [ ] **Step 1: Implement `o start`**

Add to `bin/o` before the dispatch section:

```bash
# ── Start/Attach ────────────────────────────────────────
_cmd_start() {
  if _tmux_running; then
    _info "Session '$O_SESSION_NAME' already running. Attaching..."
    _cmd_attach
    return
  fi

  _info "Starting orchestrator session..."

  # Create session with main pane (right side will be the large pane)
  tmux -f "$O_TMUX_CONF" new-session -d -s "$O_SESSION_NAME" -x "$(tput cols 2>/dev/null || echo 200)" -y "$(tput lines 2>/dev/null || echo 50)"

  # Main pane starts as the whole window — sidebar panes will be added on the left
  # Set main pane title
  tmux select-pane -t "$O_SESSION_NAME" -T "main"

  # Kill any orphaned status loops from previous sessions
  pkill -f o-status-loop 2>/dev/null || true

  _log "Session '$O_SESSION_NAME' started"
  _info "✓ Session started. Run 'o attach' or 'o new <name>' to add worktrees."

  # Only attach if running interactively (not from a script/agent)
  if [[ -t 0 ]]; then
    _cmd_attach
  fi
}

_cmd_attach() {
  if ! _tmux_running; then
    _err "No session running. Run 'o start' first."
  fi
  tmux attach-session -t "$O_SESSION_NAME"
}
```

Add dispatch cases:

```bash
  start)           _cmd_start ;;
  attach)          _cmd_attach ;;
```

- [ ] **Step 2: Verify session starts**

Run: `o start` (if interactive, detach with Ctrl+a d; if scripted, returns immediately)
Run: `tmux has-session -t o && echo "OK"`
Expected: OK

- [ ] **Step 3: Clean up test session**

Run: `tmux kill-session -t o`

- [ ] **Step 4: Commit**

```bash
git -C ~/.wt add bin/o
git -C ~/.wt commit -m "feat: o start/attach — launch tmux session"
```

---

### Task 4: `o new` — Create worktree + sidebar pane with Claude

**Files:**
- Modify: `~/.wt/bin/o` (add `_cmd_new`)

- [ ] **Step 1: Implement `o new`**

Add to `bin/o`:

```bash
# ── New ──────────────────────────────────────────────────
_cmd_new() {
  local name="${1:-}"

  # Auto-generate name if not provided
  if [[ -z "$name" ]]; then
    name="wt-$(date +%s | tail -c 5)"
  fi

  local wt_path="${WORKTREE_DIR}/${name}"

  [[ -d "$wt_path" ]] && _err "Worktree '${name}' already exists at ${wt_path}"
  git -C "$MONOREPO" show-ref --verify --quiet "refs/heads/${name}" 2>/dev/null && \
    _err "Branch '${name}' already exists"

  _info "Fetching origin/main..."
  git -C "$MONOREPO" fetch origin main --quiet

  _info "Creating worktree ${name}..."
  git -C "$MONOREPO" worktree add "$wt_path" -b "$name" origin/main --quiet
  _log "Created worktree ${name} at ${wt_path}"

  _info "Installing deps..."
  (cd "$wt_path" && pnpm install --frozen-lockfile 2>&1 | tail -3)
  _log "Installed deps for ${name}"

  # Create sidebar pane with interactive Claude session
  local pane_id=""
  if _tmux_running; then
    pane_id="$(_sidebar_add_pane "⟳ ${name}" "bash -c 'cd \"${wt_path}\" && claude --cwd \"${wt_path}\"; exec bash'")"
    _log "Created sidebar pane ${pane_id} for ${name}"
  fi

  # Write session file
  _session_write "$name" "$(jq -n \
    --arg worktree "$name" \
    --arg path "$wt_path" \
    --arg status "running" \
    --arg started "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg pane_id "$pane_id" \
    '{worktree: $worktree, path: $path, status: $status, started: $started, pane_id: $pane_id}'
  )"

  _info "✓ ${name} ready — Claude session in sidebar"
}
```

Add dispatch case:

```bash
  new)             _cmd_new "$@" ;;
```

- [ ] **Step 2: Test worktree creation (without tmux session)**

Run: `o new _test_tmux`
Expected: Worktree created, deps installed, session file written (no pane since no tmux session)

- [ ] **Step 3: Verify session file**

Run: `jq '.' ~/.wt/sessions/_test_tmux.json`
Expected: JSON with worktree, path, status, started fields

- [ ] **Step 4: Clean up test worktree**

Run: `git -C ~/monorepo worktree remove ~/monorepo/.claude/worktrees/_test_tmux --force; git -C ~/monorepo branch -D _test_tmux; rm -f ~/.wt/sessions/_test_tmux.json`

- [ ] **Step 5: Commit**

```bash
git -C ~/.wt add bin/o
git -C ~/.wt commit -m "feat: o new — create worktree + Claude sidebar pane"
```

---

### Task 5: `o rm` — Remove worktree and close pane

**Files:**
- Modify: `~/.wt/bin/o` (add `_cmd_rm`)

- [ ] **Step 1: Implement `o rm`**

Add to `bin/o`:

```bash
# ── Remove ───────────────────────────────────────────────
_cmd_rm() {
  local name="${1:?Usage: o rm <name>}"
  local force=false
  [[ "${2:-}" == "--force" ]] && force=true
  local wt_path="${WORKTREE_DIR}/${name}"

  [[ -d "$wt_path" ]] || _err "Worktree '${name}' not found at ${wt_path}"

  # Check for dirty working tree (skip if --force or non-interactive)
  local dirty; dirty="$(git -C "$wt_path" status --short 2>/dev/null | wc -l | tr -d ' ')"
  if [[ "$dirty" -gt 0 ]] && [[ "$force" != true ]]; then
    if [[ -t 0 ]]; then
      _warn "Worktree '${name}' has ${dirty} uncommitted changes."
      read -rp "  Remove anyway? [y/N] " confirm
      [[ "$confirm" =~ ^[Yy]$ ]] || { _info "Aborted."; return 0; }
    else
      _err "Worktree '${name}' has ${dirty} uncommitted changes. Use --force to remove."
    fi
  fi

  # 1. Stop dev server if running
  local port; port="$(jq -r '.port // empty' "$(_session_file "$name")" 2>/dev/null)"
  if [[ -n "$port" ]]; then
    _kill_port "$port"
  fi

  # 2. Gracefully interrupt Claude agent, then kill pane
  local pane_id; pane_id="$(jq -r '.pane_id // empty' "$(_session_file "$name")" 2>/dev/null)"
  if [[ -n "$pane_id" ]] && _tmux_running && _pane_alive "$pane_id"; then
    local pane_pid; pane_pid="$(tmux display-message -t "$pane_id" -p '#{pane_pid}' 2>/dev/null)" || true
    if [[ -n "$pane_pid" ]]; then
      kill -INT "$pane_pid" 2>/dev/null || true
      sleep 3
    fi
    tmux kill-pane -t "$pane_id" 2>/dev/null || true
  fi

  # 3. Remove worktree and branch (|| true: partial cleanup must not abort)
  _info "Removing worktree ${name}..."
  git -C "$MONOREPO" worktree remove "$wt_path" --force 2>/dev/null || true
  git -C "$MONOREPO" branch -D "$name" 2>/dev/null || true
  rm -f "$(_session_file "$name")"

  _log "Removed worktree ${name}"
  _info "✓ ${name} removed"
}

_kill_port() {
  local port="$1"
  local pids; pids="$(lsof -ti :"$port" 2>/dev/null)" || return 0
  [[ -n "$pids" ]] || return 0
  echo "$pids" | xargs kill 2>/dev/null || true
  sleep 2
  echo "$pids" | xargs kill -9 2>/dev/null || true
}
```

Add dispatch case:

```bash
  rm|remove)       _cmd_rm "$@" ;;
```

- [ ] **Step 2: Verify `o rm` handles missing worktree**

Run: `o rm _nonexistent 2>&1; echo "exit: $?"`
Expected: Error message containing "not found" and non-zero exit code

- [ ] **Step 3: Commit**

```bash
git -C ~/.wt add bin/o
git -C ~/.wt commit -m "feat: o rm — remove worktree + close pane"
```

---

### Task 6: `o list` and `o status-line`

**Files:**
- Modify: `~/.wt/bin/o` (add `_cmd_list`, `_cmd_status`, `_cmd_status_line`)

- [ ] **Step 1: Implement list and status commands**

Add to `bin/o`:

```bash
# ── List ─────────────────────────────────────────────────
_cmd_list() {
  printf "%-20s %-25s %5s  %6s  %-10s\n" "NAME" "BRANCH" "AHEAD" "BEHIND" "STATUS"
  printf "%-20s %-25s %5s  %6s  %-10s\n" "────" "──────" "─────" "──────" "──────"

  for wt_path in "${WORKTREE_DIR}"/*/; do
    [[ -d "$wt_path/.git" || -f "$wt_path/.git" ]] || continue
    local name; name="$(basename "$wt_path")"
    local branch; branch="$(git -C "$wt_path" branch --show-current 2>/dev/null || echo 'detached')"
    local ahead; ahead="$(git -C "$wt_path" rev-list --count origin/main..HEAD 2>/dev/null || echo '?')"
    local behind; behind="$(git -C "$wt_path" rev-list --count HEAD..origin/main 2>/dev/null || echo '?')"

    # Agent status from session file
    local status="idle"
    local sf; sf="$(_session_file "$name")"
    if [[ -f "$sf" ]]; then
      status="$(jq -r '.status // "idle"' "$sf")"
    fi

    local icon
    case "$status" in
      running)  icon="⟳" ;;
      idle)     icon="·" ;;
      done)     icon="✓" ;;
      failed)   icon="✗" ;;
      conflict) icon="⚠" ;;
      *)        icon="?" ;;
    esac

    printf "%-20s %-25s %5s  %6s  %s %-10s\n" "$name" "$branch" "$ahead" "$behind" "$icon" "$status"
  done
}

# ── Status (one-line for scripts) ────────────────────────
_cmd_status() {
  local running=0 done=0 failed=0 total=0

  for sf in "${O_SESSIONS}"/*.json; do
    [[ -f "$sf" ]] || continue
    total=$((total + 1))
    local s; s="$(jq -r '.status // "unknown"' "$sf")"
    case "$s" in
      running) running=$((running + 1)) ;;
      done)    done=$((done + 1)) ;;
      failed)  failed=$((failed + 1)) ;;
    esac
  done

  echo "${total} worktrees: ${running} running, ${done} done, ${failed} failed"
}

# ── Status line (compact, for tmux status bar) ───────────
_cmd_status_line() {
  local parts=()

  for sf in "${O_SESSIONS}"/*.json; do
    [[ -f "$sf" ]] || continue
    local name; name="$(basename "$sf" .json)"
    local status; status="$(jq -r '.status // "?"' "$sf")"
    local icon
    case "$status" in
      running) icon="⟳" ;;
      done)    icon="✓" ;;
      failed)  icon="✗" ;;
      idle)    icon="·" ;;
      *)       icon="?" ;;
    esac
    parts+=("${icon}${name}")
  done

  local dev_port; dev_port=""
  for sf in "${O_SESSIONS}"/*.json; do
    [[ -f "$sf" ]] || continue
    local p; p="$(jq -r '.port // empty' "$sf")"
    [[ -n "$p" ]] && dev_port=":${p}" && break
  done

  local out="${parts[*]:-no worktrees}"
  [[ -n "$dev_port" ]] && out+=" │ dev${dev_port}"
  echo "$out"
}
```

Add dispatch cases:

```bash
  list|ls)         _cmd_list ;;
  status)          _cmd_status ;;
  status-line)     _cmd_status_line ;;
```

- [ ] **Step 2: Verify**

Run: `o list && o status && o status-line`
Expected: Formatted output for each (may be empty if no worktrees)

- [ ] **Step 3: Commit**

```bash
git -C ~/.wt add bin/o
git -C ~/.wt commit -m "feat: o list/status/status-line — worktree info commands"
```

---

## Chunk 2: Pane interaction — focus, peek, swap, dev server

### Task 7: `o focus` and `o unfocus` — Swap sidebar pane to main

**Files:**
- Modify: `~/.wt/bin/o`

- [ ] **Step 1: Implement focus/unfocus**

Add to `bin/o`:

```bash
# ── Focus/Unfocus ───────────────────────────────────────
_cmd_focus() {
  local name="${1:?Usage: o focus <name>}"
  local pane_id; pane_id="$(jq -r '.pane_id // empty' "$(_session_file "$name")" 2>/dev/null)"
  [[ -n "$pane_id" ]] || _err "No pane tracked for '${name}'"
  _pane_alive "$pane_id" || _err "Pane for '${name}' is dead"

  _pane_swap_to_main "$pane_id"
  _info "✓ ${name} swapped to main"
}

_cmd_unfocus() {
  # Swap the main pane back — this is just "focus" on whatever was in main before
  # For simplicity: user uses 'o focus <other>' to swap again
  _info "Use 'o focus <name>' to swap another pane to main."
}

# ── Pick Focus (for tmux popup menu) ────────────────────
_cmd_pick_focus() {
  local names=()
  for sf in "${O_SESSIONS}"/*.json; do
    [[ -f "$sf" ]] || continue
    local name; name="$(basename "$sf" .json)"
    local pane_id; pane_id="$(jq -r '.pane_id // empty' "$sf")"
    [[ -n "$pane_id" ]] || continue
    _pane_alive "$pane_id" || continue
    local status; status="$(jq -r '.status // "?"' "$sf")"
    names+=("$name ($status)")
  done

  if [[ ${#names[@]} -eq 0 ]]; then
    echo "No active panes."
    sleep 1
    return
  fi

  printf '%s\n' "${names[@]}" | nl -ba
  echo ""
  read -rp "Focus pane #: " choice
  if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#names[@]} )); then
    local selected; selected="$(echo "${names[$((choice-1))]}" | awk '{print $1}')"
    _cmd_focus "$selected"
  fi
}
```

Add dispatch cases:

```bash
  focus)           _cmd_focus "$@" ;;
  unfocus)         _cmd_unfocus ;;
  pick-focus)      _cmd_pick_focus ;;
```

- [ ] **Step 2: Commit**

```bash
git -C ~/.wt add bin/o
git -C ~/.wt commit -m "feat: o focus/unfocus — swap sidebar pane to main screen"
```

---

### Task 8: `o peek` — Read agent pane output

**Files:**
- Modify: `~/.wt/bin/o`

- [ ] **Step 1: Implement peek**

Add to `bin/o`:

```bash
# ── Peek ────────────────────────────────────────────────
_cmd_peek() {
  local name="${1:?Usage: o peek <name>}"
  local pane_id; pane_id="$(jq -r '.pane_id // empty' "$(_session_file "$name")" 2>/dev/null)"
  [[ -n "$pane_id" ]] || _err "No pane tracked for '${name}'"
  _pane_alive "$pane_id" || _err "Pane for '${name}' is dead"

  echo "── ${name} (last 50 lines) ──"
  _pane_capture "$pane_id" 50
  echo "── end ──"
}

_cmd_pick_peek() {
  local names=()
  for sf in "${O_SESSIONS}"/*.json; do
    [[ -f "$sf" ]] || continue
    local name; name="$(basename "$sf" .json)"
    local pane_id; pane_id="$(jq -r '.pane_id // empty' "$sf")"
    [[ -n "$pane_id" ]] || continue
    _pane_alive "$pane_id" || continue
    names+=("$name")
  done

  if [[ ${#names[@]} -eq 0 ]]; then
    echo "No active panes."
    sleep 1
    return
  fi

  printf '%s\n' "${names[@]}" | nl -ba
  echo ""
  read -rp "Peek pane #: " choice
  if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#names[@]} )); then
    _cmd_peek "${names[$((choice-1))]}"
    echo ""
    read -rp "Press Enter to close..."
  fi
}
```

Add dispatch cases:

```bash
  peek)            _cmd_peek "$@" ;;
  pick-peek)       _cmd_pick_peek ;;
```

- [ ] **Step 2: Commit**

```bash
git -C ~/.wt add bin/o
git -C ~/.wt commit -m "feat: o peek — read agent pane output"
```

---

### Task 9: `o dev` — Dev server in sidebar pane

**Files:**
- Modify: `~/.wt/bin/o`

- [ ] **Step 1: Implement dev server commands**

Add to `bin/o`:

```bash
# ── Dev server ───────────────────────────────────────────
_cmd_dev() {
  local name="" port="$DEFAULT_PORT"

  # Pre-scan for flags before treating positional as name
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --port) [[ -n "${2:-}" ]] || _err "--port requires a value"; port="$2"; shift 2 ;;
      -*) _err "Unknown flag: $1" ;;
      *)  [[ -z "$name" ]] && name="$1" || _err "Unexpected argument: $1"; shift ;;
    esac
  done

  name="${name:-dev}"

  local wt_path="${WORKTREE_DIR}/${name}"
  [[ -d "$wt_path" ]] || _err "Worktree '${name}' not found"

  # Check port collision
  local port_owner; port_owner="$(_who_owns_port "$port")"
  if [[ -n "$port_owner" && "$port_owner" != "$name" ]]; then
    _err "Port :${port} in use by '${port_owner}'. Use --port to specify another."
  fi

  _info "Starting ${DEFAULT_APP} on :${port} in ${name}..."

  local pane_id=""
  if _tmux_running; then
    pane_id="$(_sidebar_add_pane "dev:${port}" "bash -c 'cd \"${wt_path}\" && pnpm nx dev ${DEFAULT_APP} --port ${port}; exec bash'")"
  else
    (cd "$wt_path" && pnpm nx dev "$DEFAULT_APP" --port "$port") &
  fi

  _session_update "$name" "port" "$port"
  _session_update "$name" "dev_pane_id" "$pane_id"
  _log "Dev server started for ${name} on :${port}"
  _info "✓ Dev running at http://localhost:${port}"
}

_cmd_dev_stop() {
  local name="${1:?Usage: o dev:stop <name>}"
  local port; port="$(jq -r '.port // empty' "$(_session_file "$name")" 2>/dev/null)"
  [[ -n "$port" ]] || _err "No dev server tracked for '${name}'"

  local dev_pane; dev_pane="$(jq -r '.dev_pane_id // empty' "$(_session_file "$name")" 2>/dev/null)"
  if [[ -n "$dev_pane" ]] && _tmux_running; then
    tmux kill-pane -t "$dev_pane" 2>/dev/null || true
  fi

  _kill_port "$port"
  _session_update "$name" "port" ""
  _session_update "$name" "dev_pane_id" ""
  _info "✓ Dev server stopped for ${name}"
}

_cmd_dev_restart() {
  local name="${1:?Usage: o dev:restart <name>}"
  local port; port="$(jq -r '.port // empty' "$(_session_file "$name")" 2>/dev/null)"
  [[ -n "$port" ]] || _err "No dev server tracked for '${name}'"
  _cmd_dev_stop "$name"
  sleep 1
  _cmd_dev "$name" --port "$port"
}

_who_owns_port() {
  local port="$1"
  for sf in "${O_SESSIONS}"/*.json; do
    [[ -f "$sf" ]] || continue
    local p; p="$(jq -r '.port // empty' "$sf")"
    if [[ "$p" == "$port" ]]; then
      basename "$sf" .json
      return
    fi
  done
}
```

Add dispatch cases:

```bash
  dev)             _cmd_dev "$@" ;;
  dev:stop)        _cmd_dev_stop "$@" ;;
  dev:restart)     _cmd_dev_restart "$@" ;;
```

- [ ] **Step 2: Commit**

```bash
git -C ~/.wt add bin/o
git -C ~/.wt commit -m "feat: o dev — dev server management in sidebar pane"
```

---

## Chunk 3: Status monitoring + dashboard + update/watch

### Task 10: `o-status-loop` — Background pane title updater

**Files:**
- Create: `~/.wt/bin/o-status-loop`

- [ ] **Step 1: Create status loop script**

```bash
#!/usr/bin/env bash
# Updates tmux pane titles with current agent status icons.
# Runs in background, called by 'o start'.
set -euo pipefail

O_DIR="${HOME}/.wt"
O_SESSIONS="${O_DIR}/sessions"
O_SESSION_NAME="o"

while true; do
  for sf in "${O_SESSIONS}"/*.json; do
    [[ -f "$sf" ]] || continue
    name="$(basename "$sf" .json)"
    pane_id="$(jq -r '.pane_id // empty' "$sf")"
    [[ -n "$pane_id" ]] || continue

    # Check if pane still exists
    if ! tmux list-panes -t "$O_SESSION_NAME" -F '#{pane_id}' 2>/dev/null | grep -qx "$pane_id"; then
      continue
    fi

    # Check if the process in the pane is still running
    pane_pid="$(tmux display-message -t "$pane_id" -p '#{pane_pid}' 2>/dev/null)" || continue
    child_count="$(pgrep -P "$pane_pid" 2>/dev/null | wc -l | tr -d ' ')"

    old_status="$(jq -r '.status // "unknown"' "$sf")"

    if [[ "$child_count" -gt 0 ]]; then
      # Claude (or another process) is still running
      icon="⟳"
      [[ "$old_status" != "running" ]] && {
        tmp="${sf}.tmp"
        jq '.status = "running"' "$sf" > "$tmp" && mv "$tmp" "$sf"
      }
    else
      # Only bash shell left — Claude exited
      if [[ "$old_status" == "running" ]]; then
        icon="✓"
        tmp="${sf}.tmp"
        jq '.status = "done"' "$sf" > "$tmp" && mv "$tmp" "$sf"
      else
        case "$old_status" in
          done)   icon="✓" ;;
          failed) icon="✗" ;;
          *)      icon="·" ;;
        esac
      fi
    fi

    tmux select-pane -t "$pane_id" -T "${icon} ${name}" 2>/dev/null || true
  done

  sleep 5
done
```

- [ ] **Step 2: Make executable**

Run: `chmod +x ~/.wt/bin/o-status-loop`

- [ ] **Step 3: Wire into `o start` — launch status loop as background process**

In `bin/o`, add the following two lines inside `_cmd_start`, immediately after the `_log "Session '$O_SESSION_NAME' started"` line:

```bash
  # Start background status updater
  nohup "${O_DIR}/bin/o-status-loop" >> "${O_LOGS}/status-loop.log" 2>&1 &
  _log "Status loop started (PID: $!)"
```

- [ ] **Step 4: Commit**

```bash
git -C ~/.wt add bin/o-status-loop bin/o
git -C ~/.wt commit -m "feat: status loop — auto-updates pane titles with agent status"
```

---

### Task 11: `o dashboard` — Popup dashboard

**Files:**
- Modify: `~/.wt/bin/o`

- [ ] **Step 1: Implement dashboard as tmux popup**

Add to `bin/o`:

```bash
# ── Dashboard ────────────────────────────────────────────
_cmd_dashboard() {
  _dashboard_render
}

_dashboard_render() {
  while true; do
    clear
    echo "┌──────────────────────────────────────────────────────────┐"
    echo "│  ORCHESTRATOR DASHBOARD                                  │"
    echo "├──────────────────────────────────────────────────────────┤"
    printf "│  %-16s %-10s %-14s %-6s %-8s │\n" "Name" "Status" "Branch" "Port" "Pane"
    printf "│  %-16s %-10s %-14s %-6s %-8s │\n" "────" "──────" "──────" "────" "────"

    for wt_path in "${WORKTREE_DIR}"/*/; do
      [[ -d "$wt_path/.git" || -f "$wt_path/.git" ]] || continue
      local name; name="$(basename "$wt_path")"
      local branch; branch="$(git -C "$wt_path" branch --show-current 2>/dev/null | head -c 14)"
      local sf; sf="$(_session_file "$name")"
      local status="idle"; local port="-"; local pane_status="-"

      if [[ -f "$sf" ]]; then
        status="$(jq -r '.status // "idle"' "$sf")"
        port="$(jq -r '.port // "-"' "$sf")"
        local pid; pid="$(jq -r '.pane_id // empty' "$sf")"
        if [[ -n "$pid" ]] && _pane_alive "$pid"; then
          pane_status="alive"
        elif [[ -n "$pid" ]]; then
          pane_status="dead"
        fi
      fi

      [[ "$port" == "null" || "$port" == "" ]] && port="-"
      [[ "$port" != "-" ]] && port=":${port}"

      local icon
      case "$status" in
        running) icon="⟳" ;; done) icon="✓" ;; failed) icon="✗" ;;
        idle) icon="·" ;; conflict) icon="⚠" ;; *) icon="?" ;;
      esac

      printf "│  %-16s %-10s %-14s %-6s %-8s │\n" "$name" "${icon} ${status}" "$branch" "$port" "$pane_status"
    done

    echo "├──────────────────────────────────────────────────────────┤"
    local cv; cv="$(claude --version 2>/dev/null | head -1 || echo '?')"
    printf "│  Claude: %-47s │\n" "$cv"
    echo "│                                                          │"
    echo "│  [u]pdate all  [k]ill <name>  [f]ocus <name>  [q]uit   │"
    echo "└──────────────────────────────────────────────────────────┘"

    read -rsn1 key
    case "$key" in
      q|Q) return 0 ;;
      u|U) _cmd_update --all 2>&1 | tail -5; sleep 2 ;;
      k|K) read -rp "  Kill worktree: " wt_name; _cmd_rm "$wt_name" 2>&1 | tail -3; sleep 2 ;;
      f|F) read -rp "  Focus worktree: " wt_name; _cmd_focus "$wt_name" 2>&1; return 0 ;;
      *)   ;; # redraw on any other key
    esac
  done
}
```

Add dispatch case:

```bash
  dashboard)       _cmd_dashboard ;;
```

- [ ] **Step 2: Commit**

```bash
git -C ~/.wt add bin/o
git -C ~/.wt commit -m "feat: o dashboard — popup status dashboard"
```

---

### Task 12: `o update` and `o watch`

**Files:**
- Modify: `~/.wt/bin/o`

- [ ] **Step 1: Port update and watch commands from existing wt**

These are nearly identical to the existing `wt` implementation — just remove Zellij references. Add to `bin/o`:

```bash
# ── Update ───────────────────────────────────────────────
_cmd_update() {
  local name="${1:?Usage: o update <name|--all>}"

  if [[ "$name" == "--all" ]]; then
    local failed_count=0
    for wt_path in "${WORKTREE_DIR}"/*/; do
      [[ -d "$wt_path/.git" || -f "$wt_path/.git" ]] || continue
      _cmd_update "$(basename "$wt_path")" || { failed_count=$((failed_count + 1)); true; }
    done
    [[ "$failed_count" -gt 0 ]] && _warn "${failed_count} worktree(s) failed to update"
    return 0
  fi

  local wt_path="${WORKTREE_DIR}/${name}"
  [[ -d "$wt_path" ]] || _err "Worktree '${name}' not found"

  _info "Updating ${name}..."
  git -C "$wt_path" fetch origin main --quiet 2>/dev/null

  local lock_before; lock_before="$(md5 -q "${wt_path}/pnpm-lock.yaml" 2>/dev/null || echo 'none')"

  if ! git -C "$wt_path" pull --rebase origin main --quiet 2>/dev/null; then
    git -C "$wt_path" rebase --abort 2>/dev/null || true
    _warn "${name}: rebase conflict — aborted"
    _session_update "$name" "status" "conflict"
    return 1
  fi

  local lock_after; lock_after="$(md5 -q "${wt_path}/pnpm-lock.yaml" 2>/dev/null || echo 'none')"
  if [[ "$lock_before" != "$lock_after" ]]; then
    _info "  Lockfile changed, installing deps..."
    (cd "$wt_path" && pnpm install --frozen-lockfile 2>&1 | tail -3)
  fi

  # Restart dev server if one was running for this worktree
  local port; port="$(jq -r '.port // empty' "$(_session_file "$name")" 2>/dev/null)"
  if [[ -n "$port" ]]; then
    _info "  Restarting dev server on :${port}..."
    _cmd_dev_restart "$name"
  fi

  _info "✓ ${name} updated"
}

# ── Watch ────────────────────────────────────────────────
_cmd_watch() {
  trap '_log "Watch stopped"; exit 0' SIGTERM SIGINT
  _info "Starting watch daemon..."
  _log "Watch daemon started"

  local git_interval; git_interval="$(_cfg '.watch.git_interval')"
  local claude_interval; claude_interval="$(_cfg '.watch.claude_update_interval')"
  local last_claude_check=0

  while true; do
    # Git fetch for all worktrees
    git -C "$MONOREPO" fetch origin main --quiet 2>/dev/null || true

    for wt_path in "${WORKTREE_DIR}"/*/; do
      [[ -d "$wt_path/.git" || -f "$wt_path/.git" ]] || continue
      local name; name="$(basename "$wt_path")"
      local behind; behind="$(git -C "$wt_path" rev-list --count HEAD..origin/main 2>/dev/null || echo 0)"
      [[ "$behind" -gt 0 ]] && _session_update "$name" "behind" "$behind"
    done

    # Tool auto-update check (every claude_update_interval seconds)
    local now; now="$(date +%s)"
    if (( now - last_claude_check >= claude_interval )); then
      _log "Checking for Claude update..."
      _cmd_claude_update 2>/dev/null || true
      _log "Checking for tmux update..."
      brew upgrade tmux 2>/dev/null || true
      last_claude_check="$now"
    fi

    _log "Watch cycle complete"
    sleep "$git_interval"
  done
}

# ── Claude update ────────────────────────────────────────
_cmd_claude_update() {
  local current; current="$(claude --version 2>/dev/null | head -1 || echo '')"
  if claude update 2>/dev/null; then
    local updated; updated="$(claude --version 2>/dev/null | head -1 || echo '')"
    if [[ "$current" != "$updated" ]]; then
      _info "✓ Claude updated: ${current} -> ${updated}"
    fi
  fi
}

_cmd_selfupdate() {
  _cmd_claude_update
  _info "Checking tmux..."
  brew upgrade tmux 2>/dev/null || true
}
```

Add dispatch cases:

```bash
  update)          _cmd_update "$@" ;;
  watch)           _cmd_watch ;;
  claude:update)   _cmd_claude_update ;;
  selfupdate)      _cmd_selfupdate ;;
```

- [ ] **Step 2: Commit**

```bash
git -C ~/.wt add bin/o
git -C ~/.wt commit -m "feat: o update/watch/claude:update — maintenance commands"
```

---

### Task 13: Update config.yaml and WezTerm config

**Files:**
- Modify: `~/.wt/config.yaml`
- Modify: `~/.wezterm.lua`

- [ ] **Step 1: Update config.yaml — replace zellij with tmux**

```yaml
monorepo: ~/monorepo
worktree_dir: ~/monorepo/.claude/worktrees
default_app: auth
default_port: 3000

watch:
  git_interval: 300
  claude_update_interval: 172800

tmux:
  session: o
  conf: ~/.wt/tmux/orchestrator.conf
```

- [ ] **Step 2: Update WezTerm config — launch tmux instead of Zellij**

```lua
local wezterm = require 'wezterm'
local config = wezterm.config_builder()

-- Launch tmux orchestrator session
config.default_prog = { '/bin/zsh', '-lc', 'tmux -f ~/.wt/tmux/orchestrator.conf new-session -A -s o' }

-- Font
config.font = wezterm.font('JetBrains Mono', { weight = 'Medium' })
config.font_size = 13.0

-- Window
config.window_decorations = 'RESIZE'
config.window_padding = { left = 4, right = 4, top = 4, bottom = 4 }

-- Colors
config.color_scheme = 'Catppuccin Mocha'

return config
```

- [ ] **Step 3: Commit**

```bash
git -C ~/.wt add config.yaml
git -C ~/.wt commit -m "feat: config for tmux, update WezTerm to launch tmux"
```

---

### Task 14: Update tests

**Files:**
- Modify: `~/.wt/test.sh`

- [ ] **Step 1: Rewrite test.sh for `o` CLI**

```bash
#!/usr/bin/env bash
set -euo pipefail

echo "=== o Integration Tests ==="
PASS=0; FAIL=0

trap 'o rm _test_smoke 2>/dev/null || true' EXIT

assert() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then
    echo "  ✓ ${desc}"; PASS=$((PASS + 1))
  else
    echo "  ✗ ${desc}"; FAIL=$((FAIL + 1))
  fi
}

# Basic commands
assert "o help exits 0"            o help
assert "o status produces output"   bash -c '[[ -n "$(o status)" ]]'
assert "o list produces output"     bash -c '[[ -n "$(o list)" ]]'
assert "o list has header"          bash -c 'o list | head -1 | grep -q "NAME"'
assert "o status-line works"        o status-line

# Error handling
assert "o bogus errors"             bash -c '! o bogus 2>/dev/null'
assert "o rm missing errors"        bash -c '! o rm _nonexistent 2>/dev/null'
assert "o update missing errors"    bash -c '! o update _nonexistent 2>/dev/null'

# Lifecycle test
assert "o new creates worktree"     o new _test_smoke
assert "session file created"       bash -c '[[ -f ~/.wt/sessions/_test_smoke.json ]]'
assert "worktree directory exists"  bash -c '[[ -d ~/monorepo/.claude/worktrees/_test_smoke ]]'
assert "session has status field"   bash -c 'jq -e ".status" ~/.wt/sessions/_test_smoke.json >/dev/null'
assert "session has path field"     bash -c 'jq -e ".path" ~/.wt/sessions/_test_smoke.json >/dev/null'
assert "o list shows smoke"         bash -c 'o list | grep -q "_test_smoke"'
assert "o rm removes worktree"      o rm _test_smoke
assert "session file removed"       bash -c '[[ ! -f ~/.wt/sessions/_test_smoke.json ]]'
assert "worktree directory gone"    bash -c '[[ ! -d ~/monorepo/.claude/worktrees/_test_smoke ]]'

# Commands that need tmux to be meaningful but should not crash without it
assert "o peek missing errors"      bash -c '! o peek _nonexistent 2>/dev/null'
assert "o focus missing errors"     bash -c '! o focus _nonexistent 2>/dev/null'
assert "o dev missing errors"       bash -c '! o dev _nonexistent 2>/dev/null'
assert "o dev:stop missing errors"  bash -c '! o dev:stop _nonexistent 2>/dev/null'

echo ""
echo "Results: ${PASS} passed, ${FAIL} failed"
[[ "$FAIL" -eq 0 ]] && echo "All tests passed ✓" || exit 1
```

- [ ] **Step 2: Run tests**

Run: `bash ~/.wt/test.sh`
Expected: All tests pass

- [ ] **Step 3: Commit**

```bash
git -C ~/.wt add test.sh
git -C ~/.wt commit -m "test: update integration tests for o CLI"
```

---

### Task 15: Remove old `wt` binary and update PATH

**Files:**
- Delete: `~/.wt/bin/wt`

- [ ] **Step 1: Remove old binary**

Run: `rm ~/.wt/bin/wt && rm -f /usr/local/bin/wt 2>/dev/null; true`

- [ ] **Step 2: Verify `o` is the only CLI**

Run: `o help && ! wt help 2>/dev/null && echo "OK"`
Expected: OK

- [ ] **Step 3: Commit**

```bash
git -C ~/.wt rm bin/wt
git -C ~/.wt commit -m "chore: remove old wt binary, o is the new CLI"
```

---

### Task 16: End-to-end manual test

- [ ] **Step 1: Install tmux if not installed**

Run: `brew install tmux`

- [ ] **Step 2: Open WezTerm — should drop into tmux session**

Launch WezTerm. Expected: tmux session "o" with Catppuccin theme, main pane, status bar.

- [ ] **Step 3: Create worktrees from inside tmux**

```bash
o new test-1
o new test-2
```

Expected: Two panes appear in left sidebar, each with Claude waiting.

- [ ] **Step 4: Check status**

```bash
o list
o dashboard  # Ctrl+a d from keybind
```

Expected: Both worktrees shown with ⟳ running status.

- [ ] **Step 5: Focus/peek**

```bash
o peek test-1
o focus test-1   # swaps to main
```

- [ ] **Step 6: Clean up**

```bash
o rm test-1
o rm test-2
```

- [ ] **Step 7: Run integration tests**

Run: `bash ~/.wt/test.sh`
Expected: All pass.

---

Plan complete and saved to `docs/plans/2026-03-11-tmux-orchestrator-rewrite.md`. Ready to execute?
