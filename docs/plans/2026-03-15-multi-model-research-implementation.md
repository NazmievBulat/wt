# Multi-Model Research Workflow Implementation Plan

> **For agentic workers:** REQUIRED: Use superpowers:subagent-driven-development (if subagents available) or superpowers:executing-plans to implement this plan. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Create four Claude Code skills (`/research`, `/deliberate`, `/multi-brainstorming`, `/multi-writing-plans`) that orchestrate dual-model (Claude + Codex) research workflows.

**Architecture:** Skills are markdown prompt files at `~/.claude/skills/<name>/SKILL.md`. They orchestrate by calling the existing `ask` MCP tool (cross-model server) for Codex queries, the `Agent` tool for parallel Claude subagents, and `Bash` for file I/O and ntfy notifications. No new TypeScript code — all orchestration is in skill prompts. Note: the new skills use the MCP `ask` tool directly (not the `~/.wt/bin/ask-codex` shell wrapper used by the older `/ask-codex` skill).

**Tech Stack:** Claude Code skills (markdown), MCP `ask` tool (existing), Bash (file ops, ntfy)

**Spec:** `~/.wt/docs/specs/2026-03-13-multi-model-research-design.md`

---

## File Structure

```
~/.claude/skills/
├── research/
│   └── SKILL.md                    # /research command — fan-out + synthesize + save
├── deliberate/
│   └── SKILL.md                    # /deliberate command — multi-round debate
├── multi-brainstorming/
│   └── SKILL.md                    # brainstorming + /research integration
└── multi-writing-plans/
    └── SKILL.md                    # writing-plans + research file input + codex review gate
```

Output directory:
```
~/.wt/research/                     # created on first use by skills
```

**Responsibilities:**
- `research/SKILL.md` — health check, parallel dispatch (Agent + MCP ask), synthesis, file save, fallback, ntfy
- `deliberate/SKILL.md` — health check, multi-round loop, convergence judgment, transcript save, fallback, ntfy
- `multi-brainstorming/SKILL.md` — copy of superpowers:brainstorming with /research invocation, disposition table
- `multi-writing-plans/SKILL.md` — copy of superpowers:writing-plans with research file input, codex review gate

---

## Chunk 1: Core Skills (research + deliberate)

### Task 1: `/research` Skill

**Files:**
- Create: `~/.claude/skills/research/SKILL.md`

- [ ] **Step 1: Create the skill directory**

```bash
mkdir -p ~/.claude/skills/research
```

- [ ] **Step 2: Write the skill file**

Create `~/.claude/skills/research/SKILL.md` with:

```markdown
---
name: research
description: "Dual-model research — dispatches Claude and Codex in parallel to research a topic, synthesizes findings into a structured report. Use when the user invokes /research or when another skill needs dual-model research."
---

# Research Skill

Dual-model research: dispatch Claude subagent + Codex (via cross-model MCP) in parallel, synthesize findings, save structured report.

## Autonomous Execution

This skill runs WITHOUT user interaction. No prompts, no confirmations. Fire, execute, return results.

## Parameters

Parse from the user's message or from the calling skill:
- **topic** (required) — what to research
- **context** (optional) — additional files or text to include
- **workingDir** (optional, default: ~/monorepo) — Codex execution directory
- **codexRole** (optional, default: researcher) — one of: researcher, skeptic, reviewer
- **timeout** (optional, default: 300) — Codex timeout in seconds

## Step 1: Health Check

Call the cross-model MCP `ask` tool with a lightweight probe:
- prompt: "respond with OK"
- workingDir: {workingDir}
- timeout: 10

If the tool call fails (connection error, tool not found):
1. Send ntfy notification via Bash:
```bash
curl -s -X POST "https://ntfy.sh/$(yq -r '.defaults.ntfy_topic' ~/.wt/codex-review-config/config.yaml)" \
  -H "Title: cross-model server down" \
  -H "Tags: warning" \
  -d "Start manually: cd ~/.wt/mcp/cross-model && npx tsx src/index.ts"
