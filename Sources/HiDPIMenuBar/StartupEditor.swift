import AppKit
import HiDPICore
import UniformTypeIdentifiers

extension DisplayIdentity {
  var startupStore: StartupStore { StartupStore(serial: serial) }
}

private extension StartupColor {
  var label: String {
    switch self {
    case .unchanged: return "不更改颜色"
    case .system: return "系统默认"
    case .file(let path): return DisplayColor(factory: nil, custom: path).profileLabel
    }
  }
}

extension StartupDefaults {
  init(current: AirMode, profile: DisplayColor?) {
    let color: StartupColor = profile.map { $0.selected.map(StartupColor.file) ?? .system } ?? .unchanged
    self.init(size: current.size, hiDPI: current.hiDPI, milliHz: current.milliHz, color: color)
  }

  var summary: String {
    let rate = milliHz.map { AirMode(id: 0, size: size, pixels: size, hz: Double($0) / 1000).rateText }
      ?? "沿用当前刷新率"
    return "\(size) \(hiDPI ? "HiDPI" : "1×") · \(rate) · \(color.label)"
  }
}

@MainActor func chooseColorFile(for screen: DisplayIdentity, prompt: String) -> String? {
  let picker = NSOpenPanel()
  picker.title = "选取显示器颜色描述文件"
  picker.message = "选择 RGB 显示器描述文件，使用期间请保留原文件。"
  picker.prompt = prompt
  picker.directoryURL = URL(fileURLWithPath: DisplayColor.directory, isDirectory: true)
  picker.allowedContentTypes = ["icc", "icm"].compactMap { UTType(filenameExtension: $0) }
  picker.allowsMultipleSelection = false
  picker.canChooseDirectories = false
  NSApp.activate(ignoringOtherApps: true)
  screen.center(picker)
  guard picker.runModal() == .OK, let url = picker.url else { return nil }
  return url.standardizedFileURL.path
}

/// A short-lived draft for DisplayPanel, with no window or modal event loop.
@MainActor final class StartupEditor {
  enum Change {
    case size(DesktopSize), rate(Int?), profile(StartupColor), density(Bool), current, standard
  }

  private let catalog: DisplayCatalog
  private let current: StartupDefaults
  private let profile: DisplayColor?
  private let sizes: [DesktopSize]
  private var colors: [(value: StartupColor, name: String)] = [(.unchanged, "不更改颜色")]
  private(set) var draft: StartupDefaults
  // Keep the catalog's preferred order for “沿用当前”. Only the menu sorts by Hz.
  private var rates: [AirMode] = []
  private var fileSelectionFailed = false
  private(set) var densityEnabled = false
  private(set) var canSave = false
  private(set) var hint = ""
  private let login: Bool

  init(catalog: DisplayCatalog, profile: DisplayColor?, saved: StartupDefaults, login: Bool) {
    self.catalog = catalog
    draft = saved
    self.login = login
    current = StartupDefaults(current: catalog.current, profile: profile)
    sizes = Set(AirProfile.commonSizes + [catalog.current.size, saved.size]).sorted()
    self.profile = profile
    if let profile {
      for row in profile.choices(screenName: "H27T22C", available: ColorProfileCatalog.available) {
        add(row.path.map(StartupColor.file) ?? .system, name: row.name)
      }
    }
    // Retain the saved selection even when ColorSync is unreadable. Never
    // infer a factory profile or silently replace the user's saved choice.
    add(saved.color, name: saved.color.label)
    validate()
  }

  private func add(_ value: StartupColor, name: String) {
    guard !colors.contains(where: { $0.value == value }) else { return }
    var label = name
    var number = 2
    // Put the number first so the compact panel cannot truncate it away.
    while colors.contains(where: { $0.name == label }) { label = "(\(number)) \(name)"; number += 1 }
    colors.append((value, label))
  }

  var profileName: String {
    if case .file = draft.color, let row = colors.first(where: { $0.value == draft.color }) {
      return row.name
    }
    return draft.color.label
  }

  var rateText: String {
    guard let hz = draft.milliHz else { return "沿用当前" }
    return AirMode(id: 0, size: draft.size, pixels: draft.size, hz: Double(hz) / 1000).rateText
  }

