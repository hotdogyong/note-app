# CLAUDE.md：筆記 App（note-app）

這份是給 Claude Code 讀的工作說明。每次開新的對話都會先讀這裡，請照做。
最後整理：2026-12-24（從 claude.ai「筆記軟體」專案的 Cowork 對話搬過來，那時做到 v12.15.13）。

## 1. 這是什麼

- 使用者（物理系大四，準備 2027-01 底的研究所考試）自己的 iPad 筆記 App，用來取代 GUGA。程式全部由 Claude 寫，使用者只會基本的 C。
- Swift 6（嚴格並行檢查）、UIKit＋SwiftUI、PencilKit、PDFKit、Vision。iPadOS 26，部署目標 iOS 26.0。
- 用 XcodeGen 產生專案（`project.yml`），在 GitHub Actions 的雲端 Mac 編譯（repo：`hotdogyong/note-app`），使用者用 Sideloadly 裝 `.ipa`。
- **這台 Mac（MacBook Air A1932，8 GB、128 GB）最高只能到 macOS Sonoma，跑不了 Xcode 26，不能在本機編譯。** 一律推到 GitHub 讓雲端編譯。Mac 的硬碟也很滿，不要在本機產生大檔案（不要裝 Xcode、模擬器、大型套件）。

## 2. 跟使用者講話的方式

- 一律繁體中文、台灣用語。專有名詞第一次寫「中文（英文）」。
- 結論先講。一次問很多事：開頭每題幾句話給結論，再依序詳細說明。
- 標題用不編號的 `#`，標題下面空一行放 `&nbsp;`，內文和下一個標題之間也空一行。標題下要再分重點用獨立一行的 `**▍小標**`。
- 回答要完整、不要精簡；但不要寫重複已經說過的填充句。分塊、分層寫，他比較快懂。
- 不要盲目附和；他說的不對、或做法有問題，要直接講。
- 他打字多半用鍵盤；介面上的東西多到放不下時一律要可以滑。
- **外觀、互動以 GUGA 為標準**（他會傳 GUGA 截圖）。他很在意醜、動畫不順。
- 他覺得每版都要用 Sideloadly 裝很累：**一版多做一點，自己在模擬器看過、修好才請他裝**。只說「已經做好」之前一定要真的編譯成功、看過截圖。
- 做不到、不確定的地方要老實講；實機才測得出來的（Pencil 手寫、手勢衝突、順不順）要明講請他測哪幾項。

## 2.5 開始一版之前

- 看使用者 Notion 的「軟體／Notee」頁下面的「Notee 工作表」：誰在做什麼、會動到哪些檔案；別人「正在做」的先不要碰。做完更新那一列和頁面上的「現在的狀態」。網址不寫在這裡（repo 是公開的）；只看、只改這幾頁，不要讀使用者其他的 Notion。給其他 AI 的入口是 `AGENTS.md`。

## 3. 硬性規則（一定要遵守）

- **GitHub 權杖不可以寫進任何檔案**（包括這個 repo、設定檔、腳本）。用 `gh auth login` 存在 Mac 鑰匙圈裡的登入就好。
- 不要做任何依賴 iCloud 的設計（他的 iCloud 滿了）。App 的資料存在「我的 iPad／筆記軟體」。
- 使用者的 email 不能送到任何外部服務。
- 不能刪使用者的資料或檔案，除非他明確要求。舊的安裝檔留著。
- 不要繞過網路、權限的限制。
- 推到 `main` 之前先自己檢查 diff；commit 訊息用中文簡短寫這次改了什麼。

## 4. 每一版的流程

### 4.1 第一次在這台 Mac 用 Claude Code（只做一次；2026-11-22 已完成，資料夾已是 git、接上 origin）

1. 確認 `gh` 裝好、登入過：`gh auth status`。沒有的話請使用者到 https://cli.github.com 下載 macOS 安裝檔安裝，再跑 `gh auth login`（選 GitHub.com → HTTPS → 用瀏覽器登入）。
2. 這個資料夾原本**不是** git 資料夾（以前靠 `tools/watch.sh`＋`tools/sync.pl` 用權杖上傳）。改成 git：
   ```
   git init -b main
   git remote add origin https://github.com/hotdogyong/note-app.git
   git fetch origin main
   git reset --mixed origin/main      # 只改 git 的紀錄，不動檔案
   git status                          # 看本機比 GitHub 多改了哪些（v12.15.13 的日誌面板還沒推）
   ```
   確認 `git status` 列出來的差異合理再 commit、push。
3. `.sync/`、`tools/watch.sh`、`tools/sync.pl` 是舊的上傳方式，先留著不要刪（Claude Code 不能用時的備案）。

### 4.2 改版本號

- `Sources/ContentView.swift` 的 `let appVersion = "v12.x.y"`
- `project.yml` 的 `MARKETING_VERSION: 12.x.y`
- 兩個要一起改。**有新功能就跳中間那一碼（12.17.87 → 12.18.0 → 12.19.0），只修問題才加最後一碼（12.18.0 → 12.18.1）**（使用者，2026-12-31：最後一碼加到 87 了還不跳）。

### 4.3 編譯

- `git push origin main` 會同時跑兩個 workflow：`build`（真機的 ipa）和 `sim`（iPad 模擬器截圖）。
- 看進度：`gh run list --limit 4`、`gh run watch <id>`。一次約 3～4 分鐘，模擬器約 6～12 分鐘。
- 編譯錯誤：`git fetch origin ci-results && git show origin/ci-results:errors.txt`（`status.txt` 有對應的 commit）。
- **先在分支上編譯、測試，最後才推 main**（v12.17.69 起，改很多的時候用）：開 `wip/12.x.y` 分支推上去只會跑 `check`（只編譯，約 2 分鐘），結果在 `ci-wip-errors` 分支（`status.txt` 的 commit 是這次、`status=0` 才算成功；`gh run list` 顯示 success 不代表編譯成功）。
- **推之前先在這台 Mac 檢查型別**（v12.17.86）：`tools/typecheck.sh PenInk PenBox`（改了哪幾個檔就給哪幾個）。命令列工具附的 SDK 裡有 Mac 版的 UIKit，不能編 App，但名稱打錯、型別不對、並行檢查都抓得到；第一次約 4 分鐘，之後約 4 秒。哪些錯誤不用理寫在檔案開頭。
- **commit 的身分**：repo 是公開的，用 `git -c user.name=Yuan -c user.email=100113296+hotdogyong@users.noreply.github.com commit …`，不要用這台 Mac 的 git 設定（那是使用者的 gmail）。這個 repo 的 `.git/config` 2026-12-24 已設成隱藏信箱；新 clone 的資料夾要自己再設。
- **2026-12-24 改寫過整個歷史**（把 gmail 和名字拿掉）：更早的 commit 編號全部換了，對不上是正常的。改寫前的備份在 `../repo備份-改寫歷史前-20261224.bundle`，裡面有 gmail，只能留在本機，**不可以把舊歷史推回去**。
- 偶爾會是 GitHub 自己的問題（例如「Upload full log」失敗但編譯成功）：看 `gh run view <id>` 每一步的結果再判斷，必要時重跑 `gh run rerun <id>`。
- 等結果、檢查安裝檔的腳本（v12.17.84）：`tools/waitfor.sh <結果分支> <commit> [<結果分支> <commit> …]`（一個程式可以等好幾批，不要每批各開一個）、`tools/ipacheck.sh 12.x.y`（下載、驗 zip、版本、語音程式庫）。
- 雲端機器偶爾整台停住：`progress.txt` 停在「先開一次，登記 149 個不要開的服務」超過 15 分鐘就 `gh run cancel`、重開（不是 App 的問題）。
- 先在分支上試出實機版（v12.17.86）：`gh workflow run build.yml --ref 分支`，安裝檔放在那次工作的附件（`gh run download <id> -n NoteApp-ipa`），不會動到 GitHub 上的最新版。
- 出安裝檔之前 `tools/appcheck.sh` 會檢查編好的 App（v12.17.86）：語音程式庫有沒有包進去、主執行緒的堆疊是不是 4 MB、畫面的型別有沒有包超過 50 層（`tools/typedepth.py`，可以直接給它 .ipa）。沒過就當作編譯失敗（status=66，原因在 `errors.txt`）；過了的層數在 `ci-results` 的 `tail.txt` 最後面。
- 安裝檔：`gh release download latest -p NoteApp.ipa -O ../安裝檔/NoteApp-v12.x.y.ipa --clobber`（`安裝檔` 資料夾在這個 repo 的上一層；舊的不要刪）。

### 4.4 模擬器截圖（自動測試）

- 場景清單：`ci/scenes.txt`，一行一個。**第一個是暖機，截圖常常不準，放 `board` 當第一個。** App 的主執行緒真的跑了 16 秒會印「畫面好了」才截圖；有結果文字的場景（清單在 sim.yml）等到 `[場景結果]`。新加會印結果的場景要把名字加進 sim.yml 那個清單。
- **分批同時跑**（不用推 main）：`gh workflow run sim.yml --ref wip/12.x.y -f batch=a -f scenes="board inkheavy"`，每批一台機器；結果在 `ci-shots-<批>`，邊跑邊傳的在 `ci-live-<批>`。批次名稱只能用小寫英文、數字；`-f device="iPad (A16)"` 可以選哪一種 iPad。一批放 5～6 個場景，最多 5 台同時跑。
- **雲端機器很慢的原因**（2026-12-24 查到）：只有 7 GB 記憶體，模擬器剛開機時一堆系統服務把它塞滿，負載 300～500、整台停住好幾分鐘。sim.yml 先開一次模擬器、用 `launchctl disable` 登記 149 個用不到的服務（`ci/quiet.py` 列的），關機再開：正在跑的從 130 幾個變 48 個（`simctl boot --disabledJob`、開機前自己寫設定檔都沒有用）。看 `progress.txt`、`services.txt`、`top-quiet.txt`。`crash-AppIntentsLiveEntityService-*`、`crash-intelligencetasksd-*` 是模擬器系統服務的，不是我們的 App。
- **編譯和跑場景在兩台不同的機器**（2026-12-31，sim.yml 的 `build`、`sim`）：同一台編完正式版記憶體就快滿了，接著開模擬器更容易整台停住（那天六台 Release 全部停住、十台 Debug 停兩台）；Release 預設兩種處理器都編，現在只編 arm64。全新的機器偶爾還是會停住：`gh run cancel <id>`，等它真的結束（要幾分鐘）再 `gh run rerun <id> --failed`，只重跑場景那一段、不用再編譯。前面約 10 分鐘在編譯，那段時間沒有 `ci-live-*` 是正常的。
- 場景的文字結果看 `<場景>.launch.txt`（`SelfTest.show` 會把整段印出來），不用從截圖認字；有 `crash-*.txt` 就是閃退了。
- 截圖在 `ci-shots` 分支：`git fetch origin ci-shots`，再用 `git show origin/ci-shots:<場景>.jpg > /tmp/<場景>.jpg` 拿出來看（要看圖就讀那個檔）。`status.txt` 寫是哪個 commit 的。
- 場景的程式在 `Sources/SelfTest.swift`：`run()` 依場景名稱建好筆記本或白板，`notebookOpened(view)` 打開後做事；`SelfTest.show(text)` 會在畫面上顯示一段結果文字（截圖看得到）。`SelfTest.sceneDone` 防止浮動視窗裡的筆記本又觸發一次。
- 現有場景（挑相關的放進 scenes.txt）：board、notebook、home、pinhome、logbook、notetools、textsel、cardtitle、pagepos、undoink、clip、winsplit、winfull、pills、tidytree、textzone、importdoc、subboard、linkedit、texttidy、textlinks、textstyle、markdown、cards、outline、pdfoutline、boardimage、manypens、frame、tiles、tilestore、tiledboard、collapsed、strokesN（例如 strokes66000）；v12.17.69 加的：inkheavy（8000 筆，選幾百筆移動、複製、刪除、上一步）、pageflip（120 頁快速翻頁）、pdfink（PDF 頁螢光筆分層）、filesafe（檔案壞掉、存不進去）、zoom300、cardperf（卡片封面）、boardimage（一次放 14 張大照片）。
- `googleset`（設定裡備份那一段）、`googlefull`（雲端空間不夠的提示，v12.17.72）、`googlelogin`（真的按登入，看跳出什麼；v12.17.70）。
- `tallbox`（v12.17.74：太高的排版舊做法和新做法、貼上很長的內容、滑、開關、調高度、匯出）、`tallbar`（選取時的工具列）。
- 語音（v12.17.70）：`voicefile`（`ci/voice/*.flac` 餵進去走完整段流程；workflow 會先下載小模型，要手動分批跑：`-f scenes="board voicefile"`）、`voicemodel`（設定裡的模型）、`voiceask`（第一次按麥克風的詢問）、`voicewords`（語音詞庫的畫面）、`voicemath`、`voicepolish`、`voice`。模擬器會跳麥克風權限的詢問、擋住後面的場景，所以測試一律不要真的開麥克風。
- 寵物（v12.17.71）：`pet`（首頁：站的位置、點得到後面、走路、泡泡）、`petnote`（筆記本：寫到旁邊跑開、走回來、拿一頁複習）、`petpage`（設定頁）、`petnet`（真的從 petdex 下載那幾隻，只印文字）。番茄鐘（v12.17.73）：`petclock`（整輪：暫停、多 5 分鐘、念完、休息、目標、變熟）、`petclocknote`（筆記本裡）、`petlog`／`petmood`（日誌的讀書時間、心情）、`petplay`（丟球、餵點心、猜拳）、`petstudy`（設定頁）、`petmusic`（選歌單的畫面；真的放音樂只能實機測，模擬器沒有音樂資料庫）；v12.17.74：`petaway`（番茄鐘念到一半離開）、`petsong`（選歌單的選單）、`pettone`、`petcut`（提示音、剪一段）、`petduo`（兩隻、丟球折返換幾次動作、對話）、`petgift`、`petxmas`、`pethide`、`petlaser`、`petwear`、`petbag`、`petphoto`、`petchat`、`petdiary`、`petdrag`（首頁拖曳的判斷，叫同一套程式，真的手指只能實機測）、`pettuck`（筆盒縮到角落）；時間用 `StudyCenter.testSkip` 往後撥，不用真的等。**截圖分支是公開的，畫面上只能用 `PetSelfTest.ghost` 畫的小幽靈，不可以出現 petdex 的圖。**
- 從備份還原（v12.17.75，`RestoreSelfTest.swift`）：`restore`（真的備份 → 改掉、刪掉 → 放回一本、放回白板、壞掉的 zip、整份解開，逐檔比對）；`restoreswap restoredone restoreback`（**要照這個順序放在同一批**：真的關掉 App 重開換上去、再換回來）；`restorepage`、`restorebook`、`restorebusy`（畫面）。
- 效能要跟上一版比時，不要只看一兩次的數字（v12.17.75 差點誤判 .74 變慢）：雲端機器每次差很多。做法：從 main 開一個 `wip/diag-…` 分支放同一段測試，兩版同時各跑兩批以上，同一次測試裡多量幾次（`bigboard` 的「縮放完最久的一格」）；捲動的第一格是前面縮放才畫上去的，另外列。比完把那個分支刪掉。
- `airy`（v12.17.77：寬鬆的排版）。
- `tallstyle`（v12.17.78：方塊的底、長方塊自己的預設，用匯出的像素看格線有沒有遮住）、`tallpanel`（同一套，最後打開卡片樣式面板）。
- 匯出（v12.17.79）：`exportrun`（真的匯出再讀回來逐項檢查）、`exportpanel`、`exportpick`（面板）、`exportboard`（白板匯出＋面板）；`tuckanim`（筆盒收起來的動畫，放慢 20 倍拍幾格）。
- 影片（v12.17.80，影片都是程式畫的）：`movie`（放進來、同一部一份、直的、播不了的、拖進來、播放、時間戳記、壓小、取消、備份 zip 不含影片、從備份拿回來、壞的不收）、`movielook`、`movieask`、`moviepage`、`moviebusy`（畫面）。
- 選檔畫面（v12.17.84，`BrowserSelfTest.swift`）：`browser`（圖示）、`browserlist`、`browsercolumns`、`browsergallery`、`browsermove`、`browserjump`、`browserfiles`、`browserpick`（沒有大綱的選章）；`backupbusy`（一直存檔、刪檔的時候真的備份）；`winover`、`winovertabs`（浮動視窗拖到最上面）；`undojump`（上一步每一格都拍，看沒動到的筆跡有沒有變，舊新做法各跑一輪）。
- `samename`（v12.17.76：筆記本、白板、資料夾同名）。
- **模擬器的主執行緒跟 iPad 一樣只給 1 MB**（v12.17.86，project.yml 的 `-stack_size`；以前是系統預設的 8 MB，v12.17.84、.85 在實機一打開就閃退，模擬器全部是好的）。每個場景的文字結果都會印「堆疊最多用到幾 KB」，超過 iPad 平常的六成就算不對；App 不見了會印「不對：App 不見了（閃退）」。
- `plain`、`plain2`…（v12.17.86）：照使用者平常的開法打開（不給 `-selftest`，`SelfTest.scene` 是 nil），會真的回到前一個場景開著的那一本、記耗電、排自動備份。要接在 `notebook`、`winsplit` 這種場景後面。`plaindie`（打開後假裝閃退）緊接著 `plainhome`：這次要先停在首頁。**每一版推 main 之前都要跑一次 `board notebook plain winsplit plain2 plaindie plainhome`（`-f config=Release`，跟裝到 iPad 的一樣）**。不截圖（會出現網路上抓的寵物）。
- 效能、耗電（v12.17.85）：`petpower`（同一張很滿的白板：停著、寫、捲、縮放、關掉再打開、首頁停著，每段用掉幾毫秒處理器、畫面系統花多少、背景做了什麼，最後 App 自己取樣印出停在哪些函式）、`petlayers`（822 個方塊，遠的藏起來前後）、`petsleep`（寵物站著、睡著的時候真的有停）、`textsame`（同一串動作，舊新做法排出來的位置、像素要完全一樣；不一樣時會列出是哪幾個方塊、哪一種做法造成的）、`screenset`（設定裡的「螢幕」「省電」）、`undospin`（寫過一筆之後放著要真的閒下來；上一步、重做的按鈕；關掉筆記本之後畫面要放掉）、`inkrec`（系統背景的手寫辨識關掉省多少，前面列出系統的方法名單）、`inkpen`（假的 Pencil 真的寫 24 筆：筆數、上一步、橡皮擦、存檔）、`inkback`（上一步、重做、刪掉、搬走、換過新畫布、便利貼之後再寫一筆：收回的筆跡不可以跑回來）。比快慢一律用 `-f config=Release -f device="iPad (A16)"`，兩版各跑兩台以上。要在 iOS 27.2 的模擬器上跑：`-f device="iPad mini (A20 Pro)"`（只有 27.2 有這一台）。
- 左下角「收起視窗」（v12.17.85）：`windock`（那一排多一顆、少一顆的動畫）、`wintuck`（視窗縮進按鈕、從按鈕長出來），都是放慢拍連續幾格；最後看關掉白板之後畫面有沒有放掉。
- `winflag`（v12.17.85：視窗全螢幕、分屏、四種寬度，上面那一排放得下的有沒有旗子、匯出）。
- `copypage`（v12.17.85：縮略圖 ⋯ 的「拷貝這頁」：拷貝後把原頁改掉再貼、上一步、課本頁、旁頁、貼到別本、存不進去、原本那一本刪掉、剪貼簿的圖；最後把真的選單打開給截圖看）。動到 `Store.cloneRows`、`transferRows` 要跑它加 `sidemove`、`filesafe`。
- `groupmini`、`groupminiview`（v12.17.85：整組照片縮成一張小圖）。
- 套索、文字換顏色（v12.17.87，`ColorSelfTest.swift`）：`lassocolor`（假的手指按顏色鈕，再按色格、自訂顏色；一次上一步筆跡和方塊一起回來；打字中換；停四邊時工具列有沒有壓在筆盒底下）。
- 筆盒用滑的（v12.17.87）：`penstrip`（十支筆，直放、橫放：真的滑、點看得到的那一支、長按換順序、工具那一段；百分比的位置；旗子的長按）。
- 顏色鈕（v12.17.86，`PenInkSelfTest.swift`）：`pencolor`（假的手指真的點、按住滑、拉、打斷；五個顏色；縮在角落；換一本；用假的 Pencil 寫一筆看顏色；整排拿出來、收回去放慢拍幾格）、`pencolordock`（筆盒停四邊、十二個顏色，左下角的百分比有沒有讓開）、`pencolorpick`（挑顏色的視窗、筆的設定）、`pencolorwide`（橫放、11 支筆；iPadOS 26 的視窗模式不讓程式轉向，測橫放就把 `window.frame` 撐成 1180×820）。動到筆盒要跑這幾個加 `manypens`、`tuckanim`。假的手指用 `FakePencil.finger`（只有模擬器能用）。
- v12.17.76：`imageboard` 最後多量「捏下去」「放手」主執行緒停多久（舊、新做法輪流，兩個開關 `cullImages`、`spreadTexts`）；`tallbox` 測點一下才滑。
- 收進子白板、虛線（v12.18.0，`StashSelfTest.swift`）：`stash`（假的手指按工具列、填名稱；兩邊逐項核對、上一步、重做、存不進去、裡面寫過新的、裡面少了東西、改名、存檔讀回來）、`stashlook`（縮進標籤的動畫放慢拍幾格）、`stashmany`（1000、3000、8000 筆，主執行緒停多久；用 Release）、`stashask`（問名稱的小視窗）、`stashtag`（選取小標籤的工具列）、`stashclip`（主白板和浮動視窗互相剪貼，連線也帶著）、`inkdash`。動到 `BoardStash`、剪貼、連線、`PKStroke` 重建的地方都要跑，加 `subboard cards linkdrop inkback fracmerge selresize`。
- 收起來（v12.19.0，`PackSelfTest.swift`）：`pack`（選單、問名稱、存檔讀回來、假的手指點開、點旁邊收、攤回逐項核對、上一步、重做、搬走再攤、拷貝兩份、貼到別張白板、收進子白板、改名、捷徑）、`packlook`（動畫放慢拍幾格）、`packopen`（停在打開的樣子，有很長的方塊）、`packmenu`、`packmany`（1000、3000、12000 筆，主執行緒停多久；用 Release）。動到 `BoardPack`、`ImageBox`、剪貼要跑，加 `stash stashclip cards subboard`。
- 舊版相容（v12.20.1，`PackDiskSelfTest.swift`）：`packdisk`（假裝舊版存過、搬過、改名、刪掉、圖檔壞掉、抄到別本、歷史版本）；真的裝舊版：`gh workflow run sim.yml … -f old=<舊版的完整 commit> -f scenes="board packsave @old oldlook @new packback"`（`@old`、`@new` 換著裝、資料留著；舊版裡做什麼寫在 `ci/oldlook.swift`，只能用舊版也有的東西）。要給完整的編號：v12.17.87＝4521d9cb9e2fa0808d3cd1c1a158c4c702b5c513、v12.18.0＝dd0c9e74025ca26084b0c5b27ae23fd6e037ad66、v12.20.0＝29673d5e85f4477c120e1e2212c36024223deac0。動到存檔格式就跑。
- `tabswap`（v12.19.0：兩張白板換來換去，右下角的把手有沒有亂跑，舊的做法也量一次）、`invert`（反相五種顏色、彩色照原本的，照算的顏色核對；點、長按）。`windock` 多量「放開手指到按鈕有反應」幾毫秒。
- 筆跡是誰的（v12.20.0，`InkTieSelfTest.swift`）：`inktie`（先有筆跡再放方塊、後來寫的才跟著；螢光筆、假的 Pencil、橡皮擦、「筆跡」鈕、打字變長、上一步、存檔、以前的方塊、Claude 改位置）、`inktiecopy`（套索搬、複製、剪貼、收起來再攤回、切開、只搬筆跡）、`inktiephoto`（拖、放大、一組、刪掉、縮小再放回）、`inktielook`（停在拖到一半，亮起來）、`inktiebar`（工具列）、`inktiemany`（3000、12000 筆，選取停多久；用 Release）。`linkcolor`（連線的預設顏色、面板）、`textalign`（文字方塊對齊，最後手指按著截圖看線）。動到拖曳、剪貼、收起來、區塊搬動要跑前三個，加 `inkmore imageink pack stash stashclip`。
- 筆跡沒畫出來（v12.20.2，`InkGoneSelfTest.swift`）：`inkgone`、`inkgonepdf`（各約 3 分鐘；最後假裝畫布沒畫，看它自己換畫布救回來，也量檢查一次停多久）。動到畫布、換畫布、筆記本的捲動縮放要跑，加 `undojump inkback`。
- `inkcut`（v12.20.4，`InkCutSelfTest.swift`；約 2 分鐘）：縮小時按上一步、換了新畫布之後右邊和下面有沒有少（舊的順序也跑一次）、寫完馬上縮放 16 輪、故意讓系統漏畫看救不救得回來。動到換畫布、縮放、`InkWatch` 要跑，加 `inkgone inkgonepdf undojump inkback`。
- 新功能盡量加一個場景，把要看的狀態直接做出來（例如畫面右下角放一張縮圖看匯出的樣子）。

