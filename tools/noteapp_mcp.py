#!/usr/bin/env python3
"""noteapp_mcp.py：iPad 筆記軟體的連接器（MCP 伺服器，stdio），讓 Mac 上 Claude 桌面 App 的一般聊天也能讀寫筆記。

只用 Python 內建的東西。連線、配對沿用 tools/noteapp.py（鑰匙在 ~/.config/noteapp/config.json；
還沒配對的話先在終端機跑 python3 tools/noteapp.py pair <配對碼>）。

登記在 ~/Library/Application Support/Claude/claude_desktop_config.json 的 mcpServers：
  "筆記軟體": {"command": "/usr/local/bin/python3", "args": ["<這個檔案的完整路徑>"]}
"""

import base64
import json
import os
import sys
import urllib.parse

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True
import noteapp  # noqa: E402

SERVER_NAME = "noteapp"
SERVER_VERSION = "1.13.0"

INSTRUCTIONS = """這個連接器可以讀寫使用者 iPad 上的筆記軟體（自己做的 App，用來準備研究所考試：物理、線性代數、工程數學）。
條件：iPad 上筆記軟體開在前景、設定裡「讓 Claude 連進來」打開、跟這台 Mac 在同一個網路。連不到時照錯誤訊息請使用者檢查，不要一直重試。

工作方式：
- 使用者說「我現在看的地方」「這頁」，先用 notes_current 看他開著哪一本、哪一頁、看得到的範圍（visible，頁面座標）。
- **可以直接改沒打開的筆記本、白板**（用名稱或 id 指定），不用請使用者切過去，也不會打擾他正在看的畫面；只要 iPad 上筆記軟體開在前景就好。沒打開的：改動直接寫進檔案（不能用上一步復原）、notes_measure 照樣量得到（排版網頁排好數學式算的），排版用 notes_image 給 x、y、w、h 看那一塊；白板沒給位置時會接在最下面那個方塊下面。
- 加東西之前先用 notes_read 看那頁已經有哪些文字方塊（x、y、w、h），必要時用 notes_image 看那頁的圖（手寫筆跡只看得到圖）。放在空白的地方，不要蓋到手寫、課本的字、別的方塊。
- 座標是頁面座標：一般 A4 頁 595×842（左上角是 0,0）；白板是一整張很大的頁面，要放在 notes_current 的 visible 範圍裡。
- size 是字級，跟 App 工具列上的數字一樣（以 A4 為準，平常 16～24）。數學式用 $...$ 或 $$...$$（KaTeX）。
- frame：none（沒有框）、blue（淡紫藍圓角框）、default（使用者設的預設）、或 "#RRGGBB"（例如使用者喜歡的天藍 #73B8FF）。
- 加完之後看回傳的 w、h（measured＝true 是實際大小，含排好的數學式；沒打開的也量得到），或用 notes_image 看一次排版；有疊到就調整。
- v12.17.64：**x、y、w、h 讀和寫一律是外框**（有框的方塊外框比字多 8、5；以前寫進去當成字的位置，讀回來差 x−8、y−5，現在不用補）；寫的 width 還是字的換行寬度，要照外框寬給 w。notes_read、notes_measure 可以給 x、y、w、h 或 visible:true 只看一塊（白板整張很大，先用 notes_current 的 visible 或已知的範圍）；notes_measure 不用打開、可給 ids；notes_read 白板也回 frames（區塊）。改過、新加的方塊撐出區塊（中心在區塊裡）時區塊自動撐大，回傳的 framesGrown 會列出來。**不要再用空白行的文字方塊假裝外框，用 notes_edit_marks 加區塊**。
- 一次動很多個方塊（整排往下移、改一堆字級、刪一批、加一組再連線）一律用 notes_batch，一次完成、使用者按一次上一步就全部還原；不要一個一個呼叫 notes_edit_text。
- 整區往下挪：notes_batch 的 move 給 rect（範圍裡的方塊和圖片一起動）和 dy。
- 使用者說「找我寫過的 XX」用 notes_search；要讓使用者看到某個地方用 notes_open（會跳過去，跳之前自動插旗子，使用者可以跳回來）。
- 手寫內容用 notes_ocr 讀成文字（數學式常認錯，要配合 notes_image 看）。
- 要放圖（例如畫好的圖表、示意圖）用 notes_add_image，給 Mac 上圖片檔的路徑。
- 互動圖解、示意圖用 notes_add_html（v12.17.66）：給 HTML／SVG 原始碼，頁面上是排好的卡片（下面一條名片：title 取名、color 選顏色；v12.17.81），使用者點右下角就能操作；要改內容用 replace，讀原始碼用 notes_read_html。函式庫只能從 cdnjs、jsdelivr、unpkg 等載入，iPad 沒網路時就載不到，能不用就不用。一般的文字、公式還是用文字方塊（可以編輯、搜尋）。
- 標題要醒目：一般方塊用 underline（marker 螢光筆最顯眼，或 single／thick／double）＋ underlineColor；Markdown 方塊用 ### 標題（預設黃色螢光筆，可用 underline／underlineColor 改），句子中間要強調用 ==螢光== 或 ++底線++。
- 工具列做得到的，連線也做得到（v12.17.14）：notes_edit_text／notes_batch 的 update 可以開關 markdown、sticky（便利貼）、folded（便利貼收起）、url（網址捷徑；空字串拿掉）、fixedWidth（數字＝固定寬度、false＝自動寬度）、viewHeight（數字＝固定高度、在裡面滑；false＝全部顯示；v12.17.74，讀到的 h 是看得到的高度、text 還是全部）、airy（寬鬆的排版，像 Claude 對話的間距；v12.17.77）、branchFolded（心智圖收起分支）、fill／fillMode／shape（外框底色）、backing（底，遮住後面的格線，外框照舊；v12.17.78）、locked。batch 的 update 給圖片 id 就是改圖（x、y、width 等比例）；group（[[圖片 id…]]）把圖接成一組、ungroup 拆開；updateLinks 改連線的箭頭、路線、顏色、虛線、線上的字（label＝分岔後自己那段、trunkLabel＝同一束共用的主幹，例如「二階 PDE」連出三條線，主幹寫「依據判別式」）；unlink 刪連線。大綱用 notes_edit_outline（改名、換上一層、指到別頁）、notes_delete_outline（底下的一起刪）；紙張、白板底色和格線用 notes_set_paper。
- v12.17.63 新增：區塊有裡面的顏色（notes_edit_marks 的 fill、fillLevel）、dx／dy 連裡面的東西一起移動、collapsed 收合、fit 貼合內容；連線的 fromSide／toSide 可以寫 top／right／bottom／left（例如要從上面方塊的下緣接到下面方塊的上緣：fromSide bottom、toSide top）；notes_undo 收回自己剛做錯的修改；notes_templates 列使用者的模板，加方塊時給 template 讓樣子跟使用者一致。
- 圖釘、區塊（v12.17.43）：notes_marks 讀（白板的圖釘、區塊；筆記本的圖釘有 page）；notes_edit_marks 一次加、改、刪（打開中的一步上一步）：圖釘 name、x、y（頁面座標；筆記本要 page）、color（藍、黃、紅橘、粉紅、淡紫、橘、淡黃、綠、黑、灰）、symbol（notes_marks 回的 pinSymbols，數字 1～9 也可以）、group（分組名稱）、hidden；區塊（只有白板）name、x、y、w、h、color（藍、橘、綠、紫、紅、灰）、locked。改名用 rename。notes_jump_mark 讓 iPad 跳到某個圖釘或區塊。例如幫使用者把白板上每一章框成區塊、每個重點插一個圖釘。刪使用者自己的圖釘、區塊之前先問。
- 語音詞庫（使用者語音輸入用）：notes_voice_words 讀、notes_voice_words_update 加詞（一行一個；「聽錯 → 正確」會自動改字）。物理、數學的譯名要跟使用者筆記一致（例如 哈密頓量、厄米共軛、對易子）。
- 刪除或修改使用者自己寫的方塊之前，一定要先問使用者。加頁在打開中的筆記本會清掉「上一步」的紀錄，要先跟使用者說。
- 跟使用者講話一律繁體中文（台灣用語）。"""

