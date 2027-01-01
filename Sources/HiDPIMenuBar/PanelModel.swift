import AppKit
import HiDPICore

enum PanelAction {
  case select(AirMode), add(DesktopSize), custom, profile(String?), chooseProfile
  case editDefaults, draft(StartupEditor.Change), chooseDraftFile, endEditing, saveDefaults(StartupDefaults)
  case startupInfo, awake(Bool), login(Bool), headless(Bool), density(Bool), restore
  case retryWaiting, cancelWaiting, about, quit, refresh

  var menuSymbol: String? {
    switch self {
    case .editDefaults: return "slider.horizontal.3"
    case .headless: return "rectangle.on.rectangle"
    case .refresh, .retryWaiting: return "arrow.clockwise"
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
  let subtitle: String?

  init(_ title: String, _ action: PanelAction?, checked: Bool = false, isDefault: Bool = false,
       detail: String? = nil, tip: String? = nil, subtitle: String? = nil) {
    self.title = title + (isDefault ? Self.defaultMark : "")
    self.isDefault = isDefault
    self.action = action
    self.checked = checked
    self.detail = detail
    self.tip = tip
    self.subtitle = subtitle
  }
  static let divider = Option("", nil)
}

extension MirrorStatus {
  private var registrationSummary: String {
    wallpaper == .unsupported ? "镜像已注册 · 当前系统仅支持镜像" : "镜像已注册 · 登录壁纸 · \(wallpaper.summary)"
  }

  /// 开关反映镜像注册结果。副标题单独说明登录壁纸任务，检查失败时仍可关闭镜像。
  var menuOptions: [Option] {
    switch kind {
    case .disabled:
      return [Option("无头模式", .headless(true),
                     tip: "登录前自动镜像到 H27T22C。macOS 14 及以上还会在换壁纸后检查登录窗口的读取权限。需要管理员授权。", subtitle: "登录前镜像到外接屏幕")]
    case .foreignAccount:
      return [Option("无头模式由其他账户启用", nil, subtitle: "请从原启用账户管理")]
    case .accountUnavailable:
      return [Option("无头模式暂时无法核对账户", nil, subtitle: "请稍后重新打开更多选项")]
    case .conflict:
      return [Option("无头模式注册项存在冲突", nil, subtitle: "已保留原文件，请核对注册项")]
    case .incomplete:
      return [
        Option("无头模式注册不完整", nil),
        Option("修复无头模式…", .headless(true), tip: "检查并补回助手或缺失的注册项。需要管理员授权。"),
        Option("移除登录前注册项…", .headless(false), tip: "需要管理员授权。保留未通过校验的文件。")
      ]
    case .enabled, .updateAvailable:
      var rows = [
        Option("无头模式", .headless(false), checked: true,
               tip: "\(registrationSummary)\n关闭登录前镜像和壁纸检查，仅撤销助手添加的壁纸权限。需要管理员授权。",
               subtitle: "登录壁纸 · \(wallpaper.summary)")
      ]
      if kind == .updateAvailable {
        rows.append(Option("更新无头模式…", .headless(true),
                           tip: "更新镜像助手。macOS 14 及以上将自动检查当前账户的登录壁纸权限。需要管理员授权。"))
      } else if [.notLoaded, .failed, .unknown].contains(wallpaper) {
        rows.append(Option(wallpaper == .notLoaded ? "重新加载壁纸任务…" : "重试壁纸检查…",
                           .headless(true), tip: "重新启动当前账户的登录壁纸检查。需要管理员授权。"))
      }
      return rows
    }
  }

  var inspection: String {
    switch kind {
    case .disabled: return "false"
    case .enabled: return "true \(registrationSummary)"
    case .updateAvailable: return "true 助手待更新 · \(registrationSummary)"
    case .incomplete: return "false 注册不完整"
    case .foreignAccount: return "其他账户已启用"
    case .accountUnavailable: return "暂时无法核对账户"
    case .conflict: return "注册项冲突"
    }
  }
}

/// 打开页面时只读一次屏幕档位，镜像查询完成后复用前后两组操作。
struct MoreSections {
  let before: [Option]
  let after: [Option]
  func options(status: MirrorStatus?) -> [Option] {
    let mirror = status?.menuOptions ?? [Option("无头模式", nil, subtitle: "正在读取状态…")]
    return before + mirror + after
  }
}

/// 面板只保存当前屏幕快照。模式表和颜色列表由菜单或编辑页按需持有。
@MainActor struct PanelModel {
  struct Screen {
    let name: String
    let identity: DisplayIdentity
    let current: AirMode
    let profile: DisplayColor?

    /// 换档前必须能精确定位原档位。颜色操作单独核对当前模式。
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
  var pendingNeedsRetry = false
  // 诊断与离线测试同步读取固定快照。交互页面使用 liveStatus，避免在主线程等待系统服务。
  var headlessStatus: @MainActor () -> MirrorStatus = { .disabled }
  var liveStatus: (@Sendable () -> MirrorStatus)?

  func moreOptions(status: MirrorStatus?) -> [Option] { moreSections().options(status: status) }

  func moreSections() -> MoreSections {
    var rows: [Option] = []
    let live = display?.freshCatalog()
    if let d = display, d.identity.supportsStartup {
      if live != nil { rows.append(Option("默认设置", .editDefaults, tip: d.saved?.summary)) }
      if let startupNote { rows.append(Option("启动时未完全应用，查看原因…", .startupInfo, tip: startupNote)) }
    }
    if !rows.isEmpty { rows.append(.divider) }
    let before = rows
    rows = [.divider]
    rows.append(Option("重新检测显示器", .refresh))
    if let d = display, d.current.size != AirProfile.recommended || !d.current.hiDPI,
       let home = live?.choices(AirProfile.recommended).first {
      rows.append(Option("切回 1920×1080 HiDPI", .select(home)))
    }
    if let size = pending {
      if pendingNeedsRetry {
        rows.append(Option("重试预览 \(size)…", .retryWaiting, tip: "上次预览未完成。重新核对外屏和该档位后再试。"))
      }
      rows.append(Option("取消等待 \(size)", .cancelWaiting, tip: "停止等待预览，保留已添加的分辨率。"))
    }
    if let live, let store = try? live.screen.overrideStore(), store.hasBackup {
      rows.append(Option("还原添加前的配置…", .restore))
    }
    rows += [.divider, Option("关于 HiDPI", .about, detail: "v\(hidpiVersion)", tip: hidpiRelease),
             Option("退出 HiDPI", .quit)]
    return MoreSections(before: before, after: rows)
  }

  func choices(_ picker: Picker) -> [Option] {
    if picker == .more { return moreOptions(status: headlessStatus()) }
    guard let d = display else { return [] }
    let stale = [Option("显示状态已变化，请重新检测", .refresh)]
    let saved = d.saved
    if picker == .profile {
      guard d.identity.isMainExternal, DisplayCatalog.read(d.identity.id) == d.current else { return stale }
      guard let active = ColorProfileCatalog.current(displayID: d.identity.id) else {
        return [Option("无法读取颜色，重新检测", .refresh)]
      }
      guard active == d.profile else { return [Option("颜色已变化，重新检测", .refresh)] }
      return Self.profileOptions(active, name: d.name, saved: saved?.color)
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
      // 这里选择桌面尺寸，右侧说明可用档位。重选当前 1× 行时保持原密度。
      let target = current ? d.current : mode
      let hint: String
      if current && !d.current.hiDPI {
        let actual = "当前 1× 渲染 \(target.pixels) · \(target.rateText)"
        if mode.hiDPI {
          hint = actual + "\n可用 HiDPI 渲染 \(mode.pixels) · \(mode.rateText)\n请使用“启用 HiDPI”开关切换。"
        } else {
          hint = actual + (canAdd ? "\n可使用“启用 HiDPI”开关补建。" : "\n此尺寸不支持 HiDPI。")
        }
      } else {
        let description = mode.hiDPI ? kind.detail : "此尺寸仅可预览普通 1× 模式。"
        hint = "\(description)\n渲染 \(target.pixels) · \(target.rateText)"
      }
      return Option(size.description, .select(target), checked: current, isDefault: size == saved?.size,
                    detail: kind.rawValue, tip: hint)
    }
    // 其他主屏也能通过自定义入口预览已有的非常用 2× 档位。
    if canAdd || c.modes.contains(where: { $0.hiDPI && !AirProfile.commonSizes.contains($0.size) }) {
      rows += [.divider, Option("自定义 HiDPI…", .custom, tip: canAdd ? nil : "仅使用系统已有的 HiDPI 档位")]
    }
    return rows
  }

  static func profileOptions(_ active: DisplayColor, name: String, saved: StartupColor?) -> [Option] {
    active.choices(screenName: name, available: ColorProfileCatalog.available).map { row in
      let match = saved == (row.path.map(StartupColor.file) ?? .system)
      if row.path == nil, active.update(to: nil) == .missingFactory {
        return Option("系统默认暂不可用，重新检测", .refresh, isDefault: match,
                      tip: "当前档位的系统默认颜色尚未就绪。重新检测会保留当前颜色。")
      }
      return Option(row.name, .profile(row.path), checked: row.checked, isDefault: match,
                    tip: row.path ?? "恢复显示器的默认颜色")
    } + [.divider, Option("选取其他描述文件…", .chooseProfile)]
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
    print("常亮", awake, "开机自启", login, "无头模式", headlessStatus().inspection)
  }
}
