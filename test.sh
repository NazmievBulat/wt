#!/usr/bin/env bash
set -euo pipefail

echo "=== o Integration Tests ==="
PASS=0; FAIL=0

trap 'o rm _test_smoke --force 2>/dev/null || true' EXIT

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
assert "o rm removes worktree"      o rm _test_smoke --force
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