BOX_SCHEMA = {
    "type": "object",
    "properties": {
        "key": {"type": "string", "description": "自己取的代號，連線 links 用"},
        "text": {"type": "string", "description": "內容；數學式用 $...$"},
        "x": {"type": "number", "description": "外框左上角 x（頁面座標，跟讀出來的 x 一樣）；不給就自動往下排"},
        "y": {"type": "number", "description": "外框左上角 y（跟讀出來的 y 一樣）"},
        "width": {"type": "number", "description": "字的換行寬度（固定寬度）；不給就照字的長度"},
        "w": {"type": "number", "description": "外框的寬（跟讀出來的 w 一樣；有 width 時不看這個）"},
        "size": {"type": "number", "description": "字級（以 A4 為準）"},
        "bold": {"type": "boolean"},
        "underline": {"description": "畫記：true／false，或 single（底線）、thick（粗底線）、double（雙底線）、marker（螢光筆）、none。一般方塊畫整段；Markdown 方塊畫 # ～ ### 標題（不設＝黃色螢光筆）"},
        "underlineColor": {"type": "string", "description": "畫記的顏色 #RRGGBB，或 text（跟字一樣）"},
        "color": {"type": "string", "description": "字的顏色 #RRGGBB、white、black；不給照紙的深淺"},
        "frame": {"description": "none、blue、default、#RRGGBB，或 {color, mode: 0 填滿/1 外框＋上面一條/2 只有外框, shape: 0 方/1 圓角/2 圓頭}"},
        "backing": {"type": "string", "enum": ["none", "paper", "dark"], "description": "底，遮住後面的格線（外框照舊）：paper 跟紙一樣、dark 比紙深一點"},
        "table": {"description": "Markdown 表格的線：{color: #RRGGBB 或 text（跟字一樣）, width: thin／medium／thick, lines: grid（格子）／rows（只有橫線）}；false＝回到使用者的預設"},
        "align": {"type": "string", "enum": ["left", "center", "right"]},
        "markdown": {"type": "boolean", "description": "用 Markdown 排版（標題、條列、表格）；# ～ ### 標題自動有天藍色底線，==螢光==、++底線++、**粗體**"},
        "sticky": {"type": "boolean", "description": "做成黃色便利貼"},
        "template": {"type": "string", "description": "套使用者的模板（名稱，notes_templates 列得出來）：框、字級、粗體、字的顏色、對齊、畫記都照模板"},
    },
    "required": ["text"],
}

