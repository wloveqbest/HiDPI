import Foundation

/// 桌面逻辑尺寸，单位为点。显示器物理像素和视频信号时序需另外查询。
public struct DesktopSize: Codable, Hashable, Comparable, CustomStringConvertible, Sendable {
  public let width: Int
  public let height: Int

  public init(_ w: Int, _ h: Int) { width = w; height = h }

  /// 面板和只读诊断共用此解析器。新增自定档位的尺寸范围由 canRequest 另行检查。
  public init?(_ text: String) {
    let fields = text.components(separatedBy: CharacterSet(charactersIn: "xX×*＊ｘＸ"))
    guard fields.count == 2,
          let w = Int(fields[0].trimmingCharacters(in: .whitespacesAndNewlines)),
          let h = Int(fields[1].trimmingCharacters(in: .whitespacesAndNewlines)),
          (1...Int(UInt32.max / 2)).contains(w), (1...Int(UInt32.max / 2)).contains(h) else { return nil }
    self.init(w, h)
  }

  public var description: String { "\(width)×\(height)" }
  public var doubled: DesktopSize { DesktopSize(width * 2, height * 2) }
  public static func < (a: Self, b: Self) -> Bool {
    (a.width, a.height) < (b.width, b.height)
  }
}

public struct AirMode: Codable, Hashable, Sendable {
  public let modeID: Int32
  public let size: DesktopSize
  public let pixels: DesktopSize
  public let milliHz: Int

  public init(id: Int32, size: DesktopSize, pixels: DesktopSize, hz: Double) {
    modeID = id
    self.size = size
    self.pixels = pixels
    milliHz = hz.isFinite && hz > 0 && hz < 10000 ? Int((hz * 1000).rounded()) : 0
  }

  public var hiDPI: Bool {
    guard size.width > 0, size.height > 0,
          size.width <= Int.max / 2, size.height <= Int.max / 2 else { return false }
    return pixels == size.doubled
  }

  // CoreGraphics 还可能返回其他渲染比例。这些档位可用于展示，不参与 1× 或 2× 的恢复。
  public var isStandardScale: Bool {
    hiDPI || (size.width > 0 && size.height > 0 && pixels == size)
  }

  public var scaleLabel: String {
    guard isStandardScale else { return "非标准缩放" }
    return hiDPI ? "HiDPI" : "1×"
  }

  /// 判断是否需要切换时只比较渲染结果。写入前仍需核对可能被重新分配的模式 ID。
  public func sameRendering(as other: AirMode) -> Bool {
    size == other.size && pixels == other.pixels && milliHz == other.milliHz
  }

  public var rateText: String {
    guard milliHz > 0 else { return "系统自动" }
    let whole = milliHz / 1000, remainder = milliHz % 1000
    guard remainder != 0 else { return "\(whole) Hz" }
    // 保留毫赫兹精度，避免不同档位显示为相同的刷新率。
    var fraction = String(format: "%03d", Int32(remainder))
    while fraction.last == "0" { fraction.removeLast() }
    return "\(whole).\(fraction) Hz"
  }
  public var title: String { "\(size) \(scaleLabel) · \(rateText)" }
}

/// 用户明确选择 HiDPI 时，缺少 2× 档位就检查能否新增，不能自动切到 1×。
public enum HiDPIAction: Equatable, Sendable {
  case available(AirMode)
  case request(DesktopSize)
  case unsupported
}

/// 主屏与档位列表可能先后就绪，分别记录重试次数。
/// finish 结束本次登录设置，待预览请求仍可单独触发检测。
public struct StartupMode {
  private var remaining = 5
  private var routeRetries = 4
  public init() {}

  public enum Action: Equatable {
    case retry, done
    case apply(AirMode)
  }

  public var isFinished: Bool { remaining == 0 }
  public mutating func finish() { remaining = 0 }

  public func needsDetection(hasPending: Bool) -> Bool {
    !isFinished || hasPending
  }

  /// 延迟任务执行时再判断。面板打开或正在操作屏幕时推迟检测，不扣除重试次数。
  public func canDetect(hasPending: Bool, panelOpen: Bool, busy: Bool) -> Bool {
    !panelOpen && !busy && needsDetection(hasPending: hasPending)
  }

  /// 登录时内屏可能暂时为主屏。用完重试次数后停止轮询，后续连接外屏仍可触发检测。
  public mutating func retryWhileAwaitingTarget() -> Bool {
    guard !isFinished, routeRetries > 0 else { return false }
    routeRetries -= 1
    return true
  }

  /// 已识别外屏后，读不到档位列表和找不到默认档位共用同一组重试次数。
  public mutating func unavailable() -> Action {
    guard !isFinished else { return .done }
    remaining -= 1
    return isFinished ? .done : .retry
  }

  public mutating func observe(_ modes: [AirMode], current: AirMode,
                               defaults: StartupDefaults = .standard) -> Action {
    guard !isFinished else { return .done }
    guard let target = defaults.target(in: modes, current: current) else { return unavailable() }
    finish()
    return target.sameRendering(as: current) ? .done : .apply(target)
  }
}

public enum AirProfile {
  // H27T22C 的 EDID 标识为 SKG2753，CoreGraphics 将厂商 SKG 编码为 EISA ID。
  public static func isH27(vendor: UInt32, product: UInt32) -> Bool {
    vendor == 0x4d67 && product == 0x2753
  }
  public static let recommended = DesktopSize(1920, 1080)
  public static let presets = [1280, 1600, 1920, 2048, 2304, 2560].compactMap { size(width: $0) }
  public static let commonSizes = presets.filter { $0 != DesktopSize(2304, 1296) }

