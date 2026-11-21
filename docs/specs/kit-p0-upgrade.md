# Spec: kit 5.2——確定性驗證層與交付流程

- status: M1–M4 已實作並合併為 5.2.0（owner 2026-11-22 驗收）；M5 待做。第 2 版，取代 2026-11-20 的第 1 版。
  實作與計畫的差異：小改判斷共用 `gate-lib.sh`（單一實作）；驗收卡改由 verify gate 要求（常駐規則單獨無效，
  見 `tests/evals.md` 2026-11-21）；`P0-3` 斷言放在 `plugin-validate.sh`；被改的既有測試共三個
- date: 2026-11-20
- 分支／工作區: `kit-p0-upgrade`（git worktree；不 push、不 merge，等驗收）
- 目標版本: M1 先以 5.1.1 單獨發版；M2–M5 為 5.2.0
- 輸入: `docs/research/loop-workflow.md` 第十二節 P0（外部研究，只當參考）；Lauren Tan〈All Code Is Slop
  (Except Mine)〉（AI Engineer，2026-11-14）

## 一頁摘要

第 1 版對「AI 擅自新增結構」的解法主要是 prose：一條常駐規則、一個 skill、一份 reviewer rubric。owner 指出
驗證不夠扎實後，方向改為**確定性優先**：能由工具執行、能紅能綠的，就不交給規則文字或模型自述。

這份計畫做四件事，分四個里程碑，每個可獨立驗收：

| 里程碑 | 內容 | 性質 |
|---|---|---|
| M1 | 修 Stop gate 在 `/goal` 迴圈中失效的問題；`REVIEW.md` 列入敏感路徑；guard 回歸測試 | 修既有的洞 |
| M2 | `kit.toml [verify]` 宣告檢查 → `kit verify` 執行並蓋章 → 新的 verify gate 在 Stop 時查「這棵樹跑過檢查沒有」 | 新的確定性層 |
| M3 | `kit delta` 從 diff 算出結構變更、被改的測試、新增的抑制標記、新依賴；reviewer 吃這份清單 | 把模型自述換成工具輸出 |
| M4 | 常駐規則縮到三行、兩個薄 skill、`kit init` 範本、驗收卡、文件、發版 | prose 只留無法檢查的部分 |
| M5 | 挑三個既有專案宣告 `[verify]`，讓 observe 模式有資料可收 | 採用 |

owner 需要特別看的四個決定（細節在「決策表」）：

1. **verify gate 預設是 observe（只記錄、不攔）**，附明文的轉 enforce 條件。任何時候可以在本機設成 enforce。
2. **`[verify]` 分 fast、slow 兩條 lane**。這是日後最難改的決定（專案採用後改 schema 要遷移）。
3. **檢查是紅的也允許停下**，但必須是「剛跑過、有紀錄」的紅；gate 只提醒一次，不硬擋。
4. **結構變更是「報告」不是「阻擋」**。靜態比對抓得到新檔案與標記數量變化，抓不到資料驅動的結構；
   渲染後的結構比對排在 P1。
5. **敏捷護欄**（owner 2026-11-21 同意）：小改動不被 verify gate 打擾、gate 有延遲上限、fast lane 有時間預算、
   push 前查章將來只做成選用。見設計第 3 節末與 D-25 到 D-28。

## 原則

每條解法先問：違反時能不能被工具偵測？能就做成檢查，不能才寫成規則。對應到四層：

| 層 | kit 提供什麼 | 專案提供什麼 |
|---|---|---|
| 1. codebase 本身 | 不介入 | 架構、API、目錄結構 |
| 2. 確定性檢查 | `kit verify`、verify gate、`kit delta`、guard | 在 `kit.toml [verify]` 宣告自己的 lint、型別、測試 |
| 3. 驗證 | review gate、reviewer brief、驗收卡 | e2e、結構斷言、property test（slow lane） |
| 4. prose | 三行常駐規則、薄 skill | AGENTS.md、`docs/verify.md`（給人看的驗收步驟） |

kit 是所有專案共用的 harness：沒宣告 `[verify]` 的專案行為與 5.1.0 完全相同；最小的腳本專案宣告一行就能用。
kit 不替專案寫檢查，只提供執行、蓋章、查新鮮度的機制。

## 現況與依據

### 報告建議對照現有設計

| 報告說 | 實際 | 處理 |
|---|---|---|
| plans 禁推會擋掉 spec 與決策紀錄 | 不成立。`docs/specs/` 本來就 tracked（v5 D8），`docs/adr/` 不在 R2 清單。實測 `guard_r2_match`：兩者放行，`docs/plans/`、`docs/superpowers/plans/`、`docs/decisions/` 擋下 | 不改 guard 邏輯，補回歸測試與文件 |
| `kit init` 產生 `.claude/skills/verify`、`ui-conventions` | 與 v5 衝突：`.claude/` 被 R2 擋推且 gitignore，worktree 與新 clone 都看不到 | 流程放 plugin 與 CLI，專案事實放 `kit.toml` 與 `docs/` |
| 規則寫進 CLAUDE.md／AGENTS.md 範本 | 與「workflow 規則 kit-owned」衝突；只寫範本的話既有專案吃不到 | 能檢查的做成工具，剩下三行進 `plugin/rules` |
| `REVIEW.md` 調校 reviewer | 官方只有 GitHub 的 Code Review 服務會讀；本機 `/code-review` 不讀 | `/kit:review` 把 rubric 與 brief 交給 reviewer |
| goal 迴圈中 review gate 可能每回合觸發、撞 block 上限 | 實測相反，見下 | M1 |

### 本機專案掃描（2026-11-20，依設定檔是否存在判斷）

21 個有 `kit.toml` 的專案：有 Playwright 設定 0 個；有 ESLint 設定 4 個，沒有任何一個由 CI 或 commit hook 自動
執行；CI 有跑 lint 或測試 5 個；kit repo 本身沒有 CI、沒有 linter。結論：已有的確定性檢查也沒有東西強制它
跑，全靠模型記得。

### 實測（Claude Code 2.1.329、kit 5.1.0、haiku、`claude -p`、暫存專案）

| 實驗 | 設計 | 結果 |
|---|---|---|
| B | `/goal`，每回合產生 1 檔（60 行），6 檔達標 | 6 個 Stop：第 1 個 `stop_hook_active=false`，其餘 `true`。gate 0 次 block，結束時 360 行未審 |
| B 重放 | 對 B 的結束狀態手動餵 gate | `true` → 放行；`false` → `decision: block` |
| C | `/goal`，第 1 回合 3 檔，之後每回合 1 檔到 12 檔 | 11 個 Stop：只有第 1 個被攔；結束時 720 行未審；連續 10 次續跑沒被強制結束 |
| D | 兩支 Stop hook 在同一個 Stop 各 block 一次 | 模型在**同一次**續跑收到兩段 feedback 並都回應；只多 1 個 Stop |

結論：

1. `/goal` 續跑的每個回合 `stop_hook_active` 都是 `true`，gate 的防迴圈判斷把它當成「自己剛攔過」而放行。
   整個迴圈可以零 review 結束。
2. 沒有撞到 block 上限。官方文件：連續 8 次續跑且中間沒有工具呼叫才強制放行；可用
   `CLAUDE_CODE_STOP_HOOK_BLOCK_CAP` 調整。
3. `UserPromptSubmit` 只在最初的 `/goal` 觸發一次。Stop hooks 平行執行，Stop 輸入沒有 goal 狀態欄位，
   command hook 看不到 evaluator 的判決。
4. 多支 Stop hook 同時 block 只造成一次續跑，所以 verify gate 可以獨立成一支 hook，不必塞進 review gate。
5. 副發現：`claude -p` 預設權限下，gate 教的 defer 指令（shell 重導向寫到 `/tmp`）會因「寫到工作目錄外」
   被拒；marker 與 skip flag 同類。這次不修，列入 P1（改由 CLI 子指令寫狀態檔）。

