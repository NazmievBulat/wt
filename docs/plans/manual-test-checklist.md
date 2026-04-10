# Orchestrator (`o`) Manual Test Checklist

Run these in order. Each section builds on the previous.

> **Prereqs:** Kill any existing tmux `o` session first: `tmux kill-session -t o 2>/dev/null; pkill -f o-status-loop 2>/dev/null`

---

## 1. WezTerm Launch

- [ ] **1.1** Quit WezTerm completely (Cmd+Q)
- [ ] **1.2** Open WezTerm
- [ ] **Expected:** Drops into tmux session `o`. Dark Catppuccin Mocha theme. Status bar at bottom shows ` O ` on left. One full-screen pane titled `main`.

---

## 2. Help & Basic Commands (run from main pane)

- [ ] **2.1** `o help`
  - Shows usage with all command groups (Worktrees, Agents, Daemons, Dashboard, Launch, Tools)

- [ ] **2.2** `o status`
  - Shows `N worktrees: ...` (count matches your existing worktrees)

- [ ] **2.3** `o list`
  - Header row: `NAME  BRANCH  AHEAD  BEHIND  STATUS`
  - Lists existing worktrees with branch names and ahead/behind counts

- [ ] **2.4** `o status-line`
  - Compact icons+names (e.g., `⟳wt1 ✓wt2`) or `no worktrees` if empty

- [ ] **2.5** `o bogus`
  - Error: `✗ Unknown command: bogus`

---

## 3. Worktree Lifecycle

- [ ] **3.1** `o new mt-1`
  - Fetches origin/main, creates worktree, installs deps
  - **Sidebar pane appears** on the left (~25% width) with Claude Code starting
  - Pane border title shows `⟳ mt-1`
  - Main pane stays focused on the right
  - Prints `✓ mt-1 ready`

- [ ] **3.2** Check session file: `jq . ~/.wt/sessions/mt-1.json`
  - Has fields: `worktree`, `path`, `status` ("running"), `started`, `pane_id`

- [ ] **3.3** `o new mt-2`
  - Second sidebar pane stacks below the first
  - Both panes visible in left sidebar, both showing Claude

- [ ] **3.4** `o list`
  - Shows both `mt-1` and `mt-2` with `⟳ running` status

- [ ] **3.5** `o status`
  - Count includes both new worktrees as running

- [ ] **3.6** `o new mt-1`
  - Error: `✗ Worktree 'mt-1' already exists`

---

## 4. Status Loop (auto-updating pane titles)

- [ ] **4.1** Wait ~10 seconds after creating worktrees
  - Pane border titles should show `⟳ mt-1` and `⟳ mt-2` (running icon)

- [ ] **4.2** In the Claude pane for `mt-1`, type `/exit` to quit Claude
  - Wait ~10 seconds
  - Pane border title changes to `✓ mt-1` (done icon)
  - `o list` shows mt-1 as `✓ done`

- [ ] **4.3** Check status loop is running: `pgrep -f o-status-loop`
  - Returns a PID

---

## 5. Peek

- [ ] **5.1** `o peek mt-2`
  - Shows `── mt-2 (last 50 lines) ──`
  - Shows Claude Code output from that pane
  - Shows `── end ──`

- [ ] **5.2** `o peek _nonexistent`
  - Error exit (no pane tracked)

---

## 6. Focus / Swap

- [ ] **6.1** `o focus mt-2`
  - The `mt-2` sidebar pane swaps to the large main area
  - Your previous main shell moves to the sidebar
  - You can now interact with Claude in the large pane

- [ ] **6.2** `o focus mt-2` again (swap back — since mt-2 is now main)
  - Or use `Ctrl+a f` → pick a pane to swap back

- [ ] **6.3** `o unfocus`
  - Shows hint message about using `o focus <name>`

---

## 7. Keybinds (tmux prefix = Ctrl+a)

- [ ] **7.1** `Ctrl+a d` — open dashboard popup
  - Shows box-drawn dashboard with all worktrees, status, branch, port, pane status
  - Shows Claude version
  - Shows keybind hints: `[u]pdate all  [k]ill <name>  [f]ocus <name>  [q]uit`
  - Press `q` to close

- [ ] **7.2** `Ctrl+a p` — peek popup
  - Shows numbered list of active panes
  - Type a number to peek, or just close

- [ ] **7.3** `Ctrl+a f` — focus popup
  - Shows numbered list of active panes with status
  - Type a number to swap that pane to main

- [ ] **7.4** `Alt+1`, `Alt+2`, etc.
  - Switches focus between panes by index

---

## 8. Dev Server

- [ ] **8.1** `o dev mt-1`
  - New sidebar pane appears titled `dev:3000`
  - Starts `pnpm nx dev auth --port 3000` inside mt-1's worktree
  - After startup, `http://localhost:3000` serves the app

- [ ] **8.2** `jq '.port, .dev_pane_id' ~/.wt/sessions/mt-1.json`
  - Shows `"3000"` and a pane ID like `%5`

- [ ] **8.3** `o dev mt-2 --port 3001`
  - Another dev pane titled `dev:3001`
  - Verify `http://localhost:3001` works

