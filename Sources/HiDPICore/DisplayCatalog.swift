import Foundation
#if !HIDPI_OFFLINE
import CoreGraphics
#endif
#if os(macOS)
import IOKit.graphics
#endif

public let hidpiVersion = "2.2.2"
public let hidpiRelease = "HiDPI v\(hidpiVersion)"

public struct DisplayIdentity: Codable, Equatable, Sendable {
  public let id: CGDirectDisplayID
  public let vendor: UInt32
  public let product: UInt32
  public let serial: UInt32
  /// 初始化时仅记录是否加入镜像组。须通过 validRoute 才能确认外屏为源、内屏为副屏。
  public let mirrorsBuiltin: Bool
  public let rotation: Double

  public init(_ id: CGDirectDisplayID) {
    self.id = id
    vendor = CGDisplayVendorNumber(id)
    product = CGDisplayModelNumber(id)
    serial = CGDisplaySerialNumber(id)
    mirrorsBuiltin = CGDisplayIsInMirrorSet(id) != 0
    rotation = CGDisplayRotation(id)
  }

  public var isTarget: Bool { AirProfile.isH27(vendor: vendor, product: product) }
  public var model: String { String(format: "%04x:%04x", vendor, product) }

  /// 软件重连可能改变显示器 ID。仅在序列号非零且匹配时接受新 ID，镜像关系由调用方另行核对。
  public func samePanel(as other: DisplayIdentity) -> Bool {
    vendor == other.vendor && product == other.product && serial == other.serial &&
      (id == other.id || serial != 0)
  }

  private var validRoute: Bool {
    guard mirrorsBuiltin else { return true }
    // 拆掉内屏后系统仍可能将它列为镜像副屏。镜像组只允许 H27T22C 主屏向该内屏输出。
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

  /// 命令行诊断可以读取独立副屏。面板执行更改前必须再次确认当前外接主屏。
  public var isMainExternal: Bool { available && CGDisplayIsMain(id) != 0 }
  public var supportsStartup: Bool { isTarget && rotation == 0 && isMainExternal }

  public func overrideStore() throws -> ScaleOverride {
    guard supportsStartup else {
      throw DisplayFailure("请将 H27T22C 设为主屏，旋转角度设为 0°。使用镜像时，仅让内建屏镜像外接主屏。")
    }
    return try ScaleOverride(vendor: vendor, product: product)
  }

}

public struct DisplayFailure: LocalizedError {
  public let errorDescription: String?
  public init(_ message: String) { errorDescription = message }
}

public struct DisplayCatalog {
  public let screen: DisplayIdentity
  public let current: AirMode
  public let modes: [AirMode]
  // 重连后模式 ID 可能被复用，句柄也可能被替换。两个索引仅供本轮查询使用，保留系统报告顺序。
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
      guard let item = Self.describe(mode), item.isStandardScale, handles[item] == nil else { continue }
      handles[item] = mode
      values.append(item)
      groups[item.size, default: []].append(item)
    }
    // 两次枚举之间显示配置可能发生变化，合并后再核对一次。
    guard !values.isEmpty, screen.available, Self.read(screen.id) == current else { return nil }
    modes = values
    refs = handles
    bySize = groups
  }

  private static func describe(_ mode: CGDisplayMode) -> AirMode? {
    let size = DesktopSize(mode.width, mode.height)
    let pixels = DesktopSize(mode.pixelWidth, mode.pixelHeight)
    guard size.width > 0, size.height > 0, pixels.width > 0, pixels.height > 0 else { return nil }
    let rate = mode.refreshRate
    let item = AirMode(id: mode.ioDisplayModeID, size: size, pixels: pixels, hz: rate)
    // 只有系统明确返回 0 才表示自动刷新率，排除被取整为 0 的无效读数。
    guard rate == 0 || (1..<10_000_000).contains(item.milliHz) else { return nil }
    return item
  }

  public static func read(_ id: CGDirectDisplayID) -> AirMode? {
    CGDisplayCopyDisplayMode(id).flatMap(describe)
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

  /// 登录时当前画面可能早于对应档位出现。恢复检查允许等效档位重新编号，写入仍需最新句柄。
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

  /// 重连后画面可能未变，档位列表却已更新。写入前重新获取目标句柄，
  /// 预览与确认时还要确保原档位仍可用于回退。
  public func switchTo(_ mode: AirMode, keepForSession: Bool, expecting before: AirMode,
                       requiring fallback: AirMode? = nil) throws {
    let preview = !keepForSession || fallback != nil
    func liveTarget() -> CGDisplayMode? {
      guard let live = Self(screen), live.current == before,
            preview ? live.contains(before) : live.listsCurrentRendering,
            fallback.map({ live.contains($0) }) ?? true, screen.isMainExternal else { return nil }
      return live.refs[mode]
    }
    guard before == current, contains(mode), let handle = liveTarget() else {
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
    // 准备配置时目标或回退档位仍可能失效，提交前再次核对。
    guard liveTarget() != nil else {
      CGCancelDisplayConfiguration(config)
      throw DisplayFailure("显示配置期间外屏或可用档位发生变化，已取消切换。")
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
  public let loginEnabled: Bool?

  public init(_ catalog: DisplayCatalog, target: AirMode, forStartup: Bool = false,
              loginEnabled: Bool? = nil) {
    self.forStartup = forStartup
    self.loginEnabled = loginEnabled
    self.screen = catalog.screen
    self.initial = catalog.current
    self.target = target
  }

  public func canStart(in catalog: DisplayCatalog) -> Bool {
    screen == catalog.screen && screen.isMainExternal && initial == catalog.current &&
      catalog.contains(initial) && catalog.contains(target) && !target.sameRendering(as: initial)
  }
}
