# Codex Review Gate System — Design Spec

**Date:** 2026-03-13
**Status:** Approved (spike on `codex exec` output parsing required before implementation)

## Goal

Add automated Codex-powered review loops to the development workflow. Codex acts as an independent reviewer at every stage (spec, plan, code), catching blind spots that Claude's self-review misses. The system runs fully unattended — Claude fixes issues, Codex re-reviews, up to 5 iterations — and alerts the user via ntfy.sh only when stuck.

## Prerequisites

- **Codex CLI** with active OpenAI subscription — `npm install -g @openai/codex` or equivalent
- **Superpowers plugin** installed in Claude Code — the `/codex-writing-plans`, `/codex-executing-plans`, and `/codex-subagent-dev` skills are duplicates of superpowers skills with Codex gates added. The superpowers plugin (`claude-plugins-official/superpowers`) must be installed for the base skill behavior to reference.
- **yq** — `brew install yq`
- **jq** — `brew install jq`
- **curl** — pre-installed on macOS

## Architecture

Two shell scripts provide the execution layer. YAML config and markdown prompt templates define the review behavior. Five Claude Code skills wire everything into the workflow. Original superpowers skills are never modified.

### Chain Review Pattern

At each stage gate:
1. Claude produces artifact (spec, plan chunk, or code)
2. Claude self-reviews using existing superpowers reviewer (unchanged)
3. Self-review passes → Codex reviews artifact against context
4. If Codex approves → proceed to next stage
5. If Codex finds issues → Claude fixes → Codex re-reviews
6. Max 5 fix-review loops → ntfy.sh alert → pause for human

### Context Awareness

Codex never reviews in isolation. Context grows incrementally:

| Stage | Artifact | Context |
|-------|----------|---------|
| Spec review | spec doc | requirements, project README |
| Plan review | plan chunk | approved spec |
| Code review (task N) | task N changed files | plan + spec + all prior tasks' code |

### CLAUDE.md as Source of Truth

Both scripts auto-discover and prepend the CLAUDE.md chain so Codex reviews against the same project standards Claude follows:
1. `~/.claude/CLAUDE.md` (user-level, skipped if missing)
2. Project root `CLAUDE.md` (repo conventions, skipped if missing)
3. App-specific `CLAUDE.md` (walked up from artifact path, skipped if missing)

All paths are optional — the script silently skips any that don't exist. Override with `--no-claude-md` to skip discovery entirely.

### Fix-and-Retry Loop Protocol

The loop is cooperative: Claude drives it, the script handles one review call at a time.

```
Claude calls: codex-review --stage X --file artifact --context spec,plan --iteration 1
  ↓
Script returns JSON: { status: "issues", findings: [...] }
  ↓
Claude reads findings, applies fixes to the artifact files
  ↓
Claude calls: codex-review --stage X --file artifact --context spec,plan --iteration 2
  ↓
Script returns JSON: { status: "approved" }  →  Claude proceeds
  ...or { status: "issues" } again  →  Claude fixes again
  ...or iteration == max  →  script returns { status: "exhausted" }, sends ntfy.sh
```

**How Claude fixes:** The skill instructions tell Claude to:
1. Parse the `findings` array from the JSON output
2. For each finding, identify the file and location referenced
3. Apply the fix (edit code, rewrite plan section, update spec)
4. Re-run tests/validation if applicable (code stage only)
5. Call `codex-review` again with `--iteration` incremented

Claude treats Codex findings the same way it treats reviewer subagent findings in the existing superpowers flow — as actionable feedback to address, not suggestions to consider.

## Components

### 1. `codex-review` Shell Script

**Location:** `~/.wt/bin/codex-review`

**Purpose:** Execute a single Codex review call. Claude drives the loop externally.

**Interface:**
```bash
codex-review \
  --stage spec|plan|code \
  --file <path> [--file <path>] \
  --context <path> [--context <path>] \
  --iteration 1 \
  --max-iterations 5 \
  --ntfy-topic codex-review \
  [--no-claude-md] \
  [--dry-run]
```

- `--file` accepts multiple values via repeated flags. Each is a file path (not a directory).
- `--context` accepts files or directories. Directories are walked recursively, including only source files (`.ts`, `.tsx`, `.js`, `.jsx`, `.py`, `.md`, `.yaml`, `.json`). Each file is prefixed with a `--- <filepath> ---` header when concatenated.
- `--dry-run` prints the assembled prompt to stdout without calling Codex (for testing/iteration).

**Behavior per call:**
1. Auto-discover and load CLAUDE.md chain (each path optional, skipped if missing)
2. Load stage-specific prompt template from config
3. Read all `--file` paths, concatenate with headers
4. Read all `--context` paths (files directly, directories recursively with extension filter)
5. Substitute placeholders in template with `sed` (simple `{{key}}` → content replacement)
6. If `--dry-run`: print assembled prompt, exit 0
7. Run `codex exec --sandbox read-only --ephemeral` with assembled prompt, timeout 120s
8. Parse Codex response — two strategies determined by spike:
   - **Preferred:** `codex exec --output-schema schema.json` for structured JSON (schema defines `{status, findings, summary}`)
   - **Fallback:** Parse free-text for `APPROVED` / `ISSUES FOUND` markers if `--output-schema` is unreliable
