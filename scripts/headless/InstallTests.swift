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
    let contents = try PropertyListSerialization.propertyList(from: job.definition, format: nil) as! [String: Any]
    check(contents["LimitLoadToSessionType"] as? String == "LoginWindow" &&
          contents["RunAtLoad"] as? Bool == true && contents["KeepAlive"] == nil &&
          contents["ProgramArguments"] as? [String] == [job.binary.path] &&
          contents["Label"] as? String == MirrorRegistration.label, "agent scope")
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
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sh")
      process.arguments = ["-c", command]
      process.standardError = FileHandle.nullDevice
      try process.run()
      process.waitUntilExit()
      check(process.terminationStatus == status, "command \(process.terminationStatus), expected \(status)")
    }
    check(job.status(expected: digest) == .disabled && job.jobIsAbsent, "default off")
    try run(install)
    check(job.status(expected: digest) == .enabled && job.matches(data), "installed")
    check(job.status(expected: "00") == .updateAvailable, "update entry")
    try files.removeItem(at: job.binary)
    check(job.status(expected: digest) == .incomplete && !job.jobIsAbsent, "missing helper")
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
    try run(install, 73)
    try run(uninstall, 73)
    check(try Data(contentsOf: job.agent) == bytes, "foreign plist")
    try files.removeItem(at: job.agent)
    try run(try job.command(installing: bytes), 73)
    check(job.matches(nil), "unsigned payload")
    let lock = job.binary.appendingPathExtension("lock")
    try files.createDirectory(at: lock, withIntermediateDirectories: false)
    try run(install, 72)
    try files.removeItem(at: lock)
    try run(install)
    try files.setAttributes([.posixPermissions: 0o777], ofItemAtPath: job.binary.path)
    check(!job.isEnabled(), "unsafe permissions")
    try run(uninstall, 75)
    check(job.jobIsAbsent && files.fileExists(atPath: job.binary.path), "retained unsafe helper")
    try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: job.binary.path)
    try run(install)
    try run(uninstall)
    check(job.matches(nil), "clean final state")
    print("Headless installer OK · signed payload, job scope, authorization syntax, install/uninstall, repair, damaged files, conflicts, links, permissions, lock")
  }
}
