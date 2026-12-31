import Testing
@testable import HiDPICore

struct ActivationCheckTests {
  private let home = DesktopSize(1920, 1080)
  private let requested = DesktopSize(2176, 1224)

  private func mode(_ id: Int32, _ size: DesktopSize, _ hz: Double, high: Bool = true) -> AirMode {
    AirMode(id: id, size: size, pixels: high ? size.doubled : size, hz: hz)
  }

  @Test func prefersOriginalRateOverTemporaryReconnectRate() {
    let before = mode(55, home, 75)
    let current = mode(59, home, 60)
    let target = mode(99, requested, 75)
    let modes = [current, mode(98, requested, 60), before, target]
    var check = ActivationCheck(original: before, requested: requested)
    #expect(check.observe(modes, current: current) == .waiting)
    #expect(check.observe(modes, current: current, timedOut: true) == .ready(target))
  }

  @Test func rejectsLowDensityPartialScalingAndWrongSize() {
    let before = mode(90, requested, 75, high: false)
    let partial = AirMode(id: 91, size: requested, pixels: DesktopSize(4352, 1224), hz: 75)
    let modes = [before, partial, mode(55, home, 75)]
    var check = ActivationCheck(original: before, requested: requested)
    #expect(check.observe(modes, current: before) == .waiting)
    #expect(check.observe(modes, current: before, timedOut: true) == .unavailable)
  }

  @Test func disconnectAndNewModeNumbersInvalidateEarlierSamples() {
    let before = mode(55, home, 75)
    let first = mode(81, requested, 75)
    let second = mode(82, requested, 75)
    var check = ActivationCheck(original: before, requested: requested)
    #expect(check.observe([before, first], current: before) == .waiting)
    #expect(check.observe([], current: nil) == .waiting)
    #expect(check.observe([before, first], current: before) == .waiting)
    #expect(check.observe([before, second], current: before) == .waiting)
    #expect(check.observe([before, second], current: before) == .ready(second))
  }

  @Test func changingOrUnreadableCurrentModeCannotBeAccepted() {
    let before = mode(55, home, 75)
    let temporary = mode(59, home, 60)
    let target = mode(90, requested, 75)
    let modes = [before, temporary, target]
    var check = ActivationCheck(original: before, requested: requested)
    #expect(check.observe(modes, current: temporary) == .waiting)
    #expect(check.observe(modes, current: before) == .waiting)
    #expect(check.observe(modes, current: nil, timedOut: true) == .originalUnavailable)
    #expect(check.observe([before, target], current: temporary, timedOut: true) == .originalUnavailable)
  }

  @Test func restoreRequiresSameGeometryAndExactRefreshButAcceptsRenumbering() {
    let before = mode(59, home, 59.94)
    let replacement = mode(159, home, 59.94)
    let adjacent = mode(160, home, 60)
    let wrongDensity = mode(59, home, 59.94, high: false)
    let modes = [adjacent, wrongDensity, replacement]
    var restore = ActivationCheck(original: before, requested: nil)
    #expect(!restore.matchesOriginal(adjacent))
    #expect(!restore.matchesOriginal(wrongDensity))
    #expect(restore.matchesOriginal(replacement))
    #expect(restore.originalMode(in: modes) == replacement)
    #expect(restore.observe(modes, current: adjacent) == .waiting)
    #expect(restore.observe(modes, current: adjacent) == .ready(replacement))
  }

  @Test func unavailableFallbackBlocksPreviewEvenWhenNewModeExists() {
    let before = mode(55, home, 75)
    let current = mode(59, home, 60)
    let modes = [current, mode(90, requested, 75)]
    var check = ActivationCheck(original: before, requested: requested)
    #expect(check.observe(modes, current: current) == .waiting)
    #expect(check.observe(modes, current: current, timedOut: true) == .originalUnavailable)
  }

  @Test func noReconnectPreservesAnExternalChoice() {
    let before = mode(1, home, 75), changed = mode(2, home, 60)
    let target = mode(3, requested, 75), modes = [before, changed, target]
    var recovery = ActivationRecovery(original: before, requested: requested, attemptedReconnect: false, now: 0)
    #expect(recovery.observe(modes, current: before, now: 0.35) == .waiting)
    var stable = recovery
    #expect(stable.observe(modes, current: before, now: 0.7) == .ready(target))
    #expect(recovery.observe(modes, current: changed, now: 0.7) == .changedExternally)
    #expect(recovery.observe(modes, current: changed, now: 9) == .changedExternally)
  }

