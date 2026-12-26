---
name: wrap-up
description: owner 說「收尾」「可以收尾了」「wrap up」時讀——清掉不需要的檔案、讓 README／規格／AGENTS.md／PROJECT.toml 跟實況一致、驗證、推送、回報。Run when the owner asks to wrap up a piece of work.
---

# /kit:wrap-up — 收尾

> Kit-owned。收據：manifest 規則一直在 context 裡，但兩個多月內 20 多次「收尾」約有 7 次之後沒人動過
> `PROJECT.toml`；另有一次測試頁在線上掛到最後一輪收尾才被發現（2026-12-06、12-26 回報）。
> 收尾 = 專案裡只剩用得到的東西，文件講的是現在的事實。列一串「你可以刪 X」不算做完。

owner 同一則訊息裡的話優先於本清單（例如「跳過審查」「不要推」）。功能還沒做完就先做完。
依序做，不跳步；某一步沒有東西可做，就確認過再往下。

## 1. 盤點整個專案，不只這輪碰過的

- `git status --short --ignored`、`git stash list`、`git branch -a`、`git worktree list`。
- `git ls-files` 掃一遍，找：實驗數據、一次性腳本、測試頁、截圖、教學或操作筆記、做完的計畫、備份、
  舊流程的程式碼與設定。
- repo 外面：這個 session 的暫存資料夾、你寫到別處的檔案、你啟動還沒停的程序。
- 這輪如果換掉了舊做法，搜尋舊名稱，把殘留的引用一起列進來。

## 2. 刪除

| 情況 | 怎麼做 |
|---|---|
| git 裡找得回來，且確認沒有人引用 | 直接刪 |
| 你在這個 session 產生的暫存檔、樣稿、備份 | 直接刪；備份先確認內容已完整搬走 |
| 規劃、計畫或想法文件，而且：看過內容、沒有其他檔案引用、不是教學或操作文件、最後修改超過一個月、已做完或一直沒執行 | 直接刪，不在 git 裡也一樣，回報列出檔名；沒執行又還沒被否決的想法，先在 `docs/backlog.md` 留一行 |
| 其他刪了救不回來，又不是你這個 session 產生的（未追蹤或被忽略的檔案、stash、資料庫資料、遠端分支） | 先看內容，全部列在一起問 owner **一次** |
| `.env`、金鑰、`PROJECT.toml`、`docs/LESSONS.md`、`kit.toml [protected]` | 不刪 |
| 其他 session 正在改的檔案 | 不刪、不 commit，回報裡提一句 |

測試只刪兩種：跟另一個測試重複的、測的功能已經不存在的。還在保護現有功能的一律留著。
只停你自己啟動的程序。已合併的分支與 worktree 用不強制的方式刪（`git branch -d`、`git worktree remove`），
被 git 拒絕就改列入要問的清單。

## 3. 文件對齊實況

逐份拿程式碼、部署和 git log 對照，不照抄舊內容：

- **README**：只改已經不對的事實。不加新段落、不改版型；沒有要改的就不改。有雙語版就同一個 commit 一起改。
- **規格**（`docs/specs/`）：狀態標成已實作，實作和規格不同的地方改規格。做完的 plan 照第 2 步的表處理。
- **AGENTS.md**：指令、目錄結構、禁區還對不對。
- **`docs/backlog.md`**：做完的刪掉。

## 4. 更新 `PROJECT.toml`

每次都做，就算內容看起來沒變：重讀一遍，把 `status_note`、`todo`、`status` 改成現在的事實，`updated` 改成今天。
格式見 KIT_RULES 的 project-manifest。有 `proj` 指令就跑 `proj <專案>`，它對這個專案的警告要清掉。

## 5. 驗證、commit、push

- 跑 `kit verify --all`；沒宣告檢查就跑 AGENTS.md 的 `Test:`。刪檔之後一定要重跑，刪之前的綠燈不算。
- commit 與 push 照 owner 的 git 規則。owner 沒有規則、這則訊息也沒說要推，就 commit 後問要不要 push。
- 再跑一次第 1 步的指令。還留著的每一項都要說得出理由。

## 6. 回報

短，三段：**清掉了什麼**、**更新了哪些文件**（沒改的也說一聲「不用改」）、**未完成**。

未完成只寫真的沒做完、要有人動手的事。不寫：請 owner 再測一次、微調建議、已知限制、owner 自己選的結果。
沒有就寫「沒有」。有要問的刪除項目，放在訊息最後一次問完。