```
2. Set `codex_available = false`, proceed to Step 2 with Claude-only mode.

If the tool returns `CODEX_NETWORK_BLOCKED`:
1. Wait 5 seconds (the server already attempted Zscaler auto-signout)
2. Retry the probe once
3. If still blocked: send ntfy, set `codex_available = false`

## Step 2: Parallel Dispatch

**If codex_available AND Agent tool is available:**

Dispatch BOTH in the same message (parallel execution):

1. **Agent tool** (subagent_type: general-purpose) with this prompt:
```
Research: {topic}

{context if provided}

Instructions:
- Use WebSearch for current state of the art (2025-2026)
- Search GitHub for relevant repos (stars, activity, recent issues)
- If relevant, explore the codebase for existing patterns
- Look up official documentation for libraries/APIs being considered
- For each finding include: name, source (URL), why it's relevant, any concerns
- Rate your overall confidence: high/medium/low
- Return findings as structured markdown with ## headings per finding
```

2. **MCP ask tool** with:
- prompt: (Codex prompt below)
- context: {context if provided}
- workingDir: {workingDir}
- timeout: {timeout}
- reasoningEffort: (omit to use Codex default)

Codex prompt (adjusted by role):
```
Research: {topic}
Role: {codexRole}

{context if provided}

Instructions:
- Search for relevant GitHub repos, implementations, and patterns
- For each finding include: name, source (URL/path), why it's relevant, any concerns
- Rate your overall confidence: high/medium/low
- Focus on 2025-2026 solutions, flag anything outdated
```

**If codex_available but no Agent tool:** Run sequentially — Codex ask first, then do Claude research inline.

**If NOT codex_available:** Do Claude research only (inline or via Agent).

## Step 3: Synthesize

Read both results. Produce a synthesis with these sections:
- **Consensus** — findings both models agree on
- **Disagreements** — where they differ, with each model's reasoning (table format)
- **Key Findings from Claude** — with confidence level and sources
- **Key Findings from Codex** — with confidence level and sources

## Step 4: Save Research File

1. Create output directory: `mkdir -p ~/.wt/research/` (via Bash)
2. Generate filename: `YYYY-MM-DD-<topic-slug>.md` where topic-slug is lowercase, non-alphanumeric replaced with hyphens, max 50 chars
3. Check for collision: if file exists, append `-2`, `-3`, etc.
4. Write the file using the Write tool with this format:

```markdown
---
spec_version: 1
topic: "{topic}"
date: {YYYY-MM-DD}
models: [{claude_model}, {codex_model_from_metadata}]
codex_role: {codexRole}
codex_available: {true|false}
confidence: {overall_confidence}
type: research
rounds: 1
---

# Research: {topic}

## Consensus
{consensus findings}

## Disagreements
| Finding | Claude | Codex |
|---------|--------|-------|
{disagreement rows}

## Key Findings
### From Claude (confidence: {level})
{claude findings with sources}

### From Codex (confidence: {level})
{codex findings with sources}

## Raw Responses
<details>
<summary>Claude's full response</summary>
{claude_raw}
</details>

<details>
<summary>Codex's full response</summary>
{codex_raw}
</details>
```

5. Commit: `cd ~/.wt && git add research/ && git commit -m "research: {topic-slug}"`

## Step 5: Return Results

Present the synthesis to the user (or calling skill). Include the file path:
> Research saved to `~/.wt/research/{filename}`.

Then show the Consensus and Disagreements sections. If called by another skill, return the full synthesis for programmatic use.
```

- [ ] **Step 3: Verify the skill is detected**

```bash
# Start a new Claude Code session and check if /research appears in skill list
# Or simply verify the file exists and has correct frontmatter
head -5 ~/.claude/skills/research/SKILL.md
```

Expected: frontmatter with `name: research` and `description: ...`

