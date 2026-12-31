import Testing
@testable import HiDPICore

struct ActivationCycleTests {
  @Test @MainActor func modePublishedBeforeDisconnectSkipsCycleOrRejectedAttempt() async throws {
    var published = true
    var launches = 0
    let rejected = HelperRunner.Result(exitCode: 3, diagnostic: "", timedOut: false)
    func launch() -> HelperRunner.Result { launches += 1; published = true; return rejected }
    let early = try await ActivationCycle.startIfNeeded(available: { published }, launch: launch)
    #expect(early == nil)
    #expect(launches == 0)
    published = false
    let duringHelper = try await ActivationCycle.startIfNeeded(available: { published }, launch: launch)
    #expect(duringHelper == nil)
    #expect(launches == 1)
    published = false
    let duringPreflight = try await ActivationCycle.startIfNeeded(available: { published }) {
      published = true
      throw DisplayFailure("mode already present")
    }
    #expect(duringPreflight == nil)
    let unavailable = try await ActivationCycle.startIfNeeded(available: { false }) { rejected }
    #expect(unavailable?.exitCode == 3)
  }

  @Test @MainActor func attemptedOrUnknownReconnectStillRequiresRecovery() async throws {
    for status: Int32? in [0, 1, nil] {
      var published = false
      let result = try await ActivationCycle.startIfNeeded(available: { published }) {
        published = true
        return HelperRunner.Result(exitCode: status, diagnostic: "", timedOut: status == nil)
      }
      let actual = try #require(result)
      #expect(actual.exitCode == status)
    }
  }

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
