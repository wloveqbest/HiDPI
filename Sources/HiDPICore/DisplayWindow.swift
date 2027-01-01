#if os(macOS)
import AppKit

// AppKit 会同时导入 CoreGraphics。将窗口定位与档位查询分开，便于离线测试使用模拟显示器。
extension DisplayIdentity {
  @MainActor public func center(_ window: NSWindow) {
    guard let output = NSScreen.screens.first(where: {
      ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value == id
    }) else { return }
    let bounds = output.visibleFrame
    window.setFrameOrigin(NSPoint(x: bounds.midX - window.frame.width / 2,
                                  y: bounds.midY - window.frame.height / 2))
  }
}
#endif
