import AppKit

/// 整行都是一个可聚焦的 AppKit 按钮，鼠标和键盘共用操作与焦点轮廓。
@MainActor class PanelButton: NSButton {
  private var hoverArea: NSTrackingArea?
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard hoverArea == nil else { return }
    let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect],
                              owner: self, userInfo: nil)
    addTrackingArea(area)
    hoverArea = area
  }
  private(set) var hovered = false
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
  func drawHighlight(in rect: NSRect, radius: CGFloat = 7) {
    guard isEnabled && (hovered || isHighlighted) else { return }
    NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.11 : 0.055).setFill()
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
  }
}

/// 三个页面共用尺寸。显示器断开或进入默认设置时，菜单栏下方的面板保持原位。
enum PanelLayout {
  static let width: CGFloat = 288
  static let inset: CGFloat = 10
  static let header: CGFloat = 44
  static let row: CGFloat = 32
  static let gap: CGFloat = 8
  static let bottom = header + row * 4 + gap
  static let symbol: CGFloat = 27
  static let text: CGFloat = 44
  static let trailing: CGFloat = width - 22
  static var size: NSSize {
    NSSize(width: width, height: bottom + row * 2 + inset)
  }
  static func group(_ top: CGFloat, rows: Int) -> NSRect {
    NSRect(x: inset, y: top, width: width - 2 * inset, height: CGFloat(rows) * row)
  }
  static func picker(_ index: Int) -> NSRect {
    group(header + CGFloat(index) * row, rows: 1)
  }
}

@MainActor protocol PanelSurface: AnyObject {}
extension PanelSurface where Self: NSView {
  typealias Layout = PanelLayout
  var dark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
  var contrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
  var secondary: NSColor { contrast ? .labelColor : .secondaryLabelColor }
  // 调色板符号还会叠加系统的模板透明度，采用比次要文字更深的颜色。
  var symbolColor: NSColor { contrast ? .labelColor : .labelColor.withAlphaComponent(0.76) }
  var pixel: CGFloat { 1 / (window?.backingScaleFactor ?? 2) }
  var divider: NSColor { contrast ? .labelColor : .separatorColor }

  func line(_ value: String, _ x: CGFloat, _ mid: CGFloat, _ width: CGFloat,
            size: CGFloat = 13, weight: NSFont.Weight = .regular,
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
  func group(_ rect: NSRect, rows: Int = 1) {
    let surface = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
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
}
