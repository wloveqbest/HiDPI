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

  /// Exercise the same host check, pipes and watchdog as a preview without
  /// reading a display, presenting a dialog or running the app delegate.
  @MainActor static func inspect() async throws {
    let tool = try url()
    let nonce = UUID()
    let result = try await HelperRunner.run(executable: tool, arguments: ["__inspect-helper"],
                                            input: try JSONEncoder().encode(nonce), timeout: 10)
    guard result.exitCode == 0 else { throw error(result) }
    let reply = "\(hidpiRelease) \(nonce.uuidString)"
    guard result.diagnostic.components(separatedBy: .newlines).contains(reply) else {
      throw DisplayFailure("辅助程序版本或回传数据不匹配，请重新安装 HiDPI。")
    }
    print("辅助进程检查通过 · \(hidpiRelease) · \(tool.lastPathComponent) · 已核对菜单进程及双向数据 · 未切换显示模式")
  }

  /// A helper can exit abnormally after committing a session mode. Only
  /// roll back an added mode if a failed preview has verifiably reverted.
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

  @discardableResult @MainActor static func preview(_ request: PreviewRequest) async throws -> Bool {
    let result = try await HelperRunner.run(executable: url(), arguments: ["__preview"],
                                            input: try JSONEncoder().encode(request), timeout: 28)
    let kept = result.exitCode == 0
    let decided = kept || result.exitCode == 2
    let expected = kept ? request.target : request.initial
    // A crashed or timed-out helper may have left a temporary mode in flight.
    // Give WindowServer the same opportunity to restore it as on cancellation.
    do { try await verifyMode(request.screen, expected: expected) }
    catch {
      throw UnverifiedPreview(expected: expected,
                              diagnostic: decided ? nil : Self.error(result).localizedDescription)
    }
    guard decided else { throw error(result) }
    return kept
  }
}
