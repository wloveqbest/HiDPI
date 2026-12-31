#if os(macOS)
import AppKit

// Keep the AppKit import (which re-exports CoreGraphics) out of the mode
// catalog so the offline AppKit checks can use an isolated display fixture.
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
