import Foundation
import Testing
@testable import HiDPICore

struct ColorProfileTests {
  private let factory = "/Library/ColorSync/Profiles/Displays/H27T22C-12345678-1234-1234-1234-123456789ABC.icc"

  @Test func testOnlyDailyProfilesProbedAndSelectedOnce() {
    var paths = [String]()
    let state = DisplayColor(factory: factory, custom: DisplayColor.p3)
    let rows = state.choices(screenName: "H27T22C") { paths.append($0); return true }
    #expect(paths == [DisplayColor.sRGB])
    #expect(rows.map(\.name) == ["系统默认（H27T22C）", "sRGB", "Display P3"])
    #expect(rows.filter(\.checked).map(\.name) == ["Display P3"])
    #expect(state.displayName == "Display P3")
  }

  @Test func testMissingBuiltinNeverMakesFakeChoice() {
    let state = DisplayColor(factory: nil, custom: nil)
    let rows = state.choices(screenName: "外接屏") { _ in false }
    #expect(rows.count == 1)
    #expect(rows.first?.checked == true)
    #expect(state.displayName == "系统默认")
  }

  @Test func testEquivalentFactoryIsOnlyListedOnce() {
    for active in [nil, DisplayColor.sRGB] {
      let state = DisplayColor(factory: DisplayColor.sRGB, custom: active)
      #expect(state.selected == nil)
      #expect(state.target(DisplayColor.sRGB) == nil)
      #expect(state.target(DisplayColor.p3) == DisplayColor.p3)
      let rows = state.choices(screenName: "屏幕") { _ in true }
      #expect(rows.map(\.name) == ["系统默认（屏幕）", "Display P3"])
      #expect(rows.filter(\.checked).count == 1)
    }
  }

  @Test func testCustomCalibrationSurvivesFilteringWithoutUUID() {
    let state = DisplayColor(factory: nil, custom: factory)
    let rows = state.choices(screenName: "外接屏") { _ in true }
    #expect(state.displayName == "H27T22C")
    #expect(rows.last?.name == "自定 · H27T22C")
    #expect(rows.last?.path == factory)
    #expect(rows.filter(\.checked).count == 1)
  }

  @Test func testCustomNameIsNotMistakenForBuiltin() {
    let path = "/Library/ColorSync/Profiles/Display P3.icc"
    let state = DisplayColor(factory: factory, custom: path)
    let rows = state.choices(screenName: "H27T22C") { _ in true }
    #expect(rows.count == 4)
    #expect(rows.filter(\.checked).map(\.name) == ["自定 · Display P3"])
    #expect(rows.last?.path == path)
    #expect(state.target(factory) == nil)
  }

  @Test func compactLabelsIdentifyBuiltinsByPathAndMatchCustomMenuItems() {
    #expect(DisplayColor(factory: factory, custom: factory).profileLabel == "系统默认")
    #expect(DisplayColor(factory: factory, custom: DisplayColor.p3).profileLabel == "Display P3")
    #expect(DisplayColor(factory: factory, custom: DisplayColor.sRGB).profileLabel == "sRGB")
    for name in ["Display P3", "sRGB", "不更改颜色", "系统默认", "读取失败"] {
      let custom = DisplayColor(factory: factory, custom: "/fixture/\(name).icc")
      let checked = custom.choices(screenName: "H27T22C") { _ in true }.filter(\.checked)
      #expect(custom.profileLabel == "自定 · " + name)
      #expect(checked.map(\.name) == [custom.profileLabel])
    }
  }

  @Test func testCurrentPathStaysVisibleWhenFileIsUnavailable() {
    let state = DisplayColor(factory: factory, custom: DisplayColor.sRGB)
    let rows = state.choices(screenName: "H27T22C") { _ in false }
    #expect(rows.map(\.name) == ["系统默认（H27T22C）", "sRGB"])
    #expect(rows.last?.checked == true)
    #expect(state.target(nil) == nil)
    #expect(state.displayName == "sRGB")
  }

  @Test func testCustomIcmLabelHasNoControlCharacters() {
    let state = DisplayColor(factory: nil, custom: "/Users/test/My\tCalibration.ICM")
    #expect(state.displayName == "My Calibration")
  }

