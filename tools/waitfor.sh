#!/bin/zsh
# 等雲端做完：waitfor.sh <結果分支> <commit> [<結果分支> <commit> …]（最多約 55 分鐘）
# 可以一次等好幾批（只用一個程式、一次抓完，不要每一批各開一個：Mac 會一直忙）；每好一批就印一行，全部好了才結束
# 分支：ci-wip-errors（只編譯）、ci-results（正式的安裝檔）、ci-shots-<批>（模擬器截圖）
# 印出 status.txt；編譯要 status=0 才算成功（gh run list 顯示 success 不準）
cd "${0:A:h}/.." || exit 1
typeset -A want
while (( $# >= 2 )); do want[$1]=$2; shift 2; done
for i in {1..82}; do
  refs=()
  for b in ${(k)want}; do refs+=("+refs/heads/${b}:refs/remotes/origin/${b}"); done
  # 還沒有的分支會讓整次失敗，失敗才一個一個抓
  if ! git fetch -q origin $refs 2>/dev/null; then
    for r in $refs; do git fetch -q origin "$r" 2>/dev/null; done
  fi
  for b in ${(k)want}; do
    t=$(git show "origin/${b}:status.txt" 2>/dev/null)
    if [[ "$t" == *"${want[$b]}"* ]]; then echo "好了 ${b}：$t"; unset "want[$b]"; fi
  done
  (( ${#want} == 0 )) && exit 0
  sleep 40
done
echo "等不到 ${(kv)want}"; exit 1
