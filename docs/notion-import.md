# 從 Notion 放想法到白板（分支版）

&nbsp;

**這是試用版，跟正式的 Notee 分開。** App 名稱是「Notee Notion」，可以跟 Notee 並排裝，兩邊的筆記互不相通，正式版不會被動到。

- 程式在 `proto/notion` 分支，沒有合併到 `main`
- 安裝檔：`安裝檔/Notee-Notion雛形-1.ipa`，用 Sideloadly 裝，跟平常一樣
- 免費的 Apple ID 一台 iPad 同時最多裝 3 個側載的 App。已經有 3 個時要先刪掉一個（例如之前試裝的其他雛形版）才裝得上

&nbsp;

# 第一次設定（只做一次，大約 5 分鐘）

&nbsp;

Notee 只需要「讀」。下面這把金鑰只給讀的權限，它不能改 Notion 裡的任何東西。

1. 用 iPad 或電腦打開 <https://app.notion.com/developers/connections>，按 **New connection**。取個名字（例如 Notee），Authentication method 選 **API token**，按 **Create connection**。
2. 在 **Configuration** 分頁的 Capabilities 只留 **Read content**，其他的關掉。
3. 在 **Content access** 分頁按 **Edit access**，勾選你記想法的資料庫。想法如果用「關聯」連到別的資料庫，那個資料庫也要勾，不然線畫不出來。
4. 回到 **Configuration** 分頁，複製 **API token**（開頭是 `ntn_`）。
5. 打開 Notee Notion：首頁 → 設定 → **Notion → 從 Notion 放想法**，把金鑰貼上，按「存起來並測試」。出現「連上了，看得到 n 個資料庫」就好了。

**▍要知道的**

- 開連線的人必須是 Notion 工作區的擁有者。自己一個人用的工作區就是你。
- 剛勾好的資料庫要等一下才查得到。找不到時按右上角的重新整理。
- 也可以從 Notion 那邊加：打開資料庫 → 右上角 ••• → Connections → 選剛剛的連線。
- 金鑰只存在這台 iPad 的鑰匙圈：不在筆記的資料夾、不在備份、不會印在紀錄裡，Mac 上的 Claude 連進來也讀不到。
- 不想用了：同一個地方按「斷開 Notion」。白板上的方塊、原文連結都會留著。金鑰要完全作廢的話，再到 Notion 那個頁面把連線刪掉。

&nbsp;

# 怎麼用

&nbsp;

**▍先設好樣子（建議）**

放進來的方塊會套你的預設模板。這個試用版的設定跟正式版是分開的，所以要在 Notee Notion 裡重新設一次：白板上點一個方塊 → 工具列的卡片樣式 → 最下面「模板」→ 長按你要的那個 →「設成新方塊的預設」。沒設就是淡紫藍的圓角框。

**▍放想法**

1. 打開一張白板，右上角 **＋ → 從 Notion 放想法**。
2. 選資料庫（下次會直接打開上次那個；點上面的名稱可以換）。
3. 搜尋標題、照標籤篩選，勾要放的，或按「全選」。
4. 下面三個選項：
   - **分群**：照哪個欄位分。同一群框成一個區塊，區塊的顏色照 Notion 標籤的顏色。
   - **顯示**：每個方塊平常顯示幾行，預設是標題＋3 行。
   - **關聯畫成線**：Notion 的關聯欄位變成方塊之間的線。
5. 按「放上白板」。會先抓有勾的全文，中途可以取消。放好後畫面會縮到剛好看得到整批，按一次上一步整批收回。

**▍方塊上的小圖示**

| 位置 | 是什麼 |
|---|---|
| 方塊最下面左邊的小字 | 其他標籤、原文有幾張圖 |
| 右下角 N 的圖示 | 打開 Notion 那一頁 |
| 右下角的箭頭 | 展開看全文，再點一次或點旁邊就收起來。展開時會蓋住下面的方塊，不會把別人推開 |
| 橘色的點、「原文有更新」 | Notion 上的內容改過了，點了可以看新舊兩份 |

自己打的長方塊也能只顯示前幾行：選取方塊，工具列上有「顯示幾行」。

