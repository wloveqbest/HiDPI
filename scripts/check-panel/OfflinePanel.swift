// Part of the offline HiDPICore module. No production override or preference
// writer is linked into this test executable.
import IOKit.graphics

public struct ScaleOverride {
  public let path = "/fixture/Overrides"
  public let hasBackup = false
  public init(vendor: UInt32, product: UInt32) throws {
    precondition(AirProfile.isH27(vendor: vendor, product: product))
  }
}

public struct StartupStore {
  public init(serial: UInt32) { precondition(serial == MockScreen.s.serial) }
  public func load() throws -> StartupDefaults { .standard }
}

extension CGDisplayMode {
  // The two 1280×720 entries deliberately disagree at 75 Hz and 60 Hz.
  var ioFlags: UInt32 { ioDisplayModeID == 45 ? UInt32(kDisplayModeNativeFlag) : 0 }
}

public enum OfflinePanel {
  public static func configure() -> DisplayIdentity {
    let screen = MockScreen()
    MockScreen.s = screen
    let current = CGDisplayMode(40, 1920, 1080, 2, 75)
    screen.current = current
    screen.session = current
    screen.expanded += [
      current, CGDisplayMode(41, 1920, 1080, 2, 59.94), CGDisplayMode(42, 1920, 1080, 2, 60),
      CGDisplayMode(43, 1920, 1080, 2, 0), CGDisplayMode(44, 1920, 1080, 1, 75),
      CGDisplayMode(45, 1280, 720, 2, 75), CGDisplayMode(46, 1600, 900, 2, 75),
      CGDisplayMode(47, 2560, 1440, 2, 75), CGDisplayMode(48, 1280, 720, 2, 60)
    ]
    return DisplayIdentity(screen.mainID)
  }
}
