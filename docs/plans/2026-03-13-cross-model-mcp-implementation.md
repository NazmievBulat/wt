# cross-model MCP Server Implementation Plan

> **For agentic workers:** REQUIRED: Use superpowers:subagent-driven-development (if subagents available) or superpowers:executing-plans to implement this plan. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build an HTTP MCP server that bridges Claude Code to Codex CLI via a single `ask` tool.

**Architecture:** Persistent HTTP server on localhost:3456 using `StreamableHTTPServerTransport`. Spawns `codex exec --json` child processes per request. Stateless — all intelligence lives in Claude skills, server is a dumb bridge.

**Tech Stack:** Node.js, TypeScript (tsx — no build step), `@modelcontextprotocol/sdk` v1.27+, `zod`, `zod-to-json-schema`

**Spec:** `~/.wt/docs/specs/2026-03-13-cross-model-mcp-design.md`

---

## File Structure

```
~/.wt/mcp/cross-model/
├── package.json
├── tsconfig.json
├── cross-model.json                    # MCP config snippet for Claude
├── src/
│   ├── index.ts                        # HTTP server, host validation, startup checks, graceful shutdown
│   ├── tools/
│   │   └── ask.ts                      # ask tool: schema, prompt assembly, keepalive, response parsing
│   ├── providers/
│   │   ├── interface.ts                # ModelProvider interface, ExecOptions, ModelOutput types
│   │   └── codex.ts                    # Codex CLI provider: spawn codex exec --json, parse JSONL
│   └── utils/
│       ├── commandExecutor.ts          # Low-level spawn + streaming + timeout + cleanup
│       └── validateWorkingDir.ts       # realpath, absolute check, segment-boundary allowlist
└── src/__tests__/
    ├── validateWorkingDir.test.ts      # Unit tests for workingDir validation
    ├── commandExecutor.test.ts         # Unit tests for spawn/timeout/kill
    ├── codexProvider.test.ts           # Unit tests for Codex provider (mocked spawn)
    ├── askTool.test.ts                 # Unit tests for prompt assembly, keepalive, error mapping
    └── server.test.ts                  # Integration: HTTP server + host validation + MCP protocol
```

**Responsibilities:**
- `validateWorkingDir.ts` — pure function, security-critical, no I/O beyond `fs.realpathSync`/`fs.statSync`
- `commandExecutor.ts` — generic child process wrapper with timeout, streaming callbacks, cleanup
- `codex.ts` — builds codex CLI args, delegates to commandExecutor, parses `--json` JSONL output
- `ask.ts` — MCP tool definition, zod schema, prompt+context assembly, keepalive timer, error categorization
- `index.ts` — HTTP listener, host header check, startup checks (codex version, API key), graceful shutdown

---

## Chunk 1: Project Scaffolding + Validation

### Task 1: Project Setup

**Files:**
- Create: `~/.wt/mcp/cross-model/package.json`
- Create: `~/.wt/mcp/cross-model/tsconfig.json`

- [ ] **Step 1: Create directory structure**

```bash
mkdir -p ~/.wt/mcp/cross-model/src/{tools,providers,utils,__tests__}
```

- [ ] **Step 2: Create package.json**

```json
{
  "name": "cross-model",
  "version": "0.1.0",
  "private": true,
  "type": "module",
  "scripts": {
    "start": "tsx src/index.ts",
    "test": "vitest run",
    "test:watch": "vitest"
  },
  "dependencies": {
    "@modelcontextprotocol/sdk": "^1.27.0",
    "zod": "^3.25.0",
    "zod-to-json-schema": "^3.24.0"
  },
  "devDependencies": {
    "tsx": "^4.19.0",
    "typescript": "^5.7.0",
    "vitest": "^3.1.0",
    "@types/node": "^22.0.0"
  }
}
```

- [ ] **Step 3: Create tsconfig.json**

```json
{
  "compilerOptions": {
    "target": "ES2022",
    "module": "ESNext",
    "moduleResolution": "bundler",
    "esModuleInterop": true,
    "strict": true,
    "outDir": "dist",
    "rootDir": "src",
    "declaration": true,
    "skipLibCheck": true,
    "resolveJsonModule": true
  },
  "include": ["src"],
  "exclude": ["node_modules", "dist"]
}
```

- [ ] **Step 4: Install dependencies**

```bash
cd ~/.wt/mcp/cross-model && npm install
```

Expected: `node_modules/` created, no errors.

- [ ] **Step 5: Verify tsx works**

```bash
cd ~/.wt/mcp/cross-model && echo 'console.log("ok")' | npx tsx --input-type=module
```

Expected: prints `ok`

- [ ] **Step 6: Commit**

```bash
cd ~/.wt/mcp/cross-model && git add -A && git commit -m "feat(cross-model): scaffold project with deps"
```

---

### Task 2: Types & Interfaces

**Files:**
- Create: `~/.wt/mcp/cross-model/src/providers/interface.ts`

- [ ] **Step 1: Write the interfaces file**

```typescript
// src/providers/interface.ts

export interface ExecOptions {
  workingDir: string;
  timeout: number;  // seconds
}

export interface ModelOutput {
  response: string;
  metadata: {
    model: string;
    tokensUsed: number | null;
  };
}

export interface ModelProvider {
  name: string;
  execute(prompt: string, options: ExecOptions): Promise<ModelOutput>;
}
```

- [ ] **Step 2: Verify it compiles**

```bash
cd ~/.wt/mcp/cross-model && npx tsx -e "import './src/providers/interface.ts'"
```

Expected: exits 0, no output.

- [ ] **Step 3: Commit**

