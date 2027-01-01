import AppKit
import Darwin
import HiDPICore
import HDShim

/// Check the menu process before accepting input or touching the display.
/// The alarm also bounds a stalled handoff if the host stops writing.
@MainActor private func checkedParent(preview: Bool) throws -> pid_t {
  signal(SIGALRM, SIG_DFL)
  alarm(DisplayTiming.preflight)
  let parent = getppid()
  guard let host = NSRunningApplication(processIdentifier: parent),
        let hostExecutable = host.executableURL, let own = Bundle.main.executableURL,
        HelperRunner.acceptsHost(hostExecutable, bundleID: host.bundleIdentifier,
                                 helper: own, preview: preview)
  else { throw DisplayFailure("请从 HiDPI 菜单确认显示操作。") }
  return parent
}

@MainActor private func cycle(inspectOnly: Bool, attempted: inout Bool) throws {
  let started = ProcessInfo.processInfo.systemUptime
  let parent = try checkedParent(preview: false)
  let request = try HelperRunner.readRequest(ActivationRequest.self)
  try request.checkEligibility(requireInstalled: !inspectOnly)
  if inspectOnly { return }
  guard hd_prevent_sleep(1) == 0 else { throw DisplayFailure("无法临时保持屏幕常亮。") }
  defer { _ = hd_prevent_sleep(0) }
  let result = ActivationCycle.run(
    preflightStart: started,
    ready: { (try? request.checkEligibility(requireInstalled: true)) != nil && getppid() == parent },
    armRecovery: { alarm(DisplayTiming.reconnect) },
    identity: { request.originalIDStatus() },
    configure: { hd_set_temporary_connection(request.screen.id, $0 ? 1 : 0) },
    wait: { Thread.sleep(forTimeInterval: $0) })
  attempted = result.attempted
  switch result {
  case .completed: return
  case .rejected: throw DisplayFailure("显示器状态已变化，未断开外屏。")
  case .preflightExpired: throw DisplayFailure("预检耗时过长，未断开外屏。请稍后重试。")
  case .identityUnavailable: throw DisplayFailure("多次读取后仍无法核对屏幕身份，已退出临时配置。")
  case .panelChanged: throw DisplayFailure("屏幕身份已变化，已停止操作。")
  case .failedToDisable(let code): throw DisplayFailure("系统拒绝了临时断开（\(code)）。")
  case .failedToEnable(let code): throw DisplayFailure("外屏重新启用失败（\(code)），已退出临时配置。")
  }
}

/// Start the user's 15 seconds when the confirmation window can actually take
/// input. Focus changes cannot extend either its deadline or its alarm.
@MainActor private final class ConfirmationClock {
  private var countdown = DisplayTiming.Confirmation()
  private var timer: Timer?

  var accepting: Bool {
    countdown.remaining(at: ProcessInfo.processInfo.systemUptime) > 0
  }

  func start(_ confirmation: PreviewConfirmation, request: PreviewRequest, parent: pid_t) {
    guard countdown.begin(at: ProcessInfo.processInfo.systemUptime) else { return }
    alarm(DisplayTiming.confirmationAndCommit)
    let tick = Timer(timeInterval: 1, repeats: true) { [countdown = self.countdown] _ in
      MainActor.assumeIsolated {
        let left = countdown.remaining(at: ProcessInfo.processInfo.systemUptime)
        if left <= 0 || getppid() != parent || !request.screen.isMainExternal ||
            DisplayCatalog.read(request.screen.id) != request.target {
          NSApp.abortModal()
        } else {
          confirmation.update(left)
        }
      }
    }
    tick.fireDate = Date(timeIntervalSinceNow: 1)
    timer = tick
    RunLoop.main.add(tick, forMode: .modalPanel)
  }

  func stop() { timer?.invalidate() }
}

// This command line executable also runs as a short-lived process inside the app bundle.
// A preview must never depend on the menu bar event loop for its timeout.
@MainActor private func preview(parent: pid_t, attempted: inout Bool) throws -> Int32 {
  let request = try HelperRunner.readRequest(PreviewRequest.self)
  let screen = request.screen
  guard let catalog = DisplayCatalog(screen), request.canStart(in: catalog) else {
    throw DisplayFailure("无法核对原模式和目标模式，已取消预览。")
  }

  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  app.finishLaunching()
  let confirmation = PreviewConfirmation(initial: request.initial.title, target: request.target.title,
                                         forStartup: request.forStartup, loginEnabled: request.loginEnabled ?? true)
  let dialog = confirmation.alert

  // Termination (including SIGALRM if AppKit hangs) ends the app-only transaction.
  guard getppid() == parent, screen.isMainExternal else {
    throw DisplayFailure("显示器状态已变化，未开始预览。")
  }
  signal(SIGALRM, SIG_DFL)
  alarm(DisplayTiming.modeSwitch)
  attempted = true
  try catalog.switchTo(request.target, keepForSession: false, expecting: request.initial)
  guard screen.isMainExternal, DisplayCatalog.read(screen.id) == request.target else {
    throw DisplayFailure("系统返回的模式与目标不符，已停止预览。")
  }
  dialog.layout()
  screen.center(dialog.window)
  let clock = ConfirmationClock()
  let observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
                                                         object: dialog.window, queue: .main) { _ in
    MainActor.assumeIsolated { clock.start(confirmation, request: request, parent: parent) }
  }
  app.activate(ignoringOtherApps: true)
  let answer = confirmation.runModal()
  NotificationCenter.default.removeObserver(observer)
  clock.stop()
  guard answer == .alertSecondButtonReturn, clock.accepting else {
    return 2 // exiting restores the previous login-session mode
  }
  guard screen.isMainExternal, let checked = DisplayCatalog(screen), checked.current == request.target,
        checked.contains(request.initial), checked.contains(request.target) else {
    throw DisplayFailure("预览期间显示器发生变化。")
  }
  guard getppid() == parent else { return 2 }
  try checked.switchTo(request.target, keepForSession: true, expecting: request.target,
                       requiring: request.initial)
  return 0
}

