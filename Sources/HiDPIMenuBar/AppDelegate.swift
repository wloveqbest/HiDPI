import AppKit
import HDShim
import HiDPICore

private let sleepKey = "preventDisplaySleep"
private let appName = "HiDPI"

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
  private var status: NSStatusItem!
  private var panel: NSPopover?
  private weak var displayPanel: DisplayPanel?
  private var busy = false { didSet { updateStatus() } }
  private var busyTitle: String? { didSet { updateStatus() } }
  private var refreshWork: DispatchWorkItem?
  private let startup = StartupSession()
  private var startupNote: (serial: UInt32, text: String)?

  func applicationDidFinishLaunching(_ notification: Notification) {
    status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    updateStatus()
    status.button?.target = self
    status.button?.action = #selector(togglePanel)
    restoreAwakePreference()
    NotificationCenter.default.addObserver(self, selector: #selector(displayChanged(_:)),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayChanged(_:)),
      name: NSWorkspace.didWakeNotification, object: nil)
    if CommandLine.arguments.dropFirst().first == "--preserve-current" {
      // 原位升级沿用当前画面，避免再次应用登录时的设置。
      startup.finish()
      if CommandLine.arguments.contains("--remember-current") { seedStartup() }
    } else {
      scheduleDetection()
    }
    do { try LaunchAtLogin.reconcile() }
    catch { message("开机自启未设置", error.localizedDescription) }
  }

  func applicationWillTerminate(_ notification: Notification) {
    refreshWork?.cancel()
    _ = hd_prevent_sleep(0)
  }

  private func restoreAwakePreference() {
    // 面板显示实际常亮状态。系统暂时拒绝请求时保留偏好，唤醒后再试。
    if UserDefaults.standard.bool(forKey: sleepKey), hd_sleep_prevented() == 0 {
      _ = hd_prevent_sleep(1)
    }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    showPanel()
    return true
  }

  @objc private func displayChanged(_ note: Notification) {
    if note.name == NSWorkspace.didWakeNotification { restoreAwakePreference() }
    startup.resetRetries()
    if startupNote != nil { updateStatus() }
    if let panel, panel.isShown { panel.close() }
    scheduleDetection()
  }

  private var canDetect: Bool {
    startup.canDetect(panelOpen: panel != nil,
                      busy: busy || NSApp.modalWindow != nil)
  }

  private func scheduleDetection() {
    refreshWork?.cancel()
    refreshWork = nil
    guard canDetect else { return }
    let work = DispatchWorkItem { [weak self] in self?.displayReady() }
    refreshWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
  }

  // 连续操作和后续预览共用忙碌状态，全部结束后再处理期间收到的屏幕变化。
  private func runDisplayTask(_ operation: @escaping @MainActor () async -> Void) {
    guard !busy else { return }
    busy = true
    Task { @MainActor in
      defer {
        busyTitle = nil
        busy = false
        scheduleDetection()
      }
      await operation()
    }
  }

  private var pending: PendingActivation? {
    get { startup.pending }
    set { startup.pending = newValue }
  }

  // 首次识别外屏时应用一次默认设置。此后唤醒或重连只检查尚在等待的预览。
  private func displayReady() {
    refreshWork = nil
    guard canDetect else { return }
    let screen = DisplayIdentity(CGMainDisplayID())
    guard screen.id != 0, screen.isTarget, screen.rotation == 0, CGDisplayIsBuiltin(screen.id) == 0 else {
      if startup.retryWhileAwaitingTarget() { scheduleDetection() }
      return
    }
    // 系统可能先报告主屏，稍后才列出 2× 档位。启动阶段共用一次检测，
    // 启动结束后，只有仍在等待这块外屏的预览才需要继续检查。
    defer {
      if startup.retryAfterMiss(serial: screen.serial), !busy {
        scheduleDetection()
      }
    }
    // 镜像关系或当前档位尚未就绪时，暂不切换。
    guard screen.supportsStartup, let catalog = DisplayCatalog(screen), catalog.listsCurrentRendering else {
      if !startup.isFinished {
        if startup.unavailable() == .retry { scheduleDetection() }
        else { startupNote = (screen.serial, "登录时无法读取显示模式，已保留当前画面。"); updateStatus() }
      }
      return
    }
    _ = continueStartup(catalog, manual: false)
  }

  private func continueStartup(_ catalog: DisplayCatalog, manual: Bool) -> Bool {
    let screen = catalog.screen
    do {
      let step = try startup.plan(serial: screen.serial, modes: catalog.modes, current: catalog.current,
                                  manual: manual, preferences: screen.startupStore.load)
      switch step {
      case .idle: return false
      case .retry: scheduleDetection()
      case .matched:
        if manual { message("已启用等待的档位", catalog.current.title) }
      case .restore(let target, let color, let unavailable):
        if unavailable {
          startupNote = (screen.serial, "默认模式不可用，已保留当前分辨率和刷新率。可在“…” → “默认设置”中更改。")
        }
        if !target.sameRendering(as: catalog.current) {
          try catalog.switchTo(target, keepForSession: true, expecting: catalog.current)
        }
        runDisplayTask { [self] in
          await restoreLoginColor(screen, mode: target, color: color)
        }
      case .preview(let target, let restoreColor):
        runDisplayTask { [self] in
          let outcome = await runPreview(catalog, target)
          guard restoreColor else { return }
          switch outcome {
          case .kept:
            await restoreLoginColor(screen, mode: target)
          case .restored:
            startupNote = (screen.serial, "已恢复预览前的显示模式，未应用默认颜色。")
          case .failed:
            startupNote = (screen.serial, "无法确认预览结果，未应用默认颜色。请核对当前显示设置。")
          }
        }
      }
    } catch {
      startup.finish()
      startupNote = (screen.serial, error.localizedDescription)
      updateStatus()
    }
    return true
  }

  private func restoreLoginColor(_ screen: DisplayIdentity, mode: AirMode, color: StartupColor? = nil) async {
    do {
      let desired = try color ?? screen.startupStore.load().color
      try await DisplayHelper.verifyMode(screen, expected: mode)
      try await ColorApplication.apply(desired, screen: screen, expected: mode)
    } catch {
      startupNote = (screen.serial, "默认设置未完全生效。\(error.localizedDescription)")
    }
  }

  // 从 1.6 升级时，只记录当前已启用的 1080p HiDPI。已有偏好始终保留。
  private func seedStartup() {
    guard let (_, screen) = external(), screen.supportsStartup, !screen.startupStore.hasSaved,
          let catalog = DisplayCatalog(screen), catalog.current.size == AirProfile.recommended,
          catalog.current.hiDPI, catalog.contains(catalog.current),
          let color = ColorProfileCatalog.current(displayID: screen.id) else { return }
    do { try screen.startupStore.save(StartupDefaults(current: catalog.current, profile: color)) }
    catch { message("无法初始化默认设置", error.localizedDescription) }
  }

  private func saveDefaults(_ display: PanelModel.Screen, draft: StartupDefaults, source: DisplayPanel) {
    let screen = display.identity
    guard source.editor?.draft == draft else { return }
    let store = screen.startupStore
    source.setSaving(true)
    startup.finish()
    runDisplayTask { [self] in
      var confirmedMode = false
      do {
        if case .file(let path) = draft.color, !(await ColorProfileCatalog.verifiedAsync(path)) {
          throw DisplayFailure("颜色描述文件不可用，请重新选择。")
        }
        // 校验文件期间外屏可能重连，在预览或写入前重新取得当前档位。
        guard screen.supportsStartup, let fresh = display.freshCatalog(),
              let target = draft.target(in: fresh.modes, current: fresh.current) else {
          throw DisplayFailure("外屏或支持的档位已变化，请重新选择。")
        }
        let needsPreview = !target.sameRendering(as: fresh.current)
        if needsPreview {
          // 切换档位可能改变系统默认颜色，须在原档位核对编辑期间的外部更改。
          if draft.color != .unchanged {
            guard let original = display.profile,
                  ColorProfileCatalog.current(displayID: screen.id) == original else {
              throw DisplayFailure("原来的颜色已变化或无法读取，请重新检测显示器。")
            }
          }
          panel?.close()
          guard try await previewDecision(fresh, target: target, savingDefaults: true) else { return }
          confirmedMode = true
        } else {
          try await DisplayHelper.verifyMode(screen, expected: target)
        }
        try await ColorApplication.apply(draft.color, screen: screen, expected: target,
                             manualSelection: display, afterPreview: needsPreview)
        guard screen.supportsStartup, let live = DisplayCatalog.read(screen.id),
              live.sameRendering(as: target) else {
          throw DisplayFailure("外屏状态已变化，无法保存。")
        }
        try store.save(draft)
        if startupNote?.serial == screen.serial { startupNote = nil }
        if displayPanel === source, panel?.isShown == true {
          var updated = snapshot()
          updated.liveStatus = source.model.liveStatus
          if updated.display?.identity == screen { source.finishEditing(updated: updated) }
          else { panel?.close() }
        }
      } catch {
        // 只在原编辑页和显示状态仍有效时保留草稿，避免沿用过期的模式或颜色。
        if !confirmedMode, displayPanel === source, panel?.isShown == true,
           source.editor?.draft == draft, screen.supportsStartup,
           let fresh = display.freshCatalog(),
           draft.target(in: fresh.modes, current: fresh.current) != nil,
           draft.color == .unchanged || ColorProfileCatalog.current(displayID: screen.id) == display.profile {
          source.showSaveError(error.localizedDescription)
          return
        }
        let note = confirmedMode ? "已确认的模式可能保留至注销，请核对画面和颜色。"
                                 : "请重新打开面板，核对当前显示设置。"
        message("无法保存默认设置", "\(error.localizedDescription)\n原默认值未变。\(note)")
      }
    }
  }

  private func external() -> (String, DisplayIdentity)? {
    let main = DisplayIdentity(CGMainDisplayID())
    guard main.isMainExternal,
          let display = DisplayCatalog.attachedDisplays().first(where: { $0.id == main.id }) else { return nil }
    return (display.name, main)
  }

  // MARK: 主屏面板

  private func startupMessage(for screen: DisplayIdentity) -> String? {
    guard let startupNote, startupNote.serial == screen.serial, screen.supportsStartup else { return nil }
    return startupNote.text
  }

  private func updateStatus() {
    guard let button = status?.button else { return }
    let symbol = busy ? "hourglass" : "display"
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: appName)
    if busy { button.toolTip = busyTitle ?? "正在处理显示设置…" }
    else if startupNote != nil { button.toolTip = startupMessage(for: DisplayIdentity(CGMainDisplayID())) ?? hidpiRelease }
    else { button.toolTip = hidpiRelease }
  }

  func snapshot() -> PanelModel {
    var screen: PanelModel.Screen?
    if let (name, identity) = external(),
       let current = DisplayCatalog.read(identity.id) {
      screen = PanelModel.Screen(name: name, identity: identity, current: current,
        profile: ColorProfileCatalog.current(displayID: identity.id))
    }
    return PanelModel(display: screen,
               awake: status == nil ? UserDefaults.standard.bool(forKey: sleepKey) : hd_sleep_prevented() == 1,
               login: LaunchAtLogin.isEnabled(), pending: pending?.size,
               startupNote: screen.flatMap { startupMessage(for: $0.identity) },
               pendingNeedsRetry: pending?.needsRetry == true,
               headlessStatus: HeadlessMode.status)
  }

  @objc private func togglePanel() {
    if let panel, panel.isShown { panel.close() } else { showPanel() }
  }

  func popoverDidClose(_ note: Notification) {
    guard let old = note.object as? NSPopover, old === panel else { return }
    displayPanel = nil
    old.contentViewController = nil
    panel = nil
    scheduleDetection()
  }

  private func showPanel() {
    guard !busy, let anchor = status?.button else { return }
    if panel?.isShown == true { return }
    refreshWork?.cancel()
    refreshWork = nil
    let panel = NSPopover()
    panel.behavior = .transient
    panel.animates = false
    panel.delegate = self
    self.panel = panel
    var model = snapshot()
    model.liveStatus = { HeadlessMode.status() }
    let content = DisplayPanel(model: model) { [weak self, weak panel] action in
      guard let self, let panel, self.panel === panel, panel.isShown,
            let view = self.displayPanel else { return }
      self.handle(action, snapshot: view.model)
    }
    displayPanel = content
    let controller = NSViewController()
    // 低分辨率桌面容不下整个面板时，仍可滚动至底部操作。
    let available = max(120, (anchor.window?.screen?.visibleFrame.height ?? 700) - 48)
    if available < content.frame.height {
      let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: content.frame.width, height: available))
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.scrollerStyle = .overlay
      scroll.documentView = content
      scroll.contentView.scroll(to: .zero)
      controller.view = scroll
    } else {
      controller.view = content
    }
    panel.contentViewController = controller
    panel.contentSize = controller.view.frame.size
    panel.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    panel.contentViewController?.view.window?.makeKey()
  }

  private func handle(_ action: PanelAction, snapshot: PanelModel) {
    guard !busy else { return }
    switch action {
    case .endEditing: return
    case .chooseDraftFile:
      guard let panel, let view = displayPanel, let editing = view.editor,
            let screen = snapshot.display?.identity, screen.supportsStartup else { return }
      // 选取文件时把键盘焦点交给系统窗口，保留当前草稿。
      let behavior = panel.behavior
      panel.behavior = .applicationDefined
      defer {
        if self.panel === panel {
          panel.behavior = behavior
          panel.contentViewController?.view.window?.makeKey()
        }
        // 选取期间显示器变化可能已关闭面板。
        scheduleDetection()
      }
      if let path = chooseColorFile(for: screen, prompt: "选取"),
         self.panel === panel, view.editor === editing, screen.supportsStartup {
        view.validateFile(path)
      }
      return
    case .saveDefaults(let draft):
      guard let view = displayPanel, let display = snapshot.display, display.identity.supportsStartup else {
        message("显示状态已变化", "默认设置未更改，请重新打开面板。")
        return
      }
      saveDefaults(display, draft: draft, source: view)
      return
    case .editDefaults, .draft: return
    case .awake(let enabled):
      if hd_prevent_sleep(enabled ? 1 : 0) == 0 {
        UserDefaults.standard.set(enabled, forKey: sleepKey)
      } else { message("无法修改常亮设置", "请检查系统电源设置。") }
      return
    case .login(let enabled):
      do { try LaunchAtLogin.setEnabled(enabled) }
      catch { message("无法修改开机自启", error.localizedDescription) }
      return
    case .select(let target) where snapshot.display?.current.sameRendering(as: target) == true:
      startup.finish()
      return
    default: break
    }
    panel?.close()
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.busy else { return }
      // 关闭面板后先处理本次操作。辅助进程运行期间，由 busy 暂停启动检测。
      self.refreshWork?.cancel()
      defer { self.scheduleDetection() }
      switch action {
      case .quit: NSApp.terminate(nil); return
      case .about:
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: appName, .applicationVersion: "v\(hidpiVersion)"])
        return
      case .refresh: self.showPanel(); return
      case .headless(let enabled):
        self.runDisplayTask {
          self.busyTitle = enabled ? "正在配置无头模式…" : "正在关闭无头模式…"
          do {
            if try await HeadlessMode.setEnabled(enabled) == .removedJobOnly {
              self.message("已移除登录前注册项", "原助手文件未通过校验，已保留在 /Library/PrivilegedHelperTools/pro.local.hidpi.air.mirror。请核对文件后再启用。")
            }
          }
          catch is CancellationError { return }
          catch { self.message("无法更改无头模式", error.localizedDescription) }
        }
        return
      case .startupInfo:
        if let screen = snapshot.display?.identity, let text = self.startupMessage(for: screen) {
          self.message("默认设置", text)
        }
        return
      case .retryWaiting:
        if let display = snapshot.display, display.identity.supportsStartup,
           let live = display.freshCatalog(), self.continueStartup(live, manual: true) { return }
        self.message("暂时无法预览", "请确认原外屏已连接、设为主屏，且系统已列出等待的 HiDPI 档位。已保留等待记录。")
        return
      case .cancelWaiting: self.pending = nil; return
      default: break
      }
      guard let d = snapshot.display else { return }
      switch action {
      case .profile(let path): self.profile(d, path: path); return
      case .chooseProfile: self.chooseProfile(d); return
      default: break
      }
      guard let fresh = d.freshCatalog() else {
        self.message("显示状态已变化", "请重新打开菜单栏面板。")
        return
      }
      switch action {
      case .select(let target):
        guard fresh.contains(target) else {
          self.message("该档位已不可用", "请重新选择分辨率或刷新率。")
          return
        }
        self.preview(fresh, target)
      case .custom: self.customSize(fresh)
      case .add(let size): self.enableHiDPI(fresh, size: size)
      case .density(true): self.enableHiDPI(fresh, size: fresh.current.size)
      case .density(false):
        if let normal = fresh.choices(fresh.current.size, hiDPI: false).first {
          self.preview(fresh, normal)
        } else {
          let sizes = Set(fresh.modes.filter { !$0.hiDPI }.map(\.size))
          let example = AirProfile.commonSizes.first(where: sizes.contains) ?? sizes.sorted().first
          self.message("此分辨率仅支持 HiDPI", example.map {
            "系统提供 \($0) 的普通模式。请先切换到支持 1× 的分辨率。"
          } ?? "当前显示器没有可用的普通 1× 档位。")
        }
      case .restore: self.restore(fresh)
      default: break
      }
    }
  }

  // MARK: 添加和还原显示档位
  private func customSize(_ catalog: DisplayCatalog) {
    guard let size = CustomResolutionPrompt(catalog).run() else { return }
    guard catalog.screen.isMainExternal, let fresh = DisplayCatalog(catalog.screen),
          fresh.current == catalog.current, fresh.contains(fresh.current) else {
      message("显示状态已变化", "请重新选择分辨率。")
      return
    }
    enableHiDPI(fresh, size: size)
  }

  private func enableHiDPI(_ catalog: DisplayCatalog, size: DesktopSize) {
    guard !busy else { return }
    switch AirProfile.hiDPIAction(in: catalog.modes, size: size, current: catalog.current) {
    case .available(let mode):
      if mode.sameRendering(as: catalog.current) { message("HiDPI 已启用", mode.title) }
      else { preview(catalog, mode) }
    case .request(let requested):
      guard catalog.screen.supportsStartup else {
        message("此尺寸没有 HiDPI 档位", "请改选系统已提供的 HiDPI 尺寸。补建档位仅支持横向 H27T22C 主屏。")
        return
      }
      runDisplayTask { [self] in await requestMode(catalog, size: requested) }
    case .unsupported:
      if catalog.screen.supportsStartup {
        message("分辨率超出范围", "H27T22C 支持添加的宽度为 640–2560，高度为 360–1440。")
      } else {
        message("此尺寸没有 HiDPI 档位", "请选择系统已提供的 HiDPI 尺寸。")
      }
    }
  }

  private func requestMode(_ catalog: DisplayCatalog, size: DesktopSize) async {
    do {
      let store = try catalog.screen.overrideStore()
      let plan = try store.plan(sizes: [(size.width, size.height)])
      let request = ActivationRequest(catalog, size: size)
      var blocker: String?
      do { try await ActivationFlow.preflight(request) }
      catch { blocker = error.localizedDescription }

      let dialog = NSAlert()
      dialog.messageText = "为 H27T22C 启用 HiDPI 吗？"
      let change = plan.added.isEmpty ? "此分辨率已添加，无需重复写入。"
        : "管理员授权后将备份并更新同型号显示器的配置。"
      var note = blocker.map { "无法立即激活。\($0)" } ??
        "请先保存工作。立即激活会短暂断开唯一可见的外屏，可能黑屏或休眠。若画面未恢复，请重新插拔视频线。"
      if blocker == nil && !plan.added.isEmpty {
        note += "\n立即激活失败时会尝试撤销本次新增，可能需要再次授权。"
      }
      dialog.informativeText = """
        桌面 \(size)  ·  渲染 \(size.doubled)
        \(change)

        \(note)

        新档位可用后预览 \(DisplayTiming.confirmationSeconds) 秒。选择稍后重连或取消预览，都会保留已添加的档位。
        """
      dialog.addButton(withTitle: "取消")
      if blocker == nil { dialog.addButton(withTitle: "立即激活（实验）") }
      dialog.addButton(withTitle: plan.added.isEmpty ? "等待手动重连" : "仅添加，稍后重连")
      let choice = dialog.present(on: catalog.screen)
      guard choice == .alertSecondButtonReturn || choice == .alertThirdButtonReturn else { return }
      guard let live = DisplayCatalog(catalog.screen), live.current == catalog.current,
            live.contains(live.current), live.choices(size).isEmpty else {
        throw DisplayFailure("显示状态已变化，请重新打开菜单。")
      }
      _ = try catalog.screen.overrideStore()
      if blocker != nil || choice == .alertThirdButtonReturn {
        let next = PendingActivation(size: size, serial: catalog.screen.serial)
        if let old = pending, old.size != size || old.serial != next.serial {
          guard confirm("替换正在等待的预览？",
                        "将用 \(size) 替换 \(old.size) 的等待记录。已添加的显示档位会保留。", "替换等待") else { return }
          guard let latest = DisplayCatalog(catalog.screen), catalog.screen.supportsStartup,
                latest.current == catalog.current, latest.choices(size).isEmpty else {
            throw DisplayFailure("显示状态已变化，请重新打开菜单。")
          }
        }
        try store.install(plan)
        startup.finish()
        pending = next
        let openApp = LaunchAtLogin.isEnabled() ? "" : "“开机自启”已关闭，重启后请手动打开 HiDPI。"
        message("正在等待 \(size) HiDPI", "请重新连接外屏或重启 Mac。\(openApp)HiDPI 运行时，检测到这块外屏的 2× 档位后会自动预览。可在“…”中取消等待。")
        return
      }

      try request.checkEligibility(requireInstalled: false)
      let changeSet = ActivationFlow.Change(store: store, receipt: try store.installWithRollback(plan))
      // 立即激活只暂停同一外屏、同一尺寸的等待项，保留其他等待记录。
      if let old = pending, old.matches(serial: catalog.screen.serial), old.size == size { pending = old.paused() }
      startup.finish()
      busyTitle = "正在激活 \(size) HiDPI…"
      do {
        let (fresh, target) = try await ActivationFlow.activate(request)
        busyTitle = nil
        await runPreview(fresh, target, change: changeSet)
      } catch {
        busyTitle = "正在核对并恢复配置…"
        let note = changeSet.undoNote()
        message("未能激活 \(size) HiDPI", "\(error.localizedDescription)\n\n\(note)")
      }
    } catch { message("无法添加 HiDPI", error.localizedDescription) }
  }

  private func restore(_ catalog: DisplayCatalog) {
    busy = true
    defer { busy = false }
    do {
      let store = try catalog.screen.overrideStore()
      guard confirm("还原首次添加前的配置？",
                    "请先切回原有档位，确认默认设置不依赖新增档位。还原将移除本应用为所有 H27T22C 添加的档位，重连后生效。", "还原配置") else { return }
      guard let fresh = DisplayCatalog(catalog.screen), fresh.current == catalog.current,
            fresh.contains(fresh.current) else {
        throw DisplayFailure("显示状态已变化，已停止还原。请重新检测显示器。")
      }
      _ = try catalog.screen.overrideStore()
      try store.restore()
      // 重连前系统仍可能列出刚移除的档位，停止继续等待或应用它们。
      startup.finish()
      pending = nil
      message("原配置已还原", "保存工作后，手动重连显示器或重启 Mac 即可生效。")
    } catch { message("还原未完成", error.localizedDescription) }
  }

  private func chooseProfile(_ display: PanelModel.Screen) {
    guard display.identity.isMainExternal else { message("显示器已变化", "请重新打开面板。"); return }
    guard let path = chooseColorFile(for: display.identity, prompt: "应用") else { return }
    profile(display, path: path)
  }

  private func profile(_ display: PanelModel.Screen, path: String?) {
    startup.finish()
    runDisplayTask { [self] in
      busyTitle = "正在核对显示器颜色…"
      do {
        try await ColorApplication.apply(path.map(StartupColor.file) ?? .system, screen: display.identity,
                             expected: display.current, manualSelection: display)
      }
      catch { message("无法更改颜色描述文件", error.localizedDescription) }
    }
  }

  // MARK: 显示模式预览
  private func previewDecision(_ catalog: DisplayCatalog, target: AirMode,
                               savingDefaults: Bool = false) async throws -> Bool {
    let item = catalog.screen.supportsStartup ? startup.store.begin(target, serial: catalog.screen.serial) : nil
    let request = PreviewRequest(catalog, target: target, forStartup: savingDefaults,
                                 loginEnabled: savingDefaults ? LaunchAtLogin.isEnabled() : nil)
    do {
      let kept = try await DisplayHelper.preview(request)
      startup.store.finish(item)
      return kept
    } catch let error as DisplayHelper.PreviewNotStarted {
      guard item != nil else { throw error }
      throw DisplayFailure("\(error.localizedDescription)\n已保留等待记录，可从“…”中手动重试预览。")
    } catch let error as DisplayHelper.UnverifiedPreview {
      if error.diagnostic == nil { startup.store.finish(item) }
      throw error
    }
  }

  private func preview(_ catalog: DisplayCatalog, _ mode: AirMode) {
    guard !busy, !catalog.current.sameRendering(as: mode) else { return }
    if let panel, panel.isShown { panel.close() }
    startup.finish()
    runDisplayTask { [self] in await runPreview(catalog, mode) }
  }

  private enum PreviewOutcome { case kept, restored, failed }

  @discardableResult private func runPreview(_ catalog: DisplayCatalog, _ mode: AirMode,
                          change: ActivationFlow.Change? = nil) async -> PreviewOutcome {
    do {
      let kept = try await previewDecision(catalog, target: mode)
      return kept ? .kept : .restored
    } catch let error as DisplayHelper.UnverifiedPreview {
      // 无法验证最终画面时，新档位可能仍在使用，不能撤销它。
      let note = change?.receipt == nil ? "" : "\n已保留本次添加的显示模式。"
      message("请核对当前画面", error.localizedDescription + note)
    } catch {
      let note = change.map { "\n\n" + $0.undoNote() } ?? ""
      message("未能确认显示效果", error.localizedDescription + note)
    }
    return .failed
  }

  private func confirm(_ title: String, _ details: String, _ action: String) -> Bool {
    let dialog = NSAlert()
    dialog.messageText = title
    dialog.informativeText = details
    dialog.addButton(withTitle: "取消")
    dialog.addButton(withTitle: action)
    return dialog.present(on: external()?.1) == .alertSecondButtonReturn
  }

  private func message(_ title: String, _ details: String) {
    defer { scheduleDetection() }
    if let panel, panel.isShown { panel.close() }
    let dialog = NSAlert()
    dialog.messageText = title
    dialog.informativeText = details
    _ = dialog.present(on: external()?.1)
  }
}