### 4.5 做完一版

1. 確認編譯成功、截圖看過、有問題的修好。
2. 下載 ipa，改名 `NoteApp-v12.x.y.ipa` 放到 `../安裝檔/`。
3. 更新這份 CLAUDE.md 的「目前狀態」。
4. 跟使用者報告：照第 2 節的格式，講做了什麼、怎麼用、要他實機測哪幾項。

## 5. 程式在哪裡（Sources/）

| 檔案 | 內容 |
|---|---|
| `ContentView.swift` | 版本號、首頁外框（側邊欄、釘選區、分頁列 `NotebookTabBar`、日誌面板的位置、空間不足提醒）、檔案清單說明 |
| `LibraryModel.swift` | 資料夾、筆記本的清單、排序、釘選、改名規則 `uniqueNames`、匯入、分頁 |
| `LibraryViews.swift` | 首頁的格子、長按選單、新增選單 |
| `Models.swift` | 資料結構：`NotePage`、`PageRow`、`TextBox`（含便利貼、跳轉捷徑）、`ImageBox`、`PageClip`、`ClipSync`、`PageJump` |
| `Store.swift` | 存檔讀檔、資料夾路徑、歷史版本、`transferRows`（搬／複製頁到別本）、存檔失敗回報 `reportWriteFailure`、`freeSpace` |
| `NotebookEditor.swift` | 筆記本外框（SwiftUI）：工具列、浮動視窗、分屏全屏、各種 sheet、`NotebookModel` |
| `NotebookView.swift` | 筆記本／白板本體（UIKit，最大的檔案）：捲動縮放、手勢、文字方塊、圖片、剪刀、圖釘、區塊、套索、便利貼、捷徑、選取 PDF 文字、反相 |
| `PageViews.swift` | 一頁：`NotePageView`（畫布、PDF、文字、圖片、連線、剪去白板的框、反相層、文字選取層）、`PageRenderer`（匯出、縮圖）、`PDFStore`、`Thumbnail` |
| `TextAndImage.swift` | `TextBoxView`（含便利貼手寫畫布）、`ImageEditorView`、`TextBar`、`MathRenderer`（KaTeX） |
| `TextLinks.swift` | 文字方塊外框樣式、方塊之間的連線、一鍵整理的面板 |
| `Movies.swift`、`MovieImporter.swift`、`MoviePanel.swift`、`MovieCloud.swift` | 自己的影片（v12.17.80）：檔案放哪裡、壓小、卡片的圖；從相簿、檔案、拖進來（一部一部排隊、進度膠囊）；浮動播放視窗；雲端一部一份、拿回來、設定 → 影片。測試在 `MovieSelfTest.swift` |
| `BoxReel.swift` | 很長的文字方塊固定高度、點一下在裡面滑（v12.17.74、.76） |
| `BoardCards.swift` | 白板上的筆記本卡片 `CardCover`、浮動視窗 `BoardWindowView`／`BoardWindowsLayer`；收起視窗的動畫 `WindowTuck`／`TuckFlight`（v12.17.85） |
| `BoardStash.swift` | 套索「收進子白板」（v12.18.0）：抄到新的子白板 → 從磁碟讀回來核對 → 才從外面拿掉；上一步、重做；名稱小標籤（`ImageBox.slim`／`isTag`，圖是 `CardCover.tag`）；縮進去的動畫。測試在 `StashSelfTest.swift` |
| `BoardPack.swift` | 套索「收起來」（v12.19.0）：內容記在小標籤裡（`ImageBox.pack`，跟白板同一個檔），點一下在旁邊浮出來看 `PackPeek`（只能看；長方塊整個攤開 `PackLayout`），攤回白板 `unpack`。測試在 `PackSelfTest.swift` |
| `PackPicture.swift` | 收起來的東西在檔案裡的樣子（v12.20.1）：攤開的圖＋藏在圖檔後面的內容，舊版看得到、存過也拿得回來 |
| `InkTie.swift`（規則，不碰畫面）、`InkTieView.swift` | 筆跡是誰的（v12.20.0）：方塊、照片記住什麼時候放在這裡（`ImageBox.tie`／`TextBox.tie`），之後寫的才跟著走；拖的時候亮起來、工具列的「筆跡」鈕。測試在 `InkTieSelfTest.swift` |
| `PageInvert.swift` | 頁面反相（v12.19.0）：五種顏色 `InvertStyle`、彩色照原本的、工具列的按鈕（點＝開關、長按＝清單）。測試在 `InvertSelfTest.swift` |
| `BoardMarks.swift`、`BoardSettings.swift` | 白板的圖釘、區塊；白板設定面板 |
| `BoardTileStore.swift`、`BoardTileCheck.swift` | 白板分區儲存 |
| `PenBox.swift` | 筆盒（停靠、收起、切換筆盒） |
| `PenInk.swift` | 一支筆好幾個顏色（v12.17.86）：常用顏色照筆的編號存在 `penBoxInks`（每一本都一樣）、筆盒的顏色鈕 `InkButton`（點、按住滑、整排拿出來、收回去）、挑顏色 `PenColorsView`。測試在 `PenInkSelfTest.swift` |
| `PenStrip.swift` | 筆盒裡用滑的那一段（v12.17.87）：直接看得到六支筆、三個工具，後面還有就露出一截、淡掉；長按換順序的手勢 `PenHold` |
| `ColorPanel.swift` | 換顏色的面板（v12.17.87）：套索、文字工具列共用；筆盒裡的顏色＋筆設定的色格＋自訂＋色碼 |
| `StrokeTools.swift` | 選取框、變形、圖形校正 |
| `InkDash.swift` | 一筆的樣子：實線、虛線、點線、一點一劃（v12.18.0）：用 `PKStroke.mask` 遮出來，種類記在 `randomSeed`；橡皮擦擦掉的地方換樣子之後照樣空著。跟筆的設定裡的虛線（`DashMaker`，切成很多筆）不一樣 |
| `FrameSnap.swift` | 手畫的框拉直、左上角的缺口留給標題（v12.17.82；可在 Mac 上單獨編譯測試） |
| `StrokeBatch.swift` | 一次改很多筆（刪、移、換色、加）：整頁筆跡只讀一次、只寫一次 |
| `SelectionOutline.swift` | 選很多筆時的外框（先畫成一格一格的再描邊） |
| `InsertMenu.swift` | 長按空白處的一圈按鈕、照片／相機／檔案 |
| `ExportPlan.swift`（只用 Foundation，可在 Mac 上單獨編譯測試）、`Exporter.swift`、`ExportSheet.swift` | 匯出（v12.17.79）：頁數怎麼讀「1-5, 8, 12-」、順序、目錄、換白底的顏色；一頁一頁做（可取消）、進度和分享 `ExportCenter`；面板、外面的選單 `ExportMenuItems`、`QuickExport`。測試在 `ExportSelfTest.swift` |
| `NotebookSheets.swift` | 概覽、搬移／複製頁面（`MovePagesSheet`、`PagePositionPicker`、`WithinMoveSheet`） |
| `PageCopy.swift` | 縮略圖、旁頁、書籤、概覽 ⋯ 的「拷貝這頁」和貼上（v12.17.85）：`PageClipboard` 記下那一刻的內容，貼上時編號全部換新；檔案由 `Store.cloneRows` 複製（搬頁到別本也用它），插進去用 `NotebookView.placeRow`。測試在 `PageCopySelfTest.swift` |
| `PageTools.swift` | 跳轉捷徑的選擇畫面、OCR（`TextRecognizer`、`OCRSheet`） |
| `Logbook.swift` | 日誌面板（照 GUGA 的 My Logbook）、自己寫的日誌條 `LogNotes` |
| `ActivityLog.swift` | 修改紀錄（每天改了哪些頁；只打開看不算） |
| `SelfTest.swift` | 模擬器自動測試的場景（`RemoteSelfTest`：App 自己連自己的區網服務） |
| `RemoteAccess.swift` | 讓 Mac 上的 Claude 透過區網讀寫筆記：服務、配對、API、設定裡的開關（Mac 端 `tools/noteapp.py`） |
| `RemoteTools.swift` | 進階工具：批次 batch、實際大小 measure、放圖 images、搜尋 search、打開跳頁 open、手寫辨識 ocr |
| `PowerLog.swift` | 每分鐘一筆溫度、耗電、處理器、亮度的紀錄；系統每天給的帳；看筆記時螢幕先不要自己變暗 `ScreenAwake`（v12.17.85） |
| `InkWatch.swift` | 停手之後看筆跡有沒有真的畫出來，沒有就補畫、記下來（v12.20.2）：只拍畫布那一層的一小塊。測試在 `InkGoneSelfTest.swift` |
| `StackGauge.swift` | 主執行緒的堆疊最多用到哪裡（v12.17.86）：每個場景都印，`/perf` 的 `stack` 也有 |
| `MainSampler.swift` | 每毫秒看一次主執行緒停在哪個函式，整理成一棵樹：找「停著卻一直在忙」（v12.17.85） |
| `InkRecognition.swift` | 不讓系統在背景把整頁手寫認成文字（用不到、很耗電；v12.17.85）：App 一打開就把畫布「準備辨識」的方法換成不做事，找不到就不動。設定 → 省電 可以關掉 |
| `TextScan.swift`、`TextSizes.swift` | 找數學式一次掃完（只用 Foundation）；量過的字多大記起來（v12.17.85） |
| `ScreenServer.swift`、`PowerSelfTest.swift`、`TextSelfTest.swift` | 自動測試：畫面系統花多少力氣（只有模擬器量得到）、耗電的量法、排版前後逐步比對 |
| `FakePencil.swift`、`InkProbe.swift`、`WindowSelfTest.swift` | 自動測試：假的 Pencil（只有模擬器能用）、辨識開關前後、浮動視窗收起來的動畫 |
| `HTMLCard.swift` | HTML 卡片（貼上 Claude 回覆的 HTML／SVG）：認 HTML、外殼 CSS、排版拍照、浮動視窗 |
| `HTMLStrip.swift`、`HTMLSweep.swift` | HTML 卡片下面的名片（v12.17.81）；刪掉卡片之後清掉沒人用的原始碼 |
| `NoteBrowser.swift` | 選筆記本、白板的共用畫面（v12.17.84）：圖示／列表／分欄／圖庫、側欄、封面 `ShelfCover`、資料夾圖 `FolderArt` |
| `BackupSnapshot.swift`（只用 Foundation） | 備份前先照一份不會再變的（v12.17.84） |
| `Backup.swift` | 備份到選的資料夾（Google 雲端硬碟）：zip、每天自動、匯出一份 |
| `Restore.swift`、`RestorePage.swift` | 從備份還原（v12.17.75）：打開備份看有哪幾本（`BackupReader`）、換編號（`Renumber`，複製筆記本也用）、重開時換上去（`RestoreLaunch`）；操作和畫面（`RestoreManager`、`RestorePage`） |
| `ZipReader.swift`、`RestoreSwap.swift`、`RangeDownload.swift`（只用 Foundation，可在 Mac 上單獨編譯測試） | 讀 zip＋核對 CRC；整份換上去的每一步（換到一半被關掉接得下去、失敗整個退回）；從雲端一段一段下載 |
| `GoogleDrive.swift` | Google 雲端硬碟直接上傳：登入（PKCE）、背景上傳；編號寫在 `builtInClientID`（不是密碼） |
| `VoiceInput.swift` | 語音輸入：麥克風、`VoiceFeed`（轉 16 kHz、斷句、排隊）、黑色膠囊、語音詞庫 `VoiceWords`；沒有新模型時走內建辨識 |
| `VoiceEngine.swift` | 新語音引擎（v12.17.70）：斷句 `VoiceSplitter`（Silero）、`VoiceEngine`（Qwen3-ASR，用 transcribe.cpp 跑）、再聽一次 |
| `VoiceText.swift` | 聽完之後的文字：轉繁體 `HantTable`、同音字改回術語 `SoundIndex`、挑詞 `VoicePick`、兩次聽的合併 `merge`（只用 Foundation，可在 Mac 上單獨編譯測試） |
| `VoiceModels.swift` | 語音模型的下載（背景、可接著下載、核對 SHA-256）、設定畫面、`VoiceGuard`（載入時閃退過就換保守的方式） |
| `VoiceWordsPage.swift` | 語音詞庫的畫面（v12.17.71）：一個一個的小標籤，加、改、刪、復原；資料在 `VoiceWords`（VoiceInput.swift），存檔還是一行一個 |
| `Pet.swift`、`PetSheet.swift`、`PetView.swift`、`PetPage.swift`、`PetTalk.swift`（台詞）、`PetPlay.swift`（球、點心） | 寵物（v12.17.71）：要做的事、動作圖和 petdex 下載（不用 UIKit，可在 Mac 上單獨編譯測試）、畫面上的那一隻和泡泡、設定頁；測試在 `PetSelfTest.swift` |
| `PetFun.swift`（只用 Foundation）、`PetLife.swift`、`PetWear.swift`、`PetPages.swift` | v12.17.74：台詞／對話／圖鑑／節日／日記的內容和規則、PetCenter 的後半（兩隻、出門、躲貓貓、雷射筆）、戴東西（每一格的頭頂由 `PetSheet.tops` 自己找）、日記卡／圖鑑／戴東西／合照／聊天的畫面 |
| `HomeDrag.swift` | 首頁長按拖曳（v12.17.74 重寫）：停一下才讓開、資料夾中間馬上亮、狀態不放 LibraryModel |
| `StudyLog.swift`、`StudyCenter.swift`、`StudyPage.swift` | 番茄鐘、讀書時間、心情（v12.17.73）：資料和算時間（只用 Foundation，可在 Mac 上測）、計時和通知和存檔、設定頁和日誌裡「這一天」那一塊 |
| `ToneMaker.swift`（可在 Mac 上單獨編譯測試）、`StudyTone.swift` | 提示音：轉檔、剪一段、內附的聲音；選鈴聲的畫面（v12.17.74） |
| `StudyMusic.swift` | 番茄鐘放 Apple Music 歌單（v12.17.73）：叫系統的「音樂」App 放（`systemMusicPlayer`），不用登入、不用開發者帳號的 MusicKit；只看得到已加進資料庫的歌單；App 不在前景時停不了音樂 |
| `VoicePolish.swift`、`SpokenMath.swift` | 改口、贅字的規則、需要時才叫 Apple 智慧；口述數學式轉 LaTeX |
| `Vendor/TranscribeCpp/` | transcribe.cpp v0.6.0 的 Swift 介面（原封不動）；編好的程式庫從它的 GitHub release 下載、核對 checksum |

## 5.1 直接讀寫使用者 iPad 上的筆記（v12.17.0 起）

- 使用者在 iPad「首頁 → 設定 → 讓 Claude 連進來」打開，筆記軟體開在前景、跟 Mac 同一個 Wi-Fi。第一次：`python3 tools/noteapp.py pair <iPad 上的 6 位數配對碼>`（找不到就加 `--host <設定畫面上的位址>`）。鑰匙存在 `~/.config/noteapp/config.json`，**不要放進 repo**。
- 查燙、耗電（v12.17.85）：`python3 tools/noteapp.py raw GET "/perf"` 的 `power`（每分鐘一筆：溫度、處理器、亮度、在做什麼；`?power=all` 全部）、`busyWhenStill`（停著卻在忙的時候停在哪裡）、`ink`（背景認字擋掉了沒）；`?stack=5` 當場取樣 5 秒、`?metric=1` 系統每天給的帳。
- 常用：`list`、`current`（現在開著哪本、哪頁、看得到的範圍）、`show <本> --from 3 --to 5`、`image <本> --page 3 -o /tmp/p.jpg`（再讀圖看排版）、`add <本> <json>`、`pages <本> <json>`、`edit`、`delete`、`outline`、`new`。JSON 格式寫在 `tools/noteapp.py` 開頭。
- 座標是頁面座標（A4 595×842；白板是整張大頁面，`current` 的 visible 是畫面看得到的那塊）；`size` 跟工具列上的字級一樣。沒給 x、y 會自動往下排。
- 打開中的那本走畫面改（可以按上一步復原；加頁會清掉復原紀錄）。刪方塊、改別人寫的東西之前先問使用者。
- **一般 Claude（桌面 App 的聊天）也能用**：連接器 `tools/noteapp_mcp.py`（MCP，stdio，只用內建套件；沿用同一把鑰匙），登記在 `~/Library/Application Support/Claude/claude_desktop_config.json` 的 `mcpServers.筆記軟體`（改之前的設定備份在同資料夾 `.bak-20261126`）。工具 notes_list／current／read／image／add_texts／add_pages／edit_text／delete_text／add_outline／new_notebook；使用規則寫在連接器的 INSTRUCTIONS。iPad、網頁版的 Claude 連不到區網，不能用。
- v12.17.1 加的（實務上常用）：`batch`（同一頁一次 delete／update／move（ids 或 rect＋dx、dy）／unlink／add／links，一步上一步；**整排移動、大量修改一律用這個**）、`measure`（畫面上量到的實際大小，數學式排好才算 measured）、`addimage`（Mac 上的 PNG／JPEG）、`search`（文字方塊、大綱、名稱）、`open`（iPad 打開某本、跳到某頁某塊，跳前自動插旗）、`ocr`（手寫變文字，數學式常認錯）。連接器 1.1.0 共 16 個工具。Mac 端逾時 45 秒、逾時不重送。
- v12.17.14 補齊修改（連接器 1.2.0，19 個工具）：PATCH texts／batch update 收 markdown、sticky、folded、url、fixedWidth（數字／false）、branchFolded、fill／fillMode／shape、locked；batch update 的 id 是圖片就改圖（x、y、width 等比例）；batch `group`／`ungroup`（圖片成組）、`updateLinks`（arrow、route、color、dash、側邊）；PATCH／DELETE `/notebooks/{id}/outline/{項}`（改名、parent、page；刪連同底下）；PATCH `/notebooks/{id}/pages/{頁}`（paper、paperColor；白板 pages/1；打開中可復原，`NotebookView.remoteSetPaper`）。GET 的方塊多回 folded、fixedWidth（數字）、url、branchFolded、align、locked；連線多回 arrow、route、color、dash；圖片多回 group、url。
- 方塊寬度用原始字估：有 LaTeX 的方塊在畫面上框會比排好的式子寬一點，要精準就給 width。
- v12.17.64 起 x、y、w、h 讀寫都是外框；measure 沒打開也量得到（MathRenderer 排）；read／measure 可只看一塊範圍；連接器 1.7.0。
- v12.17.66 起可以放 HTML 卡片：`addhtml <本> <檔>`、連接器 1.8.0 的 notes_add_html（html 或 path、page、x、y、width、dark、replace）、notes_read_html；API `POST /notebooks/{id}/html`、`GET /html/{編號}`。

## 6. 踩過的雷（改之前先看）

