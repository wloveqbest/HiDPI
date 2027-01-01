#!/bin/bash
# Read-only integration checks for a connected H27T22C or a CI fixture.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
xcrun swiftc -parse-as-library Sources/HiDPIMenuBar/LaunchAtLogin.swift Tests/HiDPICoreTests/TestDefaults.swift \
  scripts/check-panel/Login.swift \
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
if [[ "${1:-}" == --offline ]]; then
  # These modules are local to the test executable. Do not add them to the
  # SwiftPM search path or link against the production HDShim.
  out=.build/offline-panel
  mkdir -p "$out"
  xcrun swiftc -parse-as-library -emit-module -emit-object -module-name HDShim \
    -emit-module-path "$out/HDShim.swiftmodule" scripts/check-panel/OfflineProfiles.swift -o "$out/HDShim.o"
  xcrun swiftc -parse-as-library -whole-module-optimization -DHIDPI_OFFLINE -emit-module -emit-object -module-name HiDPICore \
    -emit-module-path "$out/HiDPICore.swiftmodule" -I "$out" \
    Tests/LinuxCoreGraphics/Mock.swift scripts/check-panel/OfflinePanel.swift \
    Sources/HiDPICore/{ColorProfile,DisplayCatalog,DisplayTiming,DisplayWindow,ScaleModel,StartupDefaults,HiDPIAvailability,HeadlessMode}.swift \
    -o "$out/HiDPICore.o"
  xcrun swiftc -parse-as-library -DHIDPI_OFFLINE -I "$out" \
    Sources/HiDPIMenuBar/{DisplayPanel,MorePage,PanelStyle,PickerMenu,DisplayDialogs,PanelModel,StartupEditor}.swift Sources/hidpi/PreviewCountdown.swift scripts/check-panel/Lifecycle.swift \
    "$out/HiDPICore.o" "$out/HDShim.o" -framework IOKit -o "$out/check-panel-lifecycle"
  nm -u "$out/check-panel-lifecycle" > "$out/symbols"
  if grep -Eq '_(CGBeginDisplayConfiguration|CGConfigureDisplayWithDisplayMode|CGCompleteDisplayConfiguration|ColorSyncDeviceSetCustomProfiles)$' "$out/symbols"; then
    echo 'Unexpected reference to display write APIs in offline panel test.' >&2
    exit 1
  fi
  "$out/check-panel-lifecycle"
  exit 0
fi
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
  Sources/HiDPIMenuBar/{DisplayPanel,MorePage,PanelStyle,PickerMenu,DisplayDialogs,PanelModel,StartupEditor}.swift Sources/hidpi/PreviewCountdown.swift scripts/check-panel/Lifecycle.swift \
  "${objects[@]}" -framework IOKit -framework ColorSync -o .build/check-panel-lifecycle
.build/check-panel-lifecycle
xcrun swiftc Sources/HiDPICore/{DisplayCatalog,ScaleModel,StartupDefaults,ScaleOverride,HiDPIAvailability}.swift \
  scripts/check-panel/main.swift -o .build/check-panel
.build/check-panel
