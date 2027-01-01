import Foundation

// Never invoke HeadlessMode.setEnabled or request authorization. Only the
// test build can redirect the job to an unprivileged, disposable Library.
@main struct InstallTests {
  static func check(_ outcome: Bool, _ reason: String) {
    if !outcome { print("FAIL:", reason); exit(1) }
  }

  static func main() throws {
    let files = FileManager.default
    let bundle = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let source = bundle.appendingPathComponent("Contents/MacOS/HiDPIMirror")
    let digest = Bundle(url: bundle)?.object(forInfoDictionaryKey: "HiDPIMirrorSHA256") as? String
    let data = try MirrorRegistration.payload(at: source, digest: digest)
    check((try? MirrorRegistration.payload(at: source, digest: "00")) == nil, "digest")
    let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("HiDPI-mirror-" + UUID().uuidString, isDirectory: true)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
    let job = MirrorRegistration(testLibrary: root)
    let unavailable = MirrorRegistration(testLibrary: root, account: nil)
    check(unavailable.status(expected: digest).kind == .accountUnavailable &&
          (try? unavailable.command(installing: data)) == nil, "directory unavailable must not enable only mirroring")
    let legacy = MirrorRegistration(testLibrary: root, account: nil, requiresAccount: false)
    let contents = try PropertyListSerialization.propertyList(from: job.definition, format: nil) as! [String: Any]
    check(contents["LimitLoadToSessionType"] as? String == "LoginWindow" &&
          contents["RunAtLoad"] as? Bool == true && contents["KeepAlive"] == nil &&
          contents["ProgramArguments"] as? [String] == [job.binary.path] &&
          contents["Label"] as? String == MirrorRegistration.label, "agent scope")
    let daemon = try PropertyListSerialization.propertyList(from: job.wallpaperDefinition, format: nil) as! [String: Any]
    guard let arguments = daemon["ProgramArguments"] as? [String], arguments.count == 3,
          UUID(uuidString: arguments[2])?.uuidString == arguments[2] else {
      print("FAIL: expected canonical user UUID in wallpaper arguments")
      exit(1)
    }
    let cache = "/private/var/db/Wallpapers/" + arguments[2]
    check(job.wallpaperAgent.path == root.path + "/LaunchDaemons/pro.local.hidpi.air.wallpaper.plist" &&
          daemon["Label"] as? String == MirrorRegistration.wallpaperLabel &&
          arguments == [job.binary.path, "--wallpaper", arguments[2]] &&
          daemon["RunAtLoad"] as? Bool == true && daemon["KeepAlive"] == nil &&
          daemon["StartInterval"] as? Int == 300 &&
          daemon["WatchPaths"] as? [String] == [cache, cache + "/Wallpaper.png"], "wallpaper scope")
    let install = try job.command(installing: data)
    let uninstall = try job.command(installing: nil)
    for command in [install, uninstall] {
      check(!command.contains("'/Library/") && command.contains(root.path), "test isolation")
      let source = ScaleOverride.authorizationSource(shell: command)
      var error: NSDictionary?
      let script = NSAppleScript(source: source)!
      check(script.compileAndReturnError(&error), "authorization syntax \(error?.description ?? "")")
    }
    func run(_ command: String, _ status: Int32 = 0) throws {
      check(!command.contains("/bin/launchctl") && !command.contains("/private/var/db/Wallpapers/"),
            "isolated installer must not manage real launchd jobs or wallpapers")
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments = ["-c", command]
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      check(process.terminationStatus == status, "command \(process.terminationStatus), expected \(status)")
    }
    check(job.status(expected: digest) == .disabled && job.jobIsAbsent, "default off")
    try run(try legacy.command(installing: data))
    check(legacy.status(expected: digest) == MirrorStatus(.enabled, wallpaper: .unsupported) &&
          job.status(expected: digest).kind == .updateAvailable, "older system mirror and upgrade")
    try run(try legacy.command(installing: nil))
    func failedBootstrap(_ command: String) -> String {
      command.replacingOccurrences(of: "start_job() { :; }", with: "start_job() { return 1; }")
    }
    try run(failedBootstrap(install), 76)
    check(job.matches(nil), "failed registration left no new files")
    try run(install)
    check(job.status(expected: digest) == .enabled && job.matches(data), "installed")
    check(job.status(expected: digest, service: .missing) == MirrorStatus(.enabled, wallpaper: .notLoaded),
          "missing service and installed files")
    check(job.status(expected: digest, service: .foreign).kind == .foreignAccount &&
          job.status(expected: digest, service: .conflict).kind == .conflict, "loaded owner or program mismatch")
    let report = """
    system/\(MirrorRegistration.wallpaperLabel) = {
      path = \(job.wallpaperAgent.path)
      state = not running
      program = \(job.binary.path)
      arguments = {
        \(job.binary.path)
        --wallpaper
        \(arguments[2])
      }
      runs = 2
      last exit code = 0
    }
    """
    check(job.serviceState(report) == .loaded(.unknown), "zero exit with no result does not claim success")
    let outcomes: [(String, MirrorStatus.Wallpaper)] = [
      ("HDP1WAIT", .waiting), ("HDP1PASS", .passed), ("HDP1DONE", .repaired), ("unknown!", .unknown)
    ]
    for (token, outcome) in outcomes {
      try Data(token.utf8).write(to: job.resultFile)
      try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: job.resultFile.path)
      check(job.serviceState(report) == .loaded(outcome), "idle service outcome \(token)")
    }
    try files.removeItem(at: job.resultFile)
    check(job.serviceState(report.replacingOccurrences(of: "not running", with: "running")) == .loaded(.checking) &&
          job.serviceState(report.replacingOccurrences(of: "code = 0", with: "code = 1")) == .loaded(.failed) &&
          job.serviceState(report.replacingOccurrences(of: arguments[2], with: UUID().uuidString)) == .foreign &&
          job.serviceState(report.replacingOccurrences(of: "--wallpaper", with: "--other")) == .conflict,
          "running, failure and job identity checks")
    check(try Data(contentsOf: job.wallpaperAgent) == job.wallpaperDefinition, "installed wallpaper job")
    check(job.status(expected: "00") == .updateAvailable, "update entry")
    try run(uninstall.replacingOccurrences(of: "restore_access() { :; }",
                                         with: "restore_access() { return 1; }"), 77)
    check(job.matches(data), "preserve registration for retry after cleanup error")