9. Construct JSON output
10. On iteration == max-iterations with issues → `curl` ntfy.sh alert
11. On error → `curl` ntfy.sh alert

**Output (JSON to stdout):**
```json
{
  "status": "approved|issues|exhausted|error",
  "iteration": 1,
  "findings": ["finding 1", "finding 2"],
  "summary": "Brief summary of review result"
}
```

**Exit codes:** `0` = approved, `1` = issues found, `2` = error/exhausted

**Error handling:**
- **Timeout:** `codex exec` is wrapped with a 120s timeout (configurable). Timeout → `status: "error"`, ntfy.sh alert with "Codex timed out".
- **Non-zero exit from Codex:** Captured stderr, included in `status: "error"` response. Distinct from "issues found" (which is a successful Codex call that found problems).
- **Unparseable output:** If Codex returns text that can't be parsed into approved/issues, treat as `status: "error"` with the raw output in `summary`. Don't guess.
- **Transient errors (network):** No automatic retry — return error, let Claude/skill decide. Keeps the script stateless.
- **Auth errors:** Detected by checking Codex stderr for "authentication" or "unauthorized". Ntfy.sh alert includes "Check Codex CLI auth".

**Context budget:** When `--context` includes directories, the script enforces a 50,000-line cap. If exceeded, files are included in priority order:
1. Files in the same directory as `--file` paths
2. Files one level up from `--file` paths
3. Remaining files alphabetically
Truncation adds a `[CONTEXT TRUNCATED — 50k line limit]` marker. For monorepo-sized dirs, use explicit `--context` paths instead of passing a root `src/` directory.

### 2. `ask-codex` Shell Script

**Location:** `~/.wt/bin/ask-codex`

**Purpose:** One-shot question to Codex with optional file/directory context.

**Interface:**
```bash
ask-codex \
  --prompt "Is this architecture feasible?" \
  [--file <file>] \
  [--context <file-or-dir>] \
  [--no-claude-md]
```

**Behavior:**
1. Auto-discover and load CLAUDE.md chain (shared logic with `codex-review`)
2. Assemble prompt with optional file + context content
3. Run `codex exec --sandbox read-only`
4. Return Codex's response to stdout (plain text)

No loop, no iteration tracking, no ntfy.sh. Single call.

**Error handling:** Timeout (120s) and auth errors print to stderr and exit non-zero. No ntfy.sh — errors are visible inline since this is interactive use.

**Shared code:** Both scripts source a common `~/.wt/lib/codex-common.sh` for CLAUDE.md discovery, file reading with headers, directory walking, and context assembly.

### 3. YAML Config

**Location:** `~/.wt/codex-review-config/config.yaml`

```yaml
defaults:
  max_iterations: 5
  ntfy_topic: codex-review
  timeout_seconds: 120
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
```

### 4. Prompt Templates

**Location:** `~/.wt/codex-review-config/prompts/`

**Substitution mechanism:** Template is split into sections (header, artifact slot, context slot, criteria). The script concatenates sections with dynamic content in between — no find-and-replace, no escaping issues. The `{{key}}` markers in the template files are section boundaries, not sed targets.

Each template is a markdown file with these placeholders:
- `{{claude_md_content}}` — auto-discovered CLAUDE.md chain (may be empty)
- `{{artifact_content}}` — the file(s) being reviewed, each with `--- filepath ---` header
- `{{context_content}}` — spec, plan, prior code, each with `--- filepath ---` header
- `{{stage}}` — spec, plan, or code

**Prompt structure (all stages):**
```markdown
## Project Standards
{{claude_md_content}}

## Your Role
You are a {{stage}} reviewer. Review the artifact below against the context provided.

## Artifact Under Review
{{artifact_content}}

## Context
{{context_content}}

## Review Criteria
[stage-specific criteria — see below]

## Output Format
If everything looks good, respond with exactly: APPROVED

If you find issues, respond with:
ISSUES FOUND
- [issue 1: description with file/line reference]
- [issue 2: description with file/line reference]

SUMMARY: [one sentence overall assessment]
```

**Stage-specific criteria:**
- **spec.md:** Completeness, feasibility, clarity, YAGNI, no TODOs/TBDs, clear boundaries
- **plan.md:** Spec alignment, task granularity, correct file paths, complete code, TDD adherence
- **code.md:** Correctness, spec/plan alignment, no regressions, test coverage, integration with prior code

### 5. Skills

All skills live in `~/.claude/skills/`. Each is a standalone SKILL.md file.

#### `/codex-review` — Ad-hoc Review

**Location:** `~/.claude/skills/codex-review/SKILL.md`

**Trigger:** User invokes `/codex-review` or asks to review something with Codex.

