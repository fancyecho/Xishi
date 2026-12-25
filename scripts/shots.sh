#!/bin/zsh
# 离屏渲染各个场景，最多同时跑 4 个。用法：scripts/shots.sh 输出目录 [场景…]
# 场景写法：名字|内容|场景|额外参数
cd "${0:A:h}/.."
out=${1:?要给输出目录}; shift
mkdir -p "$out"
app="$PWD/build/Build/Products/${CONFIG:-Debug}/夕拾.app/Contents/MacOS/夕拾"
scenes=("$@")
(( $#scenes )) || scenes=(
  "mixed|mixed|row:1|" "text|text|row:4|" "chat|chat|row:1|" "shots|shots|row:1|"
  "dark|mixed|row:4|--dark" "dark-shots|shots|row:3|--dark" "day|mixed|day:7|" "piece|mixed|piece:7|"
  "search|mixed|search:上|" "dirty|dirty|row:0|" "empty|empty|row|" "day-dark|text|day:4|--dark")
print -l $scenes | xargs -P 4 -I{} zsh -c '
  IFS="|" read -r name content scene extra <<< "$1"
  "$2" --demo "$PWD/Fixtures" --content $content --scene $scene ${=extra} --output "$3/$name.png" 2>&1 | grep -v "^$" | sed "s/^/$name: /"
' _ {} "$app" "$out"
ls "$out" | wc -l
