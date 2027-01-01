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
BUILD=222
DIST="$ROOT/dist"
OUTPUT="$DIST/$APP_NAME.app"
DMG="$APP_NAME-$VERSION.dmg"

if [[ $# -gt 1 || ( $# -eq 1 && "${1:-}" != --app-only ) ]]; then
  echo "用法  bash scripts/build-app.sh [--app-only]" >&2
  exit 64
fi

if [ "$(uname -s)" != Darwin ] || [ "$(uname -m)" != arm64 ]; then
  echo "请在 Apple 芯片 Mac 上使用原生终端构建。" >&2
  exit 1
fi

echo "==> 编译 release"
FLAGS=(-c release -Xswiftc -Osize -Xlinker -dead_strip)
swift build "${FLAGS[@]}"
BIN_DIR="$(swift build "${FLAGS[@]}" --show-bin-path)"

# Always sign and package a fresh bundle. Never copy a previous build's
# leftover resources into a release. Keep the old output until checks pass.
mkdir -p "$DIST"
STAGE="$(mktemp -d "$DIST/.hidpi-build.XXXXXXXX")"
APP="$STAGE/image/$APP_NAME.app"
cleanup() {
  if [[ -d "$STAGE/previous.app" && ! -e "$OUTPUT" && ! -L "$OUTPUT" ]]; then
    mv "$STAGE/previous.app" "$OUTPUT" || return 1
  fi
  rm -rf "$STAGE"
}
trap cleanup EXIT

echo "==> 组装 $OUTPUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN_DIR/HiDPIMenuBar" "$APP/Contents/MacOS/hidpi"
cp "$BIN_DIR/hidpi" "$APP/Contents/MacOS/hidpi-cli"
MIRROR="$APP/Contents/MacOS/HiDPIMirror"
xcrun clang -std=c11 -Os -mmacosx-version-min=12.0 -Wall -Wextra -Werror -Wl,-dead_strip \
  -DHIDPI_WALLPAPER scripts/headless/{HiDPIMirror,Wallpaper}.c \
  -framework CoreGraphics -framework CoreFoundation -framework SystemConfiguration -o "$MIRROR"
/usr/bin/strip -S -x "$APP/Contents/MacOS/hidpi" "$APP/Contents/MacOS/hidpi-cli" "$MIRROR"
codesign --force --sign - --identifier "$BUNDLE_ID.mirror" "$MIRROR"
MIRROR_SHA="$(shasum -a 256 "$MIRROR" | awk '{print $1}')"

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
  <key>HiDPIMirrorSHA256</key><string>$MIRROR_SHA</string>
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
  ICONSET="$STAGE/AppIcon.iconset"
  mkdir "$ICONSET"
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
codesign --verify --strict -R='identifier "pro.local.hidpi.air.mirror"' "$MIRROR"
[[ "$(shasum -a 256 "$MIRROR" | awk '{print $1}')" == "$MIRROR_SHA" ]]
plist="$APP/Contents/Info.plist"
[[ "$(plutil -extract CFBundleShortVersionString raw "$plist")" == "$VERSION" &&
   "$(plutil -extract CFBundleVersion raw "$plist")" == "$BUILD" ]] || {
  echo "应用版本或构建号不一致" >&2; exit 1;
}
for executable in hidpi hidpi-cli; do
  actual="$("$APP/Contents/MacOS/$executable" --version)"
  [[ "$actual" == "$APP_NAME v$VERSION" ]] || { echo "$executable 版本不一致" >&2; exit 1; }
done
echo "$APP_NAME v$VERSION (build $BUILD)"

if [[ "${1:-}" != --app-only ]]; then
  echo "==> 打包 DMG"
  ln -s /Applications "$STAGE/image/Applications"
  hdiutil create -volname "$APP_NAME" -srcfolder "$STAGE/image" -format UDZO "$STAGE/$DMG" >/dev/null
  hdiutil verify "$STAGE/$DMG" >/dev/null
  [[ ! -d "$DIST/$DMG" ]] || { echo "镜像目标是目录，已停止替换" >&2; exit 1; }
fi

if [[ -e "$OUTPUT" || -L "$OUTPUT" ]]; then
  [[ -d "$OUTPUT" && ! -L "$OUTPUT" ]] || { echo "应用输出路径异常，已停止替换" >&2; exit 1; }
  old_plist="$OUTPUT/Contents/Info.plist"
  if [[ -f "$old_plist" && "$(plutil -extract CFBundleIdentifier raw "$old_plist")" != "$BUNDLE_ID" ]]; then
    echo "输出目录中已有其他应用，已停止替换 $OUTPUT" >&2
    exit 1
  fi
  mv "$OUTPUT" "$STAGE/previous.app"
fi
mv "$APP" "$OUTPUT"
if [[ "${1:-}" == --app-only ]]; then exit 0; fi
mv -f "$STAGE/$DMG" "$DIST/$DMG"

echo
echo "完成:"
echo "  $OUTPUT"
echo "  $DIST/$DMG"
ls -lh "$DIST/$DMG" | awk '{print "  DMG 大小: "$5}'