- **SwiftUI 的一個 `body` 不可以一路接幾十個修飾**（`.overlay`、`.sheet`、`.onChange`…）：每接一個，型別就多包一層，第一次顯示時系統要一層一層解開，一層用掉十幾 KB 的堆疊；iPad 的主執行緒只有 1 MB，`NotebookEditorView` 接到四十幾個就用完，**一打開筆記本就閃退**（v12.17.84、v12.17.85；當機紀錄是主執行緒 `EXC_BAD_ACCESS`、位址在 `Stack Guard`、堆疊裡全是 `decodeMangledType`）。拆成幾段，每段用 `AnyView` 收起來，一段不要超過十個；新加的接在某一段後面。沒有哪一行寫錯，只是再多接一個就爆，所以每一版都要看安裝檔的層數（超過 50 層就不出安裝檔）和「堆疊最多用到」。裝到 iPad 的版本給 4 MB 當保險（build.yml 會檢查；核心的原始碼 `load_main`、`create_unix_stack` 照主程式寫的大小配，iPadOS 沒寫就是 1008 KB），不要靠它。
- **iPad 空間滿了，存檔會失敗**：以前 `try?` 吞掉錯誤，筆跡「重新載入就不見」。現在 `Store.writePending` 失敗會留著記憶體那份、15 秒後重試，並跳警告。存檔相關的程式不可以再用 `try?` 默默吞錯。
- **讀檔失敗不可以當成「空白」**：以前筆跡、筆記本、首頁清單讀不出來就當作空的，接著一存檔就把原本的蓋掉。現在讀不出來的檔案改名留在旁邊（`讀不出來-時間-原檔名`），不會被蓋掉（v12.17.69）。
- **`PKDrawing.strokes` 每讀一次都把整頁筆跡轉成新的陣列**：不要放在迴圈裡，先拿出來放進變數，或用 `StrokeBatch.swift` 的整批函式。
- 等網路、等排版、讀照片這類背景的事做完要放回筆記本之前，先問 `NotebookView.stillOpen()`；舊的畫面存檔會蓋掉重新打開後的改動（`isReplaced`）。背景要用的資料，`await` 回來後要重新拿一次再改。
- 照片縮小、裁剪時 `UIGraphicsImageRendererFormat.opaque` 要照原圖：設成 false 會變成有透明的 PNG，檔案大十倍。匯入照片一律走 `ImageDisplay.importable`。
- SwiftUI 自訂 `==` 的型別（例如 `BoardWindow`）一定要比所有會影響畫面的欄位，不然改了不會重畫（分屏分隔線就是這樣壞的）。
- `@MainActor` 要緊貼在宣告上面；在 `@MainActor` 和 `enum TextPrompt` 中間插東西會讓屬性跑到別的型別上 → Swift 6 編譯錯。
- SwiftUI 的 GeometryReader 座標跟 UIKit 不一樣：在兩邊傳位置用螢幕座標（`frame(in: .global)` ↔ `convert(_, from: nil)`）。
- PencilKit 自己的復原紀錄一律忽略（`NoteCanvas.ignoredUndo`），全部由筆記本的 `history` 記；`committedDrawing` 是上一步的狀態。
- 白板的狀態列藏起來了（`BoardStatusBar`），白板捲動 `scrollsToTop = false`（以前點最上面會跳走）。
- 頁面反相是在頁面上蓋一層白色 `differenceBlendMode`，只是顯示。
- 匯出、縮圖裡的便利貼：展開會擋到課本（看那一塊的像素＋PDF 的字）、筆跡、其他方塊、圖片就畫成小圖示。
- 排好的圖（數學式、Markdown）不可以每個方塊都整張留著：白板 800 多個方塊會吃 4 GB 閃退（v12.17.66）。只要大小就用 `MathRenderer.size`，要圖用 `load(level:)`，離畫面遠的放掉。
- 網頁排版拍照（`takeSnapshot`）一次超過 8192 像素（寬或高）就整張空白，不會報錯：太寬用小倍數、太高分段拍；拍完一定要看是不是空白才能存（v12.17.61、v12.17.74 兩次都是這個）。
- transcribe.cpp 的程式庫是動態的（`CTranscribe.framework`）：安裝檔裡一定要有 `Frameworks/CTranscribe.framework`，不然一打開就閃退（build.yml 打包時會檢查）。
- 語音模型用顯示卡跑，App 退到背景時不可以再送工作：`willResignActive` 先 `pause()`，回來再從那一句重聽。顯示卡出過一次錯，那個模型就一直是壞的，要整個重新載入。
- transcribe.cpp 聽 Qwen3-ASR 時，一句聽到一半不能中斷（`CancellationToken` 只在每次開始前看一次）：畫面不可以等它，按第二次「完成」就先收掉膠囊、用即時字頂著（`VoiceInput.hurry`）。
- 換麥克風（接耳機）時 `AVAudioEngine` 要整個換新的，不然會拿舊麥克風的格式去裝、直接當掉；而且不可以在 `AVAudioEngineConfigurationChange` 的通知裡面直接拆掉它（官方說會卡死），要換一拍。
- 整份還原不可以在 App 開著的時候換檔案：寵物、番茄鐘、詞庫的資料在記憶體裡，下次一存就把還原好的蓋掉。一定要在 `MyApp.init` 最前面換，換好才建 `LibraryModel`。
- 從備份放回一本，頁面、PDF、大綱的編號要全部換新（`Renumber`）：App 用編號找筆跡檔，沿用舊編號會跟現在那一本搶同一個檔案。讀備份裡的 notebook.json 不可以用 `Store.loadNotebook`（會把頁面登記走）。
- 「Documents/Inbox」是系統的，App 搬不動，整份搬東西時要跳過（`RestoreSwap.skip`）。
- 語音的詞庫不可以整份給模型：275～300 個詞一次給，一句慢十倍、一般的句子變差；每句只挑用得到的（`VoicePick`）。
- 這台 Mac 不能編整個 App，但只用 Foundation 的檔案（VoiceText、SpokenMath…）可以用 `swiftc` 編來測；直接編會報 `redefinition of module 'SwiftBridging'`，要用 `-vfsoverlay` 把重複的那個 modulemap 蓋成空的。
- 首頁拖曳：碰到就換位置會讓資料夾一直從手指底下跑掉（看起來在閃）；一定要停一下才讓開，而且拖曳的狀態不可以放在 `LibraryModel` 的 `@Published`（每變一次整個首頁、側邊欄重畫）。
- 影片檔不可以放進 `Store.dir`（我的 iPad／Notee）：每天的備份整份壓 zip、雲端留 7 份，影片會重複傳 7 次、也要多一份暫存空間。放 `Application Support/影片`，只有名稱長度的小檔跟著備份。背景上傳影片是從原檔直接傳，**傳完不可以刪**（zip 那條路會刪）。
- 寵物追會動的東西：目標、站哪一邊在出發時就決定，不要每一格重算方向（球快停時會左右來回換動作，看起來跳針）。
- **新的 `PKCanvasView` 一定要先設縮放、再設大小**（min、max、`zoomScale` → `frame` → `contentSize`；用 `placeCanvas`）：反過來的話，系統把縮放後的寬高當成整頁的寬高，縮到 84% 就有右邊、下面各 16% 不畫，資料都在，要等下次倍率改變才會好（v12.17.45～v12.20.3 按上一步之後筆跡「不見」就是這個；白板的畫布跟整頁不一樣大，不會）。這台 Mac 就能重現：Mac Catalyst 的小程式不用視窗，讀 `_pageView` 的 `bounds`。iPad 模擬器上也重現了（`inkcut`：舊的少 87／279 筆，再縮放就回來）。放筆跡的時機也有關係：舊的做法是先放筆跡、再設內容大小才會錯。
- 測試裡拿「舊的做法」來比時，要跟舊版一行一行對過：v12.20.4 第一次寫的舊順序跟 v12.20.3 差一行，剛好不會錯，差點以為原因找錯。測換畫布時也要先關掉自動補救（`InkWatch.paused`）。
- 切掉的地方先量在頁面的幾點、跟頁寬 × 倍率比，再猜原因：v12.20.4 一開始以為是系統漏畫一格，量了切口 497.5（＝595 × 0.838）才知道是尺寸算錯。
- 換 PencilKit 畫布（上一步）：新的那張模擬器上要 1.3 秒才畫好，太早拿掉舊的 → 整片筆跡不見一下；新畫布上的 `canvasViewDidFinishRendering` 沒有等到過，不能靠它。直接在原本那張上換 `drawing` 不會閃、0.1 秒內就變；清殘影的新畫布等停手才在底下準備（`refreshCanvasWhenIdle`，v12.17.84）。
- 壓整個資料夾要好幾分鐘，這期間 App 照樣存檔，壓到一半檔案被換掉就整個失敗：先用 `BackupSnapshot` 抄一份（APFS 複製，不佔空間）再壓。
- 黑底 `.ignoresSafeArea(edges: .top)` 的東西放在浮動視窗裡，視窗靠近螢幕上緣時黑底會往上長、蓋住上面的東西，也會把觸控吃掉。
- 自動做的大工作（備份）失敗了要隔很久才再試：以前每次打開 App 就把整個資料夾重壓一次，iPad 又熱又耗電（v12.17.85 改成 6 小時後；做到一半被關掉的 1 小時後）。
- 會重複的動畫掛著就一直耗電，停在同一格也一樣；做完的動畫系統要等下一次畫面有變動才拿掉，要自己 `removeAnimation`（寵物做完一輪就拿掉、停幾秒再做一輪）。
- 上一步、重做的按鈕不可以聽 `NSUndoManagerCheckpoint`：問 `canRedo` 自己就會發一次，收到又去問，寫過一筆之後主執行緒一直空轉（v12.9.6 到 v12.17.84 都有，iPad 發燙的主因）。`removeAllActions()` 不發通知，清掉紀錄一律用 `clearHistory()`（v12.17.85）。
- 被取消的 `Task` 裡 `try? await Task.sleep` 會馬上回來：`while` 迴圈一定要看 `Task.isCancelled`，不然主執行緒一直空轉。
- 每一格、每次重排都會叫到的地方不要用 `String.contains("…")`（很慢）、不要重複量同一段字：用 `TextScan`、`TextSizes`。
- 本機的 `main` 常常是舊的：看這一版改了什麼用 `git diff origin/main`。
- 模擬器沒有 Pencil，但可以用 `FakePencil.write`（v12.17.85）做假的觸控照系統的順序送進 App，PencilKit 會真的收成一筆。寫不進去時叫 `FakePencil.choose`，會一步一步印出卡在哪裡、自己換別的送法。兩個一定要的：觸控要交給「真的掛著寫字手勢的那一層」（`drawingGestureRecognizer.view`，不是 hitTest 到的）、要用視窗自己的事件（`_touchesEventForWindow:`）。壓力、傾斜、手感還是只能實機測。
- PencilKit 會在背景把看得到的筆跡一直拿去認字（給備忘錄搜尋手寫用的），停著都吃半顆核心，沒有公開的開關：`InkRecognition` 把 `PKAttachmentView _initializeRecognition…` 換成不做事（擋 `PKRecognitionController`、`PKDrawing` 的方法沒有用）。iPadOS 改版後 `/perf` 的 `ink` 寫「找不到」、或設定 → 省電 那一排不能按：跑 `inkrec`，看它印的方法名單找新的名字。
- **不可以把以前留著的 `PKDrawing` 直接放回同一張畫布**：放回去之後再寫一筆，已經收回的筆跡全部跑回來（v12.17.84 的上一步就是這樣壞的，v12.17.85 修好）。要用「現在這一份換成那些筆」（`NotePageView.putBack`、`canvas.drawing.withStrokes(舊的.strokes)`），或換一張新畫布。改上一步、拖動取消、選取框取消之後都要跑 `inkback`。
- 頁面上任何能寫字的畫布都要用 `QuietCanvas`（或它的子類 `NoteCanvas`）：系統原本的 `PKCanvasView` 每寫一筆就把自己的復原登記進筆記本的 `history`（它會沿著 responder 往上找 `undoManager`），上一步就多出一步按了沒反應（便利貼手寫從 v12.15.12 到 v12.17.84 都這樣）。
- SwiftUI 的 `.animation(_:body:)` 裡寫 `.scaleEffect(…).offset(…)`，只有縮放會慢慢變，位移一下就跳到最後的位置：兩個合成一個 `GeometryEffect`（`TuckShape`）。動畫一定要看中間幾格，停下來的位置對不代表路上是對的（v12.17.85 差點漏掉）。
- SwiftUI 用 `.scaleEffect` 縮小、藏起來的視窗，看不到之後要把大小放回來（`WindowTuck`）：裡面的 UIKit 用 `convert(_, to: nil)` 算圖片要多清楚，縮著就會算成很小、圖變糊。
- 選單裡 `Section("標題") { ControlGroup { … } }`：橫排時系統不顯示那行標題，按鈕自己要寫清楚做什麼（v12.17.85 的「貼在上面」）。
- 測試要假裝手指碰 SwiftUI 的東西：iOS 18 起 SwiftUI 的手勢不掛在 UIView 上，`hitTest` 找到的那一層收不到；要用 `_hitTestWithContext:` 一路往上問（`FakePencil.receiver`，照 KIF 的做法）。
- SwiftUI 直接對 `.padding` 做動畫，版面一下子就排成最後的樣子，只有前後都在的東西會慢慢移；裡面有 `ViewThatFits`（寬窄用不同的排法）就看起來是用跳的。要每一格照當下的寬度排：做一個 `Animatable` 的 ViewModifier（`SlidingPad`）。
- SwiftUI 的「長按接著拖」（`LongPressGesture.sequenced`）放在會捲的清單每一項上，捲動會整個被吃掉，改成 `simultaneousGesture` 也一樣（大綱 v12.17.2、筆盒 v12.17.87、分頁 v12.20.1）：用 `UIGestureRecognizerRepresentable` 包 `UILongPressGestureRecognizer`（`OutlineLongPress`、`PenHold`）。放開時不要又算成一次點，要看時間，不要記一個「長按過」的旗標（系統沒有把放開算成點的話，會吃掉下一次點）。**掛在按鈕（Button）上的長按還要用 `ButtonPress` 當 delegate**：手指一按下去按鈕的手勢就開始了，長按會被取消（筆記本的旗子長按從 v12.17.54 到 .86 都叫不出來）。
- 開始打字時系統會把游標捲進畫面：方塊排到一半時拿 `layoutManager`，系統當場就排一次、用還沒擺好的位置去捲外面的 `PageRowView`，白板第一次點進某個方塊打字就往旁邊跳（v12.17.52～.86）。`TextBoxView.arranging` 時 `PageRowView.scrollRectToVisible` 先記著，排好再照對的位置看一次（`revealCaret`；不可以整個擋掉，往右一直打字時白板要跟著游標走）。
- 假的手指碰不到彈出面板（popover）裡捲動區的 SwiftUI 按鈕（平常用得好好的面板也一樣）：用 `FakePencil.activate`（走輔助使用的「啟用」）。
- GeometryReader 的 `safeAreaInsets.bottom` 會把鍵盤也算進去：要知道離螢幕下緣多遠，問視窗的 `safeAreaInsets`。
- 左下角的百分比要留在左下角，筆盒讓它（使用者，v12.17.87；`PenBoxView.corner`、`leftCorner`）：不要再把百分比往旁邊、往上推。跟著東西走的工具列用 `clearOfPens`／`keepBar` 讓開筆盒。
- 左下角的百分比、右下角的位置預覽每次排版都會被放到最上層（`layoutBoardHUD`）：新加會停在畫面下面的工具列，要放進 `raiseBars`，不然兩邊的按鈕會被蓋住、按不到。
- **重新做一筆（移動、烘焙、接長、讀檔）一定要帶著 `randomSeed`**：用 `PKStroke.moved(by:)`，不要自己 `PKStroke(ink:path:transform:mask:)`，不然虛線會變成「擦過的實線」（v12.18.0）。PencilKit 一收下遮罩就把曲線換成很多小直線，點數跟給它的不一樣：要「收下之後再數」。
- 用到 PencilKit 的小程式在這台 Mac 上單獨跑，要包一份 Info.plist（`-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist`），不然一跑就當掉；深色模式下黑色筆跡會畫成白的，測試用彩色。
- 一件事會動到兩張白板時（收進子白板）：另一張先存好、從磁碟讀回來核對過，才動眼前這一張；上一步要先看另一張有沒有被改過，改過就留著、講一聲。
- 比對「存檔前、讀回來」的筆跡時：顏色不可以用 `==`（系統色、廣色域的顏色存過就不相等，要比 RGB 差多少）；外框是整數，差 1 點是進位；白板分區存檔讀回來的順序會變（螢光筆排到最下面、其他照寫的時間），要照時間排好再比（v12.18.0 第一次「收進子白板」全部被自己的核對擋掉，就是顏色比太死）。
- `resizableSnapshotView` 只拍方塊自己的範圍：文字方塊的框畫在外面一點，要用 `bounds.union(frameRect)`，不然動畫裡框會先不見（v12.18.0）。
- 「點兩下」的手勢掛在整個畫面上時，蓋在上面的按鈕也會等約 0.35 秒才有反應（系統在等第二下）：按鈕、小標籤上的觸控要先排除（`onButton`、`labelHit`；v12.19.0）。直接呼叫按鈕的動作測不出來，要真的用假的手指點、量幾毫秒。
- `NotePage` 會丟給背景用，裡面每一層資料都要是 `Sendable`：在 `ImageBox`、`TextBox` 裡加一個 struct 欄位，那個 struct 要自己寫出 `Sendable`（一層包一層的，編譯器推不出來）；這台 Mac 的型別檢查抓不到，要靠雲端編譯（v12.19.0）。
- 套索只圈到一張圖（或一張小標籤）時是選取那一張圖，不會出現套索工具列：測試要測「一起收」的時候旁邊要多放一樣東西。
- 找圖檔、找編號（清掉沒人用的、搬頁、備份、還原、換編號）一律用 `ImageBox.everything`，不要只看頁面上的 `images`：收起來的東西裡面也有圖（v12.19.0）。
- **`shouldRecognizeSimultaneouslyWith` 回傳 true 要寫清楚是哪幾種手勢**：「點一下」跟方塊上的任何手勢都放行，連拖曳也放行，結果拖一小段放開時兩個都成立（v12.20.0 修好）。系統的點一下容許手指移動約 45 點，不能靠它自己分。測拖曳要連著拖好幾次、也要拖很短的。
- 推 main 跑的模擬器沒有指定機型，用的是 13 吋；使用者的是 11 吋（分批跑用 `-f device="iPad (A16)"`）。測試擺的位置不要寫死，兩種都要過；等面板收起來這種動畫要等到真的收好（雲端機器忙的時候會超過 0.8 秒），不要固定等幾秒就判斷（v12.20.0 有三次「沒過」都是這樣來的）。
- 只改測試、說明檔要推 main 時，最後一個 commit 的訊息加 `[skip ci]`，不會重做安裝檔。
- `s = pv.bounds.width / 頁寬` 在白板已經含縮放，不要再乘 `zoom`；要螢幕上幾個像素用 `inkPixels(pv)`。
- **螢光筆的下筆時間不是真的**：`stampedHighlighter` 把它換成記號（172,800 秒左右），v12.20.0 起真的時間藏在記號的小數裡，一律用 `PKStroke.writtenAt` 讀，不要直接看 `creationDate`。複製筆跡時下筆時間跟原本的一樣，要用 `reseeded` 換種子才分得出是哪一份。
- 搬動、複製方塊和照片的新路徑，都要把 `tie`（哪些筆跡是它的）換好，不然下一次拖就判斷錯：筆跡一起搬的用 `NotebookView.ties`，筆跡沒跟著的 `setTextsRecorded`／`setImagesRecorded` 會自己算（`retie`），新放上去的 `tie = .now()`，上一步放回來的 `setTexts(…, exact: true)`。逐項核對兩份內容時要忽略 `tie`（收起來、收進子白板會先記好再抄，拿原本的來比一定不一樣）。
- 選取期間只有看不出來的東西變了（例如 `tie`）不可以登記上一步，不然會多一步按了沒反應（`InkTie.alike`）。
- **notebook.json 裡的樣子跟 App 裡的不一樣**（v12.20.1）：收起來的小標籤在檔案裡是攤開的圖。讀檔一律用 `Store.loadNotebook`／`peekNotebook`／`diskNotebook`，不要自己 `JSONDecoder` 解 `NotebookData`；抄圖檔用 `ImageBox.files`（攤開的圖也要一起）。
- 在 `ImageBox`、`TextBox` 裡加「少了就會掉東西」的新欄位時，先想舊版讀到會怎樣：舊版不認得的欄位，一存檔就丟掉；它認得的（`file`、位置、大小）會留著。要用 sim.yml 的 `old` 真的裝一次舊版測。
- SwiftUI 剛放上畫面時大小還會變，`.animation(_, value: 位置)` 會從那裡一路滑過來（換白板時右下角的把手從中間往下跑）：大小定下來之前不要動畫（`BesidePens`）。
- 新加的設定（UserDefaults）要記得放進 `Store.settingsPrefixes`，不然備份、還原都帶不到（v12.17.85 補了 11 個漏掉的）。
- 文字方塊的高度跟在哪個倍率排的有關（同一塊字 100% 是 130.0、45% 是 126.5 點），遠的方塊沿用上次排的大小：兩次操作順序不同，方塊、連線的位置就會差一點點，這不是壞掉。比對排版要等 `unrefinedTexts == 0`。

## 7. 目前狀態（2027-01-01）

- **v12.20.4 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.20.4.ipa`**（v12.20.3 的內容都在裡面）：
  - 筆記本裡筆跡突然不見（使用者的截圖：44% 時右邊一整條沒有，79% 又都在）：**找到原因、修好**。縮小時（一頁比 595 點窄）按上一步，停手約 4 秒後在底下換一張清殘影的新畫布，那張的設定順序寫反（看「踩過的雷」），右邊、下面就不畫，要再縮放才回來。v12.17.45 起就有，筆跡資料沒有少過。
  - `InkWatch` 留著當保險：改成從最邊邊的筆跡開始看（以前只看每區中間，這次 52 次都沒看到）、縮放完 0.5 秒就看、補救改成動畫布自己；底下準備的新畫布放在透明的盒子裡，才看得準有沒有畫好。

- **v12.20.3 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.20.3.ipa`**（v12.20.2 的內容都在裡面）：
  - 概覽裡把某一頁放到另一頁上＝變成它的旁頁（使用者：第二頁放到第一頁「不能進他旁頁嗎 我不是要交換」；以前是整列換順序）。自己的旁頁一起過去、左右順序不變；放在那一列右邊空白處接在最右邊。放在兩頁中間（亮橘線）＝換順序，旁頁放在中間＝變回獨立的一頁；拖左邊的頁碼＝只換順序。同一列兩張互放還是交換。放完下面講結果、有「復原」。本來看著哪一頁，關掉概覽還是看著那一頁。
  - 判斷集中在 `NotebookView.overviewDrop`（`OverviewSpot`），合併是 `joinRow`；左邊縮略圖面板的拖曳沒改（還是換順序）。場景 `sidemove`（15 項）、`overviewlook`（停在放完的樣子）；真的手指拖只能實機測。

- **v12.20.2 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.20.2.ipa`**（v12.20.1 的內容都在裡面）：
  - 筆記本裡筆跡有時候突然不見、動一下才回來（使用者，在 v12.18.0 遇到）：**原因 v12.20.4 找到了**，那時模擬器重現不出來（場景 `inkgone`、`inkgonepdf`：捲動、跳頁、縮放、上一步、換螢光筆、記憶體警告之後，照筆跡資料的位置看畫面，停下來 1.5 秒後全部都有畫）。筆跡資料一直都在，是 PencilKit 的畫布沒畫。
  - 先救回來、同時抓原因（`InkWatch.swift`）：筆記本停手 1.2 秒、6 秒各看一次（六小塊，一次拍一塊），沒畫出來就先自己捲半點，還是沒有就換一張新畫布；每次記下剛做了什麼、縮放、記憶體、怎麼救回來的，存 Caches 的 `筆跡沒畫出來.json`，`/perf` 的 `inkGone` 讀得到。**使用者說又遇到、或下次連上 iPad，先讀這個**。白板沒有做。
  - 懷疑過的：v12.17.84 起上一步之後換清殘影的新畫布，只等固定的 2.5 秒。現在筆記本會先看新的那張畫好了沒，沒畫好不換（也會記一筆「準備清殘影的畫布」）。

- **v12.20.1 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.20.1.ipa`**（v12.20.0 的內容都在裡面）：
  - 收起來的東西裝回舊版不會不見（使用者：「去舊版的話是直接打開之類，不要不見」；`PackPicture.swift`）：舊版看到攤開的一整張圖（只能看、可以搬），存過檔再裝回新版，小標籤和裡面的內容照樣回來，舊版裡搬過的位置、改過的名稱都跟著；在舊版刪掉的不會跑回來。
  - 做法：每一坨多存一張 `圖片/pack-<編號>.jpg`，完整內容接在圖檔後面；notebook.json 裡寫的是那張圖（`ImageBox.opened`），讀檔時換回小標籤（`folded`）。收起來約 1 秒後在背景畫。以前收的（v12.19.0、v12.20.0），換新版第一次打開 App 12 秒後自動補（`PackPicture.checkAll`）。
  - 最上面那排分頁滑得動了（使用者，第二次說；v12.15.1 只改成「同時判斷」，沒有用）：每個分頁上「長按接著拖」把捲動吃掉，換成 `PenHold`。換一本之後這一排留在原地（以前整排重建、跳回最左邊；`NotebookTabBar.lastX`）。場景 `tabscroll`（真的用假的手指滑）。
  - 筆記本不放圖釘了（使用者：「筆記本的圖釘可以拿掉嗎，然後那個位子就放旗子就好」）：工具列圖釘的位子換成旗子（從左邊移過來）、長按圓盤那一格也是旗子。以前釘的資料不刪、還在頁面上，有的話 ⋯ 選單最上面多「以前的圖釘」。白板照舊。場景 `noteflag`。
  - 限制：在舊版裡把那張圖裁剪、或拷貝到別張白板，那一份就只是一般的圖（原本那一份還在）。

- **v12.20.0 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.20.0.ipa`**（v12.19.0 的內容都在裡面）：
  - 拖文字方塊、照片不再帶走本來就在那裡的筆跡（使用者：貼上時碰到之前的筆跡，再移動會很麻煩；選「時間加按鈕」）。每個方塊、照片記住什麼時候放在現在的位置（`tie.since`），之後才寫上去的（六成以上在裡面）才跟著走；搬過之後時間重新算，跟著來的那幾筆記下來（`tie.mine`）。拖的時候會跟著走的亮起來。工具列「筆跡」鈕（底下真的有筆跡才出現）按一下切換、之後都記得。
  - 以前就有的方塊沒有記錄：照舊全部帶著走，搬過一次或按過那顆鈕就有記錄。打字變長、拉寬蓋到旁邊的筆跡不算它的；只搬筆跡放到方塊上就算它的。套索、剪貼、複製、收起來、區塊、切開合成都一起處理。刪照片只刪寫在上面的，先寫好的留著，會講留了幾筆。拖一組照片裡的一張，整組的筆跡都跟著（以前只有那一張的）。
  - 方塊之間的連線預設藍色（使用者；深色紙、淺色紙各一種藍），顏色鈕改成跟筆、文字同一個面板，多「預設」「設成預設」。沒選過顏色的舊線（以前是灰的）也跟著變藍，因為本來記的就是「預設」。設定在 `linkColor.dark`／`linkColor.light`。
  - 文字方塊拖的時候跟照片一樣會對齊（使用者）：左中右、上中下靠近別的方塊、照片 8 點內就吸過去、畫粉紅線；有連線的照舊中線優先（12 點）。只跟畫面上看得到的對齊，照片也改成這樣。白板設定的開關兩個一起管。
  - 選取的方塊只拖一小段（不到 45 點），放開時又算成「點一下」，跳進打字、方塊停在半路（v12.9.6 或更早就有；拉寬窄也一樣）：測試時抓到、修好。
  - 文字工具列放不下時中間那一段用滑的，移動、刪除、完成固定在兩邊（`TextBar.strip`）；以前 iPad 直放、筆盒在右邊時，最右邊的刪除、完成壓在筆盒底下按不到。
  - 拖的時候跟著走的那張筆跡圖以前倍數算錯（白板的縮放乘了兩次），小小一塊也畫成 4096 像素寬；現在照螢幕真正的像素（`inkPixels`）。
  - 量到的（雲端模擬器 Release）：12000 筆的白板選取方塊停 20 毫秒，開始拖的判斷 0.6 毫秒。
  - 實機要測：先寫字再貼照片、方塊上去拖；亮起來看不看得清楚；「筆跡」鈕；連線顏色；對齊會不會太黏；拖一小段；文字工具列滑起來順不順。

- **v12.19.0 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.19.0.ipa`**（v12.18.0 的內容都在裡面）：
  - 收起來（使用者：三個文字方塊放在白板太冗長、偶爾會看，子白板又太大；「在白板寫，圈起來，變成一個收起來的東東」）：套索工具列最後一顆改成選單「收起來」「收進子白板」→ 問名稱 → 原位一顆小標籤。點一下在旁邊浮出來看，大小剛好包住內容，不推開別的；點旁邊收回去；「攤回白板」照原本的排法放回來、選著可以直接拖。小標籤搬到哪裡、攤開就在哪裡。只能看，要改先攤回來；攤開過的再收，名稱自己填好。
  - 內容記在小標籤裡，沒有多一個檔；沒打開時只畫小標籤那一張圖。先寫進檔案，筆跡才從外面拿掉。筆跡資料超過 3 MB 不收，請他用收進子白板。跨到外面的連線接到小標籤，攤回時接回去。搜尋、Claude 連線讀得到裡面的字（圖片的 `packedTexts`）。
  - 量到的（雲端模擬器 Release，外面另有 2000 筆）：收 1000／3000／12000 筆，畫面最久停 247／144／363 毫秒；打開看 0.38／0.25／0.62 秒畫好；攤回停 298／100／197 毫秒。
  - v12.19.0、v12.20.0 收的，要先裝 v12.20.1 以後的版本打開過一次，才可以裝回 v12.18.0 以前的（不然一存檔就把收著的內容丟掉；v12.20.1 修好）。
  - 左下角「收起視窗」按完停太久（使用者）：點兩下新增方塊的手勢讓按鈕多等 0.35 秒 → 排除掉，351～451 毫秒 → 0；百分比、鎖頭、套索工具列的按鈕一起變快。動畫也短一點。
  - 反相可以長按選（使用者）：深灰、純黑、暖棕、深藍、黑板綠；可以選「彩色照原本的」（紅筆還是紅的）。點一下照舊開關。
  - iPad 直放、筆盒停左右時最多看得到 10 支筆、工具全部放出來（使用者：直的時候可以顯示多一點）；橫放照舊 6 支、3 個。
  - 換白板時右下角的把手、位置預覽不再從中間滑過來（使用者）：以前離該在的地方最遠 1110 點，現在 0。
  - 白板的旗子清單用附近最大的字的前幾個字當名稱（使用者；`NotebookView.placeTitles`，打開清單才算；兩面搶同一個時近的拿走）；以前每一列都是「白板上的位置」。手寫的抓不到。場景 `flagcard`。
  - 實機要測：Pencil 圈起來收、點開、攤回；反相的顏色（彩色照原本的在實機有沒有效）；按鈕快不快；換白板。

