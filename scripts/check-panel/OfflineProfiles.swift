// Standalone HDShim module used only by the offline AppKit executable.
import Darwin

public func hd_display_profile_available(_ path: String) -> Int32 {
  let directory = "/System/Library/ColorSync/Profiles/"
  return path == directory + "Display P3.icc" || path == directory + "sRGB Profile.icc" ? 1 : 0
}

public func hd_display_profile_verified(_ path: String) -> Int32 {
  hd_display_profile_available(path)
}

public func hd_read_color_profile(_ id: UInt32, _ factory: inout UnsafeMutablePointer<CChar>?,
                                  _ custom: inout UnsafeMutablePointer<CChar>?) -> Int32 {
  guard id == 2 else { return -1 }
  factory = strdup("/fixture/H27T22C.icc")
  custom = nil
  return 0
}

public func hd_apply_color_profile(_ id: UInt32, _ path: String?, _ ready: () -> Int32) -> Int32 {
  fatalError("Unexpected ColorSync write from the offline panel")
}
