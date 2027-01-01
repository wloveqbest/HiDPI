import Foundation

/// “不更改颜色”会跳过颜色设置，“系统默认”会恢复出厂描述文件。自定描述文件按本机路径保存。
public enum StartupColor: Codable, Equatable, Sendable {
  case unchanged
  case system
  case file(String)
}

/// WindowServer 可能重新分配模式 ID，因此只保存能用于重新匹配档位的属性。
public struct StartupDefaults: Codable, Equatable, Sendable {
  public let size: DesktopSize
  public let hiDPI: Bool
  /// nil 表示尽量沿用当前刷新率。0 表示必须匹配系统提供的自动刷新率档位。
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

  /// 系统现有档位可以超出自定尺寸的范围，渲染后的像素宽高仍需在 UInt32 范围内。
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
    return AirProfile.matchingMode(in: modes, size: size, hiDPI: hiDPI, milliHz: milliHz, current: current)
  }
}