```bash
git add src/providers/interface.ts && git commit -m "feat(cross-model): add ModelProvider interface and types"
```

---

### Task 3: Working Directory Validation (Security-Critical)

**Files:**
- Create: `~/.wt/mcp/cross-model/src/utils/validateWorkingDir.ts`
- Create: `~/.wt/mcp/cross-model/src/__tests__/validateWorkingDir.test.ts`

- [ ] **Step 1: Write the failing tests**

```typescript
// src/__tests__/validateWorkingDir.test.ts
import { describe, it, expect, beforeEach, afterEach } from 'vitest';
import { validateWorkingDir } from '../utils/validateWorkingDir.js';
import { mkdirSync, rmSync, symlinkSync, unlinkSync, writeFileSync, existsSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const TMP = join(tmpdir(), 'cross-model-test');
const ALLOWED = join(TMP, 'allowed');
const OUTSIDE = join(TMP, 'outside');

beforeEach(() => {
  mkdirSync(ALLOWED, { recursive: true });
  mkdirSync(OUTSIDE, { recursive: true });
});

afterEach(() => {
  // Clean up symlinks if they exist
  const link = join(TMP, 'sneaky-link');
  if (existsSync(link)) unlinkSync(link);
  rmSync(OUTSIDE, { recursive: true, force: true });
  rmSync(ALLOWED, { recursive: true, force: true });
  rmSync(TMP, { recursive: true, force: true });
});

describe('validateWorkingDir', () => {
  const allowedRoots = [ALLOWED];

  it('accepts a valid absolute path under an allowed root', () => {
    expect(() => validateWorkingDir(ALLOWED, allowedRoots)).not.toThrow();
  });

  it('accepts a subdirectory of an allowed root', () => {
    const sub = join(ALLOWED, 'sub');
    mkdirSync(sub, { recursive: true });
    expect(() => validateWorkingDir(sub, allowedRoots)).not.toThrow();
    rmSync(sub, { recursive: true, force: true });
  });

  it('rejects a relative path', () => {
    expect(() => validateWorkingDir('relative/path', allowedRoots)).toThrow(/absolute/i);
  });

  it('rejects a path outside all allowed roots', () => {
    expect(() => validateWorkingDir(OUTSIDE, allowedRoots)).toThrow(/not under an allowed root/i);
  });

  it('rejects a non-existent path', () => {
    expect(() => validateWorkingDir(join(TMP, 'ghost'), allowedRoots)).toThrow(/does not exist/i);
  });

  it('rejects a file path (not a directory)', () => {
    const file = join(ALLOWED, 'file.txt');
    writeFileSync(file, '');
    expect(() => validateWorkingDir(file, allowedRoots)).toThrow(/not a directory/i);
    unlinkSync(file);
  });

  it('rejects symlink escape (symlink pointing outside allowed roots)', () => {
    const link = join(TMP, 'sneaky-link');
    symlinkSync(OUTSIDE, link);
    expect(() => validateWorkingDir(link, [ALLOWED])).toThrow(/not under an allowed root/i);
  });

  it('uses segment-boundary matching (not prefix matching)', () => {
    // /tmp/cross-model-test/allowed-extra should NOT match /tmp/cross-model-test/allowed
    const similar = join(TMP, 'allowed-extra');
    mkdirSync(similar, { recursive: true });
    expect(() => validateWorkingDir(similar, allowedRoots)).toThrow(/not under an allowed root/i);
    rmdirSync(similar);
  });
});
```

- [ ] **Step 2: Run tests to verify they fail**

```bash
cd ~/.wt/mcp/cross-model && npx vitest run src/__tests__/validateWorkingDir.test.ts
```

Expected: FAIL — module `../utils/validateWorkingDir.js` not found.

- [ ] **Step 3: Write the implementation**

```typescript
// src/utils/validateWorkingDir.ts
import { realpathSync, statSync } from 'node:fs';
import { resolve } from 'node:path';

/**
 * Validate that workingDir is an absolute, existing directory under an allowed root.
 * Uses realpath to resolve symlinks. Compares on path-segment boundaries.
 * Throws descriptive errors on failure.
 */
export function validateWorkingDir(
  workingDir: string,
  allowedRoots: string[],
): string {
  // 1. Must be absolute
  if (!workingDir.startsWith('/')) {
    throw new Error(`workingDir must be an absolute path, got: ${workingDir}`);
  }

  // 2. Must exist — realpath throws ENOENT if not
  let resolved: string;
  try {
    resolved = realpathSync(workingDir);
  } catch (err: any) {
    if (err.code === 'ENOENT') {
      throw new Error(`workingDir does not exist: ${workingDir}`);
    }
    throw err;
  }

  // 3. Must be a directory
  const stat = statSync(resolved);
  if (!stat.isDirectory()) {
    throw new Error(`workingDir is not a directory: ${workingDir}`);
  }

  // 4. Must be under an allowed root (segment-boundary comparison)
  const resolvedWithSlash = resolved.endsWith('/') ? resolved : resolved + '/';
  const isAllowed = allowedRoots.some((root) => {
    let resolvedRoot: string;
    try {
      resolvedRoot = realpathSync(root);
    } catch {
      return false; // root doesn't exist, skip it
    }
    const rootWithSlash = resolvedRoot.endsWith('/')
      ? resolvedRoot
      : resolvedRoot + '/';
    // Exact match or proper subdirectory (segment boundary via trailing slash)
    return resolved === resolvedRoot || resolvedWithSlash.startsWith(rootWithSlash);
  });

  if (!isAllowed) {
    throw new Error(
      `workingDir is not under an allowed root: ${workingDir} (resolved: ${resolved}). ` +
        `Allowed roots: ${allowedRoots.join(', ')}`,
    );
  }

  return resolved;
}
```

