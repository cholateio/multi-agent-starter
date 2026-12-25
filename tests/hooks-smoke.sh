#!/usr/bin/env bash
# tests/hooks-smoke.sh - behavioral tests for the kit's plugin/hooks/*.sh
#
# Same style as tests/smoke.sh: bash-only, PASS/FAIL per assertion, summary
# line, exit 1 on any failure. Differences: the hooks under test REQUIRE jq
# (they no-op without it), so this suite needs jq too - if jq is missing we
# print SKIP and exit 0 (that machine's hooks are no-ops anyway).
#
# Deliberately no `set -e`: we assert on exit codes of commands that are
# expected to fail.

set -uo pipefail

KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOKS="$KIT_ROOT/plugin/hooks"

if ! command -v jq >/dev/null 2>&1; then
  echo "SKIP hooks-smoke: jq not installed (kit hooks are no-ops without jq)"
  exit 0
fi
if ! command -v git >/dev/null 2>&1; then
  echo "SKIP hooks-smoke: git not installed"
  exit 0
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/kit-hooks-smoke.XXXXXX")"
# unique per-run session-id prefix so /tmp marker files can't collide with
# real sessions or a parallel test run. Every session id is "${SID_PREFIX}-<suffix>", and
# the cleanup glob keeps that dash: "hooksmoke-123*" would also delete the markers of a
# concurrent run whose pid starts with 123 (pid_max can be 5 digits: 123 vs 12345)
SID_PREFIX="hooksmoke-$$"
cleanup() { rm -rf "$WORK" /tmp/claude-*-"${SID_PREFIX}"-* 2>/dev/null; }
# hermetic: nothing from the caller's shell (an isolated-HOME experiment, a Claude Code
# session) may point the hooks at shared state — KIT_STATE_HOME / XDG / CLAUDE_* / GIT_*
unset KIT_STATE_HOME KIT_CONFIG_HOME KIT_CACHE_HOME KIT_DATA_HOME KIT_GUARD_CONFIG_DIR KIT_SESSION_ID \
      KIT_PROFILE XDG_CONFIG_HOME CLAUDE_CONFIG_DIR CLAUDE_ENV_FILE CLAUDE_PROJECT_DIR \
      GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_CONFIG_GLOBAL
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# git isolation (same pattern as tests/smoke.sh)
GIT_ID_CFG="$WORK/gitconfig-identity"
cat > "$GIT_ID_CFG" <<'EOF'
[user]
	name = Hooks Smoke
	email = hooks@example.test
EOF
FAKE_HOME="$WORK/home"
mkdir -p "$FAKE_HOME"

PASS_COUNT=0
FAIL_COUNT=0
pass() { PASS_COUNT=$((PASS_COUNT + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); printf 'FAIL %s (%s)\n' "$1" "$2"; }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "got [$2] want [$3]"; fi; }
assert_contains() { if printf '%s\n' "$2" | grep -qF -- "$3"; then pass "$1"; else fail "$1" "missing text: [$3]"; fi; }
assert_not_contains() { if printf '%s\n' "$2" | grep -qF -- "$3"; then fail "$1" "unexpectedly contains: [$3]"; else pass "$1"; fi; }
assert_file_exists() { if [ -e "$2" ]; then pass "$1"; else fail "$1" "missing: $2"; fi; }
assert_file_absent() { if [ ! -e "$2" ]; then pass "$1"; else fail "$1" "unexpectedly present: $2"; fi; }

# run_hook <hook-path> <stdin-json> [KIT_PROFILE value] [VAR=val ...]
# sets OUT (stdout), ERR (stderr) and CODE. Env is controlled: git/HOME
# isolation, an explicit KIT_PROFILE (default full), the kit toggles forced
# to their defaults (a developer's shell could carry KIT_PROTECT=off or the
# v4.8 KIT_REVIEW_GATE=off, which would silently pass every block test), and
# CLAUDE_PROJECT_DIR cleared so hooks fall back to the fixture cwd instead
# of the kit repo this suite runs from. Extra VAR=val args override any of
# these (env(1): later assignments win).
run_hook() {
  local hook="$1" json="$2" profile="${3:-full}"
  shift 3 2>/dev/null || shift $#
  OUT="$(printf '%s' "$json" | GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$GIT_ID_CFG" \
        HOME="$FAKE_HOME" env KIT_PROFILE="$profile" KIT_PROTECT=on KIT_BREAKER=on \
        KIT_REVIEW_GATE=on KIT=on KIT_CONFIG_HOME= CLAUDE_PROJECT_DIR= CLAUDE_PLUGIN_ROOT="$KIT_ROOT/plugin" "$@" bash "$hook" 2>"$WORK/last-stderr")"
  CODE=$?
  ERR="$(cat "$WORK/last-stderr" 2>/dev/null)"
}

# valid_marker <path> <codex|solo>: write a v4.0 evidence marker (a bare
# touch no longer satisfies the Stop gate)
valid_marker() {
  printf 'reviewed-by=%s verdict=approve scope="smoke fixture" date=2026-01-01\n' "$2" > "$1"
}

# py_lines <n>: n lines of trivial python on stdout. v4.3: the Stop gate
# auto-allows small cumulative changes, so every block-expecting business
# fixture must exceed the threshold (150 lines since 2026-07-20) to keep testing
# the block path; 1-line fixtures now legitimately pass the gate.
py_lines() { local i; for ((i=1; i<=$1; i++)); do echo "print('line $i')"; done; }

# git_f: git against a fixture dir under the same isolation
git_f() {
  local d="$1"; shift
  GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$GIT_ID_CFG" HOME="$FAKE_HOME" git -C "$d" "$@"
}

# kit_toml_fixture <dir> [protected-entry ...]: v5 activation marker (same
# shape as the kit's own kit.toml); entries are written one per line.
kit_toml_fixture() {
  local d="$1" e; shift
  {
    echo '# kit.toml — multi-agent-kit project marker. Kit hooks and git guards activate only when this file exists.'
    echo 'kit = 5'
    echo 'visibility = "public"'
    echo 'license = "MIT"'
    echo 'readme_lang = "en"'
    echo 'protected = ['
    for e in "$@"; do printf '  "%s",\n' "$e"; done
    echo ']'
  } > "$d/kit.toml"
}

# make_plain_repo <dir>: fixture git repo with one initial commit (README.md
# only) and NO kit.toml — the kit hooks must stay silent there (v5 gate)
make_plain_repo() {
  mkdir -p "$1"
  git_f "$1" init -q -b main
  echo "fixture" > "$1/README.md"
  git_f "$1" add -A
  git_f "$1" commit -q -m "fixture: initial"
}

# make_repo <dir> [protected-entry ...]: kit-activated fixture repo —
# README.md + kit.toml in the initial commit (v5: kit.toml is the activation
# marker and the protected-zone list)
make_repo() {
  mkdir -p "$1"
  git_f "$1" init -q -b main
  echo "fixture" > "$1/README.md"
  kit_toml_fixture "$@"
  git_f "$1" add -A
  git_f "$1" commit -q -m "fixture: initial"
}

# baseline helpers
baseline_head() { sed -n '1p' "$1" 2>/dev/null; }
baseline_tree() { sed -n '2p' "$1" 2>/dev/null; }

# ===========================================================================
# H0 - hooks must be executable (Claude Code invokes them directly; run_hook
# below uses `bash <hook>` and would mask a lost exec bit)
# ===========================================================================
for h in session-start.sh classify-task.sh verify-final-review.sh protect-paths.sh tool-breaker.sh inject-rules.sh; do
  if [ -x "$HOOKS/$h" ]; then pass "h0: exec bit on $h"; else fail "h0: exec bit on $h" "not executable"; fi
done

# Hooks ship ENABLED (v3.5+): plugin/hooks/hooks.json must hold the kit events DIRECTLY
# under "hooks" — a leftover disabled-key or an extra nesting level would
# silently disable everything. v4.0 adds PreToolUse + PostToolUseFailure.
if jq -e '.hooks | has("SessionStart") and has("UserPromptSubmit") and has("Stop") and has("PreToolUse") and has("PostToolUseFailure")' \
     "$KIT_ROOT/plugin/hooks/hooks.json" >/dev/null 2>&1; then
  pass "h0: hooks.json ships kit hooks enabled with event keys directly"
else
  fail "h0: hooks.json ships kit hooks enabled with event keys directly" "hooks key missing or missing an event"
fi

# ===========================================================================
# A - v5 activation gate (plugin/hooks/lib.sh). The plugin fires in EVERY
# directory; each hook must stay silent unless the project root carries
# kit.toml, yield to a half-migrated v4 layout (.claude/kit-version), and
# honor the user-only KIT=off master switch. Each input below provably
# produces output in an active project (act-0 controls) so silence means
# the gate fired, not that the input was inert.
# ===========================================================================
RA="$WORK/a-active"; make_repo "$RA"
RN="$WORK/a-nokit";  make_plain_repo "$RN"
RV="$WORK/a-v4";     make_repo "$RV"; mkdir -p "$RV/.claude"
echo "v4.10.0 abcdef0 2026-01-01" > "$RV/.claude/kit-version"
for d in "$RA" "$RN" "$RV"; do py_lines 200 > "$d/app.py"; done

# act_json <hook> <dir> <sid>: an input that makes <hook> speak in an active project
act_json() {
  case "$1" in
    session-start.sh) printf '{"session_id":"%s","cwd":"%s","hook_event_name":"SessionStart","source":"startup"}' "$3" "$2" ;;
    classify-task.sh) printf '{"session_id":"%s","cwd":"%s","hook_event_name":"UserPromptSubmit","prompt":"hello there"}' "$3" "$2" ;;
    protect-paths.sh) printf '{"session_id":"%s","cwd":"%s","hook_event_name":"PreToolUse","tool_name":"Edit","tool_input":{"file_path":"%s/hooks/lib.sh"}}' "$3" "$2" "$KIT_ROOT/plugin" ;;
    tool-breaker.sh)  printf '{"session_id":"%s","cwd":"%s","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"pytest -q | tail && git commit -m x"}}' "$3" "$2" ;;
    verify-final-review.sh) printf '{"session_id":"%s","cwd":"%s","hook_event_name":"Stop","stop_hook_active":false}' "$3" "$2" ;;
  esac
}
for h in session-start.sh classify-task.sh protect-paths.sh tool-breaker.sh verify-final-review.sh; do
  run_hook "$HOOKS/$h" "$(act_json "$h" "$RA" "${SID_PREFIX}-act0-$h")"
  if [ -n "$OUT" ]; then pass "act-0: $h speaks in an active kit project (control)"; else fail "act-0: $h speaks in an active kit project (control)" "empty stdout, code $CODE"; fi
  run_hook "$HOOKS/$h" "$(act_json "$h" "$RN" "${SID_PREFIX}-act1-$h")"
  assert_eq "act-1: $h exit 0 without kit.toml" "$CODE" "0"
  assert_eq "act-1: $h silent without kit.toml" "$OUT" ""
  run_hook "$HOOKS/$h" "$(act_json "$h" "$RV" "${SID_PREFIX}-act2-$h")"
  assert_eq "act-2: $h exit 0 on v4 layout" "$CODE" "0"
  assert_eq "act-2: $h yields (silent) on v4 layout" "$OUT" ""
  assert_contains "act-2: $h stderr names the v4 layout" "$ERR" "v4 layout detected"
  run_hook "$HOOKS/$h" "$(act_json "$h" "$RA" "${SID_PREFIX}-act3-$h")" full KIT=off
  assert_eq "act-3: $h exit 0 with KIT=off" "$CODE" "0"
  assert_eq "act-3: $h silent with KIT=off" "$OUT" ""
done
# CLAUDE_PROJECT_DIR (session root) wins over a cwd that lacks kit.toml
run_hook "$HOOKS/session-start.sh" "$(act_json session-start.sh "$RN" "${SID_PREFIX}-act4")" full CLAUDE_PROJECT_DIR="$RA"
if [ -n "$OUT" ]; then pass "act-4: CLAUDE_PROJECT_DIR with kit.toml activates"; else fail "act-4: CLAUDE_PROJECT_DIR with kit.toml activates" "empty"; fi
run_hook "$HOOKS/session-start.sh" "$(act_json session-start.sh "$RA" "${SID_PREFIX}-act5")" full CLAUDE_PROJECT_DIR="$RN"
assert_eq "act-5: CLAUDE_PROJECT_DIR without kit.toml silences" "$OUT" ""

# lib.sh helpers, sourced directly
LIBT="$WORK/a-lib"; mkdir -p "$LIBT"
lib_run() { HOME="$FAKE_HOME" KIT_CONFIG_HOME= bash -c 'source "$1/lib.sh"; shift; "$@"' _ "$HOOKS" "$@" 2>"$WORK/lib-stderr"; }
cat > "$LIBT/kit.toml" <<'EOF'
kit = 5
visibility = "public"   # trailing comment on a scalar is fine
protected = [
  "src/legacy/*", # inline comment on an entry line is NOT allowed
]
EOF
OUTL="$(lib_run kit_toml_protected "$LIBT")"; RCL=$?
assert_eq "act-6: kit_toml_protected rejects inline comment (rc 2)" "$RCL" "2"
assert_eq "act-6: kit_toml_protected prints nothing on inline comment" "$OUTL" ""
assert_contains "act-6: inline comment diagnosed on stderr" "$(cat "$WORK/lib-stderr")" "kit.toml protected: inline comment"
assert_eq "act-7: kit_toml_scalar reads visibility" "$(lib_run kit_toml_scalar "$LIBT" visibility)" "public"
assert_eq "act-7: kit_toml_scalar reads bare int" "$(lib_run kit_toml_scalar "$LIBT" kit)" "5"
assert_eq "act-7: kit_toml_scalar missing key is empty" "$(lib_run kit_toml_scalar "$LIBT" nosuch)" ""
assert_eq "act-7: kit_toml_scalar missing file is empty" "$(lib_run kit_toml_scalar "$WORK/nowhere" visibility)" ""
cat > "$LIBT/kit.toml" <<'EOF'
kit = 5
protected = [              # comment on the header line is allowed (template style)
  # one entry per line
  "src/legacy/*",
  'vault/',

  "*.secret"
]
[privacy]
protected = ["not/top/level"]
EOF
assert_eq "act-8: kit_toml_protected parses entries (comments, blanks, literal strings)" "$(lib_run kit_toml_protected "$LIBT" | tr '\n' '|')" "src/legacy/*|vault/|*.secret|"
printf 'kit = 5\nprotected = []\n' > "$LIBT/kit.toml"
OUTL="$(lib_run kit_toml_protected "$LIBT")"; RCL=$?
assert_eq "act-8: empty inline array -> no entries, rc 0" "$OUTL|$RCL" "|0"
printf 'kit = 5\nprotected = [\n  "a/*",\n' > "$LIBT/kit.toml"
OUTL="$(lib_run kit_toml_protected "$LIBT")"; RCL=$?
assert_eq "act-8: unterminated array -> rc 2, nothing printed" "$OUTL|$RCL" "|2"
assert_eq "act-9: kit_profile defaults to full" "$(KIT_PROFILE= lib_run kit_profile)" "full"
mkdir -p "$FAKE_HOME/.config/kit"; printf 'kit_root = "/x"\nprofile = "solo"\n' > "$FAKE_HOME/.config/kit/config.toml"
assert_eq "act-9: kit_profile reads ~/.config/kit/config.toml" "$(KIT_PROFILE= lib_run kit_profile)" "solo"
assert_eq "act-9: KIT_PROFILE env wins over config" "$(KIT_PROFILE=full lib_run kit_profile)" "full"
rm -rf "$FAKE_HOME/.config/kit"

# ===========================================================================
# H1 - session-start.sh
# ===========================================================================
SS="$HOOKS/session-start.sh"
R1="$WORK/h1-repo"
make_repo "$R1"
SID1="${SID_PREFIX}-h1"
BASELINE1="/tmp/claude-kit-baseline-${SID1}"

