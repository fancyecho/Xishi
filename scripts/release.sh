#!/bin/zsh
# 打包一个可以公开下载的版本。
#   scripts/release.sh 1.0.0            只在 build/release 里生成 dmg、zip 和校验文件
#   scripts/release.sh 1.0.0 --publish  再发布到 GitHub（要先提交并推送）
# 版本号以工程里的 MARKETING_VERSION 为准；发布说明在 docs/releases/版本号.md。
set -e
cd "${0:A:h}/.."
version=${1:?要给版本号} out="build/release" name="Xishi-$1" notes="docs/releases/$1.md"
[[ -f $notes ]] || { print "缺少发布说明 $notes"; exit 1 }
if [[ $2 == --publish ]]; then
  [[ -z $(git status --porcelain) ]] || { print "还有没提交的改动"; exit 1 }
  git fetch -q origin
  [[ $(git rev-parse HEAD) == $(git rev-parse '@{u}') ]] || { print "先推送，再发布"; exit 1 }
fi
scripts/check.sh
mkdir -p $out/stage
for old in $out/$name.dmg $out/$name.zip $out/$name.dmg.sha256 $out/$name.zip.sha256; do [[ -e $old ]] && rm $old; done
app="$out/stage/夕拾.app"
[[ -d $app ]] && rm -r $app
ditto "build/Build/Products/Release/夕拾.app" $app
[[ $(plutil -extract CFBundleShortVersionString raw $app/Contents/Info.plist) == $version ]] || { print "工程里的版本号不是 $version"; exit 1 }
# 去掉调试信息：里面是编译时的本机路径，带着用户名。
strip -S -x "$app/Contents/MacOS/夕拾"
# 公开的包用临时签名：个人开发证书会把邮箱写进签名里。
codesign --force --options runtime --sign - $app 2>/dev/null
codesign --verify --deep --strict $app
codesign -dvv $app 2>&1 | grep -q '^Authority=' && { print "签名里带着个人信息，停下"; exit 1 }
xattr -cr $app
[[ -L $out/stage/Applications ]] || ln -s /Applications $out/stage/Applications
mkdir -p $out/stage/.background
swift scripts/dmg-background.swift $out/stage/.background/sky.png
ditto -c -k --keepParent $app $out/$name.zip

# 访达排版时会把磁盘映像自己的路径记进去，所以在中性的位置上做。
work="/private/tmp/xishi-$version-$$.dmg"
hdiutil create -quiet -volname "夕拾" -srcfolder $out/stage -fs HFS+ -format UDRW -ov $work
# 访达只认标准位置上的磁盘，换个挂载点就排不了版。
mount="/Volumes/夕拾"
[[ -e $mount ]] && { print "先推出已经打开的“夕拾”磁盘映像"; exit 1 }
hdiutil attach -quiet $work -noverify -noautoopen
# 排好图标的位置；访达不给控制时就用默认样子。
osascript > /dev/null 2>&1 <<EOF || print "没能排版 dmg 窗口，用默认样子"
tell application "Finder"
  tell disk "夕拾"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {400, 240, 1000, 640}
    set theOptions to the icon view options of container window
    set arrangement of theOptions to not arranged
    set icon size of theOptions to 112
    set text size of theOptions to 13
    set background picture of theOptions to file ".background:sky.png"
    set position of item "夕拾.app" of container window to {165, 190}
    set position of item "Applications" of container window to {435, 190}
    update without registering applications
    delay 0.6
    close
  end tell
end tell
EOF
sync
hdiutil detach -quiet $mount || hdiutil detach -quiet -force $mount
hdiutil convert -quiet $work -format ULFO -o $out/$name.dmg
rm $work
# 最后打开成品查一遍，带着本机用户名就不算数。
hdiutil attach -quiet -readonly $out/$name.dmg -noautoopen
leaks=$(python3 -I scripts/leaks.py $mount "$USER" "$HOME")
hdiutil detach -quiet $mount
[[ -z $leaks ]] || { print "成品里带着本机信息，停下：$leaks"; exit 1 }
(cd $out && for file in $name.dmg $name.zip; do shasum -a 256 $file > $file.sha256; done && cat *.sha256 && ls -lh $name.*)
if [[ $2 == --publish ]]; then
  gh release create "v$version" $out/$name.dmg $out/$name.dmg.sha256 $out/$name.zip $out/$name.zip.sha256 --target $(git rev-parse HEAD) --title "夕拾 $version" --notes-file $notes
fi