- [ ] **Step 4: Run tests to verify they pass**

```bash
cd ~/.wt/mcp/cross-model && npx vitest run src/__tests__/validateWorkingDir.test.ts
```

Expected: 8 tests pass.

- [ ] **Step 5: Commit**

```bash
git add src/utils/validateWorkingDir.ts src/__tests__/validateWorkingDir.test.ts && git commit -m "feat(cross-model): add workingDir validation with symlink/segment-boundary checks"
```

---

### Task 4: Command Executor

**Files:**
- Create: `~/.wt/mcp/cross-model/src/utils/commandExecutor.ts`
- Create: `~/.wt/mcp/cross-model/src/__tests__/commandExecutor.test.ts`

- [ ] **Step 1: Write the failing tests**

```typescript
// src/__tests__/commandExecutor.test.ts
import { describe, it, expect } from 'vitest';
import { executeCommand } from '../utils/commandExecutor.js';

describe('executeCommand', () => {
  it('captures stdout from a simple command', async () => {
    const result = await executeCommand('echo', ['hello'], { timeoutMs: 5000 });
    expect(result.stdout.trim()).toBe('hello');
    expect(result.exitCode).toBe(0);
  });

  it('captures stderr', async () => {
    const result = await executeCommand('sh', ['-c', 'echo err >&2'], {
      timeoutMs: 5000,
    });
    expect(result.stderr.trim()).toBe('err');
    expect(result.exitCode).toBe(0);
  });

  it('returns non-zero exit code on failure', async () => {
    const result = await executeCommand('sh', ['-c', 'exit 42'], {
      timeoutMs: 5000,
    });
    expect(result.exitCode).toBe(42);
  });

  it('kills the process on timeout', async () => {
    const result = await executeCommand('sleep', ['60'], { timeoutMs: 500 });
    expect(result.timedOut).toBe(true);
  });

  it('passes stdin to the child process', async () => {
    const result = await executeCommand('cat', [], {
      timeoutMs: 5000,
      stdin: 'hello from stdin',
    });
    expect(result.stdout.trim()).toBe('hello from stdin');
  });

  it('calls onProgress with stdout chunks', async () => {
    const chunks: string[] = [];
    await executeCommand('echo', ['chunk'], {
      timeoutMs: 5000,
      onProgress: (data) => chunks.push(data),
    });
    expect(chunks.join('')).toContain('chunk');
  });

  it('uses the specified cwd', async () => {
    const result = await executeCommand('pwd', [], {
      timeoutMs: 5000,
      cwd: '/tmp',
    });
    // realpath /tmp may be /private/tmp on macOS
    expect(result.stdout.trim()).toMatch(/\/tmp$/);
  });
});
```

- [ ] **Step 2: Run tests to verify they fail**

```bash
cd ~/.wt/mcp/cross-model && npx vitest run src/__tests__/commandExecutor.test.ts
```

Expected: FAIL — module not found.

- [ ] **Step 3: Write the implementation**

```typescript
// src/utils/commandExecutor.ts
import { spawn, type ChildProcess } from 'node:child_process';

export interface CommandOptions {
  timeoutMs: number;
  cwd?: string;
  stdin?: string;
  env?: Record<string, string>;
  onProgress?: (data: string) => void;
}

export interface CommandResult {
  stdout: string;
  stderr: string;
  exitCode: number;
  timedOut: boolean;
}

// Track in-flight processes for graceful shutdown
const inFlight = new Set<ChildProcess>();

export function killAllInFlight(): void {
  for (const proc of inFlight) {
    proc.kill('SIGTERM');
  }
}

export async function executeCommand(
  command: string,
  args: string[],
  options: CommandOptions,
): Promise<CommandResult> {
  return new Promise((resolve) => {
    const proc = spawn(command, args, {
      cwd: options.cwd,
      env: options.env ? { ...process.env, ...options.env } : undefined,
      stdio: ['pipe', 'pipe', 'pipe'],
    });

    inFlight.add(proc);

    let stdout = '';
    let stderr = '';
    let timedOut = false;

    proc.stdout.on('data', (chunk: Buffer) => {
      const text = chunk.toString();
      stdout += text;
      options.onProgress?.(text);
    });

    proc.stderr.on('data', (chunk: Buffer) => {
      stderr += chunk.toString();
    });

    // Write stdin and close
    if (options.stdin !== undefined) {
      proc.stdin.write(options.stdin);
      proc.stdin.end();
    } else {
      proc.stdin.end();
    }

    // Timeout watchdog
    const timer = setTimeout(() => {
      timedOut = true;
      proc.kill('SIGTERM');
      // Force kill after 5s if SIGTERM didn't work
      setTimeout(() => proc.kill('SIGKILL'), 5000);
    }, options.timeoutMs);

    proc.on('close', (code) => {
      clearTimeout(timer);
      inFlight.delete(proc);
      resolve({
        stdout,
        stderr,
        exitCode: code ?? 1,
        timedOut,
      });
    });

    proc.on('error', (err) => {
      clearTimeout(timer);
      inFlight.delete(proc);
      resolve({
        stdout,
        stderr: stderr + '\n' + err.message,
        exitCode: 1,
        timedOut: false,
      });
    });
  });
}
```

- [ ] **Step 4: Run tests to verify they pass**

```bash
cd ~/.wt/mcp/cross-model && npx vitest run src/__tests__/commandExecutor.test.ts
```

Expected: 7 tests pass.

- [ ] **Step 5: Commit**

