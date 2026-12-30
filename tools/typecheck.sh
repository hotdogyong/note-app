#!/bin/zsh
# 推上雲端之前，在這台 Mac 先檢查型別（v12.17.86）。
# 這台不能編 App（裝不了 Xcode 26），但命令列工具附的 macOS SDK 裡有一份 Mac Catalyst 用的 UIKit、SwiftUI、PencilKit：
# 只檢查指定的檔案，其他檔只當參考。名稱打錯、少參數、型別不對、並行檢查都抓得到。
#   用法：tools/typecheck.sh PenInk PenBox      （不用寫 .swift）
#   第一次要先編系統的模組，約 4 分鐘、佔 400 MB（放在暫存資料夾，刪掉會再做）；之後一般的檔約 4 秒，
#   NotebookView 約 1 分鐘、NotebookEditor 約 2 分半。一次檢查一個就好，這台只有 8 GB
# SDK 比較舊，這些不用理（改之前就會報）：找不到 iOS 26 才有的東西（glassEffect、SpeechAnalyzer、PKInk 的新筆）、
# onPreferenceChange 裡改 @State、registerUndo 裡叫 main actor 的方法、NotebookEditor 的 body 太長檢查不完。
# 不放心就用 origin/main 的同一個檔比對。這裡過了，雲端的編譯還是要跑。
emulate -L zsh
[[ $# -gt 0 ]] || { sed -n 2,10p "$0"; exit 1 }
tools=/Library/Developer/CommandLineTools
sdk=$tools/SDKs/MacOSX.sdk
target=x86_64-apple-ios18.1-macabi
[[ $(uname -m) == arm64 ]] && target=arm64-apple-ios18.1-macabi
work=${TMPDIR:-/tmp}/notee-typecheck
mkdir -p $work/fake $work/cache
# 命令列工具裡有兩份一樣的 modulemap，不蓋掉一份會說重複
: > $work/empty.modulemap
print -r -- "{\"version\":0,\"case-sensitive\":\"false\",\"roots\":[{\"name\":\"$tools/usr/include/swift\",\"type\":\"directory\",\"contents\":[{\"name\":\"bridging.modulemap\",\"type\":\"file\",\"external-contents\":\"$work/empty.modulemap\"}]}]}" > $work/overlay.yaml
# 這個 SDK 沒有的模組：放空的，讓 import 過得去
print -r -- "// 空的" > $work/fake/empty.swift
for m in FoundationModels TranscribeCpp; do
  [[ -f $work/fake/$m.swiftmodule ]] || $tools/usr/bin/swiftc -emit-module -module-name $m -parse-as-library $work/fake/empty.swift -target $target -sdk $sdk -o $work/fake/$m.swiftmodule || exit 1
done
cd "${0:A:h}/../Sources" || exit 1
typeset -A want
for f in "$@"; do
  f=${${f:t}%.swift}
  [[ -f $f.swift ]] || { echo "沒有 $f.swift"; exit 1 }
  want[$f.swift]=1
done
files=()
for f in *.swift; do [[ -n "${want[$f]}" ]] && files+=(-primary-file $f) || files+=($f); done
out=$(nice -n 5 $tools/usr/bin/swift-frontend -typecheck $files -target $target -sdk $sdk -swift-version 6 -module-name NoteApp \
  -Fsystem $sdk/System/iOSSupport/System/Library/Frameworks -I $sdk/System/iOSSupport/usr/lib/swift -I $work/fake \
  -vfsoverlay $work/overlay.yaml -module-cache-path $work/cache -diagnostic-style llvm \
  -resource-dir $tools/usr/lib/swift -plugin-path $tools/usr/lib/swift/host/plugins 2>&1)
bad=$(print -r -- "$out" | grep "error:" | sort -u)
[[ -z "$bad" ]] && { echo "沒有錯誤：$*"; exit 0 }
print -r -- "$bad"
exit 1
