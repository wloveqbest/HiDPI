import Foundation
import Testing
@testable import HiDPICore

struct ScaleOverrideTests {
  private typealias Snapshot = ScaleOverride.Snapshot
  private let empty = Snapshot(target: nil, backup: nil)
  private let presets: [ScaleOverride.Size] = [
    (1920, 1080), (2048, 1152), (2176, 1224), (2240, 1260),
    (2304, 1296), (2400, 1350), (2528, 1422), (2560, 1440)
  ]

  private func display() throws -> ScaleOverride {
    try ScaleOverride(vendor: 0x10ac, product: 0xa1)
  }

  private func parse(_ data: Data) throws -> [String: Any] {
    let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
    return try #require(plist as? [String: Any])
  }

  @Test func testModelUsesOnlyHexadecimalIDs() throws {
    let store = try display()
    #expect(store.path == "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-10ac/DisplayProductID-a1")
    #expect(store.backupPath == "/Library/Displays/HiDPI-Backups/10ac-a1.plist")
    for bad: UInt32 in [0, 0xffff, 0x10000, UInt32.max] {
      #expect(throws: (any Error).self) { _ = try ScaleOverride(vendor: bad, product: 1) }
      #expect(throws: (any Error).self) { _ = try ScaleOverride(vendor: 1, product: bad) }
    }
  }

  @Test func testPresetsAreDoubledBigEndianAndRepeatIsNoOp() throws {
    let store = try display()
    let plan = try store.plan(sizes: presets + presets, snapshot: empty)
    #expect(plan.added.count == presets.count)
    let payload = try parse(plan.plist)
    let entries = try #require(payload["scale-resolutions"] as? [Data])
    #expect(entries.count == presets.count)
    #expect(entries.first == Data([0, 0, 15, 0, 0, 0, 8, 112]))  // 3840 x 2160
    #expect(entries.last == Data([0, 0, 20, 0, 0, 0, 11, 64]))   // 5120 x 2880
    let state = try store.transaction(snapshot: empty, installing: plan.plist).after
    let duplicate = try store.plan(sizes: presets, snapshot: state)
    #expect(duplicate.plist == plan.plist)
    #expect(duplicate.added.isEmpty)
  }

  @Test func testBadInputAndMalformedExistingDataAreRejected() throws {
    let store = try display()
    #expect(throws: (any Error).self) { _ = try store.plan(sizes: [], snapshot: empty) }
    #expect(throws: (any Error).self) { _ = try store.plan(sizes: [(Int.max, 512)], snapshot: empty) }
    #expect(throws: (any Error).self) { _ = try store.plan(sizes: [(1200, -1)], snapshot: empty) }
    let wrongType = try PropertyListSerialization.data(
      fromPropertyList: ["scale-resolutions": ["bad"]], format: .xml, options: 0)
    for bad in [Data(), Data("invalid".utf8), Data(repeating: 1, count: 16_385), wrongType] {
      #expect(throws: (any Error).self) { _ = try store.plan(sizes: presets, snapshot: Snapshot(target: bad, backup: nil)) }
    }
    #expect(throws: (any Error).self) { _ = try store.transaction(snapshot: empty, installing: nil) }
  }

  @Test func testPreservesForeignKeysAndRestoresExactOriginalAfterMoreThanOneInstall() throws {
    let store = try display()
    let first = Data(repeating: 0x9a, count: 12)
    let label = #"用户文字 '$(hostname)' "quoted""#
    let values: [String: Any] = ["scale-resolutions": [first], "DisplayProductName": label,
                                 "DisplayResolutionEnabled": false]
    let raw = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
    let initial = Snapshot(target: raw, backup: nil)
    let one = try store.plan(sizes: [presets[0]], snapshot: initial)
    let parsed = try parse(one.plist)
    #expect((parsed["scale-resolutions"] as? [Data])?.first == first)
    #expect((parsed["DisplayProductName"] as? String) == label)
    #expect((parsed["DisplayResolutionEnabled"] as? Bool) == false)
    let install = try store.transaction(snapshot: initial, installing: one.plist)
    let shell = try store.command(for: install)
    #expect(!shell.contains("$(hostname)"))
    let two = try store.plan(sizes: presets, snapshot: install.after)
    #expect(two.added.count == presets.count - 1)
    let second = try store.transaction(snapshot: install.after, installing: two.plist)
    let restored = try store.transaction(snapshot: second.after, installing: nil)
    #expect(restored.after == initial)
    // Missing original data in a corrupted backup must never authorize deletion.
    let backup = try #require(second.after.backup)
    var incomplete = try parse(backup)
    incomplete.removeValue(forKey: "original")
    let corrupt = try PropertyListSerialization.data(fromPropertyList: incomplete, format: .binary, options: 0)
    let state = Snapshot(target: second.after.target, backup: corrupt)
    #expect(throws: (any Error).self) { _ = try store.transaction(snapshot: state, installing: nil) }
  }