    // A mirror-only installation must remain usable while the update is pending.
    try files.removeItem(at: job.wallpaperAgent)
    check(job.status(expected: digest).kind == .updateAvailable, "mirror-only installation")
    try run(try job.command(installing: data, replacing: String(repeating: "0", count: 64)), 73)
    check(!files.fileExists(atPath: job.wallpaperAgent.path), "stale update left mirror-only job intact")
    try run(failedBootstrap(try job.command(installing: data, replacing: job.installedDigest())), 76)
    check(try Data(contentsOf: job.binary) == data && Data(contentsOf: job.agent) == job.definition &&
          !files.fileExists(atPath: job.wallpaperAgent.path), "bootstrap failure preserved previous mirror")
    try run(try job.command(installing: data, replacing: job.installedDigest()))
    check(try Data(contentsOf: job.agent) == job.definition && job.matches(data), "migrated mirror job")
    check(try Data(contentsOf: job.wallpaperAgent) == job.wallpaperDefinition, "added wallpaper job")
    try files.removeItem(at: job.wallpaperAgent)
    func loaded(_ command: String) -> String {
      command.replacingOccurrences(of: "loaded() { return 1; }", with: "loaded() { return 0; }")
    }
    let marker = root.appendingPathComponent("called")
    let trackCleanup = uninstall.replacingOccurrences(of: "restore_access() { :; }",
      with: "restore_access() { /usr/bin/touch '\(marker.path)'; }")
    try run(trackCleanup)
    check(job.matches(nil) && files.fileExists(atPath: marker.path), "cleanup runs even if plist and service absent")
    try files.removeItem(at: marker)
    try run(install)
    try files.removeItem(at: job.wallpaperAgent)
    try run(loaded(install))
    check(job.matches(data), "restore missing plist for verified loaded service")
    try files.removeItem(at: job.wallpaperAgent)
    try run(loaded(trackCleanup))
    check(job.matches(nil) && files.fileExists(atPath: marker.path), "cleanup despite missing plist and loaded service")
    try files.removeItem(at: marker)
    try run(install)
    try files.removeItem(at: job.wallpaperAgent)
    try files.removeItem(at: job.agent)
    check(job.status(expected: digest).kind == .incomplete, "lone helper is not disabled")
    check(job.replacementDigest() == digest, "verified orphan helper eligible for replacement")
    let orphan = MirrorRegistration(testLibrary: root)
    try Data("fixture".utf8).write(to: orphan.receipt!)
    check(job.status(expected: digest).kind == .foreignAccount, "foreign receipt detected without plist")
    try run(install, 73)
    try run(uninstall, 73)
    try files.removeItem(at: orphan.receipt!)
    try run(try job.command(installing: data, replacing: job.replacementDigest()))
    check(job.matches(data), "repair orphan from earlier release")
    try files.removeItem(at: job.agent)
    try files.removeItem(at: job.wallpaperAgent)
    try run(uninstall)
    check(job.matches(nil), "remove lone helper")
    try run(install)
    try files.removeItem(at: job.agent)
    check(job.status(expected: digest) == .incomplete, "orphan wallpaper registration")
    try run(uninstall)
    check(job.matches(nil) && !files.fileExists(atPath: job.wallpaperAgent.path), "removed orphan wallpaper job")
    try run(install)
    try files.removeItem(at: job.binary)
    check(job.status(expected: digest).kind == .incomplete && !job.jobIsAbsent, "missing helper")
    try run(install)
    check(job.matches(data), "repair missing helper")
    try files.removeItem(at: job.binary)
    try run(uninstall)
    check(job.matches(nil), "remove orphan job")
    try run(install)
    for invalid in [Data(), Data(repeating: 1, count: 128 * 1024 + 1)] {
      try invalid.write(to: job.binary)
      try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: job.binary.path)
      check(!job.isEnabled() && job.installedDigest() == nil, "empty or oversized helper")
    }
    try data.write(to: job.binary)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: job.binary.path)
    check(job.matches(data), "restored test helper")
    try run(install)
    try run(try job.command(installing: data, replacing: String(repeating: "0", count: 64)), 73)
    check(job.matches(data), "refused stale update")
    try run(try job.command(installing: data, replacing: job.installedDigest()))
    check(job.matches(data), "updated")
    try run(uninstall)
    check(!job.isEnabled() && job.matches(nil), "uninstalled")
    let victim = root.appendingPathComponent("unrelated")
    let bytes = Data("unchanged".utf8)
    try bytes.write(to: victim)
    try run(install)
    try files.removeItem(at: job.wallpaperAgent)
    try files.createSymbolicLink(at: job.wallpaperAgent, withDestinationURL: victim)
    try run(install, 71)
    try run(uninstall, 71)
    check(try files.destinationOfSymbolicLink(atPath: job.wallpaperAgent.path) == victim.path &&
          Data(contentsOf: victim) == bytes, "preserved wallpaper link and target")
    try files.removeItem(at: job.wallpaperAgent)
    // A different account's job has the correct byte count, label and binary.
    let foreign = Data(String(decoding: job.wallpaperDefinition, as: UTF8.self)
      .replacingOccurrences(of: arguments[2], with: UUID().uuidString).utf8)
    check(foreign != job.wallpaperDefinition && foreign.count == job.wallpaperDefinition.count, "foreign fixture")
    try foreign.write(to: job.wallpaperAgent)
    try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: job.wallpaperAgent.path)
    check(job.status(expected: digest).kind == .foreignAccount, "foreign account recognized before authorization")
    try run(install, 73)
    try run(uninstall, 73)
    check(try Data(contentsOf: job.wallpaperAgent) == foreign && Data(contentsOf: job.agent) == job.definition &&
          Data(contentsOf: job.binary) == data, "conflict preserved both jobs and helper")
    try files.removeItem(at: job.wallpaperAgent)
    try run(install)
    try bytes.write(to: job.binary)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: job.binary.path)
    try run(install, 73)
    try run(uninstall, 75)
    check(job.jobIsAbsent && !job.matches(nil), "kept failed signature")
    check(try Data(contentsOf: job.binary) == bytes, "damaged helper untouched")
    try files.removeItem(at: job.binary)
    try run(install)
    try files.removeItem(at: job.binary)
    try files.createSymbolicLink(at: job.binary, withDestinationURL: victim)
    try run(install, 71)
    try run(uninstall, 75)
    check(job.jobIsAbsent, "removed exact job despite helper link")
    check(try files.destinationOfSymbolicLink(atPath: job.binary.path) == victim.path, "retained symlink")
    try files.removeItem(at: job.binary)
    try files.linkItem(at: victim, to: job.agent)
    try run(install, 71)
    try files.removeItem(at: job.agent)
    check(try Data(contentsOf: victim) == bytes, "link target")
    try bytes.write(to: job.agent)
    try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: job.agent.path)
    check(job.status(expected: digest).kind == .conflict, "unrecognized job is not repairable")
    try run(install, 73)
    try run(uninstall, 73)
    check(try Data(contentsOf: job.agent) == bytes, "foreign plist")
    try files.removeItem(at: job.agent)
    try run(try job.command(installing: bytes), 73)
    check(job.matches(nil), "unsigned payload")
    let lock = job.binary.appendingPathExtension("lock")
    try files.createDirectory(at: lock, withIntermediateDirectories: false)
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lock.path)
    try run(install, 72)
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lock.path)
    let unknown = lock.appendingPathComponent("unrelated")
    try bytes.write(to: unknown)
    try run(install, 72)
    check(try Data(contentsOf: unknown) == bytes, "unfamiliar journal preserved")
    try files.removeItem(at: unknown)
    try run(install)
    check(job.matches(data) && !files.fileExists(atPath: lock.path), "reused verified empty private journal")
    try run(uninstall)
    let moveAgent = "/bin/mv \"$lock/job\" \"$agent\" || exit 74"
    let cancel = install.replacingOccurrences(of: moveAgent, with: moveAgent + "\nkill -TERM $$")
    try run(cancel, 74)
    check(job.matches(nil) && !files.fileExists(atPath: lock.path), "cancelled installation rolls back")
    let interrupt = install.replacingOccurrences(of: moveAgent, with: moveAgent + "\nkill -KILL $$")
    try run(interrupt, 9)
    check(job.status(expected: digest).kind == .updateAvailable && files.fileExists(atPath: lock.path),
          "interrupted agent insertion can be resumed")
    try run(install)
    check(job.matches(data) && !files.fileExists(atPath: lock.path), "retry after killed installer")
    let update = try job.command(installing: data, replacing: job.installedDigest())
    let swap = "/bin/mv -f \"$lock/tool\" \"$helper\""
    try run(update.replacingOccurrences(of: swap, with: swap + "\nkill -TERM $$"), 74)
    check(job.matches(data) && !files.fileExists(atPath: lock.path), "update signal restores old signed helper")
    try run(update.replacingOccurrences(of: swap, with: swap + "\nkill -KILL $$"), 9)
    check(files.fileExists(atPath: lock.appendingPathComponent("previous").path) &&
          job.status(expected: digest).kind == .incomplete, "previous helper survives interruption")
    try run(install)
    check(job.matches(data) && !files.fileExists(atPath: lock.path), "verified retry completes interrupted update")
    try files.setAttributes([.posixPermissions: 0o777], ofItemAtPath: job.binary.path)
    check(!job.isEnabled(), "unsafe permissions")
    try run(uninstall, 75)
    check(job.jobIsAbsent && files.fileExists(atPath: job.binary.path), "retained unsafe helper")
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: job.binary.path)
    try run(install)
    try run(uninstall)
    check(job.matches(nil), "clean final state")
    print("Headless installer OK · signed payload, account, service outcomes, migration, missing jobs, cleanup, recovery after TERM/KILL, damaged files, conflicts, links, permissions, lock")
  }
}