- [ ] **Step 4: Commit**

```bash
cd ~/.claude/skills && git init 2>/dev/null; cd ~ && git -C ~/.claude/skills add research/SKILL.md && git -C ~/.claude/skills commit -m "feat: add /research dual-model research skill" 2>/dev/null || true
```

Note: If `~/.claude/skills` is not a git repo, just verify the file is saved. The important thing is the skill file exists at the correct path.

---

### Task 2: `/deliberate` Skill

**Files:**
- Create: `~/.claude/skills/deliberate/SKILL.md`

- [ ] **Step 1: Create the skill directory**

```bash
mkdir -p ~/.claude/skills/deliberate
```

- [ ] **Step 2: Write the skill file**

Create `~/.claude/skills/deliberate/SKILL.md` with:

```markdown
---
name: deliberate
description: "Multi-round debate between Claude and Codex with convergence detection. Use when the user invokes /deliberate or when a skill needs structured debate on a hard question."
---

# Deliberate Skill

Multi-round debate: Claude and Codex take positions, see each other's reasoning, refine over rounds until convergence or impasse.

## Autonomous Execution

This skill runs WITHOUT user interaction during rounds. All decisions are pre-configured at invocation.

## Parameters

- **question** (required) — what to deliberate
- **context** (optional) — additional files or text
- **workingDir** (optional, default: ~/monorepo)
- **rounds** (optional, default: 3, max: 5) — maximum deliberation rounds
- **challenge** (optional, default: false) — if true, Codex plays devil's advocate
- **timeout** (optional, default: 300) — per-round Codex timeout in seconds

## Step 1: Health Check

Same as /research skill — probe the MCP ask tool with "respond with OK".
If unavailable: send ntfy, proceed with Claude-only self-deliberation (argue both sides).

## Step 2: Round 1 — Independent Positions

Dispatch both in parallel (same as /research Step 2):

**Claude subagent prompt:**
```
Question: {question}

{context if provided}

Take a clear position on this question. Support your position with evidence and reasoning.
Structure your response as:
## Position
## Evidence
## Confidence: high/medium/low
## Caveats
```

**Codex prompt (via MCP ask):**
```
Question: {question}
Role: {researcher OR skeptic if challenge mode}

{context if provided}

Take a clear position on this question. Support your position with evidence and reasoning.
Structure your response as:
## Position
## Evidence
## Confidence: high/medium/low
## Caveats
```

If challenge mode: Codex prompt adds: "You are the devil's advocate. Find weaknesses, counterarguments, and risks in the obvious answer."

Record both responses as Round 1.

## Step 3: Rounds 2+ — Cross-Pollination

For each subsequent round:

1. **Claude** receives Codex's previous response. Prompt:
```
You are in round {N} of a deliberation on: {question}

Codex's position from round {N-1}:
{codex_previous_response}

Your position from round {N-1}:
{claude_previous_response}

Review Codex's arguments. Update your position if you find merit in their reasoning.
If you disagree, explain specifically why.
Structure: ## Updated Position, ## Response to Codex, ## Confidence, ## Changed (yes/no and what)
```

2. **Codex** (via MCP ask with `context` containing Claude's previous response):
```
You are in round {N} of a deliberation on: {question}
Role: {role}

Claude's position from round {N-1}:
{claude_previous_response}

Your position from round {N-1}:
{codex_previous_response}