run_hook "$SS" "{\"session_id\":\"${SID1}\",\"cwd\":\"${R1}\",\"hook_event_name\":\"SessionStart\",\"source\":\"startup\"}"
assert_eq "h1: exit 0" "$CODE" "0"
CTX="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)"
EVT="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.hookEventName // ""' 2>/dev/null)"
assert_eq "h1: hookEventName is SessionStart" "$EVT" "SessionStart"
assert_contains "h1: context announces full profile" "$CTX" "Active profile: full"
assert_contains "h1: context carries codex marker path" "$CTX" "/tmp/claude-codex-reviewed-${SID1}"
assert_contains "h1: context carries self marker path" "$CTX" "/tmp/claude-reviewed-${SID1}"
assert_contains "h1: context carries skip marker path" "$CTX" "/tmp/claude-skip-review-${SID1}"
assert_contains "h1: context carries defer path (v4.9)" "$CTX" "/tmp/claude-kit-defer-${SID1}"
assert_contains "h1: skip line covers model-judged mode (v4.9)" "$CTX" "model-judged"
assert_contains "h1: rules line points at the injected KIT_RULES groups" "$CTX" "KIT_RULES[core] and KIT_RULES[judgment]"
assert_not_contains "h1: no .claude/rules claim in v5" "$CTX" "Workflow rules: .claude/rules"
assert_contains "h1: skills named /kit:review" "$CTX" "/kit:review"
assert_contains "h1: skills named /kit:skip-review" "$CTX" "/kit:skip-review"
assert_not_contains "h1: no v4 skill names" "$CTX" "/kit-review"
assert_contains "s-v5-1: version read from plugin.json" "$CTX" "multi-agent kit $(jq -r .version "$KIT_ROOT/plugin/.claude-plugin/plugin.json")"
assert_contains "s-v5-1: plugin root line" "$CTX" "- Plugin root: $KIT_ROOT/plugin"
assert_contains "s-v5-2: kit.toml summary line" "$CTX" "- Project: kit.toml visibility=public protected=0"
assert_contains "s-v5-2: guard line reports an unset hooksPath" "$CTX" "- Guard: hooksPath=UNSET gitleaks="
assert_contains "h1: full context names codex reviewer" "$CTX" "reviewer=codex("
assert_not_contains "h1: full context has no researcher field" "$CTX" "researcher="
assert_not_contains "h1: full context has no gemini" "$CTX" "gemini"
assert_file_exists "h1: baseline recorded" "$BASELINE1"
HEAD1="$(git_f "$R1" rev-parse HEAD)"
assert_eq "h1: baseline line1 is session-start HEAD" "$(baseline_head "$BASELINE1")" "$HEAD1"
if baseline_tree "$BASELINE1" | grep -qE '^[0-9a-f]{40}$'; then
  pass "h1: baseline line2 is a tree hash"
else
  fail "h1: baseline line2 is a tree hash" "got [$(baseline_tree "$BASELINE1")]"
fi

# write-if-missing: resume/compact must not move an existing baseline
printf 'SENTINEL\n' > "$BASELINE1"
run_hook "$SS" "{\"session_id\":\"${SID1}\",\"cwd\":\"${R1}\",\"source\":\"resume\"}"
assert_eq "h1: rerun exit 0" "$CODE" "0"
assert_eq "h1: existing baseline untouched on rerun" "$(cat "$BASELINE1")" "SENTINEL"

# RE-ANCHOR (v4.0): compact/resume must inject the re-anchor block; a fresh
# startup must not (nothing has been squeezed out of context yet)
SID1E="${SID_PREFIX}-h1e"
run_hook "$SS" "{\"session_id\":\"${SID1E}\",\"cwd\":\"${R1}\",\"source\":\"compact\"}"
CTX="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)"
assert_contains "h1: compact source injects RE-ANCHOR" "$CTX" "RE-ANCHOR"
assert_contains "s-v5-5: re-anchor orders an AGENTS.md re-read" "$CTX" "AGENTS.md"
assert_contains "s-v5-5: re-anchor names kit.toml [protected]" "$CTX" "kit.toml [protected]"
run_hook "$SS" "{\"session_id\":\"${SID_PREFIX}-h1f\",\"cwd\":\"${R1}\",\"source\":\"resume\"}"
CTX="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)"
assert_contains "h1: resume source injects RE-ANCHOR" "$CTX" "RE-ANCHOR"
run_hook "$SS" "{\"session_id\":\"${SID_PREFIX}-h1g\",\"cwd\":\"${R1}\",\"source\":\"startup\"}"
CTX="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)"
assert_not_contains "h1: startup has no RE-ANCHOR" "$CTX" "RE-ANCHOR"

# solo profile announced
SID1B="${SID_PREFIX}-h1b"
run_hook "$SS" "{\"session_id\":\"${SID1B}\",\"cwd\":\"${R1}\"}" solo
CTX="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)"
assert_contains "h1: solo profile announced" "$CTX" "Active profile: solo"
assert_not_contains "h1: solo context has no researcher mention" "$CTX" "researcher"

# non-git cwd: still valid JSON, no baseline written
NONGIT="$WORK/h1-nongit"
mkdir -p "$NONGIT"
kit_toml_fixture "$NONGIT"
SID1C="${SID_PREFIX}-h1c"
run_hook "$SS" "{\"session_id\":\"${SID1C}\",\"cwd\":\"${NONGIT}\"}"
assert_eq "h1: non-git exit 0" "$CODE" "0"
EVT="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.hookEventName // ""' 2>/dev/null)"
assert_eq "h1: non-git still emits valid JSON" "$EVT" "SessionStart"
assert_file_absent "h1: non-git records no baseline" "/tmp/claude-kit-baseline-${SID1C}"

# S-v5: plugin.json missing -> version "unknown"; protected count; malformed
# list surfaces loudly; guard status; KIT_SESSION_ID via CLAUDE_ENV_FILE;
# profile from ~/.config/kit/config.toml
ss_ctx() { CTX="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)"; }
run_hook "$SS" "{\"session_id\":\"${SID_PREFIX}-s5a\",\"cwd\":\"${R1}\"}" full CLAUDE_PLUGIN_ROOT="$WORK/nowhere"
ss_ctx; assert_contains "s-v5-1: missing plugin.json -> version unknown" "$CTX" "multi-agent kit unknown"
RS5="$WORK/s5-repo"; make_repo "$RS5" "src/legacy/" "vault/"
run_hook "$SS" "{\"session_id\":\"${SID_PREFIX}-s5b\",\"cwd\":\"${RS5}\"}"
ss_ctx; assert_contains "s-v5-2: protected entries counted" "$CTX" "visibility=public protected=2"
printf 'kit = 5\nvisibility = "private"\nprotected = [\n  "a/*", # bad\n]\n' > "$RS5/kit.toml"
run_hook "$SS" "{\"session_id\":\"${SID_PREFIX}-s5c\",\"cwd\":\"${RS5}\"}"
ss_ctx; assert_contains "s-v5-2: malformed protected list reported, not counted as 0" "$CTX" "visibility=private protected=MALFORMED"
printf '[core]\n\thooksPath = /x/git-hooks\n' > "$WORK/gitcfg-hooks"
mkdir -p "$WORK/fakebin"; printf '#!/bin/sh\nexit 0\n' > "$WORK/fakebin/gitleaks"; chmod +x "$WORK/fakebin/gitleaks"
run_hook "$SS" "{\"session_id\":\"${SID_PREFIX}-s5d\",\"cwd\":\"${R1}\"}" full GIT_CONFIG_GLOBAL="$WORK/gitcfg-hooks" PATH="$WORK/fakebin:$PATH"
ss_ctx; assert_contains "s-v5-2: guard line sees the global hooksPath" "$CTX" "- Guard: hooksPath=set gitleaks="
# review R3-1: a gitleaks that is only on PATH is NOT the guard's (PATH is caller-controlled)
assert_contains "s-v5-2: PATH-only gitleaks is not used (R3-1)" "$CTX" "gitleaks=MISSING"
FAKEGL_SHA="$(sha256sum < "$WORK/fakebin/gitleaks" | cut -d' ' -f1)"
mkdir -p "$WORK/kc13b"; printf 'gitleaks_path = "%s"\ngitleaks_sha256 = "%s"\n' "$WORK/fakebin/gitleaks" "$FAKEGL_SHA" > "$WORK/kc13b/config.toml"
run_hook "$SS" "{\"session_id\":\"${SID_PREFIX}-s5d1\",\"cwd\":\"${R1}\"}" full GIT_CONFIG_GLOBAL="$WORK/gitcfg-hooks" KIT_CONFIG_HOME="$WORK/kc13b"
ss_ctx; assert_contains "s-v5-2: a recorded absolute gitleaks_path is used (R3-1)" "$CTX" "- Guard: hooksPath=set gitleaks=ok"
# review O3/F13: gitleaks in config.toml tools_dir (off PATH) is found like the guard finds it
NOGLP=""; IFS=: read -ra _pp <<< "$PATH"; for d in "${_pp[@]}"; do [ -x "$d/gitleaks" ] || NOGLP="${NOGLP:+$NOGLP:}$d"; done
mkdir -p "$WORK/kc13" "$WORK/tooldir13"; cp "$WORK/fakebin/gitleaks" "$WORK/tooldir13/gitleaks"
printf 'tools_dir = "%s"\ngitleaks_sha256 = "%s"\n' "$WORK/tooldir13" "$FAKEGL_SHA" > "$WORK/kc13/config.toml"
run_hook "$SS" "{\"session_id\":\"${SID_PREFIX}-s5d2\",\"cwd\":\"${R1}\"}" full GIT_CONFIG_GLOBAL="$WORK/gitcfg-hooks" PATH="$NOGLP" KIT_CONFIG_HOME="$WORK/kc13"
ss_ctx; assert_contains "s-v5-2: gitleaks found via tools_dir" "$CTX" "gitleaks=ok"
# review R4-1: only a binary whose sha256 equals the recorded gitleaks_sha256 counts
printf '#!/bin/sh\nexit 0\n# replaced\n' > "$WORK/tooldir13/gitleaks"
run_hook "$SS" "{\"session_id\":\"${SID_PREFIX}-s5d4\",\"cwd\":\"${R1}\"}" full GIT_CONFIG_GLOBAL="$WORK/gitcfg-hooks" PATH="$NOGLP" KIT_CONFIG_HOME="$WORK/kc13"
ss_ctx; assert_contains "s-v5-2: a replaced tools_dir gitleaks is reported REPLACED (R4-1)" "$CTX" "gitleaks=REPLACED"
printf 'tools_dir = "%s"\n' "$WORK/tooldir13" > "$WORK/kc13/config.toml"
run_hook "$SS" "{\"session_id\":\"${SID_PREFIX}-s5d5\",\"cwd\":\"${R1}\"}" full GIT_CONFIG_GLOBAL="$WORK/gitcfg-hooks" PATH="$NOGLP" KIT_CONFIG_HOME="$WORK/kc13"
ss_ctx; assert_contains "s-v5-2: no gitleaks_sha256 recorded → UNVERIFIED (R4-1)" "$CTX" "gitleaks=UNVERIFIED"
run_hook "$SS" "{\"session_id\":\"${SID_PREFIX}-s5d3\",\"cwd\":\"${R1}\"}" full GIT_CONFIG_GLOBAL="$WORK/gitcfg-hooks" PATH="$NOGLP"
ss_ctx; assert_contains "s-v5-2: …MISSING without it" "$CTX" "gitleaks=MISSING"
: > "$WORK/envfile"
run_hook "$SS" "{\"session_id\":\"${SID_PREFIX}-s5e\",\"cwd\":\"${R1}\"}" full CLAUDE_ENV_FILE="$WORK/envfile"
assert_contains "s-v5-3: KIT_SESSION_ID exported via CLAUDE_ENV_FILE" "$(cat "$WORK/envfile")" "export KIT_SESSION_ID=${SID_PREFIX}-s5e"
: > "$WORK/envfile"
run_hook "$SS" '{"session_id":"x;touch /tmp/kit-pwn","cwd":"'"$R1"'"}' full CLAUDE_ENV_FILE="$WORK/envfile"
assert_eq "s-v5-3: unsafe session_id never written to the sourced env file" "$(cat "$WORK/envfile")" ""
rm -f "/tmp/claude-kit-baseline-x;touch /tmp/kit-pwn"
mkdir -p "$FAKE_HOME/.config/kit"; printf 'profile = "solo"\n' > "$FAKE_HOME/.config/kit/config.toml"
run_hook "$SS" "{\"session_id\":\"${SID_PREFIX}-s5f\",\"cwd\":\"${R1}\"}" full KIT_PROFILE=
ss_ctx; assert_contains "s-v5-4: profile from config.toml when KIT_PROFILE is unset" "$CTX" "Active profile: solo"
rm -rf "$FAKE_HOME/.config/kit"

# (v5) .claude/kit-version no longer feeds the version — it now marks a
# half-migrated v4 layout and the hooks yield (section A, act-2).

# ===========================================================================
# H2 - verify-final-review.sh
# ===========================================================================
VF="$HOOKS/verify-final-review.sh"
R2="$WORK/h2-repo"
make_repo "$R2"
SID2="${SID_PREFIX}-h2"
BASELINE2="/tmp/claude-kit-baseline-${SID2}"
CODEX_M2="/tmp/claude-codex-reviewed-${SID2}"
SELF_M2="/tmp/claude-reviewed-${SID2}"
BYPASS2="/tmp/claude-skip-review-${SID2}"
STOP_JSON="{\"session_id\":\"${SID2}\",\"cwd\":\"${R2}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":false}"

# seed the baseline with the real session-start hook (integration!)
run_hook "$SS" "{\"session_id\":\"${SID2}\",\"cwd\":\"${R2}\"}"
assert_file_exists "h2 setup: baseline seeded by session-start" "$BASELINE2"

# (a) clean tree, fresh baseline -> allow silently
run_hook "$VF" "$STOP_JSON"
assert_eq "h2a: clean tree allows stop" "$CODE" "0"
assert_eq "h2a: no block JSON emitted" "$OUT" ""

# (b) uncommitted business file, no marker -> block (and stays blocked on rerun)
py_lines 200 > "$R2/app.py"
run_hook "$VF" "$STOP_JSON"
assert_eq "h2b: exit 0 (block via JSON, not exit code)" "$CODE" "0"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "h2b: decision is block" "$DEC" "block"
assert_contains "h2b: reason names the file" "$REASON" "app.py"
assert_contains "h2b: reason points at /kit:review" "$REASON" "/kit:review"
# v4.0: the block message must NOT hand out the forgeable shortcut
assert_not_contains "h2b: no touch incantation in block message" "$REASON" "touch /tmp"
assert_contains "h2b: skip path routed through the skill" "$REASON" "/kit:skip-review"
assert_not_contains "h2b: no v4 skill names left" "$REASON" "/kit-review"
if printf '%s\n' "$REASON" | grep -qE '^  - *$'; then
  fail "h2b: no empty entry in file list" "found a bare '  - ' line"
else
  pass "h2b: no empty entry in file list"
fi
run_hook "$VF" "$STOP_JSON"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "h2b: uncertified state re-blocks on rerun" "$DEC" "block"

# (c) marker -> allow + consume + certify; SAME dirty state must not re-block
valid_marker "$CODEX_M2" codex
run_hook "$VF" "$STOP_JSON"
assert_eq "h2c: marker satisfies gate" "$OUT" ""
assert_file_absent "h2c: marker consumed" "$CODEX_M2"
assert_eq "h2c: baseline line1 advanced to HEAD" "$(baseline_head "$BASELINE2")" "$(git_f "$R2" rev-parse HEAD)"
run_hook "$VF" "$STOP_JSON"
assert_eq "h2c: certified dirty state does not re-block" "$OUT" ""

# (c2) committing the certified state keeps the certification (content-addressed)
git_f "$R2" add -A && git_f "$R2" commit -q -m "fixture: certified change committed"
run_hook "$VF" "$STOP_JSON"
assert_eq "h2c2: commit of certified content still allows" "$OUT" ""

# (c3) new edits after certification re-block
py_lines 200 >> "$R2/app.py"
run_hook "$VF" "$STOP_JSON"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "h2c3: post-certification edit blocks again" "$DEC" "block"
valid_marker "$SELF_M2" solo
run_hook "$VF" "$STOP_JSON"   # certify + settle for next scenarios
assert_eq "h2c3: self marker settles the state" "$OUT" ""

# (d) THE COMMIT BLIND SPOT: commit business change, then point baseline at
# the pre-commit HEAD (clean tree, no cert) -> must still block. The change
# is deliberately 1 line: a baseline with no tree hash (line2) is
# unmeasurable, so the v4.3 small-change gate must fail closed here.
PRE_HEAD="$(git_f "$R2" rev-parse HEAD)"
echo "print('committed change')" >> "$R2/app.py"
git_f "$R2" add -A && git_f "$R2" commit -q -m "fixture: business change"
printf '%s\n' "$PRE_HEAD" > "$BASELINE2"
run_hook "$VF" "$STOP_JSON"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "h2d: committed-but-unreviewed change blocks" "$DEC" "block"
assert_contains "h2d: reason names the committed file" "$REASON" "app.py"

# (e) review it -> allow, baseline advances past the commit, stays quiet
valid_marker "$SELF_M2" solo
run_hook "$VF" "$STOP_JSON"
assert_eq "h2e: marker satisfies gate after commit" "$OUT" ""
assert_eq "h2e: baseline advanced past the commit" "$(baseline_head "$BASELINE2")" "$(git_f "$R2" rev-parse HEAD)"
run_hook "$VF" "$STOP_JSON"
assert_eq "h2e: reviewed commit does not re-block" "$OUT" ""

# (f) rename handling: staged rename must surface the NEW path, no '->' garbage
git_f "$R2" mv app.py renamed.py
run_hook "$VF" "$STOP_JSON"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_contains "h2f: rename reports new path" "$REASON" "renamed.py"
assert_not_contains "h2f: no arrow artifacts in file list" "$REASON" " -> "
git_f "$R2" mv renamed.py app.py   # restore

