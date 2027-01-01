import AppKit
import HiDPICore

/// Everything in the app process is read-only with respect to the connection.
/// The short-lived, app-scoped helper owns both connection changes.
@MainActor
enum ActivationFlow {
  struct Change {
    let store: ScaleOverride
    let receipt: ScaleOverride.Receipt?

    func undoNote() -> String {
      guard let receipt else { return "没有改写原配置。" }
      do {
        try store.rollback(receipt)
        return "已撤销本次新增，原有配置和备份均已保留。"
      } catch {
        return "未能撤销本次新增。\(error.localizedDescription)\n请保留原备份。"
      }
    }
  }

  private static func launch(_ request: ActivationRequest, inspectOnly: Bool) async throws -> HelperRunner.Result {
    try await HelperRunner.run(executable: DisplayHelper.url(),
      arguments: [inspectOnly ? "__air-check" : "__air-cycle"],
      input: try JSONEncoder().encode(request),
      timeout: inspectOnly ? DisplayTiming.inspectionTimeout : DisplayTiming.reconnectTimeout)
  }

  static func preflight(_ request: ActivationRequest) async throws {
    try request.checkEligibility(requireInstalled: false)
    let result = try await launch(request, inspectOnly: true)
    guard result.exitCode == 0 else { throw DisplayHelper.error(result) }
  }

  static func inspect() async throws {
    let screen = DisplayIdentity(CGMainDisplayID())
    guard screen.supportsStartup, let catalog = DisplayCatalog(screen) else {
      throw DisplayFailure("未找到横向 H27T22C 主屏。")
    }
    let targets = AirProfile.preflightCandidates(in: catalog.modes)
    if targets.isEmpty { print("全部预设和已列出的可补建尺寸均有 HiDPI。") }
    for target in targets {
      let request = ActivationRequest(catalog, size: target)
      try await preflight(request)
      print("只读预检通过 · \(target) → \(target.doubled) · 未写入、未重连")
    }
  }

  /// Wait for two consistent observations. If reconnection reset the mode, put
  /// the previous session mode back before starting the 15-second preview.
  static func activate(_ request: ActivationRequest) async throws -> (DisplayCatalog, AirMode) {
    var cycleFailure: Error?
    var attemptedReconnect = false
    let cycle = try await ActivationCycle.startIfNeeded(available: {
      guard let live = request.currentPanel(), live.screen == request.screen,
            live.current == request.original, live.contains(request.original) else {
        throw DisplayFailure("授权期间外屏或原档位发生变化，未执行软件重连。")
      }
      return !live.choices(request.size).isEmpty
    }, launch: {
      try request.checkEligibility(requireInstalled: true)
      return try await launch(request, inspectOnly: false)
    })
    if let result = cycle {
      // Only 0 (completed) and 1 (failed after attempting) prove that the
      // helper touched the connection. Never infer that from a signal/timeout.
      if result.exitCode == 3 { throw DisplayHelper.error(result) }
      attemptedReconnect = result.exitCode == 0 || result.exitCode == 1
      if result.exitCode != 0 { cycleFailure = DisplayHelper.error(result) }
    }
    var recovery = ActivationRecovery(original: request.original,
                                      requested: cycleFailure == nil ? request.size : nil,
                                      attemptedReconnect: attemptedReconnect,
                                      now: ProcessInfo.processInfo.systemUptime)
    while true {
      try await Task.sleep(nanoseconds: 350_000_000)
      let fresh = request.currentPanel()
      if !attemptedReconnect, fresh?.screen != request.screen {
        throw DisplayFailure("外屏连接发生变化，已停止预览。")
      }
      switch recovery.observe(fresh?.modes ?? [], current: fresh?.current,
                              now: ProcessInfo.processInfo.systemUptime, displayID: fresh?.screen.id) {
      case .waiting: continue
      case .changedExternally:
        throw DisplayFailure("显示设置已变化，已保留当前画面并停止预览。")
      case .originalUnavailable:
        throw DisplayFailure("无法核实原屏幕、镜像关系或原档位。若没有画面，请检查输入源并重新连接视频线。")
      case .targetUnavailable:
        throw DisplayFailure("系统没有稳定提供 \(request.size) HiDPI。已核实原显示档位。")
      case .restore(let previous):
        guard let fresh else { throw DisplayFailure("找不到外屏原档位。") }
        try fresh.switchTo(previous, keepForSession: true, expecting: fresh.current)
      case .ready(let target):
        if let cycleFailure { throw cycleFailure }
        guard let fresh, let live = request.currentPanel(), live.screen == fresh.screen,
              live.current == fresh.current, live.current.sameRendering(as: request.original),
              live.contains(live.current), live.choices(request.size).first == target else {
          throw DisplayFailure("外屏或可用档位再次变化，已停止预览。")
        }
        return (live, target)
      }
    }
  }
}
