# Notee 電腦版（瀏覽器版）：先停

&nbsp;

2026-12-22 使用者決定改做真正的 Mac App（分支 `proto/mac-app`），這條先停。**這裡沒有可以跑的程式**，只有動手前查到的東西，之後要接著做瀏覽器版、或做區網同步時用得到。

# 查到的重點

&nbsp;

**▍`/image` 沒辦法只拿手寫和圖片**

- `GET /notebooks/{id}/image` 用 `PageRenderer.draw`，紙張、圖片、筆跡、連線、文字方塊全部畫在一起，沒有參數可以不畫文字。底圖上再疊網頁排的字會重複。需要 App 加 `texts=0`、`links=0`。
- `PageRenderer.drawTexts` 不管要哪一塊，每次都把整頁的方塊跑過一遍；`renderMath` 也是檢查整頁。八百多個方塊的白板分塊拿圖，每一塊都要付一次整頁的代價，而且在 iPad 的主執行緒上。需要 App 先照 `region` 篩掉範圍外的方塊。
- 圖裡沒有區塊、圖釘，要另外從 `/marks` 拿來畫。

**▍不容易知道 iPad 上有沒有改過**

- 清單的 `modified` 只在離開筆記本、或透過連線修改時更新；開著寫字的時候不會變。需要 App 在每頁回傳修改時間（`NotePage.modified` 已經有，只是沒回傳）。

**▍復原**

- `/undo` 只有 iPad 上打開著的那本能用，而且收回的是 iPad 上的最後一步，不一定是電腦這邊做的那一步。

**▍其他缺的**

- 白板上的筆記本卡片只回 `card: true`，沒有它連到哪一本；跳轉捷徑只回 `jump: true`，沒有目的地。

**▍排版可以做到幾乎一樣**

- 數學式、Markdown 的 CSS 和轉換程式就在 `Sources/TextAndImage.swift` 的 `shellHTML`、`markdownJS`，KaTeX 是 0.16.11，瀏覽器可以照搬。
