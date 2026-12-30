#!/bin/bash
# ./build.sh            build into ./build
# ./build.sh install    build, copy to ~/Applications and open it
set -euo pipefail
cd "$(dirname "$0")"
# To release: raise VERSION, commit, then publish a GitHub release tagged v<VERSION>
VERSION=${LOCALUME_VERSION:-1.5}
# Where the Update button looks, "owner/name". Taken from the clone's GitHub address
REPO=${LOCALUME_REPO:-$(git remote get-url origin 2>/dev/null | sed -nE 's#^(git@github\.com:|(https|ssh)://([^/]*@)?github\.com/)([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)/?$#\4#p' || true)}
REPO=${REPO%.git}
A="build/Localume.app"; T=$(mktemp -d)
rm -rf "$A"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources"
swiftc -O -parse-as-library Sources/*.swift -lsqlite3 -o "$A/Contents/MacOS/Localume"
cat > "$A/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>app.localume.menubar</string><key>CFBundleName</key><string>Localume</string><key>CFBundleExecutable</key><string>Localume</string><key>CFBundleIconFile</key><string>AppIcon</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleShortVersionString</key><string>$VERSION</string><key>LSMinimumSystemVersion</key><string>14.0</string><key>LSUIElement</key><true/><key>LocalumeRepository</key><string>$REPO</string></dict></plist>
P
I="$T/AppIcon.iconset"; mkdir -p "$I"; "$A/Contents/MacOS/Localume" --icon "$T/i.png"
for n in 16 32 128 256 512; do sips -z $n $n "$T/i.png" --out "$I/icon_${n}x${n}.png" >/dev/null; sips -z $((n*2)) $((n*2)) "$T/i.png" --out "$I/icon_${n}x${n}@2x.png" >/dev/null; done
iconutil -c icns "$I" -o "$A/Contents/Resources/AppIcon.icns"
codesign --force -s - "$A"
echo "Built $A"
if [ "${1:-}" = install ]; then
  mkdir -p "$HOME/Applications"
  if pkill -x "Localume"; then sleep 2; fi
  rm -rf "$HOME/Applications/Localume.app"
  cp -R "$A" "$HOME/Applications/"
  open "$HOME/Applications/Localume.app"
  echo "Installed to ~/Applications"
fi
