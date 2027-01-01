import AppKit
import HiDPICore

enum PanelAction {
  case select(AirMode), add(DesktopSize), custom, profile(String?), chooseProfile
  case editDefaults, draft(StartupEditor.Change), chooseDraftFile, endEditing, saveDefaults(StartupDefaults)
  case startupInfo, awake(Bool), login(Bool), headless(Bool), density(Bool), restore, cancelWaiting, about, quit, refresh

  var menuSymbol: String? {
    switch self {
    case .editDefaults: return "slider.horizontal.3"
    case .headless: return "rectangle.on.rectangle"
    case .refresh: return "arrow.clockwise"
    case .select: return "display"
    case .restore: return "arrow.uturn.backward"
    case .startupInfo, .about: return "info.circle"
    case .cancelWaiting: return "xmark.circle"
    case .quit: return "power"
    default: return nil
    }
  }
}

enum Picker { case resolution, rate, profile, more }

struct Option {
  static let defaultMark = "  默认"
  let title: String
  let isDefault: Bool
  let action: PanelAction?
  let checked: Bool
  let detail: String?
  let tip: String?

  init(_ title: String, _ action: PanelAction?, checked: Bool = false, isDefault: Bool = false,
       detail: String? = nil, tip: String? = nil) {
    self.title = title + (isDefault ? Self.defaultMark : "")
    self.isDefault = isDefault
    self.action = action
    self.checked = checked
    self.detail = detail
    self.tip = tip
  }
  static let divider = Option("", nil)
}

/// Keep a few values for the open panel. CoreGraphics handles and profile
/// lists belong to individual menus, never to the resident application.
@MainActor struct PanelModel {
  struct Screen {
    let name: String
    let identity: DisplayIdentity
    let current: AirMode
    let profile: DisplayColor?

    /// A menu action needs an exact restore handle. Color controls query
    /// the current mode independently and do not depend on that handle.
    func freshCatalog() -> DisplayCatalog? {
      guard current.isStandardScale, identity.isMainExternal, let catalog = DisplayCatalog(identity),
            catalog.current == current, catalog.contains(current) else { return nil }
      return catalog
    }
    var saved: StartupDefaults? {
      guard identity.supportsStartup else { return nil }
      return try? identity.startupStore.load()
    }
    var profileName: String { profile?.profileLabel ?? "读取失败" }
  }
  let display: Screen?
  var awake: Bool
  var login: Bool
  let pending: DesktopSize?
  var startupNote: String? = nil
  // Read the system registration only when opening More or inspecting the menu.
  var headlessStatus: @MainActor () -> MirrorStatus = { .disabled }

