import Foundation

/// 面板给助手的总时限要覆盖各阶段和进程启动、退出的开销。
/// 助手仅在切换阶段时重设 SIGALRM，避免每次重试都延长时限。
public enum DisplayTiming {
  public static let preflight: UInt32 = 8
  public static let reconnectStartLimit: TimeInterval = 3
  public static let reconnect: UInt32 = 8
  public static let modeSwitch: UInt32 = 8
  public static let confirmationSeconds = 15
  public static let confirmationAndCommit = UInt32(confirmationSeconds) + 3

  private static let launchAndExit: TimeInterval = 4
  public static let inspectionTimeout = TimeInterval(preflight) + launchAndExit
  public static let reconnectTimeout = reconnectStartLimit + TimeInterval(reconnect) + launchAndExit
  public static let previewTimeout = TimeInterval(preflight + modeSwitch + confirmationAndCommit) + launchAndExit

  /// 确认窗口首次获得键盘焦点时开始计时。按实际经过的时间计算剩余秒数，避免界面卡顿延长预览。
  public struct Confirmation: Sendable {
    private var started: TimeInterval?
    public init() {}

    public mutating func begin(at now: TimeInterval) -> Bool {
      guard started == nil else { return false }
      started = now
      return true
    }

    public func remaining(at now: TimeInterval) -> Int {
      guard let started else { return 0 }
      let elapsed = now - started
      guard elapsed >= 0, elapsed < TimeInterval(DisplayTiming.confirmationSeconds) else { return 0 }
      return DisplayTiming.confirmationSeconds - Int(elapsed)
    }
  }
}