@MainActor private func externalDisplays() -> [(DisplayIdentity, String)] {
  NSScreen.screens.compactMap { screen in
    guard let number = screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber else { return nil }
    let identity = DisplayIdentity(number.uint32Value)
    return CGDisplayIsBuiltin(identity.id) == 0 ? (identity, screen.localizedName) : nil
  }
}

let args = Array(CommandLine.arguments.dropFirst())
do {
  switch args.first {
  case "__inspect-helper":
    guard args.count == 1 else { exit(1) }
    let parent = try MainActor.assumeIsolated { try checkedParent(preview: true) }
    let nonce = try HelperRunner.readRequest(UUID.self)
    guard getppid() == parent else { exit(1) }
    FileHandle.standardError.write(Data("\(hidpiRelease) \(nonce.uuidString)\n".utf8))
  case "__air-cycle", "__air-check":
    guard args.count == 1 else { exit(3) }
    var attempted = false
    do {
      try MainActor.assumeIsolated { try cycle(inspectOnly: args.first == "__air-check", attempted: &attempted) }
    } catch {
      FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
      exit(attempted ? 1 : 3)
    }
  case "version", "--version", "-v":
    print(hidpiRelease)
  case "__preview":
    guard args.count == 1 else {
      throw DisplayFailure("预览请求格式已变化，请退出并重新打开 HiDPI。")
    }
    // Rejection by an unrelated host remains an ordinary command error.
    let parent = try MainActor.assumeIsolated { try checkedParent(preview: true) }
    var attempted = false
    do {
      exit(try MainActor.assumeIsolated { try preview(parent: parent, attempted: &attempted) })
    } catch {
      FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
      exit(attempted ? 1 : 3)
    }
  case "list", "modes", "report", "plan", "check":
    var requested: DesktopSize?
    if (args.first == "plan" || args.first == "check") && args.count > 1 {
      guard args.count == 2, let size = DesktopSize(args[1]), AirProfile.canRequest(size) else {
        throw DisplayFailure("请输入一个可补建尺寸，例如 2304x1296。宽 640–2560，高 360–1440。")
      }
      requested = size
    }
    let displays = MainActor.assumeIsolated { externalDisplays() }
    if displays.isEmpty { print("未检测到外接屏。") }
    for (screen, name) in displays {
      print("\(name) · ID \(screen.id) · \(screen.model)")
      if (args.first == "plan" || args.first == "check") && !screen.supportsStartup {
        print("已跳过。补建和激活检查仅适用于横向 H27T22C 主屏。")
        continue
      }
      if args.first == "list" {
        if screen.available, let current = DisplayCatalog.read(screen.id) {
          print(current.title)
        } else {
          print("外屏已断开、镜像组合不符合要求或暂时没有可读的桌面模式。")
        }
        continue
      }
      guard let catalog = DisplayCatalog(screen) else {
        print("外屏已断开、镜像组合不符合要求或暂时没有可读的桌面模式。")
        continue
      }
      switch args.first {
      case "check":
        print("只读检查 · \(catalog.current.title) · 渲染 \(catalog.current.pixels)")
        print(screen.mirrorsBuiltin ? "外屏为主屏，内建镜像屏不可作为备用画面" : "外接显示器")
        guard let size = AirProfile.preflightCandidates(in: catalog.modes, requested: requested).first else {
          if let requested { print("\(requested) 已有 HiDPI，无需激活。") }
          else { print("六档预设和已列出的可补建尺寸均有 HiDPI，无需预检。") }
          continue
        }
        let scope = requested != nil ? "指定尺寸" : (AirProfile.presets.contains(size) ? "六档预设缺项" : "非预设缺项")
        print("接口预检样本 · \(size) · \(scope) · 仅检查此尺寸")
        try ActivationRequest(catalog, size: size).checkEligibility(requireInstalled: false)
        print("软件重连接口可用 · \(size) 预检通过 · 未执行断开或写入")
      case "plan":
        let store = try screen.overrideStore()
        let missing = AirProfile.missing(in: catalog.modes, requested: requested)
        if let requested { print("补建计划 · 指定尺寸 \(requested)") }
        else { print("补建计划 · 仅六档预设缺项") }
        if missing.isEmpty { print("所选范围已有 HiDPI，无需补建。"); continue }
        let plan = try store.plan(sizes: missing.map { ($0.width, $0.height) })
        print("只读预览 · \(plan.path)")
        for size in plan.added { print("+ \(size.width)×\(size.height) HiDPI") }
        if plan.added.isEmpty { print("这些尺寸已写入，系统尚未列出。") }
      default: print(catalog.report)
      }
    }
  default:
    print("hidpi list | modes | report | plan [宽x高] | check [宽x高] | version    只读检查。要预览和添加档位，请打开 HiDPI。")
    if !args.isEmpty && args.first != "help" && args.first != "--help" { exit(1) }
  }
} catch {
  FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
  exit(1)
}
