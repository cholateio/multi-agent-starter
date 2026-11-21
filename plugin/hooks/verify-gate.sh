#!/usr/bin/env bash
#
# verify-gate.sh — Stop hook: were this project's declared checks run on the
# tree this turn leaves behind?
#
# The physical form of kit-judgment rules 3-4 (verified vs changed-but-
# unverified; a change after a green run resets it). It never runs a check:
# it compares the current working-tree hash with the stamp `kit verify`
# wrote for the fast lane (kit.toml [verify.fast]).
#
#   off      silent
#   observe  (default) record the state; leave a one-line reminder for the
#            next prompt when it is not green; never block
#   enforce  block ONCE per tree state (own-block loop guard, lib.sh) when
#            the state is not green. Red may still stop — after a fresh run.
#
# Small batches (the review gate's small-change threshold, gate-lib.sh) are
# recorded but never nagged or blocked, in either mode: tweaks stay cheap.
# Past that threshold the turn must also END WITH A 驗收卡 (checked on the
# final message text) — reminded in observe, blocked once in enforce.
#
# This gate is a freshness nudge and FAILS OPEN (records why, lets the stop
# through) on anything it cannot measure; the fail-closed gate is
# verify-final-review.sh.
#
# Deviation from v5 D15 (hooks = bash + jq + git): [verify] has exactly one
# parser, Python's tomllib behind `kit verify --probe`. A bash twin would
# disagree with it on some TOML encoding, and each such gap is a silent
# off-switch (plan review findings 9 and 11). No CLI -> nothing to enforce.
#
# Cross-file couplings: turn-start snapshot (classify-task.sh), baseline file
# (session-start.sh / verify-final-review.sh), reminder flag consumed by
# classify-task.sh, records summarized by `kit verify --stats`.

set -uo pipefail

command -v jq >/dev/null 2>&1 || exit 0

INPUT=$(cat 2>/dev/null || echo '{}')
STOP_ACTIVE=$(echo "$INPUT" | jq -r '.stop_hook_active // false' 2>/dev/null || echo "false")
SESSION_ID=$(echo "$INPUT" | jq -r '.session_id // "default"' 2>/dev/null || echo "default")
PROJECT_DIR=$(echo "$INPUT" | jq -r '.cwd // "."' 2>/dev/null || echo ".")
CWD="$PROJECT_DIR"
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
PROJ=$(kit_project_root) || exit 0
MODE=$(kit_verify_gate_mode)
[[ "$MODE" == "off" ]] && exit 0
source "$(dirname "${BASH_SOURCE[0]}")/gate-lib.sh"
cd "$PROJECT_DIR" 2>/dev/null || exit 0
git rev-parse --git-dir >/dev/null 2>&1 || exit 0

OWNBLOCK_FILE="/tmp/claude-kit-ownblock-verify-${SESSION_ID}"
NOTE_FILE="/tmp/claude-kit-verify-note-${SESSION_ID}"
TURNSTART_FILE="/tmp/claude-kit-turnstart-${SESSION_ID}"
BASELINE_FILE="/tmp/claude-kit-baseline-${SESSION_ID}"
STATE_DIR="${KIT_STATE_HOME:-${HOME:-/nonexistent}/.local/state/kit}/verify"

kit_ownblock_begin "$OWNBLOCK_FILE"

CURRENT_TREE=$(working_tree_hash)
CURRENT_HEAD=$(git rev-parse --verify HEAD 2>/dev/null || echo "unborn")
TOP=$(git rev-parse --show-toplevel 2>/dev/null || echo "$PROJ")
REPO_ID=$(printf '%s' "$TOP" | sha1sum 2>/dev/null | cut -c1-12)

# record <state> <small 0|1> [card 0|1]: one JSONL line per judged stop (never fatal)
record() {
    mkdir -p "$STATE_DIR" 2>/dev/null || return 0
    jq -cn --arg ts "$(date -Is 2>/dev/null || date 2>/dev/null || echo unknown)" --arg repo "${REPO_ID:-unknown}" \
        --arg sid "$SESSION_ID" --arg tree "${CURRENT_TREE:-}" --arg state "$1" --arg mode "$MODE" \
        --argjson small "${2:-0}" --argjson card "${3:-1}" \
        '{ts:$ts,repo:$repo,session:$sid,tree:$tree,state:$state,mode:$mode,small:($small==1),card:($card==1)}' \
        >> "$STATE_DIR/log.jsonl" 2>/dev/null || true
}

# This turn left the tree and HEAD exactly as it found them -> nothing to ask.
if [[ -n "$CURRENT_TREE" && -f "$TURNSTART_FILE" ]]; then
    if [[ "$(sed -n '1p' "$TURNSTART_FILE" 2>/dev/null)" == "$CURRENT_TREE" \
          && "$(sed -n '2p' "$TURNSTART_FILE" 2>/dev/null)" == "$CURRENT_HEAD" ]]; then
        exit 0
    fi
fi

