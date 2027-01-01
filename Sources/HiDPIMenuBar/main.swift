//
//  main.swift — 入口
//

import Cocoa
import HiDPICore

private let usage = """
用法  hidpi [--preserve-current]
      hidpi --version | --help
      hidpi --inspect-menu | --inspect-activation | --inspect-helper
      hidpi (--render-panel | --render-more | --render-defaults) (light | dark) 输出文件.png
查询显示器请使用 hidpi-cli。
"""

@MainActor private func invalidArguments() -> Never {
  FileHandle.standardError.write(Data((usage + "\n").utf8))
  exit(64)
}

MainActor.assumeIsolated {
  // A failed diagnostic must never fall through to login restoration or
  // activate a different running copy of the application.
  let args = Array(CommandLine.arguments.dropFirst())
  switch args.first {
  case "version", "--version", "-v":
    guard args.count == 1 else { invalidArguments() }
    print(hidpiRelease)
    exit(0)
  case "help", "--help", "-h":
    guard args.count == 1 else { invalidArguments() }
    print(usage)
    exit(0)
  case "--render-panel", "--render-more", "--render-defaults":
    guard args.count == 3, ["light", "dark"].contains(args[1]),
          !args[2].isEmpty, !args[2].hasPrefix("--") else { invalidArguments() }
    _ = NSApplication.shared
    do {
      let app = AppDelegate()
      let dark = args[1] == "dark"
      let url = URL(fileURLWithPath: args[2])
      if args[0] == "--render-defaults" {
        try app.renderEditor(dark: dark, to: url)
      } else if args[0] == "--render-more" {
        try app.renderMore(dark: dark, to: url)
      } else { try app.renderPanel(dark: dark, to: url) }
      exit(0)
    } catch {
      print(error.localizedDescription)
      exit(1)
    }
  case "--inspect-activation", "--inspect-helper":
    guard args.count == 1 else { invalidArguments() }
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    Task { @MainActor in
      do {
        if args[0] == "--inspect-helper" { try await DisplayHelper.inspect() }
        else { try await ActivationFlow.inspect() }
        exit(0)
      } catch {
        print(error.localizedDescription)
        exit(1)
      }
    }
    RunLoop.main.run()
    exit(1)
  case "--inspect-menu":
    guard args.count == 1 else { invalidArguments() }
    _ = NSApplication.shared
    AppDelegate().inspectMenu()
    exit(0)
  case "--preserve-current":
    guard args.count == 1 || args == ["--preserve-current", "--remember-current"] else {
      invalidArguments()
    }
  case nil: break
  default:
    // Finder and AppKit may supply their own process or preferences arguments.
    guard ["-psn_", "-NS", "-Apple", "-com.apple."].contains(where: { args[0].hasPrefix($0) }),
          !args.contains(where: { $0.hasPrefix("--") }) else {
      invalidArguments()
    }
  }
  if let bundleID = Bundle.main.bundleIdentifier {
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
      .filter { $0.processIdentifier != getpid() }
    if let running = others.first {
      running.activate(options: [])
      exit(0)
    }
  }
  let app = NSApplication.shared
  let delegate = AppDelegate()
  app.delegate = delegate
  app.setActivationPolicy(.accessory)
  withExtendedLifetime(delegate) { app.run() }
}