  @Test func testConflictAndInterruptedInstallRecovery() throws {
    let store = try display()
    let plan = try store.plan(sizes: presets, snapshot: empty)
    let tx = try store.transaction(snapshot: empty, installing: plan.plist)
    for current in [nil, Optional(plan.plist)] {
      let interrupted = Snapshot(target: current, backup: tx.pending)
      let restored = try store.transaction(snapshot: interrupted, installing: nil)
      #expect(restored.after == empty)
    }
    let other = try ScaleOverride(vendor: 1, product: 2)
    #expect(throws: (any Error).self) { _ = try other.transaction(snapshot: tx.after, installing: nil) }
    for bad in [
      Snapshot(target: nil, backup: tx.after.backup),
      Snapshot(target: Data("external".utf8), backup: tx.after.backup),
      Snapshot(target: plan.plist, backup: Data("corrupt".utf8))
    ] {
      #expect(throws: (any Error).self) { _ = try store.transaction(snapshot: bad, installing: nil) }
      #expect(throws: (any Error).self) { _ = try store.plan(sizes: presets, snapshot: bad) }
    }
  }

  @Test func testInconsistentOriginalCannotReplaceOrDeleteThirdPartySettings() throws {
    let store = try display()
    func original(_ label: String, _ first: UInt8) throws -> Data {
      try PropertyListSerialization.data(fromPropertyList: [
        "DisplayProductName": label, "scale-resolutions": [Data(repeating: first, count: 8)]
      ] as [String: Any], format: .binary, options: 0)
    }
    let raw = try original("Original", 1)
    let initial = Snapshot(target: raw, backup: nil)
    let plan = try store.plan(sizes: [presets[0]], snapshot: initial)
    let installed = try store.transaction(snapshot: initial, installing: plan.plist)
    let backup = try #require(installed.after.backup)
    let damaged: [Data?] = [nil, try original("Unrelated", 1), try original("Original", 2), plan.plist]
    for bad in damaged {
      var values = try parse(backup)
      if let bad { values["original"] = bad } else { values.removeValue(forKey: "original") }
      values["created"] = bad == nil
      let bytes = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
      let state = Snapshot(target: plan.plist, backup: bytes)
      #expect(throws: (any Error).self) { _ = try store.transaction(snapshot: state, installing: nil) }
      #expect(throws: (any Error).self) { _ = try store.plan(sizes: presets, snapshot: state) }
    }
    // A missing 'before' cannot represent an interrupted install over a real file.
    var partial = try parse(installed.pending)
    partial.removeValue(forKey: "before")
    let bytes = try PropertyListSerialization.data(fromPropertyList: partial, format: .binary, options: 0)
    let missing = Snapshot(target: nil, backup: bytes)
    #expect(throws: (any Error).self) { _ = try store.transaction(snapshot: missing, installing: nil) }
  }

