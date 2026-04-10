# Codex Review Gate System — Implementation Plan (v2)

> **For agentic workers:** REQUIRED: Use superpowers:subagent-driven-development (if subagents available) or superpowers:executing-plans to implement this plan. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build a Codex-powered automated review loop system with shell scripts, YAML config, prompt templates, and Claude Code skills.

**Architecture:** Two shell scripts (`codex-review`, `ask-codex`) share a common library (`codex-common.sh`). YAML config + markdown prompt templates define review behavior. Five skills wire everything into the workflow.

**Tech Stack:** Bash, Codex CLI (`codex exec`), yq, jq, curl (ntfy.sh), Claude Code skills (SKILL.md)

**Spec:** `~/.wt/docs/specs/2026-03-13-codex-review-gate-design.md`

**Spike results:** `codex exec --sandbox read-only --ephemeral` works. Text markers (`APPROVED` / `ISSUES FOUND`) are reliable. Codex responds in ~30s. macOS has no `timeout` command — use bash-native approach. The `codex exec review` subcommand is git-oriented, not suitable for our use case.

---

## File Structure

**Create:**
- `~/.wt/lib/codex-common.sh` — shared functions
- `~/.wt/bin/codex-review` — review script
- `~/.wt/bin/ask-codex` — question script
- `~/.wt/codex-review-config/config.yaml` — settings
- `~/.wt/codex-review-config/prompts/spec.md` — spec review template
- `~/.wt/codex-review-config/prompts/plan.md` — plan review template
- `~/.wt/codex-review-config/prompts/code.md` — code review template
- `~/.claude/skills/codex-review/SKILL.md` — ad-hoc review skill
- `~/.claude/skills/ask-codex/SKILL.md` — question skill
- `~/.claude/skills/codex-writing-plans/SKILL.md` — plan writing + Codex gates
- `~/.claude/skills/codex-executing-plans/SKILL.md` — execution + Codex gates
- `~/.claude/skills/codex-subagent-dev/SKILL.md` — subagent dev + Codex gates

**Modify:** None

---

## Chunk 1: Config + Shared Library

### Task 1: YAML config file

**Files:**
- Create: `~/.wt/codex-review-config/config.yaml`

- [ ] **Step 1: Create directory structure**

Run: `mkdir -p ~/.wt/codex-review-config/prompts ~/.wt/lib`

- [ ] **Step 2: Write config.yaml**

```yaml
defaults:
  max_iterations: 5
  ntfy_topic: codex-review
  timeout_seconds: 60
  context_max_lines: 50000
  claude_md_paths:
    - ~/.claude/CLAUDE.md
    - ./CLAUDE.md
  auto_discover_claude_md: true
  context_extensions:
    - .ts
    - .tsx
    - .js
    - .jsx
    - .py
    - .md
    - .yaml
    - .json
    - .sh

stages:
  spec:
    description: "Review spec for completeness, feasibility, and clarity"
    prompt_template: prompts/spec.md
    context_required: true
  plan:
    description: "Review plan chunk against approved spec"
    prompt_template: prompts/plan.md
    context_required: true
  code:
    description: "Review implementation against plan, spec, and prior code"
    prompt_template: prompts/code.md
    context_required: true

zscaler:
  auto_detect: true
  auto_disable: false  # set to true to auto-disable on detection
```

- [ ] **Step 3: Validate YAML**

Run: `yq '.' ~/.wt/codex-review-config/config.yaml > /dev/null && echo "YAML OK"`
Expected: `YAML OK`

- [ ] **Step 4: Commit**

```bash
cd ~/.wt && git add codex-review-config/config.yaml && git commit -m "feat: add codex-review config.yaml"
```

### Task 2: Shared library — CLAUDE.md discovery and file reading

**Files:**
- Create: `~/.wt/lib/codex-common.sh`

- [ ] **Step 1: Write config helper functions**

Write the config loading and CLAUDE.md discovery functions:
- `config_get` — load a value from config.yaml using yq
- `discover_claude_md` — find and concatenate CLAUDE.md chain (static paths from config + walk-up from starting dir, all optional/skipped if missing)
- `read_file_with_header` — read a file prefixed with `--- filepath ---`

- [ ] **Step 2: Write context assembly functions**

- `read_dir_with_headers` — walk directory recursively, filter by extensions from config, prefix each file with header
- `assemble_context` — take list of paths (files and dirs), assemble into single string. **Global** 50k line cap across all context, not per-dir. When cap hit, add `[CONTEXT TRUNCATED]` marker.
- `assemble_artifact` — take list of file paths, concatenate with headers

