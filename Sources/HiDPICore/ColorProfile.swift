import Foundation
#if os(macOS)
import HDShim
#endif

/// Only the active ColorSync mode matters. The internal LCD and the other HDMI
/// timings can have their own profiles and must not appear as choices here.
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

  // ColorSync can publish the custom selection before its factory profile.
  // Once a factory path is known it must remain stable through the write.
  private func matchesFactory(from previous: DisplayColor) -> Bool {
    previous.factory == nil || previous.factory == factory
  }

  public func update(to path: String?, expecting snapshot: DisplayColor? = nil, afterPreview: Bool = false) -> Update {
    let desired = target(path)
    guard desired != selected else { return .unchanged }
    if let snapshot {
      // A different timing may have its own ColorSync record. Only a
      // confirmed change of factory profile allows a fresh selection.
      let differentRecord = afterPreview && factory != nil && snapshot.factory != nil && factory != snapshot.factory
      // A newly published factory path can turn an explicit selection into
      // the equivalent system default without changing the effective color.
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
      // macOS generates filenames like <monitor>-<UUID>.icc.
      if name.count > 37, name.suffix(37).first == "-", UUID(uuidString: String(name.suffix(36))) != nil {
        name.removeLast(37)
      }
      name = name.components(separatedBy: .controlCharacters).joined(separator: " ")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return name.isEmpty || UUID(uuidString: name) != nil ? "自定义" : String(name.prefix(36))
    }
  }

  /// A user calibration can have the same filename as a built-in profile,
  /// or even be named “系统默认.icc”. Identify built-ins by full path.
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
    // An explicitly selected calibration is still visible even if it lives outside
    // the standard directories or shares its filename with a built-in profile.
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

  /// Read-only check for a file the user picked. Menu building uses the cheaper header probe.
  public static func verified(_ path: String) -> Bool {
    guard !path.utf8.contains(0), ["icc", "icm"].contains((path as NSString).pathExtension.lowercased())
      else { return false }
    return hd_display_profile_verified(path) != 0
  }

  /// nil indicates an unavailable device query, never an inferred factory profile.
  public static func current(displayID: UInt32) -> DisplayColor? {
    var factory: UnsafeMutablePointer<CChar>?
    var custom: UnsafeMutablePointer<CChar>?
    guard hd_read_color_profile(displayID, &factory, &custom) == 0 else { return nil }
    defer { free(factory); free(custom) }
    return DisplayColor(factory: factory.map { String(cString: $0) }, custom: custom.map { String(cString: $0) })
  }

  public static func apply(displayID: UInt32, path: String?) -> Int32 {
    if let path {
      guard !path.utf8.contains(0) else { return -5 }
      return hd_apply_color_profile(displayID, path)
    }
    return hd_apply_color_profile(displayID, nil)
  }
}
#endif