Review Claude's arguments. Update your position if you find merit in their reasoning.
If you disagree, explain specifically why.
Structure: ## Updated Position, ## Response to Claude, ## Confidence, ## Changed (yes/no and what)
```

If challenge mode in round 2+: Codex prompt adds: "Focus on finding weaknesses in Claude's updated position."

Record both responses.

## Step 4: Convergence Check (after each round ≥ 2)

Judge convergence:
- **Converged** — both agree on all major points; remaining differences are minor or phrasing-level → STOP
- **Refining** — at least one changed position or added new evidence → CONTINUE
- **Impasse** — neither changed position; core disagreements stable → STOP

## Step 5: Mid-Deliberation Fallback

If Codex fails during any round after Round 1:
- Note which round it failed
- Continue remaining rounds with Claude only (self-argue both sides)
- Mark degraded rounds in transcript
- Send ntfy: "Codex dropped during round {N}"

## Step 6: Final Synthesis

After stopping (convergence, impasse, or max rounds):

Produce:
- **Final Consensus** — what both agree on after all rounds
- **Remaining Disagreements** — with each model's final reasoning
- **Evolution** — how positions changed round by round
- **Confidence** — overall confidence in the conclusion
- **Recommendation** — Claude's synthesis of the best path forward

## Step 7: Save Deliberation File

1. `mkdir -p ~/.wt/research/` (via Bash)
2. Filename: `YYYY-MM-DD-<question-slug>-deliberation.md` (same slug rules as /research)
3. Write file with this format:

```markdown
---
spec_version: 1
topic: "{question}"
date: {YYYY-MM-DD}
models: [{claude_model}, {codex_model}]
codex_role: {role}
codex_available: {true|false}
confidence: {overall}
type: deliberation
rounds: {actual_rounds_completed}
max_rounds: {configured_max}
challenge_mode: {true|false}
convergence: {converged|impasse|max_rounds}
---

# Deliberation: {question}

## Round 1
### Claude's position
{claude_r1}
### Codex's position
{codex_r1}
### Status: {refining|converged|impasse}

## Round 2
### Claude's position (updated)
{claude_r2}
### Codex's position (updated)
{codex_r2}
### Status: {status}

{...repeat for each round...}

## Final Synthesis
### Consensus
{consensus}
### Remaining Disagreements
{disagreements}
### Evolution
- Round 1: {summary}
- Round 2: {summary}
### Recommendation
{recommendation}
```

4. Commit: `cd ~/.wt && git add research/ && git commit -m "deliberation: {question-slug}"`

## Step 8: Return Results

Present the Final Synthesis to the user. Include file path:
> Deliberation saved to `~/.wt/research/{filename}`.

**Timeout note:** With {rounds} rounds × {timeout}s per round, worst-case is {rounds × timeout}s of Codex time. Factor in Claude processing time too.
```

- [ ] **Step 3: Verify the skill file exists**

```bash
head -5 ~/.claude/skills/deliberate/SKILL.md
```

Expected: frontmatter with `name: deliberate`

- [ ] **Step 4: Commit**

```bash
cd ~ && git -C ~/.claude/skills add deliberate/SKILL.md && git -C ~/.claude/skills commit -m "feat: add /deliberate multi-round debate skill" 2>/dev/null || true
```

---

### Task 3: Integration Test — /research

**Files:** None created — verification task.

- [ ] **Step 1: Start the cross-model MCP server**

```bash
cd ~/.wt/mcp/cross-model && npx tsx src/index.ts &
sleep 3
```

Expected: `[cross-model] MCP server listening on http://127.0.0.1:3456/mcp`

- [ ] **Step 2: Test /research in a new Claude session**

In a separate terminal:
```bash
claude -p "Use the /research skill to research: best MCP server patterns for multi-model orchestration in 2026"
```

Expected:
- Claude invokes the research skill
- Health check passes (MCP server is running)
- Parallel dispatch: Claude subagent researches + Codex asked via MCP
- Synthesis produced with Consensus, Disagreements, Key Findings
- File saved to `~/.wt/research/2026-03-15-best-mcp-server-patterns*.md`

- [ ] **Step 3: Verify the output file**

```bash
ls -la ~/.wt/research/
cat ~/.wt/research/2026-03-15-*.md | head -30
```

Expected: File exists with proper frontmatter (spec_version, topic, models, etc.)

- [ ] **Step 4: Test fallback (server down)**