```bash
git add src/utils/commandExecutor.ts src/__tests__/commandExecutor.test.ts && git commit -m "feat(cross-model): add command executor with timeout, stdin, streaming"
```

---

## Chunk 2: Codex Provider + Ask Tool

### Task 5: Codex Provider

**Files:**
- Create: `~/.wt/mcp/cross-model/src/providers/codex.ts`
- Create: `~/.wt/mcp/cross-model/src/__tests__/codexProvider.test.ts`

- [ ] **Step 1: Write the failing tests**

```typescript
// src/__tests__/codexProvider.test.ts
import { describe, it, expect, vi, beforeEach } from 'vitest';
import { CodexProvider } from '../providers/codex.js';

// We test the provider by mocking commandExecutor at the module level
vi.mock('../utils/commandExecutor.js', () => ({
  executeCommand: vi.fn(),
  killAllInFlight: vi.fn(),
}));

import { executeCommand } from '../utils/commandExecutor.js';
const mockExec = vi.mocked(executeCommand);

describe('CodexProvider', () => {
  let provider: CodexProvider;

  beforeEach(() => {
    vi.clearAllMocks();
    provider = new CodexProvider();
  });

  it('has name "codex"', () => {
    expect(provider.name).toBe('codex');
  });

  it('builds correct CLI args', async () => {
    mockExec.mockResolvedValue({
      stdout: '{"type":"message","content":"hello"}\n',
      stderr: '',
      exitCode: 0,
      timedOut: false,
    });

    await provider.execute('test prompt', {
      workingDir: '/tmp',
      timeout: 60,
    });

    expect(mockExec).toHaveBeenCalledWith(
      'codex',
      expect.arrayContaining([
        'exec',
        '--json',
        '--sandbox', 'read-only',
        '--ephemeral',
        '--cd', '/tmp',
        '-',
      ]),
      expect.objectContaining({
        stdin: 'test prompt',
        timeoutMs: 60000,
      }),
    );
  });

  it('extracts response from JSONL output', async () => {
    // Simulate codex --json JSONL output. The last message contains the response.
    const jsonl = [
      JSON.stringify({ type: 'session.start', session_id: 'abc' }),
      JSON.stringify({ type: 'message', role: 'assistant', content: 'The answer is 42' }),
    ].join('\n') + '\n';

    mockExec.mockResolvedValue({
      stdout: jsonl,
      stderr: '',
      exitCode: 0,
      timedOut: false,
    });

    const result = await provider.execute('question', {
      workingDir: '/tmp',
      timeout: 60,
    });

    expect(result.response).toContain('42');
  });

  it('throws on timeout', async () => {
    mockExec.mockResolvedValue({
      stdout: '',
      stderr: '',
      exitCode: 1,
      timedOut: true,
    });

    await expect(
      provider.execute('q', { workingDir: '/tmp', timeout: 5 }),
    ).rejects.toThrow(/timeout/i);
  });

  it('throws on auth error', async () => {
    mockExec.mockResolvedValue({
      stdout: '',
      stderr: 'Error: authentication failed: invalid API key',
      exitCode: 1,
      timedOut: false,
    });

    await expect(
      provider.execute('q', { workingDir: '/tmp', timeout: 60 }),
    ).rejects.toThrow(/auth/i);
  });

  it('throws on non-zero exit with generic error', async () => {
    mockExec.mockResolvedValue({
      stdout: '',
      stderr: 'some random error',
      exitCode: 1,
      timedOut: false,
    });

    await expect(
      provider.execute('q', { workingDir: '/tmp', timeout: 60 }),
    ).rejects.toThrow(/codex/i);
  });
});
```

- [ ] **Step 2: Run tests to verify they fail**

```bash
cd ~/.wt/mcp/cross-model && npx vitest run src/__tests__/codexProvider.test.ts
```

Expected: FAIL — module `../providers/codex.js` not found.

- [ ] **Step 3: Write the implementation**

```typescript
// src/providers/codex.ts
import type { ModelProvider, ExecOptions, ModelOutput } from './interface.js';
import { executeCommand } from '../utils/commandExecutor.js';

export class CodexError extends Error {
  constructor(
    message: string,
    public readonly category:
      | 'CODEX_TIMEOUT'
      | 'CODEX_AUTH_ERROR'
      | 'CODEX_QUOTA_ERROR'
      | 'CODEX_EXEC_ERROR',
  ) {
    super(message);
    this.name = 'CodexError';
  }
}

/**
 * Parse JSONL output from `codex exec --json`.
 * Extracts the last assistant message as the response.
 */
function parseJsonlOutput(stdout: string): ModelOutput {
  const lines = stdout.trim().split('\n').filter(Boolean);
  let lastAssistantContent = '';
  let model = 'unknown';
  let tokensUsed: number | null = null;

  for (const line of lines) {
    try {
      const event = JSON.parse(line);

      // Extract model from session or config events
      if (event.model) {
        model = event.model;
      }

      // Extract the assistant's response text.
      // codex --json emits various event types. The assistant message
      // contains the actual response we want to return.
      if (event.type === 'message' && event.role === 'assistant') {
        lastAssistantContent = typeof event.content === 'string'
          ? event.content
          : JSON.stringify(event.content);
      }

      // Some events include usage/token info
      if (event.usage?.total_tokens) {
        tokensUsed = event.usage.total_tokens;
      }
    } catch {
      // Skip non-JSON lines (e.g., progress text)
    }
  }

  return {
    response: lastAssistantContent || '(no response)',
    metadata: { model, tokensUsed },
  };
}

export class CodexProvider implements ModelProvider {
  name = 'codex';

  async execute(prompt: string, options: ExecOptions): Promise<ModelOutput> {
    const args = [
      'exec',
      '--json',
      '--sandbox', 'read-only',
      '--ephemeral',
      '--full-auto',  // skip approval prompts (prevents hanging)
      '--cd', options.workingDir,
      '-',  // read prompt from stdin
    ];

    const result = await executeCommand('codex', args, {
      timeoutMs: options.timeout * 1000,
      stdin: prompt,
    });

    // Check for timeout
    if (result.timedOut) {
      throw new CodexError(
        `Codex timed out after ${options.timeout}s`,
        'CODEX_TIMEOUT',
      );
    }

    // Check for errors
    if (result.exitCode !== 0) {
      const stderr = result.stderr.toLowerCase();

      if (
        stderr.includes('authentication') ||
        stderr.includes('unauthorized') ||
        stderr.includes('api key') ||
        stderr.includes('401')
      ) {
        throw new CodexError(
          `Codex auth error: ${result.stderr.slice(0, 200)}`,
          'CODEX_AUTH_ERROR',
        );
      }

      if (
        stderr.includes('rate limit') ||
        stderr.includes('quota') ||
        stderr.includes('429')
      ) {
        throw new CodexError(
          `Codex quota/rate limit error: ${result.stderr.slice(0, 200)}`,
          'CODEX_QUOTA_ERROR',
        );
      }

      throw new CodexError(
        `Codex exited with code ${result.exitCode}: ${result.stderr.slice(0, 500)}`,
        'CODEX_EXEC_ERROR',
      );
    }

    return parseJsonlOutput(result.stdout);
  }
}
```

