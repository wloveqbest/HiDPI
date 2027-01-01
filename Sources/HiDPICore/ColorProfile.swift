import Foundation
#if os(macOS)
import HDShim
#endif

/// 只读取当前外屏、当前显示模式的 ColorSync 记录。内屏或其他信号时序可能使用不同的描述文件。
public struct DisplayColor: Equatable, Sendable {
  public struct Choice: Equatable, Sendable {
    public let name: String
    public let path: String?
    public let checked: Bool
  }

  public static let directory = "/System/Library/ColorSync/Profiles"
  static let sRGB = directory + "/sRGB Profile.icc"
  static let p3 = directory + "/Display P3.icc"
  public let factory: String?
  public let selected: String?

  public init(factory: String?, custom: String?) {
    self.factory = factory
    selected = custom == factory ? nil : custom
  }

  public func target(_ path: String?) -> String? { path == factory ? nil : path }

  public enum Update: Equatable, Sendable {
    case unchanged, stale, missingFactory, apply(String?)
  }

  // ColorSync 可能稍后才返回出厂路径。一旦路径已知，写入期间必须保持一致。
  private func matchesFactory(from previous: DisplayColor) -> Bool {
    previous.factory == nil || previous.factory == factory
  }

  public func update(to path: String?, expecting snapshot: DisplayColor? = nil, afterPreview: Bool = false) -> Update {
    let desired = target(path)
    guard desired != selected else { return .unchanged }
    if let snapshot {
      // 预览改变信号时序后，只有新旧出厂路径均已知且不同时，才可按新的颜色记录处理。
      let differentRecord = afterPreview && factory != nil && snapshot.factory != nil && factory != snapshot.factory
      // 若稍后读到的出厂路径恰好等于原选项，实际颜色仍是系统默认。
      if !differentRecord && (!matchesFactory(from: snapshot) || target(snapshot.selected) != selected) {
        return .stale
      }
    }
    guard desired != nil || factory != nil else { return .missingFactory }
    return .apply(desired)
  }

  public func confirms(_ target: String?, from before: DisplayColor) -> Bool {
    guard matchesFactory(from: before), target != nil || before.factory != nil else { return false }
    return selected == self.target(target)
  }

  public var displayName: String {
    guard let selected else { return "系统默认" }
    switch selected {
    case Self.sRGB: return "sRGB"
    case Self.p3: return "Display P3"
    default:
      let file = URL(fileURLWithPath: selected)
      let ext = file.pathExtension.lowercased()
      var name = (ext == "icc" || ext == "icm") ? file.deletingPathExtension().lastPathComponent : file.lastPathComponent
      // macOS 可能在显示器名后追加 UUID，展示时省略该后缀。
      if name.count > 37, name.suffix(37).first == "-", UUID(uuidString: String(name.suffix(36))) != nil {
        name.removeLast(37)
      }
      name = name.components(separatedBy: .controlCharacters).joined(separator: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return name.isEmpty || UUID(uuidString: name) != nil ? "未命名描述文件" : String(name.prefix(36))
    }
  }

  /// 自定描述文件可能与内置文件同名，甚至叫“系统默认.icc”。按完整路径识别内置文件。
  public var profileLabel: String {
    guard let selected, selected != Self.sRGB, selected != Self.p3 else { return displayName }
    return "自定 · " + displayName
  }

  public func choices(screenName: String, available: (String) -> Bool) -> [Choice] {
    var rows = [Choice(name: "系统默认（\(screenName)）", path: nil, checked: selected == nil)]
    for (name, path) in [("sRGB", Self.sRGB), ("Display P3", Self.p3)] where path != factory {
      guard path == selected || available(path) else { continue }
      rows.append(Choice(name: name, path: path, checked: selected == path))
    }
    // 当前选中的自定文件即使位于其他目录或与内置文件同名，也要单独展示。
    if let selected, !rows.contains(where: { $0.checked }) {
      rows.append(Choice(name: profileLabel, path: selected, checked: true))
    }
    return rows
  }
}

#if os(macOS)
public enum ColorProfileCatalog {
  public static func available(_ path: String) -> Bool {
    !path.utf8.contains(0) && hd_display_profile_available(path) != 0
  }

  /// 完整校验用户选择的文件。构建选项列表时只检查文件头。
  public static func verified(_ path: String) -> Bool {
    guard !path.utf8.contains(0), ["icc", "icm"].contains((path as NSString).pathExtension.lowercased())
      else { return false }
    return hd_display_profile_verified(path) != 0
  }

  public static func verifiedAsync(_ path: String) async -> Bool {
    await Task.detached(priority: .userInitiated) { verified(path) }.value
  }

  /// 返回 nil 表示无法读取颜色设置，此时不能推断为系统默认。
  public static func current(displayID: UInt32) -> DisplayColor? {
    var factory: UnsafeMutablePointer<CChar>?
    var custom: UnsafeMutablePointer<CChar>?
    guard hd_read_color_profile(displayID, &factory, &custom) == 0 else { return nil }
    defer { free(factory); free(custom) }
    return DisplayColor(factory: factory.map { String(cString: $0) }, custom: custom.map { String(cString: $0) })
  }

  /// 文件可能位于外部存储设备。后台校验完成后，写入前再次核对主屏、档位和颜色。
  public static func apply(screen: DisplayIdentity, mode: AirMode, before: DisplayColor,
                           path: String?) async -> Int32 {
    if path?.utf8.contains(0) == true { return -5 }
    return await Task.detached(priority: .userInitiated) {
      hd_apply_color_profile(screen.id, path) {
        guard current(displayID: screen.id) == before, screen.isMainExternal,
              DisplayCatalog.read(screen.id) == mode else { return 0 }
        return 1
      }
    }.value
  }
}
#endif