- [ ] **Step 3: Write context budget with proximity priority**

When directory context exceeds the cap, prioritize files by proximity to `--file` paths:
1. Files in same directory as artifact files
2. Files one level up from artifact files
3. Remaining files alphabetically

- [ ] **Step 4: Write prompt builder**

`build_prompt` — takes template path + content blocks, uses `awk` to replace `{{placeholders}}` by printing content blocks at marker positions (no sed, avoids escaping issues with file contents).

- [ ] **Step 5: Write ntfy.sh helper**

`send_ntfy` — curl POST to ntfy.sh with title, message, tags. Silent failure (|| true).

- [ ] **Step 6: Write Zscaler detection helper**

`check_zscaler_block` — takes stderr output, returns 0 if Zscaler block detected (grep for "Zscaler"), 1 otherwise. If `zscaler.auto_disable` is true in config, attempt `open zscaler://signout` before returning.

- [ ] **Step 7: Write bash-native timeout helper**

`run_with_timeout` — runs a command with a timeout using background process + `wait -n` (bash 4.3+). Falls back to `gtimeout` if available. No dependency on coreutils `timeout`.

```bash
run_with_timeout() {
  local timeout_secs="$1"; shift
  "$@" &
  local pid=$!
  ( sleep "$timeout_secs" && kill "$pid" 2>/dev/null ) &
  local watcher=$!
  wait "$pid" 2>/dev/null
  local exit_code=$?
  kill "$watcher" 2>/dev/null 2>&1; wait "$watcher" 2>/dev/null
  return $exit_code
}
```

- [ ] **Step 8: Verify syntax**

Run: `bash -n ~/.wt/lib/codex-common.sh && echo "Syntax OK"`
Expected: `Syntax OK`

- [ ] **Step 9: Commit**

```bash
cd ~/.wt && git add lib/codex-common.sh && git commit -m "feat: add codex-common.sh shared library"
```

---

## Chunk 2: Prompt Templates

### Task 3: Spec review prompt template

**Files:**
- Create: `~/.wt/codex-review-config/prompts/spec.md`

- [ ] **Step 1: Write the template**

Template must include:
- `{{claude_md_content}}` section for project standards
- `{{stage}}` in role description
- `{{artifact_content}}` for the spec under review
- `{{context_content}}` for requirements/project docs
- Review criteria: completeness, feasibility, clarity, YAGNI, no placeholders, clear boundaries, consistency
- Output format: exactly `APPROVED` or `ISSUES FOUND` + bullet list + `SUMMARY:` line

- [ ] **Step 2: Commit**

```bash
cd ~/.wt && git add codex-review-config/prompts/spec.md && git commit -m "feat: add spec review prompt template"
```

### Task 4: Plan review prompt template

**Files:**
- Create: `~/.wt/codex-review-config/prompts/plan.md`

- [ ] **Step 1: Write the template**

Review criteria: spec alignment, task granularity (2-5 min), exact file paths, complete code, TDD, exact commands, dependencies, no placeholders.

- [ ] **Step 2: Commit**

```bash
cd ~/.wt && git add codex-review-config/prompts/plan.md && git commit -m "feat: add plan review prompt template"
```

### Task 5: Code review prompt template

**Files:**
- Create: `~/.wt/codex-review-config/prompts/code.md`

- [ ] **Step 1: Write the template**

Review criteria: correctness, completeness, no extra work, test coverage, integration with prior code, error handling, code quality, security, naming.

- [ ] **Step 2: Commit**

```bash
cd ~/.wt && git add codex-review-config/prompts/code.md && git commit -m "feat: add code review prompt template"
```

---

## Chunk 3: Shell Scripts

### Task 6: `codex-review` — argument parsing and validation

**Files:**
- Create: `~/.wt/bin/codex-review`

- [ ] **Step 1: Write shebang, source common lib, parse arguments**

Parse: `--stage` (required, one of spec|plan|code), `--file` (required, repeatable), `--context` (repeatable), `--iteration` (default 1), `--max-iterations` (default from config), `--ntfy-topic` (default from config), `--no-claude-md`, `--dry-run`

- [ ] **Step 2: Write validation**

Validate: stage is valid, at least one `--file` provided, context provided if stage config says `context_required: true`, all `--file` paths exist.

- [ ] **Step 3: Make executable, test argument parsing**

