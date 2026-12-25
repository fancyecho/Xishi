#!/bin/zsh
# 测试全过才装进“应用程序”。历史和设置不动。
cd "${0:A:h}/.."
scripts/check.sh || { print "没有安装"; exit 1 }
app="build/Build/Products/Release/夕拾.app"
# 自己用的这份拿开发者证书签名，系统才认得是同一个 App，授过的权限更新后还在。发布用的不走这里，见 release.sh。
identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
if [[ -n $identity ]]; then
  perl -e 'alarm 25; exec @ARGV' codesign --force --options runtime --sign $identity "$app" 2>/dev/null && print "已用开发者证书签名" || { print "证书签名没成功，改用临时签名"; codesign --force --options runtime --sign - "$app" }
fi
pid=$(pgrep -f '^/Applications/夕拾.app/Contents/MacOS/'); [[ -n $pid ]] && kill ${=pid} && sleep 1
ditto "$app" "/Applications/夕拾.app" && codesign --verify --deep "/Applications/夕拾.app" && open -g "/Applications/夕拾.app" && sleep 1.5
pgrep -f '^/Applications/夕拾.app/Contents/MacOS/夕拾' > /dev/null && print "已安装并在运行"
