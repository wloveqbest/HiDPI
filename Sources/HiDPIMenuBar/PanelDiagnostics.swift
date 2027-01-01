import AppKit
import HiDPICore

extension AppDelegate {
  func inspectMenu() { snapshot().inspect() }

  private func render(_ view: NSView, appearance: NSAppearance, to url: URL) throws {
    let window = NSWindow(contentRect: view.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.appearance = appearance
    window.contentView = view
    view.appearance = appearance
    var png: Data?
    appearance.performAsCurrentDrawingAppearance {
      view.layoutSubtreeIfNeeded()
      guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
      view.cacheDisplay(in: view.bounds, to: rep)
      png = rep.representation(using: .png, properties: [:])
    }
    guard let png else { throw DisplayFailure("无法输出预览。") }
    try png.write(to: url, options: .withoutOverwriting)
  }

  func renderEditor(dark: Bool, to url: URL) throws {
    let model = snapshot()
    guard let d = model.display, let saved = d.saved else { throw DisplayFailure("未能读取默认设置。") }
    var actions = 0
    let panel = DisplayPanel(model: model) { _ in actions += 1 }
    let frame = panel.frame
    panel.showMore()
    if let row = panel.morePage?.item(withTitle: "默认设置") {
      _ = row.sendAction(row.action, to: row.target)
    }
    guard actions == 0, panel.morePage == nil, panel.frame == frame,
          panel.editor?.draft == saved else { throw DisplayFailure("原位编辑或默认值回显失败。") }
    try render(panel, appearance: NSAppearance(named: dark ? .darkAqua : .aqua)!, to: url)
    print("Inline editor OK ·", panel.bounds.size, saved.summary)
  }

  func renderMore(dark: Bool, to url: URL) throws {
    let panel = DisplayPanel(model: snapshot()) { _ in }
    panel.showMore()
    guard let page = panel.morePage, panel.subviews.filter({ !$0.isHidden }) == [page] else {
      throw DisplayFailure("更多选项与主面板未完全分离。")
    }
    try render(panel, appearance: NSAppearance(named: dark ? .darkAqua : .aqua)!, to: url)
    print("More page OK ·", page.items.count, "items ·", panel.bounds.size)
  }

  /// 诊断只记录操作请求，不写入偏好、颜色和显示模式。
  func renderPanel(dark: Bool, to url: URL) throws {
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
    let model = snapshot()
    var actions: [PanelAction] = []
    let view = DisplayPanel(model: model) { actions.append($0) }
    try render(view, appearance: appearance, to: url)
    view.showMore()
    guard let row = view.morePage?.item(withTitle: "关于 HiDPI"),
          row.option.detail == "v\(hidpiVersion)", row.toolTip == hidpiRelease else {
      throw DisplayFailure("关于 HiDPI 的版本号不符。")
    }
    _ = row.sendAction(row.action, to: row.target)
    view.cancelOperation(nil)
    guard actions.count == 1, case .about = actions.first else { throw DisplayFailure("关于 HiDPI 操作未送达。") }
    print("About action OK ·", hidpiRelease)
    guard let d = model.display, d.identity.supportsStartup, d.current.isStandardScale else { return }
    let resolutions = view.makeMenu(.resolution)
    for (i, size) in AirProfile.commonSizes.enumerated() {
      guard let row = resolutions.item(at: i), row.title.hasPrefix(size.description), row.isEnabled else {
        throw DisplayFailure("常用档位缺失。")
      }
      actions.removeAll()
      resolutions.performActionForItem(at: i)
      switch actions.first {
      case .select(let mode) where mode.size == size: break
      case .add(let target) where target == size: break
      default: throw DisplayFailure("分辨率与菜单操作不匹配。")
      }
    }
    guard let colors = d.profile else { throw DisplayFailure("读取颜色失败。") }
    let options = colors.choices(screenName: d.name, available: ColorProfileCatalog.available)
    let profiles = view.makeMenu(.profile)
    guard profiles.items.count == options.count + 2,
          profiles.items[options.count].isSeparatorItem else { throw DisplayFailure("颜色菜单项数量不符。") }
    for (i, option) in options.enumerated() {
      actions.removeAll()
      profiles.performActionForItem(at: i)
      let match = d.saved?.color == (option.path.map(StartupColor.file) ?? .system)
      if option.path == nil, colors.update(to: nil) == .missingFactory {
        guard profiles.items[i].title.contains("重新检测"), case .refresh = actions.first else {
          throw DisplayFailure("系统默认颜色缺失时应只允许重新检测。")
        }
        continue
      }
      guard profiles.items[i].title == option.name + (match ? "  默认" : ""), case .profile(let path) = actions.first,
            option.path == path else { throw DisplayFailure("颜色菜单操作不匹配。") }
    }
    actions.removeAll()
    profiles.performActionForItem(at: options.count + 1)
    guard case .chooseProfile = actions.first else { throw DisplayFailure("文件选择操作不匹配。") }
    for picker in [Picker.rate, .profile] {
      let menu = view.makeMenu(picker)
      guard menu.items.filter({ $0.state == .on }).count == 1,
            let i = menu.items.firstIndex(where: { $0.state == .on }) else {
        throw DisplayFailure("当前选项未在菜单中找到。")
      }
      actions.removeAll()
      menu.performActionForItem(at: i)
      switch actions.first {
      case .select(let m) where m.sameRendering(as: d.current): break
      case .profile(let path) where path == colors.selected: break
      default: throw DisplayFailure("当前选项不一致。")
      }
    }
    let switches = view.subviews.compactMap { $0 as? NSSwitch }
    guard switches.count == 3 else { throw DisplayFailure("开关数量不符。") }
    for control in switches {
      actions.removeAll()
      guard control.sendAction(control.action, to: control.target), actions.count == 1 else {
        throw DisplayFailure("开关操作未送达。")
      }
    }
    print("Panel controls OK · \(AirProfile.commonSizes.count) modes · rate · \(options.count) profiles + file · 3 switches · \(view.bounds.size)")
  }
}
