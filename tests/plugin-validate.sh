#!/usr/bin/env bash
# tests/plugin-validate.sh - structural assertions on plugin/ and the marketplace manifest.
set -uo pipefail
KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$KIT_ROOT" || exit 1
PASS_COUNT=0; FAIL_COUNT=0
pass() { PASS_COUNT=$((PASS_COUNT + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); printf 'FAIL %s (%s)\n' "$1" "$2"; }

# (1) claude plugin validate --strict
if command -v claude >/dev/null 2>&1; then
  if claude plugin validate ./plugin --strict >/dev/null 2>&1; then pass "pv1: claude plugin validate --strict"
  else fail "pv1: claude plugin validate --strict" "non-zero exit"; fi
else
  echo "SKIP pv1: claude not on PATH"
fi

# (2) versions equal
V_FILE="$(tr -d '[:space:]' < VERSION)"
V_PLUGIN="$(jq -r '.version' plugin/.claude-plugin/plugin.json)"
V_MKT="$(jq -r '.plugins[0].version' .claude-plugin/marketplace.json)"
if [ "$V_FILE" = "$V_PLUGIN" ] && [ "$V_FILE" = "$V_MKT" ]; then pass "pv2: VERSION == plugin.json == marketplace ($V_FILE)"
else fail "pv2: version triple" "VERSION=$V_FILE plugin=$V_PLUGIN marketplace=$V_MKT"; fi

# (3) marketplace source
SRC="$(jq -r '.plugins[0].source' .claude-plugin/marketplace.json)"
if [ "$SRC" = "./plugin" ]; then pass "pv3: marketplace source is ./plugin"; else fail "pv3: marketplace source" "got [$SRC]"; fi

# (4) every hooks.json command's script exists and is executable
BAD=""
while IFS= read -r cmd; do
  for rel in $(printf '%s' "$cmd" | grep -o '\${CLAUDE_PLUGIN_ROOT}/[^" ]*' | sed 's#\${CLAUDE_PLUGIN_ROOT}/##'); do
    [ -x "plugin/$rel" ] || BAD="$BAD $rel"
  done
done < <(jq -r '.. | objects | select(.type=="command") | .command' plugin/hooks/hooks.json)
if [ -z "$BAD" ]; then pass "pv4: hooks.json commands exist and are executable"; else fail "pv4: hooks.json commands" "missing/not executable:$BAD"; fi

# (5) rules total bytes <= 20480 (main-session payload; the SubagentStart
# digest has its own cap in pv8; any other new rules file counts here)
RB=$(find plugin/rules -maxdepth 1 -name '*.md' ! -name 'subagent-digest.md' -exec cat {} + | wc -c | tr -d ' ')
if [ "$RB" -le 20480 ]; then pass "pv5: rules total ${RB}B <= 20480B"; else fail "pv5: rules total" "${RB}B > 20480B"; fi

# (6) injection segments <= 9500 chars
seg() { local t=0 f n; for f in "$@"; do n=$(wc -m < "plugin/rules/$f.md"); t=$((t + n)); done; echo "$t"; }
CORE=$(seg kit-workflow kit-delegation)
JUDG=$(seg kit-judgment kit-evolution project-manifest)
if [ "$CORE" -le 9500 ]; then pass "pv6: core segment ${CORE} chars <= 9500"; else fail "pv6: core segment" "${CORE} > 9500"; fi
if [ "$JUDG" -le 9500 ]; then pass "pv6: judgment segment ${JUDG} chars <= 9500"; else fail "pv6: judgment segment" "${JUDG} > 9500"; fi

# (8) SubagentStart digest <= 2000 chars (design §4.3 (c))
DG=$(wc -m < plugin/rules/subagent-digest.md 2>/dev/null | tr -d ' ')
if [ -n "$DG" ] && [ "$DG" -gt 0 ] && [ "$DG" -le 2000 ]; then pass "pv8: subagent digest ${DG} chars <= 2000"; else fail "pv8: subagent digest" "${DG:-missing} chars"; fi

# (7) each skill has name: equal to its directory
for d in plugin/skills/*/; do
  n="$(basename "$d")"
  got="$(sed -n '/^---$/,/^---$/p' "$d/SKILL.md" 2>/dev/null | sed -n 's/^name: *//p' | head -1)"
  if [ "$got" = "$n" ]; then pass "pv7: skill $n name matches dir"; else fail "pv7: skill $n" "name=[$got]"; fi
done

# P0-3 (kit 5.2): always-on delivery rules, the lesson Check field, the 驗收卡 in /kit:verify
hasf3() { if grep -qF -- "$3" "$2" 2>/dev/null; then pass "$1"; else fail "$1" "missing [$3] in $2"; fi; }
KW=plugin/rules/kit-workflow.md
for needle in "## 交付紀律" "**Spec 與決策**" "**不擅自新增結構**" "**驗收卡**" "/kit:verify" "kit delta" "needs_human"; do
  hasf3 "P0-3: kit-workflow carries $needle" "$KW" "$needle"; done
hasf3 "P0-3: lessons format has a Check line" plugin/rules/kit-evolution.md "- Check:"
hasf3 "P0-3: subagent digest carries the structure rule" plugin/rules/subagent-digest.md "不擅自新增結構"
VS=plugin/skills/verify/SKILL.md
ORDER="$(grep -n -E '^### (驗收條件|我的假設|結構性變更|未完成項目)$' "$VS" | cut -d: -f2 | tr '\n' '|')"
[ "$ORDER" = "### 驗收條件|### 我的假設|### 結構性變更|### 未完成項目|" ] \
  && pass "P0-3: 驗收卡 has its four sections in order" || fail "P0-3: 驗收卡 sections" "$ORDER"
for needle in "kit verify --all" "kit delta" "KIT_VERIFY green" "kit verify --suggest" "not-checkable"; do
  hasf3 "P0-3: /kit:verify mentions $needle" "$VS" "$needle"; done
hasf3 "P0-3: /kit:ui-conventions tells you to ask before adding structure" plugin/skills/ui-conventions/SKILL.md "結構一律先問"
[ -f plugin/skills/verify/examples/structure.spec.ts ] && pass "P0-3: structure assertion example ships with the skill" || fail "P0-3: structure example" "missing"
hasf3 "P0-3: dispatch implementation template asks for kit delta" plugin/skills/dispatch/SKILL.md "kit delta"
hasf3 "P0-3: judgment R2 points at the 驗收卡" plugin/skills/judgment/SKILL.md "R2.6"

# v5.5: /kit:wrap-up keeps its deletion boundary and the manifest step
WU=plugin/skills/wrap-up/SKILL.md
for needle in "先看內容，全部列在一起問 owner **一次**" "還在保護現有功能的一律留著" "## 4. 更新 \`PROJECT.toml\`" "只改已經不對的事實" "沒有就寫「沒有」"; do
  hasf3 "v5.5: /kit:wrap-up carries $needle" "$WU" "$needle"; done

# P0-4 (kit 5.2): the reviewer gets a brief + rubric, and the brief never rides a command line
hasf() { if grep -qF -- "$3" "$2" 2>/dev/null; then pass "$1"; else fail "$1" "missing [$3] in $2"; fi; }
RS=plugin/skills/review/SKILL.md
for field in "Request:" "Spec:" "Acceptance criteria:" "Notes:"; do hasf "P0-4: review skill brief field $field" "$RS" "$field"; done
hasf "P0-4: review skill uses the helper" "$RS" "codex-brief-review.sh"
hasf "P0-4: review skill forbids inlining the brief" "$RS" "NEVER put the brief's text on a command line"
hasf "P0-4: solo path uses --print" "$RS" "--print"
[ "$(grep -c -F -- '--session "<session id>"' "$RS")" -ge 2 ] && pass "P0-4: both review paths pass the session id to the helper" || fail "P0-4: both review paths pass the session id" "$(grep -c -F -- '--session' "$RS") mention(s)"
RB=plugin/skills/review/REVIEW.md
[ "$(grep -n -E '^[0-9]\. \*\*' "$RB" | sed -n '1p')" = "$(grep -n -F '1. **擅自新增結構**' "$RB")" ] && [ -n "$(grep -n -F '1. **擅自新增結構**' "$RB")" ] \
  && pass "P0-4: rubric Important #1 is unrequested structure" || fail "P0-4: rubric Important #1 is unrequested structure" "$(grep -n -E '^[0-9]\. \*\*' "$RB" | head -2)"
hasf "P0-4: rubric Important #2 is touched judges" "$RB" "2. **改裁判**"
[ "$(grep -n -F '## Important' "$RB" | cut -d: -f1)" -lt "$(grep -n -F '## Nit' "$RB" | cut -d: -f1)" ] \
  && pass "P0-4: rubric lists Important before Nit" || fail "P0-4: rubric order" "Important/Nit"
SR=plugin/agents/solo-reviewer.md
hasf "P0-4: solo-reviewer reads the rubric" "$SR" "skills/review/REVIEW.md"
hasf "P0-4: solo-reviewer hunts unrequested structure" "$SR" "structure nobody asked for"
hasf "P0-4: solo-reviewer hunts touched judges" "$SR" "touched"
[ -f plugin/skills/review/codex-brief-review.sh ] && bash -n plugin/skills/review/codex-brief-review.sh \
  && pass "P0-4: helper exists and parses" || fail "P0-4: helper exists and parses" "missing or syntax error"
hasf "P0-4: gate block message mentions the brief" plugin/hooks/verify-final-review.sh "computed kit delta"

echo
echo "passed $PASS_COUNT, failed $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ] || exit 1