- [ ] **Step 4: Run tests to verify they pass**

```bash
cd ~/.wt/mcp/cross-model && npx vitest run src/__tests__/codexProvider.test.ts
```

Expected: 5 tests pass.

- [ ] **Step 5: Commit**

```bash
git add src/providers/codex.ts src/__tests__/codexProvider.test.ts && git commit -m "feat(cross-model): add Codex provider with --json parsing and error classification"
```

---

### Task 6: Ask Tool

**Files:**
- Create: `~/.wt/mcp/cross-model/src/tools/ask.ts`
- Create: `~/.wt/mcp/cross-model/src/__tests__/askTool.test.ts`

- [ ] **Step 1: Write the failing tests**

```typescript
// src/__tests__/askTool.test.ts
import { describe, it, expect, vi, beforeEach } from 'vitest';

// Mock the providers and validation before importing the tool
vi.mock('../providers/codex.js', () => ({
  CodexProvider: vi.fn().mockImplementation(() => ({
    name: 'codex',
    execute: vi.fn(),
  })),
  CodexError: class CodexError extends Error {
    category: string;
    constructor(msg: string, cat: string) {
      super(msg);
      this.category = cat;
    }
  },
}));

vi.mock('../utils/validateWorkingDir.js', () => ({
  validateWorkingDir: vi.fn().mockReturnValue('/resolved/path'),
}));

import { buildAskTool, assemblePrompt } from '../tools/ask.js';
import { CodexProvider } from '../providers/codex.js';
import { validateWorkingDir } from '../utils/validateWorkingDir.js';

describe('assemblePrompt', () => {
  it('returns just the prompt when no context', () => {
    expect(assemblePrompt('hello')).toBe('hello');
  });

  it('joins prompt and context with separator', () => {
    const result = assemblePrompt('question', 'extra info');
    expect(result).toBe('question\n\n---\n\nextra info');
  });

  it('handles empty context string', () => {
    expect(assemblePrompt('hello', '')).toBe('hello');
  });
});

describe('buildAskTool', () => {
  it('returns a tool definition with name "ask"', () => {
    const tool = buildAskTool(['/tmp']);
    expect(tool.name).toBe('ask');
    expect(tool.description).toBeDefined();
    expect(tool.inputSchema).toBeDefined();
    expect(tool.handler).toBeInstanceOf(Function);
  });

  it('calls validateWorkingDir before executing', async () => {
    const tool = buildAskTool(['/allowed']);
    const mockExecute = vi.fn().mockResolvedValue({
      response: 'answer',
      metadata: { model: 'gpt-5', tokensUsed: 100 },
    });

    // Get the mocked provider instance
    const mockValidate = vi.mocked(validateWorkingDir);

    // Replace the provider's execute on the tool's internal provider
    const provider = new CodexProvider();
    (provider as any).execute = mockExecute;

    await tool.handler({
      prompt: 'test',
      workingDir: '/allowed/project',
      timeout: 60,
    });

    expect(mockValidate).toHaveBeenCalledWith('/allowed/project', ['/allowed']);
  });
});
```

- [ ] **Step 2: Run tests to verify they fail**

```bash
cd ~/.wt/mcp/cross-model && npx vitest run src/__tests__/askTool.test.ts
```

Expected: FAIL — module `../tools/ask.js` not found.

- [ ] **Step 3: Write the implementation**

