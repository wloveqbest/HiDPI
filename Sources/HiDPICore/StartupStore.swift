import Foundation

/// 旧请求没有序列号（nil），只能取消。系统明确返回 0 时，只能与同型号且序列号为 0 的屏幕匹配。
public struct PendingActivation: Codable, Equatable, Sendable {
  public let size: DesktopSize
  public let serial: UInt32?
  // 2.2.1 之前没有此字段。启动预览前先记录需手动重试，避免异常退出后反复自动预览。
  private var manualRetry: Bool?
  public var needsRetry: Bool { manualRetry == true }
  public var canAutoPreview: Bool { serial != nil && !needsRetry }

  public func paused() -> Self {
    var copy = self
    copy.manualRetry = true
    return copy
  }

  public enum Decision: Equatable {
    case wait, active(restoreColor: Bool), preview(AirMode, restoreColor: Bool)
  }

  /// 待预览的档位优先于默认档位。登录时的颜色设置单独处理，避免随后重复应用。
  public func decision(serial: UInt32, current: AirMode, target: AirMode?,
                       loginPending: Bool, manual: Bool = false) -> Decision {
    guard manual || canAutoPreview, let target, matches(target, serial: serial) else { return .wait }
    return target.sameRendering(as: current) ? .active(restoreColor: loginPending)
      : .preview(target, restoreColor: loginPending)
  }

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

  /// 用户可能先手动切换。只有在匹配的屏幕上选择相同尺寸的 2× 档位才算处理了这次请求。
  public func matches(_ mode: AirMode, serial: UInt32) -> Bool {
    matches(serial: serial) && mode.hiDPI && mode.size == size
  }

  /// 显示器变化后首次查询未命中时，最多再试四次。此计数与登录设置分开，仅在内存中保存。
  public struct RetryWindow {
    private var remaining = 4
    public init() {}

    public mutating func retryAfterMiss(_ request: PendingActivation?, serial: UInt32) -> Bool {
      guard remaining > 0, let request, request.canAutoPreview, request.matches(serial: serial) else { return false }
      remaining -= 1
      return true
    }
  }
}

/// 启动助手前暂停自动预览。处理完成时，只有保存的请求仍与本次一致才清除。
public struct PendingStore {
  private let defaults: UserDefaults
  private let key = "awaitingHiDPI.H27T22C"
  public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  public var request: PendingActivation? {
    get { PendingActivation.read(defaults.data(forKey: key)) }
    nonmutating set {
      guard let newValue else { defaults.removeObject(forKey: key); return }
      if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: key) }
    }
  }

  public func begin(_ mode: AirMode, serial: UInt32) -> PendingActivation? {
    guard let old = request, old.matches(mode, serial: serial) else { return nil }
    let item = old.paused()
    request = item
    return item
  }

  public func finish(_ item: PendingActivation?) {
    if let item, item == request { request = nil }
  }
}

/// 当前用户的默认设置按型号和序列号保存。序列号为 0 时，同型号中未提供序列号的屏幕共用设置。
public struct StartupStore {
  private let defaults: UserDefaults
  private let key: String

  public init(serial: UInt32, defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let model = "startupDefaults.4d67.2753"
    key = serial == 0 ? model : "\(model).\(serial)"
  }

  /// 损坏的记录也算已保存，防止首次设置流程覆盖原数据。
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
    // 分辨率和刷新率写入同一条记录，避免读取到两次设置的组合。
    let previous = defaults.object(forKey: key)
    defaults.set(data, forKey: key)
    guard (defaults.object(forKey: key) as? Data) == data, (try? load()) == settings else {
      if let previous { defaults.set(previous, forKey: key) }
      else { defaults.removeObject(forKey: key) }
      throw DisplayFailure("无法确认默认设置已保存，请重试。")
    }
  }
}
