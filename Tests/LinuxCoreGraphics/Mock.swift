import Foundation

public typealias CGDirectDisplayID = UInt32
public typealias CFDictionary = [String: Bool]
public let kCGDisplayShowDuplicateLowResolutionModes = "lo"
public final class CGDisplayMode {
  public let ioDisplayModeID: Int32
  public let width, height, pixelWidth, pixelHeight: Int
  public let refreshRate: Double
  public let usable: Bool
  public init(
    _ id: Int32, _ w: Int = 2048, _ h: Int = 1152, _ factor: Int = 2, _ hz: Double = 60,
    _ allowed: Bool = true
  ) {
    ioDisplayModeID = id
    (width, height, pixelWidth, pixelHeight) = (w, h, w * factor, h * factor)
    refreshRate = hz
    usable = allowed
  }
  public func isUsableForDesktopGUI() -> Bool { usable }
}
public struct CGConfigureOption: OptionSet {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let forAppOnly = CGConfigureOption([])
  public static let forSession = CGConfigureOption(rawValue: 1)
  public static let permanently = CGConfigureOption(rawValue: 2)
}
public final class CGDisplayConfigRef { var mode: CGDisplayMode? }
public enum CGError: Int32 {
  case success = 0
  case failure = 1000
}
public final class MockScreen {
  public static var s = MockScreen()
  public var vendor: UInt32 = 0x4d67, model: UInt32 = 0x2753, serial: UInt32 = 23
  public var active: UInt32 = 1, online: UInt32 = 1, builtin: UInt32 = 0, mirror: UInt32 = 0
  public var mainID: UInt32 = 2
  public var mirrorSource: UInt32 = 0
  public var sinkIsBuiltin: UInt32 = 1
  public var rotation: Double = 0
  public var logs = [String]()
  public var onStage: ((MockScreen) -> Void)?
  public var failure = ""
  public let original = CGDisplayMode(0, 2560, 1440, 1, 75)
  public var session: CGDisplayMode?
  public var current: CGDisplayMode?
  public var ordinary, expanded: [CGDisplayMode]
  public init() {
    session = original
    current = original
    ordinary = [original, CGDisplayMode(10, 2048, 1152, 1)]
    expanded = [
      CGDisplayMode(1), CGDisplayMode(2, 2048, 1152, 2, 75),
      CGDisplayMode(3, 2048, 1152, 2, 59.94), CGDisplayMode(4, 2048, 1152, 2, 0),
      CGDisplayMode(5, 2048, 1152, 2, 60, false), CGDisplayMode(6, 2048, 1152, 3),
      CGDisplayMode(7, 0, 0), original, CGDisplayMode(1),
    ]
  }
  public func terminate() { current = session }
  public func logout() {
    session = original
    current = session
  }
}
public func CGDisplayVendorNumber(_ id: UInt32) -> UInt32 { MockScreen.s.vendor }
public func CGDisplayModelNumber(_ id: UInt32) -> UInt32 { MockScreen.s.model }
public func CGDisplaySerialNumber(_ id: UInt32) -> UInt32 { MockScreen.s.serial }
public func CGDisplayIsOnline(_ id: UInt32) -> UInt32 { MockScreen.s.online }
public func CGDisplayIsActive(_ id: UInt32) -> UInt32 { MockScreen.s.active }
public func CGDisplayIsBuiltin(_ id: UInt32) -> UInt32 { id == 1 ? MockScreen.s.sinkIsBuiltin : MockScreen.s.builtin }
public func CGDisplayIsMain(_ id: UInt32) -> UInt32 { id == MockScreen.s.mainID ? 1 : 0 }
public func CGDisplayMirrorsDisplay(_ id: UInt32) -> UInt32 { id == 1 ? MockScreen.s.mirrorSource : 0 }
public func CGGetOnlineDisplayList(_ max: UInt32, _ ids: inout [UInt32], _ n: inout UInt32) -> CGError {
  ids = [2, 1, 0]
  n = 2
  return .success
}
public func CGDisplayIsInMirrorSet(_ id: UInt32) -> UInt32 { MockScreen.s.mirror }
public func CGDisplayRotation(_ id: UInt32) -> Double { MockScreen.s.rotation }
public func CGDisplayCopyDisplayMode(_ id: UInt32) -> CGDisplayMode? { MockScreen.s.current }
public func CGDisplayCopyAllDisplayModes(_ id: UInt32, _ opt: CFDictionary?) -> Any? {
  let m = MockScreen.s
  return opt?["lo"] == true ? m.expanded : m.ordinary
}
public func CGBeginDisplayConfiguration(_ config: UnsafeMutablePointer<CGDisplayConfigRef?>?)
  -> CGError
{
  let m = MockScreen.s
  m.logs.append("begin")
  if m.failure == "begin" { return .failure }
  if m.failure != "nil" { config?.pointee = CGDisplayConfigRef() }
  return .success
}
public func CGConfigureDisplayWithDisplayMode(
  _ config: CGDisplayConfigRef?, _ id: UInt32, _ mode: CGDisplayMode?, _ options: CFDictionary?
) -> CGError {
  let m = MockScreen.s
  m.logs.append("stage \(id) \(mode?.ioDisplayModeID ?? -1)")
  guard let mode, m.failure != "stage", (m.expanded + m.ordinary).contains(where: { $0 === mode })
  else { return .failure }
  config?.mode = mode
  m.onStage?(m)
  return .success
}
@discardableResult public func CGCancelDisplayConfiguration(_ config: CGDisplayConfigRef?)
  -> CGError
{
  MockScreen.s.logs.append("cancel")
  return .success
}
public func CGCompleteDisplayConfiguration(
  _ config: CGDisplayConfigRef?, _ scope: CGConfigureOption
) -> CGError {
  let m = MockScreen.s
  m.logs.append("finish \(scope.rawValue)")
  guard let next = config?.mode, m.failure != "finish", scope == .forAppOnly || scope == .forSession
  else { return .failure }
  m.current = next
  if scope == .forSession { m.session = next }
  return .success
}
