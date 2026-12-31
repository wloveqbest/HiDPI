import Foundation

/// A one-shot cycle. After trying to disable, always make a bounded attempt to
/// enable the same panel, even if the driver returned an error or the UI died.
public enum ActivationCycle {
  /// A mode can appear after installation but before either preflight. A
  /// launch error or exit 3 means the driver was never called. Only in
  /// those cases may a fresh read replace the failed launch. A nil return
  /// still requires read-only stabilization, never a session restore.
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

  public enum Outcome: Equatable {
    case completed, rejected, panelChanged, failedToDisable(Int32), failedToEnable(Int32)
  }

  public static func run(ready: () -> Bool, safeToEnable: () -> Bool,
                         configure: (Bool) -> Int32, wait: (TimeInterval) -> Void) -> Outcome {
    guard ready() else { return .rejected }
    let disable = configure(false)
    // HDShim reserves negative results for rejection before calling the
    // driver. An enable in this case could change a newly selected display.
    guard disable >= 0 else { return .rejected }
    if disable == 0 { wait(1.2) }
    var last: Int32 = -1
    for attempt in 0..<3 {
      if attempt > 0 { wait(0.45) }
      guard safeToEnable() else { return .panelChanged }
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

  /// Only permit a single external main display and, optionally, its built-in
  /// mirror sink. A second screen reported by CoreGraphics isn't a backup here.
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
      throw DisplayFailure("请确认 H27T22C 是唯一横向外接主屏，且当前档位未变。")
    }
    guard live.choices(size).isEmpty else { throw DisplayFailure("该档位现已可用，请直接从分辨率菜单选择。") }
    let store = try screen.overrideStore()
    let plan = try store.plan(sizes: [(size.width, size.height)])
    if requireInstalled && !plan.added.isEmpty {
      throw DisplayFailure("待激活的尺寸尚未写入，已停止操作。")
    }
  }

  /// An offline ID may no longer report EDID. Reject an online replacement,
  /// any new external panel, or an ID now used by the internal screen.
  public func canEnableOriginalID() -> Bool {
    guard screen.isTarget, screen.id != 0, CGDisplayIsBuiltin(screen.id) == 0 else { return false }
    var ids = [CGDirectDisplayID](repeating: 0, count: 3)
    var n: UInt32 = 0
    guard CGGetOnlineDisplayList(3, &ids, &n) == .success else { return false }
    guard ids.prefix(Int(n)).allSatisfy({ $0 == screen.id || CGDisplayIsBuiltin($0) != 0 }) else {
      return false
    }
    return CGDisplayIsOnline(screen.id) == 0 || screen.samePanel(as: DisplayIdentity(screen.id))
  }
}
#endif
