# Design History（歷史紀錄，非活文件）

> 2026-07-24 文件瘦身時，由 `docs/superpowers/{plans,specs}/` 扁平化搬來，
> 並收入外部研究文件。**這裡的東西不是現行規範**——現行規範看
> `plugin/rules/`（SessionStart 注入）、`plugin/skills/`（按需載入）、
> `ARCHITECTURE.md`／`DEFENSES.md`（活文件），進行中的計畫在 `docs/specs/`。

## 這裡有什麼

- **`YYYY-MM-DD-kit-vX.Y-*.md`** — 各版本當時的 plan / spec（v3.2–v4.5）。
  記錄「當時為什麼這樣決定」，價值在考古，不在照著做。
- **`2026-08-20-kit-v4.10-guide.html`** — v4.10 的逐檔機制導讀（五支 hook、五份 rule 的時代）。
  2026-11-22 從 `docs/kit-guide.html` 搬來：v5 之後的安裝形態、檔案位置與元件數都已不同。
- **`AI Coding Agent.md`** — 外部研究文件（Prompt → Context → Harness 框架），
  v3.5 的 gap 分析依據。

## 讀這裡要注意

1. **內文的路徑引用是歷史的，刻意不回改。** 檔案裡提到的
   `docs/superpowers/specs/...` 就是現在的 `docs/design-history/...`——
   kit 的既有慣例是「歷史紀錄不回頭改寫」（見 v3.4 spec 自述），改寫會讓
   紀錄失去它作為當時快照的價值。
2. **內容會過時。** 這些文件寫於各自的版本當下，後續版本可能已推翻其中的
   決定。版本演進的權威摘要在 `ARCHITECTURE.md §二`。
3. **2026-10 匿名化。** 為了讓 repo 對陌生人安全,私人專案名已改以 `proj-a`、`proj-b`…
   (本機專案 `local-a`…)代稱,金額改為示意值,本機絕對路徑改為 `$HOME`。對照表只存在
   owner 本機;這是「歷史不回改」慣例的唯一例外(隱私優先)。