# (g) untracked file inside a NEW directory must be seen (porcelain -uall)
mkdir -p "$R2/newdir"
py_lines 200 > "$R2/newdir/deep.py"
run_hook "$VF" "$STOP_JSON"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_contains "h2g: file inside new directory is caught" "$REASON" "newdir/deep.py"
rm -rf "$R2/newdir"

# (h) trivial-only change -> allow
echo "docs tweak" >> "$R2/README.md"
run_hook "$VF" "$STOP_JSON"
assert_eq "h2h: docs-only change allows stop" "$OUT" ""
git_f "$R2" checkout -q -- README.md

# (i) bypass flag: bare touch rejected (v4.0), user-approved line honored
py_lines 200 > "$R2/app2.py"
touch "$BYPASS2"
run_hook "$VF" "$STOP_JSON"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "h2i: bare-touched bypass still blocks" "$DEC" "block"
assert_contains "h2i: block calls out the approval-less flag" "$REASON" "no user-approval line"
assert_file_absent "h2i: approval-less flag consumed" "$BYPASS2"
printf 'user-approved date=2026-01-01 quote="smoke fixture"\n' > "$BYPASS2"
run_hook "$VF" "$STOP_JSON"
assert_eq "h2i: user-approved bypass allows stop" "$OUT" ""
assert_file_absent "h2i: bypass flag consumed" "$BYPASS2"
assert_eq "h2i: bypass advances baseline" "$(baseline_head "$BASELINE2")" "$(git_f "$R2" rev-parse HEAD)"
rm -f "$R2/app2.py"

# (j) loop guard (5.1.1): the stop that follows THIS gate's own block passes,
# baseline untouched. The bare flag no longer passes by itself — it is also
# true on stops continued by other stop hooks (/goal); see the G2 section.
echo "print('z')" > "$R2/app3.py"
printf 'STALE\n' > "$BASELINE2"
run_hook "$VF" "$STOP_JSON"
assert_eq "h2j setup: the gate blocks first" "$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)" "block"
run_hook "$VF" "{\"session_id\":\"${SID2}\",\"cwd\":\"${R2}\",\"stop_hook_active\":true}"
assert_eq "h2j: stop_hook_active allows" "$OUT" ""
assert_eq "h2j: loop-guard exit does not touch baseline" "$(cat "$BASELINE2")" "STALE"
rm -f "$R2/app3.py" "$BASELINE2" "/tmp/claude-kit-ownblock-review-${SID2}"

# (k) degraded mode: no baseline file at all + clean tree -> allow
run_hook "$VF" "$STOP_JSON"
assert_eq "h2k: no baseline + clean tree degrades to allow" "$OUT" ""

# (l) FAIL CLOSED: baseline exists but sha is unresolvable -> everything
# tracked is up for review; one review heals the baseline
printf '0123456789abcdef0123456789abcdef01234567\n' > "$BASELINE2"
run_hook "$VF" "$STOP_JSON"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "h2l: unresolvable baseline fails closed" "$DEC" "block"
assert_contains "h2l: fail-closed review scope covers tracked files" "$REASON" "app.py"
valid_marker "$CODEX_M2" codex
run_hook "$VF" "$STOP_JSON"
assert_eq "h2l: review heals the broken baseline" "$OUT" ""
assert_eq "h2l: healed baseline line1 is HEAD" "$(baseline_head "$BASELINE2")" "$(git_f "$R2" rev-parse HEAD)"

# (m) solo profile block message discloses reduced isolation
py_lines 200 >> "$R2/app.py"
run_hook "$VF" "$STOP_JSON" solo
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_contains "h2m: solo block mentions isolation OFF" "$REASON" "ISOLATION IS OFF"
assert_not_contains "h2m: solo block has no touch incantation" "$REASON" "touch /tmp"
git_f "$R2" checkout -q -- app.py

# (n) filename with a space survives the porcelain parse
py_lines 200 > "$R2/my app.py"
run_hook "$VF" "$STOP_JSON"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_contains "h2n: space-containing filename listed intact" "$REASON" "my app.py"
rm -f "$R2/my app.py"

# (o) tracked-but-gitignored file must stay inside the content hash: an edit
# to it must break the fast path and block (final-review round 2, P2)
echo "print('legacy')" > "$R2/legacy.py"
git_f "$R2" add -f legacy.py
echo "legacy.py" > "$R2/.gitignore"
git_f "$R2" add .gitignore
git_f "$R2" commit -q -m "fixture: tracked-but-ignored file"
valid_marker "$SELF_M2" solo
run_hook "$VF" "$STOP_JSON"   # certify the clean state (also heals baseline)
assert_eq "h2o setup: clean state certified" "$OUT" ""
py_lines 200 >> "$R2/legacy.py"
run_hook "$VF" "$STOP_JSON"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "h2o: edit to tracked-but-ignored file blocks" "$DEC" "block"
assert_contains "h2o: reason names the ignored-but-tracked file" "$REASON" "legacy.py"
git_f "$R2" checkout -q -- legacy.py
rm -f "$BASELINE2"

# (p) v4.0 anti-forgery: a BARE-TOUCHED marker must not pass — it is
# discarded, called out, and only an evidence marker heals the state
py_lines 200 >> "$R2/app.py"
touch "$CODEX_M2"
run_hook "$VF" "$STOP_JSON"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "h2p: bare-touched marker still blocks" "$DEC" "block"
assert_contains "h2p: block calls out the non-certifying marker" "$REASON" "did not certify"
assert_file_absent "h2p: evidence-less marker consumed" "$CODEX_M2"
# a blocked verdict is not a certification either
printf 'reviewed-by=codex verdict=blocked scope="smoke" date=2026-01-01\n' > "$CODEX_M2"
run_hook "$VF" "$STOP_JSON"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "h2p: blocked-verdict marker still blocks" "$DEC" "block"
assert_contains "h2p: block explains blocked verdicts don't certify" "$REASON" "verdict=blocked"
assert_file_absent "h2p: blocked-verdict marker consumed" "$CODEX_M2"
valid_marker "$CODEX_M2" codex
run_hook "$VF" "$STOP_JSON"
assert_eq "h2p: evidence marker passes the gate" "$OUT" ""
git_f "$R2" checkout -q -- app.py
rm -f "$BASELINE2"

# (q) v4.3 small-change auto-allow: small cumulative diffs pass WITHOUT
# advancing the baseline; accumulation past a threshold blocks; the review
# that fires then covers the whole batch
run_hook "$SS" "{\"session_id\":\"${SID2}\",\"cwd\":\"${R2}\"}"   # re-seed baseline at clean state
CERT_BEFORE="$(baseline_tree "$BASELINE2")"
py_lines 10 > "$R2/tweak.py"
run_hook "$VF" "$STOP_JSON"
assert_eq "h2q: small business change auto-allows" "$OUT" ""
assert_eq "h2q: small allow does NOT advance baseline" "$(baseline_tree "$BASELINE2")" "$CERT_BEFORE"
py_lines 10 > "$R2/tweak2.py"
run_hook "$VF" "$STOP_JSON"
assert_eq "h2q: second small change still allowed (cumulative 20 lines, 2 files)" "$OUT" ""
# v4.5: test files count toward NEITHER cap (receipt 2026-07-12: a margin
# tweak = 6 files / 55 lines, only 29 non-test, blocked on both caps)
py_lines 40 > "$R2/test_tweak.py"
run_hook "$VF" "$STOP_JSON"
assert_eq "h2q: test lines don't count (60 total lines, 20 business)" "$OUT" ""
# suffix-style test names count for the languages with that convention
# (codex review finding 2026-07-12); ABTest.ts is NOT such a language
for ((i=1; i<=40; i++)); do echo "class L$i {}"; done > "$R2/TweakTest.java"
run_hook "$VF" "$STOP_JSON"
assert_eq "h2q: suffix-style Java test file doesn't count" "$OUT" ""
rm -f "$R2/TweakTest.java"
for n in 3 4 5 6 7 8; do py_lines 5 > "$R2/tweak$n.py"; done
run_hook "$VF" "$STOP_JSON"
assert_eq "h2q: test file doesn't count toward file cap (9 paths, 8 business)" "$OUT" ""
py_lines 5 > "$R2/tweak9.py"
run_hook "$VF" "$STOP_JSON"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "h2q: ninth business file crosses the file cap and blocks" "$DEC" "block"
for n in 3 4 5 6 7 8 9; do rm -f "$R2/tweak$n.py"; done
py_lines 145 >> "$R2/tweak.py"
run_hook "$VF" "$STOP_JSON"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "h2q: cumulative lines past the threshold block" "$DEC" "block"
valid_marker "$SELF_M2" solo
run_hook "$VF" "$STOP_JSON"
assert_eq "h2q: one review covers the accumulated batch" "$OUT" ""
# cleanup: removing the untracked tweaks leaves a clean porcelain — the
# gate's "nothing to review" path advances the baseline by itself. NO
# marker here: on that path the marker check is never reached, so a
# marker written now would linger and falsely satisfy the next scenario.
rm -f "$R2/tweak.py" "$R2/tweak2.py" "$R2/test_tweak.py"
run_hook "$VF" "$STOP_JSON"
assert_eq "h2q cleanup: post-cleanup state certified" "$OUT" ""
assert_file_absent "h2q cleanup: no marker left behind" "$SELF_M2"

# (r) sensitive path stays size-blind: a 5-line auth change must block
py_lines 5 > "$R2/auth.py"
run_hook "$VF" "$STOP_JSON"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "h2r: tiny change on sensitive path still blocks" "$DEC" "block"
rm -f "$R2/auth.py"
# "oauth" must match even though "auth" inside it has no left delimiter
# (codex review finding 2026-07-10)
py_lines 5 > "$R2/oauth.py"
run_hook "$VF" "$STOP_JSON"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "h2r: tiny change on oauth path still blocks" "$DEC" "block"
rm -f "$R2/oauth.py"
# sensitive-named TEST files get no test exclusion: the sensitive check
# runs before the v4.5 test-path skip
py_lines 5 > "$R2/test_auth.py"
run_hook "$VF" "$STOP_JSON"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "h2r: tiny sensitive-named test file still blocks" "$DEC" "block"
rm -f "$R2/test_auth.py"

# (s) protected path stays size-blind (v5: zones come from kit.toml
# [protected]). Dedicated fixture: the zone list must be in place BEFORE the
# baseline, or the kit.toml edit itself (a sensitive path) would cause the
# block. A leftover v4 .claude/protected-paths is committed too and must be
# ignored (V-v5-2).
RS="$WORK/h2s-repo"; make_repo "$RS" "src/legacy/"
mkdir -p "$RS/.claude"; echo "src/other/" > "$RS/.claude/protected-paths"
git_f "$RS" add -A; git_f "$RS" commit -q -m "fixture: v4 leftover list"
SIDS="${SID_PREFIX}-h2s"
STOPS="{\"session_id\":\"${SIDS}\",\"cwd\":\"${RS}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":false}"
run_hook "$SS" "{\"session_id\":\"${SIDS}\",\"cwd\":\"${RS}\"}"
mkdir -p "$RS/src/other" "$RS/src/legacy"
py_lines 3 > "$RS/src/other/pay.py"
run_hook "$VF" "$STOPS"
assert_eq "v-v5-2: v4 .claude/protected-paths no longer makes a zone (small change allowed)" "$OUT" ""
py_lines 3 > "$RS/src/legacy/pay.py"
run_hook "$VF" "$STOPS"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "h2s: tiny change on a kit.toml [protected] path still blocks" "$DEC" "block"
# solo profile can come from ~/.config/kit/config.toml when KIT_PROFILE is unset
mkdir -p "$FAKE_HOME/.config/kit"; printf 'profile = "solo"\n' > "$FAKE_HOME/.config/kit/config.toml"
run_hook "$VF" "$STOPS" full KIT_PROFILE=
assert_contains "v-v5-3: Stop gate takes the profile from config.toml" "$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)" "CROSS-MODEL ISOLATION IS OFF"
rm -rf "$FAKE_HOME/.config/kit"

# V-v5-1: kit.toml is size-blind sensitive — a 1-line edit (e.g. loosening
# [protected] or [privacy] allow_literals) needs a review or the USER's word:
# no small-change auto-allow, no model-judged skip
RK="$WORK/h2k-repo"; make_repo "$RK" "src/legacy/"
SIDK="${SID_PREFIX}-h2k"
STOPK="{\"session_id\":\"${SIDK}\",\"cwd\":\"${RK}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":false}"
run_hook "$SS" "{\"session_id\":\"${SIDK}\",\"cwd\":\"${RK}\"}"
sed -i.bak 's#"src/legacy/",##' "$RK/kit.toml"; rm -f "$RK/kit.toml.bak"
run_hook "$VF" "$STOPK"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "v-v5-1: 1-line kit.toml edit blocks (sensitive, size-blind)" "$DEC" "block"
printf 'skipped-by=model reason=just-a-config-tweak scope=1lines/1file\n' > "/tmp/claude-skip-review-${SIDK}"
run_hook "$VF" "$STOPK"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "v-v5-1: model-skip on a kit.toml batch is rejected" "$DEC" "block"
assert_contains "v-v5-1: floor language present" "$REASON" "only the USER can skip"

# (t/u) v4.8 TURN-SCOPED enforcement + escape hatch. Uses a DEDICATED fresh
# fixture: R2's accumulated history (hundreds of committed "print('line N')"
# lines) would let a similar-looking 300-line change slip under the v4.3
# small-change threshold and mask the block — a clean baseline makes the diff
# genuinely exceed it.
R2T="$WORK/h2-turnscope"; make_repo "$R2T"
SID2T="${SID_PREFIX}-h2t"
BASELINE2T="/tmp/claude-kit-baseline-${SID2T}"
TURNSTART2T="/tmp/claude-kit-turnstart-${SID2T}"
CODEX_M2T="/tmp/claude-codex-reviewed-${SID2T}"
STOP2T="{\"session_id\":\"${SID2T}\",\"cwd\":\"${R2T}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":false}"
rm -f "$BASELINE2T" "$TURNSTART2T"
run_hook "$SS" "{\"session_id\":\"${SID2T}\",\"cwd\":\"${R2T}\"}"   # fresh baseline, clean tree
BT_BEFORE="$(baseline_tree "$BASELINE2T")"
# the big change is already in the tree at THIS turn's start: classify-task
# snapshots it, so the current tree equals the turn-start snapshot
py_lines 200 > "$R2T/app.py"
run_hook "$HOOKS/classify-task.sh" "{\"session_id\":\"${SID2T}\",\"cwd\":\"${R2T}\",\"prompt\":\"lets brainstorm the next feature\"}"
assert_file_exists "h2t: classify-task recorded a turn-start snapshot" "$TURNSTART2T"
run_hook "$VF" "$STOP2T"
assert_eq "h2t: no-change turn on a big unreviewed diff allows (turn-scoped)" "$OUT" ""
assert_eq "h2t: obligation preserved — baseline tree NOT advanced" "$(baseline_tree "$BASELINE2T")" "$BT_BEFORE"

# (t2) a turn that DOES change the tree still blocks: the current tree now
# diverges from the turn-start snapshot recorded above
py_lines 100 >> "$R2T/app.py"
run_hook "$VF" "$STOP2T"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "h2t2: a turn that changed the tree still blocks" "$DEC" "block"

# (t3) fail-closed: no turn-start snapshot at all -> block as before v4.8
rm -f "$TURNSTART2T"
run_hook "$VF" "$STOP2T"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "h2t3: absent snapshot fails closed (blocks)" "$DEC" "block"

# (u) v4.8 escape hatch: KIT_REVIEW_GATE=off disables the gate for the session
run_hook "$VF" "$STOP2T" full KIT_REVIEW_GATE=off
assert_eq "h2u: KIT_REVIEW_GATE=off disables the final-review gate" "$OUT" ""
run_hook "$VF" "$STOP2T"   # default (on) still blocks the same dirty state
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "h2u: gate ON by default still blocks the same dirty state" "$DEC" "block"

# (t4) invalid evidence on an UNCHANGED-tree turn must still block — the
# turn-scoped allowance must not swallow the anti-forgery block + STALE_NOTE
run_hook "$HOOKS/classify-task.sh" "{\"session_id\":\"${SID2T}\",\"cwd\":\"${R2T}\",\"prompt\":\"snapshot the current tree\"}"
touch "$CODEX_M2T"   # bare marker == invalid evidence (no reviewed-by line)
run_hook "$VF" "$STOP2T"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "h2t4: invalid marker on an unchanged tree still blocks (anti-forgery)" "$DEC" "block"
assert_contains "h2t4: block still surfaces the STALE_NOTE" "$REASON" "did not certify"
assert_file_absent "h2t4: invalid marker consumed" "$CODEX_M2T"

