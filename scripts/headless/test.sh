#!/bin/bash
# No Mac hardware or graphics frameworks are linked into the test executable.
set -euo pipefail
cd "$(dirname "$0")"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/hidpi-mirror.XXXXXXXX")"
trap 'rm -f "$tmp/check" "$tmp/check.exe" "$tmp/session" "$tmp/wallpaper"; rmdir "$tmp"' EXIT
"${CC:-cc}" -std=c11 -Os -Wall -Wextra -Werror -UNDEBUG MirrorTests.c -o "$tmp/check"
"$tmp/check"
if [[ $(uname -s) == Darwin ]]; then
  xcrun clang -fobjc-arc -Wall -Wextra -Werror -UNDEBUG SessionTests.m \
    -framework Foundation -framework CoreGraphics -framework SystemConfiguration -o "$tmp/session"
  "$tmp/session"
  xcrun clang -std=c11 -Os -Wall -Wextra -Werror -UNDEBUG WallpaperTests.c -o "$tmp/wallpaper"
  "$tmp/wallpaper"
fi