  @Test func settledDesktopProtectsManualChoiceWhileTargetIsLate() {
    let before = mode(1, home, 75), chosen = mode(2, home, 60)
    let partial = [before, chosen], target = mode(3, requested, 75)
    var recovery = ActivationRecovery(original: before, requested: requested, attemptedReconnect: true, now: 0)
    #expect(recovery.observe(partial, current: before, now: 0.35) == .waiting)
    #expect(recovery.observe(partial, current: before, now: 0.70) == .waiting)
    var late = recovery
    #expect(recovery.observe(partial, current: chosen, now: 1.05) == .changedExternally)
    #expect(recovery.observe(partial, current: chosen, now: 1.40) == .changedExternally)
    #expect(late.observe(partial + [target], current: before, now: 8.65) == .waiting)
    #expect(late.observe(partial + [target], current: before, now: 9) == .ready(target))
  }

  @Test func renumberingSettlesTheDesktopButNeverValidatesStaleHandles() {
    let before = mode(1, home, 75), replacement = mode(11, home, 75)
    let chosen = mode(2, home, 60), target = mode(3, requested, 75)
    let modes = [replacement, chosen, target]
    var recovery = ActivationRecovery(original: before, requested: requested, attemptedReconnect: true, now: 0)
    #expect(recovery.observe([before, target], current: before, now: 0.35) == .waiting)
    #expect(recovery.observe(modes, current: replacement, now: 0.70) == .waiting)
    #expect(recovery.observe([], current: nil, now: 1.05) == .waiting)
    var changed = recovery
    #expect(changed.observe(modes, current: chosen, now: 1.40) == .changedExternally)
    #expect(recovery.observe(modes, current: replacement, now: 1.40) == .waiting)
    #expect(recovery.observe(modes, current: replacement, now: 1.75) == .ready(target))
  }

  @Test func invalidSampleBetweenOriginalReadsLeavesInitialRecoveryAvailable() {
    let before = mode(1, home, 75), reset = mode(2, home, 60)
    let modes = [before, reset]
    for missing: AirMode? in [nil, before] {
      var recovery = ActivationRecovery(original: before, requested: requested, attemptedReconnect: true, now: 0)
      #expect(recovery.observe(modes, current: before, now: 0.35) == .waiting)
      #expect(recovery.observe([reset], current: missing, now: 0.70) == .waiting)
      #expect(recovery.observe(modes, current: before, now: 1.05) == .waiting)
      #expect(recovery.observe(modes, current: reset, now: 1.40) == .waiting)
      #expect(recovery.observe(modes, current: reset, now: 1.75) == .restore(before))
    }
  }

  @Test func reconnectRestoresBeforeTargetAppearsAndWaitsForFreshPair() {
    let original = mode(1, home, 75), replacement = mode(11, home, 75)
    let reset = mode(2, home, 60), target = mode(3, requested, 75)
    let partial = [replacement, reset], modes = partial + [target]
    var recovery = ActivationRecovery(original: original, requested: requested, attemptedReconnect: true, now: 0)
    #expect(recovery.observe(partial, current: reset, now: 0.35) == .waiting)
    #expect(recovery.observe(partial, current: reset, now: 0.70) == .restore(replacement))
    #expect(recovery.observe(modes, current: reset, now: 1.05) == .waiting)
    #expect(recovery.observe(modes, current: reset, now: 1.40) == .waiting)
    #expect(recovery.observe(modes, current: replacement, now: 1.75) == .waiting)
    #expect(recovery.observe([], current: nil, now: 2.10) == .waiting)
    #expect(recovery.observe(modes, current: replacement, now: 2.45) == .waiting)
    #expect(recovery.observe(modes, current: replacement, now: 2.80) == .ready(target))
  }

  @Test func deadlineRestoreGetsOneBoundedVerificationWindow() {
    let before = mode(1, home, 75), reset = mode(2, home, 60), target = mode(3, requested, 75)
    let modes = [before, reset, target]
    var recovery = ActivationRecovery(original: before, requested: requested, attemptedReconnect: true, now: 0)
    #expect(recovery.observe(modes, current: reset, now: 8.65) == .waiting)
    #expect(recovery.observe(modes, current: reset, now: 9) == .restore(before))
    var stuck = recovery
    #expect(stuck.observe(modes, current: reset, now: 9.35) == .waiting)
    #expect(stuck.observe(modes, current: reset, now: 11.2) == .originalUnavailable)
    #expect(recovery.observe(modes, current: before, now: 9.35) == .waiting)
    #expect(recovery.observe(modes, current: before, now: 9.70) == .ready(target))
  }

