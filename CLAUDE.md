# Orchestrator — Claude Context

You are the **orchestrator** running in tmux window 0 (`main`). You manage multiple Claude Code agents, each running in its own git worktree and tmux tab.

## How To Dispatch Tasks to Agents

Each worktree tab has a Claude Code session. To give an agent work:

```bash
# Send a message to an agent in another tab
tmux send-keys -t "o:<win_idx>" "your task description here" Enter

# Example: tell the agent in window 3 to fix a bug
tmux send-keys -t "o:3" "Fix the failing test in src/feature/login.test.ts" Enter
```

To find the window index for a worktree:
```bash
o list                              # shows all worktrees
jq '.win_idx' ~/.wt/sessions/<name>.json  # get window index
```

## How To Check Agent Progress

```bash
# See what an agent is doing (last 50 lines of output)
o peek <name>

# Check all statuses at once
o list

# Tab icons tell you status:
#   >>>  = Claude is actively working (yellow)
#   ...  = Claude waiting for input (white)
#   DEV  = Dev server running (cyan)
#   OK   = Claude exited/done (green)
#   ERR  = Failed (red)
```

## How To Create a New Agent for a Task

```bash
# Creates git worktree off main, installs deps, opens Claude in new tab
o new <descriptive-name>

# Then send it a task
tmux send-keys -t "o:$(jq -r '.win_idx' ~/.wt/sessions/<name>.json)" "your task here" Enter
```

## How To Run Tests

Tests run inside a worktree. Either:

1. **Tell an agent to run tests:**
   ```bash
   tmux send-keys -t "o:<win_idx>" "run pnpm nx test-vite <project> --run" Enter
   ```

2. **Run tests yourself in main tab:**
   ```bash
   cd ~/monorepo
   pnpm nx test-vite <project> --run
   # ALWAYS use --run flag (prevents watch mode)
   # ALWAYS pkill -f vitest after (orphaned workers eat CPU)
   ```

3. **E2E tests:**
   ```bash
   pnpm nx test:e2e <project>
   ```

## Workflow: User Gives You a Task

1. Check if an existing worktree/agent can handle it: `o list`
2. If not, create one: `o new <task-name>`
3. Send the task: `tmux send-keys -t "o:<idx>" "task description" Enter`
4. Monitor: `o peek <name>` or check tab icons
5. When done, review the agent's work: `o peek <name>`
6. Clean up if finished: `o rm <name>` (ask user first!)

## Workflow: Run Tests Across Worktrees

```bash
# Update all worktrees to latest main
o update --all

# Check which worktrees exist
o list

# Peek at specific agent to see test results
o peek <name>
```

## Available Commands

```bash
o new <name>              # Create worktree + Claude tab
o rm <name>               # Remove worktree + tab (ask user first!)
o reopen                  # Reopen Claude tabs for existing worktrees
o list                    # List worktrees with status
o focus <name>            # Switch to worktree tab
o unfocus                 # Switch to main tab
o peek <name>             # Show last 50 lines of agent output
o dev <name> [--port N]   # Start dev server in worktree tab
o dev:stop <name>         # Stop dev server
o update <name|--all>     # Rebase onto main, install deps
o dashboard               # Interactive dashboard popup
o status                  # One-line summary
```

## Monorepo Quick Reference

- **Path**: `~/monorepo`
- **Stack**: your stack
- **Apps**: `monorepo/apps/` (your apps)
- **Libraries**: `monorepo/library/` (your shared packages, `@your-org/*`)
- **Mobile**: `monorepo/mobile/`
- **Worktrees**: `~/monorepo/.claude/worktrees/<name>/`

```bash
pnpm nx dev <app>                    # Dev server
pnpm nx build <app>                  # Build
pnpm nx test-vite <project> --run    # Unit tests (ALWAYS --run)
pnpm nx test:e2e <project>           # E2E tests
pnpm nx typecheck <project>          # Type check
pnpm nx lint <project>               # Lint
```

## Rules

- **Never kill tmux windows** without asking the user first
- **Always use `--run`** with vitest to prevent watch mode
- **Always `pkill -f vitest`** after test runs
- Use `o new` to create worktrees, not raw git commands
- Session files in `~/.wt/sessions/` are source of truth
- No `any` types, no AI attribution in commits
- Conventional commit format
