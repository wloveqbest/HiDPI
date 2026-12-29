// Read-only M1 integration test. Compile alongside the core sources as shown in README.
import Foundation
import CoreGraphics

let panel = DisplayIdentity(CGMainDisplayID())
guard let view = DisplayCatalog(panel), panel.isTarget else {
  throw DisplayFailure("请连接 H27T22C 并设为主屏。")
}
let store = try panel.overrideStore()
func file(_ path: String) throws -> Data? {
  guard FileManager.default.fileExists(atPath: path) else { return nil }
  return try Data(contentsOf: URL(fileURLWithPath: path))
}
func snapshot() throws -> ScaleOverride.Snapshot {
  try ScaleOverride.Snapshot(target: file(store.path), backup: file(store.backupPath))
}
func parse(_ bytes: Data?) throws -> [String:Any] {
  guard let bytes else { return [:] }
  guard let dict = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String:Any]
  else { throw DisplayFailure("配置不是字典。") }
  return dict
}
let source = try snapshot()
let original = try parse(source.target)
let existing = original["scale-resolutions"] as? [Data] ?? []
let sizes = AirProfile.sizes(in: view.modes).filter {
  AirProfile.canRequest($0) && view.choices($0).isEmpty
}
for size in sizes {
  let plan = try store.plan(sizes: [(size.width, size.height)], snapshot: source)
  guard let step = try store.singleInstall(plan, snapshot: source) else {
    print("\(size) already recorded, skipped")
    continue
  }
  var expected = original
  if expected["DisplayResolutionEnabled"] == nil { expected["DisplayResolutionEnabled"] = true }
  let dimensions = [UInt32(size.doubled.width).bigEndian, UInt32(size.doubled.height).bigEndian]
  expected["scale-resolutions"] = existing + [dimensions.withUnsafeBytes { Data($0) }]
  let actual = try parse(step.change.after.target)
  let rollback = try store.rollbackTransaction(step.receipt, snapshot: step.change.after)
  guard NSDictionary(dictionary: expected).isEqual(to: actual), rollback.after == source else {
    throw DisplayFailure("模拟合并或回滚不符合预期。")
  }
  print("\(size) -> \(size.doubled), \(existing.count) + 1, exact rollback OK")
}
guard try snapshot() == source, panel.available, DisplayCatalog.read(panel.id) == view.current else {
  throw DisplayFailure("验证期间屏幕状态或文件发生变化。")
}
print("No file or mode changes · \(view.current.title)")
