#!/bin/zsh
# 用法：scripts/selftest.sh [--tide]
# 真的打开面板走一遍主要操作，约 15 秒。合成内容、私有剪贴板；用后台方式启动，不抢前台。
# 素材先拷到临时目录：App 直接读“文稿”会触发系统授权弹窗。
cd "${0:A:h}/.."
# 有人在用电脑（一分钟内动过键鼠）就静默跑：不弹窗、不抢焦点。
idle=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {printf "%d", $NF/1e9; exit}')
(( idle < 60 )) && set -- "$@" --quiet
work=$(mktemp -d -t xishi-selftest) app="$PWD/build/Build/Products/${CONFIG:-Debug}/夕拾.app"
cp -R Fixtures "$work/fixtures"
open -g -n "$app" --args --demo "$work/fixtures" --scene selftest --output "$work/log" "$@"
for i in {1..150}; do sleep 0.2; tail -1 "$work/log" 2>/dev/null | grep -qE "^全部通过$|^[0-9]+ 项失败$" && break; done
cat "$work/log" 2>/dev/null || print "没有结果"
pkill -f -- "--demo $work/fixtures"
tail -1 "$work/log" 2>/dev/null | grep -q "^全部通过$"
