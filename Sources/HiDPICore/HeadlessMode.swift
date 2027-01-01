/// 登录镜像与壁纸检查分别注册。镜像已注册时，壁纸任务仍可能未加载或上次检查失败。
public struct MirrorStatus: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case disabled, enabled, updateAvailable, incomplete, foreignAccount, accountUnavailable, conflict
  }
  public enum Wallpaper: Equatable, Sendable {
    case unsupported, unknown, notInstalled, notLoaded, checking, waiting, passed, repaired, failed
    public var summary: String {
      switch self {
      case .unsupported: return "系统不支持自动检查"
      case .unknown: return "暂无检查结果"
      case .notInstalled: return "尚未安装"
      case .notLoaded: return "任务未加载"
      case .checking: return "正在检查…"
      case .waiting: return "等待系统导出"
      case .passed: return "上次检查通过"
      case .repaired: return "已修复读取权限"
      case .failed: return "上次检查失败"
      }
    }
  }
  public let kind: Kind
  public let wallpaper: Wallpaper
  public init(_ kind: Kind, wallpaper: Wallpaper = .unknown) {
    self.kind = kind
    self.wallpaper = wallpaper
  }
  public static let disabled = MirrorStatus(.disabled, wallpaper: .notInstalled)
  public static let enabled = MirrorStatus(.enabled)
  public static let updateAvailable = MirrorStatus(.updateAvailable)
  public static let incomplete = MirrorStatus(.incomplete)
}

#if os(macOS) && !HIDPI_OFFLINE
import Foundation
import CryptoKit
import OpenDirectory

/// 应用以当前用户身份运行。授权操作使用已校验的助手副本，分别管理登录镜像和当前账户的壁纸任务。
public enum HeadlessMode {
  public static func status() -> MirrorStatus {
    MirrorRegistration().status(expected: Bundle.main.object(forInfoDictionaryKey: "HiDPIMirrorSHA256") as? String)
  }

  public enum Change { case complete, removedJobOnly }

  @MainActor public static func setEnabled(_ enabled: Bool) async throws -> Change {
    let bundle = Bundle.main
    guard bundle.bundleIdentifier == "pro.local.hidpi.air",
          let executable = bundle.executableURL else { throw MirrorError.package }
    let helper = executable.deletingLastPathComponent().appendingPathComponent("HiDPIMirror")
    let digest = bundle.object(forInfoDictionaryKey: "HiDPIMirrorSHA256") as? String
    // 每次操作都重新查询账户。暂时查不到时中止本次操作，保留稍后重试的机会。
    let registration = MirrorRegistration()
    let state = registration.status(expected: digest)
    switch state.kind {
    case .foreignAccount, .conflict: throw MirrorError.conflict
    case .accountUnavailable: throw MirrorError.account
    case .disabled where !enabled: return .complete
    case .enabled where enabled && ![.failed, .notLoaded, .unknown].contains(state.wallpaper):
      return .complete
    default: break
    }
    // 卸载时也使用应用包内校验过的副本，避免执行系统目录中可能已被替换的助手。
    let payload = try MirrorRegistration.payload(at: helper, digest: digest)
    let previous = enabled && (state.kind == .updateAvailable || state.kind == .incomplete)
      ? registration.replacementDigest() : nil
    let command = try registration.command(installing: enabled ? payload : nil, replacing: previous,
                                           cleanupHelper: enabled ? nil : payload)
    guard let script = NSAppleScript(source: ScaleOverride.authorizationSource(shell: command))
      else { throw MirrorError.install }
    var error: NSDictionary?
    script.executeAndReturnError(&error)
    if let error {
      switch error["NSAppleScriptErrorNumber"] as? Int {
      case -128: throw CancellationError()
      case 75 where !enabled && registration.jobIsAbsent: return .removedJobOnly
      case 71, 73: throw MirrorError.conflict
      case 72: throw MirrorError.busy
      case 76: throw MirrorError.service
      case 77: throw MirrorError.cleanup
      default: throw MirrorError.install
      }
    }
    guard registration.matches(enabled ? payload : nil) else { throw MirrorError.install }
    return .complete
  }
}

