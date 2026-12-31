import Foundation
import Testing
@testable import HiDPICore

struct StartupStoreTests {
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

  private final class CorruptingDefaults: UserDefaults {
    var failNextWrite = false

    override func set(_ value: Any?, forKey key: String) {
      if failNextWrite {
        failNextWrite = false
        super.set(Data("corrupt".utf8), forKey: key)
      } else {
        super.set(value, forKey: key)
      }
    }
  }

  private let key = "startupDefaults.4d67.2753"
  private let saved = StartupDefaults(size: DesktopSize(2048, 1152), hiDPI: true, milliHz: 59940,
                                      color: .file("/Library/ColorSync/Profiles/外屏.icc"))

  private func isolated(_ run: (UserDefaults) throws -> Void) throws {
    let name = "HiDPIAir.StartupStoreTests." + UUID().uuidString
    let preferences = try #require(UserDefaults(suiteName: name))
    defer { preferences.removePersistentDomain(forName: name) }
    try run(preferences)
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
    let name = "HiDPIAir.StartupStoreTests." + UUID().uuidString
    let defaults = try #require(CorruptingDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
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
