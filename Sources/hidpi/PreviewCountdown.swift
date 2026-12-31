import AppKit

/// Read-only accessory for the helper's native confirmation alert. The
/// existing monotonic deadline, not the animation, controls restoration.
@MainActor final class PreviewCountdown: NSView {
  static let seconds = 15
  private let label = NSTextField(labelWithString: "")
  private let progress = NSProgressIndicator()

  init() {
    super.init(frame: NSRect(x: 0, y: 0, width: 232, height: 38))
    label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    label.alignment = .center
    label.frame = NSRect(x: 0, y: 16, width: bounds.width, height: 20)
    progress.frame = NSRect(x: 0, y: 3, width: bounds.width, height: 10)
    progress.style = .bar
    progress.controlSize = .small
    progress.isIndeterminate = false
    progress.maxValue = Double(Self.seconds)
    progress.setAccessibilityLabel("自动恢复前的剩余时间")
    addSubview(label)
    addSubview(progress)
    update(Self.seconds)
  }
  required init?(coder: NSCoder) { fatalError() }

  func update(_ remaining: Int) {
    label.stringValue = "\(remaining) 秒后自动恢复"
    progress.doubleValue = Double(remaining)
    progress.setAccessibilityValueDescription("剩余 \(remaining) 秒")
  }
}
