#!/bin/zsh
# 用真的系统截图走一遍接管：截一小块屏幕角落，看多久收到、有没有拷贝、有没有落下，退出后系统设置有没有还原。
# 独立的历史、偏好和剪贴板，不碰真实记录；屏幕底边会短暂出现一张小卡片。约 10 秒。
cd "${0:A:h}/.."
# 装好的夕拾也会收到这张测试截图，还会盖掉用户的剪贴板，所以它开着就不跑。
pgrep -f '^/Applications/夕拾.app/Contents/MacOS/夕拾' > /dev/null && { print "夕拾正开着，先退出再测"; exit 2 }
work=$(mktemp -d -t xishi-shot) suite=app.xishi.isolated domain=com.apple.screencapture
app="$PWD/build/Build/Products/${CONFIG:-Release}/夕拾.app/Contents/MacOS/夕拾"
state() { defaults read $domain show-thumbnail 2>/dev/null || print 没设 }
fail=0; check() { if eval "$1"; then print "✓ $2"; else print "✗ $2"; fail=1; fi }
defaults delete $suite 2>/dev/null
defaults write $suite hasStarted -bool true; defaults write $suite collectsScreenshots -bool true
defaults write $suite screenshotsSeen -date "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
before=$(state); folder=$(defaults read $domain location-screenshot 2>/dev/null || print ~/Desktop); folder=${~folder}
swiftc scripts/shotprobe.swift -o "$work/probe" || exit 1
"$app" --isolated "$work/data" --takes-over > "$work/app.log" 2>&1 & pid=$!
sleep 1.5
check '[[ $(state) == 0 ]]' "打开后系统不再停留缩略图"
ls "$folder" > "$work/before"
"$work/probe" $pid "$work/data/history.sqlite" 5 > "$work/probe.log" & probe=$!
sleep 0.3; screencapture -p -x -R0,0,64,40
wait $probe; cat "$work/probe.log"
check 'grep -q "^收到" "$work/probe.log"' "截图进了历史"
check 'grep -q "^拷贝" "$work/probe.log"' "截图上了剪贴板"
check 'grep -q "^卡片出现" "$work/probe.log" && grep -q "^卡片离开" "$work/probe.log"' "卡片落下又离开"
kill $pid; wait $pid 2>/dev/null
check '[[ $(state) == "$before" ]]' "退出后系统设置还原（$before）"
# 只删这次自己截的那一张：前后对比多出来的、64×40 点大小、带截图标记的。
ls "$folder" | diff "$work/before" - | sed -n 's/^> //p' | while read -r name; do
  width=$(sips -g pixelWidth "$folder/$name" 2>/dev/null | awk '/pixelWidth/ {print $2}')
  [[ $width == 64 || $width == 128 ]] && xattr "$folder/$name" | grep -q kMDItemIsScreenCapture && rm "$folder/$name"
done
defaults delete $suite 2>/dev/null; rm -rf "$work"
exit $fail
