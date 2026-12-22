# Notee Mac 版（試做）

&nbsp;

**結論：你現在這台 MacBook Air 就能跑，不用買新的 Mac。** 它跟 iPad 版是同一份程式，用 Mac Catalyst 編成真正的 Mac App。

- 下載：<https://github.com/hotdogyong/note-app/releases/tag/proto-mac> 裡的 `Notee-mac.zip`（約 10 MB，解開約 35 MB）
- 最低系統：macOS 14（Sonoma）。Intel 和 Apple 晶片都可以
- 這是試做版：程式在 `proto/mac-app` 分支，沒有合併到 `main`，iPad 版沒有變

&nbsp;

# 怎麼裝、第一次怎麼打開

&nbsp;

1. 下載 `Notee-mac.zip`，按兩下解開，把 `Notee` 拖到「應用程式」。
2. 按兩下打開。**第一次會被系統擋下來**，因為這個 App 沒有給 Apple 檢查過（公證要付費的開發者帳號，一年 99 美元）。先按「完成」，不要按「丟到垃圾桶」。
3. 打開「系統設定 → 隱私權與安全性」，往下捲到「安全性」，會看到 Notee 被擋下來，按「強制打開」，再輸入這台 Mac 的登入密碼。
4. 「強制打開」只在你試著打開 App 之後的大約一小時內出現。過了就再按兩下 App 一次。

照上面的方式，系統只放行這一個 App，其他保護都不用關。**不要為了它關掉系統的安全保護；網路上叫你在終端機打指令關掉檢查的做法不要照做。** 也只放行從上面那個網址下載的。

這是 Apple 的官方步驟：<https://support.apple.com/zh-tw/102445>

**▍沒有付費帳號的限制**

- 每次裝新版，可能要重做一次「強制打開」。
- 麥克風的授權可能也要重新按一次，因為每一版的簽章都不一樣。
- 不能自動更新，要自己下載新的蓋過去。筆記不放在 App 裡面，換新版不會不見。

&nbsp;

# 看 iPad 上的筆記

&nbsp;

1. iPad：「設定 → 備份 → 匯出一份」，用 AirDrop 傳到 Mac。
2. Mac：選單「檔案 → 打開 iPad 的備份（複製一份）…」（⇧⌘O），選那個 zip，也可以選整個筆記資料夾。
3. App 會先複製一份到自己的位置再打開，**原本的 zip 或資料夾只讀、不會改到**。

**▍要知道的**

- 在 Mac 上改的東西**不會**回到 iPad。首頁下面會有橘色的提醒，寫著現在看的是哪一份副本。
- 「檔案 → 換到哪一份筆記」可以在「這台 Mac 的筆記」和各份副本之間切換。
- 每打開一次備份就多佔一份空間。空間不夠時會先擋下來、說明要多少。不要的副本用「檔案 → 在 Finder 顯示筆記的位置」找到，自己丟到垃圾桶。
- 筆記都放在 `~/Library/Application Support/Notee`，不放「文件」，才不會被 iCloud 傳上去。

&nbsp;

# 滑鼠、鍵盤

&nbsp;

| 動作 | 做什麼 |
|---|---|
| 滾輪、兩指滑 | 捲動 |
| ⌘＋滾輪、兩指開合 | 縮放 |
| ⌘＋、⌘－、⌘0 | 放大、縮小、預設大小 |
| 點一下 | 選取文字方塊、圖片、筆跡 |
| 按住拖 | 移動選到的東西；空白處是移動畫面 |
| 點兩下空白處 | 新增文字方塊 |
| 右鍵 | 空白處是 iPad 長按的那一圈；點在東西上是拷貝、剪下、複製、刪除 |
| ⌘C ⌘X ⌘V ⌘D | 拷貝、剪下、貼在滑鼠的位置、複製一份 |
| 刪除鍵、Esc | 刪掉選到的、取消選取 |
| ⌘Z、⇧⌘Z | 上一步、重做 |
| ⌘F | 找所有筆記本的名稱、文字方塊、大綱（手寫和課本 PDF 裡的字找不到） |
| ⌘N、⇧⌘N | 新筆記本、新白板 |
| ⌘O | 匯入 PDF、Markdown |
| ⌘T、⌥⌘W | 回首頁、關掉這個分頁 |
| ⌥⌘P | 用滑鼠畫。打開時滑鼠就是筆，筆盒的套索、橡皮擦也能用；再按一次換回來 |

檔案、圖片可以直接從 Finder 拖進白板或筆記本。

&nbsp;

# 哪些測過、哪些還沒

&nbsp;

**▍在你這台 Mac（Intel、macOS 14.7）測過**

用測試資料，不是真的筆記：App 打得開、白板和數學式畫得出來、右鍵選單的內容、拷貝貼上、上一步、刪除、放大、打開備份 zip 和資料夾、原本的 zip 沒有被改到。放著不動時處理器用不到 1%，記憶體 31～51 MB（空的首頁、空白板）。

**▍在雲端 Mac（Apple 晶片、macOS 27）用真的滑鼠、鍵盤事件測過**

點選、拖方塊、滾輪捲動、⌘＋滾輪縮放、右鍵選單、點兩下打字、打字中的刪除鍵、Esc、選取後刪除、用滑鼠畫一筆、⌘F 視窗。截圖看過。

**▍還沒測，你用的時候要留意**

- **你真的備份**：只用小份的測試資料試過。幾 GB 的備份要複製多久、800 多個方塊的白板順不順，都還不知道。
- 觸控板兩指開合縮放（自動測試做不出這個動作）。
- 用注音打字時的選字、刪除。
- 從 Finder 拖檔案進來、⌘O 匯入 PDF（程式跟 iPad 同一份，但沒有在 Mac 上真的拖過）。
- 語音輸入、YouTube 播放、HTML 卡片、筆記本的 PDF 頁。
- 從網路下載後第一次打開被擋下來的那幾步（步驟照 Apple 官方說明寫的）。

**▍沒有做的**

- Mac 和 iPad 同步。做法比較和建議在 [mac-sync.md](mac-sync.md)，等你決定。
- Mac 上改完送回 iPad。
- 「讓 Claude 連進來」在 Mac 版先拿掉，免得跟 iPad 搞混。
- 語音的 AI 整理（要 macOS 26 以上）。Mac 版一律用舊的語音辨識。
- 一次開兩個視窗。
- 介面還是 iPad 的樣子（按鈕大、圓角工具列），沒有另外改成 Mac 的外觀。

&nbsp;

# 給 Claude 看的

&nbsp;

- 設定在 `project-mac.yml`（`include: project.yml`，iPad 的設定沒動）；Mac 專用的程式在 `Sources/MacSupport.swift` 和 `NotebookView.swift` 最後面，都包在 `#if targetEnvironment(macCatalyst)`。
- `.github/workflows/mac.yml` 只在 `proto/mac-app` 推送時跑。`try`：編譯、打開、跑 `ci/scenes-mac.txt`、`ci/mac-mouse.swift` 用真的滑鼠鍵盤事件操作；`package`：通用版、本機簽章、放到 release `proto-mac`。
- 結果看 `ci-mac-results`（編譯錯誤）、`ci-mac-shots`（截圖、`mouse-run.txt`）。
- 加 `-selftest 場景` 執行時，資料放在 `Application Support/Notee-自動測試`，不碰真的筆記。加 `-macshot 檔案` 會把視窗存成圖。
- Mac 上 PencilKit 的「只收 Pencil」擋不住滑鼠，要把畫布的手勢整個關掉（`canvasDrawingAllowed`）。
- 同步的做法比較在 [mac-sync.md](mac-sync.md)。
