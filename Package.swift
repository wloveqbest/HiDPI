// swift-tools-version:5.9
import PackageDescription

#if os(Linux)
// The CoreGraphics fixture is for unit tests only. Never link it into the macOS app.
let package = Package(name: "HiDPITests", targets: [
  .target(name: "CoreGraphics", path: "Tests/LinuxCoreGraphics"),
  .target(name: "HiDPICore", dependencies: ["CoreGraphics"], path: "Sources/HiDPICore"),
  .testTarget(name: "HiDPICoreTests", dependencies: ["HiDPICore", "CoreGraphics"]),
  .testTarget(name: "SimulatedDisplayTests", dependencies: ["HiDPICore", "CoreGraphics"])
])
#else
let package = Package(
  name: "hidpi",
  platforms: [.macOS(.v12)],
  targets: [
    .target(
      name: "HDShim",
      path: "Sources/HDShim",
      publicHeadersPath: "include",
      linkerSettings: [
        .linkedFramework("Foundation"),
        .linkedFramework("CoreGraphics"),
        .linkedFramework("ColorSync"),
        .linkedFramework("IOKit"),
      ]
    ),
    .target(
      name: "HiDPICore",
      dependencies: ["HDShim"],
      path: "Sources/HiDPICore"
    ),
    .executableTarget(
      name: "hidpi",
      dependencies: ["HDShim", "HiDPICore"],
      path: "Sources/hidpi"
    ),
    .executableTarget(
      name: "HiDPIMenuBar",
      dependencies: ["HDShim", "HiDPICore"],
      path: "Sources/HiDPIMenuBar"
    ),
    .testTarget(name: "HiDPICoreTests", dependencies: ["HiDPICore"]),
  ]
)
#endif
