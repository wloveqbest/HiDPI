import Foundation
import Testing
@testable import HiDPICore

struct StartupStoreTests {
  @Test func failedLaunchSurvivesRestartAndRequiresExplicitRetry() throws {
    let prefs = TestDefaults()
    let store = PendingStore(defaults: prefs)
    let size = DesktopSize(1280, 720)
    let target = AirMode(id: 11, size: size, pixels: size.doubled, hz: 75)
    let current = AirMode(id: 12, size: size, pixels: size, hz: 75)
    store.request = PendingActivation(size: size, serial: 40)
    #expect(store.begin(target, serial: 41) == nil)
    #expect(store.begin(current, serial: 40) == nil)
    let started = try #require(store.begin(target, serial: 40))
    // A helper launch failure has no final decision. No automatic re-prompt.
    let reopened = PendingStore(defaults: prefs)
    let paused = try #require(reopened.request)
    #expect(paused == started)
    #expect(paused.needsRetry)
    #expect(!paused.canAutoPreview)
    #expect(paused.decision(serial: 40, current: current, target: target, loginPending: true) == .wait)
    #expect(paused.decision(serial: 40, current: current, target: target, loginPending: false,
                            manual: true) == .preview(target, restoreColor: false))
    var window = PendingActivation.RetryWindow()
    let retry = window.retryAfterMiss(paused, serial: 40)
    #expect(!retry)
    reopened.finish(reopened.begin(target, serial: 40))
    #expect(store.request == nil)
    store.request = PendingActivation(size: AirProfile.recommended, serial: 40)
    store.finish(started)
    #expect(store.request?.size == AirProfile.recommended)
  }

  @Test func deferredLoginDistinguishesActiveDelayedAndManualModes() throws {
    let size = DesktopSize(1920, 1080)
    let target = AirMode(id: 1, size: size, pixels: size.doubled, hz: 75)
    let low = AirMode(id: 2, size: size, pixels: size, hz: 75)
    let old = Data(#"{"size":{"width":1920,"height":1080},"serial":40}"#.utf8)
    let request = try #require(PendingActivation.read(old))
    #expect(request.canAutoPreview)
    #expect(request.decision(serial: 40, current: target, target: target, loginPending: true)
      == .active(restoreColor: true))
    #expect(request.decision(serial: 40, current: target, target: target, loginPending: false)
      == .active(restoreColor: false))
    #expect(request.decision(serial: 40, current: low, target: target, loginPending: true)
      == .preview(target, restoreColor: true))
    #expect(request.decision(serial: 40, current: low, target: nil, loginPending: true) == .wait)
    #expect(request.decision(serial: 41, current: low, target: target, loginPending: true) == .wait)
  }

  @Test func deferredRequestNeverFollowsAnotherPanelOrAnUnknownLegacyOwner() throws {
    let wanted = DesktopSize(1680, 1050)
    let pending = PendingActivation(size: wanted, serial: 40)
    let loaded = try #require(PendingActivation.read(try JSONEncoder().encode(pending)))
    #expect(loaded.matches(serial: 40))
    #expect(!loaded.matches(serial: 0))
    #expect(!loaded.matches(serial: 41))
    #expect(PendingActivation(size: wanted, serial: 0).matches(serial: 0))
    let old = try #require(PendingActivation.read(try JSONEncoder().encode(wanted)))
    #expect(old.size == wanted)
    #expect(!old.matches(serial: 0))
    #expect(!old.matches(serial: 40))
    let invalid = PendingActivation(size: DesktopSize(Int.max, 1080), serial: 40)
    #expect(PendingActivation.read(try JSONEncoder().encode(invalid)) == nil)
    #expect(PendingActivation.read(Data()) == nil)
  }

  @Test func manualPreviewOnlyConsumesTheMatchingDeferredHiDPI() {
    let wanted = DesktopSize(1680, 1050)
    let request = PendingActivation(size: wanted, serial: 40)
    let high = AirMode(id: 1, size: wanted, pixels: wanted.doubled, hz: 60)
    let low = AirMode(id: 2, size: wanted, pixels: wanted, hz: 60)
    let other = AirProfile.recommended
    #expect(request.matches(high, serial: 40))
    #expect(!request.matches(high, serial: 41))
    #expect(!request.matches(low, serial: 40))
    #expect(!request.matches(AirMode(id: 3, size: other, pixels: other.doubled, hz: 60), serial: 40))
    #expect(!PendingActivation(size: wanted, serial: nil).matches(high, serial: 0))
  }

  @Test func deferredModeHasBoundedRetriesWithoutRestartingLogin() {
    let request = PendingActivation(size: DesktopSize(1680, 1050), serial: 40)
    var login = StartupMode()
    login.finish()
    var window = PendingActivation.RetryWindow()
    let ignored = [window.retryAfterMiss(nil, serial: 40), window.retryAfterMiss(request, serial: 41)]
    #expect(ignored == [false, false])
    let attempts = (0..<6).map { _ in window.retryAfterMiss(request, serial: 40) }
    #expect(attempts == [true, true, true, true, false, false])
    window = .init() // Display change or wake.
    let resumed = [request, nil].map { window.retryAfterMiss($0, serial: 40) }
    #expect(resumed == [true, false])
    #expect(login.isFinished)
    #expect(!login.needsDetection(hasPending: false))
  }

  private let key = "startupDefaults.4d67.2753"
  private let saved = StartupDefaults(size: DesktopSize(2048, 1152), hiDPI: true, milliHz: 59940,
                                      color: .file("/Library/ColorSync/Profiles/外屏.icc"))

  private func isolated(_ run: (UserDefaults) throws -> Void) throws {
    try run(TestDefaults())
  }

  @Test func firstReadIsNonMutatingAndRoundTripPreservesChoices() throws {
    try isolated { defaults in
      let store = StartupStore(serial: 0, defaults: defaults)
      #expect(!store.hasSaved)
      #expect(try store.load() == .standard)
      #expect(defaults.object(forKey: key) == nil)
      let auto = StartupDefaults(size: saved.size, hiDPI: false, milliHz: 0, color: .system)
      for value in [saved, auto, .standard] {
        try store.save(value)
        #expect(store.hasSaved)
        let reopened = StartupStore(serial: 0, defaults: defaults)
        #expect(try reopened.load() == value)
        let bytes = try #require(defaults.data(forKey: key))
        #expect(try JSONDecoder().decode(StartupDefaults.self, from: bytes) == value)
      }
    }
  }

  @Test func serialAndModelOnlyPreferencesRemainIndependent() throws {
    try isolated { defaults in
      defaults.set(true, forKey: "preventDisplaySleep")
      let fallback = StartupStore(serial: 0, defaults: defaults)
      let first = StartupStore(serial: 42, defaults: defaults)
      let other = StartupStore(serial: UInt32.max, defaults: defaults)
      try fallback.save(saved)
      #expect(!first.hasSaved)
      try first.save(.standard)
      #expect(defaults.data(forKey: key + ".42") != nil)
      #expect(try fallback.load() == saved)
      #expect(!other.hasSaved)
      #expect(defaults.bool(forKey: "preventDisplaySleep"))
    }
  }

  @Test func malformedRecordsAreNeverSilentlyReset() throws {
    try isolated { defaults in
      let store = StartupStore(serial: 0, defaults: defaults)
      let invalid = StartupDefaults(size: saved.size, hiDPI: true, milliHz: -1, color: .unchanged)
      defaults.set("bad type", forKey: key)
      #expect(store.hasSaved)
      #expect(throws: DisplayFailure.self) { _ = try store.load() }
      #expect(defaults.string(forKey: key) == "bad type")
      for raw in [Data("invalid".utf8), try JSONEncoder().encode(invalid)] {
        defaults.set(raw, forKey: key)
        #expect(throws: DisplayFailure.self) { _ = try store.load() }
        #expect(defaults.data(forKey: key) == raw)
      }
      try store.save(saved)
      let previous = defaults.data(forKey: key)
      #expect(throws: DisplayFailure.self) { try store.save(invalid) }
      #expect(defaults.data(forKey: key) == previous)
      #expect(try store.load() == saved)
    }
  }

  @Test func failedReadbackRestoresPreviousBytesOrAbsence() throws {
    let defaults = TestDefaults()
    let store = StartupStore(serial: 0, defaults: defaults)
    defaults.failNextWrite = true
    #expect(throws: DisplayFailure.self) { try store.save(.standard) }
    #expect(!store.hasSaved)
    try store.save(saved)
    let bytes = try #require(defaults.data(forKey: key))
    defaults.failNextWrite = true
    #expect(throws: DisplayFailure.self) { try store.save(.standard) }
    #expect(defaults.data(forKey: key) == bytes)
    #expect(try store.load() == saved)
  }
}
