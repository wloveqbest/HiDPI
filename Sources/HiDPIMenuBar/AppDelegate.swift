import AppKit
import HDShim
import HiDPICore

private let sleepKey = "preventDisplaySleep"
private let pendingKey = "awaitingHiDPI.H27T22C"
private let appName = "HiDPI"

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
  private var status: NSStatusItem!
  private var panel: NSPopover?
  private weak var displayPanel: DisplayPanel?
  private var busy = false { didSet { updateStatus() } }
  private var busyTitle: String? { didSet { updateStatus() } }
  private var refreshWork: DispatchWorkItem?
  private var startup = StartupMode()
  private var pendingRetries = PendingActivation.RetryWindow()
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
      // An in-place update must not behave like a new login.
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
    // A temporary IOPM error must not erase the user's choice. The panel
    // always shows the real assertion, and wake gives us another chance.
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
    pendingRetries = .init()
    if startupNote != nil { updateStatus() }
    if let panel, panel.isShown { panel.close() }
    scheduleDetection()
  }

  private var canDetect: Bool {
    startup.canDetect(hasPending: pending?.serial != nil, panelOpen: panel != nil,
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

  // One owner for the entire operation, including any follow-up preview.
  // Screen notifications received while busy must be reconsidered on exit.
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
    get { PendingActivation.read(UserDefaults.standard.data(forKey: pendingKey)) }
    set {
      pendingRetries = .init()
      if let newValue, let data = try? JSONEncoder().encode(newValue) {
        UserDefaults.standard.set(data, forKey: pendingKey)
      } else {
        UserDefaults.standard.removeObject(forKey: pendingKey)
      }
    }
  }

  // Apply once, even if the monitor first becomes available after login.
  // Later wake/replug events must not undo a mode chosen manually.
  private func displayReady() {
    refreshWork = nil
    guard canDetect else { return }
    let screen = DisplayIdentity(CGMainDisplayID())
    guard screen.isTarget, screen.rotation == 0, CGDisplayIsBuiltin(screen.id) == 0 else { return }
    // WindowServer can publish the route and the 2× mode list separately.
    // Count login observations too, but let the normal login path schedule
    // its own checks. Consuming a request stops the retries immediately.
    defer {
      if pendingRetries.retryAfterMiss(pending, serial: screen.serial), startup.isFinished, !busy {
        scheduleDetection()
      }
    }
    // The main ID can be visible before its mirror route and mode list settle.
    guard screen.supportsStartup, let catalog = DisplayCatalog(screen), catalog.listsCurrentRendering else {
      if !startup.isFinished {
        if startup.unavailable() == .retry { scheduleDetection() }
        else { startupNote = (screen.serial, "登录时无法读取显示模式，已保留当前画面。"); updateStatus() }
      }
      return
    }
    if let request = pending, request.matches(serial: screen.serial),
       let target = catalog.choices(request.size).first, catalog.contains(catalog.current) {
      pending = nil
      if !target.sameRendering(as: catalog.current) {
        preview(catalog, target)
        return
      }
      // If the requested mode is already active, never switch away on login.
      startup.finish()
      return
    }
    guard !startup.isFinished else { return }
    do {
      let saved = try screen.startupStore.load()
      let target: AirMode
      switch startup.observe(catalog.modes, current: catalog.current, defaults: saved) {
      case .retry: scheduleDetection(); return
      case .done:
        // A pending request can cause another notification later. Apply the
        // saved color only on this first startup pass, even when mode matches.
        target = catalog.current
        if saved.target(in: catalog.modes, current: catalog.current) == nil {
          startupNote = (screen.serial, "默认模式不可用，已保留当前分辨率和刷新率。可在“…” → “默认设置”中更改。")
        }
      case .apply(let mode):
        target = mode
        try catalog.switchTo(target, keepForSession: true, expecting: catalog.current)
      }
      runDisplayTask { [self] in
        do {
          try await DisplayHelper.verifyMode(screen, expected: target)
          try await applyColor(saved.color, screen: screen, expected: target)
        } catch {
          startupNote = (screen.serial, "默认设置未完全生效。\(error.localizedDescription)")
        }
      }
    } catch {
      startup.finish()
      startupNote = (screen.serial, error.localizedDescription)
      updateStatus()
    }
  }

  // One-time upgrade from 1.6. Capture only an actual, already active 1080p
  // HiDPI setup. A later upgrade must never replace a saved user preference.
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
      do {
        guard screen.supportsStartup, let fresh = display.freshCatalog(),
              let target = draft.target(in: fresh.modes, current: fresh.current) else {
          throw DisplayFailure("外屏或支持的档位已变化，请重新选择。")
        }
        if case .file(let path) = draft.color, !ColorProfileCatalog.verified(path) {
          throw DisplayFailure("颜色文件不可用，请重新选择。")
        }
        let needsPreview = !target.sameRendering(as: fresh.current)
        if needsPreview {
          // A change of timing can itself change the factory profile. Catch
          // edits made during drafting while the original timing is still live.
          if draft.color != .unchanged {
            guard let original = display.profile,
                  ColorProfileCatalog.current(displayID: screen.id) == original else {
              throw DisplayFailure("原来的颜色已变化或无法读取，请重新检测显示器。")
            }
          }
          // Only a real video mode change needs the independent safety dialog.
          panel?.close()
          let request = previewRequest(fresh, target: target, forStartup: true)
          guard try await DisplayHelper.preview(request) else { return }
        } else {
          try await DisplayHelper.verifyMode(screen, expected: target)
        }
        try await applyColor(draft.color, screen: screen, expected: target,
                             manualSelection: display, afterPreview: needsPreview)
        guard screen.supportsStartup, let live = DisplayCatalog.read(screen.id),
              live.sameRendering(as: target) else {
          throw DisplayFailure("外屏状态已变化，无法保存。")
        }
        try store.save(draft)
        if startupNote?.serial == screen.serial { startupNote = nil }
        if displayPanel === source, panel?.isShown == true {
          let updated = snapshot()
          if updated.display?.identity == screen { source.finishEditing(updated: updated) }
          else { panel?.close() }
        }
      } catch {
        message("无法保存默认设置", "\(error.localizedDescription)\n原默认值未变。请核对当前画面和颜色，已确认的模式可能保留至注销。")
      }
    }
  }

  private func external() -> (String, DisplayIdentity)? {
    let main = DisplayIdentity(CGMainDisplayID())
    guard main.isMainExternal,
          let display = DisplayCatalog.attachedDisplays().first(where: { $0.id == main.id }) else { return nil }
    return (display.name, main)
  }

  // MARK: Single-screen controls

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
               startupNote: screen.flatMap { startupMessage(for: $0.identity) })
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
    let model = snapshot()
    let content = DisplayPanel(model: model) { [weak self, weak panel] action in
      guard let self, let panel, self.panel === panel, panel.isShown,
            let view = self.displayPanel else { return }
      self.handle(action, snapshot: view.model)
    }
    displayPanel = content
    let controller = NSViewController()
    // A custom low resolution can be shorter than the whole panel. Keep the
    // default mode and the exit controls reachable even on that desktop.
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
      // An intentional system file picker temporarily owns keyboard focus.
      let behavior = panel.behavior
      panel.behavior = .applicationDefined
      defer {
        if self.panel === panel {
          panel.behavior = behavior
          panel.contentViewController?.view.window?.makeKey()
        }
        // A display event may have closed the popover during the modal loop.
        scheduleDetection()
      }
      if let path = chooseColorFile(for: screen, prompt: "选取"),
         self.panel === panel, view.editor === editing, screen.supportsStartup {
        view.chooseFile(path)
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
      // A modal picker may outlive the scheduled login attempt. Resume
      // detection only when this action and any subsequent helper are done.
      self.refreshWork?.cancel()
      defer { self.scheduleDetection() }
      switch action {
      case .quit: NSApp.terminate(nil); return
      case .about:
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: appName, .applicationVersion: "v\(hidpiVersion)"])
        return
      case .refresh: self.showPanel(); return
      case .startupInfo:
        if let screen = snapshot.display?.identity, let text = self.startupMessage(for: screen) {
          self.message("默认设置", text)
        }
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
        } else { self.message("此分辨率仅支持 HiDPI", "请先选择支持普通模式的分辨率，例如 1920×1080。") }
      case .restore: self.restore(fresh)
      default: break
      }
    }
  }

  // MARK: Enable a missing HiDPI mode
  private func customSize(_ catalog: DisplayCatalog) {
    let alert = NSAlert()
    alert.alertStyle = .informational
    alert.messageText = "自定义 HiDPI"
    alert.informativeText = catalog.screen.supportsStartup
      ? "输入桌面分辨率，例如 2240×1260。\n已有的 HiDPI 模式可直接预览。"
      : "输入桌面分辨率。此显示器只能预览系统已有的 HiDPI 档位。"
    let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 232, height: 24))
    input.alignment = .center
    input.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
    input.setAccessibilityLabel("桌面分辨率，宽乘高")
    input.placeholderString = "宽 × 高"
    input.stringValue = catalog.current.size.description
    alert.accessoryView = input
    alert.addButton(withTitle: "继续")
    alert.addButton(withTitle: "取消")
    alert.window.initialFirstResponder = input
    alert.window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    NSApp.activate(ignoringOtherApps: true)
    catalog.screen.center(alert.window)
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let parts = input.stringValue.lowercased().components(separatedBy: CharacterSet(charactersIn: "x×*"))
      .map { $0.trimmingCharacters(in: .whitespaces) }
    guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]), w > 0, h > 0 else {
      message("分辨率格式有误", "请输入宽度和高度，例如 1920×1080。")
      return
    }
    guard catalog.screen.isMainExternal, let fresh = DisplayCatalog(catalog.screen),
          fresh.current == catalog.current, fresh.contains(fresh.current) else {
      message("显示状态已变化", "请重新选择分辨率。")
      return
    }
    enableHiDPI(fresh, size: DesktopSize(w, h))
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
      let note = blocker.map { "无法立即激活。\($0)" } ??
        "请先保存工作。立即激活会短暂断开唯一可见的外屏，可能黑屏或休眠。若画面未恢复，请重新插拔视频线。"
      dialog.informativeText = """
        桌面 \(size)  ·  渲染 \(size.doubled)
        \(change)

        \(note)

        新模式可用后预览 15 秒。取消预览只恢复画面。激活失败会尝试撤销本次新增，可能需再次授权。
        """
      dialog.addButton(withTitle: "取消")
      if blocker == nil { dialog.addButton(withTitle: "立即激活（实验）") }
      dialog.addButton(withTitle: plan.added.isEmpty ? "等待手动重连" : "仅添加，稍后重连")
      NSApp.activate(ignoringOtherApps: true)
      dialog.window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
      catalog.screen.center(dialog.window)
      let choice = dialog.runModal()
      guard choice == .alertSecondButtonReturn || choice == .alertThirdButtonReturn else { return }
      guard let live = DisplayCatalog(catalog.screen), live.current == catalog.current,
            live.contains(live.current), live.choices(size).isEmpty else {
        throw DisplayFailure("显示状态已变化，请重新打开菜单。")
      }
      _ = try catalog.screen.overrideStore()
      if blocker != nil || choice == .alertThirdButtonReturn {
        try store.install(plan)
        startup.finish()
        pending = PendingActivation(size: size, serial: catalog.screen.serial)
        message("正在等待 \(size) HiDPI", "请重新连接外屏或重启 Mac。系统提供 2× 模式后会自动预览。可在右上角“…”中取消等待。")
        return
      }

      try request.checkEligibility(requireInstalled: false)
      let changeSet = ActivationFlow.Change(store: store, receipt: try store.installWithRollback(plan))
      // An unrelated delayed activation must survive an immediate attempt.
      if pending?.matches(serial: catalog.screen.serial) == true, pending?.size == size { pending = nil }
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
      // The pre-reconnect catalog can still list the modes we just removed.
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
        try await applyColor(path.map(StartupColor.file) ?? .system, screen: display.identity,
                             expected: display.current, manualSelection: display)
      }
      catch { message("无法更改颜色描述文件", error.localizedDescription) }
    }
  }

  // Never switch profiles based on cached ColorSync data, or write during a
  // transient mode change. A matching system selection is a true no-op.
  private func applyColor(_ color: StartupColor, screen: DisplayIdentity, expected: AirMode,
                          manualSelection: PanelModel.Screen? = nil, afterPreview: Bool = false) async throws {
    let path: String?
    switch color {
    case .unchanged: return
    case .system: path = nil
    case .file(let file):
      guard ["icc", "icm"].contains((file as NSString).pathExtension.lowercased()),
            ColorProfileCatalog.available(file) else {
        throw DisplayFailure("请检查 RGB 显示器 ICC 或 ICM 文件是否仍在原位置。")
      }
      path = file
    }
    func ready() -> Bool {
      guard screen.isMainExternal, let actual = DisplayCatalog.read(screen.id) else { return false }
      if manualSelection != nil && !afterPreview { return actual == expected }
      return screen.isTarget && screen.rotation == 0 && actual.sameRendering(as: expected)
    }
    if let manualSelection, manualSelection.profile == nil {
      throw DisplayFailure("无法核实原来的颜色设置，请重新检测显示器。")
    }
    var before: DisplayColor?
    for delay in [0, 150, 300, 600] {
      if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000) }
      guard ready() else { break }
      before = ColorProfileCatalog.current(displayID: screen.id)
      if let before, before.factory != nil || (path != nil && manualSelection?.profile?.factory == nil) { break }
    }
    guard let before, ready() else { throw DisplayFailure("显示模式或颜色状态已变化，请重新选择。") }
    let target: String?
    switch before.update(to: path, expecting: manualSelection?.profile, afterPreview: afterPreview) {
    case .unchanged: return
    case .stale:
      throw DisplayFailure("颜色设置已在其他位置更改，请重新选择。")
    case .missingFactory:
      throw DisplayFailure("暂时无法读取系统默认颜色，已保留当前设置。请重新检测显示器。")
    case .apply(let value): target = value
    }
    let result = ColorProfileCatalog.apply(displayID: screen.id, path: target)
    guard result == 0 else {
      throw DisplayFailure(result == -5 ? "文件不可读或不是有效的 RGB 显示器文件。" : "请检查显示器连接和描述文件。")
    }
    for delay in [100, 200, 400, 600] {
      try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000)
      guard ready() else { break }
      if let live = ColorProfileCatalog.current(displayID: screen.id),
         live.confirms(target, from: before) { return }
    }
    throw DisplayFailure("未能确认颜色已生效，请重新打开面板核对当前颜色。")
  }

  // MARK: Preview helper
  private func previewRequest(_ catalog: DisplayCatalog, target: AirMode, forStartup: Bool = false) -> PreviewRequest {
    // Cancel and timeout are final decisions for this size too. Do not
    // schedule the same preview a second time when the panel closes.
    if catalog.screen.supportsStartup, pending?.matches(target, serial: catalog.screen.serial) == true {
      pending = nil
    }
    return PreviewRequest(catalog, target: target, forStartup: forStartup)
  }

  private func preview(_ catalog: DisplayCatalog, _ mode: AirMode) {
    guard !busy, !catalog.current.sameRendering(as: mode) else { return }
    if let panel, panel.isShown { panel.close() }
    startup.finish()
    runDisplayTask { [self] in await runPreview(catalog, mode) }
  }

  private func runPreview(_ catalog: DisplayCatalog, _ mode: AirMode,
                          change: ActivationFlow.Change? = nil) async {
    let request = previewRequest(catalog, target: mode)
    do {
      try await DisplayHelper.preview(request)
    } catch let error as DisplayHelper.UnverifiedPreview {
      // A confirmed or cancelled preview is not an activation failure.
      let note = change?.receipt == nil ? "" : "\n已保留本次添加的显示模式。"
      message("请核对当前画面", error.localizedDescription + note)
    } catch {
      let note = change.map { "\n\n" + $0.undoNote() } ?? ""
      message("未能确认显示效果", error.localizedDescription + note)
    }
  }

  private func confirm(_ title: String, _ details: String, _ action: String) -> Bool {
    let dialog = NSAlert()
    dialog.messageText = title
    dialog.informativeText = details
    dialog.addButton(withTitle: "取消")
    dialog.addButton(withTitle: action)
    NSApp.activate(ignoringOtherApps: true)
    dialog.window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    external()?.1.center(dialog.window)
    return dialog.runModal() == .alertSecondButtonReturn
  }

  private func message(_ title: String, _ details: String) {
    defer { scheduleDetection() }
    if let panel, panel.isShown { panel.close() }
    let dialog = NSAlert()
    dialog.messageText = title
    dialog.informativeText = details
    NSApp.activate(ignoringOtherApps: true)
    dialog.window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
    external()?.1.center(dialog.window)
    dialog.runModal()
  }
}
