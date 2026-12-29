import CoreGraphics
import Foundation
#if os(macOS)
import AppKit
import IOKit.graphics
#endif

public let hidpiVersion = "2.0.0"
public let hidpiRelease = "HiDPI v\(hidpiVersion)"

public struct DisplayIdentity: Codable, Equatable, Sendable {
  public let id: CGDirectDisplayID
  public let vendor: UInt32
  public let product: UInt32
  public let serial: UInt32
  public let mirrorsBuiltin: Bool

  public init(_ id: CGDirectDisplayID) {
    self.id = id
    vendor = CGDisplayVendorNumber(id)
    product = CGDisplayModelNumber(id)
    serial = CGDisplaySerialNumber(id)
    mirrorsBuiltin = CGDisplayIsInMirrorSet(id) != 0
  }

  public var isTarget: Bool { AirProfile.isH27(vendor: vendor, product: product) }
  public var model: String { String(format: "%04x:%04x", vendor, product) }

  /// A soft reconnect may reassign the numeric display ID. Never follow a
  /// different monitor, the internal sink, or an unexpected mirror layout.
  public func samePanel(as other: DisplayIdentity) -> Bool {
    vendor == other.vendor && product == other.product && serial == other.serial &&
      (id == other.id || serial != 0)
  }

  private var validRoute: Bool {
    guard mirrorsBuiltin else { return true }
    // On this M1 the panel is physically missing but still reported as a mirror sink.
    // Only address the H27T22C source, never the built-in member or another monitor.
    guard isTarget, CGDisplayIsMain(id) != 0, CGDisplayMirrorsDisplay(id) == 0 else { return false }
    var ids = [CGDirectDisplayID](repeating: 0, count: 3)
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(3, &ids, &count) == .success, count == 2 else { return false }
    let online = ids.prefix(2)
    guard online.contains(id), let other = online.first(where: { $0 != id }) else { return false }
    return CGDisplayIsBuiltin(other) != 0 && CGDisplayMirrorsDisplay(other) == id
  }

  public var available: Bool {
    id != 0 && CGDisplayIsOnline(id) != 0 && CGDisplayIsActive(id) != 0 &&
      CGDisplayIsBuiltin(id) == 0 && self == Self(id) && validRoute
  }

  public func overrideStore() throws -> ScaleOverride {
    guard available && isTarget && CGDisplayRotation(id) == 0 else {
      throw DisplayFailure("需要横向 H27T22C（4d67:2753）。使用镜像时请将外接屏设为主屏，内建屏为镜像副屏。")
    }
    return try ScaleOverride(vendor: vendor, product: product)
  }

  #if os(macOS)
  @MainActor public func center(_ window: NSWindow) {
    guard let output = NSScreen.screens.first(where: {
      ($0.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value == id
    }) else { return }
    let bounds = output.visibleFrame
    window.setFrameOrigin(NSPoint(x: bounds.midX - window.frame.width / 2,
                                  y: bounds.midY - window.frame.height / 2))
  }
  #endif
}

public struct DisplayFailure: LocalizedError {
  public let errorDescription: String?
  public init(_ message: String) { errorDescription = message }
}

public struct DisplayCatalog {
  public let screen: DisplayIdentity
  public let current: AirMode
  public let modes: [AirMode]
  // CoreGraphics can reuse IDs and replace handles on reconnect. Both indexes
  // belong only to this enumeration. Keep modes in report order for the CLI.
  private let refs: [AirMode: CGDisplayMode]
  private let bySize: [DesktopSize: [AirMode]]

  public init?(_ screen: DisplayIdentity) {
    guard screen.available, let current = Self.read(screen.id) else { return nil }
    self.screen = screen
    self.current = current
    let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
    let expanded = CGDisplayCopyAllDisplayModes(screen.id, options) as? [CGDisplayMode] ?? []
    let ordinary = CGDisplayCopyAllDisplayModes(screen.id, nil) as? [CGDisplayMode] ?? []
    let capacity = max(expanded.count, ordinary.count)
    var values = [AirMode]()
    values.reserveCapacity(capacity)
    var handles = Dictionary<AirMode, CGDisplayMode>(minimumCapacity: capacity)
    var groups: [DesktopSize: [AirMode]] = [:]
    for mode in [expanded, ordinary].joined() where mode.isUsableForDesktopGUI() {
      let item = Self.describe(mode)
      guard item.size.width > 0, item.size.height > 0,
            item.hiDPI || item.size == item.pixels, handles[item] == nil else { continue }
      handles[item] = mode
      values.append(item)
      groups[item.size, default: []].append(item)
    }
    // A reconfiguration can occur between the two enumerations.
    guard !values.isEmpty, screen.available, Self.read(screen.id) == current else { return nil }
    modes = values
    refs = handles
    bySize = groups
  }

