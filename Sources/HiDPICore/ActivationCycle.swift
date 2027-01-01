import Foundation

/// 每次重连只请求停用一次。只要已调用驱动，即使停用报错也会尝试重新启用原屏。
/// 每次启用前都重新核对身份，发现换屏或重试后仍无法确认时立即停止。
public enum ActivationCycle {
  /// 新档位可能在写入后自行出现。仅在启动失败或退出码为 3（尚未调用驱动）时重新查询。
  /// 返回 nil 表示跳过重连，调用方仍需只读确认档位稳定，无权恢复原显示模式。
  @MainActor public static func startIfNeeded(
    available: () throws -> Bool,
    launch: () async throws -> HelperRunner.Result
  ) async throws -> HelperRunner.Result? {
    if try available() { return nil }
    let result: HelperRunner.Result
    do {
      result = try await launch()
    } catch {
      if try available() { return nil }
      throw error
    }
    if result.exitCode == 3, try available() { return nil }
    return result
  }

  public enum Identity: Equatable { case original, changed, unavailable }

  public enum Outcome: Equatable {
    case completed, rejected, preflightExpired, panelChanged, identityUnavailable
    case failedToDisable(Int32), failedToEnable(Int32)

    public var attempted: Bool { self != .rejected && self != .preflightExpired }
  }

  public static func run(preflightStart: TimeInterval = ProcessInfo.processInfo.systemUptime,
                         now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                         ready: () -> Bool, armRecovery: () -> Void = {},
                         identity: () -> Identity,
                         configure: (Bool) -> Int32, wait: (TimeInterval) -> Void) -> Outcome {
    guard ready() else { return .rejected }
    let elapsed = now() - preflightStart
    guard (0...DisplayTiming.reconnectStartLimit).contains(elapsed) else { return .preflightExpired }
    // 在请求停用前预留完整的恢复时间。
    armRecovery()
    let disable = configure(false)
    // HDShim 返回负值表示尚未调用驱动。此时请求启用可能误改刚切换的显示器。
    guard disable >= 0 else { return .rejected }
    if disable == 0 { wait(1.2) }
    var last: Int32 = -1
    var readsRemaining = 3
    for attempt in 0..<3 {
      if attempt > 0 { wait(0.45) }
      var state = identity()
      while state == .unavailable && readsRemaining > 0 {
        readsRemaining -= 1
        wait(0.15)
        state = identity()
      }
      guard state == .original else { return state == .changed ? .panelChanged : .identityUnavailable }
      last = configure(true)
      if last == 0 {
        return disable == 0 ? .completed : .failedToDisable(disable)
      }
    }
    return .failedToEnable(last)
  }
}

#if os(macOS)
import CoreGraphics
import HDShim

public struct ActivationRequest: Codable {
  public let screen: DisplayIdentity
  public let original: AirMode
  public let size: DesktopSize

  public init(_ catalog: DisplayCatalog, size: DesktopSize) {
    screen = catalog.screen
    original = catalog.current
    self.size = size
  }

  /// 先限制在线屏幕数量，随后由 currentPanel 核对唯一外屏是否为主屏，第二块屏幕是否为镜像内屏。
  private static func online() -> [CGDirectDisplayID]? {
    var ids = [CGDirectDisplayID](repeating: 0, count: 3)
    var n: UInt32 = 0
    guard CGGetOnlineDisplayList(3, &ids, &n) == .success, (1...2).contains(n) else { return nil }
    return Array(ids.prefix(Int(n)))
  }

  public func currentPanel() -> DisplayCatalog? {
    guard screen.isTarget, screen.rotation == 0, let ids = Self.online(),
          let id = ids.first(where: { CGDisplayIsBuiltin($0) == 0 }) else { return nil }
    let fresh = DisplayIdentity(id)
    guard fresh.rotation == 0, fresh.isMainExternal,
          screen.samePanel(as: fresh), screen.mirrorsBuiltin == fresh.mirrorsBuiltin,
          (ids.count == 1 || fresh.mirrorsBuiltin) else { return nil }
    return DisplayCatalog(fresh)
  }

  public func checkEligibility(requireInstalled: Bool) throws {
    guard hd_activation_available() == 1 else { throw DisplayFailure("当前系统没有提供软件重连接口。") }
    guard AirProfile.canRequest(size), let live = currentPanel(), live.screen == screen,
          live.current == original, live.contains(original) else {
      throw DisplayFailure("请确认只外接了 H27T22C，并将它设为主屏。屏幕旋转应为 0°，当前档位需保持不变。")
    }
    guard live.choices(size).isEmpty else { throw DisplayFailure("此分辨率已有可用档位，无需重连。") }
    let store = try screen.overrideStore()
    let plan = try store.plan(sizes: [(size.width, size.height)])
    if requireInstalled && !plan.added.isEmpty {
      throw DisplayFailure("此分辨率尚未写入显示配置，已停止重连。")
    }
  }

  /// 停用后的原 ID 可能读不到 EDID。先排除内屏占用和其他外屏，再核对仍在线的原屏。
  public func originalIDStatus() -> ActivationCycle.Identity {
    guard screen.isTarget, screen.id != 0, CGDisplayIsBuiltin(screen.id) == 0 else { return .changed }
    var ids = [CGDirectDisplayID](repeating: 0, count: 3)
    var n: UInt32 = 0
    guard CGGetOnlineDisplayList(3, &ids, &n) == .success else { return .unavailable }
    let online = ids.prefix(Int(n))
    guard online.allSatisfy({ $0 == screen.id || CGDisplayIsBuiltin($0) != 0 }) else {
      return .changed
    }
    let present = CGDisplayIsOnline(screen.id) != 0
    guard online.contains(screen.id) == present else { return .unavailable }
    if !present { return .original } // 原 ID 已离线且未发现替代外屏，允许尝试重新启用。
    let actual = DisplayIdentity(screen.id)
    guard actual.vendor != 0, actual.product != 0, screen.serial == 0 || actual.serial != 0 else {
      return .unavailable
    }
    return screen.samePanel(as: actual) ? .original : .changed
  }
}
#endif
