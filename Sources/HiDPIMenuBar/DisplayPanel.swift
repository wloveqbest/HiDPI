import AppKit
import HiDPICore

@MainActor final class DisplayPanel: NSView, PanelSurface {
  private(set) var model: PanelModel
  private(set) var editor: StartupEditor?
  private var editControls: [NSButton] = []
  private weak var trackingMenu: NSMenu?
  private var menuRevision: UInt = 0
  private var selection: PanelAction?
  private weak var previousFocus: NSControl?
  private var saving = false
  private var switches: [NSSwitch] { subviews.compactMap { $0 as? NSSwitch } }
  private let perform: (PanelAction) -> Void
  override var isFlipped: Bool { true }
  private(set) var morePage: MorePage?
  private var statusTask: Task<Void, Never>?
  private var returnToMore = false
  private var saveError: String?
  private var hint: String? { saving ? "正在保存…" : (saveError ?? editor?.hint) }

  private func switchY(_ index: Int) -> CGFloat {
    guard model.display != nil else { return Layout.bottom + (CGFloat(index) + 0.5) * Layout.row }
    if index == 0 { return Layout.picker(3).midY }
    return Layout.bottom + Layout.row * (CGFloat(index) - 0.5)
  }
  // 系统开关尺寸随 SDK 变化，渲染尺寸文字须让出整个点击区域。
  var renderSizeFrame: NSRect {
    guard model.display != nil, let toggle = switches.first(where: { $0.tag == 0 }) else { return .zero }
    let start: CGFloat = 118
    return NSRect(x: start, y: Layout.picker(3).minY,
                  width: max(0, toggle.frame.minX - 4 - start), height: Layout.row)
  }
  private var toggles: [(name: String, symbol: String, value: Bool, action: (Bool) -> PanelAction)] {
    var result = [("保持屏幕常亮", "sun.max", model.awake, PanelAction.awake),
                  ("开机自启", "power", model.login, PanelAction.login)]
    if let screen = model.display {
      result.insert(("启用 HiDPI", "square.stack.3d.up", screen.current.hiDPI, PanelAction.density), at: 0)
    }
    return result
  }