  private static func describe(_ mode: CGDisplayMode) -> AirMode {
    AirMode(id: mode.ioDisplayModeID, size: DesktopSize(mode.width, mode.height),
            pixels: DesktopSize(mode.pixelWidth, mode.pixelHeight), hz: mode.refreshRate)
  }

  public static func read(_ id: CGDirectDisplayID) -> AirMode? {
    CGDisplayCopyDisplayMode(id).map(describe)
  }

  public func choices(_ size: DesktopSize, hiDPI: Bool = true) -> [AirMode] {
    AirProfile.choices(bySize[size] ?? [], size: size, hiDPI: hiDPI, current: current)
  }

  public func quickMode(_ size: DesktopSize) -> AirMode? {
    AirProfile.quickMode(in: bySize[size] ?? [], size: size, current: current)
  }

  public func contains(_ mode: AirMode) -> Bool {
    refs[mode] != nil
  }

  /// During login the current desktop can precede its entry in the mode list.
  /// A renumbered equivalent is sufficient for recovery, never for a stale write.
  public var listsCurrentRendering: Bool {
    contains(current) || modes.contains { $0.sameRendering(as: current) }
  }

  public func availability(of mode: AirMode?) -> HiDPIAvailability {
    guard let mode, let handle = refs[mode], mode.hiDPI else { return .missing }
    #if os(macOS)
    let native = handle.ioFlags & UInt32(kDisplayModeNativeFlag) != 0
    #else
    let native = false
    #endif
    return HiDPIAvailability(mode: mode, isNative: native)
  }

  /// Login may apply the saved preset. User choices go through the preview helper.
  /// No permanent transactions and no mode indices from stale display lists.
  public func switchTo(_ mode: AirMode, keepForSession: Bool, expecting before: AirMode) throws {
    guard screen.available, Self.read(screen.id) == before, let handle = refs[mode] else {
      throw DisplayFailure("显示器或模式已变化，请重新读取档位。")
    }
    var config: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&config) == .success, let config else {
      throw DisplayFailure("当前无法开始显示配置。")
    }
    let result = CGConfigureDisplayWithDisplayMode(config, screen.id, handle, nil)
    guard result == .success else {
      CGCancelDisplayConfiguration(config)
      throw DisplayFailure("系统拒绝了这个档位（\(result.rawValue)）。")
    }
    let scope: CGConfigureOption = keepForSession ? .forSession : [] // zero = forAppOnly
    let done = CGCompleteDisplayConfiguration(config, scope)
    guard done == .success else { throw DisplayFailure("切换未完成（\(done.rawValue)）。") }
  }

  public var report: String {
    var lines = ["\(hidpiRelease) · \(ProcessInfo.processInfo.operatingSystemVersionString)",
                 "外接屏 \(screen.model) · ID \(screen.id) · \(CGDisplayRotation(screen.id))°",
                 "当前 \(current.title) · 渲染 \(current.pixels)"]
    if screen.isTarget {
      lines.append(screen.mirrorsBuiltin ? "外接主屏 · 内建屏跟随镜像" : "独立外接屏")
      let missing = AirProfile.missing(in: modes)
      lines.append("系统未列出的 HiDPI 档位：" + (missing.isEmpty ? "无" : missing.map(\.description).joined(separator: "、")))
      if let store = try? screen.overrideStore() {
        lines += [store.path, "HiDPI 备份：" + (store.hasBackup ? "有" : "无")]
      }
    }
    lines.append("可用桌面模式（渲染尺寸不代表线缆信号）")
    for mode in modes {
      lines.append("\(mode == current ? "→" : " ") \(mode.title) · 渲染 \(mode.pixels) · #\(mode.modeID)")
    }
    return lines.joined(separator: "\n")
  }
}

public struct PreviewRequest: Codable, Sendable {
  public let screen: DisplayIdentity
  public let initial: AirMode
  public let target: AirMode

  public let forStartup: Bool

  public init(_ catalog: DisplayCatalog, target: AirMode, forStartup: Bool = false) {
    self.forStartup = forStartup
    self.screen = catalog.screen
    self.initial = catalog.current
    self.target = target
  }

  public func canStart(in catalog: DisplayCatalog) -> Bool {
    screen == catalog.screen && initial == catalog.current &&
      catalog.contains(initial) && catalog.contains(target) && !target.sameRendering(as: initial)
  }
}
