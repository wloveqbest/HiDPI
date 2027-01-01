import Foundation
import HiDPICore

@MainActor enum ColorApplication {
  // Never switch profiles based on cached ColorSync data, or write during a
  // transient mode change. A matching system selection is a true no-op.
  static func apply(_ color: StartupColor, screen: DisplayIdentity, expected: AirMode,
                          manualSelection: PanelModel.Screen? = nil, afterPreview: Bool = false) async throws {
    let path: String?
    switch color {
    case .unchanged: return
    case .system: path = nil
    case .file(let file):
      guard ["icc", "icm"].contains((file as NSString).pathExtension.lowercased()), !file.utf8.contains(0) else {
        throw DisplayFailure("请检查 RGB 显示器 ICC 或 ICM 文件是否仍在原位置。")
      }
      path = file
    }
    func ready() -> Bool {
      guard screen.isMainExternal, let actual = DisplayCatalog.read(screen.id) else { return false }
      if manualSelection != nil && !afterPreview { return actual == expected }
      return screen.isTarget && screen.rotation == 0 && actual.sameRendering(as: expected)
    }
    if let manualSelection, manualSelection.profile == nil {
      throw DisplayFailure("无法核实原来的颜色设置，请重新检测显示器。")
    }
    var before: DisplayColor?
    for delay in [0, 150, 300, 600] {
      if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000) }
      guard ready() else { break }
      before = ColorProfileCatalog.current(displayID: screen.id)
      if let before, before.factory != nil || (path != nil && manualSelection?.profile?.factory == nil) { break }
    }
    guard let before, ready() else { throw DisplayFailure("显示模式或颜色状态已变化，请重新选择。") }
    let target: String?
    switch before.update(to: path, expecting: manualSelection?.profile, afterPreview: afterPreview) {
    case .unchanged: return
    case .stale:
      throw DisplayFailure("颜色设置已在其他位置更改，请重新选择。")
    case .missingFactory:
      throw DisplayFailure("暂时无法读取系统默认颜色，已保留当前设置。请重新检测显示器。")
    case .apply(let value): target = value
    }
    guard let observed = DisplayCatalog.read(screen.id), ready(),
          observed.sameRendering(as: expected) else {
      throw DisplayFailure("显示模式已变化，请重新选择。")
    }
    let result = await ColorProfileCatalog.apply(screen: screen, mode: observed, before: before, path: target)
    if result == -6 {
      throw DisplayFailure("校验期间主屏、显示模式或颜色已变化，已保留最新选择。")
    }
    guard result == 0 else {
      throw DisplayFailure(result == -5 ? "文件不可读或不是有效的 RGB 显示器文件。" : "请检查显示器连接和描述文件。")
    }
    for delay in [100, 200, 400, 600] {
      try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
      guard ready() else { break }
      if let live = ColorProfileCatalog.current(displayID: screen.id),
         live.confirms(target, from: before) { return }
    }
    throw DisplayFailure("未能确认颜色已生效，请重新打开面板核对当前颜色。")
  }
}
