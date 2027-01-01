import Foundation

/// A separate store for each test. Removing a persistent preferences domain
/// can still leave an empty plist in the Mac user's Library.
final class TestDefaults: UserDefaults {
  private var values: [String: Any] = [:]
  var failNextWrite = false

  override func object(forKey key: String) -> Any? { values[key] }
  override func string(forKey key: String) -> String? { values[key] as? String }
  override func data(forKey key: String) -> Data? { values[key] as? Data }
  override func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
  override func removeObject(forKey key: String) { values[key] = nil }

  override func set(_ value: Bool, forKey key: String) { set(value as Any, forKey: key) }
  override func set(_ value: Any?, forKey key: String) {
    if failNextWrite {
      failNextWrite = false
      values[key] = Data("corrupt".utf8)
    } else {
      values[key] = value
    }
  }
}
