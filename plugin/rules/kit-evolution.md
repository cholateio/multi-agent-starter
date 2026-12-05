# Harness Self-Update Rules

> **Kit-owned.** Don't edit here — change plugin/rules in the kit repo, then /reload-plugins.

## 誰可以改什麼

| 目標 | 模型可否自行修改 |
|------|------------------|
| kit plugin 檔（`plugin/` 之下，由 protect-paths 以 plugin root 判定）、`~/.config/kit/`、git config（hooksPath）、`.claude/settings*.json` | **不可自行修改**（protect-paths hook 執法，被攔即向 user 請示）。改法：向 user 說明理由，在 kit repo 修改後 /reload-plugins。 |
| AGENTS.md 的事實區（stack、file layout） | 可，但必須在回報中明列改了什麼。 |
| AGENTS.md 的 constraints 區、`kit.toml [protected]` / `[privacy]` | 只能**加嚴**（新增禁區）；放寬或刪除任何一條需要 user 明確同意。禁區只收「任何編輯都是錯的」路徑（已上線 migration、原始素材）；會正常修改的檔案，規則只寫在 Constraints。 |
| `docs/LESSONS.md` | 可自由 append（格式見下）。 |
| 任何工作流 / 架構層級的調整 | 必須先徵得 user 同意，無例外。 |

威脅模型：長期運作的模型會在「優化」名義下把擋住自己的規則改軟——harness
腐化的頭號路徑。所以規則檔的修改權不在執行規則的模型手上。

## 規則變更紀律（kit repo 側，源自 fable-soul 的 capture loop）

向 user 提案修改 kit 規則、或在 kit repo 動手改規則時：

1. **先查覆蓋**：新失敗模式先搜現有 rules／kit-judgment。已有條目覆蓋＝規則
   被無視非缺席——加強措辭或補藉口表列，不新增重複條目。
2. **RED-GREEN 收據**：prompt-level 規則（rules/、dispatch 判斷句）的新增／
   改寫，需先立失敗證據（RED：合成壓力場景重現，**或**真實 session 失敗紀錄
   ——LESSONS／toollog／外部收據，註明日期與模型），再驗證新措辭翻轉行為
   （GREEN，場景見 `tests/evals.md`）。兩種都拿不出＝不知在修什麼，不加。
   「這個措辭顯然沒問題」本身就是藉口。
3. **逐字記錄**：捕捉到模型的失敗藉口時，LESSONS 的 Error 欄記逐字
   原話——paraphrase 會丟失觸發詞。
4. **總量預算**：見「減法紀律」#4。

## 減法紀律（v4.9）

1. **降級是預設，消滅是例外**：刪常駐條款的預設形式 = 全文降級到
   on-demand 層（judgment-matrix／verification-signals／dispatch 模板），
   常駐層留一行路由；**真刪僅限 hook 已物理接管的敘述**。
2. **GREEN-without 收據**：降級前跑隔離成對 A/B（不載 kit plugin 的 headless
   session，同場景含/不含該條款），不含版不得退化；無對應 eval 場景
   → 標 `no-eval-coverage`，只降級不真刪。
3. **回升觸發**：降級條目在真實 session 再犯（LESSONS 條目成立）
   → 升回常駐層；預算不夠就精簡別處騰出。
4. **總量棘輪**：`plugin/rules/`（SessionStart 注入）是每 session 固定稅，上限由 smoke test
   把關；瘦身後 cap 下修至實際值 +5%（不高於舊 cap），超標先精簡再新增。

## 教訓紀錄格式（docs/LESSONS.md，沒有就建立）

每條教訓一律五行結構：

```markdown
### YYYY-MM-DD <一句話標題>
- Context: 什麼任務、什麼環境下發生
- Error: 實際發生什麼（關鍵錯誤原文 ≤5 行）
- Solution: 最後怎麼解的
- Rule: 一句可執行的祈使句預防規則
- Check: 擋下它的指令／lint 規則／測試路徑（加進 `kit.toml [verify]`）；做不成就寫 `not-checkable: <原因>`
```

寫入時機：同一個坑踩第二次之前。修完一個非顯然的 bug、繞過一個環境
陷阱、發現文件與現實不符——都值得一條。顯然的錯（typo、忘 import）
不記。

## 精簡協議（防記憶膨脹）

- `docs/LESSONS.md` 超過 **300 行**（ASCII 為主檔案另限 8KB；中文字
  3 bytes，中文檔以行數為準）：**先精簡再新增**。
- 精簡 = 抽象化不是刪光：重複的教訓合併成一條通用 Rule 收進檔頭「Rules
  清單」；被合併的舊條目才可刪，每條被刪必須對應一條存活 Rule。
- 精簡後在 LESSONS.md 檔頭記一行：`<!-- compacted YYYY-MM-DD: N 條 -> M 條 -->`。