LINK_SCHEMA = {
    "type": "object",
    "properties": {
        "from": {"type": "string", "description": "方塊的 key 或已存在方塊的 id"},
        "to": {"type": "string"},
        "route": {"type": "string", "enum": ["elbow", "straight", "curve"]},
        "arrow": {"type": "string", "enum": ["end", "none", "both"]},
        "label": {"type": "string", "description": "線上的字（分岔後自己那段；沒成束就在整條線中間）；空字串拿掉"},
        "trunkLabel": {"type": "string", "description": "同一個方塊、同一邊出來的幾條直角線共用主幹上的字（一束只寫在其中一條）；空字串拿掉"}, "labelSize": {"type": "number", "description": "線上字的大小（預設 13；0＝回預設）"},
        "color": {"type": "string"},
        "dash": {"type": "boolean"},
        "fromSide": {"description": "從來源哪一邊出去：top／right／bottom／left（或 上右下左、0～3）；不給自動選"},
        "toSide": {"description": "接到目標哪一邊：top／right／bottom／left（或 上右下左、0～3）"},
    },
    "required": ["from", "to"],
}

NOTEBOOK = {"type": "string", "description": "筆記本的編號、完整名稱、名稱的一部分（只有一本符合時），或 current（iPad 現在開著的）"}
PAGE = {"description": "第幾頁（1 開始）、current（畫面上那頁）、last，或頁的 id；白板不用給"}

def region_args(args):
    """x、y、w、h 四個都給才算範圍；visible＝畫面看得到的那塊"""
    q = {}
    if all(args.get(k) is not None for k in ("x", "y", "w", "h")):
        for k in ("x", "y", "w", "h"): q[k] = args[k]
    elif args.get("visible"):
        q["visible"] = 1
    return q


