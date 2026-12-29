import Testing
@testable import HiDPICore

struct HiDPIAvailabilityTests {
  @Test func nativeRequiresBothDoubleDensityAndPanelFlag() {
    let points = DesktopSize(1280, 720)
    let mode = AirMode(id: 23, size: points, pixels: DesktopSize(2560, 1440), hz: 75)
    #expect(HiDPIAvailability(mode: mode, isNative: true) == .native)
    #expect(HiDPIAvailability(mode: mode, isNative: false) == .scaled)
  }

  @Test func scaledUsesTheReportedFlagRegardlessOfDesktopSize() {
    for points in [DesktopSize(1920, 1080), DesktopSize(2048, 1152), DesktopSize(2560, 1440)] {
      let mode = AirMode(id: 55, size: points, pixels: points.doubled, hz: 75)
      #expect(HiDPIAvailability(mode: mode, isNative: false) == .scaled)
    }
  }

  @Test func absentOrdinaryAndPartialModesNeverQualify() {
    let points = DesktopSize(2560, 1440)
    let ordinary = AirMode(id: 75, size: points, pixels: points, hz: 75)
    let partial = AirMode(id: 99, size: points, pixels: DesktopSize(5120, 1440), hz: 60)
    for flag in [true, false] {
      #expect(HiDPIAvailability(mode: nil, isNative: flag) == .missing)
      #expect(HiDPIAvailability(mode: ordinary, isNative: flag) == .missing)
      #expect(HiDPIAvailability(mode: partial, isNative: flag) == .missing)
    }
  }

  @Test func menuLabelsAndDetailsDescribeTheThreeStates() {
    #expect(HiDPIAvailability.native.rawValue == "原生 HiDPI")
    #expect(HiDPIAvailability.scaled.rawValue == "缩放 HiDPI")
    #expect(HiDPIAvailability.missing.rawValue == "无 HiDPI")
    let details = [HiDPIAvailability.native.detail, HiDPIAvailability.scaled.detail,
                   HiDPIAvailability.missing.detail]
    #expect(Set(details).count == 3)
    #expect(details.allSatisfy { $0.contains("2×") })
  }
}