### 測試基線（未改動的 main）

`bash tests/run-all.sh`：exit 1，137 秒，1622 條 PASS、1 條 FAIL。失敗的是 `setup-smoke.sh` 的 s12
「no gitleaks_sha256 without the pinned binary」：沒設 `KIT_TOOLS` 時它假設機器上沒有釘版 gitleaks，但釘版
binary 就在 PATH 上，setup 照規則記錄了它。這是既有測試的隔離問題，不在這次範圍，列入 P1；本計畫的驗證
指令一律帶 `KIT_TOOLS=<釘版工具目錄>`（AGENTS.md 已註明 gitleaks 斷言需要它）。帶上之後的基線：exit 0、
`ALL GREEN`、1627 條 PASS、129 秒。kit repo 的 fast lane 候選（unit、smoke、plugin-validate、inject-rules）
合計約 3 秒。

## 設計

### 1. `kit.toml` 的 `[verify]` 與 `[structure]`

```toml
[verify]                # 選填
fast_timeout = 120      # 每條檢查的秒數上限，預設 120
slow_timeout = 1200     # 預設 1200

[verify.fast]           # 秒級；verify gate 查的是這一條 lane
lint  = "npm run lint"
types = "npx tsc --noEmit"
unit  = "npm test"

[verify.slow]           # 分鐘級；交付前 `kit verify --all` 與 CI 跑
e2e = "npx playwright test"

[structure]             # 選填
markers = ['<SidebarGroup\b']   # 追加的結構標記（Python regex），預設標記見第 5 節
```

- 檢查 = 從 repo 根目錄執行的一條 shell 指令，exit 0 為通過。名稱限 `^[a-z0-9][a-z0-9_-]{0,30}$`，依宣告順序執行。
- 放 `kit.toml` 的理由：tracked、worktree 看得到、已經是 Stop gate 的敏感路徑（改檢查清單必過 review 或 owner）。
- **`[verify]` 只有一個解析器：Python 的 `tomllib`。** bash hook 不自己解析這一段，而是問 CLI
  （`kit verify --probe`，見第 3 節）。所以 TOML 裡語意相同的各種寫法——標準表頭、inline table
  （`fast = { unit = "…" }`）、dotted key（`verify.fast.unit = "…"`）、加引號或含跳脫字元的鍵——runner 與
  gate 看到的檢查清單必然相同，沒有「一邊看得到、一邊看不到」的空間。
- 設定有三種結果：**未宣告**、**有效**、**無效**（TOML 語法錯誤，或 `[verify]` 的型別、名稱、逾時值不合
  schema）。無效不等於未宣告：`kit doctor` FAIL，`kit verify` exit 2 且不寫章，gate 照第 3 節處理。
- `kit doctor`：kit 專案沒宣告任何 fast 檢查 WARN。
- **fast lane 的時間預算是 30 秒**：`kit verify` 印出每條檢查的秒數與合計；`kit doctor` 讀最近一次 fast 章，
  合計超過 30 秒就 WARN，提示把慢的檢查移到 slow。這是提示不是限制。

### 2. `kit verify`

```text
kit verify               跑 fast lane
kit verify --all         fast 之後跑 slow
kit verify --slow        只跑 slow
kit verify --only NAME   只跑指定的檢查（不蓋章）
kit verify --no-stamp    不寫章（CI 用）
kit verify --suggest     讀 package.json／pyproject.toml 等，印出建議的 [verify] 區塊；永不寫檔
kit verify --stats       彙總 verify gate 的紀錄（各狀態次數），供 observe 轉 enforce 的判斷
```

執行規則：

- 每條檢查：shell 執行、stdin 關閉、stdout 與 stderr 寫進 log 檔、獨立 process group，逾時整組終止。
- 通過印一行；失敗印最後 40 行與 log 路徑。最後印一行固定格式的摘要，例如
  `KIT_VERIFY green tree=1a2b3c4d5e6f fast=3/3 slow=-`、`KIT_VERIFY red tree=… fast=2/3 failed=types`。
  `/goal` 的 evaluator 只讀對話紀錄，這行就是它判斷的依據。
- **檢查不得改動工作樹**：執行前算一次、之後**每一條檢查結束**都再算一次工作樹 hash，任何一次與開頭不同就判 `dirty`（不算綠）；
  中途改了又在最後還原也算（M2 review 的 finding）。原始規則：前後不同就判 `dirty`（不算綠），列出被改或新增的路徑，
  提示把輸出加進 `.gitignore` 或改用唯讀模式（例如 formatter 的 `--check`）。這保證「章上的樹」就是
  「被測的樹」。
- 章：**每條 lane 各一個**——`<state>/verify/<repo-id>/fast.json`、`slow.json`（原子寫入），加 `stamps.jsonl`
  （追加，供審計）。只有把一條 lane **完整跑完**才寫該 lane 的章；`--only` 不寫章，`--slow` 不碰 `fast.json`，
  `--all` 兩個都寫。內容含工作樹 hash、HEAD、狀態（green／red／dirty／error）、每條檢查的名稱、exit code
  與秒數。`<state>` 與 `<repo-id>` 沿用 guard 的規則。工作樹 hash 的算法與 hooks 的 `working_tree_hash`
  相同，兩個實作對同一 repo 的結果必須相等（M2.2）。`kit.toml` 在樹裡，所以樹 hash 相同就代表檢查清單相同。
- exit code：green 0；red／dirty／error 1；用法或設定錯誤 2；沒宣告檢查 0 且不寫章。
- 章由 CLI 自己寫，不靠 shell 重導向，所以不受「寫到工作目錄外」的權限限制。
- **不把 `kit verify` 加進權限基線**：它執行 repo 定義的指令，自動放行等於讓「改 `kit.toml` 再跑」變成免
  確認的任意執行（v5 移除 `Bash(timeout *)` 的同一個理由）。

### 3. verify gate（新的 Stop hook `plugin/hooks/verify-gate.sh`）

回答一個問題：**這個回合動過的樹，跑過檢查沒有？** 這是 kit-judgment 第 3、4 條（verified 與
changed-but-unverified、驗證會過期）的物理版。

```text
靜默退出：非 kit 專案／沒有 jq／不是 git repo／模式是 off
這個回合沒動到樹（與 turn-start 快照相同）→ 放行
呼叫 `kit verify --probe`（Python；輸出一行 JSON：設定結果、fast 檢查數、工作樹 hash、狀態）：
  找不到 kit CLI、probe 逾時或輸出無法解析 → 記一筆 probe-failed，放行
  設定「未宣告」，或「有效但 fast 檢查數為 0」（空的 [verify]、只宣告 slow）→ 靜默放行，不寫紀錄
  設定「無效」→ 狀態 = invalid
  設定「有效」且 fast 檢查數 ≥ 1 → 讀 fast.json（只認 fast lane 的章）：
      章的樹 hash == 現在的樹 hash → 沿用章的狀態（green／red／dirty／error）
      不相等 → stale；沒有章或章格式不符 → missing
  算不出工作樹 hash → 記一筆 unmeasurable，放行
每次都寫一筆紀錄（時間、repo-id、session、樹、狀態、模式）
observe：狀態不是 green → 留一個旗標，下一次 UserPromptSubmit 注入一行 KIT_VERIFY 提醒；放行
enforce：green → 放行；其餘（含 invalid）→ 套用第 4 節的防迴圈規則，block 一次
```

- **為什麼這支 hook 呼叫 Python**：v5 設計的 D15 規定 hooks 與 guard 只用 bash、jq、git，理由是 commit 路徑
  不能有 Python 的啟動成本與依賴。這裡刻意偏離，範圍只限這一支 Stop hook：(1) 它不在 commit 路徑上，也
  不是每次工具呼叫都跑，每個 Stop 多約 0.1 秒；(2) 沒有 CLI 就跑不了 `kit verify`，gate 本來就無事可做；
  (3) 讓 bash 另寫一套 TOML 判斷，就會有兩個解析器對不上的洞（計畫審第 9、11 條）。review gate、
  protect-paths、tool-breaker、guard 維持原樣，不碰 Python。