Run:
```bash
chmod +x ~/.wt/bin/codex-review
codex-review --stage spec --file /nonexistent 2>&1; echo "Exit: $?"
codex-review --stage invalid --file ~/.wt/CLAUDE.md 2>&1; echo "Exit: $?"
codex-review 2>&1; echo "Exit: $?"
```
Expected: Error messages for each, exit code 2.

- [ ] **Step 4: Commit**

```bash
cd ~/.wt && git add bin/codex-review && git commit -m "feat: codex-review arg parsing and validation"
```

### Task 7: `codex-review` — prompt assembly and Codex invocation

**Files:**
- Modify: `~/.wt/bin/codex-review`

- [ ] **Step 1: Add prompt assembly logic**

After validation, assemble:
1. CLAUDE.md content (unless `--no-claude-md`), using artifact dir as starting point for walk-up
2. Artifact content from `--file` args
3. Context content from `--context` args (with global 50k line cap + proximity priority)
4. Load template for stage from config
5. Build prompt via `build_prompt`

- [ ] **Step 2: Add --dry-run support**

If `--dry-run`: print assembled prompt to stdout, exit 0.

- [ ] **Step 3: Test dry-run**

Run:
```bash
codex-review --stage spec --file ~/.wt/docs/specs/2026-03-13-codex-review-gate-design.md --context ~/.wt/CLAUDE.md --dry-run | head -20
```
Expected: Prompt starts with project standards section.

- [ ] **Step 4: Add Codex invocation**

Call `codex exec --sandbox read-only --ephemeral -o /tmp/codex-review-out.txt` with the assembled prompt, wrapped in `run_with_timeout` (60s default from config). Capture stderr for error detection.

- [ ] **Step 5: Commit**

```bash
cd ~/.wt && git add bin/codex-review && git commit -m "feat: codex-review prompt assembly and invocation"
```

### Task 8: `codex-review` — output parsing and JSON response

**Files:**
- Modify: `~/.wt/bin/codex-review`

- [ ] **Step 1: Add output parsing**

Read Codex output from `-o` temp file. Parse:
- If contains `APPROVED` → `status: "approved"`, empty findings
- If contains `ISSUES FOUND` → `status: "issues"`, extract bullet lines as findings, extract `SUMMARY:` line
- If neither → `status: "error"`, raw output in summary

- [ ] **Step 2: Add error detection**

Check:
- Non-zero exit from codex exec → check stderr
- Zscaler block → `check_zscaler_block` on stderr, try auto-disable if configured
- Auth error → grep for "authentication", "unauthorized", "api key", "401"
- Timeout → detect via `run_with_timeout` exit code (137 = killed)

- [ ] **Step 3: Add ntfy.sh alerts**

- If iteration == max-iterations and status is "issues" → set status to "exhausted", send ntfy
- If status is "error" → send ntfy with error details
- Ntfy title: `Codex Review [STAGE] - [STATUS]`
- Ntfy body: summary + file + iteration count

- [ ] **Step 4: Add JSON output construction**

Construct JSON via jq:
```bash
jq -n --arg status "$status" --arg iter "$iteration" --argjson findings "$findings_json" --arg summary "$summary" \
  '{status: $status, iteration: ($iter | tonumber), findings: $findings, summary: $summary}'
```

Print to stdout. Exit: 0 (approved), 1 (issues), 2 (error/exhausted).

- [ ] **Step 5: Test with real Codex call**

Run:
```bash
codex-review --stage spec --file ~/.wt/docs/specs/2026-03-13-codex-review-gate-design.md --context ~/.wt/CLAUDE.md --iteration 1
```
Expected: JSON output with status and findings.

- [ ] **Step 6: Commit**

```bash
cd ~/.wt && git add bin/codex-review && git commit -m "feat: codex-review output parsing and JSON response"
```

### Task 9: `ask-codex` script

**Files:**
- Create: `~/.wt/bin/ask-codex`

- [ ] **Step 1: Write argument parsing**

Parse: `--prompt` (required), `--file` (optional), `--context` (optional, repeatable), `--no-claude-md`

- [ ] **Step 2: Write prompt assembly and invocation**

1. CLAUDE.md discovery (unless `--no-claude-md`)
2. Assemble: CLAUDE.md + user prompt + optional file + optional context
3. Call `codex exec --sandbox read-only --ephemeral -o /tmp/ask-codex-out.txt` with `run_with_timeout`
4. Print response to stdout
5. On error (timeout, auth, Zscaler): print to stderr, exit 1

- [ ] **Step 3: Make executable, test**