```bash
pkill -f "tsx src/index.ts"
sleep 2
claude -p "Use the /research skill to research: best testing frameworks for React 2026"
```

Expected: Claude-only result with `codex_available: false` in frontmatter.

- [ ] **Step 5: Stop server and clean up**

```bash
pkill -f "tsx src/index.ts" 2>/dev/null
```

---

## Chunk 2: Composite Skills (multi-brainstorming + multi-writing-plans)

### Task 4: `/multi-brainstorming` Skill

**Files:**
- Create: `~/.claude/skills/multi-brainstorming/SKILL.md`
- Reference: `~/.claude/plugins/cache/claude-plugins-official/superpowers/5.0.2/skills/brainstorming/SKILL.md` (base to copy from)

- [ ] **Step 1: Create the skill directory**

```bash
mkdir -p ~/.claude/skills/multi-brainstorming
```

- [ ] **Step 2: Read the base brainstorming skill**

Read the full base skill at `~/.claude/plugins/cache/claude-plugins-official/superpowers/5.0.2/skills/brainstorming/SKILL.md` (165 lines). Copy the entire content verbatim, then apply the modifications listed in Step 3.

- [ ] **Step 3: Write the modified skill file**

Create `~/.claude/skills/multi-brainstorming/SKILL.md`. The implementer MUST copy the full base brainstorming skill and apply ONLY these targeted modifications:

**Modification A — Frontmatter (lines 1-3):**

Replace:
```yaml
---
name: brainstorming
description: "You MUST use this before any creative work..."
---
```
With:
```yaml
---
name: multi-brainstorming
description: "Brainstorming with dual-model research — invokes /research to get Claude + Codex perspectives before design. Use for any creative work that benefits from a second opinion."
---
```

**Modification B — Title (line 6):**

Change: `# Brainstorming Ideas Into Designs`
To: `# Multi-Model Brainstorming`

Add after the first paragraph: `This skill extends the base brainstorming workflow by invoking the /research skill for dual-model (Claude + Codex) research before the design phase. All findings are tracked through a disposition table.`

**Modification C — Checklist (lines 22-32):**

Replace the 9-item checklist with this 12-item checklist:
```markdown
You MUST create a task for each of these items and complete them in order:

1. **Explore project context** — check files, docs, recent commits
2. → **Invoke /research** — call the /research skill on the topic. This runs autonomously (no user interaction). Saves findings to `~/.wt/research/`.
3. → **Present research findings** — show the user: consensus, disagreements, key findings from both Claude and Codex. Nothing from the research phase should be lost.
4. **Offer visual companion** (if topic will involve visual questions) — this is its own message, not combined with a clarifying question. See the Visual Companion section below.
5. **Ask clarifying questions** — one at a time, understand purpose/constraints/success criteria
6. **Propose 2-3 approaches** — with trade-offs and your recommendation. **Must reference research findings by name.**
7. **Present design** — in sections scaled to their complexity, get user approval after each section. **Each section should map to research findings where applicable.**
8. → **Disposition table** — present a table accounting for EVERY finding from the research file:
   - **Adopted** — included in design, cite which section
   - **Skipped** — not included, explain why
   - **Deferred** — good idea, save for later iteration
   This is a **HARD GATE** — design is NOT complete until every research finding is accounted for.
9. **Write design doc** — save to `docs/superpowers/specs/YYYY-MM-DD-<topic>-design.md` and commit. **Link the research file as a source in the spec frontmatter.**
10. **Spec review loop** — dispatch spec-document-reviewer subagent with precisely crafted review context; fix issues and re-dispatch until approved (max 5 iterations, then surface to human)
11. **User reviews written spec** — ask user to review the spec file before proceeding
12. **Transition to implementation** — invoke writing-plans or multi-writing-plans skill to create implementation plan
```

**Modification D — Process Flow diagram (lines 36-67):**

