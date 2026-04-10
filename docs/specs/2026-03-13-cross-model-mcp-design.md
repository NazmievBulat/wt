# `cross-model` MCP Server — Design Spec

**Date:** 2026-03-13
**Status:** Approved
**Author:** Bulat + Claude

## Goal

Provide Claude Code with tools to query external AI models (Codex CLI today, extensible later) via a persistent HTTP MCP server. Fork of [`Mr-Tomahawk/codex-cli-mcp-tool`](https://github.com/Mr-Tomahawk/codex-cli-mcp-tool), adapted for our workflow.

## Architecture

```
Claude Code (interactive or -p)
  │
  │  MCP protocol over HTTP
  │
  ▼
cross-model server (localhost:3456)
  │
  │  codex exec --sandbox read-only --ephemeral
  │
  ▼
Codex CLI → OpenAI API
```

The MCP server is intentionally stateless and dumb — a bridge to external models. All intelligence (prompt assembly, review loops, CLAUDE.md discovery, caching) lives in Claude's skills and hooks, not here.

### Transport

HTTP on `localhost:3456` using `StreamableHTTPServerTransport` from `@modelcontextprotocol/sdk`. Replaces the fork's `StdioServerTransport`. The server uses `http.createServer()` and routes POST/GET on `/mcp` to `transport.handleRequest(req, res, parsedBody)`. The HTTP handler validates the `Host` header against an allowlist (`localhost`, `127.0.0.1`, `[::1]`) to prevent DNS rebinding attacks, per MCP SDK middleware best practices.

- Runs as a persistent service, independent of Claude sessions
- All Claude sessions (interactive and `-p`) connect to the same instance
- Survives individual sessions starting/stopping
- Opt-in per agent — only agents that need cross-model tools connect

### Location

`~/.wt/mcp/cross-model/` — inside the orchestrator repo, versioned with git.

## Tools

### `ask` — single tool (replaces both `ask-codex` and `exec-codex` from fork)

One tool to query an external model. The fork had two tools (`ask-codex` and `exec-codex`) but the difference was minimal — both are prompt-in/response-out wrappers over `codex exec`. We merge them into one tool. If a distinct automation-oriented tool is needed later, it can be added then (YAGNI).

**Input schema:**
| Parameter | Type | Required | Default | Description |
|-----------|------|----------|---------|-------------|
| `prompt` | string | yes | — | The question or instruction |
| `context` | string | no | — | Additional context (appended after `prompt` with a separator, see Prompt Assembly below) |
| `workingDir` | string | yes | — | Working directory for Codex execution. **Validated server-side** — must be under an allowed root (see Security). |
| `timeout` | number | no | 120 | Timeout in seconds (aligned with existing codex-review config) |

**Output:** Structured JSON response (parsed from `codex exec --json` output):
```json
{
  "response": "the model's answer text",
  "metadata": { "model": "...", "tokensUsed": 1234 }
}
```

**Execution:** Always `codex exec --json --sandbox read-only --ephemeral --approval-mode never --cd <workingDir>`. All flags are **hardcoded server-side** — not caller parameters. This prevents privilege escalation and ensures deterministic behavior regardless of ambient `~/.codex/config.toml`. The prompt is passed to Codex via **stdin** (not argv) to avoid OS argument length limits on large prompts.

**Prompt assembly:** The server concatenates `prompt` and `context` (if provided) with a `\n\n---\n\n` separator before passing to Codex stdin. The caller (Claude) assembles the content including any file contents, CLAUDE.md, templates, etc. The server does NOT read files — it only receives the assembled strings. This keeps the server stateless and avoids arbitrary file access.

**Body size:** The HTTP server accepts request bodies up to **10 MB** (configurable). This accommodates large review contexts. Requests exceeding the limit return a 413 error.

**Error responses:** All errors return a consistent MCP error format with a structured `content` array:
```json
{
  "content": [{ "type": "text", "text": "Descriptive error message" }],
  "isError": true
}
```
Error categories: `INVALID_WORKING_DIR` (400), `BODY_TOO_LARGE` (413), `CODEX_TIMEOUT`, `CODEX_AUTH_ERROR`, `CODEX_QUOTA_ERROR`, `CODEX_EXEC_ERROR`.

### Tools Removed from Fork

- **`apply-diff`** — not needed
- **`exec-codex`** — merged into `ask` (YAGNI — no need for two prompt-in/response-out tools)
- **Simple tools** (`ping`, `help`, `version`) — not needed
- **Model selection UI** — we use whatever Codex CLI has configured
- **`sandbox` parameter** — hardcoded to `read-only` server-side for security

## Changes from Fork

| Area | Fork (`codex-cli-mcp-tool`) | `cross-model` |
|------|----------------------------|----------------|
| Transport | `StdioServerTransport` (stdio) | `StreamableHTTPServerTransport` (HTTP :3456) |
| Tools | `ask-codex`, `exec-codex`, `apply-diff`, simple tools | `ask` only |
| Server name | `codex-cli-mcp` | `cross-model` |
| Sandbox | Caller-controlled parameter | **Hardcoded `read-only`** server-side |
| File access | Server reads files via `file` param | **No file reading** — caller sends content in prompt |
| Provider abstraction | Codex-only, hardcoded | Clean `ModelProvider` interface (Codex first impl) |
| Output parsing | Custom parser scraping human-facing stdout | **`codex exec --json`** structured output (no custom parser) |

### What's Kept from Fork

- **Error handling** — auth, timeout, sandbox, and quota errors with helpful messages
- **Progress notifications** — 25-second keepalive via MCP `notifications/progress`. The tool handler (`ask.ts`) owns the keepalive timer: it starts a 25s interval on tool invocation and clears it when the Codex child process exits. With HTTP transport, the `StreamableHTTPServerTransport` pushes these as SSE events natively.
- **Command executor** (`src/utils/commandExecutor.ts`) — spawn + streaming

### What's Removed from Fork (besides tools)

- **Output parser** (`src/utils/outputParser.ts`) — **not needed.** The fork scraped human-facing Codex stdout, which was brittle across CLI updates. Codex CLI v0.114.0+ supports `--json` for structured JSON output, eliminating the need for custom parsing entirely. The server reads `--json` output directly. A startup version check ensures the installed `codex` supports `--json`; if not, the server exits with a clear error.

### Model Provider Abstraction

Clean interface so Codex is the first backend but others can be added later:

```typescript
interface ModelProvider {
  name: string;
  execute(prompt: string, options: ExecOptions): Promise<ModelOutput>;
}
```

Only the Codex implementation exists for now. YAGNI — don't build multi-provider config until a second provider is actually needed.

## What Stays OUTSIDE the MCP Server

These concerns live in Claude's skills and hooks, not in the MCP server:

- Prompt template assembly (loading `prompts/spec.md`, etc.)
- CLAUDE.md discovery and injection
- Review loops (fix, re-review, iterate up to N times)
- Diff-hash caching (skip already-reviewed unchanged code)
- Output parsing for review verdicts (APPROVED / ISSUES FOUND)
- Research combination (Claude's findings + external model's findings)

## Configuration

### Claude Code MCP Config

Connect via `.mcp.json` (project-level) or `--mcp-config` (per-session):

**Project `.mcp.json`:**
```json
{
  "mcpServers": {
    "cross-model": {
      "type": "http",
      "url": "http://localhost:3456/mcp"
    }
  }
}
```

**Per-session:** `claude -p --mcp-config ~/.wt/mcp/cross-model/cross-model.json "prompt"`

The `cross-model.json` snippet shipped with the server uses the same format.

### Sandboxing for Non-Interactive Sessions

For `-p` sessions, restrict tools via allowlist:

```bash
claude -p \
  --dangerously-skip-permissions \
  --allowedTools "mcp__cross-model__ask Read Glob Grep" \
  "prompt"
```

This limits the agent to read-only operations plus cross-model queries.

## Security

- **Hardcoded execution flags:** Codex always runs with `--json --sandbox read-only --ephemeral --approval-mode never --cd <workingDir>`. All flags are hardcoded server-side — no caller parameter can override them. This prevents privilege escalation and ensures deterministic behavior independent of ambient Codex config.
- **No server-side file access:** The MCP server Node.js process does not read local files. The caller (Claude) reads files and passes content as strings in `prompt`/`context`. Note: the Codex child process *can* read files within `workingDir` (it runs `--sandbox read-only`), but this is Codex's own sandboxed filesystem access, not the server's.
- **`workingDir` validation:** The `workingDir` parameter is **required** and validated server-side with the following checks:
  1. Must be an **absolute path** (starts with `/`)
  2. **Canonicalized** via `realpath()` to resolve symlinks — prevents symlink escape attacks
  3. Must **exist** and be a **directory** (not a file or dangling path)
  4. Must be under an allowed root, compared on **path-segment boundaries** (e.g., `/home/user` matches `/home/user/project` but not `/home/username`)
  5. Allowed roots default to **explicit project directories** (configurable via `CROSS_MODEL_ALLOWED_ROOTS` env var, comma-separated). Default: `~/monorepo,~/.wt` — not the entire home directory.
  Requests failing any check are rejected with a 400 error and a descriptive message.
- **Host header validation:** The HTTP handler validates the `Host` header against `localhost`, `127.0.0.1`, and `[::1]`. Requests with any other Host value are rejected with a 403 error. This prevents DNS rebinding attacks where a malicious website tricks the browser into making requests to the local server.
- **Localhost only:** Server binds to `127.0.0.1:3456`, not exposed to network.
- **No secrets in state:** Server is stateless, holds no credentials.
- **Tool allowlist:** `-p` sessions use `--allowedTools` to restrict to read-only operations.
- **Startup checks:** On startup, the server validates:
  1. `codex --version` — verifies the installed version supports `--json` output (v0.114.0+). If too old or not found, exit with error.
  2. `OPENAI_API_KEY` — must be set in the server's environment. If missing, exit with error. (When started via `o`, the key is inherited from the user's shell profile.)
