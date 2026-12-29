import Foundation

/// Leaving ColorSync alone and explicitly restoring the factory profile are
/// separate choices. The path of a custom profile stays local to this Mac.
public enum StartupColor: Codable, Equatable, Sendable {
  case unchanged
  case system
  case file(String)
}

/// Persist only properties that survive WindowServer assigning new mode IDs.
public struct StartupDefaults: Codable, Equatable, Sendable {
  public let size: DesktopSize
  public let hiDPI: Bool
  /// nil follows the current refresh rate. A stored zero requests the
  /// actual automatic mode, if offered by this display.
  public let milliHz: Int?
  public let color: StartupColor

  public init(size: DesktopSize, hiDPI: Bool, milliHz: Int?, color: StartupColor) {
    self.size = size
    self.hiDPI = hiDPI
    self.milliHz = milliHz
    self.color = color
  }

  public static let standard = StartupDefaults(size: AirProfile.recommended, hiDPI: true,
                                                milliHz: nil, color: .unchanged)

  /// A stored mode may be outside the dimensions allowed for adding new
  /// overrides. Its rendered pixel dimensions must still fit a UInt32.
  public var isValid: Bool {
    let limit = Int(UInt32.max) / (hiDPI ? 2 : 1)
    guard (1...limit).contains(size.width), (1...limit).contains(size.height) else { return false }
    if let milliHz, !(0..<10_000_000).contains(milliHz) { return false }
    if case .file(let path) = color {
      guard path.hasPrefix("/"), !path.utf8.contains(0), !path.hasSuffix("/"),
            !path.split(separator: "/").contains("..") else { return false }
      let ext = (path as NSString).pathExtension.lowercased()
      return ext == "icc" || ext == "icm"
    }
    return true
  }

  public func target(in modes: [AirMode], current: AirMode) -> AirMode? {
    guard isValid else { return nil }
    let choices = AirProfile.choices(modes, size: size, hiDPI: hiDPI, current: current)
    guard let milliHz else { return choices.first }
    return choices.first { $0.milliHz == milliHz }
  }
}
