/// 校验相邻两次查询得到的档位。调用方负责确认显示器身份，控制查询间隔和截止时间。
public struct ActivationCheck: Sendable {
  public enum Result: Equatable, Sendable {
    case waiting
    /// 目标档位已稳定可用，是否已切换仍需核对当前档位。
    case ready(AirMode)
    case unavailable
    case originalUnavailable
  }

  public let original: AirMode
  public let requested: DesktopSize?

  private struct Sample: Sendable {
    let current: AirMode
    let original: AirMode
    let target: AirMode?
  }
  private var previous: Sample?

  /// 恢复原档位时传 nil，新增 HiDPI 时传入目标逻辑尺寸。
  public init(original: AirMode, requested: DesktopSize?) {
    self.original = original
    self.requested = requested
  }

  /// 重连后模式 ID 可能改变。逻辑尺寸、渲染像素和刷新率都必须与原档位一致。
  public func matchesOriginal(_ mode: AirMode) -> Bool {
    mode.sameRendering(as: original)
  }

  public func originalMode(in modes: [AirMode]) -> AirMode? {
    modes.first(where: { $0 == original }) ?? modes.first(where: matchesOriginal)
  }

  /// 上次读数必须包含可用的当前档位和原档位。
  fileprivate var lastWasOriginal: Bool {
    guard let previous else { return false }
    return matchesOriginal(previous.current)
  }

  /// 屏幕暂时离线时传入空列表和 nil，清除上次读数。截止时仍允许完成第二次核验。
  public mutating func observe(_ modes: [AirMode], current: AirMode?,
                               timedOut: Bool = false) -> Result {
    guard let current, modes.contains(current), let fallback = originalMode(in: modes) else {
      previous = nil
      return timedOut ? .originalUnavailable : .waiting
    }

    let target: AirMode?
    if let requested {
      target = AirProfile.matchingMode(in: modes, size: requested, hiDPI: true, current: original)
    } else {
      target = fallback
    }

    let prior = previous
    previous = Sample(current: current, original: fallback, target: target)
    guard let prior, prior.current == current, prior.original == fallback else {
      return timedOut ? .originalUnavailable : .waiting
    }
    guard let target, prior.target == target else {
      return timedOut ? .unavailable : .waiting
    }
    return .ready(target)
  }
}

/// 软件重连可能重置会话档位。若仅写入配置、未尝试重连，后续只读核验，保留其他应用的更改。
public struct ActivationRecovery: Sendable {
  public enum Step: Equatable, Sendable {
    case waiting, changedExternally, originalUnavailable, targetUnavailable
    case restore(AirMode), ready(AirMode)
  }

  private enum Policy: Sendable { case readOnly, mayRestore, verifying, settled }
  private var policy: Policy
  private var check: ActivationCheck
  private let requested: DesktopSize?
  private var deadline: Double
  private var lastDisplayID: UInt32?
  private var lastObservation: Double
  // 正常查询间隔为 350 毫秒，允许系统枚举延迟一个周期。
  private static let maximumGap = 0.70

  public init(original: AirMode, requested: DesktopSize?, attemptedReconnect: Bool, now: Double) {
    policy = attemptedReconnect ? .mayRestore : .readOnly
    check = ActivationCheck(original: original, requested: requested)
    self.requested = requested
    deadline = now + 9
    lastObservation = now
  }

  /// now 使用单调时钟，单位为秒。最多请求恢复一次，写入后的核验须重新采样。
  public mutating func observe(_ modes: [AirMode], current: AirMode?, now: Double,
                               displayID: UInt32? = nil) -> Step {
    guard now.isFinite, deadline.isFinite, now >= lastObservation else { return .originalUnavailable }
    let consecutive = now > lastObservation && now <= lastObservation + Self.maximumGap
    lastObservation = now
    let expired = now >= deadline
    let changed = current.map { !check.matchesOriginal($0) } ?? false
    if policy == .readOnly && current == nil { return .changedExternally }
    if changed && (policy == .readOnly || policy == .settled) { return .changedExternally }

    // 当前画面已改变时，先等待原档位稳定可用，避免为尚未出现的新档位延误恢复。
    let goal = changed ? nil : requested
    // 同一外屏重连后可能换了显示器 ID，却沿用旧模式 ID。不同显示器 ID 的读数不能合并。
    if check.requested != goal || lastDisplayID != displayID {
      check = ActivationCheck(original: check.original, requested: goal)
    }
    lastDisplayID = displayID
    let wasOriginal = check.lastWasOriginal
    let result = check.observe(modes, current: current, timedOut: expired)
    // 两次读到原画面就停止自动恢复，即使间隔过长或模式 ID 变化使预览暂时无法开始。
    if policy != .readOnly && wasOriginal && check.lastWasOriginal { policy = .settled }
    switch result {
    case .waiting: return .waiting
    case .originalUnavailable: return .originalUnavailable
    case .unavailable: return .targetUnavailable
    case .ready(let mode):
      // 超时后只允许诊断，不能写入或预览。间隔过长时以本次读数作为下一轮的第一次采样。
      guard consecutive, now <= deadline else { return expired ? .originalUnavailable : .waiting }
      guard changed else { return .ready(mode) }
      guard policy == .mayRestore else { return expired ? .originalUnavailable : .waiting }
      policy = .verifying
      check = ActivationCheck(original: check.original, requested: requested)
      // 即使临近截止时间才恢复，也给 WindowServer 留出至少六个查询周期来更新档位。
      deadline = max(deadline, now + 2.1)
      return .restore(mode)
    }
  }
}