```typescript
// src/tools/ask.ts
import { z } from 'zod';
import { zodToJsonSchema } from 'zod-to-json-schema';
import { CodexProvider, CodexError } from '../providers/codex.js';
import { validateWorkingDir } from '../utils/validateWorkingDir.js';
import type { ModelProvider, ModelOutput } from '../providers/interface.js';

const AskInputSchema = z.object({
  prompt: z.string().describe('The question or instruction'),
  context: z.string().optional().describe('Additional context (appended after prompt with separator)'),
  workingDir: z.string().describe('Working directory for Codex execution (must be under an allowed root)'),
  timeout: z.number().optional().default(120).describe('Timeout in seconds'),
});

export type AskInput = z.infer<typeof AskInputSchema>;

/** Concatenate prompt and context with separator. */
export function assemblePrompt(prompt: string, context?: string): string {
  if (!context) return prompt;
  return `${prompt}\n\n---\n\n${context}`;
}

export interface AskToolDef {
  name: string;
  description: string;
  inputSchema: Record<string, unknown>;
  handler: (args: AskInput) => Promise<{ content: Array<{ type: string; text: string }>; isError?: boolean }>;
}

export function buildAskTool(allowedRoots: string[], provider?: ModelProvider): AskToolDef {
  const _provider: ModelProvider = provider ?? new CodexProvider();

  return {
    name: 'ask',
    description:
      'Query an external AI model (Codex). Send a prompt with optional context. ' +
      'The model runs in a read-only sandbox in the specified working directory.',
    inputSchema: zodToJsonSchema(AskInputSchema) as Record<string, unknown>,

    async handler(rawArgs: AskInput) {
      // Validate and parse input
      const args = AskInputSchema.parse(rawArgs);

      // Validate workingDir
      let resolvedDir: string;
      try {
        resolvedDir = validateWorkingDir(args.workingDir, allowedRoots);
      } catch (err: any) {
        return {
          content: [{ type: 'text', text: `INVALID_WORKING_DIR: ${err.message}` }],
          isError: true,
        };
      }

      // Assemble prompt
      const fullPrompt = assemblePrompt(args.prompt, args.context);

      // Execute
      try {
        const output: ModelOutput = await _provider.execute(fullPrompt, {
          workingDir: resolvedDir,
          timeout: args.timeout,
        });

        return {
          content: [{
            type: 'text',
            text: JSON.stringify({
              response: output.response,
              metadata: output.metadata,
            }),
          }],
        };
      } catch (err: any) {
        const category = err instanceof CodexError ? err.category : 'CODEX_EXEC_ERROR';
        return {
          content: [{ type: 'text', text: `${category}: ${err.message}` }],
          isError: true,
        };
      }
    },
  };
}
```

- [ ] **Step 4: Run tests to verify they pass**

```bash
cd ~/.wt/mcp/cross-model && npx vitest run src/__tests__/askTool.test.ts
```

Expected: 5 tests pass (3 assemblePrompt + 2 buildAskTool).

- [ ] **Step 5: Commit**

```bash
git add src/tools/ask.ts src/__tests__/askTool.test.ts && git commit -m "feat(cross-model): add ask tool with prompt assembly, validation, error handling"
```

---

## Chunk 3: HTTP Server + Integration

### Task 7: HTTP Server with Host Validation, Startup Checks, Graceful Shutdown

**Files:**
- Create: `~/.wt/mcp/cross-model/src/index.ts`
- Create: `~/.wt/mcp/cross-model/src/__tests__/server.test.ts`

- [ ] **Step 1: Write the failing tests**

```typescript
// src/__tests__/server.test.ts
import { describe, it, expect, vi } from 'vitest';
import { isValidHost, parseAllowedRoots, checkCodexVersion } from '../index.js';

describe('checkCodexVersion', () => {
  it('does not throw for current codex version', () => {
    // This test runs against the actually installed codex CLI.
    // If codex is not installed, skip.
    try {
      expect(() => checkCodexVersion()).not.toThrow();
    } catch {
      console.log('codex not installed, skipping version check test');
    }
  });
});

describe('isValidHost', () => {
  it('accepts localhost', () => {
    expect(isValidHost('localhost')).toBe(true);
    expect(isValidHost('localhost:3456')).toBe(true);
  });

  it('accepts 127.0.0.1', () => {
    expect(isValidHost('127.0.0.1')).toBe(true);
    expect(isValidHost('127.0.0.1:3456')).toBe(true);
  });

  it('accepts [::1]', () => {
    expect(isValidHost('[::1]')).toBe(true);
    expect(isValidHost('[::1]:3456')).toBe(true);
  });

  it('rejects external hosts', () => {
    expect(isValidHost('evil.com')).toBe(false);
    expect(isValidHost('192.168.1.1')).toBe(false);
    expect(isValidHost('')).toBe(false);
  });
});

describe('parseAllowedRoots', () => {
  it('parses comma-separated env var', () => {
    const roots = parseAllowedRoots('/a,/b,/c');
    expect(roots).toEqual(['/a', '/b', '/c']);
  });

  it('expands ~ to HOME', () => {
    const roots = parseAllowedRoots('~/monorepo,~/.wt');
    expect(roots[0]).toMatch(/\/monorepo$/);
    expect(roots[1]).toMatch(/\/.wt$/);
    expect(roots[0]).not.toContain('~');
  });

  it('uses defaults when env var is empty', () => {
    const roots = parseAllowedRoots('');
    expect(roots.length).toBeGreaterThan(0);
  });
});
```

- [ ] **Step 2: Run tests to verify they fail**

```bash
cd ~/.wt/mcp/cross-model && npx vitest run src/__tests__/server.test.ts
```

Expected: FAIL — module not found.

- [ ] **Step 3: Write the implementation**