- **v12.18.0 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.18.0.ipa`**：
  - 收進子白板（使用者：「在白板上思考常常寫得很亂…把那一坨圈起來，變成一張子白板，原位只留一個可以點進去的連結」；`BoardStash.swift`）：套索工具列最後一顆「收進子白板」→ 每次先問名稱（使用者：「每次先問我」；先填好圈到的區塊名稱、標題那一行，都沒有就「草稿 月-日 時:分」）→ 圈到的筆跡、圖、方塊、連線、整個在圈裡的區塊和圖釘、心智圖收起來的分支，搬進一張新的子白板（家在這張白板，首頁不列）。原位留一條小標籤（圖示＋名稱＋↗，`ImageBox.slim`；使用者選的，不要縮圖），點一下開浮動視窗；縮很小時小標籤會畫大一點才點得到。固定住的圖、方塊和鎖住的區塊不動。
  - 先存好子白板、從磁碟讀回來逐項核對過，才從外面拿掉；存不進去、核對不過就外面完全不動、不留半張。一頭在裡面一頭在外面的連線改接到小標籤（重複的併成一條、字留著）；跳到裡面的捷徑改指到子白板。子白板 12630×17850（15 張橫 A4 寬 × 30 張高，縮到 5% 剛好一個畫面），圈的更大就自動加大；移的距離取整格，格線對得上。
  - 上一步：外面照原樣回來；子白板沒動過就移到最近刪除，在裡面寫過就留著、講一聲。重做：再收起來，裡面的不動；裡面少了東西就自己退回來。
  - 主白板和浮動視窗互相剪貼：方塊之間的連線也帶著（`clipLinks`），複製一份也是。
  - 線的樣子（使用者：「長壓直線可以多一個換成了虛線那些的選項嗎」；`InkDash.swift`）：長按直線選取（或套索圈到的都是直線、或單獨一筆）→ 工具列「線的樣子」：實線、虛線、點線、一點一劃。拉長、移動、拷貝、換色、存檔都保持樣子；跟筆的設定裡原本的虛線（畫的時候切成很多筆）不一樣。
  - 量到的（雲端模擬器 Release，外面另有 2000 筆）：收 1000／3000／8000 筆，畫面最久停 177／135／146 毫秒，從按下到收好 0.5／0.6／1.3 秒；上一步拿回來停 99／147／298 毫秒。
  - 使用者先不要：區塊工具列的「收進子白板」、一鍵攤回、分階段存。
  - 實機要測：Pencil 圈起來收進去、點小標籤、在裡面寫了再按外面的上一步、兩邊剪貼；筆跡很多時收進去會不會頓；虛線用橡皮擦擦的樣子。
- **v12.17.87 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.87.ipa`**：
  - 筆盒（使用者：「上半六支、下半三個」「剩下用滑的」「百分比還是在左下角，不要被擠過去」）：直接看得到 6 支筆、3 個工具，後面還有就露出一截、淡掉，滑了停在整格，選到看不到的自己捲過去（`PenStrip`）；長按換順序改成系統的長按，不會吃掉滑動。筆盒停在左右時往上讓、停在下面時往右讓，縮在左下角時圓鈕放在百分比上面；百分比不動。橫放的筆記本多一排工具列、高度差一點，按鈕的縫從 4 縮成 2 讓六支排得下（`PenBoxView.fit`）。分屏、視窗很小放不下時才輪到百分比往上。iPad 直放、筆盒停在下面時，白板右下角的位置預覽會往上一排。
  - 套索換顏色跟筆的設定一樣完整（使用者：不要只有幾個顏色）：`ColorPanel`，筆盒裡的顏色、15 個色格、自訂顏色、色碼；點了馬上換、面板留著；螢光筆還是半透明；一起圈到的文字方塊也換（以前只圈到文字時按了沒反應）；按一次上一步全部回來、選取框也回來。文字方塊工具列的顏色鈕用同一個面板。
  - 線、圖釘、區塊、套索、圖片的工具列靠近邊邊時往裡面挪，不會壓在筆盒底下（以前線的最右邊按鈕按不到；整組圖片的會躲在白板上面那一排底下）；捲動停下來、筆盒換邊時重新擺（`keepBar`、`settleBars`）。
  - 測試時抓到、一起修：筆記本的旗子長按叫不出清單（v12.17.54 起）；白板第一次點進某個方塊打字，白板會往旁邊跳一下（v12.17.52 起）。都寫在「踩過的雷」。
  - 實機要測：筆盒滑起來順不順、會不會誤選；長按換順序；橫放時百分比和筆盒的距離；套索換顏色。
- **v12.17.86 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.86.ipa`（12/31 使用者在 iPad 上確認打得開）**：
  - **v12.17.84、v12.17.85 在使用者的 iPad 上一打開就閃退**（12/30 回報；.83 是好的）：看「踩過的雷」第一條。拆成六段（`NotebookEditorView.body`），型別最深從 72 層降到 44 層（.83 是 63 層；`tools/typedepth.py` 從安裝檔數的）。以前每次打開都自動回到同一本，所以連首頁都到不了：現在打開某一本的頭 20 秒 App 就不見的話，下次先停在首頁、講一聲（`SessionRestore.heldBack`）。從 Mac 讀 iPad 的當機紀錄：`pymobiledevice3 crash ls --udid <編號>`、`crash pull`（只讀 NoteApp 的）。
  - 一支筆換好幾個顏色（使用者：類似七彩筆，像粗細那樣點一下換；「超過三個就適合整排放在旁邊，長壓顏色出盤，還要能收回去」）：筆盒的粗細上面多一顆顏色鈕。三個以內點一下換下一個，按住 0.26 秒（或往畫面裡面拉）整排拿出來、滑到要的放開就選好並收回去，沒有選就留在外面；四個以上點一下整排拿出來留在旁邊。整排在外面時再點一下鈕、或點最後面的箭頭收回去；「＋」加顏色。還沒有常用顏色時點鈕就挑。常用顏色跟著那支筆，每一本都一樣；現在用哪一個跟粗細一樣，在筆記本裡換只影響那一本。Pencil Pro 握一下＝點一下顏色鈕（照 iPad 設定，系統預設「顯示工具」；只能實機測）。
  - 白板分屏時按「收起視窗」，上面的工具列以前還停在右半邊（v12.16.0 起），現在回到整個畫面寬，慢慢變寬、變窄（`SplitPad`）。
  - 會互相蓋到的一起修（百分比讓開筆盒那一段 v12.17.87 改成筆盒讓它）：右邊緣的隨手記把手讓開筆盒（`BesidePens`）；文字方塊的工具列停在畫面下面時，兩邊的按鈕不會再被角落那幾顆蓋住。
  - 雲端模擬器：關掉用不到的系統服務要給夠時間（限 480 秒；12/30 上午限 200 秒，慢的機器剩一半開著、整台塞死）。`launchctl unload -w` 一次全部關試過，會失敗、也沒有比較快。
  - 實機要測：點一下換、按住滑著選、往外拉、四個以上、收回去；寫字時會不會碰到；Pencil Pro 握一下；分屏收起視窗時工具列回到左邊。
- **v12.17.85（實機一打開就閃退，不要裝；內容都在 v12.17.86 裡）**：
  - iPad 燙、螢幕自己變暗（使用者）。查到四件事：(1) 主因：寫過一筆之後主執行緒一直空轉（上一步、重做的按鈕，看「踩過的雷」），回首頁也停不下來；(2) PencilKit 一直在背景認字（`InkRecognition`，設定 → 省電）；(3) 停著也一直更新畫面：寵物休息時動畫沒拿掉、卡頓紀錄每一格都在看 → 都改成真的停；(4) 自動備份失敗後，每次打開都重壓一次 → 6 小時後才再試，很熱時先不做。
  - 看筆記時螢幕不要自己變暗（`ScreenAwake`，設定 → 螢幕；10 分鐘內有碰過，低耗電模式 4 分鐘）。iPad 真的太熱時系統調暗，App 擋不了。
  - 溫度、耗電每分鐘記一筆（`PowerLog.swift`，Caches 裡的 `耗電紀錄.json`，900 筆，不跟著備份）；`/perf` 多 `power`（`?power=all` 全部）、`busyWhenStill`（停著卻在忙的時候主執行緒停在哪裡）、`ink`、`?metric=1`（系統每天給的帳）。使用者用一兩天之後讀它看有沒有真的變涼。
  - 量到的（雲端模擬器 Release，同一張很滿的白板，場景 `petpower`；％＝一顆處理器核心，改之前一台、改之後兩台，每台兩輪的平均）：停著 83% → 0.2%、寫字 128% → 36%、捲動 155% → 16%、縮放 139% → 52%、關掉再打開 141% → 40%、首頁停著 118% → 4%。顯示卡模擬器量不到，實機數字等使用者用一兩天再讀 `/perf`。
  - 排版重做的事變少：量過的字記起來（`TextSizes`）、找數學式一次掃完（`TextScan`）、樣子沒變不重設、沒變的線不重畫、遠的方塊畫面系統整個跳過（`conceal`）、縮放墊的筆跡圖改四條拼起來（`PinchInkView`）、白板分區的指紋分到好幾個核心算。
  - 縮略圖、旁頁、書籤、概覽每一頁的 ⋯ 多「拷貝這頁」（使用者；主頁有旁頁時多一項連旁頁一起）。拷貝過之後同一個選單和右上角「新增頁面」多三項：貼在這一頁上面、下面、右邊的旁頁；換到別本也能貼。記的是拷貝那一刻的內容，貼出來編號全新、按一次上一步就拿掉。那一頁的圖也放進剪貼簿（長按 →「貼上」、別的 App）。順便修：搬／複製頁到別本時，跳轉捷徑會改指到一起過去的新頁，或記得是原本那一本（以前到了別本找不到）。
  - 浮動視窗的旗子（使用者：flag 不見了）：v12.16.0 起浮動視窗一直沒有放旗子，放到全螢幕也沒有。現在放得下就有旗子、匯出，窄的視窗先收匯出、再收旗子，都在 ⋯ 裡（`RowExtras`）。
  - 上一步之後再寫一筆，收回的筆跡會跑回來：**v12.17.84 弄壞的**，這版修好（看「踩過的雷」）。便利貼手寫按上一步有一步沒反應（v12.15.12 起）也修好。
  - 整組照片可以縮成一張小圖（使用者：一組照片的不能縮小嗎）：選整組 → 工具列「縮成小圖」，點小圖放大看（兩指放大、一指移動），再按變回整組。
  - 左下角「收起視窗」（使用者：收起出現的動畫可不可以順一點）：視窗縮進那顆按鈕、再從按鈕長出來（`WindowTuck`），可以按到一半反悔；那一排多一顆、少一顆的時候慢慢變長、變短，不再用跳的。
  - 寵物：站著看起來一樣；睡著改成呼吸一陣子、靜靜睡一陣子，輪流。
  - 設定的備份補上 11 個漏掉的（`Store.settingsPrefixes`）。
  - 實機要測：用一陣子還燙不燙、會不會變暗；寫字、上一步之後馬上再寫、橡皮擦、選取正不正常（背景認字關掉之後）；便利貼手寫的上一步；拷貝這頁（同一本、別本、貼到別的 App）；全螢幕視窗的旗子；收起視窗的動畫；整組縮小、放大看；縮放時最外圍的筆跡。
- **v12.17.84（實機一打開就閃退，不要裝；內容都在 v12.17.86 裡）**：
  - 自動備份「壓縮失敗：無法打開檔案」（使用者截圖）：先抄一份再壓；真的有檔案讀不出來會講是哪一個。
  - 選檔案的畫面重做（使用者：感覺都純文字，參考 Mac、iPad 的檔案，至少可以選風格）：`NoteBrowser`，四種看法、排序、大小都記住、全部共用。用在白板匯入現有的（一次可以選好幾本，選一本時可以只放幾章）、白板裡的檔案、移出／複製頁面、跳轉捷徑；選章是每章第一頁的縮圖，沒有大綱就看著兩頁選範圍；從備份還原是一天一張月曆、裡面是那一天的封面。系統的檔案選取畫面是 iPad 的，不能改。首頁沒動。
  - 浮動視窗可以拖到螢幕最上面，蓋住左上、右上的工具列和分頁（使用者）：白板的 `topBars` 改畫在視窗底下，safeAreaInset 只留位置（`barsUnder`）。選單的「靠左半邊」那些照舊讓開工具列（`snapTop`）。
  - 白板按上一步筆跡跳一下（使用者）：直接在原本的畫布上換內容，清殘影的新畫布等停手 1.2 秒才在底下準備、再 2.5 秒才換（中間動到就取消重來）；改的地方已經看得到一部分就不捲畫面。
  - 實機要測：上一步還跳不跳；視窗拖上去、拖回來；四種看法順不順、封面出來的速度；自動備份。
- **v12.17.83 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.83.ipa`**：長按圓盤，四邊最旁邊（離邊約 92 點）不出（使用者：一跳出來手指幾乎就在圈上）；規則在 `RadialMenuView.center(for:in:)`，圓盤最多往裡面移 44 點。場景 `ringedge`。
- **v12.17.82 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.82.ipa`**：
  - 手畫的框拉直（使用者的習慣：長方形左上角有一個方塊（標題），少畫幾筆；「其他情況的不一定要拉直，就這個」，畫完停一下才拉直）：`FrameSnap.swift`（只用 Foundation，可在 Mac 上測），缺口裡有標題、或左上角空一段就留著，上面那條對齊標題的中間；以前停住會變成完整的長方形、把標題封住。其他圖形照舊走 `ShapeSnapper`（入口 `NotebookView.snapShape`）。縮很小時抬筆晃一下的容許改照畫面算。場景 `framesnap`。
  - 卡片的圖檔也一起清（使用者同意；`HTMLSweep.leftFiles`）：刪掉的 HTML 卡片、改名換顏色換下來的，條件跟原始碼一樣；一般照片不碰。
  - 實機要測：Pencil 畫那個框停住（17% 左右）。
- **v12.17.81 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.81.ipa`**：
  - HTML 卡片（使用者：看不出來是 HTML；點一下要能移動，按右下角才放大）：下面多一條名片（`</> HTML`、名稱、打開鈕），8 種顏色，框同色；直接畫在卡片的圖裡（`HTMLStrip.swift`，`ImageBox.strip`＝第幾個顏色、nil＝還沒有名片；要換名片先 `HTMLCard.bare` 拿掉再 `dress`）。點卡片＝選取，點右下角（`HTMLCard.opens`，沒選取、在區塊裡也可以）或工具列黃色那顆＝打開。工具列：打開、改名（`ImageBox.caption`，點名片也可以）、顏色（可設成之後新貼的都用）、裁剪（不會裁到名片）、固定…；拿掉「縮成小圖」和「圖片上的字」。
  - 以前貼的卡片打開筆記本時自動補名片（`dressOldHTMLCards`，不算修改、沒有上一步）：下面空的往下長，會壓到東西就整張縮一點、佔的地方不變。
  - 刪掉卡片，原始碼也清掉（使用者；`HTMLSweep.swift`）：離開那本 4 秒後、下次打開 App 25 秒後才看，只清「刪掉過卡片」而且哪裡都沒在用的（全部 .json 找編號，含最近刪除、歷史版本；剪貼簿；還活著的畫面 `droppedHTML`）；有一本讀不出來、還有東西沒存進去就不清。卡片的圖檔 v12.17.82 起也清。**放 HTML 卡片的新路徑，存完原始碼要叫 `HTMLSweep.keep`**。
  - 連接器 1.13.0：notes_add_html 多 title、color。場景 `htmllook`、`htmlsweep`。
  - 實機要測：右下角好不好按、選取後拖、以前的卡片補上名片後的樣子。
- **v12.17.80 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.80.ipa`**：
  - 白板、筆記本可以放自己的影片檔（使用者）：相簿、「檔案」、直接拖進來 → 影片卡片（`ImageBox.url` = `video:<編號>.<副檔名>`，編號＝整個檔的 SHA-256 前 24 碼，同一部只存一份；時間戳記的 url 多 `?t=秒`）。點卡片開浮動視窗：播放、倒退／前進 10 秒、0.75～2 倍、時間戳記、放大、點名稱可以改；不用網路，記住看到哪。
  - 超過 150 MB、而且壓得小三成以上才問要不要壓小（1080p 約 2.8 Mbps、720p 約 1.4 Mbps，自己用 AVAssetReader／Writer 壓；要留在 App 裡等）。iPad 放進去之後至少要剩 500 MB，不夠就不放、說明要多少。
  - 備份：影片在雲端一部一個檔（「影片-編號-名稱」），筆記的 zip 傳好才接著傳，空間不夠跳提示、舊的不刪；備案的資料夾裡放「影片」子資料夾；「匯出一份」不含影片。不在這台 iPad 上的，點卡片問要不要拿回來（核對過編號才收）。刪掉卡片不刪影片，要省空間在 設定 → 影片。
  - 語音：講到一半選另一個方塊，之後講的進新的方塊，前面那一句留在原本的、也不搶走選取（使用者；`VoiceInput.setMark`、`NotebookView.voicePlaces`，斷句器 `breakHere`）。場景 `voice` 最後一行、`voicefile` 最後一行。
  - 語音：按兩次「完成」馬上再開、又馬上按完成，麥克風會在背景開著（v12.17.70 就有）→ `VoiceInput.stopped`，場景 `voicestop`（跟 voicefile 一樣要下載小模型、手動分批跑）。
  - 表格的線（使用者：預設好淺，要能選顏色、粗細）：`TableLook`（TextLinks.swift；`TextBox.table`，nil＝照預設）：顏色（nil＝跟字一樣、淡一點）、細／中／粗（照字級）、格子或只有橫線。卡片樣式面板最上面一段，方塊裡有表格才出現；「所有表格都用這個」存成預設（字淺色、深色各一個），沒有另外選過的都跟著換。預設從半透明灰 1 像素改成跟字一樣的「中」。只有表格的方塊快取會重排（`MathRenderer.key` 的 `t1`；改表格的 CSS 要換號碼）。Claude 連線多 `table`（連接器 1.12.0）。場景 `tablelook`。
  - 關掉的浮動視窗可能還沒釋放：`moviePanel` 要看 `superview != nil`。影片檔打開之前不能跳秒，先記著（`MoviePanel.opened`）。
  - 實機要測：相簿選影片（模擬器沒測到）、iPad 上壓小要多久、播放順不順和聲音、影片上傳雲端和拿回來（從來沒有真的連過 Google）、語音換方塊。
- **v12.17.79 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.79.ipa`**：
  - 匯出重做（使用者：連選頁數都不行；常用的放外面、有些跳彈窗再調整）。工具列多一顆分享圖示（⋯ 選單、白板設定也有）：這一頁（PDF／圖片）、整本、今天改過的旁頁；白板是目前畫面（PDF／圖片）、全部、所有區塊。「選頁數、調整…」開面板：打頁數或點縮圖、照大綱選章、只要有寫東西的／今天／7 天內／上次匯出後改過的、主頁旁頁、順序、換白底、格線、頁碼、紙膠帶照樣遮住、一張紙放 1／2／4 頁、附上大綱當目錄、檔名；縮圖照選的樣子畫。上次的設定記在 `ExportStyle.saved`，外面的按鈕也照它。概覽勾好的頁可以直接匯出。
  - 課本頁直接用原本 PDF 的內容畫（字可以選、可以搜尋），不再轉成圖；裡面有大張 JPEG 2000 的掃描檔例外（`PDFWeight.mustFlatten`，先轉 JPEG，不然一頁幾十 MB）。以前整本在主執行緒一口氣做完，現在一頁一頁做、有進度、可以取消；做完打開數一次頁數，不對就當作失敗（空間不夠時系統不會報錯）。
  - 白板匯出會畫區塊的框和名字（以前沒有），很大的白板筆跡切塊畫、不會糊。
  - 筆盒收起來：圓鈕在角落原地出現、筆盒往它縮進去。以前兩個共用一個框、對齊方向跟著變，圓鈕從畫面中間飛過去。**會換位置的兩個東西不要放在同一個 frame 裡切換**；還在淡出的那一顆會被系統拿來重用、從舊位置飛過來，所以每次收起都換編號（`.id(box.tucks)`）。
  - 實機要測：真的課本匯出（多大、多久、字能不能選）、分享到別的 App、存照片、筆盒收起來順不順。
