#!/bin/bash
# 出安裝檔之前檢查編好的 App（v12.17.86）。用法：appcheck.sh <NoteApp.app>
# 下面三件只要有一件不對，iPad 上一打開就閃退，編譯和模擬器都看不出來
app=$1
here=$(cd "$(dirname "$0")" && pwd)
bad=0

# 1. 語音的動態程式庫沒跟著進來（v12.17.70）
if [ -f "$app/Frameworks/CTranscribe.framework/CTranscribe" ]; then echo "語音的程式庫：有"; else echo "不對：少了語音的程式庫"; bad=1; fi

# 2. 主執行緒的堆疊要是 4 MB（project.yml 的 OTHER_LDFLAGS；沒寫的話 iPad 只給 1008 KB）
if otool -l "$app/NoteApp" | grep -q "stacksize 4194304"; then echo "主執行緒的堆疊：4 MB"; else echo "不對：主執行緒的堆疊不是 4 MB"; bad=1; fi

# 3. 畫面的型別包太多層（v12.17.84、v12.17.85 就是這樣一打開就閃退）
python3 -I "$here/typedepth.py" --limit 50 "$app/NoteApp" || bad=1

exit $bad
