import AppKit
import HiDPICore
import QuartzCore

private final class MenuChoice: NSMenuItem {
  var callback: (() -> Void)?
  @objc func choose() { callback?() }
}

/// Transparent buttons preserve tab navigation and a full-row hit target.
/// Labels and background are drawn once by the containing view.
private final class PickerButton: NSButton {
  let picker: Picker
  init(_ picker: Picker, frame: NSRect, name: String) {
    self.picker = picker
    super.init(frame: frame)
    title = ""
    isBordered = false
    setAccessibilityLabel(name)
  }
  required init?(coder: NSCoder) { fatalError() }
  private var hoverArea: NSTrackingArea?
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard hoverArea == nil else { return }
    let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                              owner: self, userInfo: nil)
    addTrackingArea(area)
    hoverArea = area
  }
  private var hovered = false
  override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
  override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
  override func viewDidHide() {
    super.viewDidHide()
    hovered = false
    needsDisplay = true
  }
  override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 2, dy: 1) }
  override func drawFocusRingMask() {
    NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 7, yRadius: 7).fill()
  }
  override func draw(_ dirtyRect: NSRect) {
    if isEnabled && (hovered || isHighlighted) {
      NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.11 : 0.055).setFill()
      let radius: CGFloat = picker == .more ? 11 : 7
      NSBezierPath(roundedRect: bounds.insetBy(dx: picker == .more ? 3 : 2, dy: picker == .more ? 3 : 1),
                   xRadius: radius, yRadius: radius).fill()
    }
  }
}