- **v12.17.78 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.78.ipa`**：
  - 方塊的底（使用者：長方塊的深色底不要固定加，在卡片樣式裡選、可以存成預設）：`TextBox.back`（0／nil 沒有、1 跟紙一樣、2 深一點），遮住格線、外框照舊；顏色照那一頁的紙算（`PaperRenderer.plate`）。整個填滿的用不到。判斷「有沒有外框」一律用 `TextBox.hasPlate`（有框或有底），不要只看 `fill`。`TextStyleDefault.dress` 是把樣子套到方塊上的唯一做法。模板也有底。
  - 可以滑的長方塊自己的預設（`TallStyle`，深色、淺色紙各一個；沒存過＝跟一般的一樣）：選取長方塊時卡片樣式面板有「存成長方塊的預設」「取消」；白板設定、筆記本 ⋯ 選單有「跟上面一樣／加一層底／其他…」。貼上時粗估就知道很長的當場套，不確定的先記 `tallNew`、排好真的要滑才套（`adoptTallStyle`，跟貼上同一步復原）。
  - Claude 連線多 `backing`（none／paper／dark；連接器 1.11.0）。場景 `tallstyle`、`tallpanel`。
  - 割刀做準（使用者）：切在畫面上離筆劃最近的兩行之間，自動折的行也能切（附近剛好有句號、逗號就切在那裡；粗體、螢光切成兩半會補記號；表格、式子、程式碼、標題的中間不切）。劃的時候紅色實線＝會切的地方，放手切的就是那條。以前是「切點以前的字重新排一次、比高度的比例」，長方塊會差好幾行；現在 `measureRows`（shellHTML 裡的 JS）直接在排好的整段裡量每一行在哪裡、對應原文第幾個字，一次量完、有快取。規則在 `TextSplit.cut／apply／nearest`（只用 Foundation，可在 Mac 上測）。場景 `cutrow`。
- **v12.17.77 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.77.ipa`**：
  - 貼上的長文字排版變寬鬆（使用者：貼上去有點擠，可以滑的要像在 Claude 看到的一樣）：`TextBox.airy`／`isAiry` → `#box.airy` 那一段 CSS（間距照使用者截圖裡的 Claude 桌面版量的；標題只比內文大一點，表格只有橫線，四周留白排在圖裡所以方塊的程式不用管）。新貼上的 Markdown、固定高度在裡面滑的才寬鬆；**以前全部顯示的方塊不變**（變高會疊到下面的東西）。長按工具列的 Markdown 鈕可以開關。改樣式要把 `MathRenderer.key` 的 `airy1` 換號碼。看得到的高度 560 → 640、超過 900 才固定（以前 800）。連線多 `airy`（連接器 1.10.0）。場景 `airy`。
  - 在長方塊裡滑不會誤進編輯（使用者）：還在滑、慣性還沒停時按下去是讓它停，不算點（`BoxReel.isSliding`）；手指有移動、點完馬上接著滑的也不算（`reelTapIsSlide`）；點兩下只選取，選取之後再點才打字。
  - 卡片樣式「存成預設」連字級一起存（使用者；`TextStyleDefault.fontSize`／`sizeAt`，深色、淺色紙各一個），「套用預設」也連字級一起套。跟設定裡「新文字方塊的字級」比，後設定的算（`TextDefaults.size(_:dark:)`、`textDefaultSizeAt`）；要新方塊的字級一律用有 `dark:` 的那個。場景 `templates`。
  - 調排版樣式不用等雲端：把 `shellHTML`、`markdownJS` 抽出來做成網頁，在這台 Mac 的瀏覽器就能看。
- **v12.17.76 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.76.ipa`**：
  - 白板和筆記本可以同名（使用者；`LibraryModel.NameKind`：資料夾、筆記本、白板各比各的，同一種才加「 2」；磁碟上的資料夾名稱照舊不重複）。以前被加「 2」的不會自動改回來，要自己改名。Claude 連線用名稱找到兩本時，錯誤訊息直接列出哪個編號是白板、哪個是筆記本。
  - 很長的方塊改成**先點一下才能在裡面滑**（使用者：滑到底會變成滑白板、滑起來有點卡）：沒點＝手指照樣捲白板；點一下（`reelTap`，不等點兩下的 0.3 秒）＝框變亮（`TextBoxView.isReeling`），滑到頂、到底、左右滑都留在方塊裡（`BoxReel.wants` 只看手指是不是從裡面開始）；再點一下＝選取（在區塊裡＝選區塊）；點兩下照樣編輯；點旁邊結束。以前「卡」的原因（照程式推論）：每一下都要判斷方向和還有沒有得滑，連續快滑的第二下還沒有方向就被判成不滑、整下丟給白板。
  - 寵物設定頁「兩隻一起出來」的開關（使用者）：關掉記得是誰（`PetData.lastFriend`），再開還是同一隻；沒選過先用彩葉（主角是彩葉就用輝夜）。
  - 版面超過 5 分鐘沒動，讀書時間不算（使用者；`StudyCenter.moved()`、`stopStill`、`wake`，規則在 `StudyStill`）：從最後一次有動開始整段不算，5 分鐘以內又動了整段補上。番茄鐘停在那裡（倒數寫「沒動」），碰一下自己接著數，寵物說一聲，按一下可以補算；設定頁可以改 3／5／10／15 分鐘或照樣算。有動＝碰螢幕（`TouchWatch` 裝在視窗上，只看不搶）、打字、捲頁、語音、影片在播；Claude 從 Mac 改筆記不算。以前沒開番茄鐘是停 2 分鐘就不算、開著番茄鐘是都算，現在同一套規則。場景 `petstill`。
  - 白板縮放：剛捏下去不再停（以前筆跡圖沒準備好就在主執行緒當場畫、挖洞，實機 50～159 ms；現在背景做好、同一次縮放中補上，`layPinchInk`）。放手：先算好放手後看得到哪裡（`boardVisible(after:)`），畫布只擺一次；方塊以前排兩次，現在只排一次、放手那一下最多 8 毫秒，其他的先整個縮放、接下來幾格再排（`refineSoon`）；離畫面很遠的圖先藏起來不擺（`parkedImages`，用 alpha，不用 isHidden），移過去、縮小到看得到才擺。模擬器（94 個方塊、165 張圖、3000 筆）放手 167～661 ms → 50～88 ms；一直縮小很快、筆跡圖還沒做好時，最外圍的筆跡會慢半拍出現。**要用圖片視圖的 frame 之前先看 `isParked`**。
  - 卡頓紀錄多了：`busyMs`（那一格主執行緒真的在忙多久，比 ms 小很多＝不是 App 的程式）、`paces`（每種動作的格數、超過 20／33 ms 的格數）、「送出畫面」「重排：畫布／方塊／圖／線」「選取方塊」；活動多了「方塊裡滑」，左右捲也算「白板捲動」。
- **v12.17.75 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.75.ipa`：從備份還原**（使用者 12/25 同意的做法）：
  - 設定 → 備份 → 從備份還原：雲端上的某一天、備份資料夾裡的、自己選一個 zip。先看裡面有哪幾本（可以搜尋），再決定。
  - 只拿回一本：放成新的一本「名字（備份 12-24）」，現在的完全不碰。大綱、書籤、捷徑、隨手記、封面照片、HTML 卡片一起；歷史版本不帶。白板裡面的筆記本，現在已經刪掉的一起拿回來，還在的照樣連到現在那一本。
  - 整份換回去：先全部解到 `Application Support/還原`、每個檔核對過 CRC，問一次，App 自己關掉，再點開時才換。現在的整份搬到「還原前-日期」（不刪、不會自己清掉），設定裡可以換回來或刪掉。筆記放在另外選的資料夾時不支援整份換。
  - 空間不夠（解開的大小＋300 MB）就不做、先說要多少。下載一段 8 MB，斷線、切到別的 App 會接著抓；熱點先問。
  - 重裝 App 之後，雲端的「筆記軟體備份」資料夾會先找以前那一個（以前會又建一個，舊的看不到）。
  - 複製筆記本的換編號抽出來共用。
  - 實機要測：真的從 Google 下載（從來沒有真的連過）、大的備份要多久、整份換一次再換回來。
- **v12.17.74 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.74.ipa`**（使用者：寵物提議「1 3 4 其他可以做的全採納」；丟球折返跳針；拿掉 My Logbook；首頁拖曳不順、資料夾放進資料夾一直閃；筆盒三條線點下去縮到最近的角落）：
  - 寵物：兩隻一起出來（設定頁選；筆記本裡預設一隻；輝夜＋彩葉有專屬對話）、離開 40 分鐘以上帶東西回來（42 種，一天最多 3 次，念越久越容易稀有）、圖鑑、每天的日記（晚上 8 點後，日誌「這一天」下面；前幾天沒寫的會補）、節日和考試前後的招呼（含農曆）、雷射筆（這時 Pencil 是光點，15 秒沒動自己結束）、躲貓貓（躲在首頁封面後面，55 秒找不到自己出來）、戴東西（14 種，照熟度解鎖，可以調大小位置）、合照（只要加入照片的權限）、聊天（Apple 智慧，每句開新的 session）。
  - 丟球：一丟出去就先算好整段路，牠們直接跑到會停的地方；撿到停一下再轉身。
  - 首頁拖曳重寫（`HomeDrag.swift`）；「回到上一層」改成浮在上面，不會把整頁往下推；空的資料夾也放得進去。以前長按看選單、拖到一半取消，「放到最後」會一直留著：現在真的拖動才出現（`active`），6 秒沒動靜一定收掉。
  - 番茄鐘念到一半離開 App（使用者：有時候會出去看 YouTube）：超過 2 分鐘先不算、番茄鐘停在離開的地方，回來時寵物問「是在念書嗎」，選有才補算（`StudyCenter.left/back/countAway`）；可以改成都算、都不算，「離開 5 分鐘叫我回來」預設開（使用者），每次離開只通知一次。iPad 不讓 App 知道去了哪個 App。在 Notee 裡的影片視窗、旁邊並排開著別的 App，分不出來，照算。
  - 音樂不會自己開始放（使用者：不一定都在家）：設定裡可以勾好幾個歌單（使用者有讀書用的、平常聽的兩個），點寵物 →「🎵 音樂」挑一個才放（`PetCenter.musicMenu`；番茄鐘開始的泡泡、日誌「這一天」也能放）；只停使用者在 Notee 按放的，他自己在「音樂」App 放的不動。
  - 一本一天不到 10 分鐘的不記（使用者；`StudyDay.least`、`shown`、`seconds`）：秒數照樣存著，念滿 10 分鐘整段算進來；開著番茄鐘念的一定算進當天總時間（`timed`）。
  - 提示音（使用者想用角色的聲音；不幫他抓有版權的，改成可以選自己的檔案）：內附 4 種（用算的）、自己的音檔或影片可以剪一段；念完／休息完、離開 5 分鐘各自設定（`ToneMaker.swift`、`StudyTone.swift`）。自己加的存 `_App資料/提示音/`，通知用的抄在 Library/Sounds。
  - 很長的文字方塊（使用者：白板上那個方塊看不到內容）：排好的圖超過 8192 像素高，系統拍出來整張空白、還存進快取，只剩框 → `MathRenderer.shoot` 分段拍再接起來；空白的不存（`isBlank`），讀到以前存的空白圖就丟掉重排。
  - 很長的方塊可以固定高度、在框裡用手指滑（使用者要求；`BoxReel.swift`、`TextBox.viewHeight`／`viewOver`）：貼上的內容排好超過 800 點高就自動這樣（看得到 560 點；長按那顆按鈕可以關掉自動），工具列多一顆切換全部顯示，拉下面的角調高度；滑到頭或左右滑讓給白板，Pencil 穿過去。舊的方塊不會自動變。寫在上面的筆跡不會跟著裡面滑。Claude 連線多 `viewHeight`（連接器 1.9.0）。場景 `tallbox`、`tallbar`。
  - 寵物的泡泡開著時，點旁邊就收起來（`PetHostView.outside`，裝在視窗上、只看不搶）。
  - 筆盒：點三條線＝縮成最近角落的圓鈕（`PenBoxModel.tuck`，以前是收成原地的三條線），點圓鈕回到原本那一邊；縮在左下角、右下角時百分比和位置預覽會讓開。
  - 使用者沒選、不要再提：考你一題。
  - 實機要測：首頁拖曳（資料夾放進資料夾、停久打開、換位置、放到最後）、丟球折返、兩隻會不會擋、雷射筆用 Pencil、躲貓貓、戴的東西準不準（6 隻真的圖）、存照片、Apple 智慧聊天的繁中。

- **v12.17.73 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.73.ipa`**（使用者：番茄鐘跟寵物一起、可以自由調；行事曆多幾種模式；每天目標、寵物變熟「可以」；「有 apple music」；「寵物還能多弄一些功能嗎 好玩欸」）：
  - 番茄鐘（`StudyLog.swift`、`StudyCenter.swift`）：點寵物 →「番茄鐘」選模式（預設 25／5、50／10，可改、可加到 4 種）。倒數在寵物腳邊（`PetClock`：環＋分鐘，最後一分鐘跳秒），點倒數可以暫停、多 5 分鐘、結束；念完自動進休息，休息完由寵物叫、等他按才開始下一輪（`autoNext` 可改）。只記「幾點結束」，切出去、App 被關掉都接得上；人在別的 App 用本機通知。念書時寵物不說話、不走動。
  - 讀書時間：番茄鐘的時間＋沒開番茄鐘時真的在寫、在翻的時間（停 2 分鐘就不算），同一個每秒計數器所以不會重複；切出去的時間算「沒開筆記本」。存 `_App資料/讀書紀錄.json`，設定存 `番茄鐘.json`。
  - 日誌面板三種看法（`logbookMode`）：紀錄（原本的）、讀書時間（深淺＋時數、達標打勾）、心情；考試日有紅旗。下面「這一天」：念多久、離目標多少、番茄鐘幾輪、各本多久、心情三選一（以前的日子也能補）。晚上 8 點後寵物問一次心情。
  - 每天目標（預設 4 小時，可改可關）念到會慶祝；熟度 5 級（跟那一隻一起念 3、12、35、80 小時），每級多 3 句話，只升不降。
  - Apple Music（`StudyMusic.swift`）：開始念就放選的歌單，暫停、念完跟著停；設定在番茄鐘設定裡。**模擬器沒有音樂資料庫，完全沒有實測過**。
  - 跟牠玩（`PetPlay.swift`）：餵點心（一開始 3 個，每念 25 分鐘多一個）、丟球撿回來、猜拳。番茄鐘專心中不能玩，休息時可以。
  - 使用者說不用：讀書計畫、每一輪念什麼、太久沒碰的科目提醒。
  - 實機要測：寫字時倒數會不會擋、時間到的通知（切到別的 App、鎖螢幕）、歌單放得出來嗎、丟球和拖點心順不順、讀書時間準不準。

- **v12.17.72 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.72.ipa`**（使用者：「雲端空間不夠的時候先跳提示，不要備份新的，不要去刪舊的」）：
  - 雲端空間不夠（`GoogleDrive.fits`：要放得下這一份＋留 500 MB 給 Gmail）→ 跳提示（`BackupManager.driveFailed(noSpace:)`，有一顆開 Google 的空間管理頁），新的不傳、**舊的一份都不刪**。只有新的一份真的傳成功之後，才會刪掉第 7 份以前的（`prune`）。
  - 自動備份失敗：同一種問題一天只說一次（以前每次打開 App 都重新壓一次、再跳一次）；`lastBytes` 記上一次的 zip 大小，明顯放不下就不先壓。
  - 場景 `googlefull`（空間不夠的提示）。實機要測：跟 v12.17.71 一樣，還沒測過的都還在。
- **v12.17.71 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.71.ipa`**（使用者：做寵物，不要內建的、要 petdex.dev 那種；語音詞庫改成一個一個、可以增加刪除；Google 備份要整份）：
  - 寵物（`Pet*.swift`）：動作圖照 petdex／Codex 寵物的格式（8 欄 × 9 列，新版 11 列，每格 192×208；一列一種動作，每格的時間照 petdex 桌面版）。App 自己從 petdex 給其他 App 用的清單（`https://petdex.dev/api/manifest`）下載，存 `_App資料/寵物/`；設定和考試日期在 `寵物.json`。**圖是網友畫的同人圖，不可以放進這個公開的 repo**。
  - 第一次打開自動下載使用者指定的 6 隻（`PetCenter.starters`：kaguya-2 是預設、anya-2、pochita、iroha、capvolt、reze），沒網路下次再接著。換一隻、加一隻：點寵物 →「換一隻、設定」，或首頁設定 → 寵物：網站上挑（內建瀏覽器，點進某一隻按「養這一隻」）、貼連結、自己的圖（已經是動作圖就直接用；一張圖就去背後用程式做動作，`PetMaker`）。
  - 網友的圖有壞格（reze 打招呼第二格是一條示意圖）、空白格：`PetSheet.usable` 用同一列前面的格子補，不然播到那裡會閃。
  - 會做的事（`PetCenter`，每秒看一次）：寫字、打字＝忙（running）、翻頁＝看（review）、90 秒沒動＝等（waiting）、5 分鐘＝睡；每天第一次打開打招呼（考試倒數、上次寫到哪）；一天拿一頁以前寫的來複習（隔 1、3、7、14、30、60 天沒動的先挑；`ActivityLog.latest`）；連續念 50 分鐘叫休息；1～5 點還在寫勸一次；存檔、備份失敗會難過，備份好了會跳。首頁會自己走動，筆記本裡不走。
  - 互動（使用者：要可以動、有互動、可以移動）：點＝說話、按住＝摸（冒愛心）、拖＝移動、用力甩＝衝過去（撞到邊會難過）；閒著時自己走、做小動作，筆記本裡走動預設關（`walkInNote`）。
  - 台詞（`PetTalk.swift`，只用 Foundation）：點一下說一句加油的話、再點換一句（說過一輪才重複），6 隻各有自己的口吻，自己加的用一般口吻；多半是加油，偶爾看情況（今天還沒寫、寫很多、半夜、兩週內要考）；摸、甩、打招呼、叫休息也是牠的口吻；倒數、今天幾頁在下面一行小字。**全部照個性自己寫，不抄原作台詞**；`{我}` 換成牠的名字（輝夜、安妮亞用名字叫自己）。輝夜是《超時空輝夜姬！》的，不是四宮輝夜。
  - `PetHostView` 放在 App 主畫面的同一層、緊接在上面（直接放視窗裡會蓋在設定視窗上面），只有寵物和泡泡接手指，Pencil 一律穿過去；下筆在旁邊（`PetCenter.pen(at:)`）就跑開，停筆 25 秒走回來。換格子是 CALayer 的 `contentsRect` 動畫，系統在背景播。
  - 語音詞庫（`VoiceWordsPage.swift`）：小標籤一個一個，上面加（詞、常聽錯成），點一下改、× 刪、6 秒內可以復原、可以搜尋；改了就存。存檔格式沒變（一行一個，Claude 連線照舊）。刪掉的內建詞記在 `voiceRemovedWords`，改版不會加回來。
  - 修掉：從筆記學到的詞每掃一次就把上次學到的整批丟掉、下一次才又回來（`VoiceLearn.scanNow` 連自己上次的結果也排除）。
  - 備份：本來就是整份（整個資料夾壓成 zip），「只留最近 7 份」這句讓使用者以為只備份最近幾本 → 說明改寫、上次備份顯示幾本；備份前先存一次設定；連上 Google 後顯示雲端上有幾份、還剩多少。上傳前先問雲端空間（`about.get`，drive.file 可以用）；不夠時的做法 v12.17.72 改掉了。自動備份只用 Wi-Fi（使用者常用手機熱點）。
  - 還沒做：從備份還原的按鈕（現在要自己下載 zip 解壓）。
  - 實機要測：寵物順不順、寫字會不會被擋、點（台詞像不像）、按住摸、拖、甩、寫到旁邊會不會跑開；自動下載 6 隻；網站上挑一隻；自己的照片去背；.70 的 Google 登入上傳、語音全部（使用者 12/25 早上才試）。
- **v12.17.70 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.70.ipa`**（使用者：Google 要像平常網站一樣直接出登入畫面；語音「上一版真的太慘」「直接換了沒關係」「最主要還是看效果」）：
  - Google 登入：編號（使用者 2026-12-24 自己在 Google Cloud 建的，個人模式）寫進 App，設定裡只剩一顆「用 Google 帳號登入」，按了先跳系統的「要用 accounts.google.com 登入」（名稱是 `CFBundleName`，這版改成 Notee），按繼續就是 Google 的登入頁。不登入直接問 Google 確認過編號和回呼都認得；實際登入、上傳只能實機測。只有建立編號的那個帳號登得進來。
  - 語音換成在 iPad 上跑的 Qwen3-ASR 台灣國語微調版（Maxkuo，CC BY-SA 4.0，要標示出處），用 transcribe.cpp 跑。設定 → 語音輸入的模型：大的 1.5 GB（建議）、小的 0.7 GB；第一次按麥克風會問一次。還沒下載、載入失敗就用內建辨識。
  - 流程：麥克風 → Silero 斷句（停 0.75 秒；一句一個方塊時 0.95 秒）→ 第一次聽（給附近寫過的術語，最多 24 個）→ 轉繁 → 同音字改回術語 → 需要的話帶著提示再聽一次（`VoicePick.second`：斷詞斷不出來又像某個術語、三個字以上整串同音但不敢直接改、像在念數學式就給整段念法「sin 平方 theta」、「英文＋第幾章、第幾題」給課本作者的名字）→ 合併（第一次就聽對的術語不准改；數學式是兩次整句選一個，`SpokenMath.better`）→ 使用者詞庫的「聽錯 → 正確」→ 贅字、改口 → 口述數學式。內建辨識只拿來顯示邊講邊出來的字。
  - 內建常用詞 `tools/voice_glossary.txt`（約 550 個，寫法照使用者筆記的譯名）；簡轉繁 `tools/s2t.txt`（OpenCC，Apache 2.0）。
  - Apple 智慧只在規則處理不了的句子才叫（`VoicePolish.worthIt`），改壞了不用（`sane`）。使用者的 iPad 有沒有開、好不好用沒測過。
  - 成績（電腦念的句子，不是使用者的聲音；錯字率／術語聽對／整句全對）：封存到最後才跑一次的 40 句——大的 2.6%／93%／83%、小的 2.4%／93%／78%；加上回音和雜音——大的 5.1%／87%／68%、小的 8.6%／79%／60%。真人課堂錄音 60 句：大的 5.2%、小的 4.5～6.9%。之後又改過挑詞的規則（同音但不敢直接改的再聽一次、寫對的詞不算怪、念數學式的整句再聽一次、「英文＋第幾章」帶課本作者的名字），一般句子要重聽的從約 20% 降到 8%；同樣那 40 句再跑變成大的 1.4%／97%／93%、小的 1.4%／95%／85%（看過答案才改的規則，不算獨立驗收）。口述數學式 18 句兩個模型都對 16 句（不算大小寫，用聽的分不出 E 和 e）。
  - 剩下的錯多半是模型本身：講英文 boundary condition 偶爾自己翻成「邊界條件」、「秩」聽成「至」、少一個「的」。
  - 第一次載入要現場編譯顯示卡的程式（推測十幾秒，之後系統會記住）→ 下載完就先載入一次（`VoiceModels.warmUp`）。
  - 使用者說聽錯：請他打開「讓 Claude 連進來」再講幾句，讀 `/perf` 的 `voice`（最近 30 句：第一次、第二次聽到什麼、給了哪些詞、花多久；只在記憶體）。
  - 比較用的分支 `proto/voice-bench`（考題、跑分程式；真人課堂錄音 60 句＋電腦念的物理句）。Apple 的引擎在雲端跑不了，沒有比到。
  - 實機要測：Google 登入和上傳；下載模型（退到背景會不會繼續）；第一句等多久、之後一句等多久；中英夾雜、數學式、離遠一點；講到一半切出去再回來；記憶體夠不夠（大白板開著時）。

- **v12.17.69 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.69.ipa`**（使用者：筆跡多、圖多時的效能；整個 App 檢查有沒有要修的；白板最多放大到 300%）：
  - 白板最多 300%（`NotebookView.maxZoom`）。
  - 筆跡多：一次改很多筆（刪、移、換色、複製、搬區塊、套索）整頁筆跡只讀一次、只寫一次（`StrokeBatch.swift`）；選很多筆的外框改成畫格子再描邊（`SelectionOutline.swift`）；PDF 頁有螢光筆才分兩層（`NotePageView.hasInkOverlay`）；寫每一筆時的圖形校正、分數線延長不再重讀整頁。
  - 圖多：照片匯入在背景讀、縮小，沒有透明的存 JPEG（以前一律 PNG，檔案大十倍）；系統做不出縮圖時自己縮（`ImageDisplay.decode`）；卡片封面在背景畫、沒改過的不重畫（`cardCoverRevision`）；拖浮動視窗時不再一直重讀整本。
  - 翻頁：看得到的頁先建，附近的分幾格建（`updateLoadedPages`、`buildNextPage`、`Store.preloadDrawing`）；PDF 背景畫可以取消。
  - 存檔安全：讀不出來的檔案改名留在旁邊（`讀不出來-時間-原檔名`），不會被當成空白、接著被蓋掉；首頁清單多一份 `library-備份.json`；離開前景時跟系統要時間寫完；搬頁、搬資料夾、複製、最近刪除只要有一步存不進去就整個不改並跳提示；背景做完的事不會寫回已經關掉的筆記本（`stillOpen()`）。
  - 其他修掉的：分冊存檔會弄掉大綱層級、圖釘；Claude 加方塊時蓋掉使用者那幾秒的修改；手勢被系統打斷（跳通知、手掌）卡在半路；語音準備中按完成又打開麥克風；內建模板每次打開編號都變（設成預設會失效）；主頁位置不對的列搬頁時整列不見；旁頁拖到別列時整頁重建；好幾張圖一起拖進白板會疊到；隨手記全開時最上面露白條。
  - 量到的（雲端模擬器，前 → 後）：8000 筆的白板圈 194 筆，從畫布拿掉 6.5 秒 → 39 ms、移動每格最慢 0.2 ms、上一步 57 ms、複製 58 ms、刪除 41 ms、搬區塊（258 筆）36 ms；120 頁快速翻頁超過 50 ms 的格數 11 → 5；PDF 頁主執行緒 24.6 → 0.4 ms；165 張截圖的白板逛一圈 1305 MB → 136 MB（縮回 30% 92 MB）；一次放 14 張大照片 2.9 秒、主執行緒最久停 196 ms，一張 3973 KB → 1185 KB；首頁封面主執行緒 370 → 16 ms。
  - 實機要測：iEM、微積分、griffiths 打開多久（讀 `/perf` 跟 v12.17.65、66 的數字比）；筆跡很多的白板選取、拖、上一步；很快地翻頁；放到 300% 字和圖清不清楚；PDF 頁用螢光筆畫過黑色手寫會不會蓋住；一次放很多張照片、好幾張一起拖進白板；隨手記全開；拖筆盒；語音輸入按完成；把內建模板設成預設後重開 App 還在不在。
  - 還知道、這版沒改：`ImageTextCache`、`ImageGlyphCache` 沒有上限（都很小）；`restoreSnapshot` 遇到分區儲存的頁中途失敗不是整個還原；在筆記本裡切換筆盒會清掉那一本自己的筆（v12.3 的設計）。