- **No authentication (v1):** Localhost binding + Host header validation is the auth boundary. Any local process running as the current user can call the server — this includes potentially compromised npm scripts, VS Code extensions, or browser exploits targeting localhost. This risk is accepted for v1 on a single-user dev machine where Codex runs read-only. A file-based bearer token (generated at startup, written to `~/.wt/mcp/cross-model/.token`, read by Claude MCP config) is a low-effort hardening step for v1.1 if needed.

## Dependencies

| Dependency | Purpose |
|-----------|---------|
| Node.js + tsx | Runs TypeScript directly, no build step |
| `@modelcontextprotocol/sdk` | MCP protocol implementation |
| `zod` | Input validation for tool schemas |
| `codex` CLI | External model backend (currently v0.114.0). Requires `OPENAI_API_KEY` in environment. |

## File Layout

```
~/.wt/mcp/cross-model/
├── package.json
├── tsconfig.json
├── src/
│   ├── index.ts                    # Server entry point, HTTP transport setup
│   ├── tools/
│   │   └── ask.ts                  # ask tool definition
│   ├── providers/
│   │   ├── interface.ts            # ModelProvider interface
│   │   └── codex.ts                # Codex CLI impl (merges executor + error handling)
│   └── utils/
│       └── commandExecutor.ts      # Low-level spawn + streaming (kept from fork)
└── cross-model.json                # MCP config snippet for Claude
```

