#!/bin/bash
# 概念卡純資料的測試：在這台 Mac 上跑（不用 iOS）。module map 重複的問題用虛擬檔案繞過，不改系統檔案
cd "$(dirname "$0")/../.." || exit 1
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
: > "$T/empty.modulemap"
echo "{ \"version\": 0, \"case-sensitive\": \"false\", \"roots\": [ { \"type\": \"file\", \"name\": \"/Library/Developer/CommandLineTools/usr/include/swift/bridging.modulemap\", \"external-contents\": \"$T/empty.modulemap\" } ] }" > "$T/overlay.yaml"
swiftc -swift-version 6 -vfsoverlay "$T/overlay.yaml" -Xcc -ivfsoverlay -Xcc "$T/overlay.yaml" Sources/CardModel.swift tools/cardtest/main.swift -o "$T/t" && "$T/t"
