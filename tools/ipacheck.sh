#!/bin/zsh
# 下載最新的安裝檔放到 ../安裝檔 並檢查：ipacheck.sh 12.17.84
# 最後一行要是 1（語音的程式庫有包進去，沒有的話一打開就閃退）
cd "${0:A:h}/.." || exit 1
f="../安裝檔/NoteApp-v${1}.ipa"
gh release download latest -p NoteApp.ipa -O "$f" --clobber || exit 1
ls -lh "$f"; unzip -tq "$f" || exit 1
d=$(mktemp -d)
unzip -q -o "$f" "Payload/*.app/Info.plist" -d "$d"
p=$(ls "$d"/Payload/*.app/Info.plist)
v=$(plutil -extract CFBundleShortVersionString raw "$p")
for k in CFBundleShortVersionString CFBundleDisplayName CFBundleIdentifier NSMicrophoneUsageDescription NSPhotoLibraryAddUsageDescription NSAppleMusicUsageDescription; do echo "$k: $(plutil -extract $k raw "$p")"; done
[[ "$v" == "$1" ]] || { echo "版本不對：$v"; exit 1; }
python3 -I tools/typedepth.py --limit 50 "$f" || exit 1      # 畫面包太多層，iPad 上一打開就閃退（v12.17.86）
unzip -l "$f" | grep -c "Frameworks/CTranscribe.framework/CTranscribe$"
