#!/usr/bin/env bash
# tests/proj-smoke.sh - acceptance tests for bin/proj
# (docs/specs/2026-12-26-project-overview-design.md)
#
# 隔離手法比照 smoke.sh:mktemp fixture、絕不碰 kit repo、PASS/FAIL 計數。
set -uo pipefail

KIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJ="$KIT_ROOT/bin/proj"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/proj-smoke.XXXXXX")"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

PASS_COUNT=0; FAIL_COUNT=0
pass() { PASS_COUNT=$((PASS_COUNT+1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL_COUNT=$((FAIL_COUNT+1)); printf 'FAIL %s (%s)\n' "$1" "$2"; }
assert_eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "got [$2] want [$3]"; fi }
assert_contains() { if printf '%s\n' "$2" | grep -qF -- "$3"; then pass "$1"; else fail "$1" "missing text: [$3]"; fi }
assert_not_contains() { if printf '%s\n' "$2" | grep -qF -- "$3"; then fail "$1" "unexpectedly contains: [$3]"; else pass "$1"; fi }
assert_file_exists() { if [ -e "$2" ]; then pass "$1"; else fail "$1" "missing: $2"; fi }

if [ ! -x "$PROJ" ]; then
  echo "FAIL setup (bin/proj not found/executable at $PROJ)"
  echo "passed 0, failed 1"; exit 1
fi

# --- fixtures ---
ROOT="$WORK/root"
mkdir -p "$ROOT/bare-proj/.git" "$ROOT/.hidden"
mk() { mkdir -p "$ROOT/$1"; cat > "$ROOT/$1/PROJECT.toml"; }

mk good-proj <<'T'
name = "good-proj"
status = "active"
status_note = "單影片可用"
updated = 2020-01-01
todo = ["做批次處理", "補上重試"]

[[paid]]
service = "OpenAI API"
billing = "按用量"
monthly_est = "NT$150/月"
cancel = "拿掉 .env 的 key"
T

mk live-proj <<'T'
name = "live-proj"
status = "done"
status_note = "每小時自動更新"
updated = 2026-01-01
todo = []
T

mk done-proj <<'T'
name = "done-proj"
status = "done"
status_note = "使用中"
T

mk old-proj <<'T'
name = "old-proj"
status = "archived"
T

# 壞資料:每一種都只能影響自己那一列
printf 'name = "broken\n' | mk broken-proj
printf 'name = "\377"\n' | mk badutf-proj
printf 'name = "weird-proj"\nstatus = ["active"]\n' | mk weird-proj
printf 'name = "paused-proj"\nstatus = "paused"\n' | mk paused-proj
printf 'name = "badtodo-proj"\nstatus = "done"\ntodo = "寫成字串了"\n' | mk badtodo-proj
printf 'name = "badpaid-proj"\nstatus = "done"\npaid = "Supabase"\n' | mk badpaid-proj

mk rules-proj <<'T'
name = "rules-proj"
status = "done"
status_note = "做完了;下一步是推廣"
lang = ["Go"]
todo = ["一", "二", "三", "四", "五", "這一條待辦故意寫得非常非常長長長長長長長長長長長長長長長長長長長長長長長長長長長長長長"]

[commands]
run = "retired-command --flag"

[[paid]]
service = "Longname Service"
billing = "訂閱制"
monthly_est = "NT$600/年（user 2026-07-11 確認）"
T

mk xss-proj <<'T'
name = "xss-proj"
status = "active"
status_note = "note with <script>alert(1)</script> & ampersand"
todo = ["<img onerror=x>"]
T

mk today-proj <<'T'
name = "today-proj"
status = "active"
T
mk bot-proj <<'T'
name = "bot-proj"
status = "done"
updated = 2026-01-01
T
mk committerbot-proj <<'T'
name = "committerbot-proj"
status = "done"
updated = 2026-01-01
T

# commit <proj> <date> <author> <committer>
commit() {
  [ -d "$ROOT/$1/.git" ] || git -C "$ROOT/$1" init -q -b main
  GIT_AUTHOR_NAME="$3" GIT_AUTHOR_EMAIL=t@t.test GIT_AUTHOR_DATE="$2T12:00:00Z" \
  GIT_COMMITTER_NAME="$4" GIT_COMMITTER_EMAIL=t@t.test GIT_COMMITTER_DATE="$2T12:00:00Z" \
  git -C "$ROOT/$1" commit -q --allow-empty -m x || fail "setup: commit in $1" "git failed"
}
commit good-proj 2026-01-05 T T
commit live-proj 2026-01-08 T T              # updated + 7 天:還不算過時
commit today-proj 2026-01-09 T T
commit bot-proj 2026-01-02 T T
commit bot-proj 2026-03-01 "github-actions[bot]" "github-actions[bot]"
commit committerbot-proj 2026-01-03 T T
commit committerbot-proj 2026-03-01 T "github-actions[bot]"

# run: $@ = proj args; sets OUT / ERR / CODE
run() {
  OUT="$(env PROJ_ROOT="$ROOT" "$PROJ" "$@" 2>"$WORK/stderr")"; CODE=$?
  ERR="$(cat "$WORK/stderr")"
}
row() { printf '%s\n' "$OUT" | grep -E "^$1 "; }

# --- proj (list) ---
run
assert_eq "list: exit 0" "$CODE" "0"
assert_not_contains "list: no traceback leaks" "$ERR" "Traceback"
assert_contains "list: progress shown" "$(row good-proj)" "單影片可用"
assert_eq "list: todo count shown" "$(row good-proj | awk '{print $(NF-1)}')" "2"
assert_contains "list: bare-proj is 未登記" "$(row bare-proj)" "未登記"
assert_contains "list: broken manifest flagged in table" "$(row broken-proj)" "manifest 損壞"
assert_contains "list: non-UTF-8 manifest flagged in table" "$(row badutf-proj)" "manifest 損壞"
assert_contains "list: parse warning on stderr" "$ERR" "broken-proj/PROJECT.toml 解析失敗"
for p in weird-proj paused-proj badtodo-proj badpaid-proj; do assert_contains "list: $p still listed" "$(row $p)" "$p"; done
assert_not_contains "list: hidden dir excluded" "$OUT" ".hidden"

# 過時判定:人的 commit 比 updated 晚超過 7 天;機器人 commit 不算
assert_contains "stale: human commit long after updated" "$(row good-proj)" "⚠"
assert_not_contains "stale: 7 days is still fresh" "$(row live-proj)" "⚠"
assert_not_contains "stale: bot-authored commits ignored" "$(row bot-proj)" "⚠"
assert_contains "commit date skips bot author" "$(row bot-proj)" "2026-01-02"
assert_contains "commit date skips bot committer" "$(row committerbot-proj)" "2026-01-03"

# schema 檢查:只警告,不擋
assert_contains "warn: retired status value" "$ERR" "paused-proj: status 'paused' 不在"
assert_contains "warn: non-string status" "$ERR" "weird-proj: status"
assert_contains "warn: todo is not a list" "$ERR" "badtodo-proj: todo 要寫成字串清單"
assert_contains "warn: note mixes in the next step" "$ERR" "rules-proj: status_note 只寫目前進度"
assert_contains "warn: too many todos" "$ERR" "rules-proj: todo 6 條(上限 5)"
assert_contains "warn: over-long todo" "$ERR" "(上限 40)"
assert_contains "warn: done with todos" "$ERR" "rules-proj: status 是 done 卻還有 6 條 todo"
assert_contains "warn: active without todos" "$ERR" "today-proj: status 是 active 卻沒有 todo"
assert_contains "warn: [commands] retired" "$ERR" "rules-proj: commands 已停用"
assert_contains "warn: lang retired" "$ERR" "rules-proj: lang 已停用"
assert_contains "warn: billing outside the enum" "$ERR" "billing '訂閱制' 不在"
assert_contains "warn: monthly_est with a receipt date" "$ERR" "收據歸 TOML 註解"
assert_not_contains "warn: a conforming manifest is silent" "$ERR" "good-proj"
assert_not_contains "warn: an empty todo is silent" "$ERR" "live-proj"

# --- proj <name> ---
run good-proj
assert_eq "detail: exit 0" "$CODE" "0"
assert_contains "detail: todo listed" "$OUT" "  - 做批次處理"
assert_contains "detail: cancel instruction shown" "$OUT" "拿掉 .env 的 key"
run no-such-proj
assert_eq "detail: unknown project exits 1" "$CODE" "1"

# --- proj money ---
run money
assert_eq "money: exit 0" "$CODE" "0"
assert_contains "money: service row shown" "$OUT" "OpenAI API"
assert_contains "money: monthly_est shown" "$OUT" "NT\$150/月"
assert_contains "money: cancel shown" "$OUT" "拿掉 .env 的 key"

# --- 受控 PATH:沒有 gh、沒有 Windows 執行檔 ---
BARE="$WORK/bare-bin"; mkdir -p "$BARE"
for t in python3 git sh; do
  p="$(type -P "$t" 2>/dev/null || true)"
  [ -n "$p" ] && ln -s "$p" "$BARE/$t"
done
OUT="$(env PATH="$BARE" PROJ_ROOT="$ROOT" "$PROJ" remote 2>&1)"; CODE=$?
assert_eq "remote: exit 1 without gh" "$CODE" "1"
assert_contains "remote: hint mentions gh CLI" "$OUT" "gh"

# --- proj html ---
H="$WORK/html-home"; DASH="$H/.local/share/proj/dashboard.html"
html() { OUT="$(env PATH="$1" HOME="$H" PROJ_ROOT="$ROOT" "$PROJ" html 2>&1)"; CODE=$?; HTML="$(cat "$DASH" 2>/dev/null)"; }
html "$BARE"
assert_eq "html: exit 0 without a Windows browser" "$CODE" "0"
assert_file_exists "html: dashboard.html produced" "$DASH"
assert_contains "html: path printed" "$OUT" "dashboard.html"

# 欄:標題、順序、數量、收合
HEADS="$(printf '%s\n' "$HTML" | sed 's/<h2>/\n&/g' | sed -n 's/^<h2>\(.*\)<\/h2>.*/\1/p' | sed 's/<[^>]*>/ /g' | xargs)"
assert_eq "html: three columns with counts" "$HEADS" "進行中 7 完成 7 封存 1"
assert_contains "html: 完成 starts folded" "$HTML" '<section class="col fold"><h2><button aria-expanded="false" aria-controls="list-done">完成'
assert_contains "html: 封存 starts folded" "$HTML" '<button aria-expanded="false" aria-controls="list-archived">封存'
assert_contains "html: fold button is wired" "$HTML" 'classList.toggle("fold")'
assert_contains "html: 進行中 is open" "$HTML" '<section class="col"><h2>進行中'
assert_contains "html: header counts open todos" "$HTML" '<p>還有 9 件事沒做完</p>'

# 卡片:名稱、進度、待辦;每張卡落在對的欄
assert_contains "html: card = progress then todos" "$HTML" '<p>單影片可用</p><ul><li>做批次處理</li><li>補上重試</li></ul></article>'
assert_contains "html: no empty todo list" "$HTML" '<p>每小時自動更新</p></article>'
assert_contains "html: commit date on the card" "$HTML" '<time datetime="2026-01-08" title="最後 commit 2026-01-08">1/8</time>'
assert_contains "html: stale card is labelled" "$HTML" '<h3>good-proj</h3><span class="tag">可能過時</span>'
names() { printf '%s\n' "$HTML" | sed 's/<section/\n&/g' | grep -F "id=\"list-$1\">" | grep -o '<h3>[^<]*</h3>' | sed 's/<[^>]*>//g' | xargs; }
# 要修的排最前,再來是有待辦的;同一組內依 commit 新到舊,沒有 git 的沉底
assert_eq "html: active column order" "$(names active)" "badutf-proj broken-proj paused-proj weird-proj good-proj xss-proj today-proj"
assert_eq "html: done column order" "$(names done)" "rules-proj live-proj committerbot-proj bot-proj badpaid-proj badtodo-proj done-proj"
assert_contains "html: broken manifest says so" "$HTML" '<h3>broken-proj</h3><span class="tag">PROJECT.toml 讀不出來</span>'
assert_contains "html: unknown status says so" "$HTML" '<h3>paused-proj</h3><span class="tag">status 不認得</span>'
assert_not_contains "html: unregistered project hidden" "$HTML" "bare-proj"

# 網頁只有進度和待辦:指令、語言、付費服務都不出現
assert_not_contains "html: no commands" "$HTML" "retired-command"
assert_not_contains "html: no paid services" "$HTML" "OpenAI API"
assert_not_contains "html: no language" "$HTML" ">Go<"

# 自包含 + 跳脫
assert_not_contains "html: no external http" "$HTML" "http://"
assert_not_contains "html: no external https" "$HTML" "https://"
assert_not_contains "html: no external src=" "$HTML" "src="
assert_not_contains "html: no external stylesheet" "$HTML" "<link"
assert_not_contains "html: user script not raw" "$HTML" "<script>alert(1)"
assert_contains "html: user script escaped" "$HTML" "&lt;script&gt;alert(1)"
assert_not_contains "html: todo markup not raw" "$HTML" "<img onerror"

# WSL 開瀏覽器:走 powershell Start-Process,路徑裡的單引號要跳脫
WSLBIN="$WORK/wsl-bin"; mkdir -p "$WSLBIN"; cp -P "$BARE"/* "$WSLBIN/"
cat > "$WSLBIN/wslpath" <<'T'
#!/bin/sh
printf '%s\n' "Z:\o'brien’s\dashboard.html"
T
cat > "$WSLBIN/powershell.exe" <<T
#!/bin/sh
printf '%s|' "\$@" > "$WORK/ps-args"
T
chmod +x "$WSLBIN/wslpath" "$WSLBIN/powershell.exe"
html "$WSLBIN"
assert_eq "open: Start-Process with a quoted path" "$(cat "$WORK/ps-args" 2>/dev/null)" "-NoProfile|-Command|Start-Process 'Z:\\o''brien’’s\\dashboard.html'|"
printf '#!/bin/sh\nexit 1\n' > "$WSLBIN/powershell.exe"
html "$WSLBIN"
assert_eq "open: a failed launch does not fail the command" "$CODE" "0"
assert_contains "open: a failed launch says so" "$OUT" "瀏覽器沒有打開"

# --- 第二組 fixture:邊界值與更怪的壞資料 ---
ROOT="$WORK/root2"; mkdir -p "$ROOT"
mk day8-proj <<'T'
name = "day8-proj"
status = "done"
updated = 2026-01-01
T
commit day8-proj 2026-01-09 T T
mk onlybot-proj <<'T'
name = "onlybot-proj"
status = "done"
updated = 2026-01-01
T
commit onlybot-proj 2026-03-01 "github-actions[bot]" "github-actions[bot]"
mk shape-proj <<'T'
name = "<b>shape</b>"
status = "archived"
status_note = "這一句進度故意寫得很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長很長"
updated = "2026-01-01"
todo = ["還有一件"]
[[paid]]
service = "Database (PostgreSQL)"
billing = "free-tier"
[[paid]]
service = "A Service Name That Is Far Too Long"
billing = "月費"
monthly_est = "US$1/月，另外這裡還夾帶了一大段怎麼算出來的說明文字，遠遠超過四十個字的上限了"
T
python3 -c 'print("status = \"active\"\nx = " + "[" * 5000 + "]" * 5000)' | mk nested-proj
mkdir "$ROOT/locked-proj"; chmod 000 "$ROOT/locked-proj"
BADDIR="$ROOT/"$'raw\xff-proj'; mkdir "$BADDIR"; printf 'status = "active"\nupdated = 2026-01-01\n' > "$BADDIR/PROJECT.toml"
run
assert_eq "edge: exit 0" "$CODE" "0"
assert_not_contains "edge: no traceback leaks" "$ERR" "Traceback"
assert_contains "edge: 8 days is stale" "$(row day8-proj)" "⚠"
assert_not_contains "edge: a bot-only history is never stale" "$(row onlybot-proj)" "⚠"
assert_contains "edge: over-nested manifest flagged" "$(row nested-proj)" "manifest 損壞"
assert_contains "warn: archived with todos" "$ERR" "shape-proj: status 是 archived 卻還有 1 條 todo"
assert_contains "warn: over-long note" "$ERR" "(上限 60)"
assert_contains "warn: updated is not a date" "$ERR" "shape-proj: updated 要是日期"
assert_contains "warn: service with an explanation" "$ERR" "含括號說明"
assert_contains "warn: over-long service" "$ERR" "(上限 24)"
assert_contains "warn: over-long monthly_est" "$ERR" "(上限 40)"
html "$BARE"
assert_eq "edge html: exit 0" "$CODE" "0"
assert_not_contains "edge html: no traceback leaks" "$OUT" "Traceback"
assert_contains "edge html: project name escaped" "$HTML" "<h3>&lt;b&gt;shape&lt;/b&gt;</h3>"
assert_contains "edge html: undecodable directory name still gets a card" "$HTML" "<h3>raw?-proj</h3>"
chmod 700 "$ROOT/locked-proj"

echo
echo "passed $PASS_COUNT, failed $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ] || exit 1
exit 0
