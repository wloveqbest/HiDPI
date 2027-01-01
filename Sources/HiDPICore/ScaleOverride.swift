import Foundation

/// Only modifies the model-specific scale-resolutions file. The caller chooses
/// the external display. No global preference, mode change or reconnect here.
public struct ScaleOverride {
  public typealias Size = (width: Int, height: Int)

  public struct Plan {
    public let path: String
    public let added: [Size]
    public let plist: Data
    fileprivate let snapshot: Snapshot
  }

  /// An in-memory receipt for a single added mode. It cannot be decoded from
  /// untrusted input or used to request an arbitrary privileged file write.
  public struct Receipt {
    fileprivate let path: String
    fileprivate let undo: Transaction
  }

  public let path: String
  public let backupPath: String
  private static let maxBytes = 16 * 1024
  private static let base = "/Library/Displays"
  private static let backups = base + "/HiDPI-Backups"
  private let directories: [String]

  public init(vendor: UInt32, product: UInt32) throws {
    guard (1..<0xffff).contains(vendor), (1..<0xffff).contains(product) else {
      throw Failure("无法确定外接屏型号，已停止写入。")
    }
    let v = String(vendor, radix: 16), p = String(product, radix: 16)
    let contents = Self.base + "/Contents"
    let resources = contents + "/Resources"
    let overrides = resources + "/Overrides"
    let directory = overrides + "/DisplayVendorID-" + v
    directories = ["/Library", Self.base, contents, resources, overrides, directory, Self.backups]
    path = directory + "/DisplayProductID-" + p
    backupPath = Self.backups + "/" + v + "-" + p + ".plist"
  }

  public var hasBackup: Bool { FileManager.default.fileExists(atPath: backupPath) }

  public func plan(sizes: [Size]) throws -> Plan {
    try plan(sizes: sizes, snapshot: readSnapshot())
  }

  public func install(_ plan: Plan) throws {
    guard plan.path == path, try readSnapshot() == plan.snapshot else { throw Failure.conflict }
    guard !plan.added.isEmpty else { return }
    try authorize(try transaction(snapshot: plan.snapshot, installing: plan.plist))
  }

  public func installWithRollback(_ plan: Plan) throws -> Receipt? {
    guard let step = try singleInstall(plan, snapshot: readSnapshot()) else { return nil }
    try authorize(step.change)
    return step.receipt
  }

  /// Undo only this insertion. Unlike restore(), this preserves earlier modes
  /// and restores the exact previous backup, including an absent backup.
  public func rollback(_ receipt: Receipt) throws {
    try authorize(try rollbackTransaction(receipt, snapshot: readSnapshot()))
  }

  public func restore() throws {
    try authorize(try transaction(snapshot: readSnapshot(), installing: nil))
  }