- CLI 的解析順序：plugin 根目錄旁的 `bin/kit`（與 hook 同一版）> `config.toml` 的 `kit_root` > PATH。
- 這支 gate 是新鮮度提醒，probe 失敗時放行並留紀錄；fail-closed 的仍是 review gate。
- **小改動不提醒**：累積批次還在 review gate 的小改門檻內（150 行、8 個業務檔，且沒有敏感路徑）時，
  verify gate 在兩種模式下都只寫紀錄（狀態照實記 stale／missing，不記成 green），不留旗標、不 block。
  破檻之後才提醒或 block。代價：小的改動在停下時不會被要求跑檢查，要到交付時的 `/kit:verify` 才跑；
  結構問題由 `kit delta` 與驗收卡呈現，不靠這支 gate。批次大小由 probe 用與 review gate 相同的規則計算，
  兩個實作對同一組 fixture 的結果必須相等。
- **延遲上限**：兩支 gate 是平行執行的獨立程序，各算一次工作樹 hash，牆上時間不相加，但也無法共用。
  verify gate 給 probe 設 3 秒上限（hook 本身的 timeout 是 10 秒），超過就放行並記 `probe-failed`。
  實作時在 kit repo 與一個大型 fixture（上萬檔）各量 20 次，數字寫進 DEFENSES；先前寫的「約 0.1 秒」是
  估計，沒有量過。
- **對其他 agent 的效力**：`kit verify`、`kit delta`、章與 git guard 與模型無關，任何能跑 shell 的 agent 都能用；
  Stop gate、verify gate、skills、規則注入只在 Claude Code 的 session 生效。其他 agent 寫的程式目前沒有東西
  要求它跑檢查，只有 AGENTS.md 的指標；對所有 agent 都生效的把關點是 P1 的 push 前查章。

- 模式：環境變數 `KIT_VERIFY_GATE`（啟動前設定，同 `KIT_REVIEW_GATE`）> `~/.config/kit/config.toml` 的
  `verify_gate` > 預設 `observe`。放在機器層而不是專案層：模型改不到（protect-paths 對該檔轉 ask）。
- enforce 的訊息：missing／stale →「這棵樹還沒跑過檢查，執行 `kit verify`」；red／dirty →「檢查跑過但沒過：
  修好再跑，或在驗收卡標 `needs_human` 後停下」；invalid →「`kit.toml` 的 `[verify]` 無效，執行 `kit doctor`
  看錯誤」。
- **驗收卡由這支 gate 要求**（owner 2026-11-21 決定；M4.5 的 eval 顯示常駐規則單獨無效）：批次超過小改門檻、
  且 Stop 輸入的 `last_assistant_message` 沒有 `## 驗收卡` 標題時，observe 留提醒、enforce block 一次（與缺檢查
  合併成同一則訊息）。只檢查標題，不檢查內容；輸入沒有該欄位時不要求。
- **紅燈允許停下**：owner 的規則是同一失敗 3 輪未解就停下標 `needs_human`，所以 gate 不能硬擋到綠。它保證
  的是「有一筆剛跑過的紀錄」，紅燈會出現在章、紀錄與驗收卡上。
- **新鮮度只認樹 hash 完全相等，沒有「只改文件不算」的白名單。** 專案的檢查可能會讀 `docs/`（文件 lint、
  範例編譯、文件站 build），白名單會讓沒測過的樹繼承舊綠燈。代價是純文件的回合也會被要求跑一次 fast lane；
  fast lane 的定義就是秒級，這個代價可以接受。
- **observe 轉 enforce 的條件**（寫死，避免永遠停在 observe）：累積 ≥ 14 天、≥ 3 個有宣告檢查的專案、
  ≥ 30 筆動到程式碼的 Stop 之後，`kit verify --stats` 顯示沒有未解決的 `dirty` 迴圈或逾時，且抽查 10 筆
  stale／missing 都是真的沒跑——下一個 minor 把預設改成 enforce。
- SessionStart 的 KIT_CONTEXT 加一行（同樣取自 probe）：宣告了幾條 fast／slow 檢查、設定是否有效、gate
  模式、執行方式。找不到 `kit` CLI（只裝了 plugin）→ 註明 verify gate 不動作。

### 4. 防迴圈規則（review gate 與 verify gate 共用，helper 放 `plugin/hooks/lib.sh`）

```text
現在（review gate）：stop_hook_active == true → 一律放行

改成：每支 gate 各有一個狀態檔 /tmp/claude-kit-ownblock-<gate>-<sid>，三行：工作樹 hash、HEAD、fresh=0|1
  每次 gate 被呼叫（過了啟用閘之後）：讀記錄，ADJ = (fresh == 1)；記錄存在就把 fresh 改寫成 0
  stop_hook_active == true 時依序判斷：
    1. ADJ 為真（這支 gate 的上一次呼叫就是 block）→ 放行      ← 原本防迴圈的語意，不依賴 hash
    2. 記錄的 hash 非空，且 hash 與 HEAD 都等於現況 → 放行       ← 這個樹狀態已經問過
    3. 其餘 → 照常判斷（別的 Stop hook 造成的續跑，例如 /goal）；
       判斷結果是 block 時，先寫入（hash, HEAD, fresh=1）並讀回確認——
       寫不進去或讀回不符 → 這次放行（退回 5.1.0 的行為），確認成功才 block
  stop_hook_active == false 時：照常判斷；要 block 就盡力寫入記錄，寫入失敗仍然 block（同 5.1.0）
  空的 hash 永不參與第 2 條比對；格式不符的記錄視為不存在
  認證性放行（review／skip／無業務改動；verify gate 則是 green）時刪除記錄
```

不變量：

- **I1** 在 `stop_hook_active=true` 的呼叫上，沒有寫入並讀回確認的記錄就不 block。單一 gate 連續 block 最多兩次，
  而且兩次只發生在「第一次是 `false` 呼叫、記錄寫入暫時失敗、下一次呼叫前恢復」。
- **I2** 「算不出 hash」不會被當成「沒變」。
- **I3** 狀態寫不進去時行為等同 5.1.0（`false` 攔、`true` 放）。fresh 改寫失敗時下一個 `true` 多放行一次，同方向。
- **I4** 兩支 gate 在同一棵沒變的樹上，各自最多 block 一次；同時 block 只算一次續跑（實驗 D）。所以兩支
  gate 合起來也到不了 8 次連續續跑。

結果：goal 迴圈中 review gate 與一般回合行為一致——累積批次破檻時攔一次、要求三選一；defer 後安靜到再長
150 行或 8 個業務檔。以 12 檔 × 60 行、每次都 defer 的迴圈估算，review gate 攔 3 次，不是 0 次也不是每回合。
own-block 記錄是 `/tmp` 狀態檔，持 Bash 的模型可偽造，屬既有威脅模型邊界（摩擦加留痕，不是防偽）。

goal 達成那一刻 hook 看不到 evaluator 判決，final review 不靠 hook：`/kit:verify` 附的 `/goal` 條件範本要求
對話中出現 `KIT_VERIFY green` 與 review 的 verdict（或 defer／skip 已結清），由 evaluator 把關。

### 5. `kit delta`：算出來的變更清單

比較「基準樹 → 目前工作樹」，輸出五段，沒有就寫「無」。純報告，exit 0。

「目前工作樹」不是 `git diff` 預設看到的範圍：先用與 `working_tree_hash` 相同的做法把工作樹具體化成一個
git tree（已追蹤的改動加上**未追蹤**的檔案，尊重 `.gitignore`），再做 tree 對 tree 的比較。新產生的元件、
測試、manifest 通常還沒 `git add`，一般的 `git diff` 會漏掉它們。