Run:
```bash
chmod +x ~/.wt/bin/ask-codex
ask-codex --prompt "What does this config do?" --file ~/.wt/codex-review-config/config.yaml
```
Expected: Coherent answer about the config.

- [ ] **Step 4: Commit**

```bash
cd ~/.wt && git add bin/ask-codex && git commit -m "feat: add ask-codex script"
```

---

## Chunk 4: Skills

### Task 10: `/codex-review` skill (standalone ad-hoc)

**Files:**
- Create: `~/.claude/skills/codex-review/SKILL.md`

- [ ] **Step 1: Write skill frontmatter and trigger**

```yaml
---
name: codex-review
description: Use when the user asks for a Codex review of any file, or invokes /codex-review. Runs automated Codex review loop with fix-and-retry up to 5 iterations.
---
```

- [ ] **Step 2: Write behavior instructions**

Teach Claude to:
1. Determine what to review and what stage (spec/plan/code)
2. Auto-discover context: look for spec in `docs/specs/`, plan in `docs/plans/`
3. Run the loop: `~/.wt/bin/codex-review --stage X --file Y --context Z --iteration N`
4. Parse JSON: if "issues" → fix the files based on findings → re-run with iteration+1
5. If "approved" → report success
6. If "exhausted"/"error" → report to user

- [ ] **Step 3: Commit**

```bash
cd ~/.wt && git add ~/.claude/skills/codex-review/SKILL.md && git commit -m "feat: add /codex-review standalone skill"
```

### Task 11: `/ask-codex` skill

**Files:**
- Create: `~/.claude/skills/ask-codex/SKILL.md`

- [ ] **Step 1: Write skill**

```yaml
---
name: ask-codex
description: Use when the user invokes /ask-codex, wants Codex's opinion, or needs a second perspective during brainstorming or research.
---
```

Behavior: take question, optionally attach files, call `~/.wt/bin/ask-codex`, present response.

- [ ] **Step 2: Commit**

```bash
cd ~/.wt && git add ~/.claude/skills/ask-codex/SKILL.md && git commit -m "feat: add /ask-codex skill"
```

### Task 12: `/codex-writing-plans` skill

**Files:**
- Create: `~/.claude/skills/codex-writing-plans/SKILL.md`

- [ ] **Step 1: Duplicate superpowers:writing-plans content**

Copy the full content of `~/.claude/plugins/cache/claude-plugins-official/superpowers/5.0.2/skills/writing-plans/SKILL.md` into the new skill file. Update frontmatter to `name: codex-writing-plans`.

- [ ] **Step 2: Add Codex review gate to plan review loop**

After the existing plan-document-reviewer step, add:

```
## Codex Review Gate (per chunk)
After the plan-document-reviewer approves:
1. Save chunk to a temp file if not already on disk
2. Run: `~/.wt/bin/codex-review --stage plan --file <chunk-file> --context <spec-file> --iteration 1`
3. Parse JSON: if "issues" → fix chunk → run again with --iteration 2
4. Repeat until "approved" or "exhausted" (max 5)
5. If "exhausted": ntfy.sh fires automatically, pause and inform user
```

- [ ] **Step 3: Commit**

```bash
cd ~/.wt && git add ~/.claude/skills/codex-writing-plans/SKILL.md && git commit -m "feat: add /codex-writing-plans with Codex review gates"
```

### Task 13: `/codex-executing-plans` skill

**Files:**
- Create: `~/.claude/skills/codex-executing-plans/SKILL.md`

- [ ] **Step 1: Duplicate superpowers:executing-plans content**

Copy full content of `~/.claude/plugins/cache/claude-plugins-official/superpowers/5.0.2/skills/executing-plans/SKILL.md`. Update frontmatter to `name: codex-executing-plans`.

- [ ] **Step 2: Add Codex review gate with incremental context**

After each task completes and passes verification, add:

```
## Codex Review Gate (per task)
After each task passes:
1. List files changed in this task (use git diff or explicit tracking)
2. Run: `~/.wt/bin/codex-review --stage code --file <changed-file-1> [--file <changed-file-2>] --context <plan-file> --context <spec-file> [--context <prior-changed-file-1> --context <prior-changed-file-2>] --iteration 1`
3. Context is INCREMENTAL: include plan, spec, and all files changed in previous tasks as --context (NOT the whole src/ directory)
4. Parse JSON: if "issues" → fix code, re-run tests → run again with --iteration 2
5. If "approved": mark task complete
6. If "exhausted": ntfy.sh fires, pause for user
```

