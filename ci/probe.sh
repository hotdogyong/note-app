#!/bin/bash
# 查模擬器「記住不要開的服務」存在哪個檔案（只有手動跑 sim.yml、場景填 @probe 才會用到）
U=$1; OUT=$2
C=~/Library/Developer/CoreSimulator
D=$C/Devices/$U/data
say() { echo "$(date -u +%T) $*" >> "$OUT"; }
running() { xcrun simctl spawn "$U" launchctl list 2>/dev/null | awk 'NR > 1 && $1 != "-" {print $3}'; }
show() {
  say "$1：正在跑 $(running | wc -l | tr -d ' ') 個（該關的還在跑 $(running | grep -cxFf /tmp/quiet.txt) 個），負載 $(sysctl -n vm.loadavg)"
  say "登記不要開的 $(xcrun simctl spawn "$U" launchctl print-disabled system 2>&1 | grep -c '=> disabled') 個"
}
look() {   # 最近改過、裡面有這個名字的檔案
  say "$1"
  sudo find "$C" /private/var/db /private/var/run /private/var/tmp /private/tmp /private/var/folders -newer /tmp/mark -type f -size -2000k 2>/dev/null \
    | while read -r f; do sudo grep -lq "com.apple.remindd" "$f" 2>/dev/null && { echo "找到 $f"; sudo ls -la "$f"; sudo plutil -p "$f" 2>/dev/null | head -12; }; done >> "$OUT" 2>&1
}

python3 ci/quiet.py "$U" > /tmp/quiet.txt 2>> "$OUT"
say "1. 開機前先寫好清單（照 Mac 放的位置猜）"
python3 - "$D" <<'PY' >> "$OUT" 2>&1
import os, plistlib, sys
labels = open("/tmp/quiet.txt").read().split()
for sub in ("var/db/com.apple.xpc.launchd", "private/var/db/com.apple.xpc.launchd"):
    d = os.path.join(sys.argv[1], sub)
    if sub.startswith("private") and not os.path.isdir(os.path.join(sys.argv[1], "private")):
        continue
    os.makedirs(d, exist_ok=True)
    for name in ("disabled.plist", "disabled.501.plist", "disabled.0.plist"):
        with open(os.path.join(d, name), "wb") as f:
            plistlib.dump({l: True for l in labels}, f)
    print("寫了", d, len(labels))
PY
ls -la "$D" "$D/var" "$D/var/db" >> "$OUT" 2>&1
touch /tmp/mark; sleep 1
xcrun simctl boot "$U" >> "$OUT" 2>&1
sleep 20
show "開機前寫好清單"

say "2. 用指令登記一個，找它寫在哪裡"
touch /tmp/mark; sleep 1
xcrun simctl spawn "$U" launchctl disable system/com.apple.remindd >> "$OUT" 2>&1
sleep 4
look "登記之後"
xcrun simctl shutdown "$U" >> "$OUT" 2>&1; sleep 3
look "關機之後"
say "完成"
