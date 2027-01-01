import AppKit
import HiDPICore

@MainActor final class MoreRow: PanelButton, PanelSurface {
  let option: Option
  private let select: (PanelAction) -> Void
  private var toggle: NSSwitch?
  override var isFlipped: Bool { true }

  init(_ option: Option, frame: NSRect, select: @escaping (PanelAction) -> Void) {
    self.option = option
    self.select = select
    super.init(frame: frame)
    title = option.title
    isBordered = false
    target = self
    action = #selector(activateRow)
    isEnabled = option.action != nil
    toolTip = option.tip ?? option.subtitle
    setAccessibilityLabel([title, option.subtitle, option.detail].compactMap { $0 }.joined(separator: "，"))
    setAccessibilityHelp(option.tip)
    if case .editDefaults? = option.action {
      setAccessibilityHelp([option.tip, "快捷键 ⌘,"].compactMap { $0 }.joined(separator: "，"))
    }
    if case .headless? = option.action, option.subtitle != nil {
      let control = NSSwitch()
      control.controlSize = .small
      control.sizeToFit()
      control.setFrameOrigin(NSPoint(x: bounds.width - 5 - control.frame.width,
                                     y: ((bounds.height - control.frame.height) / 2).rounded()))
      control.state = option.checked ? .on : .off
      control.target = self
      control.action = #selector(activateRow)
      control.toolTip = option.tip
      // 读屏与 Tab 只访问整行一次。开关仍可直接点击，授权完成前继续显示已核实的状态。
      control.setAccessibilityElement(false)
      control.refusesFirstResponder = true
      setAccessibilityRole(.checkBox)
      setAccessibilityValue(option.checked ? 1 : 0)
      addSubview(control)
      toggle = control
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  @objc private func activateRow() {
    toggle?.state = option.checked ? .on : .off
    if isEnabled, let action = option.action { select(action) }
  }
  override func draw(_ dirtyRect: NSRect) {
    drawHighlight(in: bounds.insetBy(dx: 2, dy: 1))
    let x = Layout.text - Layout.inset
    let y = bounds.midY
    let symbol = option.action?.menuSymbol ?? "rectangle.on.rectangle"
    icon(symbol, Layout.symbol - Layout.inset, y, size: 13, color: isEnabled ? symbolColor : secondary)
    var end = (toggle?.frame.minX ?? bounds.maxX) - 10
    if case .editDefaults? = option.action {
      icon("chevron.right", end - 6, y, size: 10, color: symbolColor, weight: .semibold)
      line("⌘,", end - 52, y, 32, size: 12, color: secondary, align: .right)
      end -= 54
    } else if let detail = option.detail {
      line(detail, end - 84, y, 80, size: 12, color: secondary, align: .right)
      end -= 86
    }
    line(title, x, option.subtitle == nil ? y : y - 8, end - x)
    if let subtitle = option.subtitle {
      line(subtitle, x, y + 9, end - x, size: 11.5, color: secondary)
    }
  }
}

@MainActor private final class MoreList: NSView, PanelSurface {
  override var isFlipped: Bool { true }
  var groups: [NSRect] = []
  var separators: [CGFloat] = []
  override func draw(_ dirtyRect: NSRect) {
    for rect in groups { group(rect) }
    divider.setFill()
    for y in separators {
      NSRect(x: Layout.text, y: y, width: Layout.trailing - Layout.text, height: pixel).fill()
    }
  }
}

/// 固定页头。仅在有待处理、修复或还原等额外操作时滚动列表。
@MainActor final class MorePage: NSView, PanelSurface {
  override var isFlipped: Bool { true }
  let backButton = NSButton(title: "返回", target: nil, action: nil)
  private(set) var items: [MoreRow] = []
  private let scroll = NSScrollView()
  private let list = MoreList()
  private let back: () -> Void
  private let select: (PanelAction) -> Void
  private var revision = 0

  init(options: [Option], back: @escaping () -> Void, select: @escaping (PanelAction) -> Void) {
    self.back = back
    self.select = select
    super.init(frame: NSRect(origin: .zero, size: Layout.size))
    backButton.isBordered = false
    backButton.target = self
    backButton.action = #selector(goBack)
    backButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
    backButton.imagePosition = .imageLeading
    backButton.imageHugsTitle = true
    backButton.contentTintColor = .controlAccentColor
    backButton.frame = NSRect(x: 5, y: 6, width: 66, height: 32)
    backButton.toolTip = "返回主面板（Esc）"
    addSubview(backButton)
    scroll.frame = NSRect(x: 0, y: Layout.header, width: bounds.width,
                          height: bounds.height - Layout.header - Layout.inset)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .overlay
    scroll.autohidesScrollers = true
    scroll.verticalScrollElasticity = .none
    scroll.documentView = list
    addSubview(scroll)
    update(options)
  }
  required init?(coder: NSCoder) { fatalError() }
  @objc private func goBack() { back() }
  func item(withTitle title: String) -> MoreRow? { items.first { $0.title == title } }

  /// 只接收当前页的状态结果。新布局保留键盘选择与滚动位置，旧控件的事件随版本号失效。
  func update(_ options: [Option]) {
    let focus = window?.firstResponder as? MoreRow
    let oldOffset = scroll.contentView.bounds.origin.y
    revision &+= 1
    let generation = revision
    items.forEach { $0.removeFromSuperview() }
    items.removeAll()
    list.groups.removeAll()
    list.separators.removeAll()
    var y: CGFloat = 1
    for group in options.split(whereSeparator: { $0.title.isEmpty }) {
      if !list.groups.isEmpty { y += 6 }
      let start = y
      for option in group {
        if y != start { list.separators.append(y) }
        let frame = NSRect(x: Layout.inset, y: y, width: bounds.width - 2 * Layout.inset,
                           height: option.subtitle == nil ? Layout.row : 50)
        let row = MoreRow(option, frame: frame) { [weak self] action in
          guard let self, self.revision == generation else { return }
          self.select(action)
        }
        items.append(row)
        list.addSubview(row)
        y = frame.maxY
      }
      list.groups.append(NSRect(x: Layout.inset, y: start, width: bounds.width - 2 * Layout.inset, height: y - start))
    }
    list.frame.size = NSSize(width: bounds.width, height: max(y + 1, scroll.bounds.height))
    list.scroll(NSPoint(x: 0, y: min(oldOffset, list.frame.height - scroll.bounds.height)))
    list.needsDisplay = true
    window?.recalculateKeyViewLoop()
    if let focus, let row = item(withTitle: focus.title), row.isEnabled {
      window?.makeFirstResponder(row)
      row.scrollToVisible(row.bounds)
    }
  }
  override func draw(_ dirtyRect: NSRect) {
    line("更多选项", 72, Layout.header / 2, bounds.width - 144, size: 14, weight: .semibold, align: .center)
  }
}
