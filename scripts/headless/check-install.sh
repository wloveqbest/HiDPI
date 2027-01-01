#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
app=dist/HiDPI.app
[[ -x "$app/Contents/MacOS/HiDPIMirror" && "$(id -u)" != 0 ]] || exit 1
xcrun swiftc -parse-as-library -DHIDPI_INSTALL_TEST \
  Sources/HiDPICore/{HeadlessMode,MirrorInstaller,ScaleOverride}.swift scripts/headless/InstallTests.swift \
  -o .build/check-mirror-install
.build/check-mirror-install "$app"
"$app/Contents/MacOS/HiDPIMirror" --inspect