Replace the `dot` digraph with this updated version that includes the new steps:
```dot
digraph brainstorming {
    "Explore project context" [shape=box];
    "Invoke /research\n(autonomous)" [shape=box, style=filled, fillcolor=lightyellow];
    "Present research findings" [shape=box, style=filled, fillcolor=lightyellow];
    "Visual questions ahead?" [shape=diamond];
    "Offer Visual Companion\n(own message, no other content)" [shape=box];
    "Ask clarifying questions" [shape=box];
    "Propose 2-3 approaches\n(reference research)" [shape=box];
    "Present design sections" [shape=box];
    "User approves design?" [shape=diamond];
    "Disposition table\n(HARD GATE)" [shape=box, style=filled, fillcolor=lightyellow];
    "Write design doc\n(link research file)" [shape=box];
    "Spec review loop" [shape=box];
    "Spec review passed?" [shape=diamond];
    "User reviews spec?" [shape=diamond];
    "Invoke writing-plans skill" [shape=doublecircle];

    "Explore project context" -> "Invoke /research\n(autonomous)";
    "Invoke /research\n(autonomous)" -> "Present research findings";
    "Present research findings" -> "Visual questions ahead?";
    "Visual questions ahead?" -> "Offer Visual Companion\n(own message, no other content)" [label="yes"];
    "Visual questions ahead?" -> "Ask clarifying questions" [label="no"];
    "Offer Visual Companion\n(own message, no other content)" -> "Ask clarifying questions";
    "Ask clarifying questions" -> "Propose 2-3 approaches\n(reference research)";
    "Propose 2-3 approaches\n(reference research)" -> "Present design sections";
    "Present design sections" -> "User approves design?";
    "User approves design?" -> "Present design sections" [label="no, revise"];
    "User approves design?" -> "Disposition table\n(HARD GATE)" [label="yes"];
    "Disposition table\n(HARD GATE)" -> "Write design doc\n(link research file)";
    "Write design doc\n(link research file)" -> "Spec review loop";
    "Spec review loop" -> "Spec review passed?";
    "Spec review passed?" -> "Spec review loop" [label="issues found,\nfix and re-dispatch"];
    "Spec review passed?" -> "User reviews spec?" [label="approved"];
    "User reviews spec?" -> "Write design doc\n(link research file)" [label="changes requested"];
    "User reviews spec?" -> "Invoke writing-plans skill" [label="approved"];
}
```

**Modification E — After "The terminal state" paragraph (line 69):**

Change: `The ONLY skill you invoke after brainstorming is writing-plans.`
To: `The ONLY skill you invoke after brainstorming is writing-plans or multi-writing-plans.`

**Modification F — In "After the Design > Documentation" section (line 114):**

After `Commit the design document to git`, add:
```markdown
- If /research was invoked, add a `research_source:` field to the spec frontmatter pointing to the research file path
```

**ALL OTHER CONTENT remains unchanged** — HARD-GATE block, Anti-Pattern section, The Process section, Design for isolation, Working in existing codebases, Key Principles, Visual Companion section, Spec Review Loop, User Review Gate.

- [ ] **Step 4: Verify the skill file**

```bash
head -5 ~/.claude/skills/multi-brainstorming/SKILL.md
grep -c "disposition" ~/.claude/skills/multi-brainstorming/SKILL.md
grep -c "/research" ~/.claude/skills/multi-brainstorming/SKILL.md
grep "Invoke /research" ~/.claude/skills/multi-brainstorming/SKILL.md
```

Expected: frontmatter with `name: multi-brainstorming`, at least 2 mentions of "disposition", multiple mentions of "/research", the "Invoke /research" step present in the checklist.

- [ ] **Step 5: Verify file is saved**

```bash
wc -l ~/.claude/skills/multi-brainstorming/SKILL.md
```

Expected: approximately 190-210 lines (165 base + ~30-40 lines of modifications).

---

### Task 5: `/multi-writing-plans` Skill

