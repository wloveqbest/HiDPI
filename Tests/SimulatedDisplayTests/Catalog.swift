import CoreGraphics
import Foundation
import XCTest

@testable import HiDPICore

final class Catalog: XCTestCase {
  var m: MockScreen { MockScreen.s }
  var catalog: DisplayCatalog { DisplayCatalog(DisplayIdentity(2))! }
  override func setUp() { MockScreen.s = MockScreen() }
  func testHeadlessExternalMirrorMaster() throws {
    let previous = DisplayIdentity(2)
    m.mirror = 1
    m.mirrorSource = 2
    XCTAssertFalse(previous.available)
    let screen = DisplayIdentity(2)
    XCTAssertTrue(screen.available)
    XCTAssertFalse(DisplayIdentity(1).available)
    m.sinkIsBuiltin = 0
    XCTAssertFalse(screen.available)
    m.sinkIsBuiltin = 1
    m.mirrorSource = 0
    XCTAssertFalse(screen.available)
  }
  func testModeTable() throws {
    let c = catalog
    XCTAssertEqual(c.modes.map(\.modeID), [1, 2, 3, 4, 0, 10])
    XCTAssertEqual(c.choices(DesktopSize(2048, 1152)).map(\.modeID), [2, 1, 3, 4])
    XCTAssertEqual(c.choices(DesktopSize(2048, 1152), hiDPI: false).map(\.modeID), [10])
    XCTAssertEqual(c.current.modeID, 0)
    XCTAssertTrue(c.report.contains("4d67:2753"))
    XCTAssertTrue(c.report.contains("59.94 Hz"))
    XCTAssertTrue(c.report.contains("系统自动"))
    m.expanded = []
    XCTAssertEqual(catalog.modes.map(\.modeID), [0, 10])
    m.ordinary = []
    XCTAssertNil(DisplayCatalog(c.screen))
  }
  func testMalformedRatesDoNotMasqueradeAsAutomaticRefresh() throws {
    let automatic = CGDisplayMode(4, 2048, 1152, 2, 0)
    let badRates: [Double] = [.nan, .infinity, -1, 0.0001, 9999.9999, 10000]
    let invalid = badRates.map { CGDisplayMode(4, 2048, 1152, 2, $0) }
    m.expanded = invalid + [automatic]
    let c = catalog
    let choice = try XCTUnwrap(c.quickMode(DesktopSize(2048, 1152)))
    XCTAssertEqual(choice.milliHz, 0)
    try c.switchTo(choice, keepForSession: false, expecting: c.current)
    XCTAssertTrue(m.current === automatic)
    for mode in invalid + [CGDisplayMode(7, 0, 0)] {
      m.current = mode
      XCTAssertNil(DisplayCatalog.read(2))
      XCTAssertNil(DisplayCatalog(c.screen))
    }
  }
  func testNonstandardCurrentModeIsReadableButCannotSupplyARestoreHandle() throws {
    m.current = try XCTUnwrap(m.expanded.first { $0.ioDisplayModeID == 6 })
    let c = catalog
    let target = try XCTUnwrap(c.quickMode(c.current.size))
    XCTAssertEqual(c.current.pixels, DesktopSize(6144, 3456))
    XCTAssertTrue(c.report.contains("当前 2048×1152 非标准缩放 · 60 Hz · 渲染 6144×3456"))
    XCTAssertFalse(c.contains(c.current))
    XCTAssertFalse(c.listsCurrentRendering)
    XCTAssertFalse(PreviewRequest(c, target: target).canStart(in: c))
    for session in [false, true] {
      XCTAssertThrowsError(try c.switchTo(target, keepForSession: session, expecting: c.current))
    }
    XCTAssertTrue(m.logs.isEmpty)
  }
  func testOverlappingListsKeepFirstHandleAndFullModeIdentity() throws {
    let first = CGDisplayMode(42, 1920, 1080, 2, 60)
    let fractional = CGDisplayMode(42, 1920, 1080, 2, 59.94)
    let low = CGDisplayMode(42, 1920, 1080, 1, 60)
    let other = CGDisplayMode(42, 1600, 900, 2, 60)
    m.expanded = [first, fractional, low, other, first]
    m.ordinary = [CGDisplayMode(42, 1920, 1080, 2, 60), m.original]
    let c = catalog
    let size = AirProfile.recommended
    XCTAssertEqual(c.modes.count, 5)
    XCTAssertEqual(c.choices(size).map(\.milliHz), [60000, 59940])
    XCTAssertEqual(c.choices(size, hiDPI: false), [c.modes[2]])
    XCTAssertEqual(c.quickMode(size), c.modes[0])
    XCTAssertEqual(c.quickMode(DesktopSize(1600, 900)), c.modes[3])
    XCTAssertEqual(c.availability(of: c.modes[2]), .missing)
    XCTAssertEqual(c.availability(of: c.modes[1]), .scaled)
    let absent = AirMode(id: 42, size: size, pixels: size.doubled, hz: 75)
    XCTAssertFalse(c.contains(absent))
    XCTAssertEqual(c.availability(of: absent), .missing)
    try c.switchTo(c.modes[0], keepForSession: false, expecting: c.current)
    XCTAssertTrue(m.current === first)
  }
  func testReconnectReplacesHandlesAndReevaluatesPresetRates() throws {
    let size = DesktopSize(2048, 1152)
    let old = catalog
    let target = try XCTUnwrap(old.quickMode(size))
    XCTAssertEqual(target.milliHz, 75000)
    let replacement = CGDisplayMode(2, 2048, 1152, 2, 75)
    m.expanded = [replacement, CGDisplayMode(1)]
    let newCurrent = CGDisplayMode(11, 2560, 1440, 1, 60)
    m.current = newCurrent
    m.ordinary.append(newCurrent)
    let fresh = catalog
    XCTAssertTrue(fresh.contains(target))
    XCTAssertEqual(fresh.quickMode(size)?.milliHz, 60000)
    try fresh.switchTo(target, keepForSession: false, expecting: fresh.current)
    XCTAssertTrue(m.current === replacement)
    m.expanded = []
    let ordinary = catalog
    XCTAssertFalse(ordinary.contains(target))
    XCTAssertEqual(ordinary.availability(of: target), .missing)
    XCTAssertEqual(ordinary.quickMode(size)?.hiDPI, false)
  }
  func testLargeOverlapRetainsReportOrderAndOneChoicePerRate() throws {
    let entries = (1...1024).map { CGDisplayMode(Int32($0)) }
    m.expanded = entries
    m.ordinary = Array(entries.reversed()) + [m.original]
    let c = catalog
    XCTAssertEqual(c.modes.map(\.modeID), entries.map(\.ioDisplayModeID) + [0])
    XCTAssertEqual(c.choices(DesktopSize(2048, 1152)), [c.modes[0]])
    for size in AirProfile.presets {
      XCTAssertEqual(c.quickMode(size), AirProfile.quickMode(in: c.modes, size: size, current: c.current))
    }
  }
  func testIdentityAndScreenGuard() throws {
    let s = DisplayIdentity(2)
    XCTAssertTrue(s.available && s.isTarget)
    XCTAssertEqual(
      try s.overrideStore().path,
      "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-4d67/DisplayProductID-2753")
    XCTAssertFalse(DisplayIdentity(0).available)
    for mutate: (MockScreen) -> Void in [
      { $0.builtin = 1 }, { $0.online = 0 }, { $0.active = 0 }, { $0.mirror = 1 },
      { $0.serial = 99 }, { $0.vendor = 99 }, { $0.model = 99 },
    ] {
      MockScreen.s = MockScreen()
      mutate(m)
      XCTAssertNil(DisplayCatalog(s))
      XCTAssertThrowsError(try s.overrideStore())
    }
    MockScreen.s = MockScreen()
    m.rotation = 90
    XCTAssertThrowsError(try s.overrideStore())
    m.model = 0xffff
    m.rotation = 0
    XCTAssertFalse(DisplayIdentity(2).isTarget)
    XCTAssertThrowsError(try DisplayIdentity(2).overrideStore())
    m.current = nil
    XCTAssertNil(DisplayCatalog(DisplayIdentity(2)))
  }
  func testSecondaryDisplayRemainsReadableButNeverReceivesWrites() throws {
    let c = catalog
    let target = c.modes[1]
    let request = PreviewRequest(c, target: target)
    XCTAssertTrue(c.screen.isMainExternal)
    XCTAssertTrue(c.screen.supportsStartup)
    m.mainID = 1
    XCTAssertFalse(c.screen.isMainExternal)
    XCTAssertFalse(c.screen.supportsStartup)
    XCTAssertTrue(c.screen.available)
    XCTAssertTrue(catalog.contains(target))
    XCTAssertFalse(request.canStart(in: catalog))
    XCTAssertThrowsError(try c.screen.overrideStore())
    XCTAssertThrowsError(try c.switchTo(target, keepForSession: true, expecting: c.current))
    XCTAssertTrue(m.logs.isEmpty)
  }
  func testRotationInvalidatesOldRequestButAllowsFreshBasicControls() throws {
    let c = catalog
    let request = PreviewRequest(c, target: c.modes[1])
    m.rotation = 90
    XCTAssertFalse(c.screen.available)
    XCTAssertFalse(catalog.screen.supportsStartup)
    XCTAssertFalse(request.canStart(in: catalog))
    XCTAssertThrowsError(try catalog.screen.overrideStore())
    XCTAssertThrowsError(try c.switchTo(request.target, keepForSession: false, expecting: c.current))
    XCTAssertTrue(m.logs.isEmpty)
    m.model = 0x1234
    let fresh = catalog
    XCTAssertFalse(fresh.screen.isTarget)
    XCTAssertTrue(PreviewRequest(fresh, target: request.target).canStart(in: fresh))
    try fresh.switchTo(request.target, keepForSession: false, expecting: fresh.current)
    XCTAssertEqual(DisplayCatalog.read(2), request.target)
  }
  func testRequestRoundTrip() throws {
    let c = catalog
    let req = PreviewRequest(c, target: c.modes[1])
    let decoded = try JSONDecoder().decode(PreviewRequest.self, from: JSONEncoder().encode(req))
    XCTAssertEqual(decoded.initial, c.current)
    XCTAssertEqual(decoded.screen, c.screen)
    XCTAssertEqual(decoded.target, c.modes[1])
    m.serial = 24
    XCTAssertFalse(decoded.screen.available)
  }
  func testPreviewRequiresBothModesInSameFreshCatalog() throws {
    let initial = catalog
    let request = PreviewRequest(initial, target: initial.modes[1])
    XCTAssertTrue(request.canStart(in: initial))
    XCTAssertFalse(PreviewRequest(initial, target: initial.current).canStart(in: initial))
    m.expanded = m.expanded.filter { $0 !== m.original }
    m.ordinary = []
    XCTAssertEqual(catalog.current, initial.current)
    XCTAssertFalse(request.canStart(in: catalog))
    m.ordinary = [m.original]
    m.expanded.removeAll { $0.ioDisplayModeID == request.target.modeID }
    XCTAssertFalse(request.canStart(in: catalog))
    XCTAssertTrue(m.logs.isEmpty)
  }
  func testLoginWaitsForARecoverableDesktop() throws {
    let before = catalog.current
    m.expanded = [CGDisplayMode(3, 1920, 1080, 2, 75)]
    m.ordinary = []
    XCTAssertFalse(catalog.listsCurrentRendering)
    m.ordinary = [CGDisplayMode(88, 2560, 1440, 1, 60)]
    XCTAssertFalse(catalog.listsCurrentRendering)
    m.ordinary = [CGDisplayMode(88, 2560, 1440, 1, 75)]
    let fresh = catalog
    XCTAssertTrue(fresh.listsCurrentRendering)
    XCTAssertFalse(fresh.contains(before))
    XCTAssertFalse(PreviewRequest(fresh, target: fresh.modes[0]).canStart(in: fresh))
    XCTAssertTrue(m.logs.isEmpty)
    try fresh.switchTo(fresh.modes[0], keepForSession: true, expecting: before)
    XCTAssertEqual(DisplayCatalog.read(2), fresh.modes[0])
  }
  func testNoWriteIfStale() throws {
    let c = catalog
    let mode = c.modes[1]
    for mutate: (MockScreen) -> Void in [
      { $0.online = 0 }, { $0.serial = 0 }, { $0.current = $0.expanded.first },
      { $0.current = nil }, { $0.current = CGDisplayMode(100, 2560, 1440, 1, 75) },
      { $0.current = CGDisplayMode(0, 2560, 1440, 1, 60) },
    ] {
      MockScreen.s = MockScreen()
      mutate(m)
      XCTAssertThrowsError(try c.switchTo(mode, keepForSession: false, expecting: c.current))
      XCTAssertTrue(m.logs.isEmpty)
    }
    MockScreen.s = MockScreen()
    let invalid = AirMode(id: 2, size: mode.size, pixels: mode.pixels, hz: 144)
    XCTAssertThrowsError(try c.switchTo(invalid, keepForSession: true, expecting: c.current))
    XCTAssertTrue(m.logs.isEmpty)
  }
  func testNoBadHandleAfterRefresh() throws {
    let c = catalog
    let target = c.modes[1]
    m.expanded.removeAll(where: { $0.ioDisplayModeID == target.modeID })
    let fresh = catalog
    XCTAssertThrowsError(try fresh.switchTo(target, keepForSession: false, expecting: c.current))
    XCTAssertTrue(m.logs.isEmpty)
    XCTAssertThrowsError(try c.switchTo(target, keepForSession: false, expecting: c.current))
    XCTAssertTrue(m.logs.isEmpty)
    let replacement = CGDisplayMode(2, 2048, 1152, 2, 75)
    m.expanded.append(replacement)
    try c.switchTo(target, keepForSession: false, expecting: c.current)
    XCTAssertTrue(m.current === replacement)
  }
  func testPreviewRequiresAnExactRestoreModeThroughConfirmation() throws {
    let c = catalog
    let target = c.modes[1]
    m.ordinary = []
    m.expanded.removeAll { $0 === m.original }
    m.expanded.append(CGDisplayMode(88, 2560, 1440, 1, 75))
    XCTAssertThrowsError(try c.switchTo(target, keepForSession: false, expecting: c.current))
    XCTAssertTrue(m.logs.isEmpty)
    m.ordinary = [m.original]
    try c.switchTo(target, keepForSession: false, expecting: c.current)
    let preview = catalog
    m.ordinary = []
    XCTAssertThrowsError(try preview.switchTo(target, keepForSession: true, expecting: target,
                                               requiring: c.current))
    XCTAssertEqual(m.logs, ["begin", "stage 2 2", "finish 0"])
    m.terminate()
    XCTAssertEqual(DisplayCatalog.read(2), c.current)
  }
  func testReconfigurationWhileStagingCancelsTransaction() throws {
    let c = catalog
    for change: (MockScreen) -> Void in [
      { $0.mainID = 1 }, { $0.serial = 99 }, { $0.current = $0.expanded.first },
    ] {
      MockScreen.s = MockScreen()
      m.onStage = change
      XCTAssertThrowsError(try c.switchTo(c.modes[1], keepForSession: true, expecting: c.current))
      XCTAssertEqual(m.logs, ["begin", "stage 2 2", "cancel"])
      XCTAssertTrue(m.session === m.original)
    }
  }
  func testStagingCannotReplaceTargetWithRenumberedMode() throws {
    for session in [false, true] {
      MockScreen.s = MockScreen()
      let c = catalog, target = c.modes[1]
      m.onStage = { screen in
        screen.expanded.removeAll { $0.ioDisplayModeID == target.modeID }
        screen.expanded.append(CGDisplayMode(82, 2048, 1152, 2, 75))
      }
      XCTAssertThrowsError(try c.switchTo(target, keepForSession: session, expecting: c.current))
      XCTAssertEqual(m.logs, ["begin", "stage 2 2", "cancel"])
      XCTAssertTrue(m.current === m.original && m.session === m.original)
    }
  }
  func testConfirmationCancelsIfOriginalDisappearsDuringStaging() throws {
    let c = catalog, target = c.modes[1]
    try c.switchTo(target, keepForSession: false, expecting: c.current)
    let preview = catalog
    m.onStage = { screen in
      screen.expanded.removeAll { $0 === screen.original }
      screen.ordinary = [CGDisplayMode(88, 2560, 1440, 1, 75)]
    }
    XCTAssertThrowsError(try preview.switchTo(target, keepForSession: true, expecting: target,
                                               requiring: c.current))
    XCTAssertEqual(m.logs, ["begin", "stage 2 2", "finish 0", "begin", "stage 2 2", "cancel"])
    m.terminate()
    XCTAssertEqual(DisplayCatalog.read(2), c.current)
  }
  func testLoginAcceptsOnlyEquivalentCurrentRenderingAfterStaging() throws {
    for hz in [60.0, 75.0] {
      MockScreen.s = MockScreen()
      let c = catalog, target = c.modes[1]
      m.onStage = { screen in
        screen.expanded.removeAll { $0 === screen.original }
        screen.ordinary = [CGDisplayMode(88, 2560, 1440, 1, hz)]
      }
      if hz == 75 {
        try c.switchTo(target, keepForSession: true, expecting: c.current)
        XCTAssertEqual(m.logs, ["begin", "stage 2 2", "finish 1"])
        XCTAssertEqual(DisplayCatalog.read(2), target)
      } else {
        XCTAssertThrowsError(try c.switchTo(target, keepForSession: true, expecting: c.current))
        XCTAssertEqual(m.logs, ["begin", "stage 2 2", "cancel"])
        XCTAssertTrue(m.session === m.original)
      }
    }
  }
  func testPreviewThenProcessExit() throws {
    let c = catalog
    let target = c.modes[1]
    try c.switchTo(target, keepForSession: false, expecting: c.current)
    XCTAssertEqual(DisplayCatalog.read(2), target)
    XCTAssertEqual(m.logs, ["begin", "stage 2 2", "finish 0"])
    m.terminate()
    XCTAssertEqual(DisplayCatalog.read(2), c.current)
  }
  func testPreviewThenSessionConfirm() throws {
    let c = catalog
    let target = c.modes[1]
    try c.switchTo(target, keepForSession: false, expecting: c.current)
    let fresh = catalog
    XCTAssertThrowsError(try fresh.switchTo(target, keepForSession: true, expecting: c.current))
    try fresh.switchTo(target, keepForSession: true, expecting: target, requiring: c.current)
    XCTAssertEqual(m.logs, ["begin", "stage 2 2", "finish 0", "begin", "stage 2 2", "finish 1"])
    m.terminate()
    XCTAssertEqual(DisplayCatalog.read(2), target)
    m.logout()
    XCTAssertEqual(DisplayCatalog.read(2), c.current)
  }
  func testTransactionalFailure() throws {
    let cases = [
      "begin": ["begin"], "nil": ["begin"], "stage": ["begin", "stage 2 2", "cancel"],
      "finish": ["begin", "stage 2 2", "finish 0"],
    ]
    for (fault, expected) in cases {
      MockScreen.s = MockScreen()
      let c = catalog
      m.failure = fault
      XCTAssertThrowsError(try c.switchTo(c.modes[1], keepForSession: false, expecting: c.current))
      XCTAssertEqual(m.logs, expected)
      XCTAssertEqual(DisplayCatalog.read(2), c.current)
    }
  }
}
