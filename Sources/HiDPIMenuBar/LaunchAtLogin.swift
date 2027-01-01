import Foundation

/// Manage only this app's per-user login item. launchd reads LaunchAgents when
/// the next Aqua session starts. Never bootstrap a second copy or boot out the
/// running process, which might itself have been launched by the 1.1 agent.
enum LaunchAtLogin {
  // Keep the Air preferences and login item separate from HiDPI 1.0.
  static let label = "pro.local.hidpi.air"

  private static var registration: LoginRegistration? {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
    let roots = [URL(fileURLWithPath: "/Applications", isDirectory: true),
                 home.appendingPathComponent("Applications", isDirectory: true)]
      .map { $0.resolvingSymlinksInPath() }
    guard Bundle.main.bundleIdentifier == label, app.pathExtension == "app",
          roots.contains(where: { app.path.hasPrefix($0.path + "/") })
    else { return nil }
    return LoginRegistration(app: app, roots: roots, home: home, defaults: .standard)
  }

  static func isEnabled() -> Bool { registration?.isEnabled() == true }
  static func reconcile() throws { try registration?.reconcile() }
  static func setEnabled(_ enabled: Bool) throws {
    guard let registration else {
      throw Failure("请先将 HiDPI 移入“应用程序”文件夹，再打开应用设置开机自启。")
    }
    try registration.setEnabled(enabled)
  }
}

private struct Failure: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

/// All filesystem and preference locations come from the caller. Tests use a
/// private directory tree and in-memory preferences.
struct LoginRegistration {
  let app: URL
  let roots: [URL]
  let home: URL
  let defaults: UserDefaults
  private let preference = "airLaunchAtLogin"
  private let files = FileManager.default
  private var directory: URL { home.appendingPathComponent("Library/LaunchAgents", isDirectory: true) }
  var agentURL: URL { directory.appendingPathComponent("\(LaunchAtLogin.label).plist") }

  init(app: URL, roots: [URL], home: URL, defaults: UserDefaults) {
    self.app = app
    self.roots = roots
    self.home = home
    self.defaults = defaults
  }

  private func settings(_ arguments: [String]) -> [String: Any] {
    // Pass the exact installed bundle to LaunchServices. With no -n, Finder
    // and the login item can both open it without starting separate copies.
    [
      "Label": LaunchAtLogin.label,
      "ProgramArguments": arguments,
      "LimitLoadToSessionType": "Aqua",
      "RunAtLoad": true,
      "ProcessType": "Interactive"
    ]
  }

  private var expected: [String: Any] { settings(["/usr/bin/open", "-g", app.path]) }

  private func attributes(_ url: URL) throws -> [FileAttributeKey: Any]? {
    do { return try files.attributesOfItem(atPath: url.path) }
    catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
      return nil
    }
  }

  private func owns(_ arguments: [String]) throws -> Bool {
    let path: String
    let suffix = "/Contents/MacOS/hidpi"
    if arguments.count == 1, arguments[0].hasSuffix(suffix) {
      path = String(arguments[0].dropLast(suffix.count))  // Air 1.1
    } else if arguments.count == 3, arguments[0] == "/usr/bin/open", arguments[1] == "-g" {
      path = arguments[2]
    } else { return false }
    if path == app.path { return true }

    // After a move, a vanished app is identifiable only by an official path.
    // Check a present bundle even when it uses an official name. The 1.0
    // release has the same filename but a different bundle identifier.
    guard path.hasSuffix(".app"), !path.utf8.contains(0),
          roots.contains(where: { path.hasPrefix($0.path + "/") }) else { return false }
    let old = URL(fileURLWithPath: path, isDirectory: true)
    guard old.standardizedFileURL.path == path else { return false }
    guard let info = try attributes(old) else {
      return roots.contains { root in
        ["HiDPI.app", "HiDPI Air.app"].contains { root.appendingPathComponent($0).path == path }
      }
    }
    guard info[.type] as? FileAttributeType == .typeDirectory,
          old.resolvingSymlinksInPath().path == path, let bundle = Bundle(url: old) else { return false }
    return bundle.bundleIdentifier == LaunchAtLogin.label &&
      bundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String == "hidpi"
  }

  /// Distinguish an absent registration from a conflicting file or symlink.
  private func current() throws -> NSDictionary? {
    guard let folder = try attributes(directory) else { return nil }
    guard folder[.type] as? FileAttributeType == .typeDirectory else {
      throw Failure("登录项目录异常，已停止修改。")
    }
    guard let file = try attributes(agentURL) else { return nil }
    guard file[.type] as? FileAttributeType == .typeRegular,
          (file[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
          (file[.referenceCount] as? NSNumber)?.intValue == 1,
          let permissions = (file[.posixPermissions] as? NSNumber)?.intValue,
          permissions & 0o022 == 0,
          let bytes = (file[.size] as? NSNumber)?.uint64Value, (1...65536).contains(bytes),
          let plist = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: agentURL), format: nil) as? NSDictionary,
          let args = plist["ProgramArguments"] as? [String],
          plist.isEqual(to: settings(args)), try owns(args)
    else {
      throw Failure("登录项文件冲突，已保留原文件。请检查 \(agentURL.path)")
    }
    return plist
  }

  func isEnabled() -> Bool {
    guard let plist = try? current() else { return false }
    return plist.isEqual(to: expected)
  }

  func reconcile() throws {
    let preferred = defaults.object(forKey: preference) as? Bool
    guard preferred != false else { return }
    let existing = try current()
    if existing == nil && preferred == true {
      // Respect removal of the registration outside this app, too.
      defaults.set(false, forKey: preference)
      return
    }
    if existing?.isEqual(to: expected) != true { try setEnabled(true) }
    else if preferred == nil { defaults.set(true, forKey: preference) }
  }

  func setEnabled(_ enabled: Bool) throws {
    let previous = try current()
    if enabled {
      let plist = expected
      if previous?.isEqual(to: plist) != true {
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: agentURL, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: agentURL.path)
        guard try current()?.isEqual(to: plist) == true else {
          throw Failure("写入后未能核对登录项，请检查 \(agentURL.path)")
        }
      }
    } else if previous != nil {
      try files.removeItem(at: agentURL)
    }
    defaults.set(enabled, forKey: preference)
  }
}