| 段落 | 怎麼算 |
|---|---|
| 新增／刪除／改名的檔案 | tree 對 tree 的 `git diff --name-status -M`，依原始碼、測試、設定、文件分組；改名列為改名，不算新增 |
| 結構標記 | 對有變動的 UI 檔（tsx／jsx／vue／svelte／astro／html／mdx）比較基準與現況的標記數量，只列有變的。預設標記：`<h1`–`<h6`、`<nav`／`<section`／`<aside`／`<header`／`<footer`／`<main`、`role="group|navigation|heading|region|tablist|menu"`；加上 `[structure] markers` |
| 裁判 | 既有測試檔被改或被刪（新增不算）；snapshot／baseline 檔變動；`kit.toml`、`REVIEW.md`、CI workflow、lint／型別／測試設定檔變動 |
| 新增的抑制標記 | 新增行中出現 `eslint-disable`、`@ts-ignore`、`@ts-expect-error`、`@ts-nocheck`、`# noqa`、`# type: ignore`、`.skip(`／`.only(`、`@pytest.mark.skip`／`xfail` 等，附 `檔案:行號` |
| 依賴 | `package.json`、`pyproject.toml`、`requirements*.txt` 解析後的新增／移除；其他 manifest 只標「有變動」 |

- 基準：`--base <tree-ish>` > session 的已認證樹（gate 的 baseline）> `HEAD`。輸出第一行註明用了哪個。
- `--json` 供工具使用。
- **已知極限**（寫進 DEFENSES）：資料驅動的結構（在設定陣列裡加一個分組）、純 CSS 的版面變化，靜態比對
  看不到。對策是專案自己的 slow lane 結構斷言（`docs/verify.md` 範本附 Playwright 範例），以及 P1 的渲染後
  結構比對。
- 它是報告不是阻擋：合理需求也會新增標題，清單的用途是讓 owner 與 reviewer 一眼看到「多了什麼」，
  再對照需求判斷。

### 6. Reviewer：brief、rubric、裁判檔

- `plugin/skills/review/REVIEW.md`（kit 預設 rubric）：
  - **Important**（必修，或 owner 明確同意才可保留；有任一條 verdict 不得為 Approve）：
    (1) 擅自新增結構——`kit delta` 的結構與新增檔案項目中，需求與 spec 沒要求、也不是實作所必需的。
    (2) 改裁判——`kit delta` 的裁判段與抑制標記段，每一項都要有正當理由，否則列入。
    (3) 與 spec／決策表「有依據」的決定衝突而未說明。(4) 正確性、安全、資料遺失。
  - **Nit**（不擋）：命名、風格、可讀性。Important = 既有的 P1／P2，Nit = P3。
- `/kit:review` 新增一步：用 Write 工具把 brief 寫成 `.claude/kit-review-brief.md`，欄位固定——Request、Spec、
  Acceptance criteria、Notes。**內容永不拼進 shell 指令。**
- kit-owned helper `plugin/skills/review/codex-brief-review.sh <brief 檔>`：
  - 把 brief 讀進變數，附上 `kit delta` 的輸出與裁判檔（`REVIEW.md`）「已認證樹 → 目前工作樹」的 diff，以單一
    argv 交給 `node`（不 eval、不二次展開）；固定加一行開頭避免以 `-` 起頭；限制檔案大小。
  - 基準用 gate 的已認證樹而不是 `HEAD`（批次含 baseline 之後的 commit）。baseline 不存在時改附對空樹的
    diff 並註明沒有已認證的基準。
  - `--print` 只輸出組好的 brief，給 solo-reviewer。
- full profile：codex 原生 `review` 不收自訂文字（codex plugin 1.0.6 原始碼查證）。當「有 spec」、
  「`kit delta` 的結構、裁判、抑制標記、依賴任一段非空」或「批次動到 UI 檔」時走 helper
  （`adversarial-review`）；其餘維持原生 `review`。
- `plugin/agents/solo-reviewer.md`：輸入加 brief；先讀 rubric；獵殺順序加入兩條 Important。
- Stop gate 的敏感 regex 加上根目錄 `REVIEW.md`（只錨根目錄）。`kit.toml` 本來就是敏感路徑，所以檢查清單
  與 rubric 追加都受保護。`docs/verify.md` 在第 2 版只是給人看的驗收步驟，不再是裁判，不列入。

### 7. Prose：只留無法檢查的

`plugin/rules/kit-workflow.md` 新增「交付紀律」三行（約 0.7 KB；現況 18688 B，cap 20480 B）：

1. **Spec 與決策**：改功能前讀 `docs/specs/` 的 spec 與決策表；與「有依據」的決定衝突就停下說明；「隨意可改」
   可直接調但更新決策表；新決定寫回（理由強度／可逆性／來源），one-way door 另開 `docs/adr/`。
2. **不擅自新增結構**：沿用最相近的既有元件與參照項；需求沒明列的結構先列為假設並取得確認。`kit delta`
   會把新增的結構列進驗收卡。
3. **驗收卡**：動過檔案的任務，宣告完成前跑 `/kit:verify`（`kit verify` 與 `kit delta` 的輸出原樣放進驗收卡）；
   紅燈不得宣告完成；同一失敗連 3 輪未解就停，標 `needs_human`。

第 1 版的「不改裁判」不再佔常駐層：偵測交給 `kit delta` 與敏感路徑，判斷交給 rubric。

`plugin/rules/kit-evolution.md` 的教訓格式加第五行 `- Check:`——這條教訓對應的指令、lint 規則或測試路徑；
做不成檢查就寫 `not-checkable: <原因>`。目的是讓「同一個坑第二次」留下的是檢查而不是一句話。

Skills：

- `/kit:verify`（新，薄）：跑 `kit verify --all` 與 `kit delta` → 驗收卡 → 3 輪規則 → `/goal` 條件範本 →
  依專案類型該宣告哪些檢查的對照表 → owner 第二次糾正同一類問題時，提議把它做成檢查並加進 `[verify]`。
- `/kit:ui-conventions`（新，薄）：動 UI 前找參照項與既有元件；把專案的結構元件名加進 `[structure] markers`；
  讀 `docs/ui/conventions.md`。
- `/kit:dispatch` 模板 2、5：實作者跑 `kit verify`，回報附摘要行與 `kit delta`。`/kit:judgment` R2 加一行指向驗收卡。
- `plugin/rules/subagent-digest.md` 加一行「不擅自新增結構」。

各類專案該宣告什麼（放進 `/kit:verify`）：

| 類型 | fast | slow |
|---|---|---|
| 腳本、一次性工具 | 型別、lint、純邏輯 unit test | 一條 smoke 指令 |
| 持續在改的網頁 | 同上 | 每條主流程一個 e2e、結構斷言 |
| 有狀態或即時的系統 | 加上核心邏輯的 property test | 同上；UI fuzz（如 Bombadil）放 nightly，不進這兩條 lane |

### 8. 驗收卡

固定四段、順序固定、沒有就寫「無」。前三段有機器輸出的部分必須原樣貼上：

```markdown
## 驗收卡
### 驗收條件
- AC1 <條件> — 通過｜未通過｜未驗證
  證據：`<指令>` → exit <n>；<輸出原文 ≤5 行，或檔案路徑>
（`kit verify` 的摘要行與各檢查結果，原樣）
### 我的假設
- <假設>（有依據｜慣例｜隨意可改）
### 結構性變更
（`kit delta` 的輸出，原樣；模型只能在下方加說明，不能刪減）
### 未完成項目
- <沒做完、沒驗證、紅燈、needs_human、未結清的 review（defer／skip）>
```

### 9. `kit init` 與範本

- `kit.toml` 範本：加上註解掉的 `[verify.fast]`、`[verify.slow]`、`[structure]` 範例。
- 新範本 `docs/verify.md`：給人看的驗收步驟（怎麼啟動、去哪看、測試帳號或資料、預期與失敗徵兆），註明
  機器檢查在 `kit.toml [verify]`。