  func choices(_ picker: Picker) -> [Option] {
    switch picker {
    case .resolution:
      return sizes.map { size in
        // The native flag belongs to a specific mode, including its refresh rate.
        let preferred = draft.milliHz.flatMap { rate in
          catalog.choices(size).first { $0.milliHz == rate }
        }
        let mode = preferred ?? catalog.quickMode(size)
        let label = mode == nil ? "不可用" : catalog.availability(of: mode).rawValue
        return Option(size.description, mode == nil ? nil : .draft(.size(size)),
                      checked: size == draft.size, detail: label)
      }
    case .rate:
      var items = [Option("沿用当前刷新率", .draft(.rate(nil)), checked: draft.milliHz == nil)]
      items += AirProfile.ratesForMenu(rates).map {
        Option($0.rateText, .draft(.rate($0.milliHz)), checked: $0.milliHz == draft.milliHz)
      }
      if !items.contains(where: { $0.checked }) {
        items.append(Option(rateText + "（不可用）", nil, checked: true))
      }
      return items
    case .profile:
      let rows = colors.map { item -> Option in
        let enabled = profile != nil || item.value == .unchanged
        let tip: String?
        if case .file(let path) = item.value { tip = path } else { tip = nil }
        return Option(item.name, enabled ? .draft(.profile(item.value)) : nil,
                      checked: draft.color == item.value, tip: tip)
      }
      let file = profile == nil ? Option("无法读取颜色，请重新检测", nil)
                                : Option("选取其他描述文件…", .chooseDraftFile)
      return rows + [.divider, file]
    case .more: return []
    }
  }

  func chooseFile(_ path: String) {
    guard let profile else { return }
    guard ColorProfileCatalog.verified(path) else {
      fileSelectionFailed = true
      validate(previous: draft)
      return
    }
    let color: StartupColor = path == profile.factory ? .system : .file(path)
    add(color, name: color.label)
    change(.profile(color))
  }

  func change(_ change: Change) {
    let previous = draft
    defer { validate(previous: previous) }
    var size = draft.size, high = draft.hiDPI, hz = draft.milliHz, color = draft.color
    switch change {
    case .current: fileSelectionFailed = false; draft = current; return
    case .standard: fileSelectionFailed = false; draft = .standard; return
    case .size(let new): size = new
    case .rate(let new): hz = new
    case .profile(let new): fileSelectionFailed = false; color = new
    case .density(let new): high = new
    }
    draft = StartupDefaults(size: size, hiDPI: high, milliHz: hz, color: color)
  }

  private func validate(previous: StartupDefaults? = nil) {
    if previous?.size != draft.size || previous?.hiDPI != draft.hiDPI {
      rates = catalog.choices(draft.size, hiDPI: draft.hiDPI)
      densityEnabled = !catalog.choices(draft.size, hiDPI: !draft.hiDPI).isEmpty
    }
    canSave = false
    guard profile != nil || draft.color == .unchanged else {
      hint = "颜色读取失败，请选“不更改颜色”"
      return
    }
    guard !fileSelectionFailed else {
      hint = "文件无效，请重新选择颜色描述文件"
      return
    }
    guard !rates.isEmpty else {
      hint = densityEnabled ? "此尺寸不支持当前密度，请切换 HiDPI" : "此档位不可用，请更换分辨率"
      return
    }
    let valid = draft.isValid
    if case .file(let path) = draft.color, !valid || !ColorProfileCatalog.available(path) {
      hint = "颜色文件不可用，请重新选择"
      return
    }
    guard valid, let target = rates.first(where: { draft.milliHz == nil || $0.milliHz == draft.milliHz }) else {
      hint = "此刷新率不可用，请重新选择"
      return
    }
    // A partial ColorSync record may expose the custom selection alone.
    // Another timing gets its own record and is checked after its preview.
    if draft.color == .system, target.sameRendering(as: catalog.current),
       profile?.update(to: nil) == .missingFactory {
      hint = "系统默认颜色不可用，请重新检测"
      return
    }
    canSave = true
    if !target.sameRendering(as: catalog.current) { hint = "先预览 15 秒，确认后保存" }
    else if !login { hint = "保存后应用。开机自启已关闭" }
    else { hint = "保存后应用，登录时自动恢复" }
  }
}