  /// 仅生成常用的 16∶9 建议尺寸时要求宽度为 32 的倍数。
  public static func size(width: Int) -> DesktopSize? {
    guard (1280...2560).contains(width), width.isMultiple(of: 32) else { return nil }
    return DesktopSize(width, width / 16 * 9)
  }

  public static func missing(in modes: [AirMode], requested: DesktopSize? = nil) -> [DesktopSize] {
    let present = Set(modes.lazy.filter(\.hiDPI).map(\.size))
    if let requested { return canRequest(requested) && !present.contains(requested) ? [requested] : [] }
    return presets.filter { !present.contains($0) }
  }

  /// 指定尺寸时只检查该尺寸。否则先列出缺少 2× 的预设，再追加屏幕已有且可新增 2× 的其他尺寸。
  public static func preflightCandidates(in modes: [AirMode], requested: DesktopSize? = nil) -> [DesktopSize] {
    let first = missing(in: modes, requested: requested)
    guard requested == nil else { return first }
    let present = Set(modes.lazy.filter(\.hiDPI).map(\.size))
    return first + sizes(in: modes, includePresets: false).filter {
      canRequest($0) && !presets.contains($0) && !present.contains($0)
    }
  }

  /// 诊断默认列出屏幕报告的所有尺寸和六个预设，保留不同宽高比。
  public static func sizes(in modes: [AirMode], includePresets: Bool = true) -> [DesktopSize] {
    var sizes = Set(modes.map(\.size))
    if includePresets { sizes.formUnion(presets) }
    return sizes.sorted()
  }

  /// 此范围仅限制新增 HiDPI 的请求。系统已有的档位可直接选择。
  public static func canRequest(_ size: DesktopSize) -> Bool {
    (640...2560).contains(size.width) && (360...1440).contains(size.height)
  }

  public static func preferred(in modes: [AirMode], size: DesktopSize, current: AirMode) -> AirMode? {
    best(in: modes, size: size, current: current, preferHiDPI: current.hiDPI)
  }

  /// 快捷选择优先 2×，其次 1×。同一缩放比例内尽量沿用当前刷新率。
  public static func quickMode(in modes: [AirMode], size: DesktopSize, current: AirMode) -> AirMode? {
    best(in: modes, size: size, current: current, preferHiDPI: true)
  }

  /// 登录和重连时必须匹配缩放比例。显式保存的刷新率也必须匹配，包括“系统自动”。
  static func matchingMode(in modes: [AirMode], size: DesktopSize, hiDPI: Bool,
                           milliHz: Int? = nil, current: AirMode) -> AirMode? {
    best(in: modes, size: size, current: current, preferHiDPI: hiDPI,
         allowDensityFallback: false, milliHz: milliHz)
  }

  public static func hiDPIAction(in modes: [AirMode], size: DesktopSize, current: AirMode) -> HiDPIAction {
    if let mode = quickMode(in: modes, size: size, current: current), mode.hiDPI {
      return .available(mode)
    }
    return canRequest(size) ? .request(size) : .unsupported
  }

  // 只需一个候选档位时，遍历一次即可，无需构建并排序整个刷新率列表。
  private static func best(in modes: [AirMode], size: DesktopSize, current: AirMode,
                           preferHiDPI: Bool, allowDensityFallback: Bool = true,
                           milliHz: Int? = nil) -> AirMode? {
    var winner: AirMode?
    for mode in modes where mode.size == size {
      if let milliHz, mode.milliHz != milliHz { continue }
      let high = mode.hiDPI
      guard high || mode.pixels == size, allowDensityFallback || high == preferHiDPI else { continue }
      if high == preferHiDPI && mode == current { return mode }
      if let prior = winner {
        if high != prior.hiDPI {
          guard high == preferHiDPI else { continue }
        } else if !precedes(mode, prior, current: current) {
          continue
        }
      }
      winner = mode
    }
    return winner
  }

  // 同刷新率优先当前档位，仍相同时沿用枚举顺序。没有精确匹配时选择最接近的固定刷新率。
  private static func precedes(_ lhs: AirMode, _ rhs: AirMode, current: AirMode) -> Bool {
    let a = lhs.milliHz, b = rhs.milliHz
    if a == b { return lhs == current && rhs != current }
    if a == current.milliHz || b == current.milliHz { return a == current.milliHz }
    if a == 0 || b == 0 { return b == 0 }
    let reference = current.milliHz == 0 ? 60000 : current.milliHz
    let da = abs(a - reference), db = abs(b - reference)
    return da == db ? a > b : da < db
  }

  // 按毫赫兹去重，保留 59.94 Hz 和 60 Hz 等相近档位。
  public static func choices(_ modes: [AirMode], size: DesktopSize, hiDPI: Bool,
                             current: AirMode) -> [AirMode] {
    var rates: [Int: AirMode] = [:]
    for mode in modes where mode.size == size && (hiDPI ? mode.hiDPI : mode.pixels == size) {
      if rates[mode.milliHz] == nil || mode == current { rates[mode.milliHz] = mode }
    }
    return rates.values.sorted { precedes($0, $1, current: current) }
  }

  /// 自动选择按偏好排序，面板始终按刷新率降序展示，系统自动排在末尾。
  public static func ratesForMenu(_ choices: [AirMode]) -> [AirMode] {
    choices.sorted { $0.milliHz > $1.milliHz }
  }
}
