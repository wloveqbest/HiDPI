#!/bin/bash
# Read-only integration checks for a connected H27T22C.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
xcrun swiftc -parse-as-library Sources/HiDPIMenuBar/LaunchAtLogin.swift scripts/check-panel/Login.swift \
  -o .build/check-login
.build/check-login
flags=()
if [[ "${1:-}" == --offline ]]; then flags+=(-DHIDPI_OFFLINE); fi
xcrun clang -fobjc-arc ${flags[@]+"${flags[@]}"} -ISources/HDShim/include scripts/check-panel/ColorSync.m \
  -framework Foundation -framework CoreGraphics -framework ColorSync -o .build/check-color
nm -u .build/check-color > .build/check-color.symbols
if grep -q '_ColorSyncDeviceSetCustomProfiles' .build/check-color.symbols; then
  echo 'Unexpected reference to the real ColorSync write API.' >&2
  exit 1
fi
.build/check-color
if [[ "${1:-}" == --offline ]]; then exit 0; fi
bin="$(swift build --show-bin-path)"
if [[ -f "$bin/HiDPICore.o" ]]; then
  map="$PWD"/.build/out/Intermediates.noindex/GeneratedModuleMaps/HDShim.modulemap
  objects=("$bin/HiDPICore.o" "$bin/HDShim.o")
  modules="$bin"
else
  map="$bin/HDShim.build/module.modulemap"
  objects=("$bin"/{HiDPICore,HDShim}.build/*.o)
  modules="$bin/Modules"
fi
xcrun swiftc -parse-as-library -I "$modules" -Xcc "-fmodule-map-file=$map" \
  Sources/HiDPIMenuBar/{DisplayPanel,PanelModel,StartupEditor}.swift scripts/check-panel/Lifecycle.swift \
  "${objects[@]}" -framework IOKit -framework ColorSync -o .build/check-panel-lifecycle
.build/check-panel-lifecycle
xcrun swiftc Sources/HiDPICore/{DisplayCatalog,ScaleModel,StartupDefaults,ScaleOverride,HiDPIAvailability}.swift \
  scripts/check-panel/main.swift -o .build/check-panel
.build/check-panel