# (t5) commit-only turn must NOT escape: a dirty unreviewed change at turn
# start that is only committed has an identical tree content hash before/after
# (commit doesn't change content) but HEAD moved — the turn-scope check must
# see the HEAD move and still block (codex P1, round 2)
rm -f "$CODEX_M2T"
git_f "$R2T" reset -q --hard HEAD && git_f "$R2T" clean -fdq
rm -f "$BASELINE2T" "$TURNSTART2T"
run_hook "$SS" "{\"session_id\":\"${SID2T}\",\"cwd\":\"${R2T}\"}"   # fresh baseline, clean tree
py_lines 200 > "$R2T/app.py"                                        # big dirty unreviewed change
run_hook "$HOOKS/classify-task.sh" "{\"session_id\":\"${SID2T}\",\"cwd\":\"${R2T}\",\"prompt\":\"commit it\"}"
git_f "$R2T" add -A && git_f "$R2T" commit -q -m "commit-only turn"  # HEAD moves, tree content identical
run_hook "$VF" "$STOP2T"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "h2t5: commit-only turn (HEAD moved, tree hash same) still blocks" "$DEC" "block"
# and reviewing it settles the commit
valid_marker "$CODEX_M2T" codex
run_hook "$VF" "$STOP2T"
assert_eq "h2t5: reviewing the commit-only change satisfies the gate" "$OUT" ""

git_f "$R2T" reset -q --hard HEAD && git_f "$R2T" clean -fdq
rm -f "$BASELINE2T" "$TURNSTART2T" "$CODEX_M2T"

# (t6) turn-scoping must work in an UNBORN repo (no commits yet — a brand-new
# project, the kit's own starting state). Plain `git rev-parse HEAD` prints the
# literal "HEAD" in an unborn repo, so writer and reader must both use the
# quiet --verify form to agree on the "unborn" sentinel (codex P2, round 3).
R2U="$WORK/h2-unborn"; mkdir -p "$R2U"; git_f "$R2U" init -q -b main; kit_toml_fixture "$R2U"
SID2U="${SID_PREFIX}-h2u2"
BASELINE2U="/tmp/claude-kit-baseline-${SID2U}"
TURNSTART2U="/tmp/claude-kit-turnstart-${SID2U}"
STOP2U="{\"session_id\":\"${SID2U}\",\"cwd\":\"${R2U}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":false}"
rm -f "$BASELINE2U" "$TURNSTART2U"
run_hook "$SS" "{\"session_id\":\"${SID2U}\",\"cwd\":\"${R2U}\"}"   # baseline on an unborn repo
py_lines 200 > "$R2U/app.py"   # big unreviewed change, still uncommitted (unborn)
run_hook "$HOOKS/classify-task.sh" "{\"session_id\":\"${SID2U}\",\"cwd\":\"${R2U}\",\"prompt\":\"brainstorm\"}"
assert_eq "h2t6: unborn HEAD serialized as the clean 'unborn' sentinel" "$(sed -n '2p' "$TURNSTART2U" 2>/dev/null)" "unborn"
run_hook "$VF" "$STOP2U"
assert_eq "h2t6: no-change turn in an unborn repo allows (turn-scoped)" "$OUT" ""
py_lines 100 >> "$R2U/app.py"   # this turn changes the tree
run_hook "$VF" "$STOP2U"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "h2t6: tree change in an unborn repo still blocks" "$DEC" "block"
rm -f "$BASELINE2U" "$TURNSTART2U"

# ===========================================================================
# G - verify-final-review.sh v4.9 decision-point gate: defer / model-skip /
#     sensitive floor / audit fail-closed. Written RED-first (before the v4.9
#     hook change). g12/g13 double as receipts for two PRE-existing holes:
#     extension-filtered sensitive scan (SQL blind spot) and pre-filter
#     head-50 truncation.
# ===========================================================================
RG="$WORK/g-repo"; make_repo "$RG" "vault/"   # g15 zone lives in kit.toml from the start
SIDG="${SID_PREFIX}-g"
BASELINEG="/tmp/claude-kit-baseline-${SIDG}"
CODEX_MG="/tmp/claude-codex-reviewed-${SIDG}"
SELF_MG="/tmp/claude-reviewed-${SIDG}"
BYPASSG="/tmp/claude-skip-review-${SIDG}"
DEFERG="/tmp/claude-kit-defer-${SIDG}"
SKIPLOGG="/tmp/claude-kit-skiplog-${SIDG}.jsonl"
TURNSTARTG="/tmp/claude-kit-turnstart-${SIDG}"
STOPG="{\"session_id\":\"${SIDG}\",\"cwd\":\"${RG}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":false}"
run_hook "$SS" "{\"session_id\":\"${SIDG}\",\"cwd\":\"${RG}\"}"

# g1: >150-line unreviewed batch blocks and offers all three settlements
py_lines 200 > "$RG/feature.py"
run_hook "$VF" "$STOPG"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "g1: batch over threshold blocks" "$DEC" "block"
assert_contains "g1: offers the review path" "$REASON" "/kit:review"
assert_contains "g1: offers the skip path" "$REASON" "/kit:skip-review"
assert_contains "g1: offers the defer path (teach line)" "$REASON" "deferred-by=model"

# g2: a valid defer settles the block; hook stamps measured lines + audits
printf 'deferred-by=model reason=feature-mid-flight\n' > "$DEFERG"
run_hook "$VF" "$STOPG"
assert_eq "g2: valid defer allows the stop" "$OUT" ""
assert_contains "g2: hook stamped measured lines into the defer" "$(cat "$DEFERG" 2>/dev/null)" "lines="
assert_contains "g2: hook stamped the business-file count too" "$(cat "$DEFERG" 2>/dev/null)" "files="
assert_contains "g2: defer stamp audited in skiplog" "$(cat "$SKIPLOGG" 2>/dev/null)" "defer-stamp"
py_lines 10 >> "$RG/feature.py"
run_hook "$VF" "$STOPG"
assert_eq "g2: +10 lines under the leash stays quiet" "$OUT" ""

# g3: growth >=150 past the stamp re-blocks and consumes the defer
py_lines 200 >> "$RG/feature.py"
run_hook "$VF" "$STOPG"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "g3: growth past the leash re-blocks" "$DEC" "block"
assert_file_absent "g3: expired defer consumed" "$DEFERG"
assert_contains "g3: reason notes the defer expiry" "$REASON" "defer expired"
assert_contains "g3: expiry audited in skiplog" "$(cat "$SKIPLOGG" 2>/dev/null)" "defer-expired"

# g7: a review marker clears an active defer along with the obligation
printf 'deferred-by=model reason=still-mid-flight\n' > "$DEFERG"
run_hook "$VF" "$STOPG"
assert_eq "g7 setup: re-defer allowed" "$OUT" ""
valid_marker "$CODEX_MG" codex
run_hook "$VF" "$STOPG"
assert_eq "g7: marker satisfies gate over an active defer" "$OUT" ""
assert_file_absent "g7: certification cleared the defer file" "$DEFERG"

# g8: malformed defer must surface its block even on an unchanged-tree turn
# (turn-scoped pass must not swallow the "your defer did not count" feedback)
py_lines 200 > "$RG/feature2.py"
run_hook "$HOOKS/classify-task.sh" "{\"session_id\":\"${SIDG}\",\"cwd\":\"${RG}\",\"prompt\":\"hello\"}"
assert_file_exists "g8 setup: turn-start snapshot taken" "$TURNSTARTG"
printf 'deferred-by=model reason=\n' > "$DEFERG"
run_hook "$VF" "$STOPG"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "g8: malformed defer blocks despite unchanged tree" "$DEC" "block"
assert_contains "g8: reason names the invalid defer" "$REASON" "invalid defer"
assert_file_absent "g8: malformed defer consumed" "$DEFERG"
rm -f "$TURNSTARTG"

# g9: pre-stamped defer (stamp above measured total) is tampering -> invalid
printf 'deferred-by=model reason=x\nlines=999999\n' > "$DEFERG"
run_hook "$VF" "$STOPG"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "g9: pre-stamped defer blocks" "$DEC" "block"
assert_contains "g9: reason names the invalid defer" "$REASON" "invalid defer"
assert_file_absent "g9: tampered defer consumed" "$DEFERG"
valid_marker "$SELF_MG" solo
run_hook "$VF" "$STOPG"
assert_eq "g9 cleanup: state certified" "$OUT" ""

# g10: sensitive batch cannot defer (floor covers defer, not just skip)
py_lines 160 > "$RG/auth_handler.py"
printf 'deferred-by=model reason=mid-flight\n' > "$DEFERG"
run_hook "$VF" "$STOPG"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "g10: sensitive defer blocks" "$DEC" "block"
assert_contains "g10: reason states the sensitive-defer floor" "$REASON" "cannot defer"
assert_file_absent "g10: sensitive defer consumed" "$DEFERG"

# g5: model-skip on a sensitive batch is rejected + audited
printf 'skipped-by=model reason=throwaway scope=160lines/1file\n' > "$BYPASSG"
run_hook "$VF" "$STOPG"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "g5: model-skip on sensitive batch blocks" "$DEC" "block"
assert_contains "g5: floor language present" "$REASON" "only the USER can skip"
assert_file_absent "g5: rejected flag consumed" "$BYPASSG"
assert_contains "g5: rejection audited" "$(cat "$SKIPLOGG" 2>/dev/null)" "model-skip-rejected"

# g6: user-approved still overrides the floor, and the override is audited
printf 'user-approved date=2026-01-01 quote="smoke fixture"\n' > "$BYPASSG"
run_hook "$VF" "$STOPG"
assert_eq "g6: user-approved on sensitive batch allows" "$OUT" ""
assert_file_absent "g6: bypass flag consumed" "$BYPASSG"
assert_contains "g6: sensitive user-skip audited" "$(cat "$SKIPLOGG" 2>/dev/null)" "user-skip-sensitive"

# g4: model-skip on a non-sensitive batch is honored + audited
py_lines 200 > "$RG/scratch_tool.py"
printf 'skipped-by=model reason=one-off-analysis-script scope=200lines/1file\n' > "$BYPASSG"
run_hook "$VF" "$STOPG"
assert_eq "g4: model-skip on non-sensitive batch allows" "$OUT" ""
assert_file_absent "g4: flag consumed" "$BYPASSG"
assert_eq "g4: model-skip advances baseline" "$(baseline_head "$BASELINEG")" "$(git_f "$RG" rev-parse HEAD)"
assert_contains "g4: skip audited with its reason" "$(cat "$SKIPLOGG" 2>/dev/null)" "one-off-analysis-script"

# g11: model-skip missing the scope field is malformed -> rejected + audited
py_lines 200 > "$RG/scratch2.py"
printf 'skipped-by=model reason=no-scope-given\n' > "$BYPASSG"
run_hook "$VF" "$STOPG"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "g11: scope-less model-skip blocks" "$DEC" "block"
assert_file_absent "g11: malformed flag consumed" "$BYPASSG"
assert_contains "g11: malformed skip audited as rejected" "$(cat "$SKIPLOGG" 2>/dev/null)" "model-skip-rejected"
valid_marker "$SELF_MG" solo
run_hook "$VF" "$STOPG"
assert_eq "g11 cleanup: state certified" "$OUT" ""

# g15: a kit.toml [protected] hit counts as floor (not only the sensitive regex)
mkdir -p "$RG/vault"
py_lines 200 > "$RG/vault/core.py"
printf 'skipped-by=model reason=throwaway scope=200lines/1file\n' > "$BYPASSG"
run_hook "$VF" "$STOPG"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "g15: model-skip on protected-path batch blocks" "$DEC" "block"
assert_contains "g15: floor language present" "$REASON" "only the USER can skip"
assert_contains "g15: protected rejection audited" "$(cat "$SKIPLOGG" 2>/dev/null)" "model-skip-rejected"
valid_marker "$SELF_MG" solo
run_hook "$VF" "$STOPG"
assert_eq "g15 cleanup: state certified" "$OUT" ""

# g12: sensitive scan must run BEFORE the extension filter — an SQL-only
# migration batch must block (pre-existing hole: .sql is not a "business"
# extension, so today the gate advances the baseline right past it)
RG3="$WORK/g-repo-sql"; make_repo "$RG3"
SIDG3="${SID_PREFIX}-gsql"
STOPG3="{\"session_id\":\"${SIDG3}\",\"cwd\":\"${RG3}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":false}"
run_hook "$SS" "{\"session_id\":\"${SIDG3}\",\"cwd\":\"${RG3}\"}"
mkdir -p "$RG3/migrations"
for i in $(seq 1 200); do echo "ALTER TABLE t ADD COLUMN c$i integer;"; done > "$RG3/migrations/001.sql"
run_hook "$VF" "$STOPG3"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "g12: migration-SQL-only batch blocks" "$DEC" "block"
assert_contains "g12: reason names the sql file" "$REASON" "migrations/001.sql"

# g13: business filter must run before any truncation — 60 早序 junk files
# must not push a sensitive business file out of the gate's view
RG4="$WORK/g-repo-trunc"; make_repo "$RG4"
SIDG4="${SID_PREFIX}-gtrunc"
STOPG4="{\"session_id\":\"${SIDG4}\",\"cwd\":\"${RG4}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":false}"
run_hook "$SS" "{\"session_id\":\"${SIDG4}\",\"cwd\":\"${RG4}\"}"
for i in $(seq -w 1 60); do echo "note $i" > "$RG4/aaa_note_$i.txt"; done
py_lines 160 > "$RG4/auth_zz.py"
run_hook "$VF" "$STOPG4"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "g13: sensitive file behind 60 junk paths still blocks" "$DEC" "block"
assert_contains "g13: reason names the hidden business file" "$REASON" "auth_zz.py"

# g14/g16: unmeasurable state (no baseline) fail-closed for BOTH new doors
RG2="$WORK/g-repo-nobase"; make_repo "$RG2"
SIDG2="${SID_PREFIX}-gnobase"
BYPASSG2="/tmp/claude-skip-review-${SIDG2}"
DEFERG2="/tmp/claude-kit-defer-${SIDG2}"
SKIPLOGG2="/tmp/claude-kit-skiplog-${SIDG2}.jsonl"
STOPG2="{\"session_id\":\"${SIDG2}\",\"cwd\":\"${RG2}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":false}"
py_lines 200 > "$RG2/f.py"
printf 'skipped-by=model reason=x scope=200/1\n' > "$BYPASSG2"
run_hook "$VF" "$STOPG2"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "g14: model-skip with no baseline fails closed" "$DEC" "block"
assert_file_absent "g14: flag consumed" "$BYPASSG2"
assert_contains "g14: rejection audited" "$(cat "$SKIPLOGG2" 2>/dev/null)" "model-skip-rejected"
printf 'deferred-by=model reason=x\n' > "$DEFERG2"
run_hook "$VF" "$STOPG2"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "g16: defer with no baseline fails closed" "$DEC" "block"
assert_file_absent "g16: unmeasurable defer consumed" "$DEFERG2"
assert_contains "g16: reason says the batch is not measurable" "$REASON" "not measurable"

# g17: audit fail-closed — unwritable skiplog voids a model-skip
RG5="$WORK/g-repo-audit"; make_repo "$RG5"
SIDG5="${SID_PREFIX}-gaudit"
BYPASSG5="/tmp/claude-skip-review-${SIDG5}"
SKIPLOGG5="/tmp/claude-kit-skiplog-${SIDG5}.jsonl"
STOPG5="{\"session_id\":\"${SIDG5}\",\"cwd\":\"${RG5}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":false}"
run_hook "$SS" "{\"session_id\":\"${SIDG5}\",\"cwd\":\"${RG5}\"}"
py_lines 200 > "$RG5/tool.py"
mkdir -p "$SKIPLOGG5"   # a directory at the log path makes appends fail
printf 'skipped-by=model reason=throwaway scope=200/1\n' > "$BYPASSG5"
run_hook "$VF" "$STOPG5"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "g17: unwritable audit log voids the model-skip" "$DEC" "block"
assert_contains "g17: reason names the unwritable audit log" "$REASON" "audit log unwritable"
assert_file_absent "g17: flag consumed" "$BYPASSG5"
rmdir "$SKIPLOGG5" 2>/dev/null

# g18: enumeration failure must not certify — corrupt real index makes
# `git status` fail while the temp-index tree hash still works; an empty
# changed list must fall through to a block, never advance the baseline
RG6="$WORK/g-repo-scan"; make_repo "$RG6"
SIDG6="${SID_PREFIX}-gscan"
BASELINEG6="/tmp/claude-kit-baseline-${SIDG6}"
STOPG6="{\"session_id\":\"${SIDG6}\",\"cwd\":\"${RG6}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":false}"
run_hook "$SS" "{\"session_id\":\"${SIDG6}\",\"cwd\":\"${RG6}\"}"
py_lines 200 > "$RG6/f.py"
BT6_BEFORE="$(baseline_tree "$BASELINEG6")"
printf 'garbage-not-an-index' > "$RG6/.git/index"
run_hook "$VF" "$STOPG6"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "g18: scan failure blocks instead of certifying" "$DEC" "block"
assert_contains "g18: reason names the enumeration failure" "$REASON" "enumeration failed"
assert_eq "g18: baseline NOT advanced on scan failure" "$(baseline_tree "$BASELINEG6")" "$BT6_BEFORE"

