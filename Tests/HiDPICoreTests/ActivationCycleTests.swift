import Testing
@testable import HiDPICore

struct ActivationCycleTests {
  @Test func noAttemptAfterFailedPreflight() {
    var calls = [Bool]()
    let result = ActivationCycle.run(ready: { false }, safeToEnable: { true },
      configure: { calls.append($0); return 0 }, wait: { _ in })
    #expect(result == .rejected)
    #expect(calls.isEmpty)
  }

  @Test func normalCycleEnablesAfterOneDelay() {
    var calls = [Bool]()
    var pauses = [Double]()
    let result = ActivationCycle.run(ready: { true }, safeToEnable: { true },
      configure: { calls.append($0); return 0 }, wait: { pauses.append($0) })
    #expect(result == .completed)
    #expect(calls == [false, true])
    #expect(pauses == [1.2])
  }

  @Test func preflightFailureInsideShimNeverEnablesOrReportsAnAttempt() {
    for code: Int32 in [-1, -2, -3] {
      var calls = [Bool]()
      var pauses = [Double]()
      let result = ActivationCycle.run(ready: { true }, safeToEnable: { true },
        configure: { calls.append($0); return code }, wait: { pauses.append($0) })
      #expect(result == .rejected)
      #expect(calls == [false])
      #expect(pauses.isEmpty)
    }
  }

  @Test func ambiguousFailureStillTriesEnable() {
    var calls = [Bool]()
    let result = ActivationCycle.run(ready: { true }, safeToEnable: { true },
      configure: { calls.append($0); return $0 ? 0 : 41 }, wait: { _ in })
    #expect(result == .failedToDisable(41))
    #expect(calls == [false, true])
  }

  @Test func failedEnableRetriesButNeverDisablesTwice() {
    var calls = [Bool]()
    let result = ActivationCycle.run(ready: { true }, safeToEnable: { true },
      configure: { calls.append($0); return $0 ? 63 : 0 }, wait: { _ in })
    #expect(result == .failedToEnable(63))
    #expect(calls == [false, true, true, true])
  }

  @Test func stopsWhenIDIsReusedDuringRetry() {
    var calls = [Bool]()
    let result = ActivationCycle.run(ready: { true }, safeToEnable: { calls.count == 1 },
      configure: { calls.append($0); return $0 ? 11 : 0 }, wait: { _ in })
    #expect(result == .panelChanged)
    #expect(calls == [false, true])
  }
}