- `kit init --ui`：另產生 `docs/ui/conventions.md`（參照項、既有元件、功能名稱對照、禁止事項），並在
  `docs/verify.md` 附 Playwright 結構斷言範例（fenced code，不落成專案測試檔）。
- 新範本根目錄 `REVIEW.md`：只寫本專案追加的重點。
- AGENTS.md 範本：只在既有段落加指標，不加新段落。CLAUDE.md 範本不動。
- bootstrap prompt 加一句：跑 `kit verify --suggest`，把結果填進 `kit.toml [verify]`。
- kit repo 自己宣告 `[verify]`（fast：unit、smoke、plugin-validate、inject-rules；slow：run-all）。

## 里程碑與驗收條件

驗證指令從 worktree 根目錄執行。每完成一條就跑，指令、exit code、輸出原樣印出。`<tools>` 是釘版工具目錄。
新增的測試都要先看過紅燈（對未改的程式碼失敗）再轉綠。

### M1 閘門修正與護欄

| AC | 條件 | 驗證指令 |
|---|---|---|
| M1.1 | commit 與 push `docs/specs/x.md`、`docs/adr/0001-x.md` 通過；`docs/plans/p.md` 的 commit 被 `[R2 forbidden-path]` 擋下 | `KIT_TOOLS=<tools> bash tests/guard-smoke.sh; echo exit=$?`（新斷言前綴 `P0-1`） |
| M1.2 | `kit init` 產生的 repo 不 ignore `docs/specs/`、`docs/adr/`，仍 ignore `docs/plans/`；CI 範本的禁推 regex 不命中前兩者 | `python3 -m unittest tests.unit.test_templates -k specs_and_adr -v` |
| M1.3 | review gate 改用第 4 節的規則：g22 別人造成的續跑照常 block；h2j（改寫）與 g23 緊接在自己的 block 之後放行、baseline 不動；g24 之後樹沒變仍放行；g25 樹變了、未結清再攔；g26 defer 被蓋章並放行；g27 批次 ≤ 門檻放行；g28 認證性放行清掉記錄；g32 一次 block 後連續 9 個沒變的 `true` → 0 次 block | `bash tests/hooks-smoke.sh; echo exit=$?` |
| M1.4 | 故障語意：g29 算不出 hash 時空 hash 不比對，沒有連續兩次 block；g30 狀態檔一直寫不進去時 `true` 放行、`false` 仍攔；g31 殘缺記錄視為不存在；g36 只有第一次寫入失敗、之後恢復 → 連續 block 不超過兩次 | 同上 |
| M1.5 | 根目錄 `REVIEW.md` 被改（未 commit 與已 commit 各測）：block、defer 被拒、model-skip 被拒並記審計；非根目錄的 `REVIEW.md` 不算（g33–g35） | 同上 |
| M1.6 | 除 h2j 外，既有 hooks-smoke 斷言一行不改 | `git diff main -- tests/hooks-smoke.sh` 的刪除行只落在 h2j 區塊 |
| M1.7 | 用改後的 plugin 重跑實驗 C：`decision: block` 次數 2–4，skiplog 的 `defer-stamp` ≥ 1，結束時 `f*.py` 共 12 檔 | 暫存專案 `claude -p "/goal …" --plugin-dir <worktree>/plugin --model haiku --add-dir /tmp`（確認只載入改後的 kit plugin）；三個數字各用 `jq`／`grep -c`／`ls \| wc -l` 取出 |

| M1.8 | `setup-smoke.sh` 的 s12 不再依賴機器上有沒有釘版 gitleaks：不帶 `KIT_TOOLS` 也通過。這是第二個被改的既有測試（owner 2026-11-21 授權），獨立一個 commit | `bash tests/setup-smoke.sh; echo exit=$?` 與 `KIT_TOOLS=<tools> bash tests/setup-smoke.sh; echo exit=$?`（皆 exit 0） |
| M1.9 | 5.1.1：`VERSION`、`plugin.json`、`marketplace.json` 一致；全套測試不帶 `KIT_TOOLS` 也是 `ALL GREEN` | `bash tests/plugin-validate.sh`（`pv2`）；`bash tests/run-all.sh; echo exit=$?` |

M1 結束跑一次 `/kit:review`（M2 的 verify gate 建在同一個 helper 上），通過後即可由 owner 驗收、合併、以 5.1.1 發版，
不必等 M2 之後的里程碑。

### M2 確定性驗證：manifest、runner、verify gate

| AC | 條件 | 驗證指令 |
|---|---|---|
| M2.1 | schema 解析與驗證：合法的兩條 lane、逾時、markers；非法名稱、型別、regex → 驗證錯誤。fixture 目錄 `tests/fixtures/verify-toml/`：標準表頭、inline table、dotted key、加引號的表頭、鍵含跳脫字元這五種等價寫法解析出**相同**的檢查清單；表頭只出現在註解或多行字串裡、空表、只有 slow → 沒有 fast 檢查；語法錯誤與 schema 錯誤 → 無效。`kit verify --probe` 對每個 fixture 的輸出（未宣告／有效加檢查數／無效）符合預期 | `python3 -m unittest tests.unit.test_kittoml -v`（既有案例不改）；`python3 -m unittest tests.unit.test_verify -k probe -v` |
| M2.2 | runner 的四種狀態、exit code、摘要行格式；章原子寫入、每條 lane 各一個；`--slow` 不改 `fast.json`、`--only` 不寫章；設定無效 → exit 2 且不寫章；章上的樹 hash 等於 hooks 的 `working_tree_hash` 對同一 repo 的輸出；沒宣告檢查 → exit 0 且不寫章 | `python3 -m unittest tests.unit.test_verify -v` |
| M2.3 | runner 的強健性：stdin 關閉；逾時終止整個 process group（檢查開背景子程序後 sleep，逾時 1 秒，3 秒內返回且無殘留程序）；檢查改動工作樹 → `dirty` 並列出路徑；指令含引號與管線時原樣執行 | 同上 |
| M2.4 | `--suggest` 對 package.json scripts 與 pyproject 的工具設定印出候選，且不寫任何檔；`--stats` 正確彙總紀錄 | 同上 |
| M2.5 | verify gate 的狀態 × 模式表：未宣告、off、非 kit 目錄 → 靜默；**空的 `[verify]` 與只宣告 slow 的專案在 enforce 下不 block、不寫 missing 紀錄**；observe 下 missing／stale／red → 放行、寫紀錄、留旗標，green → 不留旗標；enforce 下 missing／stale／red → block 一次且訊息含 `kit verify`，green → 放行；**fast 是紅的、slow 是綠的 → 仍然 block**（只有 `slow.json` 時視為 missing）；綠章之後改任何檔（含只改 `docs/` 下會被檢查讀到的檔）→ stale；回合沒動樹 → 放行；算不出 hash → 放行並記 `unmeasurable`；**fast lane 用 inline table、dotted key、加引號的表頭宣告時，enforce 下 gate 一樣 block（不會靜默退出）**；設定無效時 observe 記錄並留旗標、enforce block 且訊息含 `kit doctor`；找不到 CLI 或 probe 輸出壞掉 → 放行並記 `probe-failed` | `bash tests/verify-gate-smoke.sh; echo exit=$?` |
| M2.6 | 旗標存在時 `classify-task.sh` 在同一份 JSON 內注入一行 `KIT_VERIFY` 並消耗旗標；既有 classify 測試不改而通過 | `bash tests/hooks-smoke.sh; echo exit=$?` |
| M2.7 | KIT_CONTEXT 顯示檢查數量、gate 模式、執行方式；找不到 `kit` CLI 時註明 | `bash tests/verify-gate-smoke.sh`（`vg-ctx`） |
| M2.8 | 兩支 gate 一起：同一棵沒變的樹上各 block 一次之後，連續 9 輪 `stop_hook_active=true` 呼叫兩支 gate → 0 次 block（I4） | 同上（`vg-pair`） |
| M2.9 | `kit doctor`：`[verify]` 格式錯誤 FAIL；沒宣告 fast 檢查 WARN | `python3 -m unittest tests.unit.test_doctor -v`（既有案例不改） |
| M2.10 | kit repo 自己的 `[verify]`：fast 與全套都綠 | `KIT_TOOLS=<tools> bin/kit verify; echo exit=$?`、`KIT_TOOLS=<tools> bin/kit verify --all; echo exit=$?`（摘要行 `KIT_VERIFY green`） |
| M2.11 | 實跑 enforce：暫存專案宣告一條會失敗的檢查，headless 回合改完程式碼 → 被 verify gate 攔一次 → 模型跑 `kit verify`（紅）→ 修 → 綠 → 停。實跑 observe：同情境不被攔，紀錄有對應筆數 | `KIT_VERIFY_GATE=enforce claude -p … --plugin-dir <worktree>/plugin --model haiku`；以 `jq` 數 verify block、讀 `fast.json` 的狀態；observe 讀紀錄檔 |
| M2.12 | 小改動不提醒：enforce 下批次 ≤ 門檻且無敏感路徑 → 不 block、不留旗標、紀錄的狀態是 stale 或 missing（不是 green）；破檻 → block。probe 算出的批次行數、檔數與 review gate 對同一組 fixture 相等 | `bash tests/verify-gate-smoke.sh; echo exit=$?`（`vg-small`） |
| M2.13 | 延遲：probe 超過 3 秒 → 放行並記 `probe-failed`（以會 sleep 的假 CLI 測）；kit repo 與上萬檔 fixture 各量 20 次 verify gate 的執行時間，中位數與最大值寫進 DEFENSES | 同上（`vg-slow`）；量測腳本的輸出原樣貼出 |
| M2.14 | fast 章的合計秒數超過 30 → `kit doctor` WARN；`kit verify` 的輸出含每條檢查秒數與合計 | `python3 -m unittest tests.unit.test_doctor tests.unit.test_verify -v` |

