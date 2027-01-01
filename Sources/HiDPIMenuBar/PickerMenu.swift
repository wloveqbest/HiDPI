import AppKit

private final class MenuChoice: NSMenuItem {
  var callback: (() -> Void)?
  @objc func choose() { callback?() }
}

/// 面板统一绘制标题和背景。透明按钮提供整行点击、Tab 导航和辅助功能。
final class PickerButton: PanelButton {
  let picker: Picker
  init(_ picker: Picker, frame: NSRect, name: String) {
    self.picker = picker
    super.init(frame: frame)
    title = ""
    isBordered = false
    setAccessibilityLabel(name)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func draw(_ dirtyRect: NSRect) {
    let inset: CGFloat = picker == .more ? 3 : 1
    drawHighlight(in: bounds.insetBy(dx: 2, dy: inset), radius: picker == .more ? 11 : 7)
  }
}

extension NSMenu {
  /// 仅为分辨率、刷新率和颜色构造选择菜单。当前值与启动默认值分别显示。
  @MainActor static func panelChoices(_ options: [Option], select: @escaping (PanelAction) -> Void) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    for option in options {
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
      item.toolTip = option.tip
      if let tip = option.tip { item.setAccessibilityHelp(tip) }
      item.state = option.checked ? .on : .off
      if let action = option.action {
        item.target = item
        item.callback = { select(action) }
      } else { item.isEnabled = false }
      menu.addItem(item)
    }
    return menu
  }
}
