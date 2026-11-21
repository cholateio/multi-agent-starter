#!/usr/bin/env bash
# tests/verify-gate-smoke.sh - behavioral tests for plugin/hooks/verify-gate.sh (kit 5.2, spec M2.5-M2.8, M2.12-M2.13)
# Same style as hooks-smoke.sh: bash-only, PASS/FAIL per assertion, exit 1 on any failure.
set -uo pipefail

KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOKS="$KIT_ROOT/plugin/hooks"
VG="$HOOKS/verify-gate.sh"; VF="$HOOKS/verify-final-review.sh"; SS="$HOOKS/session-start.sh"; CT="$HOOKS/classify-task.sh"
FIX="$KIT_ROOT/tests/fixtures/verify-toml"
for t in jq git python3; do command -v "$t" >/dev/null 2>&1 || { echo "SKIP verify-gate-smoke: $t not installed"; exit 0; }; done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/kit-vg-smoke.XXXXXX")"
SID_PREFIX="vgsmoke-$$"
cleanup() { rm -rf "$WORK" /tmp/claude-*-"${SID_PREFIX}"-* 2>/dev/null; }
unset KIT_STATE_HOME KIT_CONFIG_HOME KIT_CACHE_HOME KIT_DATA_HOME KIT_SESSION_ID KIT_PROFILE KIT_VERIFY_GATE KIT_CLI \
      KIT_VERIFY_PROBE_TIMEOUT XDG_CONFIG_HOME CLAUDE_CONFIG_DIR CLAUDE_ENV_FILE CLAUDE_PROJECT_DIR \
      GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS GIT_CONFIG_GLOBAL
trap cleanup EXIT
GIT_ID_CFG="$WORK/gitconfig"; printf '[user]\n\tname = VG Smoke\n\temail = vg@example.test\n' > "$GIT_ID_CFG"
FAKE_HOME="$WORK/home"; STATE="$WORK/state"; mkdir -p "$FAKE_HOME" "$STATE"
LOG="$STATE/verify/log.jsonl"