@MainActor final class DisplayPanel: NSView {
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
  // A four-row display group and a two-row utility group. Drawing and hit
  // targets share the same geometry, including the disconnected state.
  private enum Layout {
    static let width: CGFloat = 248
    static let inset: CGFloat = 8
    static let header: CGFloat = 38
    static let row: CGFloat = 26
    static let gap: CGFloat = 6
    static let bottom = header + row * 4 + gap
    static let symbol: CGFloat = 24
    static let text: CGFloat = 38
    static let trailing: CGFloat = width - 19
    static func size(connected: Bool) -> NSSize {
      NSSize(width: width, height: (connected ? bottom : header) + row * 2 + inset)
    }
    static func group(_ top: CGFloat, rows: Int) -> NSRect {
      NSRect(x: inset, y: top, width: width - 2 * inset, height: CGFloat(rows) * row)
    }
    static func picker(_ index: Int) -> NSRect {
      group(header + CGFloat(index) * row, rows: 1)
    }
  }
  private func switchY(_ index: Int) -> CGFloat {
    guard model.display != nil else { return Layout.picker(index).midY }
    if index == 0 { return Layout.picker(3).midY }
    return Layout.bottom + Layout.row * (CGFloat(index) - 0.5)
  }
  // NSSwitch.sizeToFit() varies with the linked SDK. Always leave room for
  // the native switch, including its transparent hit area.
  var renderSizeFrame: NSRect {
    guard model.display != nil, let toggle = switches.first(where: { $0.tag == 0 }) else { return .zero }
    let start: CGFloat = 102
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
    super.init(frame: NSRect(origin: .zero, size: Layout.size(connected: model.display != nil)))
    wantsLayer = true
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    updateAccessibility()
    addPicker(.more, frame: NSRect(x: Layout.width - 36, y: 5, width: 28, height: 28), title: "更多选项")
    if let d = model.display {
      addPicker(.resolution, frame: Layout.picker(0), title: "分辨率，\(d.current.size)")
      addPicker(.rate, frame: Layout.picker(1), title: "刷新率，\(d.current.rateText)")
      addPicker(.profile, frame: Layout.picker(2), title: "颜色描述文件，\(d.profileName)")
    }
    for (i, entry) in toggles.enumerated() {
      let control = NSSwitch()
      control.controlSize = .small
      control.sizeToFit()
      control.setFrameOrigin(NSPoint(x: Layout.width - 13 - control.frame.width,
        y: (switchY(i) - control.frame.height / 2).rounded()))
      control.state = entry.value ? .on : .off
      control.tag = i
      control.target = self
      control.action = #selector(toggle(_:))
      control.setAccessibilityLabel(entry.name)
      if i == 0, let d = model.display {
        updateDensity(control, current: d.current)
      }
      addSubview(control)
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  private func updateAccessibility() {
    let name = model.display?.name ?? "请连接外屏并设为主屏"
    setAccessibilityLabel(editor == nil ? name : "\(name) 默认设置")
    setAccessibilityHelp(saving ? "正在保存…" : editor?.hint)
  }

  private func addPicker(_ picker: Picker, frame: NSRect, title: String) {
    let b = PickerButton(picker, frame: frame, name: title)
    b.toolTip = picker == .more ? "更多选项 · \(hidpiRelease)" : title
    if picker == .more { b.setAccessibilityHelp(hidpiRelease) }
    b.target = self
    b.action = #selector(pick(_:))
    addSubview(b)
  }

  private var slide: CATransition? {
    guard let animation = layer?.animation(forKey: kCATransition) as? CATransition,
          animation.type == .push else { return nil }
    return animation
  }

  // AppKit hit-tests the destination frames while Core Animation is still
  // sliding the old page away. Keep the overlapping controls out of reach.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    return slide == nil ? hit : self
  }

  // Move the whole page, including the native buttons, inside the popover.
  private func transitionToEditor(_ entering: Bool) {
    guard let layer else { return }
    guard window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
      layer.removeAnimation(forKey: kCATransition)
      return
    }
    let push = CATransition()
    push.type = .push
    push.subtype = entering ? .fromRight : .fromLeft
    push.duration = entering ? 0.28 : 0.25
    push.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
    // Quadratic ease-out. The fraction still to travel is (1 - t)².
    push.timingFunction = CAMediaTimingFunction(controlPoints: 1/3, 2/3, 2/3, 1)
    if let old = slide, old.subtype != push.subtype, old.duration > 0 {
      // Esc can reverse a partial push. Start where the two pages meet now.
      let elapsed = (push.beginTime - old.beginTime) / old.duration
      let left = 1 - min(1, max(0, elapsed))
      let start = (1 - Double(old.startProgress)) * left * left
      layer.removeAnimation(forKey: kCATransition)
      guard (1 - start) * bounds.width >= 1 else { return }
      push.startProgress = Float(start)
      push.duration *= (1 - start).squareRoot()
    }
    layer.add(push, forKey: kCATransition)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil {
      menuRevision &+= 1
      selection = nil
      trackingMenu?.cancelTrackingWithoutAnimation()
      previousFocus = nil
      layer?.removeAnimation(forKey: kCATransition)
    }
    super.viewWillMove(toWindow: newWindow)
  }