  func choices(_ picker: Picker) -> [Option] {
    if picker == .more {
      var rows: [Option] = []
      let live = display?.freshCatalog()
      if let d = display, d.identity.supportsStartup {
        if live != nil { rows.append(Option("默认设置", .editDefaults, tip: d.saved?.summary)) }
        if let startupNote { rows.append(Option("启动时未完全应用，查看原因…", .startupInfo, tip: startupNote)) }
      }
      let status = headlessStatus()
      let enabled = status == .enabled || status == .updateAvailable
      let tip = enabled ? "卸载登录前镜像助手，当前画面不变。需要管理员授权。"
                        : "登录前以 H27T22C 为主屏自动镜像。需要管理员授权安装助手。"
      if status == .incomplete {
        rows.append(Option("修复无头模式…", .headless(true), tip: "镜像助手缺失或异常。需要管理员授权。"))
        rows.append(Option("移除登录前注册项…", .headless(false), tip: "需要管理员授权。保留未通过校验的文件。"))
      } else {
        rows.append(Option("无头模式", .headless(!enabled), checked: enabled, tip: tip))
      }
      if status == .updateAvailable {
        rows.append(Option("更新镜像助手…", .headless(true), tip: "需要管理员授权。更新后在下次登录前生效。"))
      }
      rows.append(.divider)
      rows.append(Option("重新检测显示器", .refresh))
      if let d = display, d.current.size != AirProfile.recommended || !d.current.hiDPI,
         let home = live?.choices(AirProfile.recommended).first {
        rows.append(Option("切回 1920×1080 HiDPI", .select(home)))
      }
      if let size = pending { rows.append(Option("取消等待 \(size)", .cancelWaiting)) }
      if let live, let store = try? live.screen.overrideStore(), store.hasBackup {
        rows.append(Option("还原添加前的配置…", .restore))
      }
      return rows + [.divider, Option("关于 HiDPI", .about, detail: "v\(hidpiVersion)", tip: hidpiRelease),
                     Option("退出 HiDPI", .quit)]
    }
    guard let d = display else { return [] }
    let stale = [Option("显示状态已变化，请重新检测", .refresh)]
    let saved = d.saved
    if picker == .profile {
      guard d.identity.isMainExternal, DisplayCatalog.read(d.identity.id) == d.current else { return stale }
      guard let active = ColorProfileCatalog.current(displayID: d.identity.id) else {
        return [Option("无法读取颜色，重新检测", .refresh)]
      }
      guard active == d.profile else { return [Option("颜色已变化，重新检测", .refresh)] }
      let rows = active.choices(screenName: d.name, available: ColorProfileCatalog.available)
      return rows.map { row in
        let match = saved?.color == (row.path.map(StartupColor.file) ?? .system)
        return Option(row.name, .profile(row.path), checked: row.checked, isDefault: match,
                      tip: row.path ?? "恢复显示器的默认颜色")
      } + [.divider, Option("选取其他描述文件…", .chooseProfile)]
    }
    guard d.current.isStandardScale else {
      return [Option("非标准缩放，请先在系统设置中切换到 1× 或 2×", nil),
              Option("重新检测显示器", .refresh)]
    }
    guard let c = d.freshCatalog() else { return stale }
    if picker == .rate {
      return AirProfile.ratesForMenu(c.choices(d.current.size, hiDPI: d.current.hiDPI)).map {
        let match = saved?.size == $0.size && saved?.hiDPI == $0.hiDPI && saved?.milliHz == $0.milliHz
        return Option($0.rateText, .select($0), checked: $0.sameRendering(as: d.current), isDefault: match)
      }
    }
    let canAdd = (try? d.identity.overrideStore()) != nil
    var rows = AirProfile.commonSizes.map { size in
      guard let mode = c.quickMode(size) else {
        return Option(size.description, canAdd ? .add(size) : nil, isDefault: size == saved?.size,
                      detail: canAdd ? "补建 HiDPI…" : "不可用",
                      tip: canAdd ? "系统未提供此尺寸，补建 HiDPI 可能需要管理员授权。" : "系统未提供此尺寸。")
      }
      let kind = c.availability(of: mode)
      let current = size == d.current.size
      // This picker changes desktop size. Reselecting the checked 1× row must
      // not implicitly enable 2×. The adjacent label describes availability.
      let target = current ? d.current : mode
      let hint: String
      if current && !d.current.hiDPI {
        hint = mode.hiDPI || canAdd ? "当前为 1×。请使用“启用 HiDPI”开关。" : "当前为 1×，此尺寸不支持 HiDPI。"
      } else {
        hint = mode.hiDPI ? kind.detail : "此尺寸仅可预览普通 1× 模式。"
      }
      return Option(size.description, .select(target), checked: current, isDefault: size == saved?.size,
                    detail: kind.rawValue, tip: "\(hint)\n渲染 \(mode.pixels) · \(mode.rateText)")
    }
    // Other main displays can still preview existing non-preset 2× modes.
    if canAdd || c.modes.contains(where: { $0.hiDPI && !AirProfile.commonSizes.contains($0.size) }) {
      rows += [.divider, Option("自定义 HiDPI…", .custom, tip: canAdd ? nil : "仅使用系统已有的 HiDPI 档位")]
    }
    return rows
  }

  func inspect() {
    if let d = display {
      print(d.name, d.current.title)
      if let saved = d.saved { print("默认设置", saved.summary) }
      for o in choices(.resolution) where o.detail != nil {
        print(o.checked ? "✓" : " ", o.title, o.detail ?? "")
      }
      for o in choices(.rate) { print(o.checked ? "✓" : " ", o.title) }
      for o in choices(.profile) where !o.title.isEmpty {
        print(o.checked ? "✓" : " ", o.title)
      }
      print("HiDPI", d.current.hiDPI, "刷新率", d.current.rateText, "颜色描述文件", d.profileName)
    } else { print("请连接外屏并设为主屏") }
    let state: String
    switch headlessStatus() {
    case .disabled: state = "false"
    case .enabled: state = "true"
    case .updateAvailable: state = "true 助手待更新"
    case .incomplete: state = "false 注册不完整"
    }
    print("常亮", awake, "开机自启", login, "无头模式", state)
  }
}
