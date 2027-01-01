public enum MirrorStatus {
  case disabled, enabled, updateAvailable, incomplete
}

#if os(macOS) && !HIDPI_OFFLINE
import Foundation
import CryptoKit

/// The app never runs as root. Only a pre-authenticated snapshot of the signed
/// helper and its fixed LaunchAgent definition enter the installation command.
public enum HeadlessMode {
  private static let registration = MirrorRegistration()
  public static func status() -> MirrorStatus {
    registration.status(expected: Bundle.main.object(forInfoDictionaryKey: "HiDPIMirrorSHA256") as? String)
  }

  public enum Change { case complete, removedJobOnly }

  @MainActor public static func setEnabled(_ enabled: Bool) async throws -> Change {
    let state = status()
    if state == (enabled ? .enabled : .disabled) { return .complete }
    let bundle = Bundle.main
    guard bundle.bundleIdentifier == "pro.local.hidpi.air",
          let executable = bundle.executableURL else { throw MirrorError.package }
    let helper = executable.deletingLastPathComponent().appendingPathComponent("HiDPIMirror")
    let digest = bundle.object(forInfoDictionaryKey: "HiDPIMirrorSHA256") as? String
    let payload = enabled ? try MirrorRegistration.payload(at: helper, digest: digest) : nil
    let previous = enabled && state == .updateAvailable ? registration.installedDigest() : nil
    let command = try registration.command(installing: payload, replacing: previous)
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
      default: throw MirrorError.install
      }
    }
    guard registration.matches(payload) else { throw MirrorError.install }
    return .complete
  }
}

private enum MirrorError: LocalizedError {
  case package, conflict, busy, install
  var errorDescription: String? {
    switch self {
    case .package: return "镜像助手缺失或校验失败。请重新安装完整的 HiDPI.app。"
    case .conflict: return "登录前助手或其目录存在冲突。请检查 /Library/LaunchAgents 和 /Library/PrivilegedHelperTools 中的 pro.local.hidpi.air.mirror 项目。"
    case .busy: return "镜像助手正在安装或上次操作已中断，请检查安装锁。"
    case .install: return "无法核实镜像助手的安装状态。请重新打开“…”菜单检查。"
    }
  }
}

struct MirrorRegistration {
  static let label = "pro.local.hidpi.air.mirror"
  private static let helperSize = 1...(128 * 1024)
  private let library: URL
  private let owner: uid_t
  init() {
    library = URL(fileURLWithPath: "/Library", isDirectory: true)
    owner = 0
  }

  #if HIDPI_INSTALL_TEST
  // This initializer is absent from the app and never requests authorization.
  init(testLibrary: URL) {
    precondition(testLibrary.path.hasPrefix("/private/") && getuid() != 0)
    owner = getuid()
    library = testLibrary
  }
  #endif

  private var agents: URL { library.appendingPathComponent("LaunchAgents") }
  private var tools: URL { library.appendingPathComponent("PrivilegedHelperTools") }
  var agent: URL { agents.appendingPathComponent(Self.label + ".plist") }
  var binary: URL { tools.appendingPathComponent(Self.label) }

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

  // The More menu reads these files on the main thread. Bound both the
  // metadata check and the read, even if a file is replaced between them.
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

  private func valid(_ url: URL, _ mode: Int, directory: Bool = false) -> Bool {
    guard let info = try? FileManager.default.attributesOfItem(atPath: url.path),
          info[.type] as? FileAttributeType == (directory ? .typeDirectory : .typeRegular),
          (info[.ownerAccountID] as? NSNumber)?.uint32Value == owner,
          (info[.posixPermissions] as? NSNumber)?.intValue == mode else { return false }
    if directory { return true }
    guard (info[.referenceCount] as? NSNumber)?.intValue == 1,
          let size = (info[.size] as? NSNumber)?.intValue else { return false }
    return url == binary ? Self.helperSize.contains(size) : size == definition.count
  }

  private var registered: Bool {
    let job = definition
    return valid(agents, 0o755, directory: true) && valid(agent, 0o644) &&
      Self.read(agent, size: job.count...job.count) == job
  }

  var jobIsAbsent: Bool {
    do { _ = try FileManager.default.attributesOfItem(atPath: agent.path); return false }
    catch let error as CocoaError { return error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile }
    catch { return false }
  }

  func status(expected: String?) -> MirrorStatus {
    guard registered else { return .disabled }
    guard valid(tools, 0o755, directory: true), valid(binary, 0o755),
          let digest = installedDigest() else { return .incomplete }
    return expected == nil || digest == expected ? .enabled : .updateAvailable
  }