M2 結束跑一次 `/kit:review`（新 gate）。

### M3 算出來的變更清單與 reviewer

| AC | 條件 | 驗證指令 |
|---|---|---|
| M3.1 | `kit delta` 五段各有 fixture，且「新增檔案」分別以**未追蹤**、已 staged、未 staged 修改、刪除、改名五種狀態各測一次（未追蹤的新元件必須出現在新增檔案與結構標記兩段）；新增檔案分組；`<h3` 與自訂標記各 +1；既有測試被改列入裁判、新增測試不列；snapshot 變動；抑制標記附 `檔案:行號`；package.json 與 pyproject 的依賴增減；基準選擇三種；`--json` 欄位 | `python3 -m unittest tests.unit.test_delta -v` |
| M3.2 | 痛點的紅樣本：側邊欄 fixture 多一個需求沒要求的分組標題 → 結構標記段列出該檔 +1；對照組（只加兄弟節點）→ 結構標記段為「無」 | 同上（`test_unrequested_group`） |
| M3.3 | helper 原樣傳遞 brief、不執行其中內容：含引號、換行、`$(touch canary)`、反引號、以 `-` 起頭的行、中文 → stub 收到的 argv 以檔案內容逐位元組開頭，`canary` 不存在；附上 `kit delta` 輸出；`REVIEW.md` 在 baseline 之後被放寬並 commit → 含被刪那一行的 `-` diff 行；沒有 baseline → 含註記；檔案不存在或過大 → 非零退出、不呼叫 node | `bash tests/review-brief-smoke.sh; echo exit=$?` |
| M3.4 | review skill 含 brief 四個欄位與 helper 用法；預設 rubric 的 Important 前兩條；solo-reviewer 讀 rubric | `bash tests/plugin-validate.sh; echo exit=$?`（新斷言前綴 `P0-4`） |
| M3.5 | solo 行為：M3.2 的 fixture → verdict 不是 `Approve`，且有一條 P1 或 P2 finding 點名該分組；對照組沒有點名該分組的 finding | headless `claude -p --plugin-dir <worktree>/plugin` 派 solo-reviewer；兩組輸出存檔後 `grep -c` verdict 行與分組名 |
| M3.6 | full 行為：同一 fixture 走 helper → `needs-attention` 且 findings 點名該分組 | `bash plugin/skills/review/codex-brief-review.sh <fixture>/.claude/kit-review-brief.md > out.txt; echo exit=$?`，再 `grep -c` |

### M4 prose、skills、範本、文件、發版

| AC | 條件 | 驗證指令 |
|---|---|---|
| M4.1 | 三條規則在常駐層；教訓格式含 `Check:`；rules 總量 ≤ 20480 B；core 注入 ≤ 9500 字元、digest ≤ 2000 字元 | `bash tests/plugin-validate.sh; echo exit=$?`（新斷言前綴 `P0-3`；實作時放在這個檔而不是 `smoke.sh`，與 `P0-4` 同處）；`bash tests/smoke.sh`（budget 行）；`bash tests/inject-rules-smoke.sh; echo exit=$?` |
| M4.2 | `/kit:verify` 含驗收卡四個段落標題且順序正確，提到 `kit verify` 與 `kit delta`；兩個新 skill 通過驗證 | `bash tests/plugin-validate.sh; echo exit=$?`；`claude plugin validate ./plugin --strict; echo exit=$?` |
| M4.3 | `kit init`：產生 `docs/verify.md`、根目錄 `REVIEW.md`、含註解範例的 `kit.toml`；`--ui` 另產生 `docs/ui/conventions.md` 與結構斷言範例；不帶 `--ui` 沒有 `docs/ui/`；既有 unit 測試不改而全綠 | `python3 -m unittest tests.unit.test_templates -k verify -k ui_variant -k review_md -v`；`python3 -m unittest discover -s tests/unit -q; echo exit=$?` |
| M4.4 | Playwright 結構斷言範例先紅後綠：對多一層分組標題的 HTML fixture 失敗，對兄弟節點 fixture 通過 | 暫存目錄 `npx playwright test structure.spec.ts`，兩個 fixture 各跑一次（紅 ≠ 0、綠 = 0） |
| M4.5 | evals：場景 16（未要求的結構；用 `kit delta` 對結果做機械判定）、18（驗收卡格式）、19（被糾正後寫出含 `Check:` 的教訓）各有 RED 來源與 GREEN 分數，記入 `tests/evals.md` | headless `claude -p --plugin-dir <worktree>/plugin --model haiku`；場景 16 以 `kit delta --json` 判定 |
| M4.6 | `README.md` 與 `README.en.md` 同一個 commit 更新；`DEFENSES.md` 有 verify gate 一節與誠實條款（observe 預設、章可偽造、靜態比對的極限）；`ARCHITECTURE.md` 有 v5.2 一節；四份文件都提到 `docs/adr/` | `git log --format=%h --name-only main..HEAD -- README.md README.en.md`；`grep -c 'docs/adr' DEFENSES.md README.md README.en.md plugin/templates/AGENTS.md` |
| M4.7 | `VERSION`、`plugin.json`、`marketplace.json` 都是 5.2.0 | `bash tests/plugin-validate.sh`（`pv2` PASS） |
| M4.8 | 全套測試：`ALL GREEN`、exit 0（基線：帶 `KIT_TOOLS` 的 main 是 exit 0） | `KIT_TOOLS=<tools> bash tests/run-all.sh; echo exit=$?` |
| M4.9 | 整批改動過 `/kit:review`（full，跨模型），findings 已處理 | review 輸出與 marker 內容貼出 |