- **v12.17.68 已編譯、安裝檔在 `../安裝檔/NoteApp-v12.17.68.ipa`；App 顯示名稱改成 Notee**（bundle id、資料位置、備份檔名、連線名稱都沒改）：
  - 拖 HTML 進白板（v12.17.67 起）：內容、檔案、附帶的純文字都讀回來再判斷（`receiveDroppedWeb`、`placeDroppedWeb`）。使用者 iPad 上「讀不進來」的原因仍是推測（Mac 拖檔案多附檔名的純文字 → 走文件匯入、不收 .html）；再失敗讀 `/perf` 的 `drops`（最近 10 次的型別、大小、錯誤）。
  - 白板貼上整則夾著 ```html／svg 的回覆 → `HTMLCard.split` 拆成 Markdown 方塊＋HTML 卡片往下排（`pasteMixed`，一步復原）。使用者沒有明確要這個，是我先加的。
  - HTML 排版逾時會重試（`HTMLCardRenderer.snapshot` → `attempt`，10／12／8 秒，第三次 `offlinePage` 擋掉外面的函式庫）；以前第一次網頁啟動太慢就放棄，卡片不出現或整段變原始碼。貼整則回覆等數學式排好最多 25 秒（以前 8 秒，卡片會疊到上面的框）。
  - 場景 textpaste、htmldrop、pastemix（第三次不等函式庫，少了靠函式庫的數學式）、htmlcard、home、pastehtml、dropfile 全部通過、截圖看過。實機還沒測：從 Mac 拖 .html、貼整則回覆。
  - 模擬器：機器剛開機負載 500 多、常整台停住（不是 App；`SelfTest.startHeartbeat` 的心跳可以分辨）。sim.yml 會等負載降下來，邊跑邊把紀錄推到 `ci-live` 分支（progress.txt、*.launch.txt、截圖、當機報告），沒跑完也看得到。
- **雛形分支（沒有合併到 main，使用者要才合）**：`proto/notion`（從 Notion 匯入到白板，做到一半，見「還沒做」）、`proto/mac-app`（Mac Catalyst，macOS 14 以上、Intel 可，release `proto-mac`，說明 `docs/mac-app.md`、同步的選項 `docs/mac-sync.md`）、`proto/cards`（概念卡，一張卡一篇 md）、`proto/desktop-web`（瀏覽器版，停了）。
- **v12.17.66 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.66.ipa`**（使用者：白板可以貼上 Claude 對話回覆的 HTML；不影響功能的效能都優化一遍；12/22 13:26 開 iEM 閃退的 .ips）：
  - 閃退原因：每個數學式／Markdown 方塊都整張留著 4 倍大的圖，Image IO 4.4 GB。現在 `MathRenderer` 只記大小（`數學式快取/大小.json`），圖在背景照螢幕需要的清楚度讀（`load(level:)`，一次 3 張），離畫面遠的放掉（`TextBoxView.releaseMathImage`、`NotePageView.refreshStaleTexts`）；PNG 壓縮、寫檔、清快取改背景；記憶體警告時清快取（`MemoryTrim.warned`）。
  - 打開白板只排附近的方塊（`distant`、`laidDistant`），UITextView、8 個控制點用到才建；縮放中從外面進來的方塊補內容（`fillTextsWhilePinching`）。數學式排版失敗、逾時會自己重試（31 秒後，最多 3 次）。
  - 模擬器 bigboard（822 個方塊）：打開後 162 MB（全部的圖都留著要 2189 MB）、縮放放手 15～36 ms（v12.17.49 是 114～301）、捲動 3 秒 180 格最久 26 ms（以前 163 格、221 ms）。
  - **實機基準（v12.17.65，`/perf`）**：iEM 打開卡 6420 ms、4450 MB；微積分 2084 ms、292 MB；griffiths_claude 3183 ms、2931 MB；首頁 37 MB。裝好新版後照樣讀一次比較。
  - HTML 卡片（`HTMLCard.swift`）：貼上整段 HTML／SVG（含 ``` 包起來的）→ 排版拍成圖的卡片（`ImageBox.url` = `htmlcard:<24 位編號>`，深色加 `#d`；原始碼存 `_App資料/HTML卡片/`，照內容編號、不會清掉）；點一下開浮動視窗操作，相機鈕把現在的樣子換到卡片；拖進來、「檔案」選 .html／.svg 也可以。一小段的（Claude 對話裡的小工具）套一份同樣的外殼 CSS。安全：CSP 只准幾個函式庫網站、擋換頁、不留資料。React／JSX 的 artifact 不支援（貼成文字）。
  - 場景 `htmlcard`（全部通過）、`remotefit` 11／11、`linkdrop` 7／7、cutmd、editwrap、mathgap、underline、textsplit 正常。sim.yml 的 htmlcard、bigboard、linkdrop、remotefit 改成等 `[場景結果]` 才截圖（12/22 雲端機器很慢，20 秒跑不完）。
  - 還沒處理：拖有筆跡在上面的圖時整張白板畫布換兩次；選很多筆移動、縮放的第一格；筆跡很多的頁。
  - 實機要測：iEM、griffiths 打開多久、會不會閃退；放大後數學式清不清楚；快速捲動、縮放時方塊有沒有慢半拍出現；從 Claude App 拷貝 HTML 貼上、打開操作。
- **v12.17.65 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.65.ipa`**（使用者：AI 加的圖釘在清單裡沒顯示）：Claude 連線給的圖釘分組（例如「章」）沒登記進 `pinGroups`，`PinListView` 只列「不分組」和登記過的分組 → 那些圖釘清單裡看不到。`NotebookData.allPinGroups`（登記的＋圖釘上用到的）給清單和「移到分組」選單用；RemoteMarks 加、改圖釘時新分組登記起來。場景 `remotefit` 11／11、最後打開圖釘清單截圖。griffiths_claude 現在讀到 4 個圖釘（第 2、4、5 章＋圖釘 4）、0 個區塊；使用者截圖上的藍色 2.1／2.2… 圖釘不在資料裡（可能已被刪掉），沒查到原因。
- **v12.17.64 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.64.ipa`**（另一個 Claude 對話用白板後的回饋，使用者轉達）：
  - 座標讀寫一致：寫進去的 x、y 以前當成字的左上角、讀出來是外框 → 有框的方塊差 x−8、y−5。現在寫的 x、y 也是外框（`RemoteAPI.placeOuter`，makeBox 最後、applyChanges 最後才算）；新增 `w`＝外框寬（`setOuterWidth`），`width` 還是字的換行寬度。
  - 量大小不用打開（`measureBoxes`）：畫面量到的優先（by screen），其他數學式／Markdown 方塊請 MathRenderer 排好再用快取算（by layout），一般字用系統字型（by text）；measure 可給 ids、x/y/w/h、visible=1。加方塊自動往下排前先把數學式排好（下一個不會疊上去），回傳的大小也是真的。
  - notes_read 可給 x/y/w/h 或 visible 只回那塊的方塊、圖、連線；白板多回 `frames`。
  - 區塊自動撐大（`grownFrames`，只在 Claude 連線改的時候）：這次改過、新加的方塊中心在區塊裡但超出 → 區塊撐大包住（多 16），跟方塊同一步上一步；回傳 `framesGrown`。
  - 區塊的讀寫（notes_marks／notes_edit_marks）v12.17.43 就有，那個對話是舊的工具清單（桌面 App 要重開才載入新工具）。
  - 連接器 1.7.0；場景 `remotefit`（9／9）。
- **v12.17.63 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.63.ipa`**（使用者：區塊拖到邊緣要能捲；點一下區塊就可移動，裡面的東西通常不動；區塊要有裡面顏色；順便加 Claude 能用的指令）：
  - 點區塊裡任何地方（包括裡面的字、圖）＝選取整個區塊（使用者選的；以前只有縮到 30% 以下才這樣），再點一次取消；選取後按住拖＝連內容一起移動（原本的 frameBodyPress）。點兩下區塊裡的方塊也是選區塊，點兩下空白處照樣新增方塊。正在打字的方塊、選取中的圖片照舊（`tapKeepsCurrentSelection`）。`handleSingleTap` 改成 `singleTap(at:)`（自動測試直接呼叫）。
  - 區塊工具列多一顆手指鈕「編輯裡面」（`startFrameEditing`／`finishFrameEditing`、`editingFrameID`，橘色虛線框）：可以點、拖裡面的東西；點區塊外面或選別的區塊結束，這段時間動過、新加的方塊和圖片沒整個拉出去但超出邊界的拉回裡面（整個拉出去的當作拿出來）。
  - 拖區塊（標題或選取後按住）到畫面邊緣自動捲動：`FrameDragScroller` 當 `edgeDragTarget`，上下走原本的自動捲動、白板左右邊緣也捲；捲動時截圖跟著手指（`frameDragFollowScroll`）。
  - 裡面的顏色：`BoardFrame.fill`（文字方塊的調色盤）、`fillAlpha`（淡 0.12／中 0.25／深 0.45／實心 0.9；0＝沒有底色；nil＝以前的外框色 0.10）。工具列調色盤分「外框」「裡面」「裡面的深淺」。
  - Claude 連線（連接器 1.6.0）：區塊 fill、fillLevel、dx／dy（連內容移動，`remoteMoveFrame`）、collapsed、fit（`remoteFrameAction`；這三個要白板打開著）；連線 fromSide／toSide 收 top／right／bottom／left、上右下左；`POST /notebooks/{id}/undo|redo`（times，`remoteUndo`）→ notes_undo、noteapp.py `undo`；`GET /templates` → notes_templates、noteapp.py `templates`；加方塊、改方塊收 `template`（模板名稱）。
  - 場景 `frametap`（8／9：「選著區塊時點外面的方塊」照舊只取消選取、不會直接選方塊，跟以前一樣，沒改）。
  - CI：sim.yml 每個 simctl 加時間限制（perl alarm）、記 `progress.txt`、場景那一步 14 分鐘上限。12/19 下午 GitHub 的 xcode-27 機器卡住好幾次（超過 30 分鐘也停不下來，要手動 cancel），不是 App 的問題。
  - 實機要測：點區塊裡的字選到整個區塊、按住拖、拖到邊緣捲動；編輯裡面、拖出邊界被拉回；裡面顏色和深淺。
- **v12.17.62 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.62.ipa`**（使用者：補箭頭接不到方塊上面；上一步要能讓箭頭消失）：拉線放手接到哪一邊改成手指離哪條邊最近（`BoxLinkPath.dropSide`；以前照離起點最近的邊中點，扁寬的方塊幾乎都接側邊）；已經有同方向的線、這次接的邊不同 → 改接（不再直接拿掉），邊一樣才拿掉；`toggleLink` 改走 `setLinksRecorded`、`addLinkedText` 登記 `restoreTextsAndLinks`（以前兩個都不能上一步）。場景 `linkdrop`（7／7 通過）。實機要測：拉到方塊上緣接上面、上一步。
- **v12.17.61 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.61.ipa`**（含 v12.17.60 拿掉筆跡診斷）：使用者 griffiths_claude 白板書下面那個 3520 點寬的 Markdown 方塊（Claude 連線加的，fixedWidth 3520）只剩框、字不顯示（匯出圖也空）→ `MathRenderer` 排版網頁寬 = 寬度×2，拍出來 14080 像素寬，拍照拿到的是空白圖。改成 `renderFactor(width)`＝min(2, 3800／寬度)，拍好 `normalized` 調 scale 讓大小照舊用 `scaleFactor` 換算；快取讀回也照這個 scale；用小倍數排的快取 key 多 `rf…`（舊的空白圖不再用）。場景 `widebox`：舊倍數 2 → 有字像素 0，新做法有字。太寬的方塊放大看會比較糊（3520 點寬約 1.08 倍）。實機要測：那個方塊字出來沒、放大清不清楚。
- **v12.17.58、v12.17.59（診斷版，安裝檔在 `../安裝檔/`）**：使用者更新 iPadOS 27.3 後說筆跡寫不出來 → 加 `InkDebug.swift`（window 掛只看不搶的手勢、畫布 touchesBegan、開始寫／寫完，`GET /debug/ink`）和場景 inkhit、inkhitboard。讀到的紀錄：App 完全沒收到 Pencil 觸控；最後是 **Pencil 沒連上 iPad**（使用者自己的問題，不是 App）。以後說寫不出來，先請他確認 Pencil 連線、電量。v12.17.60 已拿掉診斷碼（使用者要求；場景 inkhit、inkhitboard 留著）。
- **v12.17.57 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.57.ipa`**：
  - 預設模板也用在拉出來（`newLinkedBox`，不再照來源的樣子）、圓盤貼上（`pasteNewText`；Markdown 方塊的畫記回預設）、語音一句一個方塊、圖上的字變方塊（`applyDefaultTemplate`）。
  - 使用者：編輯時下面的字不見、字多的方塊不顯示 → 白板上輸入中的打字區（`TextBoxView.relayout` 的 area）以前只到方塊上緣往下 900 點，長方塊超過的字輸入時被切掉（看著下半段點進去就整塊像不見）；現在照字需要的高度＋400 點。**「字多不顯示」推測是同一個原因，沒能在實機確認**；使用者白板上的長方塊匯出圖正常。
  - 場景 templates 多了拉出來、貼上、60 行長方塊輸入（全部通過）；editwrap 正常。實機要測：長方塊下半段點進去輸入、拉出來的方塊照模板。
- **v12.17.56 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.56.ipa`**（使用者：卡片樣式下面要能選模板、自己新增，預設不只一個，建立時字級那些也能設）：`TextTemplates.swift`：`TextTemplate`＝框（fill／fillMode／shape）＋字級（A4 為準）＋粗體＋字的顏色（nil＝自動）＋對齊＋畫記；存 UserDefaults `textDefaultTemplates`（全部筆記本共用；第一次有「標題」「藍框」「重點」三個）。卡片樣式面板最下面「模板」：點一下套用（`NotebookView.applyTextTemplate`，一步復原）；長按：編輯、用選取的方塊更新、設成新方塊的預設／取消、複製一份、刪除；「＋ 新增」照選取的方塊先填好，開 `TextTemplateEditor`（名稱、字級輸入＋加減＋常用、粗體、對齊、字的顏色、畫記樣子和顏色、框）。設成預設（`textDefaultTemplateID`）→ `createText` 點兩下新增的方塊照模板；選「沒有框／藍框」、按「存成預設」會取消模板預設，白板設定那顆顯示「模板：名稱」。只有點兩下新增的方塊套模板（拉點、貼上、語音、Claude 連線照舊用框的預設）。場景 `templates`（全部通過）、`templateedit`（新增畫面）。實機要測：長按模板的選單、新增畫面輸入字級、設成預設後點兩下新增。
- **v12.17.55 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.55.ipa`**（使用者：有一本專門寫題目、寫完傳給 Claude 看，要能整本清掉）：筆記本 ⋯ 最下面「清除所有頁面…」（分冊不顯示），確認後 `NotebookView.clearAllPages`：只留一張空白頁（照第一頁的紙張、大小；PDF 頁換成 A4）、大綱書籤圖釘旗子清掉；先存歷史版本「清除所有頁面前」（直接 makeSnapshot，不走 autoSnapshot 的 2 分鐘限制）、有內容的頁進最近刪除；可上一步（筆跡檔不刪）。場景 `clearall`（全部通過）。
- **v12.17.54 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.54.ipa`**（使用者：筆記本跟白板的旗子要不一樣，筆記本像以前）：`PlaceMarkButton` 筆記本＝點一下插旗子／跳回並互換（`placeMarkTapped`）、長按 0.35 秒出清單；白板照 v12.17.38 點一下出清單。頁面上的旗子（顯示、拖動）兩邊一樣沒改。場景 flagcard 正常；按鈕的點、長按只能實機測。
- **v12.17.53 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.53.ipa`**（使用者：概覽移頁怪怪的、旁頁沒辦法移去其他頁）：概覽裡旁頁拖到別列以前會把整列搬過去 → `NotebookView.moveSidePage(pageID:toRow:beside:)` 只搬那張（放在某張上＝換到那張的位置、那張往外推，主頁上＝右 1；放在列的空白處＝接在最右邊；一步復原）；主頁拖到別列照舊整列移動。概覽縮圖改快取（`OverviewThumbStore`、`OverviewThumb`）：以前拖曳時每次經過一列，全部縮圖都在主執行緒重畫（/perf 量到 120～700 ms 一次）。場景 `sidemove`（全部通過）。實機要測：旁頁拖到別列的主頁、旁頁、空白處；拖曳順不順。
- **v12.17.52 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.52.ipa`**（使用者：輸入中點不到框外面的字）：`TextBoxView.relayout` 輸入中以前照頁面右邊換行，但能點的範圍只有方塊本身 → 固定寬度照方塊右邊換行、自動寬度照 `maxWidth` 換行；框的寬高照真的排出來的字（`usedRect`）算；`point(inside:)` 輸入中字的範圍也算（`typedTextRect`）。場景 `editwrap`（固定寬度、自動寬度都：字在框裡、最後一個字點得到）。實機要測：長的 LaTeX 方塊輸入時點各處放游標。
- **v12.17.51 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.51.ipa`**：
  - 圖片工具列（單張、整組）改成剪下、拷貝、複製一份的順序（跟文字一樣）。
  - 剪刀剪題目到旁頁（使用者：沒有 PDF 的頁貼上的題目照片，貼過去變整張）：`cropInkToSidePage` 以前圖片中心在框裡就整張搬；現在框只蓋到一部分就只剪那一塊（`NotebookView.cropImage(_:fraction:)` 存成新圖），整張在框裡才整張搬；旋轉過的、卡片、小圖、影片照舊。場景 `cropside`（旁頁只有左上紅色 200×200）。實機要測：剪題目到旁頁、旁頁的圖清不清楚。
- **v12.17.50 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.50.ipa`**（使用者選：白板封面＝離開時的畫面＋可自選）：
  - 白板封面預設＝離開時看到的畫面（`NotebookView.saveLeaveCover`：只拍 `outer` 捲動區、寬 440 像素；主執行緒編碼、背景寫 `_App資料/封面/<id>-畫面.jpg`）。**時機：`NotebookEditorView` 的 `.onChange(of: library.openNotebook?.id)`（回首頁、換分頁那一刻白板還在畫面上）＋ App 進背景**；`willMove(toWindow:)` 不能用（關掉後 SwiftUI 不一定把畫面拿掉，CI 上從沒呼叫）。還沒有畫面的舊白板照以前畫整張。
  - 長按首頁卡片 →「封面」（`CoverStore.swift`、`LibraryView.coverMenu`）：自動（白板＝離開時的畫面、筆記本＝第一頁）、選一張照片（PhotosPicker，縮到 900 像素存 `<id>-照片.jpg`）、純色＋名稱（9 色，`CoverStore.colorCover`）。`NotebookMeta.coverKind`／`coverColor`；`LibraryModel.coverVersion` 變了首頁格子重讀。
  - 場景 `boardcover`：照片、純色、離開時的畫面都對；拍一次模擬器 119 ms。實機要測：離開白板後首頁封面是不是剛剛的畫面、換分頁、直接回 iPad 主畫面；長按選照片、純色、改回自動。
- **v12.17.49 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.49.ipa`**（含 v12.17.48；使用者：還是很卡，首頁甚至卡住、封面空白；這版只要順暢度）：
  - 首頁封面以前在主執行緒畫（白板封面要讀全部筆跡、每個數學式方塊讀 3 次快取檔＋寫檔案資訊）→ `Thumbnail.cover`：圖片小圖、筆跡圖（`renderInkOffMain`）、數學式 PNG 在背景準備，主執行緒只貼（`PageRenderer.coverAssets`）；超大白板（字畫出來不到 1.2 像素）不畫文字方塊。`MathRenderer.cached` 的「最近用過」改背景寫。場景 `coverperf`：主執行緒最多 46 ms，舊畫法 410 ms。
  - 白板縮放：以前兩指一捏下去，筆跡圖蓋不滿就在主執行緒畫一張約螢幕 3 倍大的圖，再整張複製挖洞 → `preparePinchInk`：捲動停下、縮放放手 0.6 秒後在背景畫好、挖好（`pinchPunched`）；縮放開始時蓋不滿就先用舊的、背景重畫；完全沒有才當場畫。
  - 卡頓紀錄（`PerfLog.swift`）：CADisplayLink 每格檢查，主執行緒停超過 50 ms 記下時間、activity（白板縮放／白板捲動…）和那段時間量到的工作（畫布換位置、圖片換清楚度、整本重排、頁面重排、文字方塊重排、縮放開始／放手、封面…）。**`python3 tools/noteapp.py raw GET "/perf"`（加 `?clear=1` 讀完清掉）**，只在記憶體、不存檔。之後使用者說卡，請他「讓 Claude 連進來」打開、照平常操作一兩分鐘，再讀 /perf 看是哪一段。
  - bigboard、imageboard 正常（模擬器捲動單格最久 150～220 ms，跟以前差不多，模擬器看不出來）。實機要測：首頁、進資料夾還卡不卡、封面會不會出來；白板兩指捏下去的那一下；讀 /perf。
- **v12.17.48 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.48.ipa`**（使用者：微積分白板開頭是引用 `>` 的 Markdown 方塊最下面一行被切到）：固定寬度的方塊 `#box` 以前是 display:block，第一段（引用裡的 <p>、開頭的 $$）的上邊距穿出方塊把內容往下推，量到的高度不含這段、從 (0,0) 拍 → 下緣切掉。改成 `flow-root`、引用裡第一段／最後一段邊距歸零、`renderBox` 多回傳位置照真的位置拍；`layoutRevision` 11（所有數學式、Markdown 方塊會重排一次）。場景 `quotecut`（全部完整）、mathwide、mathgap 正常。實機要測：那個方塊、其他 Markdown 方塊重排後有沒有變怪。