**Behavior:**
1. Determine what to review (from user request or current context)
2. Determine context (find spec/plan in `docs/superpowers/specs/` or `plans/`)
3. Determine stage (spec, plan, or code)
4. Run fix-review loop:
   - Call `codex-review` script via Bash tool
   - Parse JSON output
   - If `status: "issues"`: read `findings`, apply fixes to referenced files, increment iteration, call again
   - If `status: "approved"`: report success
   - If `status: "exhausted"` or `"error"`: report to user, stop
5. Report result

#### `/ask-codex` — General Purpose Question

**Location:** `~/.claude/skills/ask-codex/SKILL.md`

**Trigger:** User invokes `/ask-codex`, or during brainstorming/research when a second opinion is useful.

**Behavior:**
1. Take user's question (or infer from context)
2. Optionally attach relevant files for context
3. Call `ask-codex` script via Bash tool
4. Present Codex's response

#### `/codex-writing-plans` — Plan Writing with Codex Review

**Location:** `~/.claude/skills/codex-writing-plans/SKILL.md`

**Based on:** superpowers:writing-plans (duplicated with Codex gates, original not modified)

**Additions:**
- After each plan chunk passes Claude's self-review (plan-document-reviewer):
  - Call `codex-review --stage plan --file <chunk-file> --context <spec-file>`
  - If `status: "issues"`: fix chunk based on findings, re-call with incremented iteration
  - Up to 5 loops. If exhausted: ntfy.sh alert fires, pause for human.

#### `/codex-executing-plans` — Plan Execution with Codex Review

**Location:** `~/.claude/skills/codex-executing-plans/SKILL.md`

**Based on:** superpowers:executing-plans (duplicated with Codex gates, original not modified)

**Additions:**
- After each task passes Claude's self-review:
  - Call `codex-review --stage code --file <changed-file-1> --file <changed-file-2> --context <plan-file> <spec-file> <src-dir>`
  - Context includes all prior tasks' code (incremental — grows each task)
  - If `status: "issues"`: fix code based on findings, re-run tests, re-call with incremented iteration
  - Up to 5 loops. If exhausted: ntfy.sh alert, pause for human.

#### `/codex-subagent-dev` — Subagent Development with Codex Review

**Location:** `~/.claude/skills/codex-subagent-dev/SKILL.md`

**Based on:** superpowers:subagent-driven-development (duplicated with Codex gates, original not modified)

**Additions:**
- Third review stage per task (after Claude's spec compliance + code quality reviews):
  - Call `codex-review --stage code --file <changed-files> --context <plan> <spec> <src/>`
  - Same incremental context as codex-executing-plans
  - If `status: "issues"`: Claude fixes, Codex re-reviews (up to 5 loops)
  - If exhausted: ntfy.sh alert, pause for human.

## File Layout

```
~/.wt/
├── bin/
│   ├── codex-review             # Review shell script
│   └── ask-codex                # One-shot question script
├── lib/
│   └── codex-common.sh          # Shared: CLAUDE.md discovery, file reading, context assembly
├── codex-review-config/
│   ├── config.yaml              # Settings + stage definitions
│   └── prompts/
│       ├── spec.md              # Spec review criteria template
│       ├── plan.md              # Plan review criteria template
│       └── code.md              # Code review criteria template
└── docs/specs/
    └── 2026-03-13-codex-review-gate-design.md  # This file

~/.claude/skills/
├── codex-review/SKILL.md
├── ask-codex/SKILL.md
├── codex-writing-plans/SKILL.md
├── codex-executing-plans/SKILL.md
└── codex-subagent-dev/SKILL.md
```

## Notifications

**ntfy.sh** for all blockers:
- Review loop exhausted (5 iterations, still failing)
- Codex error (auth failure, timeout, network)
- Topic configurable in `config.yaml`

**Notification payload:**
```
Title: Codex Review [STAGE] - [STATUS]
Body: [summary of what failed, which file, iteration count]
Tags: warning (exhausted), rotating_light (error)
```

## Non-Goals

- No modification of original superpowers skills
- No git integration in the review script (file paths only)
- No model configuration (uses Codex CLI defaults)
- No use of `codex review` subcommand — it is git-diff oriented and does not support reviewing arbitrary file sets against custom context documents (specs, plans). `codex exec` provides the flexibility needed for custom prompt templates and structured output.
- No Telegram/Slack (ntfy.sh only)
- No CI/CD integration (local workflow only)

## Spike Required Before Implementation

Before writing the implementation plan, run a quick spike to resolve output parsing:

1. Call `codex exec --sandbox read-only "Review this code: $(cat some-file.ts). If good say APPROVED. If issues say ISSUES FOUND followed by a list."`
2. Verify the `APPROVED` / `ISSUES FOUND` text markers are reliably present in output
3. Test with `--json` flag to see if structured output is usable
4. Test with `--output-schema` if available in current Codex version
5. Document the chosen parsing approach
6. Also test `codex review` subcommand — verify it cannot accept custom context files (if it can, it may be simpler for the code stage)
7. Test `--ephemeral` flag to confirm it avoids persisting session files

This spike determines the parsing strategy for `codex-review` and should take ~15 minutes.