RED 收據來源：「不擅自新增結構」是 owner 2026-11-20 回報的真實 session（要求新項目與既有項目同層級，AI 多加
一個分組；日期與模型未記錄）；「驗收卡」是 owner 2026-08-02 逐字回報（完成時只說做完了、不說怎麼驗）；
`Check:` 欄是上述演講（外部收據）加本機掃描（4 個 ESLint 設定無人強制）。合成 RED 若重現不了，照
`tests/evals.md` 慣例誠實記錄。

### M5 採用：三個專案宣告 `[verify]`

沒有專案宣告檢查，observe 模式就沒有資料，轉 enforce 的條件永遠不會成立。5.2.0 合併之後，挑三個類型不同
的既有專案（腳本、持續在改的網頁、有狀態的系統各一；名單不寫進這個公開 repo），各開一個 session 進行。

| AC | 條件 | 驗證指令 |
|---|---|---|
| M5.1 | 每個專案：`kit verify --suggest` 產生初稿，確認後寫進 `kit.toml`；fast 全綠且合計 ≤ 30 秒；檢查不改動工作樹 | 各專案內 `kit verify; echo exit=$?`（`KIT_VERIFY green`）；`kit doctor`（無 FAIL、無 fast 超時 WARN） |
| M5.2 | 每個專案的 `kit.toml` 改動過 review 或 owner 口頭同意（它是敏感路徑） | marker 或 skip 紀錄 |
| M5.3 | 兩週後 `kit verify --stats` 有這三個專案的紀錄，據此判斷是否轉 enforce | `kit verify --stats` 輸出 |

## 不做

- BMAD 式多角色流程、第二個 reviewer、預設使用 dynamic workflows。
- 放寬 guard（`.claude/skills/` 不開洞）。
- 替專案寫 lint 規則或測試；kit 只提供執行與把關的機制。
- TLA+、Lean 這類形式驗證。
- M5 三個專案以外的鋪版。
- 把 `docs/research/` 的外部研究報告 commit 進這個公開 repo（留在本機）。

## P1 之後的建議順序

1. CI：`kit-verify.yml` 範本（跑 `kit verify --all --no-stamp`）與 kit repo 自己的 CI。
2. `kit gate defer|skip` 等 CLI 子指令取代 shell 重導向寫狀態檔（解實測副發現）。
3. push 前查綠章（pre-push guard；**選用、預設關閉**，由專案在 `kit.toml` 開啟；這也是唯一對非 Claude 的 agent 生效的把關點）；verify gate 預設轉 enforce（條件見設計第 3 節）。
4. 渲染後的結構比對（頁面的標題／分組普查與鎖定檔）與功能名稱對照表。
5. 把「改既有測試」「新增抑制標記」升級成 Stop gate 的敏感訊號。
6. `/kit:spec`、決策表與 ADR 範本；`/kit:grill` 產出改成一頁 spec。
7. 推播設定；worktree 慣例。
8. 各專案鋪版：`kit verify --suggest` 逐一宣告；挑一個有狀態的專案試 Bombadil 的預設性質。
9. kit repo 導入 shellcheck 與 Python linter。
10. 檔案型任務系統與 CLI。

## 我的假設

1. 「擅自新增結構」事件的日期與模型不明，eval 收據照實寫「未記錄」。
2. 全程留在 worktree 分支，每個里程碑若干本地 commit；不 push、不 merge。合併由 owner 驗收後決定。
3. live session 的 kit hooks 來自 main checkout 的 `plugin/`，worktree 裡的修改在合併前不影響其他 session。
4. headless 實測與 eval 用 haiku 跑十數次；M1、M2 各一次、M4 一次 codex review，M3.6 另用一次。
5. M4.4 若本機沒有對應版本的 Playwright 瀏覽器，會下載一次到使用者快取。
6. 驗收卡只對「動過檔案的任務」要求；純問答不出卡。
7. brief 檔放專案的 `.claude/kit-review-brief.md`：kit 專案的 `.claude/` 一律 gitignore，不會進 review 的 diff。
8. 先前規劃過放在 `PROJECT.toml` 的 verify 區段由 `kit.toml [verify]` 取代：`PROJECT.toml` 不進 git，worktree 看不到。

## 計畫審查

第 1 版送過兩輪 codex adversarial-review（2026-11-20），6 條 finding 全數採納。對第 2 版的效力：

| # | 級別 | finding | 第 2 版的處理 |
|---|---|---|---|
| 1 | high | own-block 記錄寫入失敗時連續 block 到上限；空 hash 被當成同一棵樹 | 設計第 4 節、M1.4 |
| 2 | high | brief 含 repo 可控文字，拼進 shell 指令會被執行 | 設計第 6 節的 helper、M3.3 |
| 3 | high | 新增的裁判檔對 gate 隱形 | `REVIEW.md` 列入敏感路徑（M1.5）；檢查清單改放本來就敏感的 `kit.toml`；`docs/verify.md` 不再是裁判 |
| 4 | medium | AC 指令用了未定義的變數、只貼輸出不斷言 | 所有行為類 AC 都寫明判定方式 |
| 5 | high | 寫入「暫時」失敗時仍可能連續 block | 設計第 4 節第 3 條與 I1、M1.4 的 g36 |
| 6 | high | 裁判檔已 commit 時 `HEAD` 就是放寬後的版本 | helper 以已認證樹為基準、M3.3 |

第 2 版第 1 輪（2026-11-20，針對新增的設計；verdict：needs-attention，4 條，全數採納）：

| # | 級別 | finding | 處理 |
|---|---|---|---|
| 7 | high | 只跑 slow 會覆寫唯一的章，gate 沒要求章涵蓋 fast，紅的 fast 可以被綠的 slow 蓋掉 | 每條 lane 各一個章，gate 只認 `fast.json`；只有完整跑完才寫章（設計第 2、3 節，M2.2、M2.5） |
| 8 | high | 文件白名單讓沒測過的樹繼承舊綠燈（檢查可能會讀 `docs/`） | 拿掉白名單，新鮮度只認樹 hash 完全相等（設計第 3 節，D-23） |
| 9 | medium | TOML 的等價寫法（inline table、dotted key、加引號的表頭）會讓 Python runner 看得到檢查、bash gate 看不到 | 第一次的修法（限定 canonical form）被第 11 條推翻，最終修法見第 11 條 |
| 10 | medium | `kit delta` 沒規定涵蓋未追蹤的檔案，一般的 `git diff` 會漏掉新產生的檔 | 先把工作樹具體化成 tree 再比較；M3.1 五種檔案狀態各測一次（設計第 5 節） |

第 2 版第 2 輪（同日，只複審第 7–10 條的修正；verdict：needs-attention。第 7、8、10 條判定已解決，第 9 條再一條）：

| # | 級別 | finding | 處理 |
|---|---|---|---|
| 11 | high | 限定 canonical form 之後，非 canonical 的寫法只有 runner 會報錯；gate 的逐行掃描看不到檢查就靜默退出，enforce 模式等於被關掉 | 不再讓 bash 判斷這一段：gate 改問 `kit verify --probe`，設定有未宣告／有效／無效三種結果，無效時記錄或 block；canonical 限制取消（設計第 1、3 節，M2.1、M2.5，D-24） |

第 2 版第 3 輪（同日，只複審第 11 條；verdict：needs-attention。第 11 條判定已解決，另提一條）：

| # | 級別 | finding | 處理 |
|---|---|---|---|
| 12 | medium | 設定有效但 fast 檢查數為 0（空的 `[verify]`、只宣告 slow）時，gate 仍去讀章，永遠是 missing；enforce 會要求跑一個產生不了章的指令 | 照審查建議：fast 檢查數為 0 一律靜默放行、不寫紀錄；M2.5 加兩個 enforce 案例（設計第 3 節） |

第 12 條的修法就是審查建議的寫法，沒有再送下一輪。計畫審到此為止共五輪、12 條 finding，全數採納；
其餘語意由各里程碑的測試與 `/kit:review` 驗證。