**▍再放一次**

- 已經在這張白板上的會標「在白板上」，不能再勾，你排好、改過的都不會動。
- 上次放過之後才寫的新想法會先幫你勾好，集中放在旁邊一個「新加入」區塊。
- 放過、後來被你刪掉的標「之前放過」，不會自己跑回來。

**▍原文改過了**

- 打開面板、或按 **＋ → 檢查 Notion 更新** 時才查，平常不會在背景連線。
- 只有標題或內文真的改過才標。只改標籤的不標。
- 點橘色的小點看差別，選「換成新的」或「保留我的」。換了可以按上一步；選保留之後，同一版不會再提醒，原文再改才會又標。

**▍移動方塊**

點區塊裡面會選到整個區塊（這是白板原本的規則）。要搬單一個方塊，按區塊工具列上的「編輯裡面」（手指圖示）。

&nbsp;

# 沒有做的

&nbsp;

- 不會自動同步，也不會把白板上改的字送回 Notion。
- 圖片不帶過來，只寫「圖片 n 張」，要看圖就點 N 的圖示回 Notion。
- 文字的顏色不帶（底色會變成螢光筆）；分欄會變成由上往下；影片、檔案、嵌入只留名稱或連結。
- 一篇太長的只帶前面大約 8,000 字，最後會寫「看 Notion 原文」。
- 一個資料庫超過 10,000 列時，只列得出比較新的 10,000 列（Notion 的限制）。
- 有好幾個標籤的放在第一個標籤的區塊，不會放兩份。
- 只有標籤改過的不會提醒，方塊下面的小字也還是放進來那時的標籤。

&nbsp;

# 合併回主 App 的時候（給 Claude 看的）

&nbsp;

使用者開口才合併。

**▍不要帶過去的**

- `d053c94`：分支專用的設定（`build-notion.yml`、bundle id `com.yuan.noteapp.notion`、顯示名稱、`sim.yml` 裡的 bundle id）。整個 commit 略過，或合併後把這幾處改回正式版的。`sim.yml` 的場景清單多了 `peek*|notion*`，這個要留。
- 這份文件開頭「這是試用版」那一段。

**▍程式在哪裡**

| 檔案 | 內容 |
|---|---|
| `NotionAPI.swift` | 鑰匙圈（`NotionKey`）、連線和限速（`NotionClient`）、看懂回來的 JSON（`NotionParse`） |
| `NotionText.swift` | Notion 的內文 → 方塊的 Markdown；標題和內文合起來；文字指紋 `stamp` |
| `NotionModel.swift` | 方塊記著的原文資料 `NotionRef`、白板記著的 `NotionBoard`（都是選填欄位，舊版讀得回來） |
| `NotionLayout.swift` | 一批方塊怎麼排、去哪裡找空地（純計算） |
| `NotionImport.swift` | 放上白板、認重複、標記有更新、檢查更新 `NotionChecker` |
| `NotionPicker.swift`、`NotionPanel.swift` | 選想法的面板：資料、畫面 |
| `NotionCompare.swift`、`NotionDiff.swift` | 新舊比對 |
| `NotionLink.swift` | 貼金鑰、測試、斷開；設定裡的步驟 |
| `PeekText.swift`、`TextPeek.swift` | 方塊只顯示標題和前幾行：切在哪裡、展開收起、小字列 |
| `NotionFake.swift`、`NotionScenes.swift`、`NotionSelfTest.swift` | 假的 Notion、自動測試場景 |
| `tools/notion-test/run.sh` | 不碰畫面的部分直接在 Mac 上測（約 40 秒） |

**▍改到原本檔案的地方**

`Models.swift`（`TextBox.peek`、`TextBox.notion`、`NotebookData.notion`）、`TextAndImage.swift`（`TextBoxView` 的收起展開、`MathRenderer.request` 用短的那份、工具列按鈕）、`PageViews.swift`（匯出、縮圖）、`NotebookView.swift`（點小字列、切割方塊時原文只跟第一塊）、`NotebookEditor.swift`（＋選單、面板）、`LibraryViews.swift`（設定）、`SelfTest.swift`。

&nbsp;
