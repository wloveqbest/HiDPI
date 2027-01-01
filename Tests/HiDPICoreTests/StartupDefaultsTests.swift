import Foundation
import Testing
@testable import HiDPICore

struct StartupDefaultsTests {
  private let size = DesktopSize(2048, 1152)
  private func mode(_ id: Int32, _ hz: Double, high: Bool = true) -> AirMode {
    AirMode(id: id, size: size, pixels: high ? size.doubled : size, hz: hz)
  }

  @Test func testCodableKeepsIndependentColorAndRefreshChoices() throws {
    let colors: [StartupColor] = [.unchanged, .system, .file("/Library/ColorSync/Profiles/屏幕 A.ICM")]
    let rates: [Int?] = [nil, 0, 59_941]
    for color in colors {
      for rate in rates {
        let saved = StartupDefaults(size: size, hiDPI: false, milliHz: rate, color: color)
        let data = try JSONEncoder().encode(saved)
        let decoded = try JSONDecoder().decode(StartupDefaults.self, from: data)
        #expect(decoded == saved)
        #expect(decoded.isValid)
      }
    }
    #expect(StartupDefaults.standard == StartupDefaults(size: DesktopSize(1920, 1080),
      hiDPI: true, milliHz: nil, color: .unchanged))
  }

  @Test func testExactRefreshAndDensitySurviveModeIDChanges() {
    let saved = StartupDefaults(size: size, hiDPI: true, milliHz: 59_941, color: .system)
    let almost = mode(51, 59.94)
    let ordinary = mode(52, 59.941, high: false)
    let wrongSize = AirMode(id: 53, size: AirProfile.recommended,
                            pixels: AirProfile.recommended.doubled, hz: 59.941)
    let wrong = [almost, ordinary, wrongSize, mode(54, 60)]
    #expect(saved.target(in: wrong, current: almost) == nil)
    for id in [Int32(1), 25, 99] {
      let exact = mode(id, 59.941)
      #expect(saved.target(in: wrong + [exact], current: almost) == exact)
    }
    let active = mode(2, 59.941)
    #expect(saved.target(in: [mode(3, 59.941), active], current: active) == active)
  }

  @Test func testLoginSkipsRenumberedModeButAppliesRealChanges() {
    let saved = StartupDefaults(size: size, hiDPI: true, milliHz: 75_000, color: .system)
    let target = mode(10, 75)
    var startup = StartupMode()
    #expect(startup.observe([target], current: mode(11, 75), defaults: saved) == .done)
    #expect(startup.isFinished)
    for other in [mode(10, 74.999), mode(10, 75, high: false)] {
      var fresh = StartupMode()
      #expect(fresh.observe([target], current: other, defaults: saved) == .apply(target))
    }
  }

  @Test func testExplicitAutomaticAndFollowCurrentAreDifferent() {
    let auto = StartupDefaults(size: size, hiDPI: false, milliHz: 0, color: .unchanged)
    let follow = StartupDefaults(size: size, hiDPI: false, milliHz: nil, color: .unchanged)
    let current = mode(1, 75), regular = mode(2, 75, high: false)
    let automatic = mode(3, 0, high: false)
    let modes = [current, automatic, regular]
    #expect(auto.target(in: modes, current: current) == automatic)
    #expect(auto.target(in: [current, regular], current: current) == nil)
    #expect(follow.target(in: modes, current: current) == regular)
    #expect(follow.target(in: [current], current: current) == nil)
  }

  @Test func singleTargetMatchesMenuForExactAndFollowCurrentRates() {
    let partial = AirMode(id: 9, size: size, pixels: DesktopSize(4096, 1152), hz: 60)
    let modes = [mode(1, 0), mode(2, 59.94), mode(3, 60), mode(4, 60), mode(5, 75),
                 mode(6, 75, high: false), mode(7, 60, high: false), partial]
    let rates: [Int?] = [nil, 0, 59_940, 59_941, 60_000, 75_000]
    for list in [modes, Array(modes.reversed()), [partial]] {
      for current in [modes[0], modes[2], modes[3], modes[5], mode(10, 59.97)] {
        for high in [false, true] {
          let menu = AirProfile.choices(list, size: size, hiDPI: high, current: current)
          for rate in rates {
            let saved = StartupDefaults(size: size, hiDPI: high, milliHz: rate, color: .unchanged)
            let expected = menu.first { rate == nil || $0.milliHz == rate }
            #expect(saved.target(in: list, current: current) == expected)
          }
        }
      }
    }
  }

  @Test func testKnownNonWidescreenModeCanBeSaved() {
    let other = DesktopSize(1280, 1024)
    let ordinary = AirMode(id: 20, size: other, pixels: other, hz: 75)
    let saved = StartupDefaults(size: other, hiDPI: false, milliHz: 75_000, color: .system)
    #expect(saved.target(in: [ordinary], current: mode(1, 75)) == ordinary)
  }

  @Test func testInvalidDataNeverSelectsAMode() throws {
    let current = mode(1, 75)
    let badPaths = ["", "local.icc", "~/local.icc", "file:///x.icc", "/tmp/../file.icc",
                    "/name.icc/", "/tmp/file.icc.bak", "/tmp/first\0second.icc"]
    for path in badPaths {
      let saved = StartupDefaults(size: size, hiDPI: true, milliHz: 75_000, color: .file(path))
      let decoded = try JSONDecoder().decode(StartupDefaults.self, from: JSONEncoder().encode(saved))
      #expect(!decoded.isValid)
      #expect(decoded.target(in: [current], current: current) == nil)
    }
    for bad in [DesktopSize(0, 900), DesktopSize(1920, -1), DesktopSize(Int.max, 1080)] {
      #expect(!StartupDefaults(size: bad, hiDPI: true, milliHz: nil, color: .system).isValid)
    }
    for bad in [-1, 10_000_000, Int.max] {
      #expect(!StartupDefaults(size: size, hiDPI: true, milliHz: bad, color: .system).isValid)
    }
    #expect(throws: DecodingError.self) {
      try JSONDecoder().decode(StartupDefaults.self, from: Data("{}".utf8))
    }
  }

  @Test func testStartupRetriesMissingExactRateOncePerObservation() {
    let saved = StartupDefaults(size: size, hiDPI: false, milliHz: 75_000, color: .unchanged)
    let current = mode(1, 75), wrong = mode(2, 60, high: false), wanted = mode(3, 75, high: false)
    var startup = StartupMode()
    for _ in 0..<4 {
      #expect(startup.observe([current, wrong], current: current, defaults: saved) == .retry)
    }
    var timedOut = startup
    #expect(timedOut.observe([current, wrong], current: current, defaults: saved) == .done)
    #expect(timedOut.isFinished)
    #expect(startup.observe([current, wanted], current: current, defaults: saved) == .apply(wanted))
    #expect(startup.observe([current, wanted], current: current, defaults: saved) == .done)
  }
}
