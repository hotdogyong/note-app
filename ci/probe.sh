#!/bin/bash
# 查模擬器開機怎麼關掉用不到的服務（只有手動跑 sim.yml、場景填 @probe 才會用到）
U=$1; OUT=$2
D=~/Library/Developer/CoreSimulator/Devices/$U/data
say() { echo "$(date -u +%T) $*" >> "$OUT"; }
running() { xcrun simctl spawn "$U" launchctl list 2>/dev/null | awk 'NR > 1 && $1 != "-" {print $3}'; }
show() {
  say "$1：正在跑 $(running | wc -l | tr -d ' ') 個，負載 $(sysctl -n vm.loadavg)"
  running | grep -E "homed|maild|remindd|chronod|PosterBoard|itunescloudd" >> "$OUT"
}

say "A. 開機時指定兩個不要開"
xcrun simctl boot "$U" --disabledJob=com.apple.homed --disabledJob=com.apple.email.maild >> "$OUT" 2>&1
sleep 25
ps -Ao args | grep "[l]aunchd_sim" >> "$OUT"
show "A"
xcrun simctl spawn "$U" launchctl print-disabled system 2>&1 | head -30 >> "$OUT"
find "$D/var/run" "$D/var/db" -maxdepth 3 -iname "*launchd*" >> "$OUT" 2>&1
B=$(find "$D/var/run" -name "launchd_bootstrap.plist" | head -1)
[ -n "$B" ] && plutil -convert xml1 -o /tmp/boot.xml "$B" && { wc -c /tmp/boot.xml; head -c 1500 /tmp/boot.xml; grep -n -A 3 -i "disabled" /tmp/boot.xml | head -40; } >> "$OUT" 2>&1

say "B. 開著的時候叫它記住不要開"
touch /tmp/mark; sleep 1
for L in com.apple.remindd com.apple.chronod com.apple.itunescloudd; do
  xcrun simctl spawn "$U" launchctl disable "system/$L" >> "$OUT" 2>&1
done
sleep 3
xcrun simctl spawn "$U" launchctl print-disabled system 2>&1 | head -40 >> "$OUT"
find "$D" -newer /tmp/mark -type f 2>/dev/null | grep -i "launchd\|disabled\|overrid" >> "$OUT"
for f in $(find "$D" -newer /tmp/mark -type f 2>/dev/null | grep -i "launchd\|disabled\|overrid" | head -4); do echo "== $f"; plutil -p "$f" | head -40; done >> "$OUT" 2>&1
xcrun simctl shutdown "$U"; sleep 3

say "C. 關機再開，看有沒有記住"
xcrun simctl boot "$U" >> "$OUT" 2>&1
sleep 25
show "C"
xcrun simctl spawn "$U" launchctl print-disabled system 2>&1 | head -40 >> "$OUT"
say "完成"