enum MirrorError: LocalizedError {
  case package, conflict, busy, install, service, cleanup, account
  var errorDescription: String? {
    switch self {
    case .account: return "暂时无法确认当前账户。请稍后重试。"
    case .package: return "镜像助手缺失或校验失败。请重新安装完整的 HiDPI.app。"
    case .conflict: return "助手文件有冲突，或壁纸任务属于其他账户。请使用最初启用无头模式的账户重试。"
    case .service: return "无法注册或停止壁纸任务。请在“系统设置”中检查是否允许 HiDPI 在后台运行。"
    case .cleanup: return "未能完全撤销 HiDPI 添加的壁纸读取权限。请使用最初启用无头模式的账户重试。"
    case .busy: return "安装仍在进行，或上次的安装记录无法核实。请稍后重试。"
    case .install: return "无法确认镜像助手的安装状态。请重新打开“更多选项”，查看无头模式状态。"
    }
  }
}

struct MirrorRegistration {
  static let label = "pro.local.hidpi.air.mirror"
  static let wallpaperLabel = "pro.local.hidpi.air.wallpaper"
  static let helperSize = 1...(128 * 1024)
  let library: URL
  let owner: uid_t
  let account: UUID?
  let requiresAccount: Bool

  private static func localAccount() throws -> UUID? {
    guard #available(macOS 14, *), getuid() >= 501 else { return nil }
    let node = try ODNode(session: .default(), type: ODNodeType(kODNodeTypeLocalNodes))
    let record = try node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(),
                                 attributes: [kODAttributeTypeGUID, kODAttributeTypeUniqueID])
    guard try record.values(forAttribute: kODAttributeTypeUniqueID).first as? String == String(getuid()),
          let text = try record.values(forAttribute: kODAttributeTypeGUID).first as? String else { return nil }
    return UUID(uuidString: text)
  }
  init() {
    library = URL(fileURLWithPath: "/Library", isDirectory: true)
    owner = 0
    if #available(macOS 14, *) { requiresAccount = true } else { requiresAccount = false }
    account = try? Self.localAccount()
  }

  #if HIDPI_INSTALL_TEST
  // 仅供隔离测试使用，应用不会编入这个初始化方法。
  init(testLibrary: URL, account: UUID? = UUID(), requiresAccount: Bool = true) {
    precondition(testLibrary.path.hasPrefix("/private/") && getuid() != 0)
    owner = getuid()
    self.account = account
    self.requiresAccount = requiresAccount
    library = testLibrary
  }
  #endif

  var agents: URL { library.appendingPathComponent("LaunchAgents") }
  var daemons: URL { library.appendingPathComponent("LaunchDaemons") }
  var wallpaperAgent: URL { daemons.appendingPathComponent(Self.wallpaperLabel + ".plist") }
  var tools: URL { library.appendingPathComponent("PrivilegedHelperTools") }
  var agent: URL { agents.appendingPathComponent(Self.label + ".plist") }
  var binary: URL { tools.appendingPathComponent(Self.label) }
  var database: URL {
    #if HIDPI_INSTALL_TEST
    return library
    #else
    return URL(fileURLWithPath: "/private/var/db", isDirectory: true)
    #endif
  }
  var resultFile: URL { database.appendingPathComponent(Self.wallpaperLabel + "." + (account?.uuidString ?? "") + ".last") }
  var receipt: URL? { account.map { database.appendingPathComponent(Self.wallpaperLabel + "." + $0.uuidString) } }

  // macOS 可能整体替换 PNG，因此同时监视文件和目录。定期检查可补上漏报的变更。
  var wallpaperDefinition: Data {
    guard let id = account?.uuidString else { return Data() }
    return wallpaperDefinition(for: id)
  }
  private func wallpaperDefinition(for id: String) -> Data {
    let cache = "/private/var/db/Wallpapers/" + id
    return Data("""
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
      <key>Label</key><string>\(Self.wallpaperLabel)</string>
      <key>ProgramArguments</key><array><string>\(binary.path)</string><string>--wallpaper</string><string>\(id)</string></array>
      <key>RunAtLoad</key><true/>
      <key>WatchPaths</key><array><string>\(cache)</string><string>\(cache)/Wallpaper.png</string></array>
      <key>StartInterval</key><integer>300</integer>
      <key>ProcessType</key><string>Background</string>
      <key>AssociatedBundleIdentifiers</key><array><string>pro.local.hidpi.air</string></array>
    </dict></plist>
    """.utf8)
  }

  var definition: Data {
    Data("""
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0"><dict>
      <key>Label</key><string>\(Self.label)</string>
      <key>ProgramArguments</key><array><string>\(binary.path)</string></array>
      <key>LimitLoadToSessionType</key><string>LoginWindow</string>
      <key>RunAtLoad</key><true/>
      <key>AssociatedBundleIdentifiers</key><array><string>pro.local.hidpi.air</string></array>
    </dict></plist>
    """.utf8)
  }

  // 即使刚核对过文件大小，读取时也只多取一个字节来判断文件是否超限。
  private static func read(_ url: URL, size: ClosedRange<Int> = helperSize) -> Data? {
    guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? file.close() }
    guard let data = try? file.read(upToCount: size.upperBound + 1), size.contains(data.count)
    else { return nil }
    return data
  }

  static func payload(at url: URL, digest: String?) throws -> Data {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
          attrs[.type] as? FileAttributeType == .typeRegular,
          let data = read(url),
          SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == digest
    else { throw MirrorError.package }
    return data
  }

  func installedDigest() -> String? {
    guard let data = Self.read(binary) else { return nil }
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  // 安装中断时可能只剩旧助手。先从核验过的路径计算摘要，授权后再核对所有者、签名及摘要。
  func replacementDigest() -> String? {
    guard valid(tools, 0o755, directory: true), valid(binary, 0o755) else { return nil }
    return installedDigest()
  }

  private func valid(_ url: URL, _ mode: Int, directory: Bool = false) -> Bool {
    guard let info = try? FileManager.default.attributesOfItem(atPath: url.path),
          info[.type] as? FileAttributeType == (directory ? .typeDirectory : .typeRegular),
          (info[.ownerAccountID] as? NSNumber)?.uint32Value == owner,
          (info[.posixPermissions] as? NSNumber)?.intValue == mode else { return false }
    if directory { return true }
    guard (info[.referenceCount] as? NSNumber)?.intValue == 1,
          let size = (info[.size] as? NSNumber)?.intValue else { return false }
    if url == binary { return Self.helperSize.contains(size) }
    if url == resultFile { return size == 8 }
    return size == (url == wallpaperAgent ? wallpaperDefinition.count : definition.count)
  }

  private var registered: Bool {
    let job = definition
    return valid(agents, 0o755, directory: true) && valid(agent, 0o644) &&
      Self.read(agent, size: job.count...job.count) == job
  }

  private var wallpaperRegistered: Bool {
    let job = wallpaperDefinition
    return !job.isEmpty && valid(daemons, 0o755, directory: true) && valid(wallpaperAgent, 0o644) &&
      Self.read(wallpaperAgent, size: job.count...job.count) == job
  }

  private func absent(_ url: URL) -> Bool {
    do { _ = try FileManager.default.attributesOfItem(atPath: url.path); return false }
    catch let error as CocoaError { return error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile }
    catch { return false }
  }

  var jobIsAbsent: Bool { absent(agent) && absent(wallpaperAgent) }

  // 任务丢失后仍可能留有权限记录。这里只比对文件名，授权后再完整核对。
  private var foreignReceipt: Bool {
    guard let account,
          let names = try? FileManager.default.contentsOfDirectory(atPath: database.path) else { return false }
    let prefix = Self.wallpaperLabel + "."
    return names.contains { name in
      guard name.hasPrefix(prefix), let id = UUID(uuidString: String(name.dropFirst(prefix.count))) else { return false }
      return id != account
    }
  }

  enum Service: Equatable {
    case missing, unknown, conflict, foreign, loaded(MirrorStatus.Wallpaper)
  }

  // 等待 PNG 导出时任务也会正常退出。用助手写入的 8 字节标记区分等待、通过和已修复。
  private var lastResult: MirrorStatus.Wallpaper {
    guard valid(resultFile, 0o644), let data = Self.read(resultFile, size: 8...8) else { return .unknown }
    switch String(decoding: data, as: UTF8.self) {
    case "HDP1PASS": return .passed
    case "HDP1WAIT": return .waiting
    case "HDP1DONE": return .repaired
    default: return .unknown
    }
  }

  // 先核对任务路径、参数和账户，再解释退出状态。授权操作会独立检查实际加载的任务。
  func serviceState(_ report: String) -> Service {
    let lines = report.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    guard let start = lines.firstIndex(of: "arguments = {"), start + 4 < lines.count,
          lines.contains("path = " + wallpaperAgent.path), lines.contains("program = " + binary.path),
          lines[start+1] == binary.path, lines[start+2] == "--wallpaper", lines[start+4] == "}",
          let uuid = UUID(uuidString: lines[start+3]), uuid.uuidString == lines[start+3] else {
      return .conflict
    }
    guard uuid == account else { return .foreign }
    if lines.contains("state = running") || lines.contains("runs = 0") { return .loaded(.checking) }
    if lines.contains("last exit code = 0") { return .loaded(lastResult) }
    if lines.contains(where: { $0.hasPrefix("last terminating signal = ") ||
      ($0.hasPrefix("last exit code = ") && Int($0.dropFirst(17)) != nil) }) { return .loaded(.failed) }
    return .loaded(.unknown)
  }

  private func service() -> Service {
    #if HIDPI_INSTALL_TEST
    return wallpaperRegistered ? .loaded(.unknown) : .missing
    #else
    // launchctl 无响应或输出塞满管道时，超时返回未知状态，避免阻塞面板。
    let process = Process(), output = Pipe(), finished = DispatchSemaphore(value: 0)
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = ["print", "system/" + Self.wallpaperLabel]
    process.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    process.standardOutput = output
    process.standardError = output
    process.terminationHandler = { _ in finished.signal() }
    do { try process.run() } catch { return .unknown }
    guard finished.wait(timeout: .now() + 0.25) == .success else {
      if process.isRunning { process.terminate() }
      return .unknown
    }
    guard process.terminationReason == .exit else { return .unknown }
    if process.terminationStatus == 113 { return .missing }
    guard let data = try? output.fileHandleForReading.read(upToCount: 32 * 1024) else { return .unknown }
    let text = String(decoding: data, as: UTF8.self)
    if process.terminationStatus != 0 {
      return text.contains("Could not find service") ? .missing : .unknown
    }
    return serviceState(text)
    #endif
  }

  func status(expected: String?, service observed: Service? = nil) -> MirrorStatus {
    if requiresAccount && account == nil { return MirrorStatus(.accountUnavailable) }
    let hasAgent = !absent(agent), hasWall = !absent(wallpaperAgent)
    if hasAgent && !registered { return MirrorStatus(.conflict) }
    if !hasWall && foreignReceipt { return MirrorStatus(.foreignAccount) }
    if hasWall && !wallpaperRegistered {
      let count = wallpaperDefinition.count
      if account != nil, valid(daemons, 0o755, directory: true), valid(wallpaperAgent, 0o644),
         let raw = Self.read(wallpaperAgent, size: count...count),
         let plist = try? PropertyListSerialization.propertyList(from: raw, format: nil) as? [String: Any],
         let args = plist["ProgramArguments"] as? [String], args.count == 3,
         let other = UUID(uuidString: args[2]), other != account, raw == wallpaperDefinition(for: other.uuidString) {
        return MirrorStatus(.foreignAccount)
      }
      return MirrorStatus(.conflict)
    }
    let state = account == nil ? Service.missing : (observed ?? service())
    let wallpaper: MirrorStatus.Wallpaper
    switch state {
    case .foreign: return MirrorStatus(.foreignAccount)
    case .conflict: return MirrorStatus(.conflict)
    case .unknown: wallpaper = .unknown
    case .loaded(let outcome): wallpaper = outcome
    case .missing: wallpaper = !requiresAccount ? .unsupported : (hasWall ? .notLoaded : .notInstalled)
    }
    let pending = !absent(binary.appendingPathExtension("lock"))
    guard hasAgent else {
      if case .loaded = state { return MirrorStatus(.incomplete, wallpaper: wallpaper) }
      if !pending, !hasWall, absent(binary), absent(resultFile), receipt.map(absent) ?? true { return .disabled }
      return MirrorStatus(.incomplete, wallpaper: wallpaper)
    }
    guard valid(tools, 0o755, directory: true), valid(binary, 0o755),
          let digest = installedDigest() else { return MirrorStatus(.incomplete, wallpaper: wallpaper) }
    if account != nil && !hasWall || expected != nil && digest != expected {
      return MirrorStatus(.updateAvailable, wallpaper: wallpaper)
    }
    return MirrorStatus(pending ? .incomplete : .enabled, wallpaper: wallpaper)
  }

  func isEnabled() -> Bool {
    registered && (account == nil ? absent(wallpaperAgent) : wallpaperRegistered) &&
      valid(tools, 0o755, directory: true) && valid(binary, 0o755)
  }

  func matches(_ payload: Data?) -> Bool {
    if let payload { return isEnabled() && Self.read(binary) == payload }
    return jobIsAbsent && !FileManager.default.fileExists(atPath: binary.path)
  }
}
#endif