Note: the fork's `codexExecutor.ts` is merged into `providers/codex.ts` — the provider IS the executor.

## Lifecycle Management

- **Start:** `cd ~/.wt/mcp/cross-model && npx tsx src/index.ts`
- **Stop:** SIGTERM/SIGINT — server handles graceful shutdown (closes HTTP listener, waits for in-flight Codex calls to finish or kills them after 10s)
- **Port conflict:** If port 3456 is in use, server exits with a clear error message. No auto-port selection — predictable port matters for MCP config.
- **Crash recovery:** If the server crashes, Claude tool calls will fail with a connection error. Restart manually or via `o`.
- **Logging:** Stdout/stderr. When managed by `o`, pipe to `~/.wt/logs/cross-model.log`.
- All Claude sessions connect to the same running instance
- Restart does not affect Claude sessions beyond a brief reconnection

### Concurrency

Multiple Claude sessions may call the server simultaneously. Each `ask` tool call spawns a separate `codex exec` child process — they run in parallel naturally. No shared state means no contention.

- **Max concurrent Codex calls:** No server-side limit (bounded by Codex API rate limits). If rate-limited, individual calls fail with a quota error — other calls are unaffected.
- **Client disconnect:** If a Claude session disconnects mid-call, the server kills the orphaned `codex exec` process (via the in-flight request cleanup in `StreamableHTTPServerTransport`).
- **Timeout:** Each call has its own timeout (default 120s). Timed-out Codex processes are killed.

### Relationship to Existing Shell Scripts

The `bin/ask-codex` and `bin/codex-review` shell scripts are the **current** execution layer used by Claude skills. The MCP server is the **replacement path**:

1. **Phase 1:** MCP server runs alongside shell scripts. Skills are updated one by one to use MCP tools instead of shell scripts.
2. **Phase 2:** Once all skills use MCP tools, shell scripts are deprecated and removed.

During the transition, both paths call `codex exec` — they don't conflict. Phase 2 begins when all skills are confirmed working via MCP and shell scripts have been unused for one week.

## Non-Goals

- **Multi-provider config system** — YAGNI; add when a second provider is needed
- **Persistent state across restarts** — server is stateless by design
- **Review loops or caching** — lives in skills, not MCP
- **Prompt template loading** — lives in skills, not MCP
- **CI/CD integration** — local workflow only
- **Bearer token authentication** — Host header validation + localhost binding is sufficient for single-user dev machine; add bearer token if multi-user or remote access is needed later

## Future Extensibility

- Add Gemini/Grok/local model providers via `ModelProvider` interface
- Upgrade to persistent state if cross-session caching proves valuable
- Add a `review` tool if structured review at MCP level becomes needed
- HTTP transport enables shared state across all worktree agents (if stateful features are added)
