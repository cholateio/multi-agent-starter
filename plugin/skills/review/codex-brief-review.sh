#!/usr/bin/env bash
#
# codex-brief-review.sh [--print] [--session <id>] <brief-file>
#
# Hands a review brief to the codex reviewer WITHOUT letting any of its text
# reach a shell parser. The brief quotes the owner's request and names the
# project's REVIEW.md — repo-controlled text full of backticks and $(...).
# Pasted into a double-quoted command line, that text would be executed. Here
# the file is read into a variable and passed as ONE argv element: expansion
# results are never re-scanned by the shell.
#
# Appended to the brief, computed here rather than declared by the implementer:
#   - `kit delta` (new structure, touched judges, suppressions, dependencies)
#   - the diff of the root REVIEW.md from the gate's CERTIFIED tree to the
#     working tree. Not from HEAD: the batch includes commits made since the
#     baseline, so a loosened rubric may already be HEAD.
#
# --print   write the assembled brief to stdout (solo-reviewer path); no codex
# KIT_CODEX_COMPANION  override the companion script path (tests)
#
# Exit: 2 usage / unreadable or oversized brief; 3 reviewer unavailable; 4 the
# REVIEW.md diff is too large to send intact (2-4: nothing is sent); otherwise
# the companion's exit code.

set -uo pipefail

MAX_BRIEF_BYTES=65536
MAX_TOTAL_BYTES=120000   # one argv element must stay under the kernel's 128 KiB limit
MAX_JUDGE_BYTES=24000
EMPTY_TREE="4b825dc642cb6eb9a060e54bf8d69288fbee4904"

PRINT=0
SID="${KIT_SESSION_ID:-}"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --print) PRINT=1; shift ;;
        --session) SID="${2:-}"; shift 2 ;;
        --) shift; break ;;
        -*) echo "codex-brief-review: unknown option $1" >&2; exit 2 ;;
        *) break ;;
    esac
done
BRIEF_FILE="${1:-}"
if [[ -z "$BRIEF_FILE" || ! -f "$BRIEF_FILE" || ! -r "$BRIEF_FILE" ]]; then
    echo "codex-brief-review: brief file missing or unreadable: ${BRIEF_FILE:-<none>}" >&2
    exit 2
fi
SIZE=$(wc -c < "$BRIEF_FILE" | tr -d ' ')
if [[ ! "$SIZE" =~ ^[0-9]+$ || "$SIZE" -gt "$MAX_BRIEF_BYTES" ]]; then
    echo "codex-brief-review: brief is ${SIZE} bytes (limit ${MAX_BRIEF_BYTES}) — name files, do not paste them" >&2
    exit 2
fi
[[ "$SID" =~ ^[A-Za-z0-9_-]*$ ]] || { echo "codex-brief-review: invalid session id" >&2; exit 2; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/../../hooks/lib.sh"
TOP=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "codex-brief-review: not inside a git repository" >&2; exit 2; }

BRIEF=$(cat -- "$BRIEF_FILE"; printf x); BRIEF="${BRIEF%x}"

DELTA="(kit delta unavailable: kit CLI not found)"
CUR_TREE=""
if KIT_CLI_P=$(kit_cli_path) && command -v python3 >/dev/null 2>&1; then
    DELTA=$(KIT_SESSION_ID="$SID" python3 "$KIT_CLI_P" delta --root "$TOP" 2>&1) || DELTA="(kit delta failed: ${DELTA:0:300})"
    CUR_TREE=$(python3 "$KIT_CLI_P" verify --probe --root "$TOP" 2>/dev/null | sed -n 's/.*"tree": *"\([0-9a-f]*\)".*/\1/p')
fi

CERT=""
[[ -n "$SID" && -f "/tmp/claude-kit-baseline-${SID}" ]] && CERT=$(sed -n '2p' "/tmp/claude-kit-baseline-${SID}" 2>/dev/null)
if [[ -n "$CERT" ]] && git rev-parse --verify --quiet "${CERT}^{tree}" >/dev/null 2>&1; then
    JUDGE_NOTE="REVIEW.md, certified baseline -> working tree"