  private struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
    static let conflict = Failure("配置或备份已变化。为避免覆盖其他设置，请先核对文件。")
    static let unsafeFile = Failure("配置路径中存在链接、异常文件或不安全的权限，已停止操作。")
    static let invalid = Failure("已有配置不是可安全合并的显示器 plist，已保留原文件。")
    static let large = Failure("显示器配置过大，已停止操作。单个配置文件上限为 16 KB。")
  }

  // MARK: - Data-only planning and recovery

  struct Snapshot: Equatable {
    let target: Data?
    let backup: Data?
  }

  /// Write this record *before* replacing the target. An interrupted transaction
  /// may leave either exact version on disk. A completed one permits only 'after'.
  private struct Record: Codable {
    let path: String
    let created: Bool
    let original: Data?
    let before: Data?
    let after: Data?
    let pending: Bool
    // Distinguish identical installs separated by a restore or another edit.
    // Optional for compatibility with older backup records.
    var installationID: UUID?

    func encoded() throws -> Data {
      let encoder = PropertyListEncoder()
      encoder.outputFormat = .binary
      return try encoder.encode(self)
    }
  }

  private func original(in snapshot: Snapshot) throws -> Data? {
    guard let data = snapshot.backup else { return snapshot.target }
    guard let record = try? PropertyListDecoder().decode(Record.self, from: data),
          record.path == path,
          record.created == (record.original == nil),
          record.pending || (record.before == nil && record.after != nil && record.after != record.original),
          snapshot.target == record.after || (record.pending && snapshot.target == record.before)
    else { throw Failure.conflict }
    // A decodable backup may still contain an unrelated original, or claim
    // that a file with third-party settings was created by us. Check both
    // sides of an interrupted operation, including an interrupted restore.
    try Self.validateMerge(record.after, preserving: record.original)
    if record.pending { try Self.validateMerge(record.before, preserving: record.original) }
    return record.original
  }

  /// All versions append 8-byte entries, retain the existing prefix and
  /// only set DisplayResolutionEnabled when it was previously absent.
  private static func validateMerge(_ data: Data?, preserving original: Data?) throws {
    var expected = try original.map(dictionary) ?? [:]
    if data == original { return } // A restore or its unmodified starting point.
    guard let data else { throw Failure.conflict }
    let actual = try dictionary(data)
    let prefix = expected["scale-resolutions"] as? [Data] ?? []
    guard let entries = actual["scale-resolutions"] as? [Data],
          entries.count > prefix.count, entries.starts(with: prefix) else { throw Failure.conflict }
    // Existing third-party entries can have other formats. Only the suffix
    // attributed to this app must be a sequence of new, doubled dimensions.
    var seen = Set(prefix)
    for entry in entries.dropFirst(prefix.count) {
      guard entry.count == 8, seen.insert(entry).inserted else { throw Failure.conflict }
      let width = entry.prefix(4).reduce(0) { $0 * 256 + Int($1) }
      let height = entry.suffix(4).reduce(0) { $0 * 256 + Int($1) }
      guard [width, height].allSatisfy({ $0.isMultiple(of: 2) && (320...4096).contains($0 / 2) })
      else { throw Failure.conflict }
    }
    expected["scale-resolutions"] = entries
    if expected["DisplayResolutionEnabled"] == nil { expected["DisplayResolutionEnabled"] = true }
    guard (expected as NSDictionary).isEqual(actual as NSDictionary) else { throw Failure.conflict }
  }

  private static func dictionary(_ data: Data) throws -> [String: Any] {
    guard data.count <= maxBytes else { throw Failure.large }
    guard let result = try? PropertyListSerialization.propertyList(from: data, format: nil)
      as? [String: Any] else { throw Failure.invalid }
    if let values = result["scale-resolutions"] {
      guard let entries = values as? [Data], entries.allSatisfy({ $0.count >= 8 }) else {
        throw Failure.invalid
      }
    }
    return result
  }

  func plan(sizes: [Size], snapshot: Snapshot) throws -> Plan {
    _ = try original(in: snapshot)
    guard (1...64).contains(sizes.count) else { throw Failure("一次可添加 1 到 64 个档位。") }
    var values = try snapshot.target.map(Self.dictionary) ?? [:]
    var entries = values["scale-resolutions"] as? [Data] ?? []
    var added = [Size]()
    for size in sizes {
      guard (320...4096).contains(size.width), (320...4096).contains(size.height) else {
        throw Failure("逻辑宽、高必须在 320 到 4096 之间。")
      }
      let pair = [UInt32(size.width * 2).bigEndian, UInt32(size.height * 2).bigEndian]
      let bytes = pair.withUnsafeBytes { Data($0) }
      guard !entries.contains(bytes) else { continue }
      entries.append(bytes)
      added.append(size)
    }
    if added.isEmpty, let original = snapshot.target {
      return Plan(path: path, added: [], plist: original, snapshot: snapshot)
    }
    values["scale-resolutions"] = entries
    if values["DisplayResolutionEnabled"] == nil { values["DisplayResolutionEnabled"] = true }
    let binary = snapshot.target?.starts(with: "bplist".utf8) == true
    let plist = try PropertyListSerialization.data(fromPropertyList: values,
                                                     format: binary ? .binary : .xml, options: 0)
    guard plist.count <= Self.maxBytes else { throw Failure.large }
    try Self.validateMerge(plist, preserving: snapshot.target)
    return Plan(path: path, added: added, plist: plist, snapshot: snapshot)
  }

  struct Transaction {
    let before: Snapshot
    let pending: Data
    let after: Snapshot
  }

  func singleInstall(_ plan: Plan, snapshot: Snapshot) throws
    -> (change: Transaction, receipt: Receipt)? {
    guard plan.path == path, snapshot == plan.snapshot else { throw Failure.conflict }
    guard !plan.added.isEmpty else { return nil }
    guard plan.added.count == 1 else { throw Failure("自动回滚仅支持一次新增一个档位。") }
    let change = try transaction(snapshot: snapshot, installing: plan.plist, installationID: UUID())
    let initial = try original(in: snapshot)
    let pending = try Record(path: path, created: initial == nil, original: initial,
                             before: change.after.target, after: snapshot.target, pending: true).encoded()
    let undo = Transaction(before: change.after, pending: pending, after: snapshot)
    // Reject an oversized rollback payload before asking for installation.
    _ = try command(for: undo)
    return (change, Receipt(path: path, undo: undo))
  }

  func rollbackTransaction(_ receipt: Receipt, snapshot: Snapshot) throws -> Transaction {
    guard receipt.path == path, snapshot == receipt.undo.before else { throw Failure.conflict }
    return receipt.undo
  }

  /// A nil replacement is a restore request, never an unconditional delete.
  func transaction(snapshot: Snapshot, installing replacement: Data?,
                   installationID: UUID? = nil) throws -> Transaction {
    let initial = try original(in: snapshot)
    if replacement == nil && snapshot.backup == nil { throw Failure("没有本程序为这台显示器创建的备份。") }
    let target = replacement ?? initial
    let pending = try Record(path: path, created: initial == nil, original: initial, before: snapshot.target,
                             after: target, pending: true).encoded()
    let final = try replacement.map {
      try Record(path: path, created: initial == nil, original: initial, before: nil,
                 after: $0, pending: false, installationID: installationID).encoded()
    }
    return Transaction(before: snapshot, pending: pending, after: Snapshot(target: target, backup: final))
  }

  // MARK: - Unprivileged filesystem checks

  private func readSnapshot() throws -> Snapshot {
    let manager = FileManager.default
    func attributes(_ path: String) throws -> [FileAttributeKey: Any]? {
      do { return try manager.attributesOfItem(atPath: path) }
      catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
        return nil
      }
    }
    for directory in directories {
      if let item = try attributes(directory), item[.type] as? FileAttributeType != .typeDirectory {
        throw Failure.unsafeFile
      }
    }
    func read(_ path: String, limit: Int) throws -> Data? {
      guard let item = try attributes(path) else { return nil }
      guard item[.type] as? FileAttributeType == .typeRegular,
            (item[.referenceCount] as? NSNumber)?.intValue == 1 else { throw Failure.unsafeFile }
      guard let length = (item[.size] as? NSNumber)?.intValue, length <= limit else { throw Failure.large }
      return try Data(contentsOf: URL(fileURLWithPath: path))
    }
    return try Snapshot(target: read(path, limit: Self.maxBytes),
                        backup: read(backupPath, limit: Self.maxBytes * 3 + 1024))
  }

  // MARK: - Privileged commit

  /// No shell command, path or filename from a caller. Plist bytes are transported
  /// only as base64. Recheck both files *after* authentication, under a model lock.
  func command(for change: Transaction) throws -> String {
    func b64(_ data: Data?) -> String { data?.base64EncodedString() ?? "" }
    let script = """
    set -eu
    PATH=/usr/bin:/bin:/usr/sbin:/sbin
    export PATH
    umask 022
    for dir in \(directories.joined(separator: " ")); do
      [ ! -L "$dir" ] || exit 71
      [ -e "$dir" ] || /bin/mkdir "$dir"
      [ -d "$dir" ] || exit 71
      case "$(/usr/bin/stat -f '%u:%Lp' "$dir")" in
        0:755|0:555) ;;
        *) exit 71 ;;
      esac
    done
    target='\(path)'
    record='\(backupPath)'
    lock="$record.lock"
    /bin/mkdir -m 700 "$lock" || exit 72
    tmp=''
    cleanup() {
      if [ -n "$tmp" ]; then /bin/rm -f "$tmp"; fi
      /bin/rmdir "$lock"
    }
    trap cleanup EXIT
    trap 'exit 74' HUP INT TERM
    check() {
      [ ! -L "$1" ] || exit 71
      if [ -z "$2" ]; then
        [ ! -e "$1" ] || exit 73
      else
        [ -f "$1" ] || exit 73
        [ "$(/usr/bin/stat -f '%u:%Lp:%l' "$1")" = '0:644:1' ] || exit 71
        printf '%s' "$2" | /usr/bin/base64 -D | /usr/bin/cmp -s "$1" - || exit 73
      fi
    }
    replace() {
      if [ -z "$2" ]; then
        /bin/rm -f "$1"
      else
        tmp=$(/usr/bin/mktemp "$1.XXXXXXXX")
        printf '%s' "$2" | /usr/bin/base64 -D > "$tmp"
        /usr/bin/plutil -lint "$tmp" >/dev/null
        /bin/chmod 644 "$tmp"
        /bin/mv -f "$tmp" "$1"
        tmp=''
      fi
    }
    old='\(b64(change.before.target))'
    pending='\(b64(change.pending))'
    next='\(b64(change.after.target))'
    check "$target" "$old"
    check "$record" '\(b64(change.before.backup))'
    replace "$record" "$pending"
    check "$target" "$old"
    check "$record" "$pending"
    replace "$target" "$next"
    check "$target" "$next"
    check "$record" "$pending"
    replace "$record" '\(b64(change.after.backup))'
    """
    guard script.utf8.count < 220_000 else { throw Failure.large }
    return script
  }

  // Keep individual AppleScript string literals short, even when the user
  // already has a large set of custom modes or color calibration metadata.
  func authorizationSource(for change: Transaction) throws -> String {
    Self.authorizationSource(shell: try command(for: change))
  }

  static func authorizationSource(shell command: String) -> String {
    var shell = command[...]
    var source = "set shellCommand to \"\"\n"
    while !shell.isEmpty {
      let chunk = shell.prefix(8192)
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\n", with: "\\n")
      source += "set shellCommand to shellCommand & \"\(chunk)\"\n"
      shell = shell.dropFirst(8192)
    }
    return source + "do shell script shellCommand with administrator privileges"
  }

  private func authorize(_ change: Transaction) throws {
    #if os(macOS)
    guard Thread.isMainThread else { throw Failure("请在主线程请求系统授权。") }
    guard let script = NSAppleScript(source: try authorizationSource(for: change)) else {
      throw Failure("无法创建系统授权请求。")
    }
    var error: NSDictionary?
    script.executeAndReturnError(&error)
    if let error {
      let code = error["NSAppleScriptErrorNumber"] as? Int ?? -1
      switch code {
      case -128: throw Failure("已取消授权。")
      case 71: throw Failure.unsafeFile
      case 72: throw Failure("此型号的配置正在写入，或上次操作异常退出。请检查 \(backupPath).lock")
      case 73: throw Failure.conflict
      default: throw Failure("系统未能完成操作（\(code)）。请重新检查配置与备份。")
      }
    }
    guard try readSnapshot() == change.after else { throw Failure.conflict }
    #else
    throw Failure("仅在 macOS 上支持写入显示器配置。")
    #endif
  }
}