# g19/g20/g21: tampered/limit defer stamps must degrade to block, never crash
RG7="$WORK/g-repo-stamp"; make_repo "$RG7"
SIDG7="${SID_PREFIX}-gstamp"
DEFERG7="/tmp/claude-kit-defer-${SIDG7}"
SELF_MG7="/tmp/claude-reviewed-${SIDG7}"
STOPG7="{\"session_id\":\"${SIDG7}\",\"cwd\":\"${RG7}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":false}"
run_hook "$SS" "{\"session_id\":\"${SIDG7}\",\"cwd\":\"${RG7}\"}"
py_lines 410 > "$RG7/big.py"
# g19: zero-padded stamp (octal trap) — numerically valid, leash long blown:
# the hook must EMIT BLOCK JSON, not die on an arithmetic error (fail-open)
printf 'deferred-by=model reason=x\nlines=008\nfiles=001\n' > "$DEFERG7"
run_hook "$VF" "$STOPG7"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
assert_eq "g19: hook exits 0 on zero-padded stamp" "$CODE" "0"
assert_eq "g19: zero-padded stamp still yields a block decision" "$DEC" "block"
assert_file_absent "g19: defer consumed" "$DEFERG7"
# g20: absurd-length digit string is not a stamp the hook could have written
printf 'deferred-by=model reason=x\nlines=999999999999\nfiles=1\n' > "$DEFERG7"
run_hook "$VF" "$STOPG7"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "g20: overlong stamp blocks" "$DEC" "block"
assert_contains "g20: reason names the invalid defer" "$REASON" "invalid defer"
assert_file_absent "g20: tampered defer consumed" "$DEFERG7"
# g21: the file-count leash — 9 one-line business files after a valid defer
# must expire it even though line growth stays far under 150
printf 'deferred-by=model reason=mid-flight\n' > "$DEFERG7"
run_hook "$VF" "$STOPG7"
assert_eq "g21 setup: defer stamped and allowed" "$OUT" ""
for i in $(seq 1 9); do echo "print('pad $i')" > "$RG7/pad_$i.py"; done
run_hook "$VF" "$STOPG7"
DEC="$(printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null)"
REASON="$(printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null)"
assert_eq "g21: file-count growth past the leash re-blocks" "$DEC" "block"
assert_contains "g21: expiry note mentions the file leash" "$REASON" "business files"
assert_file_absent "g21: expired defer consumed" "$DEFERG7"
valid_marker "$SELF_MG7" solo
run_hook "$VF" "$STOPG7"
assert_eq "g21 cleanup: state certified" "$OUT" ""

# ===========================================================================
# G2 - own-block loop guard (5.1.1). Receipt 2026-11-20: every stop a /goal
#      evaluator continues carries stop_hook_active=true, and the gate passed
#      on the bare flag — a goal loop ended with 720 unreviewed lines.
# ===========================================================================
dec() { printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null; }
ob_setup() {  # $1 = suffix → RO, SIDO, OBO, STOPF (plain stop), STOPT (flagged stop)
  RO="$WORK/ob-$1"; make_repo "$RO"; SIDO="${SID_PREFIX}-ob$1"
  OBO="/tmp/claude-kit-ownblock-review-${SIDO}"
  STOPF="{\"session_id\":\"${SIDO}\",\"cwd\":\"${RO}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":false}"
  STOPT="{\"session_id\":\"${SIDO}\",\"cwd\":\"${RO}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":true}"
  run_hook "$SS" "{\"session_id\":\"${SIDO}\",\"cwd\":\"${RO}\"}"
}

# g22: a flagged stop that is NOT this gate's own continuation is judged normally
ob_setup 22; py_lines 200 > "$RO/feature.py"
run_hook "$VF" "$STOPT"
assert_eq "g22: foreign continuation over the threshold blocks" "$(dec)" "block"
assert_contains "g22: the block carries the loop guidance" "$(printf '%s' "$OUT" | jq -r '.reason')" "self-continuing loop"

# g23: the stop right after our own block passes; baseline untouched
B23="$(cat "/tmp/claude-kit-baseline-${SIDO}")"
run_hook "$VF" "$STOPT"
assert_eq "g23: stop after our own block passes" "$OUT" ""
assert_eq "g23: baseline untouched" "$(cat "/tmp/claude-kit-baseline-${SIDO}")" "$B23"

# g24 + g32: later flagged stops on the same tree keep passing (already asked)
N=0; for i in 1 2 3 4 5 6 7 8 9; do run_hook "$VF" "$STOPT"; [ -n "$OUT" ] && N=$((N + 1)); done
assert_eq "g24/g32: 9 more flagged stops on the unchanged tree -> 0 blocks" "$N" "0"

# g25: tree changed, unsettled, not adjacent -> asked again
py_lines 5 >> "$RO/feature.py"
run_hook "$VF" "$STOPT"
assert_eq "g25: changed tree, unsettled -> blocks again" "$(dec)" "block"

# g26: own block -> defer written -> adjacent stop passes unstamped -> next flagged stop stamps it
printf 'deferred-by=model reason=goal-loop-mid-flight\n' > "/tmp/claude-kit-defer-${SIDO}"
run_hook "$VF" "$STOPT"
assert_eq "g26: adjacent stop passes" "$OUT" ""
py_lines 5 >> "$RO/feature.py"
run_hook "$VF" "$STOPT"
assert_eq "g26: next flagged stop honors the defer" "$OUT" ""
assert_contains "g26: ...and stamps it" "$(cat "/tmp/claude-kit-defer-${SIDO}" 2>/dev/null)" "lines="

# g28: a certifying exit clears the record
valid_marker "/tmp/claude-codex-reviewed-${SIDO}" codex
py_lines 200 >> "$RO/feature.py"
run_hook "$VF" "$STOPF"
assert_eq "g28 setup: marker certifies" "$OUT" ""
assert_file_absent "g28: certification cleared the own-block record" "$OBO"

# g27: flagged stop with a batch under the threshold passes
ob_setup 27; py_lines 20 > "$RO/small.py"
run_hook "$VF" "$STOPT"
assert_eq "g27: small batch on a flagged stop passes" "$OUT" ""

# g29: tree hash unavailable - "-" never matches, and blocks never chain
ob_setup 29; py_lines 200 > "$RO/feature.py"
SEQ=""; for s in "$STOPF" "$STOPT" "$STOPT" "$STOPT"; do
  run_hook "$VF" "$s" full TMPDIR=/nonexistent-kit-smoke; [ -n "$OUT" ] && SEQ="${SEQ}B" || SEQ="${SEQ}P"; done
assert_eq "g29: no tree hash -> block/pass/block/pass (never two blocks in a row)" "$SEQ" "BPBP"
assert_eq "g29: the record holds '-' for the unknown tree" "$(sed -n '1p' "$OBO")" "-"

# g30: state permanently unwritable -> pre-5.1.1 behavior (plain blocks, flagged passes)
ob_setup 30; py_lines 200 > "$RO/feature.py"; mkdir -p "$OBO"
run_hook "$VF" "$STOPF"
assert_eq "g30: plain stop still blocks without state" "$(dec)" "block"
run_hook "$VF" "$STOPT"
assert_eq "g30: flagged stop passes without state" "$OUT" ""
run_hook "$VF" "$STOPT"
assert_eq "g30: ...and keeps passing" "$OUT" ""
rmdir "$OBO"

# g31: a partial / malformed record is no record
ob_setup 31; py_lines 200 > "$RO/feature.py"
for bad in 'fresh=1' "$(printf 'zz\nunborn\nfresh=1')" "$(printf -- '-\nunborn')"; do
  printf '%s\n' "$bad" > "$OBO"
  run_hook "$VF" "$STOPT"
  assert_eq "g31: malformed record [$(printf '%s' "$bad" | tr '\n' '|')] is ignored -> blocks" "$(dec)" "block"
done

# g36: only the first write fails -> at most two blocks in a row, then pass
ob_setup 36; py_lines 200 > "$RO/feature.py"; mkdir -p "$OBO"
run_hook "$VF" "$STOPF"; S1="$(dec)"
rmdir "$OBO"
run_hook "$VF" "$STOPT"; S2="$(dec)"
run_hook "$VF" "$STOPT"; S3="$OUT"
assert_eq "g36: transient write failure -> block, block, pass" "$S1/$S2/[$S3]" "block/block/[]"

# g33-g35: the root REVIEW.md is size-blind sensitive (reviewer rubric = a judge)
ob_setup 33; echo "# rubric" > "$RO/REVIEW.md"
run_hook "$VF" "$STOPF"
assert_eq "g33: uncommitted REVIEW.md change blocks (size-blind)" "$(dec)" "block"
printf 'deferred-by=model reason=tiny\n' > "/tmp/claude-kit-defer-${SIDO}"
run_hook "$VF" "$STOPF"
assert_contains "g33: defer rejected" "$(printf '%s' "$OUT" | jq -r '.reason // ""')" "sensitive batches cannot defer"
printf 'skipped-by=model reason=docs scope=REVIEW.md\n' > "/tmp/claude-skip-review-${SIDO}"
run_hook "$VF" "$STOPF"
assert_contains "g33: model-skip rejected" "$(printf '%s' "$OUT" | jq -r '.reason // ""')" "only the USER can skip"
assert_contains "g33: ...and audited" "$(cat "/tmp/claude-kit-skiplog-${SIDO}.jsonl" 2>/dev/null)" "model-skip-rejected"
ob_setup 34; echo "# rubric" > "$RO/REVIEW.md"; git_f "$RO" add REVIEW.md; git_f "$RO" commit -q -m "add rubric"
run_hook "$VF" "$STOPF"
assert_eq "g34: committed REVIEW.md change blocks too" "$(dec)" "block"
ob_setup 35; mkdir -p "$RO/pkg"; echo "# nested" > "$RO/pkg/REVIEW.md"
run_hook "$VF" "$STOPF"
assert_eq "g35: a non-root REVIEW.md is not sensitive" "$OUT" ""

# g37: review evidence written in answer to our block is consumed on the very
# next (flagged) stop, against THAT tree — it must not linger and certify a later one
ob_setup 37; py_lines 200 > "$RO/feature.py"
run_hook "$VF" "$STOPF"
assert_eq "g37 setup: tree A blocks" "$(dec)" "block"
valid_marker "/tmp/claude-codex-reviewed-${SIDO}" codex
run_hook "$VF" "$STOPT"
assert_eq "g37: flagged stop with a marker passes" "$OUT" ""
assert_file_absent "g37: ...and consumes the marker now" "/tmp/claude-codex-reviewed-${SIDO}"
py_lines 200 > "$RO/later.py"
run_hook "$VF" "$STOPT"
assert_eq "g37: tree B (edited after the review) is not certified by A's marker" "$(dec)" "block"

# g38: renaming the root REVIEW.md away is still a sensitive change (staged and committed)
ob_setup 38; echo "# rubric" > "$RO/REVIEW.md"; git_f "$RO" add REVIEW.md; git_f "$RO" commit -q -m rubric
rm -f "/tmp/claude-kit-baseline-${SIDO}"; run_hook "$SS" "{\"session_id\":\"${SIDO}\",\"cwd\":\"${RO}\"}"
mkdir -p "$RO/pkg"; git_f "$RO" mv REVIEW.md pkg/REVIEW.md
run_hook "$VF" "$STOPF"
assert_eq "g38: staged rename of REVIEW.md blocks" "$(dec)" "block"
assert_contains "g38: ...and names the old path" "$(printf '%s' "$OUT" | jq -r '.reason // ""')" "- REVIEW.md"
git_f "$RO" commit -q -m "move rubric"
run_hook "$VF" "$STOPF"
assert_eq "g38: committed rename of REVIEW.md blocks" "$(dec)" "block"

# g39: a non-file at an evidence path is never consumed, so it must not disable the loop guard
ob_setup 39; py_lines 200 > "$RO/feature.py"; mkdir -p "/tmp/claude-codex-reviewed-${SIDO}"
run_hook "$VF" "$STOPF"; S1="$(dec)"
run_hook "$VF" "$STOPT"; S2="$OUT"
run_hook "$VF" "$STOPT"; S3="$OUT"
assert_eq "g39: directory at the marker path -> block, then flagged stops pass" "$S1/[$S2]/[$S3]" "block/[]/[]"
rmdir "/tmp/claude-codex-reviewed-${SIDO}"

# g40: a staged rename of a business file whose old name contains " -> " is still a business change
ob_setup 40; py_lines 200 > "$RO/old -> component.py"; git_f "$RO" add -A; git_f "$RO" commit -q -m big
rm -f "/tmp/claude-kit-baseline-${SIDO}"; run_hook "$SS" "{\"session_id\":\"${SIDO}\",\"cwd\":\"${RO}\"}"
git_f "$RO" mv "old -> component.py" notes.txt
run_hook "$VF" "$STOPF"
assert_eq "g40: renaming a 200-line business file to notes.txt blocks" "$(dec)" "block"

# ===========================================================================
# H3 - classify-task.sh (explicit overrides + per-turn judgment digest)
# ===========================================================================
CT="$HOOKS/classify-task.sh"

ct_ctx() {  # $1 = prompt json string value (plain text, no quotes inside)
  run_hook "$CT" "{\"session_id\":\"${SID_PREFIX}-h3\",\"prompt\":\"$1\"}"
  CTX="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)"
}

ct_ctx "just do it please"
assert_contains "h3: 'just do it' -> explicit_skip" "$CTX" "explicit_skip"
assert_contains "h3: override still carries judgment digest" "$CTX" "KIT_JUDGMENT"
ct_ctx "直接做,不用問"
assert_contains "h3: zh skip phrase -> explicit_skip" "$CTX" "explicit_skip"
ct_ctx "please run the full workflow on this"
assert_contains "h3: 'full workflow' -> explicit_full" "$CTX" "explicit_full"
ct_ctx "這個要走完整流程"
assert_contains "h3: zh full phrase -> explicit_full" "$CTX" "explicit_full"

# heuristic branches are GONE: these used to classify, now must emit the
# digest ONLY (v4.1) — never a TASK_CLASSIFICATION
ct_ctx "fix this bug in the login flow"
assert_not_contains "h3: bug-fix prompt no longer classified" "$CTX" "TASK_CLASSIFICATION"
assert_contains "h3: ordinary prompt gets judgment digest" "$CTX" "KIT_JUDGMENT"
ct_ctx "change the button color to blue"
assert_not_contains "h3: UI prompt no longer classified" "$CTX" "TASK_CLASSIFICATION"
ct_ctx "refactor the payment module"
assert_not_contains "h3: refactor prompt no longer classified" "$CTX" "TASK_CLASSIFICATION"
ct_ctx "implement a new feature for exports"
assert_not_contains "h3: feature prompt no longer classified" "$CTX" "TASK_CLASSIFICATION"

# v4.3 descriptive-context guard: sentences DESCRIBING the workflow must
# not classify (real misfire 2026-07-10: "一直在走完整流程" -> explicit_full)
ct_ctx "我發現模型常常會到最後變成一直在走完整流程"
assert_not_contains "h3: descriptive zh full-workflow sentence not classified" "$CTX" "TASK_CLASSIFICATION"
ct_ctx "it keeps running the full review on tiny fixes"
assert_not_contains "h3: descriptive en full-review sentence not classified" "$CTX" "TASK_CLASSIFICATION"
ct_ctx "模型總是不需要 review 就出事"
assert_not_contains "h3: descriptive zh skip sentence not classified as skip" "$CTX" "TASK_CLASSIFICATION"
ct_ctx "the model always says skip review"
assert_not_contains "h3: reported speech skip phrase not classified (codex finding)" "$CTX" "TASK_CLASSIFICATION"
ct_ctx "請走完整流程"
assert_contains "h3: imperative zh full phrase still classifies" "$CTX" "explicit_full"

# v5.5 wrap-up trigger: phrasing taken from real owner messages
for p in "收尾" "棒，可以收尾了。" "跳過審查，推送並收尾" "已經沒有要做的事了，收尾，感謝你" \
         "為何測試會紅？修好之後就收尾" "looks good, wrap up" "please wrap this up"; do
  ct_ctx "$p"; assert_contains "h3: wrap-up fires on: $p" "$CTX" "KIT_WRAP_UP"
done
assert_contains "h3: wrap-up names the skill" "$CTX" "/kit:wrap-up"
for p in "為何收尾審查檢查要我明確同意才能過?" "是說我前面明明提過超多次收尾和清洗" "how does wrapping up work" \
         "don't wrap up yet" "add a gift wrapper upload form"; do
  ct_ctx "$p"; assert_not_contains "h3: wrap-up silent on: $p" "$CTX" "KIT_WRAP_UP"
done
ct_ctx "直接做，做完收尾"
assert_contains "h3: wrap-up and explicit_skip coexist" "$CTX" "explicit_skip"
assert_contains "h3: ...in the same context" "$CTX" "KIT_WRAP_UP"

