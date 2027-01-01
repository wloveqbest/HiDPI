import AppKit
import HiDPICore
import QuartzCore

/// 使用真正的 AppKit 控件，只记录界面请求，不连接应用代理或写入系统设置。
@main struct PanelLifecycle {
  @MainActor static func main() {
    do { try check() } catch { print(error.localizedDescription); exit(1) }
  }
  @MainActor private static func press(_ button: NSButton) throws {
    guard button.isEnabled, !button.isHiddenOrHasHiddenAncestor,
          button.sendAction(button.action, to: button.target) else {
      throw DisplayFailure("按钮不可操作：\(button.accessibilityLabel() ?? button.title)")
    }
  }

  /// 用真实的省略号按钮进入更多选项。列表允许滚动，所有行必须独占点击区域。
  @MainActor private static func openMore(in panel: DisplayPanel) throws -> MorePage {
    guard panel.editor == nil, panel.morePage == nil,
          let button = panel.subviews.compactMap({ $0 as? NSButton }).first(where: {
            $0.accessibilityLabel() == "更多选项"
          }) else { throw DisplayFailure("无法从主面板进入更多选项。") }
    try press(button)
    panel.layoutSubtreeIfNeeded()
    guard let page = panel.morePage, page.superview === panel, page.frame == panel.bounds, !page.isHidden,
          panel.editor == nil, panel.subviews.compactMap({ $0 as? NSControl }).allSatisfy(\.isHidden),
          page.backButton.isEnabled, !page.backButton.isHiddenOrHasHiddenAncestor,
          page.bounds.contains(page.backButton.convert(page.backButton.bounds, to: page)),
          !page.items.isEmpty else { throw DisplayFailure("更多选项未独立显示，或主面板控件仍可见。") }
    guard let scroll = page.items.first?.enclosingScrollView, scroll.superview === page,
          page.bounds.contains(scroll.frame), !scroll.frame.intersects(page.backButton.frame) else {
      throw DisplayFailure("更多选项列表超出面板或遮挡了返回按钮。")
    }
    var rects = [NSRect]()
    for row in page.items {
      let rect = row.convert(row.bounds, to: page)
      guard row.isDescendant(of: page), !row.isHiddenOrHasHiddenAncestor,
            !row.title.isEmpty, !rect.isEmpty, rect.minX >= 0, rect.maxX <= page.bounds.maxX,
            rects.allSatisfy({ rect.intersection($0).isEmpty }) else {
        throw DisplayFailure("更多选项行越界或重叠：\(row.title) \(rect)")
      }
      rects.append(rect)
    }
    return page
  }

  @MainActor private static func openDefaults(in panel: DisplayPanel) throws {
    guard !panel.subviews.compactMap({ $0 as? NSButton }).contains(where: { $0.title == "默认设置" }) else {
      throw DisplayFailure("主面板不应有单独的默认设置按钮。")
    }
    let page = try openMore(in: panel)
    guard page.items.filter({ $0.title == "默认设置" }).count == 1,
          let entry = page.item(withTitle: "默认设置") else {
      throw DisplayFailure("更多选项应恰好有一个默认设置入口。")
    }
    try press(entry)
    guard panel.editor != nil, panel.morePage == nil, page.superview == nil else {
      throw DisplayFailure("进入默认设置后仍残留更多选项页面。")
    }
  }

  /// 在同一窗口往返，比较实际绘制结果。只检查控件可见性无法发现旧页面留在背景里。
  @MainActor private static func checkPageRendering(_ input: PanelModel) throws {
    var model = input
    model.headlessStatus = { MirrorStatus(.enabled, wallpaper: .passed) }
    model.liveStatus = nil
    for name in [NSAppearance.Name.aqua, .darkAqua] {
      let panel = DisplayPanel(model: model) { _ in }
      let window = NSWindow(contentRect: panel.bounds, styleMask: .borderless, backing: .buffered, defer: false)
      let appearance = NSAppearance(named: name)!
      window.appearance = appearance
      window.contentView = panel
      panel.appearance = appearance
      func render() throws -> Data {
        var data: Data?
        appearance.performAsCurrentDrawingAppearance {
          panel.layoutSubtreeIfNeeded()
          window.displayIfNeeded()
          CATransaction.flush()
          guard let bitmap = panel.bitmapImageRepForCachingDisplay(in: panel.bounds) else { return }
          panel.cacheDisplay(in: panel.bounds, to: bitmap)
          data = bitmap.representation(using: .png, properties: [:])
        }
        guard let data, panel.layer?.animation(forKey: kCATransition) == nil else {
          throw DisplayFailure("未取得完整页面，或旧页面仍在参与过渡。")
        }
        return data
      }
      let home = try render()
      let page = try openMore(in: panel)
      let more = try render()
      guard let edit = page.item(withTitle: "默认设置") else { throw DisplayFailure("默认设置入口缺失。") }
      try press(edit)
      let draft = try render()
      guard home != more, more != draft, home != draft else { throw DisplayFailure("切换页面后未重新绘制。") }
      panel.cancelOperation(nil)
      guard try render() == more else { throw DisplayFailure("取消后更多选项画面不一致。") }
      panel.cancelOperation(nil)
      guard try render() == home else { throw DisplayFailure("返回后主面板画面不一致。") }
      window.contentView = nil
    }
    print("Rendering OK · light and dark · distinct pages · identical round-trip images")
  }