PASS_COUNT=0; FAIL_COUNT=0
pass() { PASS_COUNT=$((PASS_COUNT + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); printf 'FAIL %s (%s)\n' "$1" "$2"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "got [$(printf '%s' "$2" | head -c 300)] want [$3]"; fi; }
has() { if grep -qF -- "$3" <<< "$2"; then pass "$1"; else fail "$1" "missing [$3] in: ${2:0:300}"; fi; }
lacks() { if grep -qF -- "$3" <<< "$2"; then fail "$1" "unexpected [$3]"; else pass "$1"; fi; }

genv() { env GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$GIT_ID_CFG" HOME="$FAKE_HOME" "$@"; }
gitr() { local r="$1"; shift; genv git -C "$r" "$@"; }
# hook <script> <json> [ENV=..]: run a hook hermetically -> OUT, CODE
hook() {
  local h="$1" json="$2"; shift 2
  OUT="$(printf '%s' "$json" | genv env KIT=on KIT_REVIEW_GATE=on KIT_PROFILE=full KIT_CONFIG_HOME="$WORK/nocfg" \
        KIT_STATE_HOME="$STATE" CLAUDE_PROJECT_DIR= CLAUDE_PLUGIN_ROOT="$KIT_ROOT/plugin" "$@" bash "$h" 2>"$WORK/stderr")"
  CODE=$?
}
kitv() { local r="$1"; shift; (cd "$r" && genv env KIT_STATE_HOME="$STATE" python3 "$KIT_ROOT/bin/kit" verify "$@" 2>&1); }
dec() { printf '%s' "$OUT" | jq -r '.decision // ""' 2>/dev/null; }
reason() { printf '%s' "$OUT" | jq -r '.reason // ""' 2>/dev/null; }
py_lines() { local i; for ((i=1; i<=$1; i++)); do echo "print('line $i')"; done; }
logn() { [ -f "$LOG" ] && grep -c "\"session\":\"$SID\"" "$LOG" || echo 0; }
lastlog() { grep "\"session\":\"$SID\"" "$LOG" 2>/dev/null | tail -n 1; }

# setup <suffix> <kit.toml body after "kit = 5">: repo R, session SID, baseline + turn-start snapshot taken
setup() {
  R="$WORK/r-$1"; SID="${SID_PREFIX}-$1"; mkdir -p "$R"
  printf 'kit = 5\nvisibility = "private"\nprotected = [\n]\n%s' "$2" > "$R/kit.toml"; echo "# r" > "$R/README.md"
  gitr "$R" init -q -b main; gitr "$R" add -A; gitr "$R" commit -q -m init
  STOPF="{\"session_id\":\"${SID}\",\"cwd\":\"${R}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":false}"
  STOPT="{\"session_id\":\"${SID}\",\"cwd\":\"${R}\",\"hook_event_name\":\"Stop\",\"stop_hook_active\":true}"
  PROMPT="{\"session_id\":\"${SID}\",\"cwd\":\"${R}\",\"prompt\":\"hello\"}"
  hook "$SS" "{\"session_id\":\"${SID}\",\"cwd\":\"${R}\",\"source\":\"startup\"}"; SSOUT="$OUT"
  hook "$CT" "$PROMPT"
  NOTE="/tmp/claude-kit-verify-note-${SID}"
}
FASTOK='[verify.fast]
ok = "true"
'

# --- vg1: nothing declared / off / not a kit project -> silent, no record -----------------------------------
setup none ""; py_lines 200 > "$R/app.py"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
eq "vg1: no [verify] -> silent" "$OUT" ""; eq "vg1: ...no record" "$(logn)" "0"
setup empty '[verify]
'; py_lines 200 > "$R/app.py"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
eq "vg1: empty [verify] in enforce -> no block" "$OUT" ""; eq "vg1: ...no missing-state record" "$(logn)" "0"
setup slowonly '[verify.slow]
e2e = "true"
'; py_lines 200 > "$R/app.py"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
eq "vg1: slow-only in enforce -> no block" "$OUT" ""; eq "vg1: ...no missing-state record" "$(logn)" "0"
setup off "$FASTOK"; py_lines 200 > "$R/app.py"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=off
eq "vg1: mode off -> silent" "$OUT" ""; eq "vg1: ...no record" "$(logn)" "0"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce KIT=off
eq "vg1: KIT=off -> silent" "$OUT" ""
NK="$WORK/nokit"; mkdir -p "$NK"; gitr "$NK" init -q -b main; py_lines 200 > "$NK/app.py"
hook "$VG" "{\"session_id\":\"${SID_PREFIX}-nk\",\"cwd\":\"${NK}\",\"stop_hook_active\":false}" KIT_VERIFY_GATE=enforce
eq "vg1: no kit.toml -> silent" "$OUT" ""

# --- vg2: observe (the default) records, reminds once, never blocks ------------------------------------------
setup obs "$FASTOK"; py_lines 200 > "$R/app.py"
hook "$VG" "$STOPF"
eq "vg2: observe never blocks" "$OUT" ""
has "vg2: record says missing, over the small threshold" "$(lastlog)" '"state":"missing","mode":"observe","small":false'
has "vg2: reminder flag written" "$(cat "$NOTE" 2>/dev/null)" "KIT_VERIFY: the last turn ended with"
hook "$CT" "$PROMPT"
has "vg2: next prompt carries the reminder" "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext')" "Run: kit verify"
has "vg2: ...in ONE JSON document with the digest" "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext')" "KIT_JUDGMENT"
[ ! -e "$NOTE" ] && pass "vg2: reminder consumed" || fail "vg2: reminder consumed" "still there"
hook "$CT" "$PROMPT"
lacks "vg2: ...and not repeated" "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext')" "KIT_VERIFY"
py_lines 5 >> "$R/app.py"; kitv "$R" >/dev/null
hook "$VG" "$STOPF"
has "vg2: green after kit verify" "$(lastlog)" '"state":"green"'
[ ! -e "$NOTE" ] && pass "vg2: green leaves no reminder" || fail "vg2: green leaves no reminder" "flag present"

# --- vg3: enforce blocks once per tree state; exact tree equality ----------------------------------------------
setup enf "$FASTOK"; py_lines 200 > "$R/app.py"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
eq "vg3: missing in enforce blocks" "$(dec)" "block"; has "vg3: ...and names the command" "$(reason)" "Run: kit verify"
hook "$VG" "$STOPT" KIT_VERIFY_GATE=enforce
eq "vg3: the stop after our own block passes" "$OUT" ""
kitv "$R" >/dev/null
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
eq "vg3: green passes" "$OUT" ""
mkdir -p "$R/docs"; echo "guide" > "$R/docs/guide.md"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
eq "vg3: a docs-only change after green is stale -> blocks (no whitelist)" "$(dec)" "block"
has "vg3: ...recorded as stale" "$(lastlog)" '"state":"stale"'
kitv "$R" >/dev/null; py_lines 3 >> "$R/app.py"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
eq "vg3: a code change after green is stale -> blocks" "$(dec)" "block"

# --- vg4: red / dirty; a green slow lane never covers a red fast lane ------------------------------------------
setup red '[verify.fast]
bad = "false"
[verify.slow]
e2e = "true"
'; py_lines 200 > "$R/app.py"
kitv "$R" >/dev/null; kitv "$R" --slow >/dev/null
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
eq "vg4: fast red + slow green still blocks" "$(dec)" "block"
has "vg4: ...message says NOT green and allows a needs_human stop" "$(reason)" "NOT green (red)"
has "vg4: ...needs_human" "$(reason)" "needs_human"
setup slowstamp '[verify.fast]
ok = "true"
[verify.slow]
e2e = "true"
'; py_lines 200 > "$R/app.py"; kitv "$R" --slow >/dev/null
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
eq "vg4: only a slow stamp -> fast is missing -> blocks" "$(dec)" "block"
has "vg4: ...recorded as missing" "$(lastlog)" '"state":"missing"'

# --- vg-small: batches under the review gate's small threshold are recorded, never nagged ---------------------
setup small "$FASTOK"; py_lines 20 > "$R/tweak.py"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
eq "vg-small: enforce does not block a small batch" "$OUT" ""
has "vg-small: ...but records it honestly (missing, small)" "$(lastlog)" '"state":"missing","mode":"enforce","small":true'
[ ! -e "$NOTE" ] && pass "vg-small: no reminder flag either" || fail "vg-small: no reminder flag either" "flag present"
hook "$VG" "$STOPF"
[ ! -e "$NOTE" ] && pass "vg-small: observe leaves no reminder for a small batch" || fail "vg-small: observe small" "flag present"
py_lines 200 >> "$R/tweak.py"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
eq "vg-small: crossing the threshold blocks" "$(dec)" "block"
setup smallsens "$FASTOK"; printf 'kit = 5\nvisibility = "private"\nprotected = [\n]\n%s# touched\n' "$FASTOK" > "$R/kit.toml"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
eq "vg-small: a sensitive path (kit.toml) is never 'small'" "$(dec)" "block"

# --- vg-turn / vg-nohash / vg-probe: quiet or fail-open paths ---------------------------------------------------
setup turn "$FASTOK"; py_lines 200 > "$R/app.py"; hook "$CT" "$PROMPT"; N0="$(logn)"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
eq "vg-turn: a turn that left the tree untouched passes" "$OUT" ""; eq "vg-turn: ...without a record" "$(logn)" "$N0"
setup nohash "$FASTOK"; py_lines 200 > "$R/app.py"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce TMPDIR=/nonexistent-kit-vg
eq "vg-nohash: no tree hash -> passes" "$OUT" ""; has "vg-nohash: ...recorded unmeasurable" "$(lastlog)" '"state":"unmeasurable"'
setup nocli "$FASTOK"; py_lines 200 > "$R/app.py"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce KIT_CLI=/nonexistent/kit
eq "vg-probe: no CLI -> passes" "$OUT" ""; has "vg-probe: ...recorded probe-failed" "$(lastlog)" '"state":"probe-failed"'
printf '#!/usr/bin/env python3\nimport time\ntime.sleep(8)\n' > "$WORK/slowkit"
T0=$(date +%s); hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce KIT_CLI="$WORK/slowkit" KIT_VERIFY_PROBE_TIMEOUT=1; T1=$(date +%s)
eq "vg-slow: a hung probe -> passes" "$OUT" ""; has "vg-slow: ...recorded probe-failed" "$(lastlog)" '"state":"probe-failed"'
[ $((T1 - T0)) -le 4 ] && pass "vg-slow: ...within the probe timeout ($((T1 - T0))s)" || fail "vg-slow: within the timeout" "$((T1 - T0))s"
printf '#!/usr/bin/env python3\nprint("not json")\n' > "$WORK/badkit"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce KIT_CLI="$WORK/badkit"
eq "vg-probe: garbage probe output -> passes" "$OUT" ""; has "vg-probe: ...recorded probe-failed" "$(lastlog)" '"state":"probe-failed"'

# --- vg-enc: every TOML encoding of the fast lane is seen by the gate; invalid config is not "undeclared" ------
for f in inline-table dotted-keys quoted-header escaped-key; do
  setup "enc-$f" ""; cp "$FIX/$f.toml" "$R/kit.toml"; gitr "$R" add -A; gitr "$R" commit -q -m cfg
  rm -f "/tmp/claude-kit-baseline-${SID}"; hook "$SS" "{\"session_id\":\"${SID}\",\"cwd\":\"${R}\"}"; hook "$CT" "$PROMPT"
  py_lines 200 > "$R/app.py"
  hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
  eq "vg-enc: $f fast lane -> enforce blocks (not silent)" "$(dec)" "block"
done
for f in bad-syntax bad-name bad-type; do
  setup "inv-$f" ""; py_lines 200 > "$R/app.py"; cp "$FIX/$f.toml" "$R/kit.toml"
  hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
  eq "vg-enc: invalid config ($f) -> enforce blocks" "$(dec)" "block"; has "vg-enc: ...points at kit doctor" "$(reason)" "kit doctor"
  hook "$VG" "$STOPF"
  has "vg-enc: invalid config ($f) -> observe records invalid" "$(lastlog)" '"state":"invalid","mode":"observe"'
done

# --- vg-ctx: session-start announces the declared checks and the gate mode ---------------------------------------
setup ctx '[verify.fast]
a = "true"
b = "true"
[verify.slow]
e2e = "true"
'
has "vg-ctx: KIT_CONTEXT shows counts and mode" "$(printf '%s' "$SSOUT" | jq -r '.hookSpecificOutput.additionalContext')" "Verify: fast=2 slow=1 checks in kit.toml [verify]; run: kit verify (fast) / kit verify --all; gate=observe"
hook "$SS" "{\"session_id\":\"${SID}\",\"cwd\":\"${R}\"}" KIT_CLI=/nonexistent/kit
has "vg-ctx: ...and says when the CLI is missing" "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext')" "kit CLI not found"

# --- vg-card: past the small threshold a turn must end with a 驗收卡 (judged on the final message) -------------
stopm() {  # $1 = final assistant message -> a plain Stop input carrying it
  jq -cn --arg s "$SID" --arg c "$R" --arg m "$1" '{session_id:$s,cwd:$c,hook_event_name:"Stop",stop_hook_active:false,last_assistant_message:$m}'
}
CARDMSG="$(printf 'Done.\n\n## 驗收卡\n### 驗收條件\n- AC1 ok\n### 我的假設\n無\n### 結構性變更\n無\n### 未完成項目\n無\n')"
setup card "$FASTOK"; py_lines 200 > "$R/app.py"; kitv "$R" >/dev/null
hook "$VG" "$(stopm 'All done, everything works.')" KIT_VERIFY_GATE=enforce
eq "vg-card: green checks but no card, over the threshold -> blocks" "$(dec)" "block"
has "vg-card: ...and asks for the card" "$(reason)" "did not end with a 驗收卡"
lacks "vg-card: ...without claiming the checks are missing" "$(reason)" "have not been run"
has "vg-card: ...recorded with card=false" "$(lastlog)" '"state":"green","mode":"enforce","small":false,"card":false'
hook "$VG" "$(stopm "$CARDMSG")" KIT_VERIFY_GATE=enforce
eq "vg-card: green checks and a card -> passes" "$OUT" ""
has "vg-card: ...recorded with card=true" "$(lastlog)" '"card":true'
# built from a file: a 300 KB --arg would exceed the argv limit, jq would fail, and the
# hook would see EMPTY input and pass for the wrong reason (this test did, once)
{ printf '%s\n' "$CARDMSG"; for i in $(seq 1 12000); do echo "line $i of tool output"; done; } > "$WORK/longmsg.txt"
LONGIN="$(jq -cn --arg s "$SID" --arg c "$R" --rawfile m "$WORK/longmsg.txt" '{session_id:$s,cwd:$c,hook_event_name:"Stop",stop_hook_active:false,last_assistant_message:$m}')"
[ "${#LONGIN}" -gt 250000 ] && pass "vg-card setup: the long Stop input was really built (${#LONGIN} chars)" || fail "vg-card setup: long input" "${#LONGIN} chars"
N0="$(logn)"
hook "$VG" "$LONGIN" KIT_VERIFY_GATE=enforce
eq "vg-card: a valid card followed by ~300 KB of output still counts (no pipe truncation)" "$OUT" ""
eq "vg-card: ...and the gate really judged it" "$(( $(logn) - N0 ))" "1"
has "vg-card: ...as carrying a card" "$(lastlog)" '"card":true'
hook "$VG" "$(stopm '驗收卡 mentioned in a sentence, not as a heading')" KIT_VERIFY_GATE=enforce
eq "vg-card: the word without a heading is not a card" "$(dec)" "block"
hook "$VG" "$(stopm "$CARDMSG")" KIT_VERIFY_GATE=enforce
py_lines 3 >> "$R/app.py"
hook "$VG" "$(stopm 'Tweaked it.')" KIT_VERIFY_GATE=enforce
has "vg-card: stale checks and no card -> one block naming both" "$(reason)" "Run: kit verify; and this batch is past"
kitv "$R" >/dev/null
hook "$VG" "$(stopm 'Tweaked it.')"
eq "vg-card: observe never blocks" "$OUT" ""
has "vg-card: ...but leaves the card reminder" "$(cat "$NOTE" 2>/dev/null)" "did not end with a 驗收卡"
hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce
eq "vg-card: a Stop input without the message field asks for no card" "$OUT" ""
setup cardsmall "$FASTOK"; py_lines 20 > "$R/tweak.py"; kitv "$R" >/dev/null
hook "$VG" "$(stopm 'Small tweak done.')" KIT_VERIFY_GATE=enforce
eq "vg-card: a small batch needs no card" "$OUT" ""
has "vg-card: ...recorded as small, card not required" "$(lastlog)" '"small":true,"card":true'

# --- vg-pair (I4): review gate + verify gate on one unchanged tree -> one block each, then silence -------------
setup pair "$FASTOK"; py_lines 200 > "$R/app.py"
hook "$VF" "$STOPF"; A="$(dec)"; hook "$VG" "$STOPF" KIT_VERIFY_GATE=enforce; B="$(dec)"
eq "vg-pair: both gates block the same plain stop" "$A/$B" "block/block"
N=0; for i in 1 2 3 4 5 6 7 8 9; do
  hook "$VF" "$STOPT"; [ -n "$OUT" ] && N=$((N + 1)); hook "$VG" "$STOPT" KIT_VERIFY_GATE=enforce; [ -n "$OUT" ] && N=$((N + 1)); done
eq "vg-pair: 9 further flagged stops through both gates -> 0 blocks" "$N" "0"

echo
echo "passed $PASS_COUNT, failed $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ] || exit 1