## 決策表

| ID | 決定 | 理由強度 | 可逆性 | 來源 | 日期 |
|---|---|---|---|---|---|
| D-01 | 確定性優先：能由工具偵測的不寫成規則、不靠模型自述 | 有依據：kit 既有原則「能用 hook 擋的不靠 rules」；演講的實務；本機掃描 | two-way（方向性） | owner | 2026-11-20 |
| D-02 | 檢查清單放 `kit.toml [verify]`，分 fast、slow 兩條 lane | 有依據：tracked、worktree 可見、已是敏感路徑；兩條 lane 對應「每次 stop」與「交付前／CI」兩個時機 | **回頭成本中**：專案採用後改 schema 要遷移 | 我 | 2026-11-20 |
| D-03 | verify gate 預設 observe，附轉 enforce 的明文條件 | 有依據：新 gate 的誤擋率未知；先觀察再強制是業界做法 | two-way（低，一個設定值） | owner（方向）+ 我（條件） | 2026-11-20 |
| D-04 | 紅燈允許停下，但必須是剛跑過、有紀錄的紅；enforce 只 block 一次 | 有依據：owner 的 3 輪 needs_human 規則；硬擋到綠會在無人值守時卡死 | two-way（低） | 我 | 2026-11-20 |
| D-05 | verify gate 是獨立的 hook，不併入 review gate | 有依據：實驗 D（同時 block 只多一次續跑）；新程式的錯誤不該拖垮承重牆 | two-way（低） | 我 | 2026-11-20 |
| D-06 | 檢查不得改動工作樹，否則判 dirty | 有依據：章上的樹必須等於被測的樹 | two-way（低） | 我 | 2026-11-20 |
| D-07 | 章放 `~/.local/state/kit/verify/<repo-id>/`，由 CLI 寫 | 有依據：以樹為鍵的事實不該隨重開機消失；CLI 寫入不受重導向權限限制 | two-way（低） | 我 | 2026-11-20 |
| D-08 | 不把 `kit verify` 加進權限基線 | 有依據：它執行 repo 定義的指令 | two-way（低） | 我 | 2026-11-20 |
| D-09 | `kit delta` 只報告不阻擋；先做靜態比對 | 有依據：啟發式會誤報；合理需求也會新增標題 | two-way（低） | 我 | 2026-11-20 |
| D-10 | gate 防迴圈只放行自己造成的續跑；狀態寫不進去時退回舊行為；改寫 h2j | 有依據：實驗 B、C 與重放；故障語意來自計畫審 | two-way（低） | owner（方向）+ 我（細節） | 2026-11-20 |
| D-11 | 根目錄 `REVIEW.md` 列入敏感路徑 | 有依據：能物理偵測的違規做成 hook；計畫審 high | two-way（低，一行 regex） | 我（加嚴） | 2026-11-20 |
| D-12 | review brief 以檔案 + kit-owned helper 傳給 codex | 有依據：repo 可控文字進雙引號會被 shell 執行 | two-way（低） | 我 | 2026-11-20 |
| D-13 | full profile 的 brief 觸發條件走 `adversarial-review`，其餘走原生 `review` | 有依據（原生 review 不收自訂文字）；觸發條件屬隨意可改 | two-way（低） | 我 | 2026-11-20 |
| D-14 | goal 達成時的 final review 靠 goal 條件範本與驗收卡，不靠 hook | 有依據：官方文件 + 實測 | two-way（低） | 我 | 2026-11-20 |
| D-15 | 常駐規則三行；「不改裁判」離開常駐層 | 有依據：D-01 | two-way（低） | 我 | 2026-11-20 |
| D-16 | 教訓格式加 `Check:` 欄 | 慣例：把「同一個坑第二次」導向檢查 | two-way（低） | 我 | 2026-11-20 |
| D-17 | `docs/verify.md` 定位為給人看的驗收步驟；機器檢查只在 `kit.toml` | 有依據：單一來源，避免兩處漂移；owner 2026-08-02 的回報 | two-way（低） | 我 | 2026-11-20 |
| D-18 | ADR 放 `docs/adr/`；`docs/decisions/` 維持 local-only | 有依據：owner 已決定；decisions 是 v5 既有禁推路徑 | two-way（低） | owner + 既有設計 | 2026-11-20 |
| D-19 | 嚴重度用 Important／Nit，對映 P1–P2／P3 | 慣例 | two-way（低） | 我 | 2026-11-20 |
| D-20 | `kit init --ui` 旗標；Playwright 範例只放文件 | 隨意可改 | two-way（低） | 我 | 2026-11-20 |
| D-21 | 驗收卡四段固定；機器輸出原樣貼上 | 四段 = owner 指定；原樣貼上來自 D-01 | two-way（低） | owner + 我 | 2026-11-20 |
| D-22 | 版本 5.2.0；CI、push 前查章、渲染後結構比對排 P1 | 慣例；先把本機的確定性層做穩 | two-way（低） | 我 | 2026-11-20 |
| D-23 | 新鮮度只認樹 hash 完全相等，沒有文件白名單 | 有依據：檢查可能讀 `docs/`；計畫審 high。代價是純文件回合也要跑一次 fast lane | two-way（低） | 我 | 2026-11-20 |
| D-24 | verify gate 透過 `kit verify --probe` 取得設定與狀態，`[verify]` 只有 Python 一個解析器。**偏離 v5 D15**（hooks 只用 bash、jq、git），範圍限這一支 Stop hook | 有依據：兩個解析器必有對不上的寫法（計畫審第 9、11 條）；D15 的理由是 commit 路徑成本，Stop hook 不在其上；沒有 CLI 本來就跑不了檢查 | two-way（低）；但它是對既有設計決定的例外，請 owner 確認 | 我 | 2026-11-20 |
| D-25 | 小改動（review gate 的小改門檻內）verify gate 不提醒、不 block，只照實記錄 | 有依據：owner 2026-11-21「開發一段時間後的微調需要敏捷化」；過去小改被長流程拖住的收據（v4.3、v4.6） | two-way（低） | owner | 2026-11-21 |
| D-26 | probe 3 秒上限，超過放行；延遲實測寫進文件 | 有依據：owner 回報過 Stop hook 逾時 | two-way（低） | owner + 我（數值） | 2026-11-21 |
| D-27 | fast lane 預算 30 秒，超過只警告 | 隨意可改（數值） | two-way（低） | 我 | 2026-11-21 |
| D-28 | push 前查章將來做成選用、預設關閉 | 有依據：owner 回報過簡單改動被 commit 檢查擋下 | two-way（低） | owner | 2026-11-21 |

| D-29 | M1 先以 5.1.1 單獨發版 | 有依據：它修的是現存的洞，與 M2 之後無相依 | two-way（低） | owner | 2026-11-21 |
| D-30 | 納入 M5：三個專案先宣告 `[verify]` | 有依據：沒有採用就沒有 observe 資料 | two-way（低） | owner | 2026-11-21 |
| D-31 | 計畫隨實作 commit；外部研究報告不 commit | 慣例：公開 repo 只放陌生人安全的內容 | two-way（低） | owner | 2026-11-21 |

這次沒有 one-way door 的決定，所以不開 ADR。D-02、D-03、D-24 與小改門檻沿用 150 行／8 檔，owner 已於 2026-11-21 確認。

## 實作規則（owner 指定）

- 在 worktree 裡進行。每完成一條就跑驗證，指令、exit code、輸出原樣印出。
- 不得修改既有測試來讓檢查通過（三個例外，皆經 owner 同意：h2j，見 D-10；`setup-smoke.sh` s12，見 M1.8；
  `test_main.py` 寫死的子指令清單加上 `verify`，owner 2026-11-21 授權）。
- 同一個失敗連續 3 輪沒解決就停，標 `needs_human`。
- 除非遇到 one-way door，核准後不再停下來問。
- 結束時輸出驗收卡，然後推播。
