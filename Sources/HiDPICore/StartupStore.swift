import Foundation

/// Only a matching H27T22C can consume a deferred request. A legacy record
/// carries no serial; it remains visible for cancellation but cannot switch.
public struct PendingActivation: Codable, Equatable, Sendable {
  public let size: DesktopSize
  public let serial: UInt32?

  public init(size: DesktopSize, serial: UInt32?) {
    self.size = size
    self.serial = serial
  }

  public static func read(_ data: Data?) -> Self? {
    guard let data else { return nil }
    let decoder = JSONDecoder()
    if let item = try? decoder.decode(Self.self, from: data), AirProfile.canRequest(item.size) { return item }
    guard let old = try? decoder.decode(DesktopSize.self, from: data), AirProfile.canRequest(old) else { return nil }
    return Self(size: old, serial: nil)
  }

  public func matches(serial: UInt32) -> Bool {
    self.serial == serial && AirProfile.canRequest(size)
  }
}

/// H27T22C preferences are local to this user and independent of display IDs.
public struct StartupStore {
  private let defaults: UserDefaults
  private let key: String

  public init(serial: UInt32, defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let model = "startupDefaults.4d67.2753"
    key = serial == 0 ? model : "\(model).\(serial)"
  }

  /// Corrupt records still count as present so first-run setup cannot overwrite them.
  public var hasSaved: Bool { defaults.object(forKey: key) != nil }

  public func load() throws -> StartupDefaults {
    guard let raw = defaults.object(forKey: key) else { return .standard }
    guard let data = raw as? Data,
          let settings = try? JSONDecoder().decode(StartupDefaults.self, from: data),
          settings.isValid else {
      throw DisplayFailure("默认设置无法读取，请重新设置并保存。")
    }
    return settings
  }

  public func save(_ settings: StartupDefaults) throws {
    guard settings.isValid, let data = try? JSONEncoder().encode(settings) else {
      throw DisplayFailure("默认设置无效，请检查分辨率、刷新率和颜色描述文件。")
    }
    // Store one record so a rate can never be read with a different resolution.
    let previous = defaults.object(forKey: key)
    defaults.set(data, forKey: key)
    guard (defaults.object(forKey: key) as? Data) == data, (try? load()) == settings else {
      if let previous { defaults.set(previous, forKey: key) }
      else { defaults.removeObject(forKey: key) }
      throw DisplayFailure("无法确认默认设置已保存，请重试。")
    }
  }
}
