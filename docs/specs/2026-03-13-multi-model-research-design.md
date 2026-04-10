# Multi-Model Research Workflow — Design Spec

**Goal:** Three-tier dual-model (Claude + Codex) command system for research, deliberation, and brainstorming — fully autonomous, with structured output files, fallback handling, and ntfy escalation.

**Dependencies:**
- `cross-model` MCP server (`~/.wt/mcp/cross-model/`) — provides `ask` tool for Codex queries
- `ntfy.sh` — push notifications for non-blocking error escalation
- `~/.wt/codex-review-config/config.yaml` — shared config (ntfy topic, timeouts)

**Research sources:**
- [PAL MCP Server](https://github.com/BeehiveInnovations/pal-mcp-server) — conversation threading, challenge mode
- [Roundtable](https://github.com/askbudi/roundtable) — parallel fan-out, shared context, response synthesis
- [AI Counsel](https://github.com/blueman82/ai-counsel) — multi-round deliberation, convergence detection, evidence-based grounding, decision memory
- Codex research session (2026-03-13) — role templates, fallback routing, provenance tracking, health checks

---

## 1. Three-Tier Command Architecture

```
/ask-codex             → Single query to Codex (exists, no changes)
/research <topic>      → Fan-out to both + synthesize + save (new)
/deliberate <question> → Multi-round debate + converge + save (new)
```

All three are **skills** (not MCP tools). The MCP server stays a dumb Codex bridge. Skills handle orchestration, synthesis, and file I/O.

Both `/research` and `/deliberate` are:
- Invocable directly by the user as slash commands
- Callable programmatically by other skills (e.g., `/multi-brainstorming` calls `/research`)

---

## 2. `/research` Skill

**File:** `~/.claude/skills/research/SKILL.md`

**Parameters:**
| Param | Required | Default | Description |
|-------|----------|---------|-------------|
| `topic` | yes | — | What to research |
| `context` | no | — | Additional files/text |
| `workingDir` | no | `~/monorepo` | Codex execution directory |
| `codexRole` | no | `researcher` | One of: `researcher`, `skeptic`, `reviewer` |
| `timeout` | no | 300s | Codex timeout |

**Flow:**

1. **Health check** — call the `ask` MCP tool with a lightweight probe (`prompt: "respond with OK", timeout: 10`). If the tool call fails with a connection error, the MCP server is unavailable. The skill cannot auto-start the server — note it in the output and send ntfy: `Bash: curl -s -X POST "https://ntfy.sh/${topic}" -H "Title: cross-model server down" -d "Start manually: cd ~/.wt/mcp/cross-model && npx tsx src/index.ts"`. Read ntfy topic from config: `Bash: yq -r '.defaults.ntfy_topic' ~/.wt/codex-review-config/config.yaml`.
2. **Parallel dispatch** via `Agent` tool (subagent_type: general-purpose):
   - **Claude subagent** (launched via `Agent` tool) — web search, GitHub search, codebase exploration, documentation lookup. Returns structured findings with sources.
   - **Codex via `ask` MCP tool** (called directly, runs in parallel with the subagent) — same topic, role-framed prompt. Can read files and search code in `workingDir`. Returns structured findings with sources.
   - Both are dispatched in the same message (parallel `Agent` + MCP tool call). Claude's main thread waits for both to return.
   - **If subagents are unavailable** (no `Agent` tool): run sequentially — Codex `ask` first, then Claude does its own research inline.
3. **Synthesis** — Claude (main thread) reads both results, produces:
   - Consensus (what both agree on)
   - Disagreements (with each model's reasoning)
   - Confidence per finding (high/medium/low)
   - Sources (URL, file path, repo — attributed to which model)
4. **Fallback** — if Codex unavailable: Claude-only result, `codex_available: false` in frontmatter, ntfy notification
5. **Save** — write to `~/.wt/research/YYYY-MM-DD-<topic-slug>.md`
6. **Return** synthesis + file path

**Autonomous:** No user interaction during execution. Errors degrade gracefully with ntfy notification.

### Research Protocol

**Claude's research activities:**
- Web search for current state of the art
- GitHub search for relevant repos (stars, activity, issues)
- Codebase exploration if relevant (existing patterns, dependencies in workingDir)
- Documentation lookup for libraries/APIs being considered

**Codex's research activities (via prompt framing):**
- Independent fact-finding with access to `workingDir` files
- Role-specific behavior:
  - `researcher` — broad search, different angles than Claude might take
  - `skeptic` — find counterarguments, abandoned projects, known issues, risks
  - `reviewer` — evaluate common recommendations critically, check for bias

**Both produce structured findings:**
- What they found
- Where they found it (URL, file path, repo)
- Confidence level (high/medium/low)
- Caveats or risks

**Codex prompt template:**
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

**Claude subagent prompt template:**
```
Research: {topic}

{context if provided}

Instructions:
- Use WebSearch for current state of the art (2025-2026)
- Search GitHub for relevant repos (stars, activity, recent issues)
- If workingDir is relevant, explore the codebase for existing patterns
- Look up official documentation for libraries/APIs being considered
- For each finding include: name, source (URL), why it's relevant, any concerns
- Rate your overall confidence: high/medium/low
- Return findings as structured markdown with ## headings per finding
```

### Role usage guide

| Context | Recommended `codexRole` |
|---------|------------------------|
| `/research` (default) | `researcher` — broad, independent fact-finding |
| `/research` for evaluating a decision | `skeptic` — find counterarguments, risks |
| `/research` for reviewing a proposal | `reviewer` — evaluate critically |
| `/deliberate` (default) | `researcher` |
| `/deliberate --challenge` | `skeptic` (auto-set by challenge flag) |
| Called by `/multi-brainstorming` | `researcher` |

---

## 3. `/deliberate` Skill

**File:** `~/.claude/skills/deliberate/SKILL.md`

**Parameters:**
| Param | Required | Default | Description |
|-------|----------|---------|-------------|
| `question` | yes | — | What to deliberate |
| `context` | no | — | Additional files/text |
| `workingDir` | no | `~/monorepo` | Codex execution directory |
| `rounds` | no | 3 | Max rounds (1-5) |
| `challenge` | no | false | Enable challenge mode (Codex argues against Claude) |
| `timeout` | no | 300s | Per-round Codex timeout |

**Flow:**

1. **Health check** — same as `/research`
2. **Round 1** — parallel fan-out, both answer independently (same as research)
3. **Round 2+** — each model sees the other's previous answer:
   - Claude receives Codex's previous response in context
   - Codex receives Claude's previous response via `ask` tool's `context` field
   - If `challenge: true`: Codex prompt explicitly asks to find weaknesses in Claude's position
4. **After each round** — Claude judges convergence using these criteria:
   - **Converged** — both models agree on all major points; remaining differences are minor or phrasing-level → stop
   - **Refining** — at least one model changed its position or added new evidence since last round → next round
   - **Impasse** — neither model changed position since last round; core disagreements are stable → stop
5. **Stop** on convergence, impasse, or max rounds
6. **Final synthesis** — structured output with per-round evolution, final consensus/disagreements, confidence, sources
7. **Mid-deliberation fallback** — if Codex drops during round N: complete with Claude only, note which rounds had both models
8. **Save** — full transcript to `~/.wt/research/YYYY-MM-DD-<topic-slug>-deliberation.md`
9. **Return** final synthesis + file path

**Autonomous:** No user interaction during rounds. Ntfy on failures.

**Timeout note:** The `timeout` parameter is per-round Codex timeout. A 3-round deliberation with 300s timeout means up to 900s (15 min) of Codex time, plus Claude's processing. A 5-round deliberation could take up to 25 min worst-case. Users should be aware of this when setting `rounds`.

---

## 4. `/multi-brainstorming` Skill

**File:** `~/.claude/skills/multi-brainstorming/SKILL.md`

**Base:** Copy of `superpowers:brainstorming` with the following additions. Does NOT replace the original — user chooses which to invoke.

**Complete checklist** (inherited steps marked, new steps marked with →):

1. **Explore project context** (inherited unchanged)
2. → **Invoke `/research`** on the topic — runs autonomously, saves file to `~/.wt/research/`
3. → **Present research findings** to user — show consensus, disagreements, key findings. Nothing lost.
4. **Offer visual companion** (inherited unchanged — if topic involves visual questions)
5. **Ask clarifying questions** (inherited unchanged — one at a time)
6. **Propose 2-3 approaches** (inherited, modified) — **must reference research findings** by name
7. **Present design sections** (inherited, modified) — **each section maps to research findings**
8. → **Disposition table** — every research finding explicitly marked:
   - **Adopted** — included in design, cite where
   - **Skipped** — not included, explain why
   - **Deferred** — good idea, save for later iteration
9. **Write design doc** (inherited, modified) — **research file linked as source in spec frontmatter**
10. **Spec review loop** (inherited unchanged)
11. **User reviews spec** (inherited unchanged)
12. **Transition to implementation** (inherited unchanged — invoke writing-plans or multi-writing-plans)

**The disposition table is a hard gate** — design is not considered complete until every finding from the research file is accounted for.

---

## 5. `/multi-writing-plans` Skill

**File:** `~/.claude/skills/multi-writing-plans/SKILL.md`

**Base:** Copy of `superpowers:writing-plans` with the following additions. Does NOT replace the original.

**Parameters (in addition to base):**
| Param | Required | Default | Description |
|-------|----------|---------|-------------|
| `researchFile` | no | — | Path to a `~/.wt/research/*.md` file to use as context |

**Changes from base:**

1. **Research file as input:** If `researchFile` is provided, the skill reads the file and includes its findings as context when writing the plan. Research consensus items become plan assumptions. Disagreements become items the plan should address or note.

2. **Codex review gate per chunk:** After the base skill's existing plan-document-reviewer subagent approves a chunk, an **additional** Codex review gate runs using the existing `/codex-review` skill (at `~/.claude/skills/codex-review/SKILL.md`, invoked via the `Skill` tool). Both gates must pass before proceeding to the next chunk. This is additive — the base review is not replaced.

3. **Research references in plan:** Each task/chunk in the plan should note which research findings it addresses (if applicable), linking back to the research file by section heading.

---

## 6. Research Output File Format

**Location:** `~/.wt/research/YYYY-MM-DD-<topic-slug>.md`

**Directory creation:** Skill runs `mkdir -p ~/.wt/research/` (via Bash tool) before writing the first file.

**Filename collisions:** If two research runs on the same date and topic occur, append a short suffix: `YYYY-MM-DD-<topic-slug>-2.md`. Check for existing files before writing.

**Concurrent invocations:** Multiple simultaneous `/research` or `/deliberate` calls are supported — the MCP server handles concurrent `ask` calls (each spawns a separate Codex process). File naming avoids collisions per above.

### Research file:

```markdown
---
spec_version: 1
topic: "<topic>"
date: YYYY-MM-DD
models: [<claude-model-id>, <codex-model-id>]  # populated dynamically from response metadata
codex_role: researcher
codex_available: true
confidence: high
type: research
rounds: 1
---

# Research: <topic>

## Consensus
- Finding both models agree on
- Another shared finding

## Disagreements
| Finding | Claude | Codex |
|---------|--------|-------|
| ... | ... | ... |

## Key Findings
### From Claude (confidence: high)
- Finding with source attribution
- Source: web search / codebase / docs

### From Codex (confidence: medium)
- Finding with source attribution
- Source: file analysis / code search

## Raw Responses
<details>
<summary>Claude's full response</summary>
...
</details>

<details>
<summary>Codex's full response</summary>
...
</details>
```

### Deliberation file:

Same frontmatter with `type: deliberation` and `rounds: N`.

```markdown
## Round 1
### Claude's position
...
### Codex's position
...
### Status: refining

## Round 2
### Claude's position (updated)
...
### Codex's position (updated)
...
### Status: converged

## Final Synthesis
### Consensus
...
### Disagreements
...
### Evolution
- Round 1: Models disagreed on X
- Round 2: Converged after Codex found evidence for Y
```

---

## 7. Health Check & Fallback

### Pre-dispatch health check:

1. Call the `ask` MCP tool with a lightweight probe: `prompt: "respond with OK", timeout: 10`. If the tool call fails with a connection error, the MCP server is unavailable.
2. If unavailable:
   - The skill **cannot** auto-start the server (skills are markdown prompts, not programs)
   - Send ntfy via Bash tool: `curl -s -X POST "https://ntfy.sh/$(yq -r '.defaults.ntfy_topic' ~/.wt/codex-review-config/config.yaml)" -H "Title: cross-model server down" -d "Start manually: cd ~/.wt/mcp/cross-model && npx tsx src/index.ts"`
   - Fall back to Claude-only research
3. If the `ask` call returns `CODEX_NETWORK_BLOCKED` error (Zscaler detected):
   - The MCP server has already attempted auto-signout via `open "zscaler://signout"`
   - The skill should wait 5s (sleep in Bash) and retry the `ask` call once
   - If the retry also fails: fall back to Claude-only, send ntfy

### ntfy mechanism:

Skills send notifications via the Bash tool:
```bash
curl -s -X POST "https://ntfy.sh/${TOPIC}" \
  -H "Title: ${TITLE}" \
  -H "Tags: ${TAGS}" \
  -d "${MESSAGE}"
```

Topic is read from config via: `yq -r '.defaults.ntfy_topic' ~/.wt/codex-review-config/config.yaml`

### Fallback behavior:

| Scenario | Behavior | Notification |
|----------|----------|-------------|
| MCP server down | Claude-only, `codex_available: false` | ntfy: "Cross-model server down" |
| Zscaler blocking | Auto-signout + retry, then Claude-only | ntfy: "Zscaler blocking — manual fix needed" |
| Codex auth error | Claude-only | ntfy: "Codex auth failed" |
| Codex timeout | Claude-only | ntfy: "Codex timed out" |
| Mid-deliberation drop | Complete with Claude, note degraded rounds | ntfy: "Codex dropped during round N" |

**Execution never blocks on errors.** Degrade, save, notify.

### ntfy configuration:

Topic from `~/.wt/codex-review-config/config.yaml` field `defaults.ntfy_topic`, or `NTFY_TOPIC` env var. Skills use the `curl` approach shown above in Section 7 (not shell functions).

---

## 8. Autonomous Execution

**Core principle:** `/research` and `/deliberate` run without user interaction. All decisions are pre-configured at invocation time.

**No prompts during execution** — the skill dispatches, waits, handles errors, saves results, and returns. The user sees the final output only.

**When called by `/multi-brainstorming`:**
- Research runs as a black box
- Returns structured results
- Brainstorming continues with findings
- User is only asked questions in the brainstorming flow itself, never about the research execution

**Error escalation via ntfy.sh:**
- Codex unavailable → ntfy + fallback
- Zscaler auto-signout failed → ntfy + fallback
- All rounds timed out → ntfy + partial results
- MCP server won't start → ntfy + Claude-only

---

## 9. File Structure

```
~/.claude/skills/
├── research/
│   └── SKILL.md                 # /research command
├── deliberate/
│   └── SKILL.md                 # /deliberate command
├── multi-brainstorming/
│   └── SKILL.md                 # brainstorming + dual-model research
└── multi-writing-plans/
    └── SKILL.md                 # writing-plans + research file input

~/.wt/
├── research/                    # output directory (created on first use)
│   ├── 2026-03-13-auth-library.md
│   ├── 2026-03-13-monorepo-vs-polyrepo-deliberation.md
│   └── ...
└── mcp/cross-model/             # existing MCP server (no changes)
```

---

## 10. Disposition of Research Findings

Patterns discovered during research (2026-03-13) and their status in this design:

| Pattern | Source | Status | Notes |
|---------|--------|--------|-------|
| Parallel fan-out + synthesis | Roundtable | **Adopted** | Core of `/research` |
| Shared context distribution | Roundtable | **Adopted** | Both models get same topic + context |
| Multi-round deliberation | AI Counsel | **Adopted** | Core of `/deliberate` |
| Conversation threading | PAL, AI Counsel | **Adopted** | Round 2+ models see each other's answers |
| File-based transcripts | AI Counsel | **Adopted** | Research output files |
| Structured output with confidence + sources | AI Counsel, Codex | **Adopted** | Research file format |
| Role assignment (researcher/skeptic/reviewer) | Codex suggestion | **Adopted** | `codexRole` parameter |
| Health check before dispatch | Codex suggestion | **Adopted** | Section 7 |
| Fallback routing (Codex down → degrade) | Codex suggestion | **Adopted** | Section 7 |
| Challenge mode | PAL | **Adopted** | `challenge` flag in `/deliberate` |
| Provenance tracking (source attribution) | Codex suggestion | **Adopted** | "From Claude" / "From Codex" sections |
| Semantic convergence detection (math) | AI Counsel | **Deferred** | Claude judges convergence; add math if 2-model judgment proves unreliable |
| Decision graph with semantic search | AI Counsel | **Deferred** | Files + grep for now; add SQLite + embeddings if corpus grows large |
| Formal voting protocol | AI Counsel | **Skipped** | Overkill for 2 models; voting is meaningful with 3+ participants |
| Evidence-based tool use during debate | AI Counsel | **Adopted** | Codex has file/code access via workingDir; Claude has web search + subagent tools |
| Research protocol (what each model does) | Combined | **Adopted** | Section 2 research protocol |
| Disposition table in brainstorming | Session insight | **Adopted** | Section 4 hard gate |
| Autonomous execution | User requirement | **Adopted** | Section 8 |
| ntfy escalation (never block) | User requirement | **Adopted** | Section 7-8 |