TOOLS = [
    {"name": "notes_list", "description": "列出所有筆記本和白板（編號、名稱、資料夾、有沒有開著）",
     "inputSchema": {"type": "object", "properties": {}}},
    {"name": "notes_current", "description": "iPad 現在開著哪一本、第幾頁、畫面看得到的範圍（頁面座標）",
     "inputSchema": {"type": "object", "properties": {}}},
    {"name": "notes_read", "description": "讀一本筆記：每頁的大小、紙張、文字方塊（內容、位置、大小、外框）、連線、圖片位置、大綱",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK,
         "from": {"type": "integer", "description": "從第幾頁"}, "to": {"type": "integer", "description": "到第幾頁"},
         "texts": {"type": "boolean", "description": "false＝只要頁的資訊、不要方塊內容（大本筆記先看概況用）"},
         "x": {"type": "number", "description": "只看這塊範圍（頁面座標，跟 y、w、h 一起給）"}, "y": {"type": "number"}, "w": {"type": "number"}, "h": {"type": "number"},
         "visible": {"type": "boolean", "description": "只看 iPad 畫面看得到的那塊（要開著）"},},
         "required": ["notebook"]}},
    {"name": "notes_image", "description": "把一頁（或白板的一塊）畫成圖片回傳，用來看手寫、課本內容、排版",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK, "page": PAGE,
         "x": {"type": "number"}, "y": {"type": "number"}, "w": {"type": "number"}, "h": {"type": "number"},
         "width": {"type": "integer", "description": "圖片寬度（像素，預設 1000）"}},
         "required": ["notebook"]}},
    {"name": "notes_add_texts", "description": "在一頁上加文字方塊（可以一次加很多個、用線連起來）。打開中的筆記本使用者按一次「上一步」可以全部拿掉",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK, "page": PAGE,
         "boxes": {"type": "array", "items": BOX_SCHEMA},
         "links": {"type": "array", "items": LINK_SCHEMA},
         "x": {"type": "number", "description": "自動排的起點 x"}, "y": {"type": "number", "description": "自動排的起點 y"},
         "gap": {"type": "number", "description": "自動排時方塊之間的距離"}},
         "required": ["notebook", "boxes"]}},
    {"name": "notes_add_pages", "description": "在筆記本裡插入新的頁（可以順便放文字方塊）。白板不能加頁",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK,
         "after": {"description": "插在第幾頁後面（0＝最前面、last＝最後面；不給＝畫面上那頁後面）"},
         "count": {"type": "integer"},
         "paper": {"type": "string", "enum": ["dark", "white", "cream"]},
         "pages": {"type": "array", "items": {"type": "object", "properties": {
             "boxes": {"type": "array", "items": BOX_SCHEMA}, "links": {"type": "array", "items": LINK_SCHEMA}}}}},
         "required": ["notebook"]}},
    {"name": "notes_edit_text", "description": "改一個文字方塊：內容、位置、寬度、字級、顏色、外框、Markdown、便利貼、網址捷徑…（工具列做得到的都可以；改使用者自己寫的之前先問）",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK, "box": {"type": "string", "description": "方塊的 id"},
         "text": {"type": "string"}, "x": {"type": "number", "description": "外框左上角"}, "y": {"type": "number", "description": "外框左上角"}, "width": {"type": "number", "description": "字的換行寬度"}, "w": {"type": "number", "description": "外框的寬"},
         "size": {"type": "number"}, "bold": {"type": "boolean"}, "underline": {}, "underlineColor": {"type": "string"},
         "color": {"type": "string"}, "frame": {},
         "markdown": {"type": "boolean", "description": "Markdown 排版開關（有 # 標題、表格時要打開才排得出來）"},
         "sticky": {"type": "boolean", "description": "便利貼開關（關掉會還原原本的外框）"},
         "folded": {"type": "boolean", "description": "便利貼收起來（只剩小圖示）"},
         "url": {"type": "string", "description": "變成網址捷徑（點了打開）；空字串＝拿掉"},
         "fixedWidth": {"description": "數字＝固定寬度（換行）；false＝自動寬度"},
         "viewHeight": {"description": "數字＝固定高度、使用者用手指在裡面滑（內容很長時用）；false＝全部顯示"},
         "airy": {"type": "boolean", "description": "寬鬆的排版（像 Claude 對話的間距，四周有留白）；整段貼長文時用，方塊會變高"},
         "table": {"description": "Markdown 表格的線：{color: #RRGGBB 或 text（跟字一樣）, width: thin／medium／thick, lines: grid（格子）／rows（只有橫線）}；false＝回到使用者的預設"},
         "branchFolded": {"type": "boolean", "description": "心智圖：順著線往下的分支收起來"},
         "fill": {"type": "string", "description": "外框顏色 #RRGGBB；none＝沒有框"},
         "fillMode": {"description": "filled（填滿）／band（外框＋上面一條）／outline（只有外框），或 0／1／2"},
         "shape": {"description": "square／rounded／pill，或 0／1／2"},
         "backing": {"type": "string", "enum": ["none", "paper", "dark"], "description": "底，遮住後面的格線（外框照舊）：paper 跟紙一樣、dark 比紙深一點、none 拿掉"},
         "locked": {"type": "boolean", "description": "固定（不能拖、拉寬度）"},
         "template": {"type": "string", "description": "先套模板（名稱），這裡給的其他欄位再蓋過去"},
         "align": {"type": "string", "enum": ["left", "center", "right"]}},
         "required": ["notebook", "box"]}},
    {"name": "notes_delete_text", "description": "刪一個文字方塊（連到它的線一起刪）。只在使用者明確要求時用",
     "inputSchema": {"type": "object", "properties": {"notebook": NOTEBOOK, "box": {"type": "string"}},
                     "required": ["notebook", "box"]}},
    {"name": "notes_add_outline", "description": "在大綱加一項（指到某一頁）",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK, "title": {"type": "string"}, "page": PAGE,
         "parent": {"type": "string", "description": "上一層那項的 id"}},
         "required": ["notebook", "title"]}},
    {"name": "notes_batch", "description": "同一頁一次做很多事（打開中的筆記本只算一步上一步）。順序：delete → deleteImages → update（方塊或圖片）→ move → group → ungroup → updateLinks → unlink → add → links。整排移動、大量修改都用這個",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK, "page": dict(PAGE, description="哪一頁；不給就看 update／delete／move 提到的第一個方塊在哪頁"),
         "delete": {"type": "array", "items": {"type": "string"}, "description": "要刪的方塊 id（使用者同意才刪）"},
         "deleteImages": {"type": "array", "items": {"type": "string"}},
         "update": {"type": "array", "items": {"type": "object", "properties": {
             "id": {"type": "string"}, "text": {"type": "string"}, "x": {"type": "number", "description": "外框左上角"}, "y": {"type": "number", "description": "外框左上角"},
             "width": {"type": "number", "description": "字的換行寬度"}, "w": {"type": "number", "description": "外框的寬"}, "size": {"type": "number"}, "bold": {"type": "boolean"}, "underline": {}, "underlineColor": {"type": "string"},
             "color": {"type": "string"}, "frame": {},
             "markdown": {"type": "boolean", "description": "Markdown 排版開關（有 # 標題、表格時要打開才排得出來）"},
         "sticky": {"type": "boolean", "description": "便利貼開關（關掉會還原原本的外框）"},
         "folded": {"type": "boolean", "description": "便利貼收起來（只剩小圖示）"},
         "url": {"type": "string", "description": "變成網址捷徑（點了打開）；空字串＝拿掉"},
         "fixedWidth": {"description": "數字＝固定寬度（換行）；false＝自動寬度"},
         "viewHeight": {"description": "數字＝固定高度、使用者用手指在裡面滑（內容很長時用）；false＝全部顯示"},
         "airy": {"type": "boolean", "description": "寬鬆的排版（像 Claude 對話的間距，四周有留白）；整段貼長文時用，方塊會變高"},
         "table": {"description": "Markdown 表格的線：{color: #RRGGBB 或 text（跟字一樣）, width: thin／medium／thick, lines: grid（格子）／rows（只有橫線）}；false＝回到使用者的預設"},
         "branchFolded": {"type": "boolean", "description": "心智圖：順著線往下的分支收起來"},
         "fill": {"type": "string", "description": "外框顏色 #RRGGBB；none＝沒有框"},
         "fillMode": {"description": "filled（填滿）／band（外框＋上面一條）／outline（只有外框），或 0／1／2"},
         "shape": {"description": "square／rounded／pill，或 0／1／2"},
         "backing": {"type": "string", "enum": ["none", "paper", "dark"], "description": "底，遮住後面的格線（外框照舊）：paper 跟紙一樣、dark 比紙深一點、none 拿掉"},
         "locked": {"type": "boolean", "description": "固定（不能拖、拉寬度）"},
         "align": {"type": "string", "enum": ["left", "center", "right"]}}, "required": ["id"],
             "description": "id 是方塊就改方塊；id 是圖片就改圖（x、y、width 等比例、locked）"}},
         "move": {"type": "object", "description": "ids 或 rect（中心點在範圍裡的方塊和圖片）一起平移 dx、dy", "properties": {
             "ids": {"type": "array", "items": {"type": "string"}},
             "rect": {"type": "object", "properties": {"x": {"type": "number"}, "y": {"type": "number"}, "w": {"type": "number"}, "h": {"type": "number"}}},
             "dx": {"type": "number"}, "dy": {"type": "number"}}},
         "unlink": {"type": "array", "items": {"type": "string"}, "description": "要拿掉的連線 id"},
         "group": {"type": "array", "description": "圖片接成一組（拖一張整組一起動）：[[id, id, …], …]", "items": {"type": "array", "items": {"type": "string"}}},
         "ungroup": {"type": "array", "items": {"type": "string"}, "description": "要拆出來的圖片 id"},
         "updateLinks": {"type": "array", "items": {"type": "object", "properties": {
             "id": {"type": "string"}, "arrow": {"type": "string", "enum": ["end", "none", "both"]},
             "route": {"type": "string", "enum": ["elbow", "straight", "curve"]}, "color": {"type": "string"},
             "dash": {"type": "boolean"}, "fromSide": {"type": "integer", "description": "0 上、1 右、2 下、3 左"},
             "toSide": {"type": "integer"},
             "label": {"type": "string", "description": "線上的字（分岔後自己那段；沒成束就在整條線中間）；空字串拿掉"},
             "trunkLabel": {"type": "string", "description": "同一個方塊、同一邊出來的幾條直角線共用主幹上的字（一束只寫在其中一條）；空字串拿掉"}, "labelSize": {"type": "number", "description": "線上字的大小（預設 13；0＝回預設）"},}, "required": ["id"]}, "description": "改連線（id 從 notes_read 的 links 拿）"},
         "add": {"type": "array", "items": BOX_SCHEMA},
         "links": {"type": "array", "items": LINK_SCHEMA},
         "x": {"type": "number"}, "y": {"type": "number"}, "gap": {"type": "number"}},
         "required": ["notebook"]}},
    {"name": "notes_edit_outline", "description": "改大綱的一項：改名、換上一層（parent：那項的 id；null＝最外層）、指到別頁",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK, "item": {"type": "string", "description": "大綱那一項的 id（notes_read 的 outline）"},
         "title": {"type": "string"}, "parent": {"type": ["string", "null"]}, "page": PAGE},
         "required": ["notebook", "item"]}},
    {"name": "notes_delete_outline", "description": "刪大綱的一項（底下的項目一起刪；使用者同意才刪）",
     "inputSchema": {"type": "object", "properties": {"notebook": NOTEBOOK, "item": {"type": "string"}},
                     "required": ["notebook", "item"]}},
    {"name": "notes_set_paper", "description": "換一頁的紙張（白板就是底色和格線）。可以按上一步復原；深淺變了字和筆跡顏色不會跟著換",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK, "page": PAGE,
         "paper": {"description": "空白／點狀紙／方格紙／直線窄／直線寬（或 blank／dot／grid／narrow／wide）"},
         "paperColor": {"description": "深灰／白色／米黃（或 dark／white／cream）"}},
         "required": ["notebook"]}},
    {"name": "notes_voice_words", "description": "讀使用者的語音詞庫（一行一個詞；「聽錯 → 正確」是自動改字）和「數學式自動轉 LaTeX」開關",
     "inputSchema": {"type": "object", "properties": {}}},
    {"name": "notes_voice_words_update", "description": "改語音詞庫：add 加幾行（不重複）、remove 拿掉幾行、text 整份換掉（少用）、mathLaTeX 開關",
     "inputSchema": {"type": "object", "properties": {
         "add": {"type": "array", "items": {"type": "string"}, "description": "要加的行，例如「布洛赫波」或「布洛和波 → 布洛赫波」"},
         "remove": {"type": "array", "items": {"type": "string"}},
         "text": {"type": "string"}, "mathLaTeX": {"type": "boolean"}}}},
    {"name": "notes_measure", "description": "量方塊的實際大小（含排好的數學式；不用打開）。白板請給範圍或 ids，不然整張都量",
     "inputSchema": {"type": "object", "properties": {"notebook": NOTEBOOK, "page": PAGE,
         "x": {"type": "number", "description": "只看這塊範圍（頁面座標，跟 y、w、h 一起給）"}, "y": {"type": "number"}, "w": {"type": "number"}, "h": {"type": "number"},
         "visible": {"type": "boolean", "description": "只看 iPad 畫面看得到的那塊（要開著）"},
         "ids": {"type": "array", "items": {"type": "string"}, "description": "只量這幾個方塊"}}, "required": ["notebook"]}},
    {"name": "notes_add_image", "description": "把 Mac 上的一張圖（PNG／JPEG）放進某一頁",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK, "page": PAGE, "path": {"type": "string", "description": "Mac 上圖片檔的完整路徑"},
         "x": {"type": "number"}, "y": {"type": "number"}, "width": {"type": "number"}, "height": {"type": "number"},
         "above": {"type": "boolean", "description": "true＝蓋在筆跡上面"}},
         "required": ["notebook", "path"]}},
    {"name": "notes_add_html", "description": "把一段 HTML／SVG 放成卡片：頁面上是排好的樣子，下面有一條名片寫名稱，使用者點右下角就能打開來操作（按鈕、滑桿都能用）。適合互動圖解、示意圖、表格",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK, "page": PAGE,
         "html": {"type": "string", "description": "原始碼：一小段（<div>…、<svg viewBox=\"0 0 680 H\">，照 712 寬排，有跟 Claude 小工具一樣的 CSS 變數、c-blue 等顏色類別、#arrow 箭頭）或完整網頁（900 寬）"},
         "path": {"type": "string", "description": "或給 Mac 上 .html／.svg 檔的完整路徑"},
         "x": {"type": "number"}, "y": {"type": "number"}, "width": {"type": "number", "description": "卡片寬（頁面座標）；高度照比例"},
         "dark": {"type": "boolean", "description": "深色版；不給＝照紙的顏色"},
         "title": {"type": "string", "description": "名片上的名稱；不給＝用網頁裡的標題"},
         "color": {"type": "string", "enum": ["靛藍", "天藍", "綠", "黃", "橘", "紅", "紫", "灰"], "description": "名片和框的顏色；不給＝使用者的預設"},
         "replace": {"type": "string", "description": "換掉這張 HTML 卡片的內容（圖片 id），位置和寬度不變"}},
         "required": ["notebook"]}},
    {"name": "notes_read_html", "description": "讀一張 HTML 卡片的原始碼（notes_read 的圖片 url 是 htmlcard:<編號>）",
     "inputSchema": {"type": "object", "properties": {"id": {"type": "string", "description": "編號，或整個 htmlcard:… 字串"}}, "required": ["id"]}},
    {"name": "notes_search", "description": "在所有筆記本的文字方塊、大綱、名稱裡找字（手寫和課本 PDF 的字找不到）",
     "inputSchema": {"type": "object", "properties": {"q": {"type": "string"}, "limit": {"type": "integer"}}, "required": ["q"]}},
    {"name": "notes_open", "description": "讓 iPad 打開某一本筆記，跳到某一頁、把某一塊捲進畫面（跳之前自動插旗子）",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK, "page": PAGE,
         "rect": {"type": "object", "properties": {"x": {"type": "number"}, "y": {"type": "number"}, "w": {"type": "number"}, "h": {"type": "number"}}}},
         "required": ["notebook"]}},
    {"name": "notes_ocr", "description": "把一頁（或一塊）的手寫、課本文字辨識成文字（中英文；數學式常認錯）",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK, "page": PAGE,
         "x": {"type": "number"}, "y": {"type": "number"}, "w": {"type": "number"}, "h": {"type": "number"}},
         "required": ["notebook"]}},
    {"name": "notes_marks", "description": "讀一本的圖釘和區塊（白板的框）：位置、名稱、顏色、符號、分組；也回可以用的顏色和符號",
     "inputSchema": {"type": "object", "properties": {"notebook": NOTEBOOK}, "required": ["notebook"]}},
    {"name": "notes_edit_marks", "description": "一次加、改、刪圖釘和區塊（打開中的那本只算一步上一步）。順序：delete → update → add。update 用 id（或唯一的名稱）指定，改名用 rename",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK,
         "pins": {"type": "object", "description": "{add: [{name, x, y, page（筆記本才要）, color, symbol, group, hidden}], update: [{id, rename, x, y, page, color, symbol, group, hidden}], delete: [id 或名稱]}"},
         "frames": {"type": "object", "description": "只有白板：{add: [{name, x, y, w, h, color, fill, fillLevel, locked}], update: [{id, rename, x, y, w, h（只動框）, dx, dy（框連裡面的東西一起移動）, color（外框）, fill（裡面：none、default、notes_marks 的 frameFills 名稱或 #RRGGBB）, fillLevel（淡／中／深／實心 或 0～1）, collapsed（收合／展開）, fit（true＝大小貼合裡面的東西）, locked}], delete: [id 或名稱]}。dx、dy、collapsed、fit 要白板打開著"}},
         "required": ["notebook"]}},
    {"name": "notes_undo", "description": "在 iPad 上按上一步（redo:true＝重做）。只有打開中的那本有；用來收回自己剛剛做錯的修改，不要拿來復原使用者的動作（除非他要求）",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK, "redo": {"type": "boolean"},
         "times": {"type": "integer", "description": "按幾次（預設 1，最多 50）"}},
         "required": ["notebook"]}},
    {"name": "notes_templates", "description": "列出使用者的文字方塊模板（名稱、字級、粗體、框的顏色、哪個是新方塊的預設）。加方塊時用 template 套用，樣子才會跟使用者的一致",
     "inputSchema": {"type": "object", "properties": {}}},
    {"name": "notes_jump_mark", "description": "讓 iPad 跳到某個圖釘或區塊（沒打開會先打開）",
     "inputSchema": {"type": "object", "properties": {
         "notebook": NOTEBOOK, "pin": {"type": "string", "description": "圖釘的 id 或名稱"},
         "frame": {"type": "string", "description": "區塊的 id 或名稱"}},
         "required": ["notebook"]}},
    {"name": "notes_new_notebook", "description": "新增一本筆記本或白板",
     "inputSchema": {"type": "object", "properties": {
         "title": {"type": "string"}, "board": {"type": "boolean", "description": "true＝白板"},
         "folder": {"type": "string", "description": "資料夾名稱；不給＝最外層"}},
         "required": ["title"]}},
]