- [ ] **Step 3: Commit**

```bash
cd ~/.wt && git add ~/.claude/skills/codex-executing-plans/SKILL.md && git commit -m "feat: add /codex-executing-plans with Codex review gates"
```

### Task 14: `/codex-subagent-dev` skill

**Files:**
- Create: `~/.claude/skills/codex-subagent-dev/SKILL.md` (single file, no subdirectory templates)

- [ ] **Step 1: Duplicate superpowers:subagent-driven-development content**

Copy full content of the SKILL.md. Include the prompt template content **inline** in the skill (not as separate files). Update frontmatter to `name: codex-subagent-dev`.

- [ ] **Step 2: Add Codex as third review stage**

After code quality reviewer approves (second stage), add:

```
## Codex Cross-Review (third stage, per task)
After code quality review passes:
1. List files changed in this task
2. Run: `~/.wt/bin/codex-review --stage code --file <changed-files> --context <plan-file> --context <spec-file> [--context <prior-changed-files>] --iteration 1`
3. INCREMENTAL context: plan + spec + all files from completed prior tasks (NOT src/ directory)
4. If "issues": resume implementer subagent to fix → Codex re-reviews
5. If "approved": mark task complete
6. If "exhausted": ntfy.sh fires, pause for user
```

- [ ] **Step 3: Update process diagram**

Add third review stage to the dot graph:
```
Code quality approved → Codex cross-review → Approved → Mark complete
                                           → Issues → Implementer fixes → Codex re-review
```

- [ ] **Step 4: Commit**

```bash
cd ~/.wt && git add ~/.claude/skills/codex-subagent-dev/SKILL.md && git commit -m "feat: add /codex-subagent-dev with Codex as third review stage"
```

---

## Chunk 5: Integration Testing

### Task 15: Test codex-review script end-to-end

**Files:** None (testing only)

- [ ] **Step 1: Test spec review on our own spec**

Run:
```bash
~/.wt/bin/codex-review --stage spec --file ~/.wt/docs/specs/2026-03-13-codex-review-gate-design.md --context ~/.wt/CLAUDE.md --iteration 1
```
Expected: JSON with meaningful review.

- [ ] **Step 2: Test plan review on our plan**

Run:
```bash
~/.wt/bin/codex-review --stage plan --file ~/.wt/docs/plans/2026-03-13-codex-review-gate-implementation.md --context ~/.wt/docs/specs/2026-03-13-codex-review-gate-design.md --iteration 1
```
Expected: JSON with meaningful review.

- [ ] **Step 3: Test dry-run mode**

Run:
```bash
~/.wt/bin/codex-review --stage spec --file ~/.wt/CLAUDE.md --context ~/.wt/CLAUDE.md --dry-run | wc -l
```
Expected: Non-zero line count, no Codex call.

- [ ] **Step 4: Test CLAUDE.md auto-discovery**

Run:
```bash
~/.wt/bin/codex-review --stage spec --file ~/.wt/docs/specs/2026-03-13-codex-review-gate-design.md --context ~/.wt/CLAUDE.md --dry-run 2>&1 | grep -c "CLAUDE.md"
```
Expected: At least 1 (CLAUDE.md content included).

- [ ] **Step 5: Test --no-claude-md**

Run:
```bash
~/.wt/bin/codex-review --stage spec --file ~/.wt/CLAUDE.md --context ~/.wt/CLAUDE.md --no-claude-md --dry-run 2>&1 | grep -c "Project Standards"
```
Expected: The Project Standards section should be empty or minimal.

- [ ] **Step 6: Test error handling — missing file, bad stage**

Run:
```bash
~/.wt/bin/codex-review --stage spec --file /nonexistent --context ~/.wt/CLAUDE.md 2>&1; echo "Exit: $?"
~/.wt/bin/codex-review --stage invalid --file ~/.wt/CLAUDE.md 2>&1; echo "Exit: $?"
```
Expected: Error messages, exit code 2.

- [ ] **Step 7: Test ask-codex**

Run:
```bash
~/.wt/bin/ask-codex --prompt "What are the main components of this system?" --file ~/.wt/docs/specs/2026-03-13-codex-review-gate-design.md
```
Expected: Coherent answer.

- [ ] **Step 8: Fix any issues found, commit**

```bash
cd ~/.wt && git add -A bin/ lib/ codex-review-config/ && git commit -m "fix: integration test fixes"
```
(Skip if no changes needed.)
