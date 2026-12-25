# Project Manifest 規則

> **Kit-owned.** Don't edit here — change plugin/rules in the kit repo, then /reload-plugins.

`PROJECT.toml`（專案根目錄，不進 git）是**各專案總覽**的一張卡，user-owned，`proj`
靠它做跨專案彙總。它回答兩件事：現在在哪、還有什麼沒做完。它不是任務派工表。

Session 結束前若本次工作觸發以下任一事件，更新它並把 `updated` 改成今天：

- 專案換了階段 → `status`
- 進度那句話不再是事實 → `status_note`
- 做完一件待辦，或 owner 決定了一件新的 → `todo`
- 新增或移除付費外部服務（SaaS / LLM API）→ `[[paid]]`

更新前先對照實況（程式碼、部署、git log），不照抄舊內容。

`status` 看「接下來有沒有人要動它」，不看做得多完整：

- `active` 進行中：正在開發，或 owner 提了新想法等著做。
- `idle` 維運中：上線且還在跑（排程、網站、常駐服務），平常不用動。
- `done` 完成：做完了，不需要維運。
- `archived` 封存：停用或放棄，不再回來。

`status_note`：目前進度，**一句話、上限 60 字**。不寫下一步，不寫 bug 經過、數據、
commit hash（歸 LESSONS／commit message）。

`todo`：真的要動手做的事，一件一條，**最多 5 條、每條 40 字**，用動詞開頭。
不收「觀察」「待定」「有需求再開」，也不收 owner 說過不做的；沒有就寫 `[]`。
長清單放專案的 `docs/backlog.md`。`done` 和 `archived` 不能有 `todo`：有就是分類或待辦
其中一個不對。

`[[paid]]` 只給 `proj money` 看，不上網頁：

- `service`：只放服務名（`Supabase`、`GitHub Pro`），說明歸註解。
- `billing`：封閉枚舉 `按用量 | 月費 | 年費 | free-tier`。
- `monthly_est`：幣別（NT$/US$）+ 金額 + 週期（/月|/年），上限 40 字，不夾確認日期或算法依據。
- `cancel`：怎麼停止付錢。

操作指令寫在專案自己的文件，不寫這裡。只更新事實，不改 schema。不確定某服務是否
付費：照列，加 `# 待確認`。
