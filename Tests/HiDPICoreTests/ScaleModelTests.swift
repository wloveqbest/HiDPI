import Testing
@testable import HiDPICore

struct ScaleModelTests {
  private func mode(_ id: Int32, _ hz: Double, _ high: Bool = true) -> AirMode {
    let s = AirProfile.recommended
    return AirMode(id: id, size: s, pixels: high ? s.doubled : s, hz: hz)
  }

  @Test func testSameRenderingIgnoresOnlyModeIdentity() {
    let active = mode(1, 59.941), renumbered = mode(2, 59.941)
    #expect(active.sameRendering(as: renumbered))
    #expect(active != renumbered)
    #expect(Set([active, renumbered]).count == 2)
    #expect(!active.sameRendering(as: mode(1, 59.94)))
    #expect(!active.sameRendering(as: mode(1, 0)))
    #expect(!active.sameRendering(as: mode(1, 59.941, false)))
    let fullSize = AirMode(id: 1, size: active.pixels, pixels: active.pixels, hz: 59.941)
    #expect(!active.sameRendering(as: fullSize))
  }

  @Test func menuRatesStayOrderedWithoutChangingSelectionPriority() {
    let modes = [mode(1, 72), mode(2, 60), mode(3, 59.94), mode(4, 75),
                 mode(5, 0), mode(6, 60), mode(7, 144, false)]
    for current in modes where current.hiDPI {
      let choices = AirProfile.choices(modes, size: current.size, hiDPI: true, current: current)
      #expect(choices.first == current)
      let menu = AirProfile.ratesForMenu(choices)
      #expect(menu.map(\.milliHz) == [75000, 72000, 60000, 59940, 0])
      #expect(menu.contains(current))
    }
    #expect(AirProfile.ratesForMenu([]).isEmpty)
  }