  // Keep the same popover, view, three picker buttons and density switch.
  // The other two switches stay hidden, preserving any just-toggled state.
  private func beginEditingDefaults() {
    guard editor == nil, !saving, let d = model.display else { return }
    guard d.identity.supportsStartup, let catalog = d.freshCatalog(),
          ColorProfileCatalog.current(displayID: d.identity.id) == d.profile else { perform(.refresh); return }
    // Keep keyboard navigation inside the visible page without taking focus
    // from the window when the user opened the editor with the mouse.
    if let focus = window?.firstResponder as? NSControl, focus.superview === self {
      previousFocus = focus
    }
    editor = StartupEditor(catalog: catalog, profile: d.profile, saved: d.saved ?? .standard, login: model.login)
    for control in switches where control.tag != 0 { control.isHidden = true }
    let controls: [(String, NSRect, Selector)] = [
      ("取消", NSRect(x: 7, y: 5, width: 48, height: 28), #selector(cancelDraft)),
      ("保存", NSRect(x: 186, y: 5, width: 56, height: 28), #selector(saveDraft)),
      ("使用当前设置", NSRect(x: 8, y: 173, width: 116, height: 27), #selector(useCurrent)),
      ("恢复初始值", NSRect(x: 124, y: 173, width: 116, height: 27), #selector(useStandard))
    ]
    for (title, rect, action) in controls {
      let button = NSButton(title: title, target: self, action: action)
      button.controlSize = .small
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
          .font: NSFont.systemFont(ofSize: cancel ? 12.5 : 12, weight: .medium),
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
    transitionToEditor(true)
  }

  @objc private func useCurrent() { route(.draft(.current)) }
  @objc private func useStandard() { route(.draft(.standard)) }
  @objc private func cancelDraft() {
    guard editor != nil, !saving, trackingMenu == nil else { return }
    finishEditing()
    perform(.endEditing)
  }
  override func cancelOperation(_ sender: Any?) {
    if editor != nil { cancelDraft() } else { super.cancelOperation(sender) }
  }
  // Respond only while this popover has focus. Never register a global shortcut.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard event.type == .keyDown, trackingMenu == nil else { return false }
    let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
    if event.charactersIgnoringModifiers == ",", modifiers == .command,
       model.display?.current.isStandardScale == true, model.display?.identity.supportsStartup == true {
      if !event.isARepeat, editor == nil { route(.editDefaults) }
      return true
    }
    // Holding Return to pick a menu item must never save the draft as the
    // menu closes. Consume Escape while saving so the popover stays in place.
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
    guard slide == nil, trackingMenu == nil, !saving, let editor, editor.canSave else { return }
    perform(.saveDefaults(editor.draft))
  }

  func chooseFile(_ path: String) {
    editor?.chooseFile(path)
    refreshControls()
  }

  func setSaving(_ value: Bool) {
    saving = value
    for case let control as NSControl in subviews { control.isEnabled = !value }
    refreshControls()
  }

  func finishEditing(updated: PanelModel? = nil) {
    let leavingEditor = editor != nil
    if let updated { model = updated }
    editor = nil
    editControls.forEach { $0.removeFromSuperview() }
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
      transitionToEditor(false)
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
    // A menu is a snapshot. A late selection from an older draft must not
    // edit a new draft, including when both happen to have the same values.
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
      save.setAccessibilityHelp(saving ? "正在保存…" : editor.hint)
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
    guard !saving, slide == nil else { return }
    if trackingMenu != nil { selection = action; return }
    switch action {
    case .editDefaults: beginEditingDefaults()
    case .draft(let change):
      guard let editor else { return }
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
    // Keyboard and accessibility actions can bypass hitTest during a push.
    guard !saving, slide == nil, !sender.isHidden, sender.isEnabled else {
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
    let menu = NSMenu()
    menu.autoenablesItems = false
    for option in editor?.choices(picker) ?? model.choices(picker) {
      if option.title.isEmpty {
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        continue
      }
      let item = MenuChoice(title: option.title, action: #selector(MenuChoice.choose), keyEquivalent: "")
      if option.detail != nil || option.isDefault {
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: 190)]
        let title = NSMutableAttributedString(string: option.title,
          attributes: [.font: NSFont.menuFont(ofSize: 13), .paragraphStyle: style])
        if option.isDefault {
          let suffix = (option.title as NSString).range(of: Option.defaultMark, options: .backwards)
          title.addAttributes([.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor],
                              range: suffix)
        }
        if let detail = option.detail {
          title.append(NSAttributedString(string: "\t" + detail, attributes: [
            .font: NSFont.menuFont(ofSize: 12), .paragraphStyle: style,
            .foregroundColor: NSColor.secondaryLabelColor]))
        }
        item.attributedTitle = title
        item.setAccessibilityLabel([option.title, option.detail].compactMap { $0 }.joined(separator: "，"))
      }
      if picker == .more, let symbol = option.action?.menuSymbol {
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
      }
      if case .editDefaults? = option.action {
        item.keyEquivalent = ","
        item.keyEquivalentModifierMask = .command
      }
      item.toolTip = option.tip
      if let tip = option.tip { item.setAccessibilityHelp(tip) }
      item.state = option.checked ? .on : .off
      if let action = option.action {
        item.target = item
        item.callback = { [weak self] in
          guard let self, self.menuRevision == revision else { return }
          self.route(action)
        }
      } else { item.isEnabled = false }
      menu.addItem(item)
    }
    return menu
  }

  @objc private func pick(_ sender: PickerButton) {
    guard !saving, slide == nil, trackingMenu == nil, sender.isEnabled, !sender.isHidden else { return }
    let revision = menuRevision
    let menu = makeMenu(sender.picker)
    // The more button is only 28 pt wide. Anchor its menu to the panel,
    // so the trailing edges line up and the menu opens below the header.
    let x = max(Layout.inset, sender.frame.maxX - menu.size.width)
    let checked = sender.picker == .more ? nil : menu.items.first(where: { $0.state == .on })
    trackingMenu = menu
    selection = nil
    // Pop-up choices open on the current value. The more menu drops down.
    let anchor = NSPoint(x: x, y: checked == nil ? sender.frame.maxY : sender.frame.minY)
    menu.popUp(positioning: checked, at: anchor, in: self)
    trackingMenu = nil
    let action = selection
    selection = nil
    if let action, revision == menuRevision, window?.isVisible == true { route(action) }
  }

  // Draw the rows in one pass and let AppKit handle the interactive controls.
  override func draw(_ dirtyRect: NSRect) {
    let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    let primary: NSColor = dark ? .white : .black
    let secondary: NSColor = contrast ? .labelColor : primary.withAlphaComponent(dark ? 0.75 : 0.65)
    let rowText: NSColor = saving ? .disabledControlTextColor : primary
    let rowDetail: NSColor = saving ? .disabledControlTextColor : secondary
    let accent = NSColor.controlAccentColor
    let pixel = 1 / (window?.backingScaleFactor ?? 2)
    let divider = primary.withAlphaComponent(contrast ? 0.40 : (dark ? 0.14 : 0.10))

    func line(_ value: String, _ x: CGFloat, _ mid: CGFloat, _ width: CGFloat,
              size: CGFloat = 12.5, weight: NSFont.Weight = .regular,
              color: NSColor = .labelColor, align: NSTextAlignment = .left) {
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byTruncatingTail
      style.alignment = align
      let label = NSAttributedString(string: value, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: style])
      let h = ceil(label.size().height)
      label.draw(in: NSRect(x: x, y: (mid - h / 2).rounded(), width: width, height: h))
    }
    func icon(_ name: String, _ x: CGFloat, _ mid: CGFloat, size: CGFloat, color: NSColor,
              weight: NSFont.Weight = .medium) {
      let style = NSImage.SymbolConfiguration(pointSize: size, weight: weight)
        .applying(.init(paletteColors: [color]))
      guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(style) else { return }
      let rect = NSRect(x: (x - symbol.size.width / 2).rounded(), y: (mid - symbol.size.height / 2).rounded(),
                        width: symbol.size.width, height: symbol.size.height)
      symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    func group(_ rect: NSRect, rows: Int) {
      let surface = NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12)
      NSColor.white.withAlphaComponent(dark ? 0.085 : 0.90).setFill()
      surface.fill()
      let edge = dark ? NSColor.white : NSColor.black
      edge.withAlphaComponent(contrast ? 0.45 : (dark ? 0.12 : 0.08)).setStroke()
      surface.lineWidth = contrast ? 1 : pixel
      surface.stroke()
      divider.setFill()
      for i in 1..<rows {
        NSRect(x: Layout.text, y: rect.minY + CGFloat(i) * Layout.row,
               width: Layout.trailing - Layout.text, height: pixel).fill()
      }
    }

    // Use the popover's existing material. A detached preview needs a solid backdrop.
    let solid = contrast || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
      || window?.isVisible != true
    // Some AppKit appearances use pure white for the window and the group.
    let backdrop = dark ? NSColor.windowBackgroundColor
      : NSColor(srgbRed: 0.928, green: 0.935, blue: 0.95, alpha: 1)
    backdrop.withAlphaComponent(solid ? 1 : 0.56).setFill()
    bounds.fill(using: .copy)

    let headerY = Layout.header / 2
    if editor == nil {
      let tile = NSBezierPath(roundedRect: NSRect(x: 12, y: 7, width: 24, height: 24), xRadius: 7, yRadius: 7)
      accent.setFill()
      tile.fill()
      if !contrast {
        NSGradient(starting: .white.withAlphaComponent(0.24), ending: .black.withAlphaComponent(0.08))?
          .draw(in: tile, angle: 90)
      }
      icon("display", Layout.symbol, headerY, size: 12, color: .white, weight: .semibold)
      let center = Layout.width - 22
      NSColor.labelColor.withAlphaComponent(dark ? 0.11 : 0.07).setFill()
      NSBezierPath(ovalIn: NSRect(x: center - 10, y: headerY - 10, width: 20, height: 20)).fill()
      icon("ellipsis", center, headerY, size: 11, color: .labelColor, weight: .bold)
      if let d = model.display {
        line(d.name, 44, headerY, 102, size: 13.5, weight: .semibold)
        line("外接主屏", 148, headerY, 60,
             size: 11, color: secondary, align: .right)
      } else {
        line("请连接外屏并设为主屏", 44, headerY, 164, size: 13, weight: .medium)
      }
    } else {
      line("默认设置", 60, headerY, Layout.width - 120, size: 13.5, weight: .semibold, align: .center)
    }

    if let d = model.display {
      group(Layout.group(Layout.header, rows: 4), rows: 4)
      let rows = [("分辨率", (editor?.draft.size ?? d.current.size).description, "aspectratio"),
                  ("刷新率", editor?.rateText ?? d.current.rateText, "arrow.triangle.2.circlepath"),
                  ("颜色描述文件", editor?.profileName ?? d.profileName, "paintpalette")]
      for (index, row) in rows.enumerated() {
        let y = Layout.picker(index).midY
        icon(row.2, Layout.symbol, y, size: 12, color: rowDetail)
        line(row.0, Layout.text, y, 78, color: rowText)
        line(row.1, 118, y, 96, weight: .medium, color: rowText, align: .right)
        icon("chevron.up.chevron.down", 225, y, size: 8.5, color: rowDetail, weight: .semibold)
      }
      let pixels = editor.map { $0.draft.hiDPI ? $0.draft.size.doubled.description : "1×" }
      let current = d.current.hiDPI ? d.current.pixels.description : d.current.scaleLabel
      let frame = renderSizeFrame
      line(pixels ?? current, frame.minX, frame.midY, frame.width,
           size: 11, color: rowDetail, align: .right)
    }
    if let editor {
      line(saving ? "正在保存…" : editor.hint, Layout.inset, 158, Layout.width - 2 * Layout.inset,
           size: 11.5, weight: editor.canSave ? .regular : .medium,
           color: editor.canSave ? secondary : (dark ? .systemOrange : .labelColor), align: .center)
      group(NSRect(x: Layout.inset, y: 173, width: Layout.width - 2 * Layout.inset, height: 27), rows: 1)
      divider.setFill()
      NSRect(x: bounds.midX, y: 179, width: pixel, height: 15).fill()
    } else {
      group(Layout.group(model.display == nil ? Layout.header : Layout.bottom, rows: 2), rows: 2)
    }
    for (index, item) in toggles.enumerated() where editor == nil || index == 0 {
      icon(item.symbol, Layout.symbol, switchY(index), size: 12, color: rowDetail)
      line(item.name, Layout.text, switchY(index), index == 0 ? 83 : 150, color: rowText)
    }
  }
}