  init(model: PanelModel, perform: @escaping (PanelAction) -> Void) {
    self.model = model
    self.perform = perform
    super.init(frame: NSRect(origin: .zero, size: Layout.size))
    wantsLayer = true
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    updateAccessibility()
    addPicker(.more, frame: NSRect(x: Layout.width - 40, y: 6, width: 32, height: 32), title: "更多选项")
    if let d = model.display {
      addPicker(.resolution, frame: Layout.picker(0), title: "分辨率，\(d.current.size)")
      addPicker(.rate, frame: Layout.picker(1), title: "刷新率，\(d.current.rateText)")
      addPicker(.profile, frame: Layout.picker(2), title: "颜色描述文件，\(d.profileName)")
    }
    for (i, entry) in toggles.enumerated() {
      let control = NSSwitch()
      control.controlSize = .small
      control.sizeToFit()
      control.setFrameOrigin(NSPoint(x: Layout.width - 15 - control.frame.width,
        y: (switchY(i) - control.frame.height / 2).rounded()))
      control.state = entry.value ? .on : .off
      control.tag = i
      control.target = self
      control.action = #selector(toggle(_:))
      control.setAccessibilityLabel(entry.name)
      switch entry.action(entry.value) {
      case .login: control.toolTip = "登录此账户时自动打开 HiDPI"
      case .awake: control.toolTip = "HiDPI 运行时防止屏幕自动休眠"
      default:
        if let d = model.display { updateDensity(control, current: d.current) }
      }
      control.setAccessibilityHelp(control.toolTip)
      addSubview(control)
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  private func updateAccessibility() {
    let name = model.display?.name ?? "未检测到外接主屏，请连接显示器并将它设为主屏幕"
    setAccessibilityLabel(morePage != nil ? "更多选项" : editor == nil ? name : "\(name) 默认设置")
    setAccessibilityHelp(hint)
    toolTip = saveError
  }

  private func addPicker(_ picker: Picker, frame: NSRect, title: String) {
    let b = PickerButton(picker, frame: frame, name: title)
    b.toolTip = picker == .more ? "更多选项 · \(hidpiRelease)" : title
    if picker == .more { b.setAccessibilityHelp(hidpiRelease) }
    b.target = self
    b.action = #selector(pick(_:))
    addSubview(b)
  }

  // 在同一扇弹出窗口中换页。先停用旧页面，再渲染目标页，避免旧画面快照与透明背景叠加。
  func showMore() {
    guard morePage == nil, editor == nil, !saving, trackingMenu == nil else { return }
    menuRevision &+= 1
    let revision = menuRevision
    let focused = window?.firstResponder as? NSControl
    for control in subviews { control.isHidden = true }
    let read = model.liveStatus
    let sections = model.moreSections()
    let page = MorePage(options: sections.options(status: read == nil ? model.headlessStatus() : nil),
      back: { [weak self] in
        guard let self, self.menuRevision == revision else { return }
        self.leaveMore()
      }, select: { [weak self] action in
        guard let self, self.menuRevision == revision else { return }
        self.route(action)
      })
    morePage = page
    addSubview(page)
    refreshPage()
    if focused != nil { window?.makeFirstResponder(page.backButton) }
    guard let read else { return }
    statusTask = Task { @MainActor [weak self, weak page] in
      let status = await Task.detached(priority: .userInitiated) { read() }.value
      guard !Task.isCancelled, let self, let page, self.morePage === page,
            self.menuRevision == revision else { return }
      page.update(sections.options(status: status))
    }
  }

  private func leaveMore() {
    guard let page = morePage else { return }
    menuRevision &+= 1
    statusTask?.cancel()
    statusTask = nil
    let focused = (window?.firstResponder as? NSView)?.isDescendant(of: page) == true
    page.removeFromSuperview()
    morePage = nil
    for control in subviews { control.isHidden = false }
    refreshPage()
    if focused, let button = subviews.first(where: { ($0 as? PickerButton)?.picker == .more }) {
      window?.makeFirstResponder(button)
    }
  }

  private func refreshPage() {
    updateAccessibility()
    window?.recalculateKeyViewLoop()
    needsDisplay = true
    NSAccessibility.post(element: self, notification: .layoutChanged)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil {
      menuRevision &+= 1
      selection = nil
      trackingMenu?.cancelTrackingWithoutAnimation()
      previousFocus = nil
      statusTask?.cancel()
    }
    super.viewWillMove(toWindow: newWindow)
  }

  // 打开编辑页前重新核对主屏、档位和颜色。草稿只在编辑期间存在。
  private func beginEditingDefaults() {
    guard editor == nil, !saving, let d = model.display else { return }
    guard d.identity.supportsStartup, let catalog = d.freshCatalog(),
          ColorProfileCatalog.current(displayID: d.identity.id) == d.profile else { perform(.refresh); return }
    returnToMore = morePage != nil
    leaveMore()
    // 只恢复面板内已有的键盘焦点，鼠标进入编辑页时不主动抢焦点。
    if let focus = window?.firstResponder as? NSControl, focus.superview === self {
      previousFocus = focus
    }
    editor = StartupEditor(catalog: catalog, profile: d.profile, saved: d.saved ?? .standard, login: model.login)
    for control in switches where control.tag != 0 { control.isHidden = true }
    let controls: [(String, NSRect, Selector)] = [
      ("取消", NSRect(x: 7, y: 6, width: 56, height: 32), #selector(cancelDraft)),
      ("保存", NSRect(x: Layout.width - 68, y: 8, width: 58, height: 28), #selector(saveDraft)),
      ("使用当前设置", NSRect(x: Layout.inset, y: 209, width: bounds.midX - Layout.inset, height: 35), #selector(useCurrent)),
      ("恢复初始值", NSRect(x: bounds.midX, y: 209, width: bounds.midX - Layout.inset, height: 35), #selector(useStandard))
    ]
    for (title, rect, action) in controls {
      let button = NSButton(title: title, target: self, action: action)
      button.controlSize = action == #selector(saveDraft) ? .regular : .small
      if action == #selector(saveDraft) {
        button.bezelStyle = .rounded
        button.bezelColor = .controlAccentColor
        button.keyEquivalent = "\r"
        button.toolTip = "保存并应用"
      } else {
        let cancel = action == #selector(cancelDraft)
        if cancel {
          button.keyEquivalent = "\u{1b}"
        } else {
          let symbol = action == #selector(useCurrent) ? "display" : "arrow.counterclockwise"
          button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
          button.imagePosition = .imageLeading
          button.imageHugsTitle = true
        }
        button.isBordered = false
        button.attributedTitle = NSAttributedString(string: title, attributes: [
          .font: NSFont.systemFont(ofSize: cancel ? 13 : 12.5, weight: .medium),
          .foregroundColor: NSColor.labelColor
        ])
      }
      button.frame = rect
      editControls.append(button)
      addSubview(button)
    }
    refreshControls()
    window?.recalculateKeyViewLoop()
    if let previousFocus, previousFocus.isHidden || !previousFocus.isEnabled,
       let first = subviews.first(where: { ($0 as? PickerButton)?.picker == .resolution }),
       first.acceptsFirstResponder {
      window?.makeFirstResponder(first)
    }
    NSAccessibility.post(element: self, notification: .layoutChanged)
  }

  @objc private func useCurrent() { route(.draft(.current)) }
  @objc private func useStandard() { route(.draft(.standard)) }
  @objc private func cancelDraft() {
    guard editor != nil, !saving, trackingMenu == nil else { return }
    let back = returnToMore
    finishEditing()
    if back { showMore() }
    perform(.endEditing)
  }
  override func cancelOperation(_ sender: Any?) {
    if morePage != nil { leaveMore() }
    else if editor != nil { cancelDraft() }
    else { super.cancelOperation(sender) }
  }
  // 快捷键仅在当前弹出面板内响应。
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown, trackingMenu == nil else { return false }
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if event.charactersIgnoringModifiers == ",", modifiers == .command,
       model.display?.current.isStandardScale == true, model.display?.identity.supportsStartup == true {
      if !event.isARepeat, editor == nil { route(.editDefaults) }
      return true
    }
    if morePage != nil, modifiers.isEmpty, event.charactersIgnoringModifiers == "\u{1b}" {
      if !event.isARepeat { leaveMore() }
      return true
    }
    // 长按回车选中菜单项后，重复事件不能顺带保存。保存过程中也要接住 Esc。
    if editor != nil, modifiers.isEmpty {
      switch event.charactersIgnoringModifiers {
      case "\r", "\u{3}":
        if !event.isARepeat { saveDraft() }
        return true
      case "\u{1b}":
        if !event.isARepeat { cancelDraft() }
        return true
      default: break
      }
    }
    return super.performKeyEquivalent(with: event)
  }
  @objc private func saveDraft() {
    guard trackingMenu == nil, !saving, let editor, editor.canSave else { return }
    perform(.saveDefaults(editor.draft))
  }

  func validateFile(_ path: String) {
    guard !saving, let editor, let check = editor.beginFileCheck() else { return }
    saveError = nil
    refreshControls()
    Task { @MainActor [weak self, weak editor] in
      let valid = await ColorProfileCatalog.verifiedAsync(path)
      guard let self, let editor, self.editor === editor,
            editor.finishFileCheck(check, path: path, valid: valid) else { return }
      self.refreshControls()
    }
  }

  func showSaveError(_ message: String) {
    guard editor != nil else { return }
    saveError = message
    setSaving(false)
    NSAccessibility.post(element: self, notification: .layoutChanged)
  }

  func setSaving(_ value: Bool) {
    if value { saveError = nil }
    saving = value
    for case let control as NSControl in subviews { control.isEnabled = !value }
    refreshControls()
  }

  func finishEditing(updated: PanelModel? = nil) {
    let leavingEditor = editor != nil
    saveError = nil
    returnToMore = false
    if let updated { model = updated }
    editor = nil
    for button in editControls {
      button.isEnabled = false
      button.target = nil
      button.action = nil
      button.removeFromSuperview()
    }
    editControls.removeAll()
    let entries = toggles
    for control in switches {
      control.isHidden = false
      if updated != nil, entries.indices.contains(control.tag) {
        control.state = entries[control.tag].value ? .on : .off
      }
    }
    setSaving(false)
    if leavingEditor {
      window?.recalculateKeyViewLoop()
      if let previousFocus, previousFocus.isEnabled, previousFocus.acceptsFirstResponder {
        window?.makeFirstResponder(previousFocus)
      }
      previousFocus = nil
      NSAccessibility.post(element: self, notification: .layoutChanged)
    }
  }

  private func updateDensity(_ control: NSSwitch, current: AirMode) {
    control.isEnabled = !saving && current.isStandardScale && (editor?.densityEnabled ?? true)
    if let editor {
      let draft = editor.draft
      control.state = draft.hiDPI ? .on : .off
      if saving { control.toolTip = "正在保存…" }
      else if !editor.densityEnabled {
        control.toolTip = draft.hiDPI ? "此尺寸不支持 1×" : "此尺寸不支持 HiDPI"
      } else { control.toolTip = "渲染 \(draft.hiDPI ? draft.size.doubled : draft.size)" }
    } else {
      control.state = current.hiDPI ? .on : .off
      control.toolTip = current.isStandardScale ? "当前渲染 \(current.pixels)"
        : "非标准缩放，当前渲染 \(current.pixels)。请先在系统设置中切换到 1× 或 2×。"
    }
    control.setAccessibilityHelp(control.toolTip)
  }

  private func refreshControls() {
    // 每次修改草稿都使旧菜单失效，即使两份草稿的值恰好相同。
    menuRevision &+= 1
    updateAccessibility()
    guard let d = model.display else { return }
    let size = editor?.draft.size ?? d.current.size
    if let density = switches.first(where: { $0.tag == 0 }) {
      updateDensity(density, current: d.current)
    }
    if let editor, let save = editControls.first(where: { $0.action == #selector(saveDraft) }) {
      save.isEnabled = editor.canSave && !saving
      save.toolTip = saving ? "正在保存…" : (editor.canSave ? "保存并应用" : editor.hint)
      save.setAccessibilityHelp(hint)
    }
    for case let b as PickerButton in subviews {
      let label: String
      switch b.picker {
      case .more: b.isHidden = editor != nil; continue
      case .resolution: label = "分辨率，\(size)"
      case .rate: label = "刷新率，\(editor?.rateText ?? d.current.rateText)"
      case .profile: label = "颜色描述文件，\(editor?.profileName ?? d.profileName)"
      }
      b.toolTip = saving ? "正在保存…" : label
      b.setAccessibilityLabel(label)
      b.setAccessibilityHelp(saving ? "正在保存…" : nil)
    }
    needsDisplay = true
  }

  private func route(_ action: PanelAction) {
    guard !saving else { return }
    if trackingMenu != nil { selection = action; return }
    switch action {
    case .editDefaults: beginEditingDefaults()
    case .draft(let change):
      guard let editor else { return }
      saveError = nil
      editor.change(change)
      refreshControls()
    case .chooseDraftFile:
      if editor != nil { perform(action) }
    default:
      if editor == nil { perform(action) }
    }
  }

  @objc private func toggle(_ sender: NSSwitch) {
    let entry = toggles[sender.tag]
    // 辅助功能可以直接调用控件。离开页面后忽略隐藏开关的动作，并恢复其真实状态。
    guard !saving, morePage == nil, !sender.isHidden, sender.isEnabled else {
      let value = sender.tag == 0 ? (editor?.draft.hiDPI ?? entry.value) : entry.value
      sender.state = value ? .on : .off
      return
    }
    if editor != nil {
      if sender.tag == 0 { route(.draft(.density(sender.state == .on))) }
      return
    }
    let action = entry.action(sender.state == .on)
    switch action {
    case .awake(let value): model.awake = value
    case .login(let value): model.login = value
    default: break
    }
    perform(action)
  }

  func makeMenu(_ picker: Picker) -> NSMenu {
    let revision = menuRevision
    guard picker != .more, morePage == nil else { return NSMenu() }
    return .panelChoices(editor?.choices(picker) ?? model.choices(picker)) { [weak self] action in
      guard let self, self.menuRevision == revision else { return }
      self.route(action)
    }
  }

  @objc private func pick(_ sender: PickerButton) {
    guard !saving, morePage == nil, trackingMenu == nil, sender.isEnabled, !sender.isHidden else { return }
    if sender.picker == .more { showMore(); return }
    let revision = menuRevision
    let menu = makeMenu(sender.picker)
    let x = max(Layout.inset, sender.frame.maxX - menu.size.width)
    let checked = menu.items.first(where: { $0.state == .on })
    trackingMenu = menu
    selection = nil
    // 原生选择菜单与当前值对齐。没有选中项时从行下方展开。
    let anchor = NSPoint(x: x, y: checked == nil ? sender.frame.maxY : sender.frame.minY)
    menu.popUp(positioning: checked, at: anchor, in: self)
    trackingMenu = nil
    let action = selection
    selection = nil
    if let action, revision == menuRevision, window?.isVisible == true { route(action) }
  }

  // 静态行共用绘制过程，开关、按钮与键盘焦点由 AppKit 处理。
  override func draw(_ dirtyRect: NSRect) {
    let primary: NSColor = .labelColor
    let rowText: NSColor = saving ? .disabledControlTextColor : primary
    let rowDetail: NSColor = saving ? .disabledControlTextColor : secondary
    let symbol = saving ? NSColor.disabledControlTextColor : symbolColor
    let accent = NSColor.controlAccentColor

    // 使用系统弹出面板材质。离屏预览、增强对比度或减少透明度时使用实色。
    let solid = contrast || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
      || window?.isVisible != true
    let backdrop = dark ? NSColor.windowBackgroundColor
      : NSColor(srgbRed: 0.928, green: 0.935, blue: 0.95, alpha: 1)
    backdrop.withAlphaComponent(solid ? 1 : 0.56).setFill()
    bounds.fill(using: .copy)
    guard morePage == nil else { return }

    let headerY = Layout.header / 2
    if editor == nil {
      let tile = NSBezierPath(roundedRect: NSRect(x: 14, y: 9, width: 26, height: 26), xRadius: 7, yRadius: 7)
      accent.setFill()
      tile.fill()
      if !contrast {
        NSGradient(starting: .white.withAlphaComponent(0.24), ending: .black.withAlphaComponent(0.08))?
          .draw(in: tile, angle: 90)
      }
      icon("display", Layout.symbol, headerY, size: 13, color: .white, weight: .semibold)
      let center = Layout.width - 24
      NSColor.labelColor.withAlphaComponent(dark ? 0.11 : 0.07).setFill()
      NSBezierPath(ovalIn: NSRect(x: center - 10, y: headerY - 10, width: 20, height: 20)).fill()
      icon("ellipsis", center, headerY, size: 11, color: .labelColor, weight: .bold)
      if let d = model.display {
        line(d.name, 50, headerY, 128, size: 14, weight: .semibold)
        line("外接主屏", 180, headerY, 60,
             size: 12, color: secondary, align: .right)
      } else {
        line("HiDPI", 50, headerY, 164, size: 14, weight: .semibold)
        icon("display", bounds.midX, 78, size: 26, color: secondary)
        line("未检测到外接主屏", 0, 114, bounds.width, size: 14, weight: .semibold, align: .center)
        line("请连接显示器，并将它设为主屏幕", 0, 136, bounds.width, size: 12, color: secondary, align: .center)
      }
    } else {
      line("默认设置", 60, headerY, Layout.width - 120, size: 14, weight: .semibold, align: .center)
    }

    if let d = model.display {
      group(Layout.group(Layout.header, rows: 4), rows: 4)
      let rows = [("分辨率", (editor?.draft.size ?? d.current.size).description, "aspectratio"),
                  ("刷新率", editor?.rateText ?? d.current.rateText, "arrow.triangle.2.circlepath"),
                  ("颜色描述文件", editor?.profileName ?? d.profileName, "paintpalette")]
      for (index, row) in rows.enumerated() {
        let y = Layout.picker(index).midY
        icon(row.2, Layout.symbol, y, size: 13, color: symbol)
        line(row.0, Layout.text, y, 82, color: rowText)
        line(row.1, 128, y, 118, weight: .medium, color: rowText, align: .right)
        icon("chevron.up.chevron.down", 261, y, size: 9, color: symbol, weight: .semibold)
      }
      let pixels = editor.map { $0.draft.hiDPI ? $0.draft.size.doubled.description : "1×" }
      let current = d.current.hiDPI ? d.current.pixels.description : d.current.scaleLabel
      let frame = renderSizeFrame
      line(pixels ?? current, frame.minX, frame.midY, frame.width,
           size: 11.5, color: rowDetail, align: .right)
    }
    if let editor {
      let warning = !saving && !editor.isCheckingFile && (!editor.canSave || saveError != nil)
      line(hint ?? "", Layout.inset, 190, Layout.width - 2 * Layout.inset,
           size: 11.5, weight: warning ? .medium : .regular,
           color: warning ? (dark ? .systemOrange : .labelColor) : secondary, align: .center)
      group(NSRect(x: Layout.inset, y: 209, width: Layout.width - 2 * Layout.inset, height: 35), rows: 1)
      divider.setFill()
      NSRect(x: bounds.midX, y: 218, width: pixel, height: 17).fill()
    } else {
      group(Layout.group(Layout.bottom, rows: 2), rows: 2)
    }
    for (index, item) in toggles.enumerated() where editor == nil || index == 0 {
      icon(item.symbol, Layout.symbol, switchY(index), size: 13, color: symbol)
      line(item.name, Layout.text, switchY(index), model.display != nil && index == 0 ? 76 : 160, color: rowText)
    }
  }
}
