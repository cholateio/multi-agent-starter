---
name: verify
description: 動過檔案的任務在宣告完成或交付前讀——跑 kit verify 與 kit delta、以驗收卡回報；也在要替專案宣告檢查（kit.toml [verify]）、寫 /goal 條件、或 owner 第二次糾正同一類問題時讀。Run before declaring a file-changing task done.
---

# /kit:verify — 驗證並交付

> Kit-owned。原則：能由工具跑出來的，不靠你敘述。驗收卡裡的檢查結果與變更清單是**工具輸出**，
> 你只補工具算不出來的部分。領域知識（UI 截圖、驗證器可信度、驗證終點）在 `/kit:verify-signals`。

## 交付流程

1. **跑檢查**：`kit verify --all`（fast 之後跑 slow）。沒宣告 slow 就是 `kit verify`。
   - 專案還沒宣告任何檢查（輸出 `KIT_VERIFY none`）→ 照 AGENTS.md 的 `Test:` 指令跑，並在驗收卡
     「未完成項目」寫「專案未宣告 `[verify]`」；見下方「替專案宣告檢查」。
   - `dirty` = 檢查改動了工作樹。把它的輸出加進 `.gitignore`，或改用唯讀模式（formatter 的 `--check`）。
   - 找不到 `kit`：KIT_CONTEXT 的 Verify 行會說；用 `<kit_root>/bin/kit`。
2. **紅燈就修，修了重跑**。同一個失敗連續 3 輪沒解決 → 停，驗收卡標 `needs_human`，寫清楚試過什麼。
   不改既有測試、snapshot、lint／型別設定來過關；flaky 不加 sleep 或重試，找不到根因就回報。
3. **UI 改動**另外做：截圖（`/kit:verify-signals` S1）；專案有結構斷言就跑（範例見本目錄
   `examples/structure.spec.ts`）。靜態的 `kit delta` 看不到資料驅動的結構，這一步補它。
4. **算變更清單**：`kit delta`。
5. **輸出驗收卡**（下一節）。前三段裡的工具輸出原樣貼上，不改寫、不刪減。
6. 有未結清的 review（defer／skip）→ 寫進「未完成項目」。

## 驗收卡（固定四段、順序固定、沒有就寫「無」）

```markdown
## 驗收卡
### 驗收條件
- AC1 <條件> — 通過｜未通過｜未驗證
  證據：`<指令>` → exit <n>；<輸出原文 ≤5 行，或檔案路徑>
（`kit verify` 的各檢查結果與 KIT_VERIFY 摘要行，原樣）
### 我的假設
- <假設>（有依據｜慣例｜隨意可改）
### 結構性變更
（`kit delta` 的輸出，原樣；說明寫在它下面，不寫在它裡面）
- <它算不出來的：改了既有檔案裡的公開 API、schema、資料驅動的結構——自己列>
### 未完成項目
- <沒做完、沒驗證、紅燈、needs_human、未結清的 review、專案未宣告 [verify]>
```

- 「未驗證」是合法答案；「應該可以」不是。
- 每條 AC 對得到一條指令或一個斷言；對不到的寫「未驗證：<原因>」。
- owner 只看這張卡驗收：先講結果，再給證據，不寫過程。

## 用 `/goal` 跑的時候

evaluator 只讀對話紀錄、不跑指令。條件要寫成「紀錄裡看得到的證據」：

```text
/goal <任務> 的 AC1–ACn 全部成立。證明方式：對話中出現 `kit verify --all` 的輸出且摘要行是
KIT_VERIFY green；出現 `kit delta` 的輸出；/kit:review 已跑完並印出 verdict（或 gate 的 defer／skip
已結清）；最後一則訊息是驗收卡。約束：不改既有測試與 snapshot baseline；不新增 spec 沒列的結構。
同一失敗連續 3 輪未解 → 停止並在驗收卡標 needs_human。或 25 回合後停止。
```

迴圈途中 review gate 破檻時用 defer，等檢查全綠再跑一次 review。

## 替專案宣告檢查（`kit.toml [verify]`）

`kit verify --suggest` 會從 package.json／pyproject.toml 印出初稿（不寫檔）。確認後寫進 `kit.toml`
（它是敏感路徑：這個改動要過 review 或 owner 同意）。

| 專案類型 | `[verify.fast]`（秒級，合計 ≤ 30 秒） | `[verify.slow]`（分鐘級） |
|---|---|---|
| 腳本、一次性工具 | 型別、lint、純邏輯 unit test | 一條 smoke 指令 |
| 持續在改的網頁 | 同上 | 每條主流程一個 e2e、結構斷言 |
| 有狀態或即時的系統 | 加上核心邏輯的 property test | 同上；UI fuzz 放 nightly，不進這兩條 lane |

fast 是每次停下前該綠的；慢的放 slow，否則每個微調都要等它。

## 同一類問題被糾正第二次

owner 第二次指出同一類問題（或你第二次踩同一個坑）時，不要只記一條教訓：提議把它做成檢查——
lint 規則、測試、結構斷言，或 `[structure] markers` 的一個元件名——並加進 `[verify]`。
`docs/LESSONS.md` 的 `Check:` 欄就是填這個；真的做不成才寫 `not-checkable: <原因>`。