KIT_CLI=$(kit_cli_path) || { record probe-failed 0; exit 0; }
command -v python3 >/dev/null 2>&1 || { record probe-failed 0; exit 0; }
PROBE=$(timeout "${KIT_VERIFY_PROBE_TIMEOUT:-3}" python3 "$KIT_CLI" verify --probe --tree "$CURRENT_TREE" --root "$TOP" 2>/dev/null) \
    || { record probe-failed 0; exit 0; }
CONFIG=$(printf '%s' "$PROBE" | jq -r '.config // ""' 2>/dev/null)
FAST_N=$(printf '%s' "$PROBE" | jq -r '.fast // 0' 2>/dev/null)
STATE=$(printf '%s' "$PROBE" | jq -r '.state // ""' 2>/dev/null)
case "$CONFIG" in absent|valid|invalid) ;; *) record probe-failed 0; exit 0 ;; esac
[[ "$FAST_N" =~ ^[0-9]+$ ]] || { record probe-failed 0; exit 0; }

# Nothing declared (no [verify], an empty one, slow-only): not this gate's business.
[[ "$CONFIG" == "absent" || ( "$CONFIG" == "valid" && "$FAST_N" -eq 0 ) ]] && exit 0

if [[ "$STATE" == "unmeasurable" || -z "$CURRENT_TREE" ]]; then
    record unmeasurable 0
    exit 0
fi

# Small batch (same rule as the review gate's small-allow): record, stay quiet.
CERT_TREE=""
[[ -f "$BASELINE_FILE" ]] && CERT_TREE=$(sed -n '2p' "$BASELINE_FILE" 2>/dev/null)
SCAN_FAILED=0
SENSITIVE_HIT=0
PROTECTED_LIST="$(kit_toml_protected "$PROJ" 2>/dev/null)"
batch_measure
SMALL=0
if [[ "$BATCH_MEASURABLE" -eq 1 && "$SENSITIVE_HIT" -eq 0 \
      && "$BATCH_FILES" -le "$SMALL_MAX_FILES" && "$BATCH_TOTAL" -le "$SMALL_MAX_LINES" ]]; then
    SMALL=1
fi

# The 驗收卡 (v5.2): a turn that leaves a batch past the small threshold must
# end with the card. Asked here because the prose rule alone did not produce
# it (tests/evals.md 2026-11-21: 0/3 on haiku). Judged on the final message
# text the Stop input carries; an input without that field asks for nothing.
CARD=1
if [[ "$SMALL" -eq 0 ]] && printf '%s' "$INPUT" | jq -e 'has("last_assistant_message")' >/dev/null 2>&1; then
    # one jq process, no `| grep -q`: with pipefail, grep quitting at the first match
    # on a long message kills jq (SIGPIPE) and a valid card would read as missing
    printf '%s' "$INPUT" | jq -e '(.last_assistant_message // "") | tostring | test("(^|\n)#{1,6}[ \t]*驗收卡")' \
        >/dev/null 2>&1 || CARD=0
fi

record "$STATE" "$SMALL" "$CARD"

if [[ "$STATE" == "green" && "$CARD" -eq 1 ]]; then
    kit_ownblock_clear "$OWNBLOCK_FILE"
    rm -f "$NOTE_FILE" 2>/dev/null
    exit 0
fi
[[ "$SMALL" -eq 1 ]] && exit 0

case "$STATE" in
    green)         MSG="" ;;
    missing|stale) MSG="the project's fast checks (kit.toml [verify.fast]) have not been run on this working tree. Run: kit verify" ;;
    invalid)       MSG="kit.toml [verify] is invalid, so no check can run. Run: kit doctor  (it prints the errors)" ;;
    *)             MSG="the project's fast checks ran on this working tree and are NOT green (${STATE}). Fix and re-run kit verify — or, if you must stop here, say so and mark needs_human in your 驗收卡" ;;
esac
if [[ "$CARD" -eq 0 ]]; then
    CARD_MSG="this batch is past the small-change threshold and the turn did not end with a 驗收卡. Run /kit:verify and finish with the card (## 驗收卡: 驗收條件 / 我的假設 / 結構性變更 with the kit delta output / 未完成項目)"
    MSG="${MSG:+${MSG}; and }${CARD_MSG}"
fi

if [[ "$MODE" != "enforce" ]]; then
    printf 'KIT_VERIFY: the last turn ended with %s\n' "$MSG" > "$NOTE_FILE" 2>/dev/null || true
    exit 0
fi

if [[ "$STOP_ACTIVE" == "true" ]] && kit_ownblock_pass "$CURRENT_TREE" "$CURRENT_HEAD"; then
    exit 0
fi
if ! kit_ownblock_record "$OWNBLOCK_FILE" "$CURRENT_TREE" "$CURRENT_HEAD" && [[ "$STOP_ACTIVE" == "true" ]]; then
    exit 0
fi

REASON="Verify check: ${MSG}.
kit verify prints each check's result and records which tree it ran on; this gate only compares that record with the current tree and asks once per tree state. Paste the KIT_VERIFY summary line into your report."
jq -n --arg reason "$REASON" '{decision: "block", reason: $reason}'
exit 0
