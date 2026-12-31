#!/bin/bash
#
# 构建 HiDPI 菜单栏 App：编译 → 组装 .app → 生成图标 → ad-hoc 签名 → 打包 DMG
#
set -euo pipefail
umask 022

cd "$(dirname "$0")/.."
ROOT="$PWD"
APP_NAME="HiDPI"
BUNDLE_ID="pro.local.hidpi.air"
VERSION="$(sed -n 's/^public let hidpiVersion = "\([0-9][0-9.]*\)"$/\1/p' Sources/HiDPICore/DisplayCatalog.swift)"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "版本号格式错误" >&2; exit 1; }
BUILD=201
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"

if [ "$(uname -s)" != Darwin ] || [ "$(uname -m)" != arm64 ]; then
  echo "请在 Apple 芯片 Mac 上使用原生终端构建。" >&2
  exit 1
fi

echo "==> 编译 release"
FLAGS=(-c release -Xswiftc -Osize -Xlinker -dead_strip)
swift build "${FLAGS[@]}"
BIN_DIR="$(swift build "${FLAGS[@]}" --show-bin-path)"

echo "==> 组装 $APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/HiDPIMenuBar" "$APP/Contents/MacOS/hidpi"
cp "$BIN_DIR/hidpi" "$APP/Contents/MacOS/hidpi-cli"
/usr/bin/strip -S -x "$APP/Contents/MacOS/hidpi" "$APP/Contents/MacOS/hidpi-cli"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>hidpi</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>NSHumanReadableCopyright</key><string>Copyright 2026 wloveqbest · MIT</string>
</dict>
</plist>
PLIST

echo "==> 生成图标"
ICON_STAMP="$ROOT/.build/AppIcon.inputs"
ICON_INPUTS="$(shasum -a 256 scripts/make-icon.swift scripts/build-app.sh)"
if [[ ! -s "$ROOT/.build/AppIcon.icns" || ! -s "$ICON_STAMP" || "$(cat "$ICON_STAMP")" != "$ICON_INPUTS" ]]; then
  ICONSET="$ROOT/.build/AppIcon.iconset"
  rm -rf "$ICONSET" && mkdir -p "$ICONSET"
  swift "$ROOT/scripts/make-icon.swift" "$ROOT/.build/icon-1024.png" >/dev/null
  for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$ROOT/.build/icon-1024.png" \
      --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$ROOT/.build/icon-1024.png" \
      --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$ROOT/.build/AppIcon.icns"
  printf '%s\n' "$ICON_INPUTS" > "$ICON_STAMP"
fi
cp "$ROOT/.build/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp LICENSE NOTICE.md "$APP/Contents/Resources/"

echo "==> 签名（ad-hoc）"
plutil -lint "$APP/Contents/Info.plist"
codesign --force --sign - "$APP/Contents/MacOS/hidpi-cli"
codesign --force --sign - "$APP"

echo "==> 校验"
codesign --verify --deep --strict --verbose=2 "$APP" 2>&1 | sed 's/^/    /'
actual="$("$APP/Contents/MacOS/hidpi-cli" version)"
[[ "$actual" == "$APP_NAME v$VERSION" ]] || { echo "应用与辅助程序版本不一致" >&2; exit 1; }
echo "$actual"
if [ "${1:-}" = "--app-only" ]; then exit 0; fi

echo "==> 打包 DMG"
rm -rf "$DIST/dmg" && mkdir -p "$DIST/dmg"
cp -R "$APP" "$DIST/dmg/"
ln -s /Applications "$DIST/dmg/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$DIST/dmg" -ov -format UDZO \
  "$DIST/$APP_NAME-$VERSION.dmg" >/dev/null
rm -rf "$DIST/dmg"

echo
echo "完成:"
echo "  $APP"
echo "  $DIST/$APP_NAME-$VERSION.dmg"
ls -lh "$DIST/$APP_NAME-$VERSION.dmg" | awk '{print "  DMG 大小: "$5}'