class ToolError(Exception):
    pass


def api(method, path, body=None, raw=False):
    """呼叫 iPad；noteapp.call 失敗時會 sys.exit，這裡接住變成錯誤訊息"""
    try:
        status, data = noteapp.call(method, path, body, raw=raw)
    except SystemExit as e:
        raise ToolError(str(e.code) if e.code else "連不到 iPad")
    if status != 200:
        msg = data.get("error") if isinstance(data, dict) else None
        raise ToolError(msg or ("iPad 回了錯誤 %s" % status))
    return data


def nb(args):
    key = args.get("notebook")
    if not key:
        raise ToolError("要給 notebook")
    return urllib.parse.quote(str(key), safe="")


def text_result(data):
    return {"content": [{"type": "text", "text": json.dumps(data, ensure_ascii=False, indent=1)}]}


def pick(args, keys):
    return {k: args[k] for k in keys if k in args and args[k] is not None}


def run_tool(name, args):
    if name == "notes_list":
        data = api("GET", "/notebooks")
        lines = []
        for n in data.get("notebooks", []):
            where = n.get("folder") or "最外層"
            if n.get("inBoard"):
                where += "／白板「%s」裡" % n["inBoard"]
            lines.append("%s｜%s｜%s｜%s%s" % (n["id"], "白板" if n.get("board") else "筆記本", n["title"], where,
                                            "｜開著" if n.get("open") else ""))
        return {"content": [{"type": "text", "text": "編號｜種類｜名稱｜位置\n" + "\n".join(lines)}]}
    if name == "notes_current":
        return text_result(api("GET", "/current"))
    if name == "notes_read":
        q = {}
        if args.get("from"): q["from"] = args["from"]
        if args.get("to"): q["to"] = args["to"]
        if args.get("texts") is False: q["texts"] = 0
        q.update(region_args(args))
        return text_result(api("GET", "/notebooks/%s?%s" % (nb(args), urllib.parse.urlencode(q))))
    if name == "notes_image":
        q = pick(args, ["page", "x", "y", "w", "h", "width"])
        q.setdefault("width", 1000)
        data = api("GET", "/notebooks/%s/image?%s" % (nb(args), urllib.parse.urlencode(q)), raw=True)
        return {"content": [{"type": "image", "data": base64.b64encode(data).decode("ascii"), "mimeType": "image/jpeg"}]}
    if name == "notes_add_texts":
        body = pick(args, ["page", "boxes", "links", "x", "y", "gap"])
        return text_result(api("POST", "/notebooks/%s/texts" % nb(args), body))
    if name == "notes_add_pages":
        body = pick(args, ["after", "count", "paper", "pages"])
        if isinstance(body.get("after"), str) and body["after"].isdigit():
            body["after"] = int(body["after"])
        return text_result(api("POST", "/notebooks/%s/pages" % nb(args), body))
    if name == "notes_edit_text":
        body = pick(args, ["text", "x", "y", "width", "size", "bold", "underline", "underlineColor", "color", "frame",
                           "markdown", "sticky", "folded", "url", "fixedWidth", "viewHeight", "airy", "table", "branchFolded", "fill", "fillMode",
                           "shape", "backing", "locked", "align", "template"])
        box = urllib.parse.quote(str(args.get("box", "")), safe="")
        return text_result(api("PATCH", "/notebooks/%s/texts/%s" % (nb(args), box), body))
    if name == "notes_delete_text":
        box = urllib.parse.quote(str(args.get("box", "")), safe="")
        return text_result(api("DELETE", "/notebooks/%s/texts/%s" % (nb(args), box)))
    if name == "notes_add_outline":
        body = pick(args, ["title", "page", "parent"])
        return text_result(api("POST", "/notebooks/%s/outline" % nb(args), body))
    if name == "notes_batch":
        body = pick(args, ["page", "delete", "deleteImages", "update", "move", "group", "ungroup", "updateLinks",
                           "unlink", "add", "links", "x", "y", "gap"])
        return text_result(api("POST", "/notebooks/%s/batch" % nb(args), body))
    if name == "notes_voice_words":
        return text_result(api("GET", "/voice/words"))
    if name == "notes_voice_words_update":
        return text_result(api("PUT", "/voice/words", pick(args, ["add", "remove", "text", "mathLaTeX"])))
    if name == "notes_edit_outline":
        body = {k: args[k] for k in ["title", "parent", "page"] if k in args}
        item = urllib.parse.quote(str(args.get("item", "")), safe="")
        return text_result(api("PATCH", "/notebooks/%s/outline/%s" % (nb(args), item), body))
    if name == "notes_delete_outline":
        item = urllib.parse.quote(str(args.get("item", "")), safe="")
        return text_result(api("DELETE", "/notebooks/%s/outline/%s" % (nb(args), item)))
    if name == "notes_set_paper":
        page = urllib.parse.quote(str(args.get("page", 1)), safe="")
        return text_result(api("PATCH", "/notebooks/%s/pages/%s" % (nb(args), page), pick(args, ["paper", "paperColor"])))
    if name == "notes_marks":
        return text_result(api("GET", "/notebooks/%s/marks" % nb(args)))
    if name == "notes_edit_marks":
        return text_result(api("POST", "/notebooks/%s/marks" % nb(args), pick(args, ["pins", "frames"])))
    if name == "notes_undo":
        path = "/notebooks/%s/%s" % (nb(args), "redo" if args.get("redo") else "undo")
        return text_result(api("POST", path, pick(args, ["times"])))
    if name == "notes_templates":
        return text_result(api("GET", "/templates"))
    if name == "notes_jump_mark":
        return text_result(api("POST", "/notebooks/%s/marks/jump" % nb(args), pick(args, ["pin", "frame"])))
    if name == "notes_measure":
        q = pick(args, ["page"])
        q.update(region_args(args))
        if args.get("ids"): q["ids"] = ",".join(args["ids"])
        return text_result(api("GET", "/notebooks/%s/measure?%s" % (nb(args), urllib.parse.urlencode(q))))
    if name == "notes_add_image":
        path = os.path.expanduser(str(args.get("path", "")))
        try:
            with open(path, "rb") as f:
                data = f.read()
        except OSError as e:
            raise ToolError("讀不到圖片檔：%s" % e)
        if len(data) > 20_000_000:
            raise ToolError("圖片太大（超過 20 MB）")
        body = pick(args, ["page", "x", "y", "width", "height", "above"])
        body["data"] = base64.b64encode(data).decode("ascii")
        return text_result(api("POST", "/notebooks/%s/images" % nb(args), body))
    if name == "notes_add_html":
        body = pick(args, ["page", "html", "x", "y", "width", "dark", "replace", "title", "color"])
        if not body.get("html") and args.get("path"):
            try:
                with open(os.path.expanduser(str(args["path"])), encoding="utf-8") as f:
                    body["html"] = f.read()
            except (OSError, UnicodeDecodeError) as e:
                raise ToolError("讀不到 HTML 檔：%s" % e)
        return text_result(api("POST", "/notebooks/%s/html" % nb(args), body))
    if name == "notes_read_html":
        card = str(args.get("id", "")).replace("htmlcard:", "").split("#")[0]
        return text_result(api("GET", "/html/%s" % urllib.parse.quote(card, safe="")))
    if name == "notes_search":
        q = pick(args, ["q", "limit"])
        return text_result(api("GET", "/search?%s" % urllib.parse.urlencode(q)))
    if name == "notes_open":
        return text_result(api("POST", "/open", pick(args, ["notebook", "page", "rect"])))
    if name == "notes_ocr":
        q = pick(args, ["page", "x", "y", "w", "h"])
        return text_result(api("GET", "/notebooks/%s/ocr?%s" % (nb(args), urllib.parse.urlencode(q))))
    if name == "notes_new_notebook":
        return text_result(api("POST", "/notebooks", pick(args, ["title", "board", "folder"])))
    raise ToolError("沒有這個工具：%s" % name)