  @MainActor static func check() throws {
    _ = NSApplication.shared
    let original = "1920×1080 HiDPI · 75 Hz"
    let target = "2048×1152 HiDPI · 59.94 Hz"
    for (startup, login) in [(false, true), (false, false), (true, true), (true, false)] {
      let confirmation = PreviewConfirmation(initial: original, target: target, forStartup: startup, loginEnabled: login)
      let alert = confirmation.alert
      alert.layout()
      guard PreviewConfirmation.seconds == 15, let label = alert.accessoryView as? NSTextField,
            label.stringValue == "15 秒后自动恢复", label.alignment == .center,
            !label.isEditable, label.subviews.isEmpty, label.frame.height <= 22,
            alert.informativeText.contains(original), alert.informativeText.contains(target),
            alert.informativeText.contains("默认设置") == startup,
            alert.informativeText.contains("开机自启已关闭") == (startup && !login),
            alert.buttons.map(\.title) == ["恢复原样", startup ? "确认并继续" : "保留至注销"],
            alert.buttons.map(\.keyEquivalent) == ["\r", ""] else {
        throw DisplayFailure("预览确认框布局、说明或默认按键错误。")
      }
      let frame = label.frame
      for seconds in (1...15).reversed() {
        confirmation.update(seconds)
        guard label.stringValue == "\(seconds) 秒后自动恢复",
              label.accessibilityLabel() == label.stringValue, label.frame == frame,
              label.intrinsicContentSize.width <= frame.width,
              label.intrinsicContentSize.height <= frame.height else {
          throw DisplayFailure("倒计时文字、辅助功能或尺寸错误。")
        }
      }
    }
    print("Preview countdown OK · native text only · 15 steps · temporary and startup · Return restores")
    #if HIDPI_OFFLINE
    let id = OfflinePanel.configure()
    defer { precondition(MockScreen.s.logs.isEmpty, "Unexpected display write from the panel") }
    #else
    let id = DisplayIdentity(CGMainDisplayID())
    #endif
    guard id.isTarget, id.available, let mode = DisplayCatalog.read(id.id) else {
      throw DisplayFailure("请将 H27T22C 设为主屏。")
    }
    guard let profile = ColorProfileCatalog.current(displayID: id.id) else { throw DisplayFailure("无法读取颜色。") }
    let screen = PanelModel.Screen(name: "H27T22C", identity: id, current: mode, profile: profile)
    let model = PanelModel(display: screen, awake: false, login: true, pending: nil)
    guard let catalog = DisplayCatalog(id) else { throw DisplayFailure("无法获取档位。") }
    try checkCustomPrompt(catalog)
    try checkRecoveryPage(screen)
    #if HIDPI_OFFLINE
    guard catalog.availability(of: catalog.quickMode(DesktopSize(1280, 720))) == .native,
          catalog.availability(of: mode) == .scaled,
          catalog.choices(mode.size).map(\.milliHz) == [75000, 60000, 59940, 0] else {
      throw DisplayFailure("模拟屏幕的原生模式、缩放或刷新率异常。")
    }
    let sample = StartupEditor(catalog: catalog, profile: profile, saved: .standard, login: true)
    for login in [false, true] {
      let draft = StartupEditor(catalog: catalog, profile: profile, saved: .standard, login: login)
      guard draft.canSave, !draft.hint.contains("预览"), draft.hint.contains("开机自启已关闭") == !login else {
        throw DisplayFailure("无需预览时未如实显示开机自启状态。")
      }
      draft.change(.size(DesktopSize(1280, 720)))
      let hint = NSAttributedString(string: draft.hint, attributes: [.font: NSFont.systemFont(ofSize: 11.5)])
      guard draft.canSave, draft.hint.contains("预览 15 秒"), draft.hint.contains("开机自启已关闭") == !login,
            hint.size().width <= PanelLayout.width - 2 * PanelLayout.inset else {
        throw DisplayFailure("预览说明丢失自启状态或超出提示区域。")
      }
    }
    sample.change(.size(DesktopSize(1280, 720)))
    for (rate, label) in [(60000, HiDPIAvailability.scaled), (75000, HiDPIAvailability.native)] {
      sample.change(.rate(rate))
      guard sample.canSave, sample.choices(.resolution).first(where: { $0.checked })?.detail == label.rawValue else {
        throw DisplayFailure("默认设置的 HiDPI 标记没有随草稿刷新率变化。")
      }
    }
    try checkColorDrafts(catalog, screen: screen)
    #endif
    guard catalog.contains(mode),
          !PreviewRequest(catalog, target: mode).canStart(in: catalog),
          let alternateMode = catalog.modes.first(where: { !$0.sameRendering(as: mode) }),
          PreviewRequest(catalog, target: alternateMode).canStart(in: catalog) else {
      throw DisplayFailure("预览的原档位或目标档位校验异常。")
    }
    let initial = StartupDefaults(current: mode, profile: profile)
    let saved = try id.startupStore.load()
    try checkPageRendering(model)
    var actions = [PanelAction]()
    let panel = DisplayPanel(model: model) { actions.append($0) }
    let window = NSWindow(contentRect: panel.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = panel
    let originalFrame = panel.frame
    let windowFrame = window.frame
    let originalControls = panel.subviews.map { ($0, $0.frame) }
    let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
    func checkControls(in view: DisplayPanel, switches: Int) throws {
      let visible = view.subviews.compactMap { $0 as? NSControl }.filter { !$0.isHidden }
      guard visible.filter({ $0 is NSSwitch }).count == switches else { throw DisplayFailure("可见开关数量不符。") }
      for (i, control) in visible.enumerated() {
        let rect = control.frame
        guard !rect.isEmpty, view.bounds.contains(rect),
              visible.prefix(i).allSatisfy({ rect.intersection($0.frame).isEmpty }) else {
          throw DisplayFailure("控件超出面板或点击区域重叠。\(rect)")
        }
      }
    }
    func checkPosition() throws {
      guard panel.window === window, window.frame == windowFrame, panel.frame == originalFrame,
            panel.bounds.size == NSSize(width: 288, height: 254),
            panel.layer?.animation(forKey: kCATransition) == nil,
            originalControls.allSatisfy({ $0.0.superview === panel && $0.0.frame == $0.1 }),
            !NSApp.windows.contains(where: { $0.isVisible && !windows.contains(ObjectIdentifier($0)) }) else {
        throw DisplayFailure("切换页面时浮窗位置、尺寸或主控件发生变化，或存在叠页过渡。")
      }
      let pages = panel.subviews.compactMap { $0 as? MorePage }
      if let page = panel.morePage {
        guard panel.editor == nil, pages.count == 1, pages.first === page,
              originalControls.allSatisfy({ $0.0.isHidden }) else {
          throw DisplayFailure("更多选项与其他页面同时显示。")
        }
        try checkControls(in: panel, switches: 0)
        return
      }
      guard pages.isEmpty else { throw DisplayFailure("返回后未移除更多选项。") }
      if panel.editor == nil {
        guard panel.subviews.count == originalControls.count, originalControls.allSatisfy({ !$0.0.isHidden }) else {
          throw DisplayFailure("未恢复完整主面板。")
        }
      }
      try checkControls(in: panel, switches: panel.editor == nil ? 3 : 1)
      let pixels = panel.renderSizeFrame
      let text = NSAttributedString(string: "3840×2160", attributes: [.font: NSFont.systemFont(ofSize: 11.5)])
      guard let density = panel.subviews.first(where: { $0 is NSSwitch && $0.tag == 0 }),
            pixels.width >= ceil(text.size().width), pixels.maxX + 4 <= density.frame.minX else {
        throw DisplayFailure("渲染尺寸与 HiDPI 开关间距不足。")
      }
    }
    try checkPosition()
    let waitingModel = PanelModel(display: nil, awake: false, login: true, pending: nil, headlessStatus: { .enabled })
    let waiting = DisplayPanel(model: waitingModel) { actions.append($0) }
    guard waiting.bounds.size == panel.bounds.size,
          waiting.subviews.filter({ $0 is NSButton && !$0.isHidden }).count == 1,
          [Picker.resolution, .rate, .profile].allSatisfy({ waiting.makeMenu($0).items.isEmpty }) else {
      throw DisplayFailure("等待外接屏时的布局或菜单不正确。")
    }
    try checkControls(in: waiting, switches: 2)
    for view in [panel, waiting] {
      let page = try openMore(in: view)
      let enabled = view === waiting
      guard page.items.filter({ $0.title == "无头模式" }).count == 1,
            let toggle = page.item(withTitle: "无头模式"), toggle.isEnabled,
            (page.item(withTitle: "默认设置") != nil) == (view.model.display != nil),
            page.item(withTitle: "更新无头模式…") == nil,
            toggle.toolTip?.contains("壁纸") == true,
            toggle.option.checked == enabled, toggle.toolTip?.contains("管理员") == true else {
        throw DisplayFailure("无头模式状态、授权说明或默认设置入口错误。")
      }
      guard let control = toggle.subviews.compactMap({ $0 as? NSSwitch }).first,
            toggle.bounds.contains(control.frame), control.state == (enabled ? .on : .off) else {
        throw DisplayFailure("无头模式开关越界或未反映已核实的状态。")
      }
      control.state = enabled ? .off : .on
      control.sendAction(control.action, to: control.target)
      guard actions.count == 1, case .headless(let requested) = actions.first, requested != enabled,
            control.state == (enabled ? .on : .off),
            view.morePage?.item(withTitle: "无头模式")?.option.checked == enabled else {
        throw DisplayFailure("无头模式操作错误，或授权成功前已更改勾选状态。")
      }
      actions.removeAll()
      try press(toggle)
      guard actions.count == 1, case .headless(let rowValue) = actions.first, rowValue == requested else {
        throw DisplayFailure("点击整行与点击开关发出的请求不一致。")
      }
      actions.removeAll()
      guard page.items.filter({ $0.title == "关于 HiDPI" }).count == 1,
            let about = page.item(withTitle: "关于 HiDPI"), about.option.detail == "v\(hidpiVersion)",
            about.toolTip == hidpiRelease, page.items.last?.title == "退出 HiDPI" else {
        throw DisplayFailure("关于 HiDPI 的版本号或位置不正确。")
      }
      try press(about)
      guard actions.count == 1, case .about = actions.first else { throw DisplayFailure("关于 HiDPI 操作错误。") }
      actions.removeAll()
      try press(page.backButton)
      guard view.morePage == nil, page.superview == nil, view.editor == nil, actions.isEmpty else {
        throw DisplayFailure("返回主面板时残留更多选项或误触其他操作。")
      }
      try checkControls(in: view, switches: enabled ? 2 : 3)
    }
    var outdated = waitingModel
    var reads = 0
    outdated.headlessStatus = { reads += 1; return .updateAvailable }
    let previous = DisplayPanel(model: outdated) { actions.append($0) }
    guard reads == 0 else { throw DisplayFailure("未进入更多选项时不应读取助手。") }
    let upgrades = try openMore(in: previous)
    guard reads == 1, let disable = upgrades.item(withTitle: "无头模式"), disable.option.checked,
          let upgrade = upgrades.item(withTitle: "更新无头模式…"),
          upgrade.toolTip?.contains("登录壁纸") == true else {
      throw DisplayFailure("旧版助手应保留勾选和单独的更新入口。")
    }
    try press(upgrade)
    try press(disable)
    guard actions.count == 2, case .headless(true) = actions.first, case .headless(false) = actions.last else {
      throw DisplayFailure("更新与关闭镜像助手的操作错误。")
    }
    actions.removeAll()
    var incomplete = waitingModel
    incomplete.headlessStatus = { .incomplete }
    let damaged = DisplayPanel(model: incomplete) { actions.append($0) }
    let repair = try openMore(in: damaged)
    guard repair.item(withTitle: "无头模式") == nil,
          let fix = repair.item(withTitle: "修复无头模式…"),
          let remove = repair.item(withTitle: "移除登录前注册项…") else {
      throw DisplayFailure("助手缺失时应提供修复和移除入口。")
    }
    try press(fix)
    try press(remove)
    guard actions.count == 2, case .headless(true) = actions.first, case .headless(false) = actions.last else {
      throw DisplayFailure("助手修复和移除请求错误。")
    }
    actions.removeAll()
    print("Headless options OK · lazy check · enable, update, repair and remove · no optimistic checkmark")
    func button(_ title: String) throws -> NSButton {
      guard let b = panel.subviews.compactMap({ $0 as? NSButton }).first(where: { $0.title == title && !$0.isHidden })
        else { throw DisplayFailure("缺少按钮 \(title)") }
      return b
    }
    func click(_ title: String) throws {
      try press(button(title))
    }
    func choose(_ picker: Picker, _ name: String) throws {
      let menu = panel.makeMenu(picker)
      guard let i = menu.items.firstIndex(where: {
        $0.isEnabled && ($0.title == name || $0.attributedTitle?.string.hasPrefix(name + "\t") == true)
      }) else {
        throw DisplayFailure("选项缺失 \(name)，已有 \(menu.items.map(\.title))")
      }
      menu.performActionForItem(at: i)
    }
    func key(_ text: String, _ code: UInt16, repeatKey: Bool = false) throws -> NSEvent {
      guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
              timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text,
              charactersIgnoringModifiers: text, isARepeat: repeatKey, keyCode: code) else {
        throw DisplayFailure("无法构造键盘测试事件。")
      }
      return event
    }
    let escape = try key("\u{1b}", 53)
    let enter = try key("\r", 36)
    let keypad = try key("\u{3}", 76)
    let heldReturn = try key("\r", 36, repeatKey: true)
    guard let more = panel.subviews.first(where: { $0.accessibilityLabel() == "更多选项" }) as? NSButton else {
      throw DisplayFailure("缺少更多选项按钮。")
    }
    let checkFocus = more.acceptsFirstResponder && window.makeFirstResponder(more) && window.firstResponder === more
    guard let shortcut = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: ",",
            charactersIgnoringModifiers: ",", isARepeat: false, keyCode: 43),
          !waiting.performKeyEquivalent(with: shortcut),
          panel.performKeyEquivalent(with: shortcut), let opened = panel.editor,
          panel.performKeyEquivalent(with: shortcut), panel.editor === opened, actions.isEmpty else {
      throw DisplayFailure("默认设置快捷键未生效或重复打开。")
    }
    try checkPosition()
    let previousRates = panel.makeMenu(.rate)
    guard !checkFocus || window.firstResponder !== more,
          panel.performKeyEquivalent(with: heldReturn), actions.isEmpty,
          panel.performKeyEquivalent(with: escape), !checkFocus || window.firstResponder === more,
          panel.editor == nil, panel.morePage == nil, case .endEditing = actions.first, actions.count == 1 else {
      throw DisplayFailure("快捷键打开后无法原位返回。")
    }
    try checkPosition()
    try checkAsyncStatus()
    #if HIDPI_OFFLINE
    try checkScaleControls(shortcut)
    #endif
    actions.removeAll()
    let mainRates = model.choices(.rate).compactMap { row -> Int? in
      guard case .select(let selected)? = row.action else { return nil }
      return selected.milliHz
    }
    guard !mainRates.isEmpty, mainRates == mainRates.sorted(by: >), mainRates.contains(mode.milliHz) else {
      throw DisplayFailure("主面板刷新率列表顺序或当前选项异常。")
    }
    let stale = PanelModel.Screen(name: screen.name, identity: id, current: mode, profile: nil)
    let oldColors = PanelModel(display: stale, awake: false, login: true, pending: nil).choices(.profile)
    guard oldColors.count == 1, case .refresh? = oldColors[0].action else {
      throw DisplayFailure("旧颜色状态仍可直接写入。")
    }
    print("Picker menus OK · local Command-comma, direct cancel, rate order, stale colors")
    try openDefaults(in: panel)
    try checkPosition()
    guard panel.editor?.draft == saved, actions.isEmpty else { throw DisplayFailure("默认设置回显错误。") }
    func validateFile(_ path: String) throws {
      panel.validateFile(path)
      guard let editor = panel.editor, editor.isCheckingFile, !editor.canSave,
            !(try button("保存")).isEnabled, panel.accessibilityHelp() == editor.hint else {
        throw DisplayFailure("文件检查期间不应允许保存。")
      }
      let deadline = ProcessInfo.processInfo.systemUptime + 3
      while editor.isCheckingFile, ProcessInfo.processInfo.systemUptime < deadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
      }
      guard !editor.isCheckingFile else { throw DisplayFailure("文件检查未能在后台完成。") }
    }
    try validateFile("/dev/null")
    guard panel.editor?.draft == saved, !(try button("保存")).isEnabled,
          panel.editor?.hint.contains("文件无效") == true, panel.performKeyEquivalent(with: enter),
          actions.isEmpty else {
      throw DisplayFailure("无效颜色文件覆盖了草稿，或仍可保存。")
    }
    try choose(.rate, "沿用当前刷新率")
    guard panel.editor?.draft.color == saved.color, !(try button("保存")).isEnabled,
          panel.editor?.hint.contains("文件无效") == true, actions.isEmpty else {
      throw DisplayFailure("调整刷新率不应清除无效颜色文件提示。")
    }
    try validateFile(DisplayColor.directory + "/Display P3.icc")
    guard panel.editor?.canSave == true, actions.isEmpty else {
      throw DisplayFailure("更正颜色文件后仍不能保存。")
    }
    try validateFile("/dev/null")
    try click("使用当前设置")
    previousRates.performActionForItem(at: 0)
    guard panel.editor?.draft == initial, try button("保存").isEnabled,
          panel.performKeyEquivalent(with: heldReturn), actions.isEmpty else {
      throw DisplayFailure("旧菜单或长按回车影响了当前草稿。")
    }
    try choose(.rate, "沿用当前刷新率")
    guard panel.editor?.draft.milliHz == nil, panel.editor?.canSave == true,
          panel.editor?.hint.contains("预览") == false else {
      throw DisplayFailure("沿用当前刷新率应保持当前画面。")
    }
    let shown = panel.makeMenu(.rate).items.dropFirst().map(\.title)
    let available = catalog.choices(mode.size, hiDPI: mode.hiDPI)
    guard shown == available.sorted(by: { $0.milliHz > $1.milliHz }).map(\.rateText) else {
      throw DisplayFailure("编辑页的可选刷新率应由高至低排列。")
    }
    try validateFile("/dev/null")
    try click("恢复初始值")
    guard panel.editor?.draft == .standard, try button("保存").isEnabled else {
      throw DisplayFailure("恢复初始值后仍有文件错误。")
    }
    try validateFile("/dev/null")
    try choose(.profile, "不更改颜色")
    guard panel.editor?.draft == .standard, try button("保存").isEnabled, actions.isEmpty else {
      throw DisplayFailure("重新选择同一颜色后仍有文件错误。")
    }
    let alternate = DesktopSize(2048, 1152)
    if let rate = catalog.choices(alternate).first {
      try choose(.resolution, alternate.description)
      try choose(.rate, rate.rateText)
      try choose(.profile, "sRGB")
      let wanted = StartupDefaults(size: alternate, hiDPI: true, milliHz: rate.milliHz,
                                   color: .file(DisplayColor.directory + "/sRGB Profile.icc"))
      guard panel.editor?.draft == wanted, try button("保存").isEnabled, actions.isEmpty else {
        throw DisplayFailure("草稿编辑结果不正确。")
      }
      if let density = panel.subviews.compactMap({ $0 as? NSSwitch }).first(where: { !$0.isHidden && $0.isEnabled }) {
        density.state = .off
        density.sendAction(density.action, to: density.target)
        guard panel.editor?.draft.hiDPI == false else { throw DisplayFailure("密度未更新。") }
      }
    }
    try click("使用当前设置")
    guard panel.editor?.draft == initial, actions.isEmpty else { throw DisplayFailure("读取当前配置失败。") }
    try click("取消")
    try checkPosition()
    guard case .endEditing = actions.first, actions.count == 1, panel.editor == nil,
          let returned = panel.morePage, let reopen = returned.item(withTitle: "默认设置") else {
      throw DisplayFailure("从更多选项进入时，取消后应返回更多选项。")
    }
    actions.removeAll()
    try press(reopen)
    try checkPosition()
    guard panel.editor?.draft == saved else { throw DisplayFailure("取消后意外保留草稿。") }
    try click("使用当前设置")
    guard panel.performKeyEquivalent(with: keypad),
          actions.count == 1, case .saveDefaults(let draft) = actions.first, draft == initial else {
      throw DisplayFailure("小键盘回车没有正确传递保存操作。")
    }
    actions.removeAll()
    try click("保存")
    guard actions.count == 1, case .saveDefaults(let clicked) = actions.first, clicked == initial else {
      throw DisplayFailure("保存按钮与键盘操作不一致。")
    }
    let staleMenu = panel.makeMenu(.rate)
    panel.setSaving(true)
    panel.cancelOperation(nil)
    staleMenu.performActionForItem(at: 0)
    guard panel.performKeyEquivalent(with: escape), panel.performKeyEquivalent(with: enter),
          try button("保存").accessibilityHelp() == "正在保存…",
          panel.subviews.compactMap({ $0 as? NSControl }).allSatisfy({ !$0.isEnabled }),
          actions.count == 1, panel.editor?.draft == initial, panel.accessibilityHelp() == "正在保存…" else {
      throw DisplayFailure("保存过程中仍可修改草稿或取消。")
    }
    let errorMessage = "无法保存默认设置，请重试。"
    let failedDraft = panel.editor
    panel.showSaveError(errorMessage)
    guard panel.editor === failedDraft, panel.editor?.draft == initial, panel.morePage == nil,
          try button("保存").isEnabled, panel.accessibilityHelp()?.contains(errorMessage) == true else {
      throw DisplayFailure("保存失败后未恢复同一份草稿、错误提示或重试按钮。")
    }
    actions.removeAll()
    try click("保存")
    guard actions.count == 1, case .saveDefaults(let retry) = actions.first, retry == initial else {
      throw DisplayFailure("重试保存未使用原草稿。")
    }
    panel.setSaving(true)
    panel.finishEditing(updated: model)
    guard panel.editor == nil, panel.morePage == nil,
          panel.subviews.compactMap({ $0 as? NSControl }).allSatisfy(\.isEnabled) else {
      throw DisplayFailure("保存后控件未恢复。")
    }
    print("About OK · \(hidpiRelease) · connected and waiting · save locks, recovers and retries")
    print("Editor keyboard OK · Esc · keypad Enter · held Return · stale draft menu · focus \(checkFocus ? "returned" : "unavailable")")
    try checkPosition()
    let invalid = StartupDefaults(size: mode.size, hiDPI: mode.hiDPI, milliHz: 12345, color: .system)
    let missing = StartupEditor(catalog: catalog, profile: profile, saved: invalid, login: false)
    guard missing.draft == invalid, !missing.canSave, try id.startupStore.load() == saved else {
      throw DisplayFailure("不支持的刷新率或草稿隔离检查失败。")
    }
    print("Inline editor OK · 288×254 · connected and waiting · controls in bounds · no writes")

    // 透明窗口不抢焦点，也不接收鼠标事件。在实际显示路径中检查命中区域和页面切换。
    func hit(_ control: NSView) -> NSView? {
      let center = NSPoint(x: control.bounds.midX, y: control.bounds.midY)
      return panel.hitTest(control.convert(center, to: panel.superview))
    }
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.animationBehavior = .none
    window.orderFront(nil)
    defer { window.orderOut(nil) }
    guard window.isVisible else { throw DisplayFailure("测试窗口未进入显示状态。") }
    window.displayIfNeeded()
    CATransaction.flush()
    actions.removeAll()
    guard hit(more) === more, let login = panel.subviews.compactMap({ $0 as? NSSwitch }).last else {
      throw DisplayFailure("主面板的更多选项按钮或开机自启开关缺失。")
    }
    let formerProfileMenu = panel.makeMenu(.profile)
    let page = try openMore(in: panel)
    try checkPosition()
    guard let entry = page.item(withTitle: "默认设置"), hit(entry) === entry, hit(page.backButton) === page.backButton,
          let quit = page.items.last, quit.title == "退出 HiDPI" else {
      throw DisplayFailure("更多选项的返回、默认设置或退出入口不可用。")
    }
    // 切换页面后，菜单跟踪、键盘和辅助功能仍可能向已隐藏的控件发送操作。
    let loginState = login.state
    login.state = loginState == .on ? .off : .on
    login.sendAction(login.action, to: login.target)
    formerProfileMenu.performActionForItem(at: 0)
    guard actions.isEmpty, login.state == loginState, panel.morePage === page else {
      throw DisplayFailure("已隐藏的开机自启开关或旧颜色菜单仍可生效。")
    }
    quit.scrollToVisible(quit.bounds)
    window.displayIfNeeded()
    guard hit(quit) === quit, hit(page.backButton) === page.backButton else {
      throw DisplayFailure("更多选项滚动到底部后，末行或固定返回按钮不可点击。")
    }
    entry.scrollToVisible(entry.bounds)
    try press(entry)
    try checkPosition()
    let save = try button("保存")
    guard hit(save) === save, panel.editor?.draft == saved, page.superview == nil else {
      throw DisplayFailure("默认设置未独立显示，或保存按钮被遮挡。")
    }
    quit.sendAction(quit.action, to: quit.target)
    more.sendAction(more.action, to: more.target)
    guard actions.isEmpty, panel.editor?.draft == saved, panel.morePage == nil else {
      throw DisplayFailure("更多选项旧行或隐藏按钮仍可生效。")
    }
    guard panel.performKeyEquivalent(with: escape), case .endEditing = actions.first, actions.count == 1,
          let second = panel.morePage, second !== page else {
      throw DisplayFailure("第一次 Esc 应取消编辑并返回更多选项。")
    }
    try checkPosition()
    actions.removeAll()
    // 两次进入内容可能完全相同，旧对象仍不能替代当前页面执行操作。
    entry.sendAction(entry.action, to: entry.target)
    page.backButton.sendAction(page.backButton.action, to: page.backButton.target)
    guard panel.morePage === second, panel.editor == nil, actions.isEmpty,
          panel.performKeyEquivalent(with: escape), panel.morePage == nil, actions.isEmpty else {
      throw DisplayFailure("旧页面仍可操作，或第二次 Esc 未返回主面板。")
    }
    try checkPosition()
    let shortcutPage = try openMore(in: panel)
    guard panel.performKeyEquivalent(with: shortcut), panel.editor != nil, shortcutPage.superview == nil,
          panel.morePage == nil, actions.isEmpty else {
      throw DisplayFailure("在更多选项中使用 ⌘, 未直接进入默认设置。")
    }
    try click("使用当前设置")
    guard panel.performKeyEquivalent(with: enter), actions.count == 1,
          case .saveDefaults(let request) = actions.first, request == initial else {
      throw DisplayFailure("回车未提交当前草稿。")
    }
    panel.setSaving(true)
    panel.finishEditing(updated: model)
    try checkPosition()
    guard panel.editor == nil, panel.morePage == nil, hit(more) === more else {
      throw DisplayFailure("保存后未直接返回可操作的主面板。")
    }
    try openDefaults(in: panel)
    let detachedMenu = panel.makeMenu(.profile)
    window.contentView = nil
    guard let fileItem = detachedMenu.items.firstIndex(where: { $0.title == "选取其他描述文件…" }) else {
      throw DisplayFailure("缺少选取颜色描述文件入口。")
    }
    detachedMenu.performActionForItem(at: fileItem)
    guard panel.window == nil, actions.count == 1, try id.startupStore.load() == saved else {
      throw DisplayFailure("窗口移除后残留菜单操作或默认值发生变化。")
    }
    print("Navigation OK · Home ↔ More ↔ Defaults · Esc, hit testing, scrolling, stale actions, save, detach")

    for i in 1...50 {
      weak var panelRef: DisplayPanel?
      weak var menuRef: NSMenu?
      weak var entryRef: NSMenuItem?
      weak var pageRef: MorePage?
      weak var rowRef: MoreRow?
      weak var editorRef: StartupEditor?
      try autoreleasepool {
        var events = 0
        let panel = DisplayPanel(model: model) { _ in events += 1 }
        panelRef = panel
        let resolutions = panel.makeMenu(.resolution)
        menuRef = resolutions
        entryRef = resolutions.items.first
        guard resolutions.items.filter({ $0.attributedTitle != nil }).count == AirProfile.commonSizes.count,
              panel.makeMenu(.rate).items.contains(where: { $0.state == .on }),
              panel.makeMenu(.profile).items.filter({ $0.state == .on }).count == 1 else {
          throw DisplayFailure("第 \(i) 轮菜单内容检查失败。")
        }
        resolutions.performActionForItem(at: 0)
        guard events == 1 else { throw DisplayFailure("菜单回调异常。") }
        let page = try openMore(in: panel)
        guard let row = page.item(withTitle: "默认设置"), let quit = page.items.last,
              quit.title == "退出 HiDPI", quit.isEnabled else {
          throw DisplayFailure("更多选项缺少默认设置或退出入口。")
        }
        pageRef = page
        rowRef = row
        try press(row)
        editorRef = panel.editor
        guard editorRef != nil, events == 1 else { throw DisplayFailure("编辑器意外发出显示命令。") }
      }
      guard panelRef == nil, menuRef == nil, entryRef == nil, editorRef == nil, pageRef == nil, rowRef == nil else {
        throw DisplayFailure("第 \(i) 轮释放失败，面板 \(panelRef != nil)，更多 \(pageRef != nil)，行 \(rowRef != nil)，编辑器 \(editorRef != nil)，菜单 \(menuRef != nil)，菜单项 \(entryRef != nil)。")
      }
    }
    guard id.available, DisplayCatalog.read(id.id) == mode, ColorProfileCatalog.current(displayID: id.id) == profile else {
      throw DisplayFailure("检查期间屏幕发生变化。")
    }
    print("50 cycles OK · panel, more page, row, draft, resolution menu and first item released · \(mode.title)")
  }

  /// 让第一次检查慢于第二次。返回上一级后，第一次结果不得修改后来打开的页面。
  @MainActor private static func checkAsyncStatus() throws {
    let first = DispatchSemaphore(value: 1)
    let started = DispatchSemaphore(value: 0)
    let resume = DispatchSemaphore(value: 0)
    let finished = DispatchSemaphore(value: 0)
    defer { resume.signal() }
    var model = PanelModel(display: nil, awake: false, login: false, pending: nil)
    model.liveStatus = {
      if first.wait(timeout: .now()) == .success {
        defer { first.signal() }
        started.signal()
        _ = resume.wait(timeout: .now() + 6)
        finished.signal()
        return .disabled
      }
      return MirrorStatus(.enabled, wallpaper: .repaired)
    }
    func waitFor(_ predicate: () -> Bool, _ message: String) throws {
      let deadline = ProcessInfo.processInfo.systemUptime + 3
      while !predicate() {
        guard ProcessInfo.processInfo.systemUptime < deadline else { throw DisplayFailure(message) }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
      }
    }
    var actions = [PanelAction]()
    let panel = DisplayPanel(model: model) { actions.append($0) }
    let window = NSWindow(contentRect: panel.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = panel
    let old = try openMore(in: panel)
    guard let loading = old.item(withTitle: "无头模式"), !loading.isEnabled,
          loading.option.subtitle == "正在读取状态…" else {
      throw DisplayFailure("状态读取完成前应说明进度且禁用无头模式。")
    }
    loading.sendAction(loading.action, to: loading.target)
    try waitFor({ started.wait(timeout: .now()) == .success }, "未启动后台状态检查。")
    try press(old.backButton)
    let current = try openMore(in: panel)
    guard let placeholder = current.item(withTitle: "无头模式"), !placeholder.isEnabled,
          let oldAbout = current.item(withTitle: "关于 HiDPI") else {
      throw DisplayFailure("重进更多选项时未单独读取状态。")
    }
    try waitFor({ current.item(withTitle: "无头模式")?.option.checked == true }, "第二次检查未更新当前页。")
    resume.signal()
    try waitFor({ finished.wait(timeout: .now()) == .success }, "第一次检查没有结束。")
    // 把后台操作返回之后排队的主线程回调也处理完，再检查当前页。
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    oldAbout.sendAction(oldAbout.action, to: oldAbout.target)
    guard panel.morePage === current, old.superview == nil, actions.isEmpty,
          let latest = current.item(withTitle: "无头模式"), latest.isEnabled, latest.option.checked,
          latest.option.subtitle?.contains(MirrorStatus.Wallpaper.repaired.summary) == true else {
      throw DisplayFailure("已离开页面的检查结果覆盖了当前页面，或旧行仍能响应操作。")
    }
    print("Async status OK · disabled placeholder, reopen, delayed old result and stale rows")
  }

  @MainActor static func checkRecoveryPage(_ screen: PanelModel.Screen) throws {
    var actions = [PanelAction]()
    var model = PanelModel(display: screen, awake: false, login: false,
                           pending: DesktopSize(1280, 720), pendingNeedsRetry: true)
    var state = MirrorStatus(.foreignAccount, wallpaper: .unknown)
    model.headlessStatus = { state }
    let view = DisplayPanel(model: model) { actions.append($0) }
    let failed = try openMore(in: view)
    guard let retry = failed.items.first(where: { $0.title.hasPrefix("重试预览 1280×720") }),
          let cancel = failed.item(withTitle: "取消等待 1280×720") else {
      throw DisplayFailure("预览未启动时应同时提供手动重试和取消等待。")
    }
    // 额外的恢复操作保证列表比视口高，即使机器上没有分辨率备份也能覆盖滚动路径。
    guard let last = failed.items.last, let scroll = last.enclosingScrollView,
          let document = scroll.documentView, document.bounds.height > scroll.contentSize.height,
          document.bounds.contains(last.frame), scroll.hasVerticalScroller else {
      throw DisplayFailure("恢复操作较多时无法滚动到列表末尾。")
    }
    try press(retry)
    try press(cancel)
    guard actions.count == 2, case .retryWaiting = actions.first, case .cancelWaiting = actions.last else {
      throw DisplayFailure("重试预览或取消等待的操作错误。")
    }
    actions.removeAll()
    try press(failed.backButton)
    model.pendingNeedsRetry = false
    if model.moreOptions(status: state).contains(where: { $0.title.hasPrefix("重试预览") }) {
      throw DisplayFailure("正常等待过程中不应提供失败重试。")
    }
    for (blocked, label) in [(MirrorStatus(.foreignAccount, wallpaper: .unknown), "其他账户"),
                             (MirrorStatus(.accountUnavailable, wallpaper: .unknown), "核对账户"),
                             (MirrorStatus(.conflict, wallpaper: .unknown), "注册项存在冲突")] {
      state = blocked
      let blockedPage = try openMore(in: view)
      guard let info = blockedPage.items.first(where: { $0.title.contains(label) }), !info.isEnabled,
            info.option.subtitle?.isEmpty == false,
            !blockedPage.items.contains(where: {
              if case .headless? = $0.option.action { return true }
              return false
            }) else { throw DisplayFailure("无法确认任务归属时应说明原因并禁用管理员操作。") }
      info.sendAction(info.action, to: info.target)
      guard actions.isEmpty else { throw DisplayFailure("禁用的状态行仍可执行操作。") }
      try press(blockedPage.backButton)
    }
    for (status, action) in [(MirrorStatus(.enabled, wallpaper: .notLoaded), "重新加载壁纸任务…"),
                             (MirrorStatus(.enabled, wallpaper: .failed), "重试壁纸检查…")] {
      state = status
      let page = try openMore(in: view)
      guard let recovery = page.item(withTitle: action), let toggle = page.item(withTitle: "无头模式"),
            toggle.option.checked, toggle.option.subtitle?.contains("登录壁纸 · \(status.wallpaper.summary)") == true else {
        throw DisplayFailure("未显示壁纸任务结果或恢复操作。")
      }
      try press(recovery)
      guard actions.count == 1, case .headless(true) = actions.first else {
        throw DisplayFailure("壁纸任务重试回调错误。")
      }
      actions.removeAll()
      try press(page.backButton)
    }
    state = MirrorStatus(.enabled, wallpaper: .repaired)
    let healthy = try openMore(in: view)
    guard let toggle = healthy.item(withTitle: "无头模式"), toggle.option.checked,
          toggle.option.subtitle?.contains("登录壁纸 · \(state.wallpaper.summary)") == true,
          !healthy.items.contains(where: { $0.title.hasPrefix("重试壁纸") || $0.title.hasPrefix("重新加载壁纸") }) else {
      throw DisplayFailure("壁纸任务正常后仍提示修复。")
    }
    print("Recovery page OK · preview retry and cancel · account conflicts · wallpaper status and recovery")
  }

  #if HIDPI_OFFLINE
  @MainActor static func checkScaleControls(_ shortcut: NSEvent) throws {
    let original = MockScreen.s
    let fixture = MockScreen()
    MockScreen.s = fixture
    defer {
      MockScreen.s = original
      precondition(fixture.logs.isEmpty, "Unexpected display write from scale controls")
    }
    var actions = [PanelAction]()
    func makePanel() throws -> DisplayPanel {
      let id = DisplayIdentity(fixture.mainID)
      guard let mode = DisplayCatalog.read(id.id), let color = ColorProfileCatalog.current(displayID: id.id) else {
        throw DisplayFailure("无法读取模拟外屏。")
      }
      let screen = PanelModel.Screen(name: "Fixture", identity: id, current: mode, profile: color)
      let model = PanelModel(display: screen, awake: false, login: false, pending: nil)
      return DisplayPanel(model: model) { actions.append($0) }
    }
    fixture.current = fixture.expanded.first { $0.ioDisplayModeID == 6 } // 3×
    let unusual = try makePanel()
    guard let density = unusual.subviews.first(where: { $0 is NSSwitch && $0.tag == 0 }) as? NSSwitch,
          !density.isEnabled, density.toolTip?.contains("非标准缩放") == true,
          !unusual.performKeyEquivalent(with: shortcut), unusual.editor == nil,
          unusual.model.display?.freshCatalog() == nil, actions.isEmpty else {
      throw DisplayFailure("非标准缩放仍允许切换档位或编辑默认设置。")
    }
    let page = try openMore(in: unusual)
    guard !page.items.contains(where: { $0.title == "默认设置" || $0.title.hasPrefix("切回") }) else {
      throw DisplayFailure("非标准缩放时额外开放了默认设置或切回操作。")
    }
    try press(page.backButton)
    for picker in [Picker.resolution, .rate] {
      let rows = unusual.makeMenu(picker).items
      guard rows.first?.title.contains("非标准缩放") == true,
            rows.filter(\.isEnabled).map(\.title) == ["重新检测显示器"] else {
        throw DisplayFailure("非标准缩放时应说明原因并允许重新检测。")
      }
    }
    unusual.makeMenu(.profile).performActionForItem(at: 0)
    guard actions.count == 1, case .profile(nil) = actions.first else {
      throw DisplayFailure("非标准缩放不应禁止颜色控制。")
    }
    actions.removeAll()

    // 1× 当前档位和 2× 可用档位刷新率不同，必须分别显示，不能混用像素数。
    fixture.current = fixture.original
    fixture.expanded.append(.init(51, 2560, 1440, 2, 60))
    let one = try makePanel()
    let selected = one.makeMenu(.resolution).items.first { $0.state == .on }
    guard let row = one.model.choices(.resolution).first(where: { $0.checked }),
          case .select(let currentTarget)? = row.action, !currentTarget.hiDPI, currentTarget.milliHz == 75000,
          let tip = row.tip, tip.hasPrefix("当前 1× 渲染 2560×1440 · 75 Hz\n"),
          tip.contains("可用 HiDPI 渲染 5120×2880 · 60 Hz"),
          selected?.toolTip == tip, selected?.accessibilityHelp() == tip, actions.isEmpty else {
      throw DisplayFailure("当前 1× 尺寸或提示与可用 2× 档位混淆。")
    }
    fixture.expanded.removeLast()

    // 1280×720 只有 2×，2560×1440 只有 1×，1600×900 则完全缺失。
    fixture.expanded.append(.init(50, 1280, 720, 2, 75))
    fixture.current = fixture.expanded.first { $0.ioDisplayModeID == 2 }
    let limited = try makePanel()
    let rows = limited.model.choices(.resolution)
    guard let normal = rows.first(where: { $0.title == "2560×1440" }),
          normal.detail == HiDPIAvailability.missing.rawValue, normal.tip?.contains("预览") == true,
          case .select(let mode)? = normal.action, !mode.hiDPI,
          let missing = rows.first(where: { $0.title == "1600×900" }),
          missing.detail == "补建 HiDPI…", missing.tip?.contains("授权") == true,
          case .add(let size)? = missing.action, size == DesktopSize(1600, 900) else {
      throw DisplayFailure("普通预览和补建档位必须可区分。")
    }
    guard limited.performKeyEquivalent(with: shortcut), limited.editor != nil,
          let toggle = limited.subviews.first(where: { $0 is NSSwitch && $0.tag == 0 }) as? NSSwitch else {
      throw DisplayFailure("无法编辑单一密度档位。")
    }
    for (title, tip) in [("1280×720", "此尺寸不支持 1×"), ("2560×1440", "此尺寸不支持 HiDPI")] {
      let menu = limited.makeMenu(.resolution)
      // AppKit 可能把制表符后的附加说明也放入菜单标题。
      guard let index = menu.items.firstIndex(where: { $0.title.components(separatedBy: "\t").first == title && $0.isEnabled }) else {
        throw DisplayFailure("缺少单一密度档位 \(title) · \(menu.items.map(\.title))")
      }
      menu.performActionForItem(at: index)
      if toggle.isEnabled {
        toggle.state = .off
        toggle.sendAction(toggle.action, to: toggle.target)
      }
      guard !toggle.isEnabled, toggle.toolTip == tip, toggle.accessibilityHelp() == tip,
            limited.editor?.canSave == true, actions.isEmpty else {
        throw DisplayFailure("单一密度开关的禁用提示不正确。")
      }
    }
    limited.setSaving(true)
    guard toggle.accessibilityHelp() == "正在保存…",
          limited.subviews.filter({ $0.accessibilityHelp() == "正在保存…" }).count >= 4 else {
      throw DisplayFailure("保存时的行和开关缺少辅助说明。")
    }
    limited.setSaving(false)
    guard toggle.accessibilityHelp() == "此尺寸不支持 HiDPI" else {
      throw DisplayFailure("保存后未恢复密度提示。")
    }

    fixture.current = fixture.original
    fixture.model = 0x1234
    let other = try makePanel()
    let label = "自定义 HiDPI…"
    guard !other.makeMenu(.resolution).items.contains(where: { $0.title == label }),
          let unavailable = other.model.choices(.resolution).first(where: { $0.title == "1600×900" }),
          unavailable.detail == "不可用", unavailable.action == nil else {
      throw DisplayFailure("其他外屏没有非常用档位时不应提供补建入口。")
    }
    fixture.expanded.append(.init(49, 1720, 720, 2, 75))
    let extra = other.makeMenu(.resolution)
    guard let index = extra.items.firstIndex(where: { $0.title == label && $0.isEnabled }),
          let catalog = other.model.display?.freshCatalog(), !catalog.screen.supportsStartup,
          let target = catalog.choices(DesktopSize(1720, 720)).first,
          PreviewRequest(catalog, target: target).canStart(in: catalog) else {
      throw DisplayFailure("其他主屏应仅允许预览已有的非常用 HiDPI 档位。")
    }
    for row in other.model.choices(.resolution) {
      if case .add? = row.action { throw DisplayFailure("其他主屏不应显示补建操作。") }
    }
    extra.performActionForItem(at: index)
    guard actions.count == 1, case .custom = actions.first else { throw DisplayFailure("自定义入口回调错误。") }

    // 当前模式仍可读，但两个列表都缺少对应句柄。句柄恢复后，重新打开菜单即应恢复。
    fixture.expanded.removeAll { $0 === fixture.original }
    fixture.ordinary.removeAll { $0 === fixture.original }
    guard other.model.display?.freshCatalog() == nil,
          case .refresh? = other.model.choices(.resolution).first?.action,
          other.makeMenu(.profile).items.first?.isEnabled == true else {
      throw DisplayFailure("模式列表不完整时应暂停换档并保留颜色控制。")
    }
    fixture.ordinary.append(fixture.original)
    guard other.makeMenu(.resolution).items.contains(where: { $0.title == label }) else {
      throw DisplayFailure("模式列表恢复后未重新开放已有档位。")
    }
    print("Scale controls OK · nonstandard readout, colors, existing 2× only, transient missing mode")
  }

  @MainActor static func checkColorDrafts(_ catalog: DisplayCatalog, screen: PanelModel.Screen) throws {
    let p3 = DisplayColor.directory + "/Display P3.icc"
    func saved(_ color: StartupColor) -> StartupDefaults {
      StartupDefaults(size: catalog.current.size, hiDPI: true, milliHz: nil, color: color)
    }
    for color in [StartupColor.system, .file(p3)] {
      let editor = StartupEditor(catalog: catalog, profile: nil, saved: saved(color), login: true)
      let choices = editor.choices(.profile)
      guard !editor.canSave, editor.hint.contains("颜色读取失败"),
            choices.filter(\.checked).count == 1, choices.first(where: { $0.checked })?.action == nil,
            choices.filter({ $0.action != nil }).map(\.title) == ["不更改颜色"] else {
        throw DisplayFailure("读取颜色失败时仍可写颜色或丢失已保存的选择。")
      }
      guard editor.beginFileCheck() == nil else { throw DisplayFailure("颜色不可读时不应加载文件。") }
      editor.change(.rate(60000))
      guard editor.draft.color == color, !editor.canSave else {
        throw DisplayFailure("文件选择或刷新率更新绕过了颜色读取检查。")
      }
      editor.change(.profile(.unchanged))
      guard editor.canSave else { throw DisplayFailure("颜色读取失败不应阻止单独保存显示模式。") }
      editor.change(.current)
      guard editor.draft.color == .unchanged, editor.canSave else {
        throw DisplayFailure("颜色未知时“使用当前设置”不应推断系统默认颜色。")
      }
    }
    let customOnly = DisplayColor(factory: nil, custom: p3)
    let unavailable = PanelModel.profileOptions(customOnly, name: screen.name, saved: .system)
    let loaded = PanelModel.profileOptions(DisplayColor(factory: "/fixture/factory.icc", custom: p3),
                                           name: screen.name, saved: .system)
    guard let missing = unavailable.first, missing.isDefault, missing.title.contains("重新检测"),
          case .refresh? = missing.action, case .profile(nil)? = loaded.first?.action,
          case .profile(let activePath)? = unavailable.first(where: { $0.checked })?.action, activePath == p3 else {
      throw DisplayFailure("系统默认颜色缺失时应保留当前颜色，并在重新检测后恢复可用选项。")
    }
    let partial = StartupEditor(catalog: catalog, profile: customOnly,
                                saved: saved(.system), login: true)
    guard !partial.canSave, partial.hint.contains("系统默认颜色不可用") else {
      throw DisplayFailure("缺少工厂颜色记录时不应允许在当前档位重置颜色。")
    }
    partial.change(.rate(60000))
    guard partial.canSave, partial.hint.contains("预览") else {
      throw DisplayFailure("不同档位应在预览后重新读取工厂颜色。")
    }
    partial.change(.current)
    guard partial.canSave, partial.draft.color == .file(p3) else {
      throw DisplayFailure("工厂颜色记录缺失不应阻止保留当前自定颜色。")
    }
    let first = "/fixture/a/Display P3.icc", second = "/fixture/b/Display P3.icc"
    let active = DisplayColor(factory: nil, custom: first)
    let panel = PanelModel.Screen(name: screen.name, identity: screen.identity,
                                  current: screen.current, profile: active)
    let original = saved(.file(second))
    let editor = StartupEditor(catalog: catalog, profile: active, saved: original, login: true)
    let selected = editor.profileName
    let rows = editor.choices(.profile)
    guard panel.profileName == "自定 · Display P3", original.summary.contains(panel.profileName),
          selected != panel.profileName, selected != "Display P3",
          rows.first(where: { $0.checked })?.title == selected,
          rows.first(where: { $0.checked })?.tip == second,
          rows.first(where: { $0.title == panel.profileName })?.tip == first else {
      throw DisplayFailure("同名自定文件与内置颜色无法区分。")
    }
    editor.change(.current)
    guard editor.profileName == panel.profileName else { throw DisplayFailure("主面板和草稿颜色名称不同。") }
    guard let cancelled = editor.beginFileCheck() else { throw DisplayFailure("未能开始颜色检查。") }
    editor.change(.profile(.unchanged))
    guard !editor.finishFileCheck(cancelled, path: p3, valid: true), editor.draft.color == .unchanged,
          let earlier = editor.beginFileCheck(), let latest = editor.beginFileCheck(),
          !editor.finishFileCheck(earlier, path: first, valid: false), !editor.canSave,
          editor.finishFileCheck(latest, path: p3, valid: ColorProfileCatalog.verified(p3)) else {
      throw DisplayFailure("被替换的文件检查意外改变了草稿。")
    }
    guard editor.canSave, editor.profileName == "Display P3", editor.draft.color == .file(p3) else {
      throw DisplayFailure("内置 Display P3 名称或选择错误。")
    }
    print("Color drafts OK · unreadable selection, mode-only save, duplicate names, built-in Display P3")
  }
  #endif

  @MainActor private static func checkCustomPrompt(_ catalog: DisplayCatalog) throws {
    let prompt = CustomResolutionPrompt(catalog)
    prompt.alert.layout()
    let next = prompt.alert.buttons[0]
    let hint = prompt.hint
    guard next.keyEquivalent == "\r", prompt.alert.buttons[1].keyEquivalent == "\u{1b}",
          !prompt.input.frame.intersects(hint.frame),
          prompt.alert.window.initialFirstResponder === prompt.input else {
      throw DisplayFailure("自定义尺寸输入框布局或键盘焦点错误。")
    }
    func check(_ text: String, _ action: String?, _ expected: String) throws {
      prompt.input.stringValue = text
      prompt.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: prompt.input))
      guard next.isEnabled == (action != nil), next.title == (action ?? "继续"),
            next.accessibilityHelp() == hint.stringValue, hint.stringValue.contains(expected),
            hint.intrinsicContentSize.width <= hint.frame.width,
            prompt.input.accessibilityHelp() == hint.stringValue else {
        throw DisplayFailure("自定义尺寸提示错误：\(text) \(hint.stringValue)")
      }
    }
    for raw in ["", "720", "1920×", "1920x1080x2", "0*900", "-10x720", "\(Int.max)X360"] {
      try check(raw, nil, "正整数")
    }
    #if HIDPI_OFFLINE
    try check("1920×1080", nil, "当前")
    for separator in ["×", "X", "x", "*", "＊", "Ｘ"] {
      try check(" 1600 \(separator) 900 ", "预览", "3200×1800")
    }
    try check("2240×1260", "继续…", "补建")
    try check("9999x1000", nil, "范围")
    #endif
    print("Custom input OK · inline validation, focus, sizing, no writes")
  }
}