- **v12.17.47 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.47.ipa`**（使用者：v12.17.46 還是很卡，縮放、移動；微積分白板 165 張截圖、105 張成組）：
  - `NotePageView.refreshImageResolution`（`adaptiveImages`）：以前「縮小不降」，放大看過的圖一直留大圖；現在離畫面遠（畫面外再一個畫面）的降到 512，看得到但解碼比需要大 4 倍以上的也降。白板捲動時 `updateBoardWindow` 換畫布位置後也呼叫（以前只有縮放放手）。
  - 不再對每張看得到的圖先跑 Vision 找字（`ImageGlyphCache.read` 預讀拿掉），長按時才找（第一次長按會跳「正在找圖上的字…」等一下）。
  - 場景 `imageboard`（sim.yml 多等 60 秒；165 張 1920×1080、兩張一組）：舊做法逛一圈圖解碼後共 1305 MB，新做法 136 MB（遠處 300%）／92 MB（縮回 30%）；模擬器捲動格數兩邊一樣（沒顯示卡，看不出順不順）。imagetext 正常（要多等，sim.yml imagetext 多 30 秒）。
  - 實機要測：微積分白板縮放、移動順不順；捲過去的圖會不會先糊一下再變清楚；長按圖上選字第一次要等多久。

- **v12.17.46 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.46.ipa`**（使用者：最近什麼都卡，選資料夾、拖卡片；又一份 .ips：v12.17.44 在背景時主執行緒 `refreshOverviewWhenIdle` → `renderInk` 配置失敗，CG Raster Data 2.3 GB）：
  - 整本存檔改背景（`Store.saveNotebook` → `pendingNotebooks`＋`saveQueue` 0.3 秒合併；`peekNotebook` 先拿記憶體那份；`finishPendingSaves` 也寫筆記本；`moveDirectory`、`deleteNotebook`、`copyAll`、`useFolder`、備份 `makeZip` 前先寫完）。以前每改一個方塊、拖一張圖都在主執行緒 JSON 編碼＋寫檔。
  - 首頁封面（`LibraryModel.cover` 改 async）：存 `_App資料/封面快取/<id>-<毫秒>.jpg`，背景讀；沒有才畫，一次一本（`coverBusy`），筆記本在背景讀（`NotebookDataBox`）。
  - 閃退：`refreshOverviewWhenIdle` 不在前景／不在畫面就不畫、改背景畫；App 進背景 `MemoryTrim.enteredBackground`（存檔寫完、`ImageDisplay`／`Store.imageCache`／`MathRenderer` 記憶體／PDF 快取清掉，白板 `overviewCache` 放掉）。
  - 場景 bigboard 最後一行：放手寫進資料 0.0 ms（模擬器那本 JSON 287 KB，主執行緒編碼一次 6 ms；實機大本會更多）、檔案位置對；undoink、imageink、home 正常。
  - 還沒處理：拖有筆跡在上面的圖時整張白板畫布換兩次（開始、放手）；每個文字方塊自己拿著數學式圖（不受快取上限）。實機要測：首頁第一次和第二次進資料夾、拖卡片、改方塊順不順；閃退還有沒有。

- **v12.17.45 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.45.ipa`**（使用者：圖、排版多的時候筆跡卡，尤其上一步）：
  - 上一步／重做以前 `reloadPageView` 整頁重建（每張圖重新解碼、每個文字方塊和數學式重排；白板上 822 個）＋主執行緒存檔 → 改成 `NotePageView.swapCanvas(showing:)` 只換畫布（`canvas` 改 `private(set) var`，`configureCanvas` 共用設定；照抄舊畫布的 frame、縮放、捲動位置、工具、isHidden；舊畫布 0.25 秒後拿掉）；`reloadPageView` 刪掉。
  - 筆跡存檔一律 `saveDrawingLater`（以前 1500 筆以下在主執行緒存）；`changedRect`、復原後重選改用 Set 查表（以前兩兩比對）。
  - 場景 bigboard 最後一行：822 個方塊＋3000 筆的白板，上一步 118 ms、重做 53 ms，筆數、檔案都對、方塊沒重建；undoink、imageink 全部正確。舊做法沒量（推測跟以前縮放重排一樣是秒級）。
  - 實機要測：圖多的頁、iEM 白板按上一步順不順；上一步後有沒有殘影或筆跡閃一下；上一步後馬上寫字正不正常。

- **v12.17.44 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.44.ipa`**：閃退修正（使用者 AirDrop 來三份 .ips，都是 v12.17.41、記憶體用完：Image IO 4.1～4.6 GB）：
  - 12/10 21:13 打開 App 15 秒：Vision 讀圖上的字（`ImageGlyphCache`）配置記憶體失敗 → 改用 `ImageDisplay.decodeLimited` 最多 800 萬像素。
  - 12/11 08:23:05 首頁封面 `Thumbnail.image` 畫筆跡時丟 ObjC 例外（App 從前一晚開著）→ 原因推測是記憶體；`Store.imageCache` 以前是沒上限的字典（讀過的原圖永遠留著）→ `ImageMemory(limitMB: 200)`；封面、小縮圖的圖片改讀縮小版（`drawImages` need < 1024）。
  - 12/11 08:23:16 重開 11 秒：8 條執行緒同時解碼大 PNG → `ImageDisplay.show` 改排隊（`DecodeGate` 同時 2 張）、同一張同大小只解碼一次（`inFlight`）、輪到時已經沒有 view 要就跳過；ImageIO 不快取原圖（`kCGImageSourceShouldCache` false）。
  - 場景 imagesnap、imagesharp、imagetext、home 都正常。實機要測：還會不會閃退、圖多的白板打開時圖片出來的速度。

- **v12.17.43 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.43.ipa`**：
  - 大白板變卡（使用者 iEM 白板：822 個方塊、624 個有數學式、393 個 Markdown、18 萬字）：以前縮放放手時 822 個 `TextBoxView` 全部 relayout（換字型、量字、UITextView sizeThatFits）。現在 (1) 有排好的圖、沒選取沒輸入 → `skipText`：底下的 UITextView 藏起來、不換字型不量字；`shownMathKey`：自己拿著的圖內容沒變就不查快取；(2) `NotePageView.apply(scale:)` 白板上 canvasWindow（外擴 25%）以外的方塊 `applyQuick`（整個視圖 transform 縮放、`staleScale`），`layoutCanvasWindow` 結尾 `refreshStaleTexts` 進到附近才重排；`linkRect` 用 `laidScale`；(3) `MathRenderer.memory` 改成 `ImageMemory`（NSCache 160 MB，以前是沒上限的字典）。場景 `bigboard`（sim.yml 多等 60 秒；假圖 `seedForTest` 也寫磁碟）：模擬器縮放放手 5.3～6.6 秒 → 0.12～0.19 秒，捲動最久 158 ms。
  - Claude 連線：圖釘、區塊（`RemoteMarks.swift`）GET／POST `/notebooks/{id}/marks`（pins／frames 的 add、update（rename）、delete，一步上一步，`setBoardMarks`）、POST `/marks/jump`（pin 或 frame，`jumpToPin`／`jumpToFrame`）；顏色用名稱（`pinColorNames`）；鎖住的區塊不能刪；noteapp.py `marks`、`jump`；連接器 1.5.0（notes_marks、notes_edit_marks、notes_jump_mark）。場景 `remotemarks`（全部通過）。
  - 首頁「白板裡的檔案」：左上「選取」→ 全選／全不選、勾選，「把選到的 n 本搬到首頁」（`BoardFilesSheet`）。沒有場景，只確認編譯。
  - 使用者回報最近常閃退（12/10 21:13、12/11 08:23 兩次），傳來的 .ips 是通用剪貼簿暫存檔，讀之前已被系統刪掉 → 請他用 AirDrop 重傳。
  - 實機要測：iEM 縮放、捲動順不順；畫面外的方塊移進來時字會不會先糊一下；Claude 加圖釘區塊；白板裡的檔案全選搬出去；閃退還有沒有。

- **v12.17.42 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.42.ipa`**：隨手記全開＝真的全螢幕（`DraftDrawerState.full`、`coversBars`：外面那本的分頁、工具列藏起來，像白板浮動視窗的全屏）；設定「隨手記拉出來就全螢幕」（`draftOpenFull`，白板齒輪面板、筆記本 ⋯「新文字方塊的預設」那段）：從右邊緣拉出來或點把手就全開，左邊那條拖寬度不受影響；抽屜底色改黑（以前淺色模式露白條）。場景 `draftfull`、`draftpull`（設定關的樣子）。實機要測：開設定後拉一下就全開、縮小鈕回一半、收起來後分頁和工具列回來。

- **v12.17.41 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.41.ipa`**（含 v12.17.38～40）：
  - 🚩 點一下就出清單（以前點一下＝插旗／跳回、長按才出清單）：最上面「拿掉全部」、開關「旗子顯示在頁面上」（`NotebookView.placeFlagsShown`，UserDefaults）、「跳回最新的旗子」（`placeMarkTapped`）、各旗子、在這裡插旗子。頁面上的旗子（`PlaceFlagView`）手指點一下跳過去、按住 0.2 秒拖移動（`moveFlag`，可拖到別頁，筆記本的旗子也記 x）。
  - 同一個地方只留一面旗子（使用者：a b a b 跳會很多旗子）：`placeMarkTapped` 換位置時拿掉同地方的；`dropPlaceMarks(at:)` 跳到圖釘、跳頁時拿掉目的地的旗子。
  - 白板書本卡片可以拷貝、剪下（`copyImage` 卡片走 `clipImages`，貼上還是卡片含分冊範圍；貼不進一般筆記本）。
  - 太寬的獨立一行式子（$$）自動縮小到放得下（`renderBox` 裡 `.katex-display` 量 scrollWidth，最小 45%）；`layoutRevision` 10。場景 `mathwide`。
  - 白板上拖出來的文字方塊寬度不再被自動換行的 700 點卡住（`TextBoxView.fixedWidthLimit` 4000；`MathRenderer.request` 也一樣）。
  - 圓盤「貼上」新增的文字方塊套新文字方塊的預設框（`pasteNewText`）。
  - 場景 `flagcard`（全部通過）。實機要測：🚩 清單、旗子拖動會不會跟捲動打架、卡片剪下貼上、寬式子、拉長方塊、貼上的框。

- **v12.17.37 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.37.ipa`**（含 v12.17.36，沒單獨給使用者裝）：
  - 章節分冊（`Chapters.swift`）：白板卡片 `ImageBox.chapter`（`ChapterRef`：大綱項、起訖頁 id、before／after 偏移）；`NotebookModel(meta:chapter:)` 只載那幾頁，存檔時併回大本（`Chapters.merge`），歷史快照用 `wholeNotebook`。建立：卡片工具列橘色 book.pages「做成章節分冊」、加卡片時選書後勾章（`ChapterPickView`，沒大綱輸入頁碼，PDF 目錄先併進大綱）。⋯ 選單「分冊範圍」前後加減一頁。卡片標題「書名 章名」，刪卡片不動大本。同一本在別的浮動視窗開著會先存再關掉。場景 `chapters`、`chapterpick`（全部通過）。
  - 拖有連線的方塊：連線那邊的中線靠近（畫面 12 點）就吸成直線、畫對齊線（`textMoveSnap`）。場景 `inkmore` 最後一行。
  - 圖釘跳過去維持現在的縮放（以前各自記插的時候的縮放，5%／71%）。
  - PDF 頁改在背景畫（`PDFBackgroundRenderer`：自己一份 PDFDocument、NSCache 180 MB、寬度取整 128 像素）；使用者回報 716 頁的工數滑動一頓一頓。場景 `scroll716`（sim.yml 對 scroll* 多等 25 秒）：模擬器上畫 PDF 從每頁 15 ms 變 0.3 ms，但模擬器沒顯示卡、自己做的 PDF 很簡單，卡頓格數看不出差別，要實機看。
  - 實機要測：716 頁滑動順不順（還卡的話：是一直卡還是到新的一頁才卡、有沒有手寫很多的頁）；分冊建立／打開／寫字同步／加減頁；拖連線方塊吸直；圖釘縮放。分冊開著時不要同時在大本寫字。

- **v12.17.35 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.35.ipa`**：
  - 文字方塊上的筆跡跟著方塊拖（`textMovePan` → `inkFollowBegin(textInkFrame)`／`inkOnImageFollow`；便利貼不算）；`endTextSelection` 跟方塊合成一步復原、重做。
  - 刪圖片連圖上的筆跡一起刪（`deleteImage(withInk:)`、`deleteWholeGroup`，`removeInk(in:on:)`，六成以上在圖裡的筆）；剪下不刪筆跡。一步復原、重做。
  - 🚩 長按：以前用系統 Menu 的長按，白板上叫不出來 → 自己的長按（`OutlineLongPress` 0.35 秒）＋ `PlaceMarkList` 清單（跳過去、× 拿掉一個、在這裡插旗子、拿掉全部；`model.placeMarkListShown`）。
  - 長按圓盤：圖釘外圈「插旗子」，插在按的地方（`addPlaceMark(at:)`、`place(at:)`）。
  - 場景 `inkmore`（全部通過）。實機要測：白板 🚩 長按叫得出清單、點一下還是插旗／跳回；圓盤圖釘外圈插旗；文字方塊拖曳帶筆跡；刪圖後上一步筆跡完整回來。
  - **下一版：章節分冊**（使用者在側邊對話確認的規格）：白板上可以放大本筆記本某一章的卡片，打開只看那一章、跟大本同一份頁面（不複製）；範圍照大綱一章，可前後加減頁（記成相對偏移）；建立：長按卡片「做成章節分冊」、或「匯入現有的」選書後勾章（沒大綱就輸入頁碼，PDF 目錄也算）；卡片標題「書名 章名」、浮動視窗、頁碼從那章算起、刪卡片不動大本；場景測寫字同步、加減頁、大本插頁後跟著變。

- **v12.17.34 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.34.ipa`**（含 v12.17.30～33；31、32 會閃退，沒給使用者裝）：
  - 圖上選字改成自己做（`ImageGlyphReader`、`ImageGlyphCache`、`ImageTextSelection`，ImageText.swift）：Vision 逐字位置（不準就照字寬比例分），字框上下照整行；手指長按圖上的字 → 選一個字，拖曳延伸（可跨行），放開出膠囊：拷貝、全選、變成文字方塊（`handleSelectPress` 開頭的 `imageTextPressing`）。系統的原況文字層不再建。場景 `imagetext`。
  - 筆盒下半段只顯示 3 個工具、其他用滑的（`PenBox.visibleTools`、`toolScroller`，選到的自動捲過去），不再擋到左下角的百分比。
  - 寫在圖上的筆跡跟著圖移動、縮放（`inkOnImageBegin`／`Follow`／`Cancel`：60% 以上面積在圖裡的筆；拖的時候拍成一張圖跟著動，放手才改筆跡；`endImageSelection` 跟圖片合成一步復原）。預覽圖最長邊 4096 像素（v12.17.31／32 白板放大時倍數 93、圖寬 16384 超過顯示卡上限 8192 → 閃退；選取框的預覽也一起加上限）。場景 `imageink`（場景的筆跡要用 `replaceSilently`，同一個事件裡 `setDrawingRecorded` 會跟拖圖併成一步）。
  - 圖片拉角放大跳到另一邊（使用者回報）：`ImageSnap.alignScale` 以前用「剛好等於」判斷拖哪個角，小數差一點就判錯 → 改成離固定角最遠的角。場景 `imagescale` 故意給固定角小數誤差。
  - 線上常用字固定顏色（`LinkBar.presetColors`，選單有色點）：選了會換顏色、改直線、尾端箭頭；「範例」＝藍色 #54A0FF、字 17。場景 `linklabel`。
  - CI：`simctl launch --console-pty` 把 App 的輸出存進 `<場景>.launch.txt`，閃退報告存成 `crash-*.txt`（ci-shots 分支）。
  - 實機要測：圖上長按字拖曳選取、拷貝；筆盒下半段滑動；圖上筆跡跟著拖／放大、一次上一步；圖片拉角不跳；「範例」藍色直線。

- **v12.17.29 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.29.ipa`**（含 v12.17.27、28）：
  - 文字方塊拉寬窄也有對齊線（`textResizeSnap`，拖的那一邊靠近別的方塊、圖片的邊或中線，畫面 10 點內吸過去；`TextBoxView.onResize` 多傳拖哪一邊、`onResizeEnd` 收線）。
  - 選整組圖片時工具列：拆開、拷貝、剪下、複製一份、上下層、刪除（`copyWholeGroup`：App 裡貼上是新的一組、系統剪貼簿放拼好的一張圖；`duplicateWholeGroup`；`toggleWholeGroupLayer`）。套索貼上的一組也換成新的 groupID。
  - 圖上原況文字的系統圓鈕藏起來（`isSupplementaryInterfaceHidden`；以前縮小時每張圖一顆疊成一堆）。
  - 圖上選字：手指在字上（`ImageTextOverlay` 的 hitTest 記 `touched`）停 0.3 秒以上再拖 → 捲動（`PalmScrollView`、`PageRowView` 的 pan）不開始；筆記本的長按、套索、停筆不收碰到文字層的觸控。**實機要測：長按字往右拉能不能選、出現拷貝選單；快滑還能捲動。**

- **v12.17.26 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.26.ipa`**（含 v12.17.25）：圖片拉角放大縮小也出粉紅對齊線（`NotebookView.imageSnapScale`、`ImageSnap.alignScale`）：對角固定，拖的那個角的橫、直邊靠近別張圖或文字方塊的邊、中線（畫面 10 點內）→ 等比例調到剛好對齊；放手收線。整組縮放也有。場景 `imagescale`。

- **v12.17.24 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.24.ipa`**（含 v12.17.22、23）：
  - 線上的字選單（線工具列「格式」鈕＝textformat）：常用（範例、例如、因為、所以…）、最近用過（`LinkLabelRecent`，6 個）、自己輸入、字的大小（`BoxLink.labelFontSize`，小 10／中 13／大 17／特大 22）、拿掉。主幹或分支照點的位置；寫字、改大小後放不下就把整束目標往外推（`pushBundleForLabel`，主幹字＋分支最長字都算），一步復原。連線 `labelSize`。
  - 成組圖片：第一下選整組（代表框 `ImageBox.groupProxyFile`、`proxyGroup`，只能移動、等比例縮放；工具列＝拆開整組、刪除整組），選整組時再點一下＝選那一張（`selectGroupMember`）。
  - 圖上的字：每張看得到的圖蓋 `ImageTextOverlay`（畫布上面，只有手指碰到字才接，Pencil 穿過），長按字往右拉選取；長按圖不跳圓盤。分析用原圖檔、`ImageTextCache` 一次一張。
  - 影片視窗放在 window 最上層（筆記本關掉一起關）；YouTube 的全螢幕改成自己的「放大到整個畫面」（系統全螢幕關掉）。
  - 實機要測：圖上長按選字（模擬器沒有原況文字）、影片放大／關掉、整組選取的拖動和再點一下。

- **v12.17.21 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.21.ipa`**（含 v12.17.18～20）：
  - 圖片上的字（`ImageText.swift`）：圖片工具列黃色「文字」鈕 →「選字」（VisionKit `ImageAnalysisInteraction`，用原圖分析；收起選取框、點別的地方結束 `LiveTextOnImage.stop`）、「變成文字方塊…」（Vision zh-Hant＋en，勾選列表，字最高的標「可能是標題」，排在圖右邊、預設框和字級，一步復原）。場景 `imagetext`。
  - 線上的字（`BoxLink.label`、`trunkLabel`）：線工具列多一顆 Aa（點的位置在主幹＝主幹的字、分岔後＝自己的）；點字本身也能改；打 `\n` 換行（只有單行輸入框）。`BoxLinkPath.layout` 整頁一起排：同一個方塊同一邊出來的直角線成一束、共用轉彎點（中間點最近的那個，至少 40 點，主幹有字再推到放得下）；字底下墊紙色。畫面、匯出都畫。連線 `label`、`trunkLabel`（或 `labelOnTrunk`），連接器 1.4.0。數學式字還沒做。場景 `linklabel`。
  - 排整齊（不改樣子）`alignTexts`：套索的一鍵整理和卡片樣式面板都分成「排整齊」「心智圖整理」；子方塊留在原本那一側、對齊一欄、間距平均、奇數個時中間那個跟父方塊同高。
  - 成組圖片：工具列照整組外框放（下面放不下就放上面、都不行就放畫面下緣），裁剪膠囊接在工具列右邊；虛線框在選取框底下。
  - 影片：元素全螢幕（YouTube 的全螢幕鈕）、子母畫面（沒加背景播放）、標題列「放大」鈕（填滿筆記本畫面／回原本）；預設只顯示播放器（CSS 讓播放器填滿）；關掉先停播放、換空白頁。
  - 聽寫：預設詞庫加偏微分、常微分、齊性的聽錯改正（`defaultsVersion` 2）；規則拿掉呃／嗯、處理「，不對是…」改口（`VoicePolish.selfCorrect`）。套索拷貝也放一份純文字（文字方塊由上而下）。切割選單的自動連線開關按了不關選單。
  - 實機要測：YouTube 全螢幕進出、出來後位置、只顯示播放器；選字長按會不會跟白板打架；線的字、排整齊；成組圖片工具列。

- **v12.17.17**：白板、筆記本放大後圖片糊（使用者：AI 回覆的截圖字邊緣糊）→ `ImageDisplay.pixelSize(box, factor:)` 照實際螢幕像素（長邊 × `NotePageView.screenPixelFactor()` × 1.25）取級距 256～4096；`finishZoom`、`didMoveToWindow` 呼叫 `refreshImageResolution()` 在背景重新解碼（舊圖先留著，縮小不降）。場景 `imagesharp`。
- **v12.17.16 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.16.ipa`**：語音 AI 整理（`VoicePolish.swift`：Foundation Models `@Generable PolishedSentence`、詞庫放 instructions、3 秒逾時、不能用的原因在膠囊提示一次並退回規則；先放淡色字，整理好再換掉）；從修改學（`VoiceLearn.record/suggestion/ask`，編輯結束比對 1～8 字的替換，好＝加進詞庫、不要＝記住不再問）；從筆記學（App 進背景一天一次掃「中文（英文）」和 Markdown 標題 → `voiceAutoTerms`，跟使用者詞庫分開，詞庫畫面可看、重新掃描、清掉）。詞庫畫面有「AI 整理語音」開關。模擬器沒有 Apple 智慧（模型還在下載）→ 退回規則正常。場景 `voicepolish`。**實機要測：Apple 智慧的繁中品質、速度（3 秒內）、改口、贅字。**
- **v12.17.15 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.15.ipa`**：口述數學式轉 LaTeX（`SpokenMath.swift`：規則解析，要有英文／希臘字母或阿拉伯數字＋運算、整段能解析才轉；開關 `voiceMathLaTeX`）；預設詞庫 `tools/voice_terms.txt`（bundle 資源，`VoiceWords.ensureDefaults` 依 `defaultsVersion` 合併一次；改了檔案要把版本加一）；設定加「語音詞庫」；連線 GET／PUT `/voice/words`（text、add、remove、mathLaTeX），noteapp.py `voice`、連接器 1.3.0（notes_voice_words、notes_voice_words_update）。（這裡以前寫「SpeechTranscriber 有用 contextualStrings」是錯的：它不看，詞庫的提示詞、從筆記自動學的詞都沒作用，只有「聽錯 → 正確」有用。）場景 `voicemath`。

- **v12.17.14 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.14.ipa`**（含 v12.17.13，沒單獨給使用者裝）：
  - 貼上 AI 回覆（使用者：多餘空行、標題層級沒了）：`HTMLListText.convert` 遇到 h1～h6、strong／b、em／i、code、pre、hr、blockquote、KaTeX 也自己轉成 Markdown（KaTeX 取 `<annotation encoding="application/x-tex">`，`.katex-display` 包 $$，`.katex-html` 排好的字丟掉；條列用「- 」）；`tidyBlankLines`（只有空白的行＝空行、連續留一行、頭尾拿掉，``` 和 $$ 裡不動）用在網頁、RTF、純文字三條路；`wantsMarkdown`（表格、# 標題、**粗體**、---、> 、```）→ 新方塊或貼進的方塊打開 Markdown。場景 `pastehtml`。
  - Claude 連線補齊修改（見 5.1）。
  - v12.17.13：套索變割刀（`cutterPan` 一開始沒關）；割刀在排成圖的方塊（Markdown、數學式）上請排版網頁量每個切點前的高度（`MathRenderer.measureCuts`、`TextBoxView.renderedFrame`），選最接近筆劃的；一組圖片的虛線框畫在頁面裡跟著捲動縮放；YouTube 禁止嵌入（101／150／152／153）→ 同一個視窗改開 m.youtube.com watch 頁（網頁模式，`websiteDataStore = .default()` 可登入，CSS 藏頁首留言推薦，人像鈕＝顯示完整網頁），卡片縮圖直接拿 i.ytimg.com、標題 oEmbed → watch 頁 og:title。場景 `cutmd`、`video`（CI 被 YouTube 要求登入，標題、播放只能實機測）。
  - 使用者回報：白板縮放變順、不跳了（v12.17.12 的 `endPinchTogether` 有效）。
  - 實機要測：Claude 網頁選一段回覆拷貝 → 貼上有標題層級、沒有空三行、數學式是 $…$；割刀割 Markdown 方塊的位置；套索；一組圖片的虛線框；禁止嵌入的 YouTube 用網頁模式播（會不會強制全螢幕、登入後廣告、時間戳記準不準）。