def send(msg):
    sys.stdout.write(json.dumps(msg, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def handle(msg):
    method = msg.get("method")
    mid = msg.get("id")
    if mid is None:
        return                                    # 通知（例如 notifications/initialized）不用回
    if method == "initialize":
        version = (msg.get("params") or {}).get("protocolVersion") or "2025-06-18"
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": version,
            "capabilities": {"tools": {}},
            "serverInfo": {"name": SERVER_NAME, "version": SERVER_VERSION},
            "instructions": INSTRUCTIONS}})
    elif method == "ping":
        send({"jsonrpc": "2.0", "id": mid, "result": {}})
    elif method == "tools/list":
        send({"jsonrpc": "2.0", "id": mid, "result": {"tools": TOOLS}})
    elif method == "tools/call":
        params = msg.get("params") or {}
        try:
            result = run_tool(params.get("name"), params.get("arguments") or {})
        except ToolError as e:
            result = {"content": [{"type": "text", "text": str(e)}], "isError": True}
        except Exception as e:                    # 不讓連接器整個掛掉
            result = {"content": [{"type": "text", "text": "連接器出錯：%r" % e}], "isError": True}
        send({"jsonrpc": "2.0", "id": mid, "result": result})
    else:
        send({"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "不支援：%s" % method}})


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            send({"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "看不懂的訊息"}})
            continue
        if isinstance(msg, list):
            for m in msg:
                handle(m)
        else:
            handle(msg)


if __name__ == "__main__":
    main()