  func isEnabled() -> Bool {
    registered && valid(tools, 0o755, directory: true) && valid(binary, 0o755)
  }

  func matches(_ payload: Data?) -> Bool {
    if let payload { return isEnabled() && Self.read(binary) == payload }
    return jobIsAbsent && !FileManager.default.fileExists(atPath: binary.path)
  }

  /// The launchd job is published last and removed first. Recheck everything
  /// after the admin prompt, and never execute a path in the user's bundle.
  func command(installing payload: Data?, replacing previous: String? = nil) throws -> String {
    if let previous {
      guard payload != nil, previous.count == 64, previous.allSatisfy({ $0.isASCII && $0.isHexDigit })
      else { throw MirrorError.conflict }
    }
    guard library.path.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/._-".contains($0)) })
    else { throw MirrorError.conflict }
    let shell = """
    set -eu
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    export PATH
    umask 022
    uid='\(owner)'
    [ "$(/usr/bin/id -u)" = "$uid" ] || exit 71
    for dir in '\(library.path)' '\(agents.path)' '\(tools.path)'; do
      [ ! -L "$dir" ] || exit 71
      [ -e "$dir" ] || /bin/mkdir -m 755 "$dir"
      [ -d "$dir" ] && [ "$(/usr/bin/stat -f '%u:%Lp' "$dir")" = "$uid:755" ] || exit 71
    done
    agent='\(agent.path)'
    helper='\(binary.path)'
    lock="$helper.lock"
    /bin/mkdir -m 700 "$lock" || exit 72
    cleanup() {
      /bin/rm -f "$lock/job" "$lock/tool"
      /bin/rmdir "$lock"
    }
    trap cleanup EXIT
    trap 'exit 74' HUP INT TERM
    check() {
      [ ! -L "$1" ] && [ -f "$1" ] &&
        [ "$(/usr/bin/stat -f '%u:%Lp:%l' "$1")" = "$uid:$2:1" ] || exit 71
    }
    verify() {
      /usr/bin/codesign --verify --strict -R='identifier "\(Self.label)"' "$1" || exit 73
    }
    printf %s '\(definition.base64EncodedString())' | /usr/bin/base64 -D > "$lock/job"
    /usr/bin/plutil -lint "$lock/job" >/dev/null
    [ ! -L "$agent" ] || exit 71
    if [ -e "$agent" ]; then
      check "$agent" 644
      /usr/bin/cmp -s "$agent" "$lock/job" || exit 73
    fi
    """ + "\n"
    guard let payload else {
      // Only the exact job checked above belongs to us. A missing or damaged
      // helper must not keep that job active. Never remove an unverified file.
      return shell + """
      [ -f "$agent" ] || exit 73
      if [ ! -L "$helper" ] && [ ! -e "$helper" ]; then
        /bin/rm "$agent"
        exit 0
      fi
      if ! (check "$helper" 755 && verify "$helper"); then
        /bin/rm "$agent"
        exit 75
      fi
      /bin/rm "$agent"
      /bin/rm "$helper"
      """
    }
    guard Self.helperSize.contains(payload.count) else { throw MirrorError.package }
    return shell + """
    [ ! -L "$helper" ] || exit 71
    if [ -e "$helper" ]; then
      check "$helper" 755
      verify "$helper"
    fi
    printf %s '\(payload.base64EncodedString())' | /usr/bin/base64 -D > "$lock/tool"
    /bin/chmod 755 "$lock/tool"
    /bin/chmod 644 "$lock/job"
    check "$lock/tool" 755
    check "$lock/job" 644
    verify "$lock/tool"
    previous='\(previous ?? "")'
    if [ -n "$previous" ]; then
      [ -f "$agent" ] && [ -f "$helper" ] || exit 73
      [ "$(/usr/bin/shasum -a 256 "$helper" | /usr/bin/awk '{print $1}')" = "$previous" ] || exit 73
      /bin/mv -f "$lock/tool" "$helper"
      exit 0
    fi
    if [ -e "$helper" ]; then
      /usr/bin/cmp -s "$helper" "$lock/tool" || exit 73
    else
      /bin/mv "$lock/tool" "$helper"
    fi
    if [ ! -e "$agent" ]; then
      if ! /bin/mv "$lock/job" "$agent"; then
        if [ ! -e "$lock/tool" ]; then /bin/rm "$helper"; fi
        exit 74
      fi
    fi
    """
  }
}
#endif
