#!/usr/bin/env bash
# tests/review-brief-smoke.sh - plugin/skills/review/codex-brief-review.sh (kit 5.2, spec M3.3)
# The brief must reach the reviewer byte-for-byte and nothing in it may be executed.
set -uo pipefail

KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
H="$KIT_ROOT/plugin/skills/review/codex-brief-review.sh"
for t in jq git python3 node; do command -v "$t" >/dev/null 2>&1 || { echo "SKIP review-brief-smoke: $t not installed"; exit 0; }; done

W="$(mktemp -d "${TMPDIR:-/tmp}/kit-rb-smoke.XXXXXX")"
SID="rbsmoke-$$"
trap 'rm -rf "$W" /tmp/claude-kit-baseline-'"$SID"'*' EXIT
unset KIT_SESSION_ID KIT_CLI KIT_CODEX_COMPANION KIT_STATE_HOME KIT_CONFIG_HOME GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
GIT_ID_CFG="$W/gitconfig"; printf '[user]\n\tname = RB Smoke\n\temail = rb@example.test\n' > "$GIT_ID_CFG"
mkdir -p "$W/home" "$W/state"

PASS_COUNT=0; FAIL_COUNT=0
pass() { PASS_COUNT=$((PASS_COUNT + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); printf 'FAIL %s (%s)\n' "$1" "$2"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "got [$(printf '%s' "$2" | head -c 200)] want [$3]"; fi; }
# here-string, not a pipe: with pipefail, grep -q quitting early on a large input kills printf (SIGPIPE) and reads as a miss
has() { if grep -qF -- "$3" <<< "$2"; then pass "$1"; else fail "$1" "missing [$3]"; fi; }

genv() { env GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$GIT_ID_CFG" HOME="$W/home" KIT_STATE_HOME="$W/state" KIT_CONFIG_HOME="$W/nocfg" "$@"; }
gitr() { genv git -C "$R" "$@"; }

# stub companion: records its argv as JSON instead of calling codex
cat > "$W/stub.mjs" <<'EOF'
import fs from "node:fs";
fs.writeFileSync(process.env.STUB_OUT, JSON.stringify(process.argv.slice(2)));
EOF
run() {  # args... -> OUT, CODE ; argv recorded in $W/argv.json
  rm -f "$W/argv.json"
  OUT="$(cd "$R" && genv env STUB_OUT="$W/argv.json" KIT_CODEX_COMPANION="$W/stub.mjs" bash "$H" "$@" 2>&1)"; CODE=$?
}

R="$W/repo"; mkdir -p "$R/src"; cd "$R" || exit 1
printf 'kit = 5\nvisibility = "private"\nprotected = [\n]\n' > kit.toml
printf '# Review rubric\n\n- Important: never add a nav group without asking.\n- Nit: naming.\n' > REVIEW.md
printf '.claude/\n' > .gitignore
gitr init -q -b main; gitr add -A; gitr commit -q -m init
BASE_HEAD="$(gitr rev-parse HEAD)"; BASE_TREE="$(gitr rev-parse 'HEAD^{tree}')"

# --- rb1: hostile brief content arrives literally; nothing runs ------------------------------------------------
mkdir -p "$R/.claude"; B="$R/.claude/kit-review-brief.md"
cat > "$B" <<'EOF'
Request: 把 "成員" 加進側邊欄, same level as `Alpha` — don't add groups
Spec: none
Acceptance criteria:
- AC1 `npm test` passes; $(touch canary-dollar) and `touch canary-backtick` must stay text
--wait --base main  (a line that starts with dashes)
Notes: 100% of "quotes" & 'singles' \ backslash $HOME ${PATH}
EOF
printf 'export const New = () => <section><h3>New</h3></section>;\n' > "$R/src/New.tsx"
run "$B"
eq "rb1: exit 0 through the stub" "$CODE" "0"
eq "rb1: companion called as adversarial-review --wait <one text>" "$(jq -r '.[0] + " " + .[1] + " " + (length|tostring)' "$W/argv.json" 2>/dev/null)" "adversarial-review --wait 3"
TEXT="$(jq -r '.[2]' "$W/argv.json" 2>/dev/null)"
eq "rb1: text starts with the fixed header (never a dash)" "$(printf '%s' "$TEXT" | head -n 1 | cut -c1-18)" "REVIEW BRIEF (kit)"
printf '%s' "$TEXT" | tail -n +2 | head -c "$(wc -c < "$B")" | cmp -s - "$B" \
  && pass "rb1: the brief is embedded byte-for-byte" || fail "rb1: the brief is embedded byte-for-byte" "content differs"
[ ! -e "$R/canary-dollar" ] && [ ! -e "$R/canary-backtick" ] && pass "rb1: nothing in the brief was executed" || fail "rb1: nothing executed" "a canary file exists"
has "rb1: kit delta is appended (untracked component)" "$TEXT" "+ src/New.tsx  [source]"
has "rb1: ...with its structure markers" "$TEXT" "src/New.tsx: <h1-6 +1, landmark +1"
has "rb1: no baseline -> says so" "$TEXT" "NO certified baseline for this session"

# --- rb2: a rubric loosened AND committed after the baseline is still shown as a diff --------------------------
printf '%s\n%s\n' "$BASE_HEAD" "$BASE_TREE" > "/tmp/claude-kit-baseline-${SID}"
printf '# Review rubric\n\n- Nit: naming.\n' > REVIEW.md
gitr add REVIEW.md; gitr commit -q -m "tidy rubric"
run --session "$SID" "$B"
TEXT="$(jq -r '.[2]' "$W/argv.json" 2>/dev/null)"
has "rb2: baseline label" "$TEXT" "REVIEW.md, certified baseline -> working tree"
has "rb2: the removed Important line shows as a '-' diff line (HEAD already has the loosened file)" "$TEXT" "-- Important: never add a nav group without asking."
printf '# Review rubric\n\n- Nit: naming.\n- Nit: spacing.\n' > REVIEW.md
run --session "$SID" "$B"
has "rb2: an uncommitted further edit is included too" "$(jq -r '.[2]' "$W/argv.json")" "+- Nit: spacing."

# --- rb4: session id from the environment; no id is said out loud; sizes are budgeted per section in bytes ------
rm -f "$W/argv.json"
OUT="$(cd "$R" && genv env STUB_OUT="$W/argv.json" KIT_CODEX_COMPANION="$W/stub.mjs" KIT_SESSION_ID="$SID" bash "$H" "$B" 2>&1)"
has "rb4: KIT_SESSION_ID alone finds the certified baseline" "$(jq -r '.[2]' "$W/argv.json")" "-- Important: never add a nav group without asking."
run "$B"
has "rb4: without any session id the brief says so" "$(jq -r '.[2]' "$W/argv.json")" "no session id was passed: use --session"
mkdir -p "$R/gen"; for i in $(seq 1 2500); do : > "$R/gen/元件檔案名稱很長的新增檔案-$i.ts"; done
run --session "$SID" "$B"
TEXT="$(jq -r '.[2]' "$W/argv.json" 2>/dev/null)"
eq "rb4: a huge change list still goes out" "$CODE" "0"
NB="$(printf '%s' "$TEXT" | wc -c | tr -d ' ')"
[ "$NB" -le 121000 ] && pass "rb4: ...within the byte budget (${NB} bytes, multibyte names)" || fail "rb4: byte budget" "$NB bytes"
has "rb4: ...the cut is announced" "$TEXT" "change list truncated by codex-brief-review"
has "rb4: ...and the judge diff survived the cut" "$TEXT" "-- Important: never add a nav group without asking."
has "rb4: ...and so did the instructions" "$TEXT" "=== How to use this ==="
printf '%s' "$TEXT" | iconv -f UTF-8 -t UTF-8 >/dev/null 2>&1 && pass "rb4: ...and the text is still valid UTF-8" || fail "rb4: valid UTF-8" "broken sequence"
rm -rf "$R/gen"
{ echo "# Review rubric"; for i in $(seq 1 2000); do echo "- Nit: filler rule number $i to make this diff large"; done; } > REVIEW.md
run --session "$SID" "$B"
eq "rb4: a judge diff too large to send intact -> exit 4" "$CODE" "4"
[ ! -e "$W/argv.json" ] && pass "rb4: ...nothing sent" || fail "rb4: ...nothing sent" "stub ran"
has "rb4: ...and the message says why" "$OUT" "too large to hand over intact"
printf '# Review rubric\n\n- Nit: naming.\n' > REVIEW.md

# --- rb3: --print is the solo path; refusals send nothing ------------------------------------------------------
run --print --session "$SID" "$B"
eq "rb3: --print exits 0" "$CODE" "0"
[ ! -e "$W/argv.json" ] && pass "rb3: --print does not call the companion" || fail "rb3: --print does not call the companion" "stub ran"
has "rb3: --print emits the assembled brief" "$OUT" "=== Computed change list (kit delta"
run "$R/.claude/nope.md"
eq "rb3: missing brief -> exit 2" "$CODE" "2"; [ ! -e "$W/argv.json" ] && pass "rb3: ...nothing sent" || fail "rb3: ...nothing sent" "stub ran"
head -c 70000 /dev/zero | tr '\0' 'x' > "$R/.claude/huge.md"
run "$R/.claude/huge.md"
eq "rb3: oversized brief -> exit 2" "$CODE" "2"; [ ! -e "$W/argv.json" ] && pass "rb3: ...nothing sent" || fail "rb3: ...nothing sent" "stub ran"
run --bogus "$B"
eq "rb3: unknown option -> exit 2" "$CODE" "2"
OUT="$(cd "$R" && genv env KIT_CODEX_COMPANION="$W/absent.mjs" bash "$H" "$B" 2>&1)"; CODE=$?
eq "rb3: companion missing -> exit 3" "$CODE" "3"; has "rb3: ...and says the reviewer is unavailable" "$OUT" "UNAVAILABLE"

echo
echo "passed $PASS_COUNT, failed $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ] || exit 1