  @Test func restoreRejectsImpossibleInstallEvenWhenRecordedBytesMatch() throws {
    let store = try display()
    let plan = try store.plan(sizes: [presets[0]], snapshot: empty)
    let state = try store.transaction(snapshot: empty, installing: plan.plist).after
    var backup = try parse(try #require(state.backup))
    var target = try parse(plan.plist)
    let valid = Data([0, 0, 15, 0, 0, 0, 8, 112])
    let odd = Data([0, 0, 15, 1, 0, 0, 8, 112])
    for invalid in [[valid, valid], [odd], [Data(repeating: 0, count: 8)]] {
      target["scale-resolutions"] = invalid
      let bytes = try PropertyListSerialization.data(fromPropertyList: target, format: .binary, options: 0)
      backup["after"] = bytes
      let saved = try PropertyListSerialization.data(fromPropertyList: backup, format: .binary, options: 0)
      let bad = Snapshot(target: bytes, backup: saved)
      #expect(throws: (any Error).self) { _ = try store.transaction(snapshot: bad, installing: nil) }
    }
  }

  @Test func testSingleRollbackReturnsExactPriorFilesWithoutDroppingEarlierModes() throws {
    let store = try display()
    let raw = try PropertyListSerialization.data(
      fromPropertyList: ["DisplayProductName": "Original"], format: .binary, options: 0)
    let external = Snapshot(target: raw, backup: nil)
    let earlier = try store.plan(sizes: [presets[0]], snapshot: external)
    let previous = try store.transaction(snapshot: external, installing: earlier.plist).after
    for before in [empty, external, previous] {
      let plan = try store.plan(sizes: [presets[1]], snapshot: before)
      let result = try store.singleInstall(plan, snapshot: before)
      let step = try #require(result)
      let undo = try store.rollbackTransaction(step.receipt, snapshot: step.change.after)
      #expect(undo.before == step.change.after)
      #expect(undo.after == before)
      if before == previous {
        let restored = try store.transaction(snapshot: undo.after, installing: nil)
        #expect(restored.after == external)
      }
      for interrupted in [undo.before.target, undo.after.target] {
        let state = Snapshot(target: interrupted, backup: undo.pending)
        let recovery = try store.transaction(snapshot: state, installing: nil)
        #expect(recovery.after == (before == empty ? empty : external))
      }
    }
  }

  @Test func testReceiptRejectsStaleTargetBackupModelAndReinstallation() throws {
    let store = try display()
    let plan = try store.plan(sizes: [presets[0]], snapshot: empty)
    let a = try store.singleInstall(plan, snapshot: empty)
    let b = try store.singleInstall(plan, snapshot: empty)
    let step = try #require(a)
    let next = try #require(b)
    let actual = step.change.after
    #expect(actual.target == next.change.after.target)
    #expect(actual.backup != next.change.after.backup)
    let duplicate = try store.plan(sizes: [presets[0]], snapshot: actual)
    let noop = try store.singleInstall(duplicate, snapshot: actual)
    #expect(noop == nil)
    let multiple = try store.plan(sizes: presets, snapshot: empty)
    #expect(throws: (any Error).self) { _ = try store.singleInstall(multiple, snapshot: empty) }
    #expect(throws: (any Error).self) { _ = try store.singleInstall(plan, snapshot: actual) }
    let other = try ScaleOverride(vendor: 1, product: 2)
    #expect(throws: (any Error).self) { _ = try other.rollbackTransaction(step.receipt, snapshot: actual) }
    for bad in [
      empty, next.change.after,
      Snapshot(target: nil, backup: actual.backup),
      Snapshot(target: actual.target, backup: nil),
      Snapshot(target: Data("changed".utf8), backup: actual.backup),
      Snapshot(target: actual.target, backup: step.change.pending)
    ] {
      #expect(throws: (any Error).self) { _ = try store.rollbackTransaction(step.receipt, snapshot: bad) }
    }
  }

  @MainActor
  @Test func testLargeAppleScriptPayloadContainsOnlyShortLiterals() throws {
    let store = try display()
    let raw = try PropertyListSerialization.data(
      fromPropertyList: ["metadata": Data(repeating: 1, count: 12_000)], format: .binary, options: 0)
    let initial = Snapshot(target: raw, backup: nil)
    let plan = try store.plan(sizes: presets, snapshot: initial)
    let tx = try store.transaction(snapshot: initial, installing: plan.plist)
    let source = try store.authorizationSource(for: tx)
    #expect(source.count > 32_768)
    let lines = source.split(separator: "\n")
    #expect(lines.allSatisfy { $0.count < 16_384 })
    #if os(macOS)
    // Only compile AppleScript to verify escaping. Never request authorization from a test.
    let script = try #require(NSAppleScript(source: source))
    var error: NSDictionary?
    let compiled = script.compileAndReturnError(&error)
    #expect(compiled, "AppleScript compile error: \(String(describing: error))")
    #endif
  }

  @Test func writerLockRejectsConcurrentWorkAndReleasesAfterProcessDeath() throws {
    let home = "/tmp/hidpi-lock-\(UUID().uuidString)"
    let fs = FileManager.default
    try fs.createDirectory(atPath: home, withIntermediateDirectories: false)
    defer { try? fs.removeItem(atPath: home) }
    func process(_ script: String) throws -> Process {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/bin/sh")
      p.arguments = ["-c", ScaleOverride.withExclusiveLock(script, directory: home)]
      try p.run()
      return p
    }
    let holder = try process("echo ready > '\(home)/ready'\nexec /bin/sleep 5")
    for _ in 0..<100 where !fs.fileExists(atPath: home + "/ready") {
      Thread.sleep(forTimeInterval: 0.01)
    }
    try #require(fs.fileExists(atPath: home + "/ready"))
    let other = try process("exit 0")
    other.waitUntilExit()
    #expect(other.terminationStatus == 72)
    if holder.isRunning { _ = kill(holder.processIdentifier, SIGKILL) }
    holder.waitUntilExit()
    let next = try process("exit 0")
    next.waitUntilExit()
    #expect(next.terminationStatus == 0)
  }

  /// Run the actual commit logic without administrator privileges. Redirect all
  /// absolute configuration paths to one new private fixture directory.
  @Test func testSandboxCommitRejectsLinksAndStaleSnapshots() throws {
    let store = try display()
    let fs = FileManager.default
    let root = "/tmp/hidpi-\(UUID().uuidString)"
    try fs.createDirectory(atPath: root, withIntermediateDirectories: false,
                           attributes: [.posixPermissions: 0o700])
    defer { try? fs.removeItem(atPath: root) }
    let target = URL(fileURLWithPath: root + store.path)
    let backup = URL(fileURLWithPath: root + store.backupPath)
    func run(_ tx: ScaleOverride.Transaction) throws -> Int32 {
      var shell = try store.command(for: tx)
        .replacingOccurrences(of: "/Library", with: root + "/Library")
        .replacingOccurrences(of: "0:755", with: "\(getuid()):755")
        .replacingOccurrences(of: "0:644:1", with: "\(getuid()):644:1")
      #if os(Linux)
      shell = shell.replacingOccurrences(of: "stat -f '%u:%Lp:%l'", with: "stat -c '%u:%a:%h'")
        .replacingOccurrences(of: "stat -f '%u:%Lp'", with: "stat -c '%u:%a'")
        .replacingOccurrences(of: "base64 -D", with: "base64 -d")
        .replacingOccurrences(of: "/usr/bin/plutil -lint", with: "/usr/bin/test -s")
      #endif
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments = ["-c", shell]
      try process.run()
      process.waitUntilExit()
      return process.terminationStatus
    }
    let plan = try store.plan(sizes: presets, snapshot: empty)
    let install = try store.transaction(snapshot: empty, installing: plan.plist)
    let installResult = try run(install)
    #expect(installResult == 0)
    let written = try Data(contentsOf: target)
    let saved = try Data(contentsOf: backup)
    #expect(written == plan.plist)
    #expect(saved == install.after.backup)
    let repeated = try run(install)
    #expect(repeated == 73)
    // Simulate an edit between validation in the app and the privileged phase.
    let extra = try store.plan(sizes: [(1600, 900)], snapshot: install.after)
    let proposed = try store.singleInstall(extra, snapshot: install.after)
    let single = try #require(proposed)
    let added = try run(single.change)
    #expect(added == 0)
    let undo = try store.rollbackTransaction(single.receipt, snapshot: single.change.after)
    try saved.write(to: backup)
    let staleBackup = try run(undo)
    #expect(staleBackup == 73)
    let stillInstalled = try Data(contentsOf: target)
    #expect(stillInstalled == extra.plist)
    let actualBackup = try #require(single.change.after.backup)
    try actualBackup.write(to: backup)
    let rollback = try run(undo)
    #expect(rollback == 0)
    let previousTarget = try Data(contentsOf: target)
    let previousBackup = try Data(contentsOf: backup)
    #expect(previousTarget == written)
    #expect(previousBackup == saved)
    let restore = try store.transaction(snapshot: install.after, installing: nil)
    try Data("modified".utf8).write(to: target)
    let stale = try run(restore)
    #expect(stale == 73)
    let changed = try String(contentsOf: target, encoding: .utf8)
    #expect(changed == "modified")
    try fs.removeItem(at: target)
    try fs.createSymbolicLink(at: target, withDestinationURL: backup)
    let link = try run(restore)
    #expect(link == 71)
    try fs.removeItem(at: target)
    try plan.plist.write(to: target)
    try fs.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
    let restored = try run(restore)
    #expect(restored == 0)
    #expect(!fs.fileExists(atPath: target.path))
    #expect(!fs.fileExists(atPath: backup.path))
  }
}
