import Foundation

/// 启动时只应用一次默认设置。等待预览独立于这次应用，目标外屏重连后仍可继续。
/// 这里只选择下一步，实际切换和颜色写入由调用方执行。
@MainActor public final class StartupSession {
  public enum Step: Equatable {
    case idle, retry, matched
    case restore(AirMode, StartupColor, unavailable: Bool)
    case preview(AirMode, restoreColor: Bool)
  }

  private var login = StartupMode()
  private var retries = PendingActivation.RetryWindow()
  private var pendingRouteMisses = 0
  public let store: PendingStore

  public init(defaults: UserDefaults = .standard) {
    store = PendingStore(defaults: defaults)
  }

  public var pending: PendingActivation? {
    get { store.request }
    set {
      resetRetries()
      store.request = newValue
    }
  }

  public var isFinished: Bool { login.isFinished }
  public func finish() { login.finish() }
  public func resetRetries() {
    retries = .init()
    pendingRouteMisses = 0
  }

  /// 重连时内屏可能暂时是主屏。启动检查和等待预览共用一次检测，
  /// 后者每次重连最多再查四次。此时只等外屏出现，不能据此决定切换。
  public func retryWhileAwaitingTarget() -> Bool {
    let retryLogin = login.retryWhileAwaitingTarget()
    guard pending?.canAutoPreview == true, pendingRouteMisses < 4 else { return retryLogin }
    pendingRouteMisses += 1
    return true
  }
  public func unavailable() -> StartupMode.Action { login.unavailable() }
  public func canDetect(panelOpen: Bool, busy: Bool) -> Bool {
    login.canDetect(hasPending: pending?.canAutoPreview == true, panelOpen: panelOpen, busy: busy)
  }

  public func retryAfterMiss(serial: UInt32) -> Bool {
    retries.retryAfterMiss(pending, serial: serial) && isFinished
  }

  /// 手动重试只处理匹配的等待项。自动检测时若该档位尚未出现，仍可应用启动设置。
  public func plan(serial: UInt32, modes: [AirMode], current: AirMode, manual: Bool = false,
                   preferences: () throws -> StartupDefaults) throws -> Step {
    if let item = pending, modes.contains(current) {
      let target = AirProfile.choices(modes, size: item.size, hiDPI: true, current: current).first
      switch item.decision(serial: serial, current: current, target: target,
                           loginPending: !isFinished && !manual, manual: manual) {
      case .wait: break
      case .active(let restoreColor):
        pending = nil
        finish()
        if restoreColor { return .restore(current, try preferences().color, unavailable: false) }
        return .matched
      case .preview(let target, let restoreColor):
        finish()
        return .preview(target, restoreColor: restoreColor)
      }
    }
    guard !manual, !isFinished else { return .idle }
    let saved = try preferences()
    switch login.observe(modes, current: current, defaults: saved) {
    case .retry: return .retry
    case .done:
      return .restore(current, saved.color, unavailable: saved.target(in: modes, current: current) == nil)
    case .apply(let mode): return .restore(mode, saved.color, unavailable: false)
    }
  }
}
