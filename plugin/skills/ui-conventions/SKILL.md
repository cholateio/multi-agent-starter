---
name: ui-conventions
description: 新增或調整 UI 元素（項目、區塊、頁面、導覽）之前讀——找參照項與既有元件、不擅自新增分組／標題／容器。Read before adding or rearranging UI elements.
---

# /kit:ui-conventions — 動 UI 之前

> Kit-owned。收據：owner 要求「新項目與既有項目同層級對齊」，實作卻多包了一個分組和標題
> （2026-11-20 回報）。需求講的是「要什麼」，沒講的結構一律視為「不要」。

## 動手前

1. **讀專案的 `docs/ui/conventions.md`**（有的話）：既有元件、參照項、功能名稱對照、禁止事項。
2. **找參照項**：需求提到「跟 X 一樣／同層級／對齊」時，X 就是參照項。打開它的原始碼，記下三件事——
   它的父容器、它用的元件、它的資料從哪來。新東西照抄這三件事。
3. **找最相近的既有元件**。有就用；差一點就加 prop，不另寫一個。找 3 個同類範例，照它們的寫法。
4. **結構一律先問**。下列任何一項需求沒明列，就不要做，列進「我的假設」請 owner 確認：
   新的分組或區塊、標題、layout 容器、元件檔、頁面或路由、導覽層級。
   「這樣比較整齊」「之後會需要」都不是理由。

## 做完後

- `kit delta` 的「結構標記」會列出各 UI 檔的標題、landmark、role 數量變化；和需求對一遍，
  多出來的不是拿掉，就是寫進驗收卡等 owner 確認。
- 專案自己的結構元件（例如 `<SidebarGroup`）不在預設標記裡：把它加進 `kit.toml` 的
  `[structure] markers`，下次 `kit delta` 才看得到。
- 資料驅動的結構（在設定陣列裡多一個分組）靜態比對看不到——寫一條結構斷言
  （`/kit:verify` 目錄下的 `examples/structure.spec.ts`），放進 `[verify.slow]`。
- 看起來對不對，要截圖才算數（`/kit:verify-signals` S1）。

## 維護 `docs/ui/conventions.md`

owner 第二次糾正同一類 UI 問題時，把它寫進那份檔案的「禁止事項」，並想辦法做成檢查
（標記、lint 規則或結構斷言）。只寫成文字的規則會被忘記。
