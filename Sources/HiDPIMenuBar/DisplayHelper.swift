import AppKit
import HiDPICore

enum DisplayHelper {
  static func url() throws -> URL {
    guard let main = Bundle.main.executableURL else { throw DisplayFailure("无法定位应用。") }
    let name = main.lastPathComponent == "HiDPIMenuBar" ? "hidpi" : "hidpi-cli"
    let helper = main.deletingLastPathComponent().appendingPathComponent(name)
    guard HelperRunner.acceptsHost(main, bundleID: Bundle.main.bundleIdentifier,
                                   helper: helper, preview: true),
          FileManager.default.isExecutableFile(atPath: helper.path) else {
      throw DisplayFailure("找不到显示辅助程序，请重新安装 HiDPI。")
    }
    return helper
  }

  static func error(_ result: HelperRunner.Result) -> DisplayFailure {
    if result.timedOut { return DisplayFailure("辅助进程已超时并退出。") }
    return DisplayFailure(result.diagnostic.isEmpty ? "辅助进程未正常完成。" : String(result.diagnostic.prefix(600)))
  }

  /// 复用预览的进程校验、通信和超时保护，不读取显示器，也不启动面板或确认框。
  @MainActor static func inspect() async throws {
    let tool = try url()
    let nonce = UUID()
    let result = try await HelperRunner.run(executable: tool, arguments: ["__inspect-helper"],
                                            input: try JSONEncoder().encode(nonce),
                                            timeout: DisplayTiming.inspectionTimeout)
    guard result.exitCode == 0 else { throw error(result) }
    let reply = "\(hidpiRelease) \(nonce.uuidString)"
    guard result.diagnostic.components(separatedBy: .newlines).contains(reply) else {
      throw DisplayFailure("辅助程序版本或回传数据不匹配，请重新安装 HiDPI。")
    }
    print("辅助进程检查通过 · \(hidpiRelease) · \(tool.lastPathComponent) · 已核对菜单进程及双向数据 · 未切换显示模式")
  }

  /// 只有启动失败或辅助进程明确报告预检未通过，才能确定没有尝试切换。
  /// 进程异常退出也可保留等待记录，但必须先核对当前画面。
  struct PreviewNotStarted: LocalizedError {
    let errorDescription: String?
    init(_ cause: Error) { errorDescription = cause.localizedDescription }
  }

  /// 进程可能在提交显示模式后异常退出。未核实最终画面时要保留新增档位。
  struct UnverifiedPreview: LocalizedError {
    let expected: AirMode
    let diagnostic: String?
    var errorDescription: String? {
      let text = "暂时无法确认当前画面为 \(expected.title)，请核对显示设置。"
      return diagnostic.map { $0 + "\n" + text } ?? text
    }
  }

  @MainActor static func verifyMode(_ screen: DisplayIdentity, expected: AirMode) async throws {
    var previous = false
    for _ in 0..<10 {
      try await Task.sleep(nanoseconds: 160_000_000)
      let matches = screen.isMainExternal && DisplayCatalog.read(screen.id)?.sameRendering(as: expected) == true
      if previous && matches { return }
      previous = matches
    }
    throw DisplayFailure("无法确认 \(expected.title)，请检查外屏。")
  }

  /// 只有核对过最终模式才返回结果。true 表示已保留目标档位，false 表示已恢复原档位。
  @discardableResult @MainActor static func preview(_ request: PreviewRequest) async throws -> Bool {
    let result: HelperRunner.Result
    do {
      result = try await HelperRunner.run(executable: url(), arguments: ["__preview"],
                                          input: try JSONEncoder().encode(request),
                                          timeout: DisplayTiming.previewTimeout)
    } catch {
      throw PreviewNotStarted(error)
    }
    if result.exitCode == 3 { throw PreviewNotStarted(error(result)) }
    let kept = result.exitCode == 0
    let decided = kept || result.exitCode == 2
    let expected = kept ? request.target : request.initial
    // 异常退出或超时后，系统也需要时间清理临时显示模式。
    do { try await verifyMode(request.screen, expected: expected) }
    catch {
      throw UnverifiedPreview(expected: expected,
                              diagnostic: decided ? nil : Self.error(result).localizedDescription)
    }
    guard decided else { throw error(result) }
    return kept
  }
}