- **v12.17.12 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.12.ipa`**（含 v12.17.11，沒單獨給使用者裝）：
  - YouTube（`Video.swift`）：貼上 YouTube 連結 → 影片卡片（`ImageBox.url`，oEmbed 標題縮圖）；點卡片 → 浮動播放視窗（WKWebView 直接載 youtube-nocookie embed＋Referer `https://com.yuan.noteapp/`；拖上面一條移動、右下角拉大小；記住秒數 `videoTime.<id>`；⏱ 插時間戳記方塊 `youtu.be/ID?t=`，點了跳秒；不能嵌入的錯誤碼 101/150/152/153 → 開 YouTube App）。CI 的雲端機器被 YouTube 要求登入（機房 IP），播放只能實機測。
  - Google 雲端硬碟直連（`GoogleDrive.swift`）：ASWebAuthenticationSession＋PKCE、drive.file、refresh token 放鑰匙圈；設定裡貼用戶端 ID（iOS 類型，bundle `com.yuan.noteapp`；回呼 scheme＝倒過來的用戶端 ID）；建「筆記軟體備份」資料夾、resumable＋背景 URLSession 上傳、留 7 份。**使用者還沒建 Google Cloud 專案、還沒給用戶端 ID**；「檔案」資料夾方式是備案。
  - 捷徑標連結種類：claude.ai/chat＝Claude 對話（實測會開 App 原對話）、/share＝分享副本（唯讀，貼上時跳提示）、/project；ChatGPT /c、/share。
  - 白板縮放放手閃回舊畫面：`endPinchTogether` 把歸位、重排、finishZoom 包在同一個 CATransaction（以前歸位是最外層交易、先送上螢幕）。場景 `pinchjump`（放手後 7 格差 0）。實機要確認。
  - 文字切割（`TextSplit.swift`）：工具列「切割」選單（游標處、每一段、每個標題、切完自動連線開關 `splitAutoLink`）；筆盒割刀 `PenSelection.cutter`（Pencil 橫劃過方塊，找最近的安全行間；不切表格、$$、```）；套索「合成一塊」；一步復原 `restoreTextsAndLinks`。拉點連線時文字工具列藏起來。
  - 便利貼鈕改開關（`toggleSticky`，`TextBox.lookBeforeSticky` 記原本外框）；「收起來」另一顆，只有便利貼時出現。
  - 圖片吸附（`ImageSnap.swift`）：拖圖片靠近別張上下緣 → 同寬接上、左右緣 → 同高接上（藍色預覽框，畫面 40 點內）；其他時候對齊線（粉紅細線）；接上自動成一組 `ImageBox.groupID`（拖、縮放整組一起，選取時藍綠虛線框住整組；工具列「拆開」；複製整組；刪除只刪那張；**搬到別頁、拷貝到剪貼簿還是只有那張**）；套索「排成一欄／一列」；白板設定：吸附開關、縫（`imageSnapGap`）。放大後重新解碼不糊。場景 `imagesnap`、`textsplit`、`video`。
- **v12.17.10 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.10.ipa`**（使用者因為圓盤問題退回過舊版，可能沒裝過 12.17.8、12.17.9）：
  - 圓盤（使用者：很難壓出來、滑不到「貼上」）：碰到時不再看面積（只看 Pencil 寫字中／放開 0.45 秒內）；`palmRadius` 40 → 60；圓盤開著時認定手掌就直接收起來（以前是停止跟手、放開不執行＝滑不動）。
  - 貼 AI 回覆的表格：`HTMLListText.convert` 也處理 `<table>` → Markdown `|` 表格（`markdownTable`）；`hasMarkdownTable` 有表格 → 圓盤「貼上」新增的方塊是 Markdown（固定寬度）、貼進現有方塊會打開 Markdown（`TextBoxView.turnOnMarkdown`）。AI「拷貝」鈕給的 Markdown 原文也一樣。
  - 字級：選單到 200，＋和輸入到 400。
  - 文字工具列第二顆＝貼上（`pasteIntoActiveText`：沒在輸入就接在最後、先換行）。
  - 拉點接到別的方塊／圖片：`linkTarget` 外擴畫面 32 點、選最近的（以前要放在方塊裡面）。
  - 網址捷徑（使用者：白板放開 GPT、Claude 對話的捷徑）：`TextBox.url`；圓盤「貼上」剪貼簿是網址 → 捷徑（ChatGPT 綠、Claude 橘）；「跳轉」外圈「網址」自己輸入；點一下 `UIApplication.open`（有裝 App 會開 App）。分享連結開的可能是分享版而不是原對話，要實機確認。
  - 隨手記：新頁預設跟外面那頁同大小、同方向（白板還是橫的 A4）；抽屜工具列多調色盤＝變更範本；改過的頁 `NotePage.templated` 不會被換回去（直橫可以混）。
  - 備份（`Backup.swift`，設定 → 備份）：選「檔案」裡 Google 雲端硬碟的資料夾（書籤）；整個 `Store.dir` 用 `NSFileCoordinator .forUploading` 壓成 zip 放進去；每天自動一次（回前景 20 秒後、超過 24 小時）、立即備份、匯出一份（分享選單）；只留最近 7 份「筆記軟體備份-*.zip」；暫存空間不夠就不做。
  - 場景 `pastetable`。實機要測：圓盤叫出／滑動／手掌；Google 雲端硬碟能不能選資料夾、自動備份；捷徑開 App；表格貼上。

- **v12.17.9 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.9.ipa`**：
  - 選取框縮放、旋轉很慢（使用者：調大小時放手後圖形才慢慢動過去）：以前每一格都把整張畫布的筆跡換掉、PencilKit 整張重畫。現在跟移動一樣用一張圖（`beginMovePreview` 拍照時記 `previewStart`、`previewRect`；`movePreview` 套「拍照時 → 現在」的變換；圖最多畫 2 倍清楚、最長邊 4096），放手才寫回，圖多留 0.35 秒蓋著不閃。場景 `selresize`（8000 筆的白板、57%、選 41 筆拉大 1.6 倍）：之後每格 0.34 ms、預覽和放手後差 0.1 點；但第一格（從畫布拿掉選到的筆跡）模擬器 1.1 秒，移動本來也這樣，實機要看。
  - 分數線延長誤併（使用者：寫「得」的彳兩撇被當成接筆）：`mergedLine` 只併接近水平（±6°）的線，原本那條至少 15 點。場景 `fracmerge` 多一個斜的兩撇不能併。

- **v12.17.8 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.8.ipa`**：白板縮小變順（使用者：參考 Heptabase 的縮放順暢度；做三個一起）：
  - 字太小畫灰條：`TextBoxView` 字級×縮放 < `greekBelow`（5.5）且不是編輯中、選取中、便利貼 → 不排版不跑數學式，畫半透明灰條（`greekLayer`），高度用上次量到的 `lastHeight`。
  - 區塊標題不被擠成…：`fittingWidth(max: max(body.width, 320))`。
  - 縮到 15%（`overviewBelow`）以下筆跡用圖：`refreshInkOverview` 在背景畫好筆跡圖（`renderInkOffMain`）、藏起畫布；`overviewPending` 防止畫面一直重排把正在畫的圖取消（第一次推的版本永遠畫不完）。這時 Pencil 碰到先離開預覽、跳提示「再寫一次」（`overviewPencil`）。
  - 縮小後自動寬度的字跑到第二行（使用者回報：微積分白板 22% 時標題換行）：縮放 ≠ 1 時單行的自動寬度方塊寬度用螢幕字級量到的寬（字型微調在小字級會比較寬）。
  - 場景 `lod8`、`lod22`（3 個區塊、41 個方塊、3000 筆）。實機要測：大白板縮放順不順、灰條、15% 以下的筆跡圖和 Pencil 提示、縮小不換行。

- **v12.17.7 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.7.ipa`**：
  - 分數線延長（使用者：分數線畫不夠長，延長要能直接接上）：`finishPenStroke` 一開始看 `NotebookView.mergedLine`：剛畫的是直線（`straightEnds`，4 點以上）、顏色和筆種一樣、在某條直線（最近 120 筆內）的延長線上（側向 5 點或線寬 1.2 倍內、方向差 11° 內）、碰到端點（間隙 8 點內）、真的往外延伸 → 兩條換成一條（照舊那條的粗細，一步復原）。停筆設定的「圖形」關掉就不併。場景 `fracmerge`。
  - 圖多的筆記本變慢：頁面圖片改用 `ImageDisplay`（PageViews.swift）：ImageIO 在背景解碼成顯示大小（長邊 = 頁面上的長邊 ×3，256～2400 像素），NSCache 上限 160 MB；以前每張原圖在主執行緒讀、第一次畫才解碼、快取沒上限。匯出、裁剪仍用 `Store.loadImage` 原圖。筆跡多的頁還沒處理（要知道是哪本、什麼動作慢）。
  - 長按圓盤（使用者：很難叫出來、手掌壓著反而跳出來然後誤觸匯入檔案）：手掌門檻 `palmRadius` 32→40、放開 Pencil 後 0.8→0.45 秒；圓盤開著時碰到的面積 > 40 或多一個接觸點 → `radialPalm`，放開只收起來、不執行。手勢只能實機測。
  - Heptabase 創辦人那篇臉書貼文：fb.watch 要登入，只讀得到標題，影片看不到。
- **v12.17.6 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.6.ipa`**：畫記改成選單（使用者：要像框一樣有選單；藍色不顯眼）：`TextBox.underlineStyle`（0 底線、1 粗、2 雙、3 螢光筆）、`underlineRGB`；`underline` 改成 true／false／nil（nil＝預設：一般方塊沒有、Markdown 標題黃色螢光筆）；`UnderlineMark`（effective、attributes、css、選單色塊）。一般方塊畫整段、Markdown 方塊畫 # ～ ### 標題（藍線拿掉）。螢光筆用網頁畫下半截（`needsRender` 含螢光筆，系統字不畫底色，不然會從圖後面透出整行色塊）；`layoutRevision` 9。Claude 連線 `underline` 收 single／thick／double／marker／none＋`underlineColor`。iEM「拉氏轉換與反轉換」已用連線加過一般底線（underline=true、樣子預設）。
- **v12.17.5 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.5.ipa`**：標題畫記（使用者：iEM 白板的標題要能加底線）：`TextBox.underline`；文字工具列 B 旁邊多一顆 U（`toggleTextUnderline`）；畫面（`TextBoxView.applyUnderline`）、數學式排版（`Request.underline`、`#box.u` 穿過 KaTeX 的 .base）、匯出都有；Markdown 的 # ～ ### 標題自動天藍 #73B8FF 底線（跟字一樣寬）、`++底線++` 語法（`==螢光==` 本來就有）；`layoutRevision` 改 8。Claude 連線的方塊、batch update、edit 都收 `underline`，連接器說明也寫了。場景 `underline`。
- **v12.17.4 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.4.ipa`**：使用者說還有很近的（上標那幾行，例如 $e^{-iEt/\hbar}$、$|\Psi|^2$）→ 有上下標的 `.base` 也上下留 0.18em（分數那類維持 0.32em）、Markdown 段落間距 0.35→0.42em；`layoutRevision` 改 7。場景 `mathgap` 放了使用者 griffiths 白板上的兩個方塊。
- **v12.17.3 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.3.ipa`**：一般行裡（不是 $$）的高的數學式（分數、根號、上下限、矩陣、大括號，含 `$\displaystyle …$`）跟上下行貼太近 → `MathRenderer` 的 CSS 在那一段的 `.base` 上下多 0.32em（加在 .base 不是整個 .katex：長式子還能換行）；`layoutRevision` 改 6，舊的數學式快取都會重排一次。場景 `mathgap`（含使用者 griffiths 白板那一段 Markdown 方塊）。實機要測：白板上那段變不變寬鬆、一般行有分數的方塊高度跟著變。
- **v12.17.2 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.2.ipa`**：
  - 從外面拖進來（使用者：Mac 上用通用控制把 PDF 拖進白板；`NotebookView` 的 `UIDropInteractionDelegate`、`receiveDropped`）：白板收 PDF／Markdown／文字檔 → 家在這張白板的筆記本＋卡片放在放手處（`NotebookModel.importDocument`），圖片 → 貼在放手處；筆記本收圖片，PDF 先問再插在目前這頁後面（`insertDroppedPDF`，不能復原）。好幾樣一起拖進白板一列 4 張排開。場景 `dropfile`、`dropnote`（用檔案做 NSItemProvider 走一樣的流程）。
  - 大綱滑不下去（使用者回報，白板浮動視窗裡看不到第五章之後）：每一項的 SwiftUI 長按＋拖曳把 List 的捲動吃掉 → 改用 `OutlineLongPress`（UIGestureRecognizerRepresentable 包 UILongPressGestureRecognizer，0.35 秒、移動超過 10 點就失敗讓列表捲）。
  - 連接器說明加上：可以直接改沒打開的筆記本、白板（不用切過去），iPad 上的 App 要開在前景。
  - 實機要測：Mac 通用控制拖 PDF、圖片進白板／筆記本；大綱長的時候滑得動、長按拖曳還能用、往左右滑沒壞。
- **v12.17.1 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.1.ipa`**：Claude 連進來的進階工具（`RemoteTools.swift`，見 5.1）；白板自動排接在畫面上的東西下面（以前圖蓋到標題）；改字重算寬度。模擬器：筆記本每一步都 1.3 秒內；白板的 ocr 在模擬器很慢（沒有顯示卡，畫大白板 20 幾秒）→ 已降到最寬 1200 像素，實機要測。
- **v12.17.0 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.17.0.ipa`**：
  - 讓 Mac 上的 Claude 連進來（`RemoteAccess.swift`、`tools/noteapp.py`，見 5.1）：NWListener 埠 8765＋Bonjour `_noteapp._tcp`；配對碼換鑰匙（錯 5 次換碼）；進背景關、回前景開。API：GET /ping /notebooks /current /notebooks/{id} /notebooks/{id}/image；POST /pair /notebooks /notebooks/{id}/texts /pages /outline；PATCH、DELETE /notebooks/{id}/texts/{box}。筆記本可用編號、名稱、current。場景 `remote`、`remoteboard`、`remotesettings`。
  - 外框顏色多一格 #73B8FF（`TextBoxStyle.palette` 第 13 個）；字級選單改 16～72。
  - 實機已測（11/26）：配對（Bonjour 自動找到，當時是熱點 172.20.10.x）、讀清單、寫進沒打開的本、開著的本即時出現（使用者：可以）、頁面圖。還沒確認：上一步一次拿掉、App 進背景再回來還連得到。
- **v12.16.6 已編譯、安裝檔在 `../安裝檔/NoteApp-v12.16.6.ipa`**：文字方塊工具列的字級數字改成按鈕（`TextBar.sizeButton`），點了選常用字級（8～64）或「輸入數字…」（數字鍵盤、可小數，4～200，以 A4 為準；`NotebookView.setTextSize`、`promptTextSize`）。
- v12.16.5 已編譯、截圖看過、安裝檔在 `../安裝檔/NoteApp-v12.16.5.ipa`：白板設定面板「新文字方塊的框」以前字被擠成直的 → 字一行、按鈕一行（`TextFrameDefaultRow`），多一顆「其他…」打開卡片樣式面板直接改預設（`TextStyleDefault.presentEditor`、`TextStylePanel(editingDefault:)`）；筆記本 ⋯ 選單也有「其他框的樣式…」。場景 `boardsettings`、`framedefault`。
- v12.16.4 已編譯、安裝檔在 `../安裝檔/NoteApp-v12.16.4.ipa`（使用者沒裝 12.16.2，直接裝 12.16.3，回報白板不能縮放、點兩下新增變難）：
  - 手掌防誤觸改成只擋長按的一圈按鈕（使用者原意）：Pencil 寫字中、放開 0.8 秒內、觸碰面積大（majorRadius > 32，長按跳出那一刻再看一次）不跳；手掌先按著再下筆會取消。縮放、捲動、點兩下都不再擋。以前白板程式載入筆跡也被當成 Pencil 在寫（`silent` 的筆跡變化現在不算）。
  - 大綱長按拖曳（使用者選「拖到哪就停在哪」）：`NotebookData.outlineManual`＝true 後照陣列順序顯示（第一次拖時把照頁碼的順序存下來）；新加的插在照頁碼該在的位置；`moveOutline(id, parent:, before:)`；放到一項中間＝下一層，放到兩項之間＝插入（手指左右移 36 點換一層）；拖到上下緣自動捲；長按選單拿掉。場景 `outlinedrag`。
  - 新文字方塊的框：筆記本「⋯ → 新文字方塊的預設 → 框」、白板齒輪面板，直接選沒有框／藍框（`TextFrameDefaultPicker`，分深淺紙）。
- v12.16.3：
  - 數學式：沒用 $$ 包的 `\begin{aligned}` 等環境也排版（`MathRenderer.bareEnvironments`，auto-render 加環境的分隔符）；排版失敗不再永遠顯示原文（`failedAt` 30 秒後可再排、每段 12 秒逾時換新網頁、網頁被系統關掉 `webViewWebContentProcessDidTerminate` 會重開）。使用者白板上有 $ 的那段在模擬器排得出來，實機沒排出來的原因推測是網頁被系統關掉或卡住。新場景 `mathpaste`。
  - 大綱改用系統 List：往左滑改名、加下一層、刪除；往右滑升一層、降一層（`setOutlineParent`）；長按選單也有。舊的自製 `SwipeRow` 沒在用了。
- v12.16.2（11/24 的回饋）：
  - 語音：按「完成」以前會被當成點外面，點兩下新增的空方塊先被收掉、字沒地方放 → 語音黑色膠囊排除在手勢外、語音中的目標方塊不收；句號拿掉（句尾刪、句中換逗號）；語音詞庫 `VoiceWords`（一行一詞＝提示，「聽錯 → 正確」＝自動改；膠囊上的書本、長按麥克風）；一句一個方塊不再疊（後面的不往上挪）。
  - 文字方塊超出頁面右邊：有地方就在頁邊換行（改固定寬度），太靠右就往左移（`keepInsidePage`）；選取中的方塊旁 44 點內長按不跳圓盤。
  - 卡片樣式面板放進 ScrollView（以前上下被切）；預設樣式分深色紙、淺色紙（`TextStyleDefault.load(dark:)`），沒存過＝淡紫藍圓角外框（mode 2）。
  - 點狀態列捲回第一頁前自動插旗（`scrollViewShouldScrollToTop`）。
  - 大綱：PDF 目錄打開面板就自動併進大綱，一個列表。
  - 手掌防誤觸：Pencil 寫字中和放開 0.5 秒內，手指的點、長按、雙指點、縮放、上下左右捲動都不算；很大一片的觸碰任何時候都不算（`pencilBusy`、`PalmScrollView`）。
  - 圖片可以拖到上下頁、左右旁頁（`EdgeDragging` 讓圖片也用選取框的邊緣自動捲動；放開 `transferImage`）。沒有自動測試場景，要實機測。
- v12.16.1：
  - 隨手記抽屜重寫（`DraftDrawerState`、`DraftDrawerLayer`）：右邊緣往內滑或拉把手，紙跟著手指出來，放手的地方＝寬度（太窄、往右甩就收回）；抓左邊那條往右拖收回；紙＝外面那頁的 `paperStyle`；抽屜裡只留一排工具（`draftRowContent`），沒有選字、剪刀、標題列。
  - 外面那本畫進抽屜底下：放開後在交界切斷（`NotebookView.trimUnderDrawer`，`Drafts.edgeX` 是抽屜左邊緣的螢幕座標）。
  - 心智圖「−」：原本疊在選取方塊拉新方塊的灰點上 → 選取中的方塊放到灰點外面（`foldActive`），30 點、摸得到範圍外擴 8（`FoldButton`）。
  - 跳回記號換成旗子 🚩：頁面上有橘色小旗子（`refreshPlaceFlags`），用掉的消失；白板也能用（記中心點＋縮放；圖釘、區塊跳之前自動記）。
  - 首頁從最右邊往內滑叫出日誌，面板往右滑收回（`ContentView.logDrag`）。
  - 新場景 `draftpull`（假裝手指拉出抽屜＋畫一條橫過交界的線）。
- v12.16.0 做了：
  - 大綱、書籤、剪去白板的列表跳頁後收起四方格面板（縮略圖不收）。
  - 白板分屏時按「收起視窗」，左下角百分比那一排回到左邊（`updateBoardLeftInset`）。
  - 反相改成三層混合：深灰底、米白字（`NotePageView.setInverted`）。彩色字會變補色（紅→青），這是反相本來就會的。
  - 跳回記號（`PlaceMarkButton`、`NotebookView.placeMarkTapped/navigate/rememberPlace`）：點＝放記號／跳回並互換；跳頁前自動記；長按列全部；只記到關掉這本；白板沒有。
  - 6 小時內重進 App 回到那一本＋白板浮窗（`SessionRestore.swift`）。
  - 心智圖折疊（`TextBox.branchFolded`、`MindFold`、`NotePageView.applyFolds`）：選取方塊時有分支的旁邊出現「−」；收起的顯示橘色數字；長按圓圈「只展開到第 N 層」；匯出也不畫收起的。
  - 語音轉文字（`VoiceInput.swift`）：iPadOS 26 `SpeechTranscriber`（zh-TW）優先，不支援就退回 `SFSpeechRecognizer`＋物理術語提示；文字工具列的麥克風（打進方塊），長按一圈的「語音」（一句一個方塊往下排）。不存錄音。
  - 隨手記（`Drafts.swift`；`NotebookMeta.draftOf`）：每本筆記本一本藏起來的隨手記（首頁、搜尋、日誌不列）；右下角把手或右邊緣下半段往內滑拉出；橫的白紙 842×595；主題＝一次拉出到「換到別本」或「隔 6 小時再進來」為止，結束時沒寫就拿掉、有寫就問保留／不保留（不保留進最近刪除）；套索「放進筆記本」貼到外面那本；整頁插在外面目前這頁後面（`receiveRows`，會清掉那本的復原紀錄）。使用者已關掉系統的「從角落滑動」快速備忘錄。
- 等 CI 的注意事項：`gh run list`／`gh run watch` 的狀態不可靠（會比工作本身先顯示 completed）。一律以 `ci-results`、`ci-shots` 的 `status.txt` 的 commit 等於這次 commit 為準。sim 的 concurrency 會取消前一次，所以上一版截圖沒出來前不要推。
- 實機要測（v12.16.4）：白板縮放、點兩下新增恢復；手掌碰到不跳圓盤；大綱長按拖曳順不順、會不會跟往左右滑打架；右上角選框。（v12.16.3 的：白板上那兩段數學式重開後排不排得出來、大綱往左／往右滑。）（v12.16.2 的：語音點兩下＋麥克風打進方塊、詞庫、手掌防誤觸會不會擋到正常操作、圖片拖到旁頁、文字方塊收進頁邊、拉角不跳圓盤。）（v12.16.1 的：抽屜跟手拉出、左邊那條往右收回順不順；兩邊交替寫字會不會搶筆；「−」好不好點；旗子；白板的旗子；首頁右緣滑出日誌。）v12.16.0 已測過：恢復 App 可以、跳回記號好用、抽屜標題列沒問題。
- 還沒做／待確認：
  - **從 Notion 匯入到白板：分支 `proto/notion` 做完了**（2026-12-24，42a3fb6；安裝檔 `../安裝檔/Notee-Notion雛形-1.ipa`，自己的 bundle id），自動測試過，**還沒真的連過 Notion、沒在 iPad 上試過**；**使用者開口才合併到 main**。規格、限制、怎麼設定、合併時要略過哪些 commit，寫在那個分支的 `docs/notion-import.md`。金鑰只存 iPad 鑰匙圈，不寫進 repo。先不做：自動雙向同步、送回 Notion、Obsidian。
  - 隨手記之後可能要：看別本的隨手記、紙張樣式選擇、抽屜預設寬度。
  - 日誌右上角的鈴鐺（提醒）沒做。
  - 浮動視窗開著時卡片顯示「正以浮窗模式打開」、心智圖交叉線、Markdown 鍵盤編輯。
  - 白板分區儲存第二階段：先不做，等他決定（8 萬筆不見的原因還不知道）。
  - 匯入文件要不要支援 Word、PPT。

## 8. 待加清單（使用者說之後要的；他問「待加清單還有哪些」的時候再拿出來決定，平常不要自己做、也不要主動提）

1. **步驟筆**（2026-12-31）：專門的一支筆，照書寫順序一筆一筆重播，可以暫停、上一步、下一步，用來看推導的步驟順序。擦掉的要不要也播：做之前再問他。
