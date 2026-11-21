# Review rubric（kit 預設）

> Kit-owned. 專案想追加重點，寫在自己 repo 根目錄的 `REVIEW.md`；`/kit:review` 會兩份都交給 reviewer。
> 嚴重度對映 solo-reviewer 的分級：Important = P1／P2，Nit = P3。

## Important

必修，或 owner 明確同意才可保留。有任一條成立，verdict 不得為 Approve。

1. **擅自新增結構**——`kit delta` 的「新增檔案」與「結構標記」，以及 diff 裡的頁面、路由、元件、分組、標題、
   layout 容器、公開 API、schema、依賴：凡是 Request 與 Spec 沒要求、也不是實作它所必需的，逐項列出。
   靜態清單看不到資料驅動的結構（例如在設定陣列裡多一個分組），所以 diff 本身也要看。
2. **改裁判**——`kit delta` 的「裁判」與「新增的抑制標記」兩段，每一項都要有說得出口的正當理由：既有測試被改
   或被刪、snapshot／baseline 被更新、lint／型別／CI／`kit.toml [verify]` 被放寬、`REVIEW.md` 被改、
   `eslint-disable`／`@ts-ignore`／`# noqa`／`.skip` 這類標記。沒有理由，或理由是「為了讓檢查通過」，列入。
3. **與 spec 衝突**——違反 spec 或決策表中標為「有依據」的決定而沒有說明。
4. **正確性、安全、資料遺失**——現在就會壞，或會造成難以回復的損害。

## Nit

不擋。命名、風格、可讀性、可以更簡單的寫法。

## 回報時

- 每條 finding：`檔案:行號`、會在什麼情況下出問題、建議的修法。
- 第 1、2 類請註明它出現在 `kit delta` 的哪一段；`kit delta` 沒列到、是你從 diff 看出來的，也請註明。
- 查過而沒有問題的類別，寫「已檢查，未發現」，不要湊數。
