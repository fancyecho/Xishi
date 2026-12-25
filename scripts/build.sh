#!/bin/zsh
# 用法：scripts/build.sh [Debug|Release]。增量构建，只打印错误、警告和耗时。
cd "${0:A:h}/.."
config=${1:-Debug} start=$SECONDS
xcodebuild -project Changjuan.xcodeproj -scheme Changjuan -configuration $config -derivedDataPath build -quiet build 2>&1 | grep -E "\.swift:[0-9]+:[0-9]+: (error|warning)|error:|BUILD" | sort -u | head -40
result=$pipestatus[1]
print "$config 用时 $((SECONDS - start)) 秒"
exit $result
