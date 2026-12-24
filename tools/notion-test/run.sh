#!/bin/bash
# Notion 匯入分支：不碰畫面的部分（連線、內文轉換、排版、切段落、新舊比較）在 Mac 上直接測，不用等雲端編譯
#   bash tools/notion-test/run.sh          全部（五份同時跑，約一分鐘）
#   bash tools/notion-test/run.sh text     只跑一份（text、api、fake、layout、peek）
# 畫面的部分在模擬器測：gh workflow run sim.yml --ref proto/notion -f batch=n1 -f scenes="board notionimport"
here="$(cd "$(dirname "$0")" && pwd)"; src="$here/../../Sources"
out="$(mktemp -d)"; trap 'rm -rf "$out"' EXIT
flags=(-swift-version 5)
# 有些 Command Line Tools 裡 SwiftBridging 重複定義、什麼都編不過：蓋掉其中一份（不改系統檔案）
inc=/Library/Developer/CommandLineTools/usr/include/swift
if [ -f "$inc/module.modulemap" ] && [ -f "$inc/bridging.modulemap" ]; then
  : > "$out/empty.modulemap"
  echo "{\"version\":0,\"case-sensitive\":\"false\",\"roots\":[{\"type\":\"file\",\"name\":\"$inc/module.modulemap\",\"external-contents\":\"$out/empty.modulemap\"}]}" > "$out/overlay.yaml"
  flags+=(-vfsoverlay "$out/overlay.yaml" -Xcc -ivfsoverlay -Xcc "$out/overlay.yaml")
fi
one() {
  local name=$1; shift
  mkdir -p "$out/$name"; cp "$here/$name.swift" "$out/$name/main.swift"
  local files=(); for f in "$@"; do files+=("$src/$f.swift"); done
  if swiftc "${flags[@]}" "${files[@]}" "$out/$name/main.swift" -o "$out/$name/t" > "$out/$name/build" 2>&1; then "$out/$name/t" > "$out/$name/log" 2>&1 || echo "（中途停了）" >> "$out/$name/log"
  else grep "error" "$out/$name/build" > "$out/$name/log"; fi
}
[ -z "$1" ] || [ "$1" = text ]   && one text NotionText &
[ -z "$1" ] || [ "$1" = layout ] && one layout NotionLayout &
[ -z "$1" ] || [ "$1" = peek ]   && one peek PeekText &
[ -z "$1" ] || [ "$1" = api ]    && one api NotionAPI NotionText &
[ -z "$1" ] || [ "$1" = fake ]   && one fake NotionAPI NotionText NotionFake NotionDiff PeekText &
wait
bad=0
for t in text layout peek api fake; do
  [ -f "$out/$t/log" ] || continue
  if tail -1 "$out/$t/log" | grep -q "全部通過"; then echo "✅ $t：$(grep -c '^✅\|^✓' "$out/$t/log") 項通過"
  else bad=1; echo "❌ $t"; grep -v '^✅\|^✓' "$out/$t/log" | head -60; fi
done
exit $bad
