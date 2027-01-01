import Foundation
import Testing
@testable import HiDPICore

@MainActor struct StartupSessionTests {
  private let home = AirMode(id: 1, size: DesktopSize(1920, 1080), pixels: DesktopSize(3840, 2160), hz: 75)
  private let extra = AirMode(id: 2, size: DesktopSize(2304, 1296), pixels: DesktopSize(4608, 2592), hz: 75)
  private let saved = StartupDefaults(size: AirProfile.recommended, hiDPI: true, milliHz: 75000, color: .system)

  @Test func matchingDeferredModeKeepsItsOwnTimingAndRestoresColorOnce() throws {
    let login = StartupSession(defaults: TestDefaults())
    login.pending = PendingActivation(size: extra.size, serial: 42)
    let first = try login.plan(serial: 42, modes: [home, extra], current: extra) { saved }
    #expect(first == .restore(extra, .system, unavailable: false))
    #expect(login.pending == nil)
    let second = try login.plan(serial: 42, modes: [home, extra], current: extra) { saved }
    #expect(second == .idle)
  }

  @Test func lateTargetDoesNotReapplyLoginColorOrPromptTwice() throws {
    let login = StartupSession(defaults: TestDefaults())
    login.pending = PendingActivation(size: extra.size, serial: 42)
    let first = try login.plan(serial: 42, modes: [home], current: home) { saved }
    #expect(first == .restore(home, .system, unavailable: false))
    let next = try login.plan(serial: 42, modes: [home, extra], current: home) { saved }
    #expect(next == .preview(extra, restoreColor: false))
    let attempt = login.store.begin(extra, serial: 42)
    #expect(attempt != nil)
    let automatic = try login.plan(serial: 42, modes: [home, extra], current: home) { saved }
    #expect(automatic == .idle)
    let retry = try login.plan(serial: 42, modes: [home, extra], current: home, manual: true) { saved }
    #expect(retry == .preview(extra, restoreColor: false))
    login.store.finish(attempt)
    #expect(!login.canDetect(panelOpen: false, busy: false))
  }

  @Test func automaticPreviewWinsAndManualRetryCannotFollowAnotherScreen() throws {
    let login = StartupSession(defaults: TestDefaults())
    login.pending = PendingActivation(size: extra.size, serial: 42)
    let first = try login.plan(serial: 42, modes: [home, extra], current: home) { saved }
    #expect(first == .preview(extra, restoreColor: true))
    let attempt = login.store.begin(extra, serial: 42)
    let wrong = try login.plan(serial: 43, modes: [home, extra], current: home, manual: true) { saved }
    #expect(wrong == .idle)
    #expect(login.pending == attempt)
    login.store.finish(attempt)
    let wake = try login.plan(serial: 42, modes: [home, extra], current: home) { saved }
    #expect(wake == .idle)
  }

  @Test func pendingPreviewCanWaitForMainDisplayAfterLogin() throws {
    let session = StartupSession(defaults: TestDefaults())
    session.finish()
    session.pending = PendingActivation(size: extra.size, serial: 42)
    let attempts = (0..<6).map { _ in session.retryWhileAwaitingTarget() }
    #expect(attempts == [true, true, true, true, false, false])
    session.resetRetries()
    #expect(session.retryWhileAwaitingTarget())

    // 先识别到了其他外屏，仍须等到原外屏及其档位就绪。
    let wrong = try session.plan(serial: 43, modes: [home, extra], current: home) { saved }
    #expect(wrong == .idle)
    #expect(!session.retryAfterMiss(serial: 43))
    let modeChecks = (0..<5).map { _ in session.retryAfterMiss(serial: 42) }
    #expect(modeChecks == [true, true, true, true, false])
    let ready = try session.plan(serial: 42, modes: [home, extra], current: home) { saved }
    #expect(ready == .preview(extra, restoreColor: false))
    #expect(session.isFinished)
  }

  @Test func pendingPreviewAndLoginShareRouteChecksWithoutExtendingPolling() {
    let session = StartupSession(defaults: TestDefaults())
    let pending = PendingActivation(size: extra.size, serial: 42)
    session.pending = pending
    let attempts = (0..<6).map { _ in session.retryWhileAwaitingTarget() }
    #expect(attempts == [true, true, true, true, false, false])
    session.resetRetries()
    #expect(session.retryWhileAwaitingTarget())
    session.finish()
    session.pending = pending.paused()
    #expect(!session.retryWhileAwaitingTarget())
    session.pending = PendingActivation(size: extra.size, serial: nil)
    #expect(!session.retryWhileAwaitingTarget())
    session.pending = nil
    #expect(!session.retryWhileAwaitingTarget())
  }
}
