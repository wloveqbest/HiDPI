import Foundation

/// Desktop points. This value says nothing about cable timing or physical pixels.
public struct DesktopSize: Codable, Hashable, Comparable, CustomStringConvertible, Sendable {
  public let width: Int
  public let height: Int

  public init(_ w: Int, _ h: Int) { width = w; height = h }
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

  // CoreGraphics can report other render ratios. Keep those readable, but
  // never classify them as 1× or offer to restore them as ordinary modes.
  public var isStandardScale: Bool {
    hiDPI || (size.width > 0 && size.height > 0 && pixels == size)
  }

  public var scaleLabel: String {
    guard isStandardScale else { return "非标准缩放" }
    return hiDPI ? "HiDPI" : "1×"
  }

  /// Use for deciding whether a switch is needed. Catalog handles still use
  /// full equality because WindowServer can reassign mode IDs.
  public func sameRendering(as other: AirMode) -> Bool {
    size == other.size && pixels == other.pixels && milliHz == other.milliHz
  }

  public var rateText: String {
    guard milliHz > 0 else { return "系统自动" }
    let whole = milliHz / 1000, remainder = milliHz % 1000
    guard remainder != 0 else { return "\(whole) Hz" }
    // Keep the same precision as the menu's millihertz key.
    var fraction = String(format: "%03d", Int32(remainder))
    while fraction.last == "0" { fraction.removeLast() }
    return "\(whole).\(fraction) Hz"
  }
  public var title: String { "\(size) \(scaleLabel) · \(rateText)" }
}

/// A missing 2× mode needs an override, never a silent switch to 1×.
public enum HiDPIAction: Equatable, Sendable {
  case available(AirMode)
  case request(DesktopSize)
  case unsupported
}

/// WindowServer publishes the main screen and its modes separately.
/// A manual display choice ends both waits immediately.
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

  /// Recheck when delayed work fires. An open panel or an active display
  /// operation defers detection without consuming a login attempt.
  public func canDetect(hasPending: Bool, panelOpen: Bool, busy: Bool) -> Bool {
    !panelOpen && !busy && needsDetection(hasPending: hasPending)
  }

  /// The built-in panel can briefly be main even after login. Stop scheduling
  /// retries when it stays main, but keep the first real connection eligible.
  public mutating func retryWhileAwaitingTarget() -> Bool {
    guard !isFinished, routeRetries > 0 else { return false }
    routeRetries -= 1
    return true
  }

  /// A recognized display with no readable catalog uses the same retry
  /// budget as one whose list is still missing the preferred mode.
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
  // SKG2753 from the H27T22C EDID. CoreGraphics reports the vendor as a packed EISA ID.
  public static func isH27(vendor: UInt32, product: UInt32) -> Bool {
    vendor == 0x4d67 && product == 0x2753
  }
  public static let recommended = DesktopSize(1920, 1080)
  public static let presets = [1280, 1600, 1920, 2048, 2304, 2560].compactMap { size(width: $0) }
  public static let commonSizes = presets.filter { $0 != DesktopSize(2304, 1296) }

  /// The 32-point grid is only for generating common 16:9 suggestions.
  public static func size(width: Int) -> DesktopSize? {
    guard (1280...2560).contains(width), width.isMultiple(of: 32) else { return nil }
    return DesktopSize(width, width / 16 * 9)
  }

  public static func missing(in modes: [AirMode]) -> [DesktopSize] {
    let present = Set(modes.lazy.filter(\.hiDPI).map(\.size))
    return presets.filter { !present.contains($0) }
  }

  /// Diagnostics include every reported aspect ratio and all six presets.
  public static func sizes(in modes: [AirMode], includePresets: Bool = true) -> [DesktopSize] {
    var sizes = Set(modes.map(\.size))
    if includePresets { sizes.formUnion(presets) }
    return sizes.sorted()
  }

  /// An override may also be requested for a 1× mode or a manually entered size.
  /// These constraints only apply to new requests, never to macOS-supplied modes.
  public static func canRequest(_ size: DesktopSize) -> Bool {
    (640...2560).contains(size.width) && (360...1440).contains(size.height)
  }

  public static func preferred(in modes: [AirMode], size: DesktopSize, current: AirMode) -> AirMode? {
    best(in: modes, size: size, current: current, preferHiDPI: current.hiDPI)
  }

  /// A quick button prefers real 2×, then exact 1×, preserving refresh within each density.
  public static func quickMode(in modes: [AirMode], size: DesktopSize, current: AirMode) -> AirMode? {
    best(in: modes, size: size, current: current, preferHiDPI: true)
  }

  /// Login and reconnect need a single exact-density candidate. A missing
  /// saved rate must stay unavailable, including an explicit automatic rate.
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

  // Pick a single winner without constructing or sorting a refresh menu.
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

  // Keep the active mode on an exact tie. Otherwise preserve enumeration order.
  private static func precedes(_ lhs: AirMode, _ rhs: AirMode, current: AirMode) -> Bool {
    let a = lhs.milliHz, b = rhs.milliHz
    if a == b { return lhs == current && rhs != current }
    if a == current.milliHz || b == current.milliHz { return a == current.milliHz }
    if a == 0 || b == 0 { return b == 0 }
    let reference = current.milliHz == 0 ? 60000 : current.milliHz
    let da = abs(a - reference), db = abs(b - reference)
    return da == db ? a > b : da < db
  }

  // Do not collapse a 60 Hz mode into 75 Hz, or 59.94 Hz into 60 Hz.
  public static func choices(_ modes: [AirMode], size: DesktopSize, hiDPI: Bool,
                             current: AirMode) -> [AirMode] {
    var rates: [Int: AirMode] = [:]
    for mode in modes where mode.size == size && (hiDPI ? mode.hiDPI : mode.pixels == size) {
      if rates[mode.milliHz] == nil || mode == current { rates[mode.milliHz] = mode }
    }
    return rates.values.sorted { precedes($0, $1, current: current) }
  }

  /// Keep automatic selection in preference order and both menus in a fixed order.
  public static func ratesForMenu(_ choices: [AirMode]) -> [AirMode] {
    choices.sorted { $0.milliHz > $1.milliHz }
  }
}
