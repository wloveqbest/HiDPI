import AppKit
import HiDPICore
import QuartzCore

/// Exercise real AppKit objects with no app delegate and no system-setting callbacks.
@main struct PanelLifecycle {
  @MainActor static func main() {
    do { try check() } catch { print(error.localizedDescription); exit(1) }
  }
  @MainActor static func check() throws {
    _ = NSApplication.shared
    let original = "1920×1080 HiDPI · 75 Hz"
    let target = "2048×1152 HiDPI · 59.94 Hz"
    for startup in [false, true] {
      let confirmation = PreviewConfirmation(initial: original, target: target, forStartup: startup)
      let alert = confirmation.alert
      alert.layout()
      guard PreviewConfirmation.seconds == 15, let label = alert.accessoryView as? NSTextField,
            label.stringValue == "15 秒后自动恢复", label.alignment == .center,
            !label.isEditable, label.subviews.isEmpty, label.frame.height <= 22,
            alert.informativeText.contains(original), alert.informativeText.contains(target),
            alert.informativeText.contains("默认设置") == startup,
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
    #if HIDPI_OFFLINE
    guard catalog.availability(of: catalog.quickMode(DesktopSize(1280, 720))) == .native,
          catalog.availability(of: mode) == .scaled,
          catalog.choices(mode.size).map(\.milliHz) == [75000, 60000, 59940, 0] else {
      throw DisplayFailure("模拟屏幕的原生模式、缩放或刷新率异常。")
    }
    let sample = StartupEditor(catalog: catalog, profile: profile, saved: .standard, login: true)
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
            panel.bounds.size == NSSize(width: 248, height: 208),
            originalControls.allSatisfy({ $0.0.superview === panel && $0.0.frame == $0.1 }),
            !NSApp.windows.contains(where: { $0.isVisible && !windows.contains(ObjectIdentifier($0)) }) else {
        throw DisplayFailure("默认设置必须复用原位置和控件。")
      }
      try checkControls(in: panel, switches: panel.editor == nil ? 3 : 1)
      let pixels = panel.renderSizeFrame
      let text = NSAttributedString(string: "3840×2160", attributes: [.font: NSFont.systemFont(ofSize: 11)])
      guard let density = panel.subviews.first(where: { $0 is NSSwitch && $0.tag == 0 }),
            pixels.width >= ceil(text.size().width), pixels.maxX + 4 <= density.frame.minX else {
        throw DisplayFailure("渲染尺寸与 HiDPI 开关间距不足。")
      }
    }
    try checkPosition()
    let waitingModel = PanelModel(display: nil, awake: false, login: true, pending: nil, headlessStatus: { .enabled })
    let waiting = DisplayPanel(model: waitingModel) { actions.append($0) }
    guard waiting.bounds.size == NSSize(width: 248, height: 98),
          waiting.subviews.filter({ $0 is NSButton && !$0.isHidden }).count == 1,
          !waiting.makeMenu(.more).items.contains(where: { $0.title == "默认设置" }),
          [Picker.resolution, .rate, .profile].allSatisfy({ waiting.makeMenu($0).items.isEmpty }) else {
      throw DisplayFailure("等待外接屏时的布局或菜单不正确。")
    }
    try checkControls(in: waiting, switches: 2)
    for view in [panel, waiting] {
      let menu = view.makeMenu(.more)
      let enabled = view === waiting
      let items = menu.items.indices.filter { menu.items[$0].title == "无头模式" }
      guard items.count == 1, let toggle = items.first, menu.items[toggle].isEnabled,
            menu.item(withTitle: "更新镜像助手…") == nil,
            menu.items[toggle].state == (enabled ? .on : .off),
            menu.items[toggle].toolTip?.contains("管理员") == true else {
        throw DisplayFailure("无头模式菜单状态或授权说明有误。")
      }
      menu.performActionForItem(at: toggle)
      guard actions.count == 1, case .headless(let requested) = actions.first, requested != enabled,
            view.makeMenu(.more).item(withTitle: "无头模式")?.state == (enabled ? .on : .off) else {
        throw DisplayFailure("无头模式操作错误，或授权成功前已更改勾选状态。")
      }
      actions.removeAll()
      let about = menu.items.indices.filter { menu.items[$0].attributedTitle?.string == "关于 HiDPI\tv\(hidpiVersion)" }
      guard about.count == 1, let index = about.first, menu.items[index].toolTip == hidpiRelease,
            menu.items.last?.title == "退出 HiDPI" else { throw DisplayFailure("关于菜单的版本号或位置不正确。") }
      menu.performActionForItem(at: index)
      guard actions.count == 1, case .about = actions.first else { throw DisplayFailure("关于菜单操作错误。") }
      actions.removeAll()
    }
    var outdated = waitingModel
    var reads = 0
    outdated.headlessStatus = { reads += 1; return .updateAvailable }
    let previous = DisplayPanel(model: outdated) { actions.append($0) }
    guard reads == 0 else { throw DisplayFailure("未打开菜单时不应读取助手。") }
    let upgrades = previous.makeMenu(.more)
    guard reads == 1, upgrades.item(withTitle: "无头模式")?.state == .on,
          let upgrade = upgrades.items.firstIndex(where: { $0.title == "更新镜像助手…" && $0.isEnabled }),
          let disable = upgrades.items.firstIndex(where: { $0.title == "无头模式" && $0.isEnabled }) else {
      throw DisplayFailure("旧版助手应保留勾选和单独的更新入口。")
    }
    upgrades.performActionForItem(at: upgrade)
    upgrades.performActionForItem(at: disable)
    guard actions.count == 2, case .headless(true) = actions.first, case .headless(false) = actions.last else {
      throw DisplayFailure("更新与关闭镜像助手的操作错误。")
    }
    actions.removeAll()
    var incomplete = waitingModel
    incomplete.headlessStatus = { .incomplete }
    let damaged = DisplayPanel(model: incomplete) { actions.append($0) }
    let repair = damaged.makeMenu(.more)
    guard repair.item(withTitle: "无头模式") == nil,
          let fix = repair.items.firstIndex(where: { $0.title == "修复无头模式…" }),
          let remove = repair.items.firstIndex(where: { $0.title == "移除登录前注册项…" }) else {
      throw DisplayFailure("助手缺失时应提供修复和移除入口。")
    }
    repair.performActionForItem(at: fix)
    repair.performActionForItem(at: remove)
    guard actions.count == 2, case .headless(true) = actions.first, case .headless(false) = actions.last else {
      throw DisplayFailure("助手修复和移除请求错误。")
    }
    actions.removeAll()
    print("Headless menu OK · lazy check · enable, update, repair and remove · no optimistic checkmark")
    func button(_ title: String) throws -> NSButton {
      guard let b = panel.subviews.compactMap({ $0 as? NSButton }).first(where: { $0.title == title && !$0.isHidden })
        else { throw DisplayFailure("缺少按钮 \(title)") }
      return b
    }
    func click(_ title: String) throws {
      let b = try button(title)
      guard b.isEnabled, b.sendAction(b.action, to: b.target) else { throw DisplayFailure("操作失败 \(title)") }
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
    func openDefaults(in view: DisplayPanel) throws {
      guard !view.subviews.compactMap({ $0 as? NSButton }).contains(where: { $0.title == "默认设置" }) else {
        throw DisplayFailure("主面板不应有单独的默认设置按钮。")
      }
      let menu = view.makeMenu(.more)
      let entries = menu.items.indices.filter { menu.items[$0].title == "默认设置" }
      guard entries.count == 1, let index = entries.first, menu.items[index].isEnabled,
            menu.items[index].keyEquivalent == ",",
            menu.items[index].keyEquivalentModifierMask == .command else {
        throw DisplayFailure("更多菜单必须恰好有一个可用的默认设置入口。")
      }
      menu.performActionForItem(at: index)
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
    let more = panel.subviews.first { $0.accessibilityLabel() == "更多选项" }
    let checkFocus = more?.acceptsFirstResponder == true && window.makeFirstResponder(more) && window.firstResponder === more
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
          panel.editor == nil, case .endEditing = actions.first, actions.count == 1 else {
      throw DisplayFailure("快捷键打开后无法原位返回。")
    }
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
    print("Menu OK · local Command-comma, inline cancel, rate order, stale colors")
    try openDefaults(in: panel)
    try checkPosition()
    guard panel.editor?.draft == saved, actions.isEmpty else { throw DisplayFailure("默认设置回显错误。") }
    panel.chooseFile("/dev/null")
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
    panel.chooseFile(DisplayColor.directory + "/Display P3.icc")
    guard panel.editor?.canSave == true, actions.isEmpty else {
      throw DisplayFailure("更正颜色文件后仍不能保存。")
    }
    panel.chooseFile("/dev/null")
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
    panel.chooseFile("/dev/null")
    try click("恢复初始值")
    guard panel.editor?.draft == .standard, try button("保存").isEnabled else {
      throw DisplayFailure("恢复初始值后仍有文件错误。")
    }
    panel.chooseFile("/dev/null")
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
          panel.subviews.count == originalControls.count else { throw DisplayFailure("未能原位取消。") }
    actions.removeAll()
    try openDefaults(in: panel)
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
    panel.finishEditing(updated: model)
    guard panel.subviews.compactMap({ $0 as? NSControl }).allSatisfy(\.isEnabled) else {
      throw DisplayFailure("保存后控件未恢复。")
    }
    print("About menu OK · \(hidpiRelease) · connected and waiting · saving locks draft")
    print("Editor keyboard OK · Esc · keypad Enter · held Return · stale draft menu · focus \(checkFocus ? "returned" : "unavailable")")
    try checkPosition()
    let invalid = StartupDefaults(size: mode.size, hiDPI: mode.hiDPI, milliHz: 12345, color: .system)
    let missing = StartupEditor(catalog: catalog, profile: profile, saved: invalid, login: false)
    guard missing.draft == invalid, !missing.canSave, try id.startupStore.load() == saved else {
      throw DisplayFailure("不支持的刷新率或草稿隔离检查失败。")
    }
    print("Inline editor OK · 248×208 · waiting 248×98 · controls in bounds, no overlaps · More menu only, three menus, density, cancel, save · no writes")

    // Exercise the on-screen path without activating the app or intercepting clicks.
    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    func checkSlide(_ side: CATransitionSubtype, duration: CFTimeInterval, reversing: Bool = false) throws {
      try checkPosition()
      let animation = panel.layer?.animation(forKey: kCATransition)
      if reduced {
        guard animation == nil else { throw DisplayFailure("减少动态效果时仍有过渡。") }
      } else {
        guard let push = animation as? CATransition, push.type == .push,
              push.subtype == side, push.isRemovedOnCompletion, push.endProgress == 1,
              push.duration > 0, push.duration <= duration,
              reversing ? (push.startProgress > 0 && push.startProgress < 1 && push.duration < duration)
                        : (push.startProgress == 0 && abs(push.duration - duration) < 0.001) else {
          throw DisplayFailure("默认设置滑动方向、进度或时长不正确。")
        }
      }
    }
    func settle() throws {
      window.displayIfNeeded()
      CATransaction.flush()
      let deadline = Date(timeIntervalSinceNow: 1)
      while panel.layer?.animation(forKey: kCATransition) != nil && deadline.timeIntervalSinceNow > 0 {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
      }
      guard panel.layer?.animation(forKey: kCATransition) == nil else {
        throw DisplayFailure("滑动结束后未清理动画。")
      }
      try checkPosition()
    }
    func hit(_ control: NSView) -> NSView? {
      let center = NSPoint(x: control.frame.midX, y: control.frame.midY)
      return panel.hitTest(panel.convert(center, to: panel.superview))
    }
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.animationBehavior = .none
    window.orderFront(nil)
    guard window.isVisible else { throw DisplayFailure("测试窗口未进入显示状态。") }
    window.displayIfNeeded()
    CATransaction.flush()
    actions.removeAll()
    try openDefaults(in: panel)
    try checkSlide(.fromRight, duration: 0.28)
    if !reduced {
      guard hit(try button("保存")) === panel else { throw DisplayFailure("滑动时可以误点保存。") }
      guard let density = panel.subviews.first(where: { $0 is NSSwitch && $0.tag == 0 }) as? NSSwitch
        else { throw DisplayFailure("HiDPI 开关缺失。") }
      let state = density.state
      density.state = state == .on ? .off : .on
      density.sendAction(density.action, to: density.target)
      try click("恢复初始值")
      try click("保存")
      guard panel.performKeyEquivalent(with: enter), actions.isEmpty,
            density.state == state, panel.editor?.draft == saved else {
        throw DisplayFailure("进场期间不应改变草稿或保存。")
      }
    }
    window.displayIfNeeded()
    CATransaction.flush()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
    panel.cancelOperation(nil)
    try checkSlide(.fromLeft, duration: 0.25, reversing: true)
    guard actions.count == 1, case .endEditing = actions.first, panel.editor == nil else {
      throw DisplayFailure("过渡中取消失败。")
    }
    try settle()
    actions.removeAll()
    try openDefaults(in: panel)
    try checkSlide(.fromRight, duration: 0.28)
    try settle()
    let save = try button("保存")
    guard hit(save) === save else { throw DisplayFailure("滑动结束后保存按钮不可点击。") }
    try click("使用当前设置")
    guard panel.performKeyEquivalent(with: enter), actions.count == 1,
          case .saveDefaults(let request) = actions.first, request == initial else {
      throw DisplayFailure("过渡中保存回调异常。")
    }
    panel.setSaving(true)
    panel.finishEditing(updated: model)
    try checkSlide(.fromLeft, duration: 0.25)
    if !reduced, let login = panel.subviews.compactMap({ $0 as? NSSwitch }).last,
       hit(login) !== panel {
      throw DisplayFailure("返回期间可以误点开机自启。")
    }
    if !reduced, let login = panel.subviews.compactMap({ $0 as? NSSwitch }).last {
      login.state = .off
      login.sendAction(login.action, to: login.target)
      guard login.state == .on, actions.count == 1 else { throw DisplayFailure("返回时意外关闭自启。") }
    }
    try settle()
    guard panel.editor == nil, panel.subviews.count == originalControls.count else {
      throw DisplayFailure("返回后编辑器未清理。")
    }
    try openDefaults(in: panel)
    try settle()
    try click("取消")
    try checkSlide(.fromLeft, duration: 0.25)
    try settle()
    guard actions.count == 2, case .endEditing = actions.last else { throw DisplayFailure("取消失败。") }
    try openDefaults(in: panel)
    try checkSlide(.fromRight, duration: 0.28)
    let detachedMenu = panel.makeMenu(.profile)
    let root = panel.layer
    window.contentView = nil
    guard let fileItem = detachedMenu.items.firstIndex(where: { $0.title == "选取其他描述文件…" }) else {
      throw DisplayFailure("缺少选取颜色描述文件入口。")
    }
    detachedMenu.performActionForItem(at: fileItem)
    guard root?.animation(forKey: kCATransition) == nil, panel.window == nil,
          actions.count == 2, try id.startupStore.load() == saved else {
      throw DisplayFailure("关闭时过渡未清理或默认值发生变化。")
    }
    window.orderOut(nil)
    print("Transition OK · \(reduced ? "reduced motion" : "push right to left and back") · Esc reversal, hit testing, save, cancel, detach · no writes")

    for i in 1...50 {
      weak var panelRef: DisplayPanel?
      weak var menuRef: NSMenu?
      weak var entryRef: NSMenuItem?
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
              panel.makeMenu(.profile).items.filter({ $0.state == .on }).count == 1,
              let quit = panel.makeMenu(.more).items.last, quit.isEnabled else {
          throw DisplayFailure("第 \(i) 轮菜单内容检查失败。")
        }
        resolutions.performActionForItem(at: 0)
        guard events == 1 else { throw DisplayFailure("菜单回调异常。") }
        try openDefaults(in: panel)
        editorRef = panel.editor
        guard editorRef != nil, events == 1 else { throw DisplayFailure("编辑器意外发出显示命令。") }
      }
      guard panelRef == nil && menuRef == nil && entryRef == nil && editorRef == nil else {
        throw DisplayFailure("第 \(i) 轮释放失败，面板 \(panelRef != nil)，菜单 \(menuRef != nil)，菜单项 \(entryRef != nil)。")
      }
    }
    guard id.available, DisplayCatalog.read(id.id) == mode, ColorProfileCatalog.current(displayID: id.id) == profile else {
      throw DisplayFailure("检查期间屏幕发生变化。")
    }
    print("50 cycles OK · panel, draft, resolution menu and first item released · \(mode.title)")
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
          !unusual.makeMenu(.more).items.contains(where: { $0.title == "默认设置" || $0.title.hasPrefix("切回") }),
          unusual.model.display?.freshCatalog() == nil, actions.isEmpty else {
      throw DisplayFailure("非标准缩放仍允许切换档位或编辑默认设置。")
    }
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

    // One 2×-only size, one 1×-only size, and no 1600×900 mode at all.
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
      // NSMenuItem.title can include the attributed detail after the tab.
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

    // Keep the current mode readable while its handle disappears from both
    // lists. Reopening the menu after it returns must recover without a restart.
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
      editor.chooseFile(p3)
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
    let partial = StartupEditor(catalog: catalog, profile: DisplayColor(factory: nil, custom: p3),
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
    editor.chooseFile(p3)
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
    guard prompt.alert.buttons[1].keyEquivalent == "\u{1b}",
          !prompt.input.frame.intersects(hint.frame),
          prompt.alert.window.initialFirstResponder === prompt.input else {
      throw DisplayFailure("自定义尺寸输入框布局或键盘焦点错误。")
    }
    func check(_ text: String, _ enabled: Bool, _ expected: String) throws {
      prompt.input.stringValue = text
      prompt.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: prompt.input))
      guard next.isEnabled == enabled, hint.stringValue.contains(expected),
            hint.intrinsicContentSize.width <= hint.frame.width,
            prompt.input.accessibilityHelp() == hint.stringValue else {
        throw DisplayFailure("自定义尺寸提示错误：\(text) \(hint.stringValue)")
      }
    }
    for raw in ["", "720", "1920×", "1920x1080x2", "0*900", "-10x720", "\(Int.max)X360"] {
      try check(raw, false, "正整数")
    }
    #if HIDPI_OFFLINE
    try check("1920×1080", false, "当前")
    for separator in ["×", "X", "x", "*", "＊", "Ｘ"] {
      try check(" 1600 \(separator) 900 ", true, "3200×1800")
    }
    try check("2240×1260", true, "补建")
    try check("9999x1000", false, "范围")
    #endif
    print("Custom input OK · inline validation, focus, sizing, no writes")
  }
}