- [ ] **8.4** `o dev mt-2 --port 3000`
  - Error: `Port :3000 in use by 'mt-1'`

- [ ] **8.5** `o dev --port`
  - Error: `--port requires a value`

- [ ] **8.6** `o dev:stop mt-1`
  - Dev pane closes, port 3000 freed
  - `jq '.port' ~/.wt/sessions/mt-1.json` → `""`

- [ ] **8.7** `o dev:restart mt-2`
  - Stops then restarts dev on :3001
  - Pane refreshes

- [ ] **8.8** `o dev:stop mt-2`
  - Clean up second dev server

---

## 9. Update

- [ ] **9.1** `o update mt-1`
  - Fetches and rebases mt-1 onto origin/main
  - If lockfile changed, runs pnpm install
  - Prints `✓ mt-1 updated`

- [ ] **9.2** `o update --all`
  - Updates all worktrees
  - Reports any failures at the end

- [ ] **9.3** `o update _nonexistent`
  - Error: `Worktree '_nonexistent' not found`

---

## 10. Dashboard Interactive

- [ ] **10.1** `o dashboard` (or `Ctrl+a d`)
  - Shows all worktrees in a table
  - Press any key to refresh
  - Press `q` to quit

- [ ] **10.2** Inside dashboard, press `u`
  - Runs `o update --all`, shows last 5 lines of output
  - Dashboard refreshes after 2 seconds

- [ ] **10.3** Inside dashboard, press `k`
  - Prompts for worktree name — type `mt-2`
  - Removes that worktree, dashboard refreshes

---

## 11. Remove

- [ ] **11.1** `o rm mt-1`
  - If clean: removes immediately
  - Sidebar pane for mt-1 closes (after 3s graceful SIGINT)
  - Worktree directory gone
  - Branch deleted
  - Session file removed
  - Prints `✓ mt-1 removed`

- [ ] **11.2** Verify cleanup:
  - `ls ~/monorepo/.claude/worktrees/mt-1` → not found
  - `cat ~/.wt/sessions/mt-1.json` → not found
  - `git -C ~/monorepo branch | grep mt-1` → no match
  - Sidebar pane gone from tmux

- [ ] **11.3** `o rm mt-2` (if not already removed in dashboard test)

- [ ] **11.4** Create dirty worktree and test confirmation:
  ```bash
  o new mt-dirty
  # Wait for worktree creation
  echo "test" >> ~/monorepo/.claude/worktrees/mt-dirty/README.md
  o rm mt-dirty
  ```
  - Shows: `⚠ Worktree 'mt-dirty' has N uncommitted changes.`
  - Prompts: `Remove anyway? [y/N]`
  - Type `n` → aborts
  - `o rm mt-dirty --force` → removes without prompting

- [ ] **11.5** `o rm _nonexistent`
  - Error: `Worktree '_nonexistent' not found`

---

## 12. Auto-Generated Name

- [ ] **12.1** `o new` (no name argument)
  - Creates worktree with auto-generated name like `wt-12345`
  - `o list` shows the new name
  - Clean up: `o rm <generated-name> --force`

---

## 13. Session Persistence

- [ ] **13.1** Detach from tmux: `Ctrl+a d` (capital D for choose-client if multiple)
  - You're back in a plain shell

- [ ] **13.2** `o status`
  - Still shows worktree counts (session files persist)

- [ ] **13.3** `o attach`
  - Reattaches to the `o` session — everything still there

- [ ] **13.4** `o start` (while already running)
  - Says `Session 'o' already running. Attaching...` and attaches

---

## 14. Status Bar

- [ ] **14.1** Look at the bottom status bar inside tmux
  - Left: ` O `
  - Right: compact status line showing worktree icons+names
  - Updates every 5 seconds (`status-interval 5`)

---

## 15. Config Verification

- [ ] **15.1** `cat ~/.wt/config.yaml`
  - Has `tmux:` section (no `zellij:`)
  - `default_app: auth`, `default_port: 3000`

- [ ] **15.2** `cat ~/.wezterm.lua`
  - `default_prog` launches tmux (not Zellij)

---

## 16. Integration Tests

- [ ] **16.1** `bash ~/.wt/test.sh`
  - All tests pass (21 assertions)
  - Cleanup trap removes `_test_smoke` worktree

---

## 17. Logs

- [ ] **17.1** `tail -20 ~/.wt/logs/o.log`
  - Shows timestamped entries for session start, worktree creation, removal, etc.

- [ ] **17.2** `tail -5 ~/.wt/logs/status-loop.log`
  - Shows status loop output (may be empty if no errors)

---

## 18. Clean Exit

- [ ] **18.1** Kill session: `tmux kill-session -t o`
- [ ] **18.2** `pgrep -f o-status-loop` → should return nothing (orphan killed)
- [ ] **18.3** Reopen WezTerm → fresh session starts again

---

## Final Cleanup

Remove any test worktrees you created:
```bash
o rm mt-1 --force 2>/dev/null
o rm mt-2 --force 2>/dev/null
o rm mt-dirty --force 2>/dev/null
# Auto-generated ones:
for f in ~/.wt/sessions/wt-*.json; do
  name=$(basename "$f" .json)
  o rm "$name" --force 2>/dev/null
done
```