**Files:**
- Create: `~/.claude/skills/multi-writing-plans/SKILL.md`
- Reference: `~/.claude/plugins/cache/claude-plugins-official/superpowers/5.0.2/skills/writing-plans/SKILL.md` (base to copy from)

- [ ] **Step 1: Create the skill directory**

```bash
mkdir -p ~/.claude/skills/multi-writing-plans
```

- [ ] **Step 2: Read the base writing-plans skill**

Read the full base skill at `~/.claude/plugins/cache/claude-plugins-official/superpowers/5.0.2/skills/writing-plans/SKILL.md` (148 lines). Copy the entire content verbatim, then apply the modifications listed in Step 3.

- [ ] **Step 3: Write the modified skill file**

Create `~/.claude/skills/multi-writing-plans/SKILL.md`. Apply ONLY these targeted modifications to the base:

**Modification A — Frontmatter (lines 1-3):**

Replace:
```yaml
---
name: writing-plans
description: Use when you have a spec or requirements for a multi-step task, before touching code
---
```
With:
```yaml
---
name: multi-writing-plans
description: "Write implementation plans with research context and dual review gates (plan-document-reviewer + Codex). Use when you have a spec plus a /research output file."
---
```

**Modification B — Title (line 7):**

Change: `# Writing Plans`
To: `# Multi-Model Writing Plans`

**Modification C — New section after "Overview" (after line 19):**