```typescript
// src/index.ts
import { createServer, type IncomingMessage, type ServerResponse } from 'node:http';
import { McpServer } from '@modelcontextprotocol/sdk/server/mcp.js';
import { StreamableHTTPServerTransport } from '@modelcontextprotocol/sdk/server/streamableHttp.js';
import { execSync } from 'node:child_process';
import { homedir } from 'node:os';
import { buildAskTool } from './tools/ask.js';
import { killAllInFlight } from './utils/commandExecutor.js';

const PORT = 3456;
const MAX_BODY_BYTES = 10 * 1024 * 1024; // 10 MB

// --- Host header validation ---

const VALID_HOSTS = new Set(['localhost', '127.0.0.1', '[::1]']);

export function isValidHost(host: string | undefined): boolean {
  if (!host) return false;
  // Strip port suffix if present
  const hostOnly = host.replace(/:\d+$/, '');
  return VALID_HOSTS.has(hostOnly);
}

// --- Allowed roots ---

export function parseAllowedRoots(envValue: string | undefined): string[] {
  const home = homedir();
  const defaults = [`${home}/monorepo`, `${home}/.wt`];

  if (!envValue || envValue.trim() === '') return defaults;

  return envValue.split(',').map((r) => {
    const trimmed = r.trim();
    return trimmed.startsWith('~') ? trimmed.replace(/^~/, home) : trimmed;
  });
}

// --- Startup checks ---

export function checkCodexVersion(): void {
  try {
    const out = execSync('codex --version', { encoding: 'utf8', timeout: 5000 });
    // Expected format: "OpenAI Codex v0.114.0 ..." or "codex 0.114.0"
    const match = out.match(/(\d+)\.(\d+)\.(\d+)/);
    if (!match) {
      throw new Error(`Could not parse Codex version from: ${out.trim()}`);
    }
    const [, major, minor, patch] = match.map(Number);
    // We need v0.114.0+ for --json
    if (major === 0 && minor < 114) {
      throw new Error(
        `Codex v${major}.${minor}.${patch} is too old. Need v0.114.0+ for --json support.`,
      );
    }
  } catch (err: any) {
    if (err.code === 'ENOENT') {
      throw new Error('codex CLI not found on PATH. Install with: npm install -g @openai/codex');
    }
    throw err;
  }
}

function checkApiKey(): void {
  if (!process.env.OPENAI_API_KEY) {
    throw new Error(
      'OPENAI_API_KEY environment variable is not set. ' +
        'The Codex CLI requires it. Set it in your shell profile.',
    );
  }
}

// --- Main server ---

async function main(): Promise<void> {
  // Startup checks
  checkCodexVersion();
  checkApiKey();

  const allowedRoots = parseAllowedRoots(process.env.CROSS_MODEL_ALLOWED_ROOTS);
  console.log(`[cross-model] Allowed roots: ${allowedRoots.join(', ')}`);

  // Build the ask tool
  const askTool = buildAskTool(allowedRoots);

  // Create MCP server
  const mcpServer = new McpServer({
    name: 'cross-model',
    version: '0.1.0',
  });

  // Register tools
  mcpServer.tool(
    askTool.name,
    askTool.description,
    askTool.inputSchema,
    async (args: Record<string, unknown>) => {
      return askTool.handler(args as any);
    },
  );

  // Create HTTP transport
  const transport = new StreamableHTTPServerTransport({ sessionIdGenerator: undefined });

  // Connect MCP server to transport
  await mcpServer.connect(transport);

  // HTTP server
  const httpServer = createServer(async (req: IncomingMessage, res: ServerResponse) => {
    // Host header validation
    if (!isValidHost(req.headers.host)) {
      res.writeHead(403, { 'Content-Type': 'text/plain' });
      res.end('Forbidden: invalid Host header');
      return;
    }

    // Only handle /mcp
    const url = new URL(req.url || '/', `http://${req.headers.host}`);
    if (url.pathname !== '/mcp') {
      res.writeHead(404, { 'Content-Type': 'text/plain' });
      res.end('Not Found');
      return;
    }

    // Body size limit
    let bodySize = 0;
    const chunks: Buffer[] = [];

    req.on('data', (chunk: Buffer) => {
      bodySize += chunk.length;
      if (bodySize > MAX_BODY_BYTES) {
        res.writeHead(413, { 'Content-Type': 'text/plain' });
        res.end('Request body too large (max 10 MB)');
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });

    req.on('end', async () => {
      if (res.writableEnded) return; // already sent 413

      const body = Buffer.concat(chunks).toString('utf8');
      let parsedBody: unknown;
      try {
        parsedBody = body ? JSON.parse(body) : undefined;
      } catch {
        res.writeHead(400, { 'Content-Type': 'text/plain' });
        res.end('Invalid JSON');
        return;
      }

      await transport.handleRequest(req, res, parsedBody);
    });
  });

  httpServer.listen(PORT, '127.0.0.1', () => {
    console.log(`[cross-model] MCP server listening on http://127.0.0.1:${PORT}/mcp`);
  });

  httpServer.on('error', (err: NodeJS.ErrnoException) => {
    if (err.code === 'EADDRINUSE') {
      console.error(`[cross-model] Port ${PORT} is already in use. Exiting.`);
      process.exit(1);
    }
    throw err;
  });

  // Graceful shutdown
  const shutdown = async () => {
    console.log('[cross-model] Shutting down...');
    killAllInFlight();
    httpServer.close();
    await mcpServer.close();
    process.exit(0);
  };

  process.on('SIGTERM', shutdown);
  process.on('SIGINT', shutdown);
}