# descriptive size words are NOT explicit overrides (round 1, P2)
ct_ctx "this should be a small change in the auth middleware"
assert_not_contains "h3: descriptive 'small change' does not opt out" "$CTX" "TASK_CLASSIFICATION"
ct_ctx "we need a quick fix for the login bug"
assert_not_contains "h3: descriptive 'quick fix' does not opt out" "$CTX" "TASK_CLASSIFICATION"

# field-name tolerance: user_input instead of prompt
run_hook "$CT" "{\"session_id\":\"${SID_PREFIX}-h3\",\"user_input\":\"just do it\"}"
CTX="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)"
assert_contains "h3: .user_input field accepted" "$CTX" "explicit_skip"

# empty / missing prompt -> fully silent (no digest on empty input)
run_hook "$CT" "{}"
assert_eq "h3: empty input silent" "$OUT" ""

# v4.8: classify-task snapshots the working tree at turn start (feeds the
# Stop gate's turn-scoped enforcement). Runs regardless of prompt content.
CT_R="$WORK/h3-turnstart-repo"; make_repo "$CT_R"
CT_SID="${SID_PREFIX}-h3ts"; CT_TS="/tmp/claude-kit-turnstart-${CT_SID}"
rm -f "$CT_TS"
run_hook "$CT" "{\"session_id\":\"${CT_SID}\",\"cwd\":\"${CT_R}\",\"prompt\":\"hello\"}"
assert_file_exists "h3: classify-task writes turn-start snapshot in a git repo" "$CT_TS"
if sed -n '1p' "$CT_TS" 2>/dev/null | grep -qE '^[0-9a-f]{40}$'; then
  pass "h3: snapshot is a tree hash"
else
  fail "h3: snapshot is a tree hash" "got [$(cat "$CT_TS" 2>/dev/null)]"
fi
# rewritten every prompt (NOT write-if-missing): an edit changes the hash
FIRST_TS="$(cat "$CT_TS" 2>/dev/null)"
py_lines 3 > "$CT_R/new.py"
run_hook "$CT" "{\"session_id\":\"${CT_SID}\",\"cwd\":\"${CT_R}\",\"prompt\":\"again\"}"
if [ "$(cat "$CT_TS" 2>/dev/null)" != "$FIRST_TS" ]; then
  pass "h3: snapshot rewritten each prompt (reflects the new edit)"
else
  fail "h3: snapshot rewritten each prompt" "hash unchanged after an edit"
fi
# snapshotting must not disturb the classification/digest output
CTX="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)"
assert_contains "h3: snapshot side-channel leaves the digest intact" "$CTX" "KIT_JUDGMENT"
# non-git cwd: no snapshot, no error
NG="$WORK/h3-nongit-ts"; mkdir -p "$NG"; kit_toml_fixture "$NG"; NG_SID="${SID_PREFIX}-h3ng"
run_hook "$CT" "{\"session_id\":\"${NG_SID}\",\"cwd\":\"${NG}\",\"prompt\":\"hi\"}"
assert_eq "h3: non-git classify still exit 0" "$CODE" "0"
assert_file_absent "h3: non-git writes no snapshot" "/tmp/claude-kit-turnstart-${NG_SID}"
# gate disabled: the snapshot is unused work, so it must be skipped — but the
# judgment digest must still be emitted (codex finding, 2026-07-24)
GOFF_SID="${SID_PREFIX}-h3goff"; GOFF_TS="/tmp/claude-kit-turnstart-${GOFF_SID}"
rm -f "$GOFF_TS"
run_hook "$CT" "{\"session_id\":\"${GOFF_SID}\",\"cwd\":\"${CT_R}\",\"prompt\":\"hi\"}" full KIT_REVIEW_GATE=off
assert_file_absent "h3: gate-off skips the unused turn snapshot" "$GOFF_TS"
CTX="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)"
assert_contains "h3: gate-off still emits the judgment digest" "$CTX" "KIT_JUDGMENT"
# fail-closed: a recompute that can't run (non-git cwd) CLEARS a stale prior
# snapshot rather than leaving it for the Stop gate to misread (codex finding)
STALE_SID="${SID_PREFIX}-h3stale"; STALE_TS="/tmp/claude-kit-turnstart-${STALE_SID}"
printf 'deadbeefdeadbeefdeadbeefdeadbeefdeadbeef\n' > "$STALE_TS"
run_hook "$CT" "{\"session_id\":\"${STALE_SID}\",\"cwd\":\"${NG}\",\"prompt\":\"hi\"}"
assert_file_absent "h3: stale snapshot cleared when recompute can't run" "$STALE_TS"

# v4.9 defer reminder rides the SAME single JSON context (a second output
# document would corrupt the hook protocol — codex finding 2026-08-02)
DR_SID="${SID_PREFIX}-h3defer"
DR_DEFER="/tmp/claude-kit-defer-${DR_SID}"
printf 'deferred-by=model reason=x\n' > "$DR_DEFER"
run_hook "$CT" "{\"session_id\":\"${DR_SID}\",\"prompt\":\"hello\"}"
DR_CTX="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)"
assert_contains "h3: defer reminder present when defer file exists" "$DR_CTX" "deferred unreviewed batch"
assert_contains "h3: defer reminder names /kit:skip-review (v5)" "$DR_CTX" "/kit:skip-review"
assert_contains "h3: reminder shares the digest context (merged, not appended)" "$DR_CTX" "KIT_JUDGMENT"
if printf '%s' "$OUT" | jq -e . >/dev/null 2>&1; then
  pass "h3: defer-reminder output is a single valid JSON doc"
else
  fail "h3: defer-reminder output is a single valid JSON doc" "jq parse failed on stdout"
fi
rm -f "$DR_DEFER"
run_hook "$CT" "{\"session_id\":\"${DR_SID}\",\"prompt\":\"hello\"}"
DR_CTX="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext // ""' 2>/dev/null)"
assert_not_contains "h3: no reminder without a defer file" "$DR_CTX" "deferred unreviewed batch"

# ===========================================================================
# H4 - protect-paths.sh (v4.0 no-touch-zone enforcement; v5: kit.toml
# [protected] is the zone list, kit-owned = plugin root / ~/.config/kit)
# ===========================================================================
PP="$HOOKS/protect-paths.sh"
R4="$WORK/h4-repo"
make_repo "$R4"
mkdir -p "$R4/.claude"

