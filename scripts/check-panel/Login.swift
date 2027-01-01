import Foundation

/// Never call the live LaunchAtLogin entry points from this executable.
@main struct LoginChecks {
  struct Failure: Error { let reason: String }

  static func require(_ ok: Bool, _ reason: String) throws {
    if !ok { throw Failure(reason: reason) }
  }

  static func expectConflict(_ operation: () throws -> Void) throws {
    do { try operation() } catch { return }
    throw Failure(reason: "登录项冲突未被拦截。")
  }

  static func main() {
    do { try check() } catch { print(error); exit(1) }
  }

  static func check() throws {
    let files = FileManager.default
    let suite = "HiDPI.LoginTests." + UUID().uuidString
    let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(suite, isDirectory: true)
    try files.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: root) }
    let prefs = TestDefaults()

    let home = root.appendingPathComponent("Home", isDirectory: true)
    let system = root.appendingPathComponent("Applications", isDirectory: true)
    let local = home.appendingPathComponent("Applications", isDirectory: true)
    let app = local.appendingPathComponent("HiDPI.app", isDirectory: true)
    let localAir = local.appendingPathComponent("HiDPI Air.app", isDirectory: true)
    let legacy = system.appendingPathComponent("HiDPI.app", isDirectory: true)
    let old = system.appendingPathComponent("HiDPI Air.app", isDirectory: true)
    let item = LoginRegistration(app: app, roots: [local, system], home: home, defaults: prefs)
    let agent = item.agentURL
    let preference = "airLaunchAtLogin"
    try require(agent.path == home.path + "/Library/LaunchAgents/pro.local.hidpi.air.plist", "测试路径不正确。")

    try item.reconcile()
    try require(item.isEnabled() && prefs.bool(forKey: preference), "首次安装未启用。")
    let data = try Data(contentsOf: agent)
    guard let original = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          original["ProgramArguments"] as? [String] == ["/usr/bin/open", "-g", app.path] else {
      throw Failure(reason: "启动路径不正确。")
    }
    try item.reconcile()
    try require(try Data(contentsOf: agent) == data, "重复检查改写了登录项。")
    try item.setEnabled(false)
    try item.reconcile()
    try require(!files.fileExists(atPath: agent.path) && !item.isEnabled(), "关闭后登录项重新出现。")
    try item.setEnabled(true)
    try files.removeItem(at: agent)
    try item.reconcile()
    try item.reconcile()
    try require(!files.fileExists(atPath: agent.path) && !prefs.bool(forKey: preference), "未尊重外部移除。")
    try item.setEnabled(true)
    try require(item.isEnabled(), "无法重新开启。")

    func writeItem(_ args: [String], extra: [String: Any] = [:]) throws {
      var plist = original
      plist["ProgramArguments"] = args
      plist.merge(extra) { _, replacement in replacement }
      try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: agent)
    }
    for arguments in [[app.path + "/Contents/MacOS/hidpi"], [old.path + "/Contents/MacOS/hidpi"],
                      ["/usr/bin/open", "-g", old.path], ["/usr/bin/open", "-g", localAir.path],
                      ["/usr/bin/open", "-g", legacy.path]] {
      try writeItem(arguments)
      try item.reconcile()
      try require(item.isEnabled(), "旧版 Air 登录项迁移失败。")
    }

    func checkProtected() throws {
      let before = try Data(contentsOf: agent)
      try require(!item.isEnabled(), "错误识别为已启用。")
      try expectConflict { try item.reconcile() }
      try expectConflict { try item.setEnabled(true) }
      try expectConflict { try item.setEnabled(false) }
      try require(try Data(contentsOf: agent) == before, "冲突文件内容被修改。")
      try require(prefs.bool(forKey: preference), "冲突处理改写了偏好。")
    }
    let other = local.appendingPathComponent("Other.app", isDirectory: true)
    for arguments in [[other.path + "/Contents/MacOS/hidpi"], ["/usr/bin/open", "-g", other.path]] {
      try writeItem(arguments)
      try checkProtected()
    }
    try writeItem(["/usr/bin/open", "-g", app.path], extra: ["Program": other.path])
    try checkProtected()

    // The contents can look correct while the job is unsafe for launchd.
    try data.write(to: agent)
    for mode in [0o600, 0o644, 0o664, 0o666] {
      try files.setAttributes([.posixPermissions: mode], ofItemAtPath: agent.path)
      if mode & 0o022 == 0 { try require(item.isEnabled(), "拒绝了正常的自启项。") }
      else { try checkProtected() }
    }
    try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: agent.path)
    // Valid XML padded with whitespace isolates the file-size policy.
    for invalid in [Data(), data + Data(repeating: 32, count: 65536)] {
      try invalid.write(to: agent)
      try checkProtected()
    }

    // A same-named version 1 installation is never ours to take over.
    let legacyContents = legacy.appendingPathComponent("Contents", isDirectory: true)
    try files.createDirectory(at: legacyContents, withIntermediateDirectories: true)
    let legacyInfo = ["CFBundleIdentifier": "pro.local.hidpi", "CFBundleExecutable": "hidpi"]
    try PropertyListSerialization.data(fromPropertyList: legacyInfo, format: .xml, options: 0)
      .write(to: legacyContents.appendingPathComponent("Info.plist"))
    try writeItem(["/usr/bin/open", "-g", legacy.path])
    try checkProtected()

    // Even a previously valid install location may now contain a different app.
    let contents = old.appendingPathComponent("Contents", isDirectory: true)
    try files.createDirectory(at: contents, withIntermediateDirectories: true)
    let info = ["CFBundleIdentifier": "org.example.unrelated", "CFBundleExecutable": "hidpi"]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
      .write(to: contents.appendingPathComponent("Info.plist"))
    try writeItem(["/usr/bin/open", "-g", old.path])
    try checkProtected()

    let target = root.appendingPathComponent("copy.plist")
    try data.write(to: target)
    try files.removeItem(at: agent)
    try files.createSymbolicLink(at: agent, withDestinationURL: target)
    try checkProtected()
    try require(try files.destinationOfSymbolicLink(atPath: agent.path) == target.path, "符号链接被替换。")
    print("Login OK · isolated install, disable, external removal, re-enable, migration, permissions, size, conflicts, symlink")
  }
}
