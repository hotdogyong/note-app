#!/bin/zsh
# 等雲端做完：waitfor.sh <結果分支> <commit>（最多約 28 分鐘）
# 分支：ci-wip-errors（只編譯）、ci-results（正式的安裝檔）、ci-shots-<批>（模擬器截圖）
# 印出 status.txt；編譯要 status=0 才算成功（gh run list 顯示 success 不準）
cd "${0:A:h}/.." || exit 1
for i in {1..84}; do
  git fetch -q origin "+refs/heads/${1}:refs/remotes/origin/${1}" 2>/dev/null
  t=$(git show "origin/${1}:status.txt" 2>/dev/null)
  if [[ "$t" == *"$2"* ]]; then echo "好了：$t"; exit 0; fi
  sleep 20
done
echo "等不到 $1 $2"; exit 1
