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
    let result = ActivationCycle.run(ready: { false }, identity: { .original },
      configure: { calls.append($0); return 0 }, wait: { _ in })
    #expect(result == .rejected)
    #expect(calls.isEmpty)
  }

  @Test func normalCycleEnablesAfterOneDelay() {
    var calls = [Bool]()
    var pauses = [Double]()
    let result = ActivationCycle.run(ready: { true }, identity: { .original },
      configure: { calls.append($0); return 0 }, wait: { pauses.append($0) })
    #expect(result == .completed)
    #expect(calls == [false, true])
    #expect(pauses == [1.2])
  }

  @Test func preflightFailureInsideShimNeverEnablesOrReportsAnAttempt() {
    for code: Int32 in [-1, -2, -3] {
      var calls = [Bool]()
      var pauses = [Double]()
      let result = ActivationCycle.run(ready: { true }, identity: { .original },
        configure: { calls.append($0); return code }, wait: { pauses.append($0) })
      #expect(result == .rejected)
      #expect(calls == [false])
      #expect(pauses.isEmpty)
    }
  }

  @Test func ambiguousFailureStillTriesEnable() {
    var calls = [Bool]()
    let result = ActivationCycle.run(ready: { true }, identity: { .original },
      configure: { calls.append($0); return $0 ? 0 : 41 }, wait: { _ in })
    #expect(result == .failedToDisable(41))
    #expect(calls == [false, true])
  }

  @Test func failedEnableRetriesButNeverDisablesTwice() {
    var calls = [Bool]()
    let result = ActivationCycle.run(ready: { true }, identity: { .original },
      configure: { calls.append($0); return $0 ? 63 : 0 }, wait: { _ in })
    #expect(result == .failedToEnable(63))
    #expect(calls == [false, true, true, true])
  }

  @Test func stopsWhenIDIsReusedDuringRetry() {
    var calls = [Bool]()
    let result = ActivationCycle.run(ready: { true }, identity: { calls.count == 1 ? .original : .changed },
      configure: { calls.append($0); return $0 ? 11 : 0 }, wait: { _ in })
    #expect(result == .panelChanged)
    #expect(calls == [false, true])
  }

  @Test func slowPreflightIsRejectedBeforeAnyDisplayWrite() {
    var now = 100.0
    var actions = [String]()
    let result = ActivationCycle.run(preflightStart: now, now: { now },
      ready: { now += 7; return true }, armRecovery: { actions.append("arm") },
      identity: { .original },
      configure: { actions.append($0 ? "enable" : "disable"); return 0 },
      wait: { _ in actions.append("wait") })
    #expect(result == .preflightExpired)
    #expect(!result.attempted)
    #expect(actions.isEmpty)
  }

  @Test func transientIdentityReadRetriesBeforeEnabling() {
    var events = [String]()
    var reads = 0
    let result = ActivationCycle.run(preflightStart: 100, now: { 103 },
      ready: { true }, armRecovery: { events.append("arm") },
      identity: { reads += 1; events.append("read"); return reads == 1 ? .unavailable : .original },
      configure: { events.append($0 ? "enable" : "disable"); return 0 },
      wait: { _ in events.append("wait") })
    #expect(result == .completed)
    #expect(result.attempted)
    #expect(events == ["arm", "disable", "wait", "read", "wait", "read", "enable"])
  }

  @Test func unavailableOrReplacedIDNeverReceivesAnEnable() {
    for changed in [true, false] {
      var reads = 0
      var calls = [Bool]()
      let result = ActivationCycle.run(ready: { true }, identity: {
        reads += 1
        return changed && reads > 1 ? .changed : .unavailable
      }, configure: { calls.append($0); return 0 }, wait: { _ in })
      #expect(result == (changed ? .panelChanged : .identityUnavailable))
      #expect(result.attempted)
      #expect(reads == (changed ? 2 : 4))
      #expect(calls == [false])
    }
  }

  @Test func parentDeadlineIncludesEveryChildPhase() {
    #expect(DisplayTiming.confirmationSeconds == 15)
    #expect(DisplayTiming.preflight > 7)
    #expect(DisplayTiming.modeSwitch > 7)
    #expect(DisplayTiming.confirmationAndCommit > UInt32(DisplayTiming.confirmationSeconds))
    let longest = DisplayTiming.preflight + DisplayTiming.modeSwitch + DisplayTiming.confirmationAndCommit
    #expect(DisplayTiming.previewTimeout > Double(longest))
    #expect(DisplayTiming.reconnectTimeout > DisplayTiming.reconnectStartLimit + Double(DisplayTiming.reconnect))
    #expect(DisplayTiming.inspectionTimeout > Double(DisplayTiming.preflight))
  }

  @Test func slowPreviewStillHasFifteenSecondsAndRefocusingCannotExtendIt() {
    var countdown = DisplayTiming.Confirmation()
    let visible = 7.0 + 7.0
    #expect(countdown.remaining(at: 7) == 0)
    let first = countdown.begin(at: visible)
    #expect(first)
    #expect(countdown.remaining(at: visible) == 15)
    let second = countdown.begin(at: visible + 9)
    #expect(!second)
    #expect(countdown.remaining(at: visible + 14.99) == 1)
    #expect(countdown.remaining(at: visible + 15) == 0)
    #expect(DisplayTiming.previewTimeout > visible + 15)
  }

  @Test func readOnlySamplePrefersMissingPresetAndSupportsExplicitSizes() {
    let preset = DesktopSize(2304, 1296)
    let extra = DesktopSize(1280, 1024)
    var modes = AirProfile.presets.filter { $0 != preset }.map {
      AirMode(id: 1, size: $0, pixels: $0.doubled, hz: 75)
    }
    modes.append(AirMode(id: 2, size: extra, pixels: extra, hz: 60))
    #expect(AirProfile.missing(in: modes) == [preset])
    #expect(AirProfile.preflightCandidates(in: modes) == [preset, extra])
    #expect(AirProfile.missing(in: modes, requested: extra) == [extra])
    #expect(AirProfile.preflightCandidates(in: modes, requested: extra) == [extra])
    modes.append(AirMode(id: 3, size: preset, pixels: preset.doubled, hz: 75))
    #expect(AirProfile.preflightCandidates(in: modes) == [extra])
    #expect(AirProfile.preflightCandidates(in: modes, requested: preset).isEmpty)
    #expect(AirProfile.missing(in: modes, requested: preset).isEmpty)
    #expect(DesktopSize("2304x1296") == preset)
    #expect(DesktopSize("2304 × 1296") == preset)
    #expect(DesktopSize("2304x0") == nil)
    #expect(DesktopSize("2304x1296x60") == nil)
  }
}