  @Test func testDeferredDetectionPreservesLoginBudgetAndHonorsPendingRequests() {
    var startup = StartupMode()
    #expect(startup.needsDetection(hasPending: false))
    for _ in 0..<4 { #expect(startup.unavailable() == .retry) }
    for pending in [false, true] {
      #expect(!startup.canDetect(hasPending: pending, panelOpen: true, busy: false))
      #expect(!startup.canDetect(hasPending: pending, panelOpen: false, busy: true))
      #expect(startup.canDetect(hasPending: pending, panelOpen: false, busy: false))
    }
    let target = mode(1, 75)
    #expect(startup.observe([target], current: mode(2, 75, false)) == .apply(target))
    #expect(!startup.needsDetection(hasPending: false))
    #expect(!startup.canDetect(hasPending: false, panelOpen: false, busy: false))
    #expect(startup.needsDetection(hasPending: true))
    #expect(!startup.canDetect(hasPending: true, panelOpen: true, busy: false))
    #expect(!startup.canDetect(hasPending: true, panelOpen: false, busy: true))
    #expect(startup.canDetect(hasPending: true, panelOpen: false, busy: false))
    #expect(startup.isFinished)
  }

  @Test func testPresetsMatchPanelGeometryAndBound() {
    #expect(AirProfile.isH27(vendor: 0x4d67, product: 0x2753))
    #expect(!AirProfile.isH27(vendor: 0x4d67, product: 0x2754))
    let sizes = stride(from: 1280, through: 2560, by: 32).compactMap { AirProfile.size(width: $0) }
    #expect(sizes.count == 41)
    #expect(AirProfile.presets == [
      DesktopSize(1280, 720), DesktopSize(1600, 900), DesktopSize(1920, 1080),
      DesktopSize(2048, 1152), DesktopSize(2304, 1296), DesktopSize(2560, 1440)
    ])
    #expect(Set(AirProfile.presets).isSubset(of: Set(sizes)))
    #expect(AirProfile.recommended == DesktopSize(1920, 1080))
    #expect(AirProfile.recommended.doubled == DesktopSize(3840, 2160))
    for size in sizes {
      #expect(size.width * 9 == size.height * 16)
      #expect(size.doubled.width <= 5120)
      #expect(size.height.isMultiple(of: 2))
    }
    for bad in [Int.min, 0, 1279, 1919, 2561, Int.max] {
      #expect(AirProfile.size(width: bad) == nil)
    }
  }

  @Test func testCommonMenuKeepsDiagnosticAndCustomSizesAvailable() {
    #expect(AirProfile.commonSizes == [
      DesktopSize(1280, 720), DesktopSize(1600, 900), DesktopSize(1920, 1080),
      DesktopSize(2048, 1152), DesktopSize(2560, 1440)
    ])
    let extra = DesktopSize(2304, 1296)
    #expect(AirProfile.sizes(in: []).contains(extra))
    #expect(AirProfile.missing(in: []).contains(extra))
    #expect(AirProfile.canRequest(extra))
  }

  @Test func lateExternalMainHasItsOwnBoundedWait() {
    let original = mode(1, 75, false), target = mode(2, 75)
    var login = StartupMode()
    #expect(login.retryWhileAwaitingTarget() == true)
    var fast = login
    #expect(fast.observe([target], current: original) == .apply(target))
    #expect(fast.retryWhileAwaitingTarget() == false)
    let retries = (0..<5).map { _ in login.retryWhileAwaitingTarget() }
    #expect(retries == [true, true, true, false, false])
    #expect(!login.isFinished)
    for _ in 0..<4 { #expect(login.observe([original], current: original) == .retry) }
    #expect(login.observe([original, target], current: original) == .apply(target))
    var cancelled = StartupMode()
    cancelled.finish()
    #expect(cancelled.retryWhileAwaitingTarget() == false)
    #expect(cancelled.observe([target], current: original) == .done)
  }

  @Test func testLoginWaitsForRealHiDPIAndNeverReapplies() {
    var startup = StartupMode()
    let ordinary = mode(1, 75, false)
    let target = mode(2, 75)
    let all = [ordinary, mode(3, 60), target]
    #expect(startup.observe([ordinary], current: ordinary) == .retry)
    #expect(!startup.isFinished)
    #expect(startup.observe(all, current: ordinary) == .apply(target))
    #expect(startup.isFinished)
    #expect(startup.observe(all, current: ordinary) == .done)
    var alreadySet = StartupMode()
    #expect(alreadySet.observe(all, current: target) == .done)
    #expect(alreadySet.observe(all, current: ordinary) == .done)
  }

  @Test func testLoginStopsOnTimeoutOrManualChoice() {
    var startup = StartupMode()
    let ordinary = mode(1, 75, false)
    for _ in 0..<4 {
      #expect(startup.observe([ordinary], current: ordinary) == .retry)
    }
    #expect(startup.observe([ordinary], current: ordinary) == .done)
    #expect(startup.isFinished)
    #expect(startup.observe([mode(2, 75)], current: ordinary) == .done)
    var cancelled = StartupMode()
    cancelled.finish()
    #expect(cancelled.isFinished)
    #expect(cancelled.observe([mode(2, 75)], current: ordinary) == .done)
  }

  @Test func testUnavailableCatalogAndMissingTargetShareLoginBudget() {
    let ordinary = mode(1, 75, false)
    let target = mode(2, 75)
    var startup = StartupMode()
    for _ in 0..<2 {
      #expect(startup.unavailable() == .retry)
      #expect(startup.observe([ordinary], current: ordinary) == .retry)
    }
    var recovered = startup
    #expect(recovered.observe([ordinary, target], current: ordinary) == .apply(target))
    #expect(recovered.unavailable() == .done)
    #expect(startup.unavailable() == .done)
    #expect(startup.isFinished)
    #expect(startup.unavailable() == .done)
    #expect(startup.observe([ordinary, target], current: ordinary) == .done)
    var cancelled = StartupMode()
    cancelled.finish()
    #expect(cancelled.unavailable() == .done)
  }

  @Test func testNoPhantomHiDPI() {
    let logical = AirProfile.recommended
    let partial = AirMode(id: 3, size: logical, pixels: DesktopSize(3840, 1080), hz: 60)
    #expect(!partial.hiDPI)
    #expect(!partial.isStandardScale)
    #expect(partial.title == "1920×1080 非标准缩放 · 60 Hz")
    #expect(mode(1, 60, false).title == "1920×1080 1× · 60 Hz")
    #expect(mode(2, 60).title == "1920×1080 HiDPI · 60 Hz")
    let oversized = AirMode(id: 4, size: DesktopSize(Int.max, 1080), pixels: logical, hz: 60)
    #expect(!oversized.hiDPI)
    #expect(AirProfile.missing(in: [mode(1, 60, false)]).contains(logical))
    #expect(!AirProfile.missing(in: [mode(2, 60)]).contains(logical))
    let choices = AirProfile.choices([mode(1, 60, false)], size: logical, hiDPI: true,
                                     current: mode(1, 60, false))
    #expect(choices.isEmpty)
  }

  @Test func testRefreshPreferenceAndDuplicateIDs() {
    let current = mode(-1, 59.94)
    let choices = AirProfile.choices([mode(0, 60), mode(1, 75), mode(2, 59.94), current, mode(3, 0)],
                                     size: current.size, hiDPI: true, current: current)
    #expect(choices.map(\.milliHz) == [59940, 60000, 75000, 0])
    #expect(choices.first == current)
    #expect(current.rateText == "59.94 Hz")
    #expect(mode(2, 0).rateText == "系统自动")
    let fallback = AirProfile.choices([mode(1, 75), mode(2, 60)], size: current.size,
                                      hiDPI: true, current: mode(3, 0))
    #expect(fallback.first?.milliHz == 60000)
  }

  @Test func testRefreshLabelsDistinguishMillihertzAndTrimTrailingZeros() {
    let current = mode(1, 59.940)
    let options = AirProfile.choices([current, mode(2, 59.941), mode(3, 59.9401)],
                                     size: current.size, hiDPI: true, current: current)
    #expect(options.map(\.rateText) == ["59.94 Hz", "59.941 Hz"])
    #expect(mode(4, 60.001).rateText == "60.001 Hz")
    #expect(mode(5, 60.010).rateText == "60.01 Hz")
    #expect(mode(6, 60.100).rateText == "60.1 Hz")
    #expect(mode(7, 59.9999).rateText == "60 Hz")
    let invalidRates: [Double] = [.greatestFiniteMagnitude, .infinity, .nan, -1, 0]
    for invalid in invalidRates {
      #expect(mode(8, invalid).rateText == "系统自动")
    }
  }

  @Test func testDiagnosticsUnionPresetsWithBothDensities() {
    let classic = DesktopSize(1024, 768)
    let wide = DesktopSize(1680, 1050)
    let modes = [
      AirMode(id: 1, size: wide, pixels: wide.doubled, hz: 60),
      AirMode(id: 2, size: classic, pixels: classic, hz: 60),
      mode(3, 75), mode(4, 60, false), mode(5, 72)
    ]
    let reported = AirProfile.sizes(in: modes, includePresets: false)
    #expect(reported == [classic, wide, AirProfile.recommended])
    #expect(AirProfile.sizes(in: modes) == ([classic, wide] + AirProfile.presets).sorted())
    #expect(AirProfile.preferred(in: modes, size: DesktopSize(2304, 1296), current: modes[0]) == nil)
  }

  @Test func testQuickModePrefersHiDPIThenMatchingRefresh() {
    let current = mode(1, 75, false)
    let target = current.size
    let high60 = mode(2, 60)
    let high75 = mode(3, 75)
    let all = [current, high60, high75]
    #expect(AirProfile.quickMode(in: all, size: target, current: current) == high75)
    #expect(AirProfile.quickMode(in: [current, high60], size: target, current: current) == high60)
  }

  @Test func testQuickModeFallsBackOnlyToExactOrdinaryMode() {
    let current = mode(1, 75)
    let target = DesktopSize(1600, 900)
    let partial = AirMode(id: 2, size: target, pixels: DesktopSize(3200, 900), hz: 75)
    let low60 = AirMode(id: 3, size: target, pixels: target, hz: 60)
    let low75 = AirMode(id: 4, size: target, pixels: target, hz: 75)
    let all = [current, partial, low60, low75]
    #expect(AirProfile.quickMode(in: all, size: target, current: current) == low75)
    #expect(AirProfile.quickMode(in: [current, partial], size: target, current: current) == nil)
    #expect(AirProfile.quickMode(in: [], size: target, current: current) == nil)
    #expect(AirProfile.choices([partial], size: target, hiDPI: false, current: current).isEmpty)
  }

  @Test func testSingleChoiceMatchesRefreshMenuAcrossDensities() {
    let size = AirProfile.recommended
    let all = [mode(1, 59.94), mode(2, 60), mode(3, 0), mode(4, 75), mode(5, 60),
               mode(6, 59.94, false), mode(7, 75, false), mode(8, 0, false)]
    let scenarios: [[AirMode]] = [all, Array(all.reversed()), all.filter(\.hiDPI), all.filter { !$0.hiDPI }, []]
    for current in all + [mode(9, 59.97), mode(10, 60, false)] {
      for modes in scenarios {
        let high = AirProfile.choices(modes, size: size, hiDPI: true, current: current).first
        let low = AirProfile.choices(modes, size: size, hiDPI: false, current: current).first
        let expected = current.hiDPI ? (high ?? low) : (low ?? high)
        #expect(AirProfile.preferred(in: modes, size: size, current: current) == expected)
        #expect(AirProfile.quickMode(in: modes, size: size, current: current) == (high ?? low))
        let action = AirProfile.hiDPIAction(in: modes, size: size, current: current)
        #expect(action == (high.map(HiDPIAction.available) ?? .request(size)))
      }
    }
  }

  @Test func testQuickModeResolvesFractionalTiesAndUnknownRates() {
    let size = AirProfile.recommended
    let lower = mode(1, 59.94), higher = mode(2, 60), automatic = mode(3, 0)
    let modes = [automatic, lower, higher]
    #expect(AirProfile.quickMode(in: modes, size: size, current: mode(4, 59.97)) == higher)
    #expect(AirProfile.quickMode(in: modes, size: size, current: mode(5, 59.95)) == lower)
    #expect(AirProfile.quickMode(in: modes, size: size, current: mode(6, 0)) == automatic)
    #expect(AirProfile.quickMode(in: [lower, higher], size: size, current: automatic) == higher)
    let duplicate = mode(7, 60)
    #expect(AirProfile.quickMode(in: [higher, duplicate], size: size, current: duplicate) == duplicate)
    #expect(AirProfile.quickMode(in: [higher, duplicate], size: size, current: lower) == higher)
  }

  @Test func testDensityAndRefreshStayIndependent() {
    let fromSize = DesktopSize(2048, 1152)
    let high = AirMode(id: 63, size: fromSize, pixels: fromSize.doubled, hz: 75)
    let low = AirMode(id: 64, size: fromSize, pixels: fromSize, hz: 75)
    let target = AirProfile.recommended
    let modes = [mode(54, 75, false), mode(59, 60), mode(55, 75), mode(58, 60, false)]
    #expect(AirProfile.preferred(in: modes, size: target, current: high) == modes[2])
    #expect(AirProfile.preferred(in: modes, size: target, current: low) == modes[0])
    #expect(AirProfile.preferred(in: [modes[0]], size: target, current: high) == modes[0])
    #expect(AirProfile.hiDPIAction(in: modes, size: target, current: low) == .available(modes[2]))
    #expect(AirProfile.hiDPIAction(in: [modes[0]], size: target, current: high) == .request(target))
  }

  @Test func testExactCustomAndLowDensityOnlyModesCanRequestHiDPI() {
    let current = mode(55, 75)
    for size in [DesktopSize(640, 360), DesktopSize(1366, 768), DesktopSize(1024, 768),
                 DesktopSize(1680, 1050), DesktopSize(2560, 1440)] {
      let low = AirMode(id: 7, size: size, pixels: size, hz: 60)
      #expect(AirProfile.canRequest(size))
      #expect(AirProfile.hiDPIAction(in: [], size: size, current: current) == .request(size))
      #expect(AirProfile.hiDPIAction(in: [low], size: size, current: low) == .request(size))
    }
    for size in [DesktopSize(639, 480), DesktopSize(800, 359), DesktopSize(2561, 1440),
                 DesktopSize(2560, 1441), DesktopSize(Int.min, Int.max)] {
      #expect(!AirProfile.canRequest(size))
      #expect(AirProfile.hiDPIAction(in: [], size: size, current: current) == .unsupported)
    }
    let native = DesktopSize(3008, 1692)
    let existing = AirMode(id: 8, size: native, pixels: native.doubled, hz: 60)
    #expect(AirProfile.hiDPIAction(in: [existing], size: native, current: current) == .available(existing))
  }
}