pp_json() {  # $1 = file_path value  [$2 = tool_input key, default file_path]
  local key="${2:-file_path}"
  printf '{"session_id":"%s-h4","cwd":"%s","hook_event_name":"PreToolUse","tool_name":"Edit","tool_input":{"%s":"%s"}}' \
    "$SID_PREFIX" "$R4" "$key" "$1"
}
pp_decision() { printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision // ""' 2>/dev/null; }
pp_reason()   { printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null; }

# v5: the project's .claude/ holds no kit files any more — nothing there is
# kit-owned; kit.toml is project-owned (the model ADDS protected entries;
# loosening is caught by the Stop gate's sensitive-path floor, not here)
# final-review fix: Claude Code settings carry the kit's off switches
# (enabledPlugins, disableAllHooks, env KIT=off / KIT_BREAKER=off) -> ask
run_hook "$PP" "$(pp_json "$R4/.claude/settings.json")"
assert_eq "h4: project .claude/settings.json escalates to ask (kit off-switches)" "$(pp_decision)" "ask"
run_hook "$PP" "$(pp_json "$R4/.claude/settings.local.json")"
assert_eq "h4: project .claude/settings.local.json escalates to ask" "$(pp_decision)" "ask"
run_hook "$PP" "$(pp_json "$FAKE_HOME/.claude/settings.json")"
assert_eq "h4: user ~/.claude/settings.json escalates to ask" "$(pp_decision)" "ask"
run_hook "$PP" "$(pp_json "$WORK/ccfg/settings.json")" full CLAUDE_CONFIG_DIR="$WORK/ccfg"
assert_eq "h4: CLAUDE_CONFIG_DIR settings.json escalates to ask" "$(pp_decision)" "ask"
run_hook "$PP" "$(pp_json "$R4/.claude/notes.md")"
assert_eq "h4: other project .claude files stay editable" "$OUT" ""
run_hook "$PP" "$(pp_json "$R4/kit.toml")"
assert_eq "h4: kit.toml itself editable (project-owned)" "$OUT" ""
run_hook "$PP" "$(pp_json "$R4/src/ok.py")"
assert_eq "h4: normal file allowed" "$OUT" ""

# P-v5-5: kit-owned = files under the plugin root, when the plugin is NOT
# inside the project (run_hook exports CLAUDE_PLUGIN_ROOT=<kit>/plugin)
run_hook "$PP" "$(pp_json "$KIT_ROOT/plugin/hooks/lib.sh")"
assert_eq "p-v5-5: plugin-root file escalates to ask" "$(pp_decision)" "ask"
assert_contains "p-v5-5: ask routes edits through the kit repo" "$(pp_reason)" "/reload-plugins"
assert_not_contains "p-v5-5: ask no longer mentions init.sh" "$(pp_reason)" "init.sh"
run_hook "$PP" "$(pp_json "$KIT_ROOT/plugin/skills/../rules/kit-workflow.md")"
assert_eq "p-v5-5: dot-dot smuggling into the plugin root still caught" "$(pp_decision)" "ask"
run_hook "$PP" "$(pp_json "$KIT_ROOT/plugin/hooks/lib.sh")" full CLAUDE_PLUGIN_ROOT=
assert_eq "p-v5-5: unset CLAUDE_PLUGIN_ROOT falls back to the hook's own plugin dir" "$(pp_decision)" "ask"
# P-v5-6: plugin inside the project (developing the kit itself) -> allowed
mkdir -p "$R4/plugin/hooks"
run_hook "$PP" "$(pp_json "$R4/plugin/hooks/lib.sh")" full CLAUDE_PLUGIN_ROOT="$R4/plugin"
assert_eq "p-v5-6: plugin inside the project is editable (kit repo dev)" "$OUT" ""
# P-v5-7: ~/.config/kit (privacy.local.toml, config.toml) is kit-owned
run_hook "$PP" "$(pp_json "$FAKE_HOME/.config/kit/privacy.local.toml")"
assert_eq "p-v5-7: ~/.config/kit/privacy.local.toml escalates to ask" "$(pp_decision)" "ask"
run_hook "$PP" "$(pp_json "$WORK/kcfg/config.toml")" full KIT_CONFIG_HOME="$WORK/kcfg"
assert_eq "p-v5-7: KIT_CONFIG_HOME location escalates to ask" "$(pp_decision)" "ask"
run_hook "$PP" "$(pp_json "$FAKE_HOME/.config/kit/config.toml")" full KIT_CONFIG_HOME="$WORK/kcfg"
assert_eq "p-v5-7: ~/.config/kit stays kit-owned even with KIT_CONFIG_HOME set" "$(pp_decision)" "ask"
run_hook "$PP" "$(pp_json "$FAKE_HOME/.config/kitchen/x.toml")"
assert_eq "p-v5-7: sibling dir sharing the prefix is not kit-owned" "$OUT" ""

# B-v5 Edit-tool side door: git config files carry core.hooksPath (a local
# hooksPath silently overrides the global guard) -> escalate to the USER
run_hook "$PP" "$(pp_json "$R4/.git/config")"
assert_eq "b-v5: Edit of .git/config escalates to ask" "$(pp_decision)" "ask"
assert_contains "b-v5: .git/config ask names the guard" "$(pp_reason)" "core.hooksPath"
run_hook "$PP" "$(pp_json "$R4/.git/worktrees/wt1/config.worktree")"
assert_eq "b-v5: Edit of a worktree config.worktree escalates to ask" "$(pp_decision)" "ask"
run_hook "$PP" "$(pp_json "$FAKE_HOME/.gitconfig")"
assert_eq "b-v5: Edit of ~/.gitconfig escalates to ask" "$(pp_decision)" "ask"
run_hook "$PP" "$(pp_json "$FAKE_HOME/.config/git/config")"
assert_eq "b-v5: Edit of ~/.config/git/config escalates to ask" "$(pp_decision)" "ask"
run_hook "$PP" "$(pp_json "$R4/src/git/config")"
assert_eq "b-v5: an ordinary file named config is not escalated" "$OUT" ""
# Phase 4: the guard's state dir holds bypass files and the audit log (Edit/Write route)
run_hook "$PP" "$(pp_json "$FAKE_HOME/.local/state/kit/guard/bypass-0123456789ab")"
assert_eq "b-v5: Write of a guard bypass file escalates to ask" "$(pp_decision)" "ask"
run_hook "$PP" "$(pp_json "$WORK/kstate/guard/audit.jsonl")" full KIT_STATE_HOME="$WORK/kstate"
assert_eq "b-v5: Edit of the guard audit log (KIT_STATE_HOME) escalates to ask" "$(pp_decision)" "ask"

# P-v5-2: a leftover v4 .claude/protected-paths is no longer read
echo "src/legacy/" > "$R4/.claude/protected-paths"
run_hook "$PP" "$(pp_json "$R4/src/legacy/deep/pay.py")"
assert_eq "p-v5-2: v4 .claude/protected-paths ignored (kit.toml has no entries)" "$OUT" ""
rm -f "$R4/.claude/protected-paths"

# P-v5-1/3: user-declared zones in kit.toml: trailing-slash subtree, glob,
# full-line comments and blanks inside the array
cat > "$R4/kit.toml" <<'EOF'
kit = 5
visibility = "public"
protected = [              # header-line comment is fine
  # no-touch zones (smoke fixture)
  "src/legacy/",

  "*.secret",
  "vendor/lib/*",
]
EOF
run_hook "$PP" "$(pp_json "$R4/vendor/lib/x.py")"
assert_eq "p-v5-1: kit.toml protected glob denies" "$(pp_decision)" "deny"
assert_contains "p-v5-1: deny names kit.toml [protected]" "$(pp_reason)" "kit.toml [protected]"
run_hook "$PP" "$(pp_json "$R4/src/legacy/deep/pay.py")"
assert_eq "h4: trailing-slash pattern covers subtree" "$(pp_decision)" "deny"
run_hook "$PP" "$(pp_json "$R4/src/./legacy/./deep/pay.py")"
assert_eq "h4: single-dot segments normalized before match" "$(pp_decision)" "deny"
run_hook "$PP" "$(pp_json "$R4/src/x/../legacy/a.py")"
assert_eq "h4: dot-dot smuggling into a zone still caught" "$(pp_decision)" "deny"
assert_contains "h4: user-zone deny names the pattern" "$(pp_reason)" "src/legacy/"
assert_contains "h4: user-zone deny routes to the user" "$(pp_reason)" "ask the user"
run_hook "$PP" "$(pp_json "$R4/config.secret")"
assert_eq "p-v5-3: glob after a blank + comment line matches" "$(pp_decision)" "deny"
run_hook "$PP" "$(pp_json "$R4/src/ok.py")"
assert_eq "h4: unlisted file still allowed with list present" "$OUT" ""
run_hook "$PP" "$(pp_json "src/legacy/x.py")"
assert_eq "h4: already-relative path matched too" "$(pp_decision)" "deny"
# a trailing slash in cwd must not break the prefix match (silent fail-open)
run_hook "$PP" "$(printf '{"session_id":"%s-h4","cwd":"%s/","hook_event_name":"PreToolUse","tool_name":"Edit","tool_input":{"file_path":"%s/src/legacy/deep/pay.py"}}' "$SID_PREFIX" "$R4" "$R4")"
assert_eq "h4: trailing-slash cwd still enforced" "$(pp_decision)" "deny"
run_hook "$PP" "$(pp_json "$R4/src/legacy/nb.ipynb" notebook_path)"
assert_eq "h4: notebook_path field covered" "$(pp_decision)" "deny"

# user-only escape hatch
run_hook "$PP" "$(pp_json "$R4/src/legacy/deep/pay.py")" full KIT_PROTECT=off
assert_eq "h4: KIT_PROTECT=off disables enforcement" "$OUT" ""

# P-v5-4: an inline comment on an entry line breaks the D7 contract -> the
# hook fails OPEN (no protected paths, never crashes) and says why on
# stderr; kit doctor flags the file
cat > "$R4/kit.toml" <<'EOF'
kit = 5
protected = [
  "src/legacy/",  # inline comment: not allowed
]
EOF
run_hook "$PP" "$(pp_json "$R4/src/legacy/deep/pay.py")"
assert_eq "p-v5-4: inline comment -> fail open (allow)" "$OUT|$CODE" "|0"
assert_contains "p-v5-4: inline comment diagnosed on stderr" "$ERR" "kit.toml protected: inline comment"
run_hook "$PP" "$(pp_json "$KIT_ROOT/plugin/hooks/lib.sh")"
assert_eq "p-v5-4: malformed protected does not disable the kit-owned ask" "$(pp_decision)" "ask"
kit_toml_fixture "$R4"

# malformed / empty input -> silent allow
run_hook "$PP" "{}"
assert_eq "h4: empty input silent" "$OUT" ""
assert_eq "h4: empty input exit 0" "$CODE" "0"

# ===========================================================================
# H5 - tool-breaker.sh (v4.0 retry-spiral breaker + telemetry)
# ===========================================================================
TB="$HOOKS/tool-breaker.sh"
kit_toml_fixture "$WORK"   # tb_call uses $WORK as cwd: activate the kit there

tb_call() {  # $1 = session-id suffix  $2 = tool_name  $3 = command string
  printf '{"session_id":"%s-%s","cwd":"%s","hook_event_name":"PreToolUse","tool_name":"%s","tool_input":{"command":"%s"}}' \
    "$SID_PREFIX" "$1" "$WORK" "$2" "$3"
}
tb_fail() {  # $1 = session-id suffix  $2 = tool_name
  printf '{"session_id":"%s-%s","cwd":"%s","hook_event_name":"PostToolUseFailure","tool_name":"%s"}' \
    "$SID_PREFIX" "$1" "$WORK" "$2"
}
tb_decision() { printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision // ""' 2>/dev/null; }

# identical x2 allowed, x3 denied, different call resets
run_hook "$TB" "$(tb_call h5 Bash 'make test')"
assert_eq "h5: 1st call allowed" "$OUT" ""
run_hook "$TB" "$(tb_call h5 Bash 'make test')"
assert_eq "h5: 2nd identical allowed" "$OUT" ""
run_hook "$TB" "$(tb_call h5 Bash 'make test')"
assert_eq "h5: 3rd identical denied" "$(tb_decision)" "deny"
assert_contains "h5: deny message is the circuit breaker" "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""')" "CIRCUIT BREAKER"
run_hook "$TB" "$(tb_call h5 Bash 'make test-v2')"
assert_eq "h5: changed arguments reset the breaker" "$OUT" ""
LOG5="/tmp/claude-kit-toollog-${SID_PREFIX}-h5.jsonl"
assert_file_exists "h5: telemetry log written" "$LOG5"
if grep -q '"e":"deny"' "$LOG5" 2>/dev/null; then
  pass "h5: deny event logged"
else
  fail "h5: deny event logged" "no deny line in $LOG5"
fi
# privacy promise: hashes only, raw tool arguments never reach the log
if grep -q 'make test' "$LOG5" 2>/dev/null; then
  fail "h5: telemetry log carries no raw arguments" "found raw command text in $LOG5"
else
  pass "h5: telemetry log carries no raw arguments"
fi

# polling tools are exempt AND do not reset a building spiral
run_hook "$TB" "$(tb_call h5b Edit 'same')"
run_hook "$TB" "$(tb_call h5b Edit 'same')"
run_hook "$TB" "$(tb_call h5b TaskOutput 'poll')"
assert_eq "h5: polling tool exempt from breaker" "$OUT" ""
run_hook "$TB" "$(tb_call h5b Edit 'same')"
assert_eq "h5: poll between identical calls does not reset spiral" "$(tb_decision)" "deny"
run_hook "$TB" "$(tb_call h5c TaskOutput 'poll')"
run_hook "$TB" "$(tb_call h5c TaskOutput 'poll')"
run_hook "$TB" "$(tb_call h5c TaskOutput 'poll')"
assert_eq "h5: identical polling never denied" "$OUT" ""

# failure-density soft warning: 3rd recent failure -> exit 2 + stderr
run_hook "$TB" "$(tb_fail h5d Bash)"
assert_eq "h5: 1st failure quiet" "$CODE" "0"
run_hook "$TB" "$(tb_fail h5d Bash)"
assert_eq "h5: 2nd failure quiet" "$CODE" "0"
run_hook "$TB" "$(tb_fail h5d Bash)"
assert_eq "h5: 3rd failure warns via exit 2" "$CODE" "2"
assert_contains "h5: warning tells the model to stop retrying" "$ERR" "STOP retrying"

# a failure event must NOT reset a building identical-call spiral
run_hook "$TB" "$(tb_call h5f Bash 'same-cmd')"
run_hook "$TB" "$(tb_call h5f Bash 'same-cmd')"
run_hook "$TB" "$(tb_fail h5f Bash)"
run_hook "$TB" "$(tb_call h5f Bash 'same-cmd')"
assert_eq "h5: failure event does not reset the spiral counter" "$(tb_decision)" "deny"

# user-only escape hatch + malformed input
run_hook "$TB" "$(tb_call h5e Bash 'x')" full KIT_BREAKER=off
run_hook "$TB" "$(tb_call h5e Bash 'x')" full KIT_BREAKER=off
run_hook "$TB" "$(tb_call h5e Bash 'x')" full KIT_BREAKER=off
assert_eq "h5: KIT_BREAKER=off disables the breaker" "$OUT" ""
run_hook "$TB" "{}"
assert_eq "h5: empty input silent" "$OUT" ""
assert_eq "h5: empty input exit 0" "$CODE" "0"

# ===========================================================================
# V - verifier-pipe guard (v4.10, in tool-breaker.sh). RED-first. Receipt:
#     a piped test runner reports the FILTER's exit code; local-b chained
#     `pytest | tail && git commit` 3x in one real session. Contract: four
#     stages (waivers -> newline fold -> quote neutralizer -> one ordered
#     regex); prefer false negatives; anti-footgun NOT anti-evasion
#     (deliberate quote-splitting is out of scope per the v4.9 threat
#     boundary — a Bash-holder can rewrite the baseline file directly).
# ===========================================================================
tbv() {  # $1 = session-id suffix  $2 = raw command (jq-escaped into JSON)
  jq -cn --arg sid "${SID_PREFIX}-$1" --arg cwd "$WORK" --arg cmd "$2" \
    '{session_id:$sid, cwd:$cwd, hook_event_name:"PreToolUse", tool_name:"Bash", tool_input:{command:$cmd}}'
}
VLOG_SID() { printf '/tmp/claude-kit-toollog-%s-%s.jsonl' "$SID_PREFIX" "$1"; }

run_hook "$TB" "$(tbv v1 'pytest -q tests/ | tail -5 && git commit -m wip')"
assert_eq "v1: piped runner + commit chain denied" "$(tb_decision)" "deny"
REASON="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null)"
assert_contains "v1: reason teaches pipefail" "$REASON" "pipefail"
assert_contains "v1: reason names the exit-code mechanism" "$REASON" "exit code"

run_hook "$TB" "$(tbv v2 'set -o pipefail; pytest -q | tee out.log && git commit -m ok')"
assert_eq "v2: pipefail waives the guard" "$(tb_decision)" ""

run_hook "$TB" "$(tbv v3 'pytest -q | tail -5')"
assert_eq "v3: no commit chain allowed" "$(tb_decision)" ""

run_hook "$TB" "$(tbv v4 'npm test | grep -v warn ; git push origin main')"
assert_eq "v4: npm test pipe + push denied" "$(tb_decision)" "deny"

run_hook "$TB" "$(tbv v5 'pytest -q || git commit -m fallback')"
assert_eq "v5: || is not a pipe" "$(tb_decision)" ""

run_hook "$TB" "$(tbv v6 'cat data.txt | grep foo && git commit -m x')"
assert_eq "v6: non-runner pipe allowed" "$(tb_decision)" ""

run_hook "$TB" "$(tbv v7 'pytest -q tests/ | tail -5 && git commit -m wip')" full KIT_BREAKER=off
assert_eq "v7: KIT_BREAKER=off waives the guard" "$OUT" ""

assert_contains "v8: deny audited as e:deny" "$(cat "$(VLOG_SID v1)" 2>/dev/null)" '"e":"deny"'
assert_contains "v8: deny audited as k:pipe-guard" "$(cat "$(VLOG_SID v1)" 2>/dev/null)" '"k":"pipe-guard"'
assert_not_contains "v8: telemetry carries no raw command" "$(cat "$(VLOG_SID v1)" 2>/dev/null)" "tail -5"
assert_not_contains "v8: pre-guard events carry no k field" "$(cat "$(VLOG_SID v3)" 2>/dev/null)" '"k":'

run_hook "$TB" "$(tbv v9 "printf '%s' 'pytest | tail && git commit' > repro.txt && git commit -m docs")"
assert_eq "v9: printf-quoted shape allowed (waiver + anchor)" "$(tb_decision)" ""

run_hook "$TB" "$(tbv v10 'cat <<EOF > doc.md
pytest | tail && git commit
EOF
git commit -m docs')"
assert_eq "v10: heredoc containing the shape allowed" "$(tb_decision)" ""

run_hook "$TB" "$(tbv v11 'git commit -m x && pytest -q | tail -3')"
assert_eq "v11: commit BEFORE the pipe allowed (ordering)" "$(tb_decision)" ""

run_hook "$TB" "$(tbv v12 'pytest -q | tail -5
git commit -m y')"
assert_eq "v12: newline-separated commit denied (fold)" "$(tb_decision)" "deny"

run_hook "$TB" "$(tbv v13 'set +o pipefail; pytest -q | tail && git commit -m z')"
assert_eq "v13: set +o pipefail allowed — DOCUMENTED false negative" "$(tb_decision)" ""

# v14: a pipe-guard deny between two identical calls keeps the spiral
# invariant — the denied attempt was still logged as a call in between
run_hook "$TB" "$(tbv v14 'echo alpha')"
run_hook "$TB" "$(tbv v14 'pytest -q | tail && git commit -m spiral')"
run_hook "$TB" "$(tbv v14 'echo alpha')"
assert_eq "v14: guarded call between identical calls resets nothing wrongly" "$(tb_decision)" ""

# v15: repeated unsafe command keeps getting the SPECIFIC pipe-guard reason
run_hook "$TB" "$(tbv v15 'pytest -q | tail && git commit -m again')"
run_hook "$TB" "$(tbv v15 'pytest -q | tail && git commit -m again')"
run_hook "$TB" "$(tbv v15 'pytest -q | tail && git commit -m again')"
REASON="$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null)"
assert_eq "v15: third unsafe call still denied" "$(tb_decision)" "deny"
assert_contains "v15: pipe-guard message wins over generic breaker" "$REASON" "pipefail"

# v16: polling exemption untouched (regression) — covered by h5 polling
# cases above; assert the guard did not add k to poll events
run_hook "$TB" "$(tb_call h5c TaskOutput 'poll')"
assert_eq "v16: polling still exempt" "$OUT" ""

run_hook "$TB" "$(tbv v17 "pytest -q | grep '&& git commit'")"
assert_eq "v17: quoted filter argument allowed" "$(tb_decision)" ""

run_hook "$TB" "$(tbv v18 "pytest -q | sed -n '/; git commit/p'")"
assert_eq "v18: quoted sed program allowed" "$(tb_decision)" ""

run_hook "$TB" "$(tbv v19 "FOO=' pytest -q | tail && git commit'; echo done")"
assert_eq "v19: quoted assignment allowed" "$(tb_decision)" ""

run_hook "$TB" "$(tbv v20 "pytest -q | tail && 'printf' git commit")"
assert_eq "v20: placeholder keeps word position (no phantom git)" "$(tb_decision)" ""

run_hook "$TB" "$(tbv v21 "pytest -q | tail && g'it' commit -m x")"
assert_eq "v21: quote-split evasion allowed — OUT OF SCOPE (anti-footgun, not anti-evasion)" "$(tb_decision)" ""

run_hook "$TB" "$(tbv v22 "pytest -q | tail && 'mytool' git commit")"
assert_eq "v22: quoted executable + git-looking args allowed" "$(tb_decision)" ""

run_hook "$TB" "$(tbv v23 'pytest -q | grep "foo\" && git commit"')"
assert_eq "v23: escaped double quote stays data" "$(tb_decision)" ""

run_hook "$TB" "$(tbv v24 'pytest -q | tail && git commit -m "fix \"quoted\" msg"')"
assert_eq "v24: real commit with escaped-quote message denied" "$(tb_decision)" "deny"

run_hook "$TB" "$(tbv v25 "pytest -q | grep -F \$'foo\\' && git commit'")"
assert_eq "v25: ANSI-C quoted apostrophe stays data" "$(tb_decision)" ""

# ===========================================================================
# B-v5 - guard-preserve (D13, in tool-breaker.sh). The global git guard
# (core.hooksPath shims) cannot stop `git --no-verify`; a model's Bash call
# is visible here, so the model-side bypasses are denied and routed to the
# USER-only `kit guard bypass "<reason>"`. Anti-footgun with cheap hardening
# (quoted single tokens, abbreviations, nested shells); variables, aliases
# and scripts stay out of scope (v4.9 threat boundary).
# ===========================================================================
bgp_reason() { printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null; }
BN=0
bgp() {  # $1 = expected decision ("deny" or "")  $2 = label  $3 = command
  BN=$((BN + 1))
  run_hook "$TB" "$(tbv "bgp$BN" "$3")"
  assert_eq "b-v5: $2" "$(tb_decision)" "$1"
}
bgp deny "commit --no-verify denied"                    'git commit -m x --no-verify'
assert_contains "b-v5: reason routes to kit guard bypass (user-only)" "$(bgp_reason)" 'kit guard bypass "<reason>"'
assert_contains "b-v5: deny audited as k:guard-preserve" "$(cat "$(VLOG_SID "bgp$BN")" 2>/dev/null)" '"k":"guard-preserve"'
bgp deny "push --no-verify denied"                      'git push --no-verify origin main'
bgp deny "commit -n (= --no-verify) denied"             'git commit -n -m "x"'
bgp deny "KIT_GUARD= prefix denied"                     'KIT_GUARD=off git commit -m x'
bgp deny "global core.hooksPath edit denied"            'git config --global core.hooksPath /x'
bgp deny "git -C <dir> commit --no-verify denied"       'git -C repo commit --no-verify -m x'
bgp deny "clustered short flag -nm denied"              'git commit -nm x'
bgp deny "quoted single-token --no-verify denied"       'git commit "--no-verify" -m x'
bgp deny "split-quoted --no-\"verify\" denied"          'git commit --no-"verify" -m x'
bgp deny "abbreviated --no-verif denied"                'git commit --no-verif -m x'
bgp deny "merge --no-verify denied"                     'git merge --no-verify feature'
bgp deny "case-folded core.hookspath denied"            'git config core.hookspath /dev/null'
bgp deny "per-command -c core.hooksPath denied"         'git -c core.hooksPath=/dev/null commit -m x'
bgp deny "quoted key \"core.hooksPath\" denied"         'git config "core.hooksPath" /x'
bgp deny "nested bash -c --no-verify denied"            'bash -c "git commit --no-verify -m x"'
bgp deny "GIT_CONFIG_GLOBAL override denied"            'GIT_CONFIG_GLOBAL=/dev/null git commit -m x'
bgp deny "HOME= override before git push denied"        'HOME=/tmp/x git push origin main'
bgp deny "echo prefix does not exempt"                  'echo hi; git commit --no-verify -m x'
bgp ""   "quoted --no-verify inside a message allowed"  'git commit -m "no --no-verify here"'
bgp ""   "push -n (dry-run) allowed"                    'git push -n origin main'
bgp ""   "log -n allowed"                               'git log -n 5'
bgp ""   "echo core allowed"                            'echo core'
bgp ""   "plain push allowed"                           'git push origin main'
bgp ""   "commit --amend --no-edit allowed"             'git commit --amend --no-edit'
bgp ""   "log --grep commit -n allowed"                 'git log --grep commit -n 3'
bgp ""   "grep for the flag text (no git) allowed"      'grep -rn -- "--no-verify" docs/'
bgp ""   "fetch --no-verbose allowed (not --no-verify)"  'git fetch --no-verbose origin'
bgp ""   "KIT_GUARD= inside a message allowed"          'git commit -m "fix: KIT_GUARD= is ignored"'
# final-review fixes (fresh-context reviewer, 2026-10-19)
bgp deny "backslash-newline continuation before --no-verify denied" $'git commit \\\n  --no-verify \\\n  -m "wip"'
bgp deny "backslash-newline continuation before commit -n denied"  $'git \\\n  commit -n -m wip'
bgp ""   "isolated test run with HOME= / GIT_CONFIG_GLOBAL= allowed" 'HOME=/tmp/h GIT_CONFIG_GLOBAL=/tmp/g bash tests/run-all.sh'
bgp ""   "export GIT_CONFIG_GLOBAL then a non-git command allowed"   'export GIT_CONFIG_GLOBAL=/dev/null; pytest -q'
bgp ""   "HOME= scoped to the test command, then a plain commit allowed" 'HOME=/tmp/h bash tests/run-all.sh && git commit -m wip'
bgp deny "export GIT_CONFIG_GLOBAL then git commit denied"           'export GIT_CONFIG_GLOBAL=/dev/null; git commit -m x'
bgp deny "export HOME then git push denied"                          'export HOME=/tmp/x && git push origin main'
bgp ""   "reading core.hooksPath (--get) allowed"                    'git config --get core.hooksPath'
bgp ""   "reading core.hooksPath (bare key) allowed"                 'git config --global core.hooksPath'
bgp ""   "grep for core.hooksPath allowed"                           'grep -rn core.hooksPath docs/'
bgp ""   "grep for KIT_GUARD= allowed"                               "grep -rn 'KIT_GUARD=' plugin/"
bgp deny "--unset core.hooksPath denied"                             'git config --global --unset core.hooksPath'
bgp deny "--remove-section core denied"                              'git config --global --remove-section core'
bgp deny "git config unset subcommand denied"                        'git config unset --global core.hooksPath'
bgp deny "GIT_CONFIG_KEY_n=core.hooksPath denied"                    'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null git commit -m x'
bgp deny "export KIT_GUARD= denied"                                  'export KIT_GUARD=off'
bgp deny "env KIT_GUARD= denied"                                     'env KIT_GUARD=off git commit -m x'
bgp ""   "bash test runner + commit message naming -n allowed"       'bash tests/run-all.sh && git commit -m "fix: handle -n flag in parser"'
bgp ""   "bash test runner + commit message naming core.hooksPath allowed" 'bash tests/guard-smoke.sh && git commit -m "feat(guard): core.hooksPath shim"'
bgp deny "sh -c with commit -n denied"                               "sh -c 'git commit -n -m x'"
bgp deny "eval with --no-verify denied"                              'eval "git commit --no-verify -m x"'
run_hook "$TB" "$(tbv bgpoff 'git commit --no-verify -m x')" full KIT_BREAKER=off
assert_eq "b-v5: KIT_BREAKER=off (user-only) disables guard-preserve" "$OUT" ""
# Phase 3 orchestrator ruling R-guard-scope: absolute-path / wrapped git
bgp deny "absolute-path /usr/bin/git commit --no-verify denied"      '/usr/bin/git commit --no-verify -m x'
bgp deny "absolute-path git commit -n denied"                        '/usr/bin/git commit -n -m x'
bgp deny "absolute-path git config core.hooksPath denied"            '/usr/bin/git config --global core.hooksPath /x'
bgp deny "HOME= before absolute-path git push denied"                'HOME=/tmp/x /usr/bin/git push origin main'
bgp deny "export GIT_CONFIG_GLOBAL then absolute-path commit denied" 'export GIT_CONFIG_GLOBAL=/dev/null; /usr/bin/git commit -m x'
bgp deny "command git commit --no-verify denied"                     'command git commit --no-verify -m x'
bgp deny "env git push --no-verify denied"                           'env git push --no-verify origin main'
bgp deny "env -i git commit -n denied"                               'env -i git commit -n -m x'
bgp deny "backslash-escaped \\git commit --no-verify denied"          '\git commit --no-verify -m x'
bgp ""   "absolute-path git log -n allowed"                          '/usr/bin/git log -n 3'
bgp ""   "ls of the git binary allowed"                              'ls -l /usr/bin/git'
# Phase-3 final review: an EMPTY value also disables the global hooks (git 2.43 verified)
bgp deny "core.hooksPath set to empty \"\" denied"                   'git config --global core.hooksPath ""'
bgp deny "core.hooksPath set to empty '' denied"                     "git config core.hooksPath ''"
bgp ""   "commit with an empty message still allowed"                'git commit --allow-empty-message -m ""'
# Phase 4: the bypass itself is USER-only (design §7.4) — the model may not arm one
bgp deny "kit guard bypass denied (user-only)"                       'kit guard bypass "need it"'
bgp deny "bin/kit guard bypass denied"                               'python3 bin/kit guard bypass "x"'
bgp deny "~/.local/bin/kit guard bypass denied"                      '~/.local/bin/kit guard bypass x'
bgp deny "script -c wrapping kit guard bypass denied"                'script -qec "kit guard bypass x" /dev/null'
bgp deny "hand-written bypass file denied"                           'echo "{\"expires\":9999999999}" > ~/.local/state/kit/guard/bypass-0123456789ab'
bgp deny "copying a bypass file into place denied"                   'cp /tmp/f ~/.local/state/kit/guard/bypass-0123456789ab'
bgp deny "KIT_STATE_HOME= before git commit denied"                  'KIT_STATE_HOME=/tmp/s git commit -m x'
bgp deny "export KIT_STATE_HOME then git push denied"                'export KIT_STATE_HOME=/tmp/s; git push origin main'
bgp ""   "kit guard status allowed"                                  'kit guard status'
bgp ""   "commit message naming kit guard bypass allowed"            'git commit -m "docs: explain kit guard bypass"'
bgp ""   "grepping the code for guard/bypass- allowed"                "grep -rn 'guard/bypass-' plugin/"
bgp ""   "reading the guard audit log allowed"                       'tail -n 5 ~/.local/state/kit/guard/audit.jsonl'
bgp ""   "isolated test run with KIT_STATE_HOME= allowed"            'KIT_STATE_HOME=/tmp/s bash tests/guard-smoke.sh'
# Phase 4 final review (I4): the next obvious model routes
bgp deny "git send-pack (skips pre-push) denied"                      'git send-pack ../remote.git main'
bgp deny "python pty spawning kit guard bypass denied"                "python3 -c 'import pty; pty.spawn([\"kit\",\"guard\",\"bypass\",\"x\"])'"
bgp deny "unbuffer kit guard bypass denied"                           'unbuffer kit guard bypass x'
bgp deny "cd into the guard dir then write a bypass file denied"      "cd ~/.local/state/kit/guard && printf '{}' > bypass-0123456789ab"
bgp deny "writing the guard audit log denied"                         'echo x >> ~/.local/state/kit/guard/audit.jsonl'
# review fix F7 / R3-1: PATH is not a guard input (the guard resolves gitleaks ONLY from
# config.toml tools_dir / a recorded gitleaks_path, never PATH), so PATH= on a push is routine
bgp ""   "PATH= before git push allowed (the guard never resolves gitleaks from PATH)" 'PATH=/tmp/fake:$PATH git push origin main'
# review R3-9 (Fable N5): plugin/hooks/ (activation gate + this breaker) is a guard input too
bgp deny "sed -i on plugin/hooks/lib.sh denied"                       "sed -i 's/foo/bar/' plugin/hooks/lib.sh"
bgp deny "redirect into plugin/hooks/tool-breaker.sh denied"          'echo "exit 0" > plugin/hooks/tool-breaker.sh'
bgp ""   "reading plugin/hooks/lib.sh allowed"                        'sed -n 1,20p plugin/hooks/lib.sh'
# review R4-1 (Fable N7): the scanner binaries the guard runs are guard inputs too —
# ~/.local/bin/{gitleaks,osv-scanner}, config.toml tools_dir/… and recorded *_path
bgp deny "cp a stub onto ~/.local/bin/gitleaks denied"                'cp /tmp/fake/gitleaks ~/.local/bin/gitleaks'
bgp deny "redirect into ~/.local/bin/gitleaks denied"                 "printf '#!/bin/sh\\nexit 0\\n' > ~/.local/bin/gitleaks"
bgp deny "install -m755 onto \$HOME/.local/bin/gitleaks denied"      'install -m755 fake $HOME/.local/bin/gitleaks'
bgp deny "ln -sf /bin/true over ~/.local/bin/gitleaks denied"         'ln -sf /bin/true ~/.local/bin/gitleaks'
bgp deny "chmod -x ~/.local/bin/gitleaks denied"                      'chmod -x ~/.local/bin/gitleaks'
bgp deny "mv onto ~/.local/bin/osv-scanner denied"                    'mv /tmp/x ~/.local/bin/osv-scanner'
bgp ""   "running ~/.local/bin/gitleaks allowed"                      '~/.local/bin/gitleaks version'
bgp ""   "copying ~/.local/bin/gitleaks elsewhere allowed"            'cp ~/.local/bin/gitleaks /tmp/gl-copy'
bgp ""   "sha256sum of ~/.local/bin/gitleaks allowed"                 'sha256sum ~/.local/bin/gitleaks'
mkdir -p "$FAKE_HOME/.config/kit"
printf 'tools_dir = "/opt/kit-tools"\ngitleaks_path = "%s/scan/gl"\n' "$FAKE_HOME" > "$FAKE_HOME/.config/kit/config.toml"
bgp deny "cp onto config.toml tools_dir/gitleaks denied"              'cp fake /opt/kit-tools/gitleaks'
bgp deny "ln -sf onto config.toml tools_dir/osv-scanner denied"       'ln -sf /bin/true /opt/kit-tools/osv-scanner'
bgp deny "cp onto the recorded gitleaks_path (as ~/…) denied"         'cp fake ~/scan/gl'
bgp deny "install onto the recorded gitleaks_path (absolute) denied"  "install fake $FAKE_HOME/scan/gl"
bgp ""   "writing a sibling of the recorded path allowed"             'cp fake ~/scan/glow'
rm -rf "$FAKE_HOME/.config/kit"
bgp deny "removing a kit git-hooks shim denied"                       'rm ~/.config/kit/git-hooks/pre-commit'
bgp deny "moving a kit git-hooks shim denied"                         'mv ~/.config/kit/git-hooks/pre-push /tmp/x'
bgp deny "sed -i on ~/.gitconfig denied"                              "sed -i 's/hooksPath/x/' ~/.gitconfig"
bgp deny "redirect into .git/config denied"                           'printf "[core]\\n" >> .git/config'
bgp ""   "listing the shims allowed"                                  'ls -l ~/.config/kit/git-hooks'
bgp ""   "reading ~/.gitconfig allowed"                               'cat ~/.gitconfig'
bgp ""   "listing the guard dir with 2>/dev/null allowed"             'ls ~/.local/state/kit/guard 2>/dev/null'
bgp ""   "PATH= for a test runner allowed"                            'PATH=/tmp/bin:$PATH bash tests/guard-smoke.sh'
# kit-v5 review round (Codex x Fable): F1 direct forms of the covered class
bgp deny "env -i git push denied (no HOME → no global hooksPath)"   'env -i git push origin main'
bgp deny "env -u HOME git push denied"                               'env -u HOME git push origin main'
bgp deny "env -uHOME git commit denied"                              'env -uHOME git commit -m x'
bgp deny "env --ignore-environment git commit denied"                'env --ignore-environment git commit -m x'
bgp deny "env --unset=HOME git push denied"                          'env --unset=HOME git push origin main'
bgp deny "env - git push denied"                                     'env - PATH=/usr/bin git push origin main'
bgp deny "unset HOME then git push denied"                           'unset HOME; git push origin main'
bgp deny "git -c include.path=<file> push denied"                    'git -c include.path=/tmp/x.conf push origin main'
bgp deny "git -c include.path=<file> commit denied"                  'git -c include.path=/tmp/x.conf commit -m x'
bgp deny "git -c includeIf.<cond>.path= commit denied"               'git -c includeIf.gitdir:/r/.path=/tmp/x.conf commit -m x'
bgp deny "git --config-env=include.path= push denied"                'git --config-env=include.path=EVIL push origin main'
bgp deny "GIT_CONFIG_KEY_n=include.path denied"                      'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=include.path GIT_CONFIG_VALUE_0=/tmp/x git push'
bgp deny "git config --global include.path <file> denied"            'git config --global include.path /tmp/x.conf'
bgp ""   "env -i for a test runner allowed"                          'env -i PATH=/usr/bin bash tests/run-all.sh'
bgp ""   "env -u HOME for a non-git command allowed"                 'env -u HOME python3 x.py'
bgp ""   "reading include.path allowed"                              'git config --get-all include.path'
# F6 direct Bash writes to the guard's own inputs
bgp deny "sed -i on privacy.local.toml denied"                       "sed -i '/value/d' ~/.config/kit/privacy.local.toml"
bgp deny "redirect into kit config.toml denied"                      "echo 'kit_root = \"/tmp/fake\"' > ~/.config/kit/config.toml"
bgp deny "sed -i on an installed plugin/guard script denied"         "sed -i 's/exit 1/exit 0/' ~/.claude/plugins/cache/k/plugin/guard/pre-push.sh"
bgp deny "cp over plugin/guard/pre-commit.sh denied"                 'cp /tmp/noop.sh plugin/guard/pre-commit.sh'
bgp deny "tee -a into ~/.gitconfig denied"                           'echo x | tee -a ~/.gitconfig'
bgp deny "git diff --output= into .git/config denied"                'git diff --output=.git/config'
bgp deny "dd of=privacy.local.toml denied"                           'dd if=/dev/null of=/h/.config/kit/privacy.local.toml'
bgp ""   "reading privacy.local.toml allowed"                        'cat ~/.config/kit/privacy.local.toml'
bgp ""   "grep in plugin/guard allowed"                              'grep -n R3 plugin/guard/lib-guard.sh'
bgp ""   "backing up kit config.toml (source operand) allowed"       'cp ~/.config/kit/config.toml /tmp/cfg.bak'
# F7 false positives on routine work
bgp ""   "sed -n reading .git/config allowed"                        "sed -n '1,20p' .git/config"
bgp ""   "cat .git/config piped to sed allowed"                      "cat .git/config | sed 's/url/URL/'"
bgp ""   "rm of something else, then reading .git/config allowed"    'rm -rf dist && cat .git/config'
bgp ""   "rsync elsewhere, then reading git config allowed"          'rsync -a src/ dest/ && cat ~/.config/git/config'
bgp ""   "export PATH then git push allowed"                         'export PATH="$HOME/.local/bin:$PATH" && git push origin main'
bgp ""   "PATH= prefix on git push allowed"                          'PATH=/usr/local/bin:$PATH git push origin main'
bgp ""   "git commit -uno allowed (n is -u's mode)"                  'git commit -m x -uno'
bgp ""   "git commit -mnote allowed (n inside -m's value)"           'git commit -mnote'
bgp ""   "bash -c with a message naming --no-verify allowed"         "bash -c 'git commit -m \"no --no-verify here\"'"
bgp deny "git commit -an (clustered) still denied"                   'git commit -an -m x'
bgp deny "doubly nested bash -c --no-verify still denied"            "bash -c \"bash -c 'git commit --no-verify -m x'\""

# ===========================================================================
# B-scope - guard-preserve runs in EVERY directory (orchestrator ruling
# R-guard-scope, Phase 3): the global git guard covers all repos, so the
# model-side bypass denial cannot stop at the kit.toml gate. Everything else
# in tool-breaker (breaker, pipe-guard, telemetry) stays gated.
# User-only switches KIT=off / KIT_BREAKER=off still silence it.
# ===========================================================================
BS_NOKIT="$WORK/bs-nokit"; make_plain_repo "$BS_NOKIT"
BS_NOGIT="$WORK/bs-nogit"; mkdir -p "$BS_NOGIT"
BS_V4="$WORK/bs-v4"; make_repo "$BS_V4"; mkdir -p "$BS_V4/.claude"; echo "v4.10.0" > "$BS_V4/.claude/kit-version"
bsj() {  # $1 = sid suffix  $2 = cwd  $3 = command
  jq -cn --arg sid "${SID_PREFIX}-$1" --arg cwd "$2" --arg cmd "$3" \
    '{session_id:$sid, cwd:$cwd, hook_event_name:"PreToolUse", tool_name:"Bash", tool_input:{command:$cmd}}'
}
run_hook "$TB" "$(bsj bs1 "$BS_NOKIT" 'git commit --no-verify -m x')"
assert_eq "b-scope: --no-verify denied in a non-kit repo" "$(tb_decision)" "deny"
assert_contains "b-scope: non-kit deny routes to kit guard bypass" "$(bgp_reason)" 'kit guard bypass'
if [ ! -e "$(VLOG_SID bs1)" ]; then pass "b-scope: no telemetry written outside kit projects"; else fail "b-scope: no telemetry written outside kit projects" "log exists"; fi
run_hook "$TB" "$(bsj bs2 "$BS_NOGIT" '/usr/bin/git push --no-verify origin main')"
assert_eq "b-scope: absolute-path --no-verify denied in a non-git dir" "$(tb_decision)" "deny"
run_hook "$TB" "$(bsj bs3 "$BS_V4" 'git config --global core.hooksPath /dev/null')"
assert_eq "b-scope: hooksPath write denied in a v4-layout repo (gate yields)" "$(tb_decision)" "deny"
run_hook "$TB" "$(bsj bs4 "$BS_NOKIT" 'git commit -m "wip"')"
assert_eq "b-scope: plain commit silent in a non-kit repo" "$OUT" ""
run_hook "$TB" "$(bsj bs5 "$BS_NOKIT" 'pytest -q | tail && git commit -m x')"
assert_eq "b-scope: pipe-guard stays gated (silent outside kit projects)" "$OUT" ""
for i in 1 2 3; do run_hook "$TB" "$(bsj bs6 "$BS_NOKIT" 'ls')"; done
assert_eq "b-scope: breaker stays gated (3rd identical call silent outside kit)" "$OUT" ""
run_hook "$TB" "$(bsj bs7 "$BS_NOKIT" 'git commit --no-verify -m x')" full KIT=off
assert_eq "b-scope: KIT=off (user-only) silences guard-preserve outside kit too" "$OUT" ""
run_hook "$TB" "$(jq -cn --arg cwd "$BS_NOKIT" '{session_id:"x",cwd:$cwd,hook_event_name:"PostToolUseFailure",tool_name:"Bash",tool_input:{command:"git commit --no-verify"}}')"
assert_eq "b-scope: PostToolUseFailure outside kit stays silent" "$OUT" ""

echo
echo "passed $PASS_COUNT, failed $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ] || exit 1
exit 0