  @Test func latePollCannotStartPreviewOrRestoreEvenWithIdenticalModes() {
    let before = mode(1, home, 75), reset = mode(2, home, 60), target = mode(3, requested, 75)
    let modes = [before, reset, target]
    for current in [before, reset] {
      for (first, last) in [(0.35, 60.0), (8.75, 9.10)] {
        var recovery = ActivationRecovery(original: before, requested: requested, attemptedReconnect: true, now: 0)
        #expect(recovery.observe(modes, current: current, now: first) == .waiting)
        #expect(recovery.observe(modes, current: current, now: last) == .originalUnavailable)
      }
    }
    var missing = ActivationRecovery(original: before, requested: requested, attemptedReconnect: true, now: 0)
    #expect(missing.observe([before], current: before, now: 8.75) == .waiting)
    #expect(missing.observe([before], current: before, now: 9.10) == .targetUnavailable)
  }

  @Test func stallRequiresTwoFreshObservationsWithoutExtendingTheDeadline() {
    let before = mode(1, home, 75), reset = mode(2, home, 60), target = mode(3, requested, 75)
    let modes = [before, reset, target]
    var recovery = ActivationRecovery(original: before, requested: requested, attemptedReconnect: true, now: 0)
    #expect(recovery.observe(modes, current: reset, now: 0.35) == .waiting)
    #expect(recovery.observe(modes, current: reset, now: 8.65) == .waiting)
    #expect(recovery.observe(modes, current: reset, now: 9.00) == .restore(before))
    #expect(recovery.observe(modes, current: before, now: 9.35) == .waiting)
    #expect(recovery.observe(modes, current: before, now: 10.85) == .waiting)
    #expect(recovery.observe(modes, current: before, now: 11.20) == .originalUnavailable)

    var preview = ActivationRecovery(original: before, requested: requested, attemptedReconnect: false, now: 0)
    #expect(preview.observe(modes, current: before, now: 0.35) == .waiting)
    #expect(preview.observe(modes, current: before, now: 2.00) == .waiting)
    #expect(preview.observe(modes, current: before, now: 2.35) == .ready(target))

    var settled = ActivationRecovery(original: before, requested: requested, attemptedReconnect: true, now: 0)
    #expect(settled.observe(modes, current: before, now: 0.35) == .waiting)
    #expect(settled.observe(modes, current: before, now: 2.00) == .waiting)
    #expect(settled.observe(modes, current: reset, now: 2.35) == .changedExternally)
  }

  @Test func displayRenumberingRestartsVerificationWithoutGrantingAnotherRestore() {
    let before = mode(1, home, 75), reset = mode(2, home, 60), target = mode(3, requested, 75)
    let modes = [before, reset, target]
    var recovery = ActivationRecovery(original: before, requested: requested, attemptedReconnect: true, now: 0)
    #expect(recovery.observe(modes, current: reset, now: 0.35, displayID: 41) == .waiting)
    #expect(recovery.observe(modes, current: reset, now: 0.70, displayID: 42) == .waiting)
    #expect(recovery.observe(modes, current: reset, now: 1.05, displayID: 42) == .restore(before))
    var stuck = recovery
    #expect(stuck.observe(modes, current: reset, now: 1.40, displayID: 43) == .waiting)
    #expect(stuck.observe(modes, current: reset, now: 9.00, displayID: 43) == .originalUnavailable)
    #expect(recovery.observe(modes, current: before, now: 1.40, displayID: 42) == .waiting)
    #expect(recovery.observe(modes, current: before, now: 1.75, displayID: 43) == .waiting)
    #expect(recovery.observe(modes, current: before, now: 2.10, displayID: 43) == .ready(target))
  }

  @Test func recoveredSessionCannotPreviewAMissingTarget() {
    let before = mode(1, home, 75), reset = mode(2, home, 60)
    let modes = [before, reset]
    var recovery = ActivationRecovery(original: before, requested: requested, attemptedReconnect: true, now: 0)
    #expect(recovery.observe(modes, current: reset, now: 0.35) == .waiting)
    #expect(recovery.observe(modes, current: reset, now: 0.70) == .restore(before))
    #expect(recovery.observe(modes, current: before, now: 1.05) == .waiting)
    #expect(recovery.observe(modes, current: before, now: 9) == .targetUnavailable)
  }
}
