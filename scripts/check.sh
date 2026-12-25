#!/bin/zsh
# 构建 Release，两个主题的操作测试和核心测试全过才算数。安装和发布都先走这一步。
cd "${0:A:h}/.."
logs=$(mktemp -d -t xishi-check)
scripts/build.sh Release || { print "构建失败"; exit 1 }
(cd Core && swift test > $logs/core.log 2>&1) & core=$!
idle=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {printf "%d", $NF/1e9; exit}')
run() { CONFIG=Release scripts/selftest.sh "${@:2}" > $logs/$1.log }
if (( idle < 60 )); then
  # 有人在用电脑：静默跑，两套一起
  run tide --tide & a=$!
  run scroll & b=$!
  wait $a; wait $b
else
  run tide --tide; run scroll
fi
for theme in tide scroll; do
  tail -1 $logs/$theme.log | grep -q '^全部通过$' || { print "$theme："; grep 失败 $logs/$theme.log; print "操作测试没全过"; exit 1 }
done
wait $core || { grep -E "✘|error:" $logs/core.log | head; print "核心测试没全过"; exit 1 }
print "测试全过：$(grep -ch '^通过' $logs/tide.log) + $(grep -ch '^通过' $logs/scroll.log) 项操作，$(grep -oE '[0-9]+ tests' $logs/core.log | tail -1)"