else
    CERT="$EMPTY_TREE"
    JUDGE_NOTE="REVIEW.md — NO certified baseline for this session: shown against the empty tree, review the whole file as new"
fi
if [[ -n "$CUR_TREE" ]]; then
    JUDGE_DIFF=$(git diff --no-color --no-ext-diff --text --no-renames "$CERT" "$CUR_TREE" -- REVIEW.md 2>/dev/null)
else
    JUDGE_DIFF=$(git diff --no-color --no-ext-diff --text --no-renames "$CERT" -- REVIEW.md 2>/dev/null)
fi
[[ -n "$JUDGE_DIFF" ]] || JUDGE_DIFF="(no change)"

# Sizes are BYTES (the kernel limit on one argv element is bytes; ${#var} would
# count characters). The judge diff and the instructions are never truncated:
# if the judge diff cannot fit, nothing is sent (exit 4) — a review that
# silently lost the rubric change would be worse than no review. Only the
# change list, placed last, may be cut, and the cut is announced.
bytes() { local LC_ALL=C; printf '%s' "${#1}"; }
if [[ "$(bytes "$JUDGE_DIFF")" -gt "$MAX_JUDGE_BYTES" ]]; then
    echo "codex-brief-review: the REVIEW.md diff since the baseline is $(bytes "$JUDGE_DIFF") bytes (limit ${MAX_JUDGE_BYTES}) — too large to hand over intact; nothing was sent. Review that file change by hand or split the batch." >&2
    exit 4
fi
[[ -n "$SID" ]] || JUDGE_NOTE="${JUDGE_NOTE} (no session id was passed: use --session <id>)"

HEAD_TEXT="REVIEW BRIEF (kit) — read every section before judging the diff.
${BRIEF}

=== Judge file: ${JUDGE_NOTE} ===
${JUDGE_DIFF}

=== How to use this ===
Important (verdict must not be approve while any stands): (1) structure in the change list or diff that the Request / Spec did not ask for and that implementing it did not require; (2) any entry under the judges or suppressions sections without a stated, legitimate reason — including a loosened REVIEW.md above; (3) conflict with a spec decision marked as having a reason; (4) correctness, security, data loss. Naming and style are nits.

=== Computed change list (kit delta; tool output, not the implementer's claim) ==="
ROOM=$(( MAX_TOTAL_BYTES - $(bytes "$HEAD_TEXT") - 200 ))
if [[ "$(bytes "$DELTA")" -gt "$ROOM" ]]; then
    DELTA="$(printf '%s' "$DELTA" | head -c "$ROOM" | iconv -f UTF-8 -t UTF-8 -c 2>/dev/null)
[change list truncated by codex-brief-review at ${ROOM} bytes — run kit delta for the rest]"
fi
TEXT="${HEAD_TEXT}
${DELTA}"

if [[ "$PRINT" -eq 1 ]]; then
    printf '%s\n' "$TEXT"
    exit 0
fi

COMPANION="${KIT_CODEX_COMPANION:-}"
if [[ -z "$COMPANION" ]]; then
    ROOT=$(node -e "const os=require('os'),fs=require('fs');const p=JSON.parse(fs.readFileSync(os.homedir()+'/.claude/plugins/installed_plugins.json','utf8'));process.stdout.write(p.plugins['codex@openai-codex'][0].installPath)" 2>/dev/null)
    COMPANION="${ROOT:+$ROOT/scripts/codex-companion.mjs}"
fi
if [[ -z "$COMPANION" || ! -f "$COMPANION" ]]; then
    echo "codex-brief-review: codex companion not found — the reviewer is UNAVAILABLE (report it; do not substitute a self-review)" >&2
    exit 3
fi
exec node "$COMPANION" adversarial-review --wait "$TEXT"