  @Test func manualChangeRespectsAnExternalSelectionButAllowsANoOp() {
    let snapshot = DisplayColor(factory: factory, custom: DisplayColor.p3)
    let now = DisplayColor(factory: factory, custom: DisplayColor.sRGB)
    #expect(now.update(to: nil, expecting: snapshot) == .stale)
    #expect(now.update(to: DisplayColor.p3, expecting: snapshot) == .stale)
    #expect(now.update(to: DisplayColor.sRGB, expecting: snapshot) == .unchanged)
    #expect(now.update(to: DisplayColor.p3) == .apply(DisplayColor.p3))
    #expect(now.update(to: factory, expecting: now) == .apply(nil))
  }

  @Test func previewPreservesEditsOnTheSameProfileAndAllowsADifferentTiming() {
    let original = DisplayColor(factory: factory, custom: DisplayColor.p3)
    for path in [factory, nil] {
      let changed = DisplayColor(factory: path, custom: DisplayColor.sRGB)
      #expect(changed.update(to: nil, expecting: original, afterPreview: true) == .stale)
      #expect(changed.update(to: DisplayColor.sRGB, expecting: original, afterPreview: true) == .unchanged)
    }
    let other = DisplayColor(factory: "/Library/Other.icc", custom: nil)
    #expect(other.update(to: DisplayColor.p3, expecting: original, afterPreview: true) == .apply(DisplayColor.p3))
    #expect(other.update(to: DisplayColor.p3, expecting: original) == .stale)
  }

  @Test func changedOrLostFactoryBlocksWritesAndReadback() {
    let snapshot = DisplayColor(factory: factory, custom: DisplayColor.p3)
    for changed in [nil, "/Library/Other.icc"] {
      let now = DisplayColor(factory: changed, custom: DisplayColor.p3)
      #expect(now.update(to: DisplayColor.sRGB, expecting: snapshot) == .stale)
      #expect(now.update(to: DisplayColor.p3, expecting: snapshot) == .unchanged)
      #expect(!now.confirms(DisplayColor.p3, from: snapshot))
    }
  }

  @Test func partialColorRecordCanSetCustomButCannotResetWithoutFactory() {
    let partial = DisplayColor(factory: nil, custom: DisplayColor.p3)
    let complete = DisplayColor(factory: factory, custom: DisplayColor.p3)
    #expect(partial.update(to: nil) == .missingFactory)
    #expect(partial.update(to: nil, expecting: partial) == .missingFactory)
    #expect(partial.update(to: DisplayColor.sRGB, expecting: partial) == .apply(DisplayColor.sRGB))
    #expect(complete.update(to: nil, expecting: partial) == .apply(nil))
    let changed = DisplayColor(factory: factory, custom: DisplayColor.sRGB)
    #expect(changed.update(to: nil, expecting: partial) == .stale)
    #expect(changed.confirms(DisplayColor.sRGB, from: partial))
    #expect(!changed.confirms(DisplayColor.p3, from: partial))
  }

  @Test func factoryArrivingLateKeepsAnEquivalentSelection() {
    let partial = DisplayColor(factory: nil, custom: factory)
    for custom in [factory, nil] {
      let now = DisplayColor(factory: factory, custom: custom)
      #expect(now.update(to: DisplayColor.p3, expecting: partial) == .apply(DisplayColor.p3))
      #expect(now.update(to: nil, expecting: partial) == .unchanged)
    }
    let edited = DisplayColor(factory: factory, custom: DisplayColor.sRGB)
    #expect(edited.update(to: DisplayColor.p3, expecting: partial) == .stale)
  }

  @Test func readbackChecksEffectiveProfileAndKnownFactory() {
    let before = DisplayColor(factory: factory, custom: DisplayColor.p3)
    let reset = DisplayColor(factory: factory, custom: nil)
    #expect(reset.update(to: factory, expecting: before) == .unchanged)
    #expect(reset.confirms(nil, from: before))
    #expect(!before.confirms(nil, from: before))
    #expect(!reset.confirms(DisplayColor.sRGB, from: before))
    let partial = DisplayColor(factory: nil, custom: DisplayColor.p3)
    #expect(reset.confirms(factory, from: partial))
    #expect(!DisplayColor(factory: nil, custom: nil).confirms(nil, from: partial))
  }

  #if os(macOS)
  @Test func testSelectedFileVerificationRejectsEmptyAndMalformedPaths() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".icc")
    try Data().write(to: file, options: .withoutOverwriting)
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(!ColorProfileCatalog.available(file.path))
    #expect(!ColorProfileCatalog.verified(file.path))
    #expect(!ColorProfileCatalog.verified(""))
    #expect(!ColorProfileCatalog.verified(DisplayColor.p3 + "\0.icc"))
    #expect(!ColorProfileCatalog.verified("relative.icm"))
  }
  #endif
}