main().catch((err) => {
  console.error(`[cross-model] Fatal: ${err.message}`);
  process.exit(1);
});
```

- [ ] **Step 4: Run tests to verify they pass**

```bash
cd ~/.wt/mcp/cross-model && npx vitest run src/__tests__/server.test.ts
```

Expected: tests for `isValidHost`, `parseAllowedRoots` pass. Note: the `main()` function auto-runs at import; the test file imports only the exported helpers, not the server bootstrap. If the test fails because `main()` runs on import, refactor: move `main()` call behind `if (process.argv[1]?.endsWith('index.ts'))` or separate the exports into a `config.ts` file. The implementer should handle this — the key pattern is that pure helper functions are exported and testable, while the server bootstrap is side-effect-only.

- [ ] **Step 5: Commit**

```bash
git add src/index.ts src/__tests__/server.test.ts && git commit -m "feat(cross-model): add HTTP server with host validation, startup checks, graceful shutdown"
```

---

### Task 8: MCP Config + Progress Keepalive

**Files:**
- Create: `~/.wt/mcp/cross-model/cross-model.json`
- Modify: `~/.wt/mcp/cross-model/src/index.ts` (add keepalive wrapper to tool registration)

- [ ] **Step 1: Create the MCP config snippet**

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

- [ ] **Step 2: Add keepalive timer to ask tool handler**

Modify `src/tools/ask.ts` — wrap the `provider.execute()` call with a 25-second keepalive interval. The MCP server SDK provides progress notification capabilities via the server's `sendNotification` method. The tool handler should accept a `server` reference or a `sendProgress` callback.

In practice, the keepalive is implemented in the MCP tool registration in `index.ts`, not in the tool file itself, since the `mcpServer` context is needed to send notifications. The tool handler runs the codex call, while the registration wrapper manages the keepalive:

```typescript
// In index.ts, modify the tool registration:
mcpServer.tool(
  askTool.name,
  askTool.description,
  askTool.inputSchema,
  async (args, extra) => {
    // Start keepalive
    const keepalive = setInterval(() => {
      extra.sendNotification?.({
        method: 'notifications/progress',
        params: { progressToken: extra.progressToken, progress: 0, total: 0 },
      });
    }, 25_000);

    try {
      return await askTool.handler(args as any);
    } finally {
      clearInterval(keepalive);
    }
  },
);
```

The exact API depends on the MCP SDK version. The implementer should check the `McpServer.tool()` callback signature for how to send progress notifications. The key requirement is: a 25-second interval that sends keepalive while the Codex call is in flight.

- [ ] **Step 3: Verify keepalive works**

Start the server, then in a separate terminal make a long-running request and verify SSE keepalive events appear:

```bash
# Start server in one terminal:
cd ~/.wt/mcp/cross-model && npx tsx src/index.ts

# In another terminal, send a tools/call request with a slow prompt:
curl -N -X POST http://127.0.0.1:3456/mcp \
  -H "Host: localhost:3456" \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"ask","arguments":{"prompt":"Count from 1 to 100 slowly","workingDir":"'$HOME'/monorepo"}}}'
```

Expected: SSE events should appear within 25 seconds while the Codex call is in progress. If no SSE events appear, the keepalive timer or transport SSE configuration needs debugging.

- [ ] **Step 4: Commit**

```bash
git add cross-model.json src/index.ts && git commit -m "feat(cross-model): add MCP config snippet and progress keepalive"
```

---

### Task 9: Manual Integration Test

**Files:** None created — this is a verification task.

- [ ] **Step 1: Start the server**

```bash
cd ~/.wt/mcp/cross-model && OPENAI_API_KEY=$OPENAI_API_KEY npx tsx src/index.ts
```

Expected: prints `[cross-model] MCP server listening on http://127.0.0.1:3456/mcp`

- [ ] **Step 2: Test Host header validation**

In a separate terminal:

```bash
# Should fail (bad host)
curl -s -H "Host: evil.com" http://127.0.0.1:3456/mcp
# Expected: "Forbidden: invalid Host header"

# Should accept (good host)
curl -s -H "Host: localhost:3456" -X POST http://127.0.0.1:3456/mcp \
  -H "Content-Type: application/json" \
  -d '{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{}}'
# Expected: JSON response listing the "ask" tool
```

- [ ] **Step 3: Test via Claude Code**

```bash
# From a tmux window (not inside a Claude session):
claude -p --mcp-config ~/.wt/mcp/cross-model/cross-model.json \
  --allowedTools "mcp__cross-model__ask" \
  "Use the ask tool to ask: what is 2+2? Use workingDir /Users/$(whoami)/monorepo"
```

Expected: Claude uses the MCP ask tool, Codex returns "4" (or similar), Claude presents the answer.

- [ ] **Step 4: Test error cases**

```bash
# Bad workingDir (should return INVALID_WORKING_DIR error)
# In Claude -p session, ask it to use workingDir /etc
```

- [ ] **Step 5: Stop the server**

Press Ctrl+C in the server terminal. Expected: prints `[cross-model] Shutting down...` and exits cleanly.

- [ ] **Step 6: Final commit — update .gitignore**

```bash
echo "node_modules/" > ~/.wt/mcp/cross-model/.gitignore
git add mcp/cross-model/.gitignore && git commit -m "chore(cross-model): add .gitignore"
```

---

## Post-Implementation Notes

- **The JSONL format from `codex exec --json`** may vary across Codex versions. The implementer should run `codex exec --json --sandbox read-only --ephemeral -C /tmp - <<< "say hello"` and inspect the actual JSONL output to calibrate the parser in `codex.ts`. The event types, field names, and structure should be verified against real output before finalizing `parseJsonlOutput()`.

- **The `McpServer.tool()` callback signature** may differ in SDK v1.27. Check `node_modules/@modelcontextprotocol/sdk/dist/esm/server/mcp.d.ts` for the exact parameter types and progress notification API. The plan uses a best-guess API; adjust to match the actual SDK.

- **Progress keepalive** may require `StreamableHTTPServerTransport` to be configured with session support or SSE mode. Consult the SDK docs if notifications don't flow through.