Insert:
```markdown
## Research Context

If a research file is available (from a prior `/research` or `/multi-brainstorming` session):

1. **Read the research file** — the user provides a path like `~/.wt/research/YYYY-MM-DD-<topic>.md`
2. **Extract plan context:**
   - Research **consensus** items become plan **assumptions** — note them in the plan header
   - Research **disagreements** become items the plan should **address or acknowledge**
   - Research **key findings** inform task design and technology choices
3. **Per-task research references:** Each task in the plan should note which research findings it addresses (if applicable), linking back to the research file by section heading. Example: `(ref: Research consensus #3 — "Auth.js v5 has native App Router support")`

If no research file is available, proceed as the base writing-plans skill.
```

**Modification D — Plan Review Loop (lines 113-130):**

After the existing text `3. If ✅ Approved: proceed to next chunk (or execution handoff if last chunk)`, insert:

```markdown
4. **Codex review gate (additional):** After the plan-document-reviewer approves a chunk, run an additional review via the `/codex-review` skill (invoke using the `Skill` tool with `skill: "codex-review"`). The codex-review skill will review the chunk as a `plan` stage artifact. Both the plan-document-reviewer AND the Codex review must pass before proceeding to the next chunk.
   - If Codex review finds issues: fix them, re-run BOTH reviewers
   - If Codex is unavailable (MCP server down): skip the Codex gate with a warning, proceed with plan-document-reviewer approval only
```

**ALL OTHER CONTENT remains unchanged** — Scope Check, File Structure, Bite-Sized Task Granularity, Plan Document Header, Task Structure, Remember section, Execution Handoff.

- [ ] **Step 4: Verify the skill file**

```bash
head -5 ~/.claude/skills/multi-writing-plans/SKILL.md
grep -c "researchFile\|research file\|Research Context" ~/.claude/skills/multi-writing-plans/SKILL.md
grep -c "codex-review" ~/.claude/skills/multi-writing-plans/SKILL.md
grep "Per-task research references" ~/.claude/skills/multi-writing-plans/SKILL.md
```

Expected: frontmatter with `name: multi-writing-plans`, multiple mentions of research, at least 1 mention of codex-review, the per-task research references instruction present.

- [ ] **Step 5: Verify file is saved**

```bash
wc -l ~/.claude/skills/multi-writing-plans/SKILL.md
```

Expected: approximately 170-185 lines (148 base + ~25-35 lines of modifications).

---

### Task 6: Manual Integration Test — /research + /multi-brainstorming

**Files:** None — manual verification task.

Note: `/multi-brainstorming` is interactive (asks clarifying questions, presents design for approval). It cannot be tested with `claude -p`. This is a manual test.

- [ ] **Step 1: Start the cross-model MCP server**

```bash
cd ~/.wt/mcp/cross-model && npx tsx src/index.ts &
sleep 3
```

Expected: `[cross-model] MCP server listening on http://127.0.0.1:3456/mcp`

- [ ] **Step 2: Test /research standalone (automatable)**

```bash
claude -p "Use the /research skill to research: best patterns for multi-model AI orchestration in 2026. Use workingDir ~/monorepo."
```

Expected:
- Health check passes
- Parallel dispatch: Claude subagent + Codex via MCP
- Synthesis with Consensus, Disagreements, Key Findings
- File saved to `~/.wt/research/2026-03-15-best-patterns*.md`

- [ ] **Step 3: Validate research output file**

```bash
ls ~/.wt/research/2026-03-15-*.md
# Check frontmatter
head -15 ~/.wt/research/2026-03-15-*.md
# Check required sections
grep "## Consensus" ~/.wt/research/2026-03-15-*.md
grep "## Disagreements" ~/.wt/research/2026-03-15-*.md
grep "## Key Findings" ~/.wt/research/2026-03-15-*.md
grep "spec_version:" ~/.wt/research/2026-03-15-*.md
grep "codex_available:" ~/.wt/research/2026-03-15-*.md
```

Expected: All sections and frontmatter fields present.

- [ ] **Step 4: Test /research fallback (server down)**

```bash
pkill -f "tsx src/index.ts"; sleep 2
claude -p "Use the /research skill to research: best testing frameworks for React 2026"
```

Expected: Claude-only result with `codex_available: false` in frontmatter. Ntfy notification sent (check phone/ntfy app).

- [ ] **Step 5: Test /multi-brainstorming (manual, interactive)**

Start the MCP server again, then in a new interactive Claude session:
```bash
cd ~/.wt/mcp/cross-model && npx tsx src/index.ts &
sleep 3
claude
```

In the interactive session, type: `/multi-brainstorming`
Then provide a topic when prompted: "Adding a notification system to a Next.js app"

Manually verify during the session:
- [ ] Research runs autonomously (no prompts to you during research phase)
- [ ] Research findings are presented before clarifying questions
- [ ] Approaches reference research findings
- [ ] Disposition table appears and accounts for every research finding
- [ ] Design doc links research file in frontmatter

Note: Zscaler retry path is tested by the existing cross-model MCP server unit tests. No need to simulate here.

- [ ] **Step 6: Clean up**

```bash
pkill -f "tsx src/index.ts" 2>/dev/null
```

---

### Task 7: Update Spec File Paths

**Files:**
- Modify: `~/.wt/docs/specs/2026-03-13-multi-model-research-design.md`

- [ ] **Step 1: Update file paths in spec**

The spec references `~/.wt/skills/` but the actual location is `~/.claude/skills/<name>/SKILL.md`. Update:
- Section 2: `~/.wt/skills/research.md` → `~/.claude/skills/research/SKILL.md`
- Section 3: `~/.wt/skills/deliberate.md` → `~/.claude/skills/deliberate/SKILL.md`
- Section 4: `~/.wt/skills/multi-brainstorming.md` → `~/.claude/skills/multi-brainstorming/SKILL.md`
- Section 5: `~/.wt/skills/multi-writing-plans.md` → `~/.claude/skills/multi-writing-plans/SKILL.md`
- Section 5: `~/.wt/skills/codex-review.md` → `~/.claude/skills/codex-review/SKILL.md` (invoked via `Skill` tool, not Bash)
- Section 9: Update the entire file structure tree to use `~/.claude/skills/` paths

- [ ] **Step 2: Commit**

```bash
cd ~/.wt && git add docs/specs/ && git commit -m "docs: update skill file paths to ~/.claude/skills/ convention"
```
