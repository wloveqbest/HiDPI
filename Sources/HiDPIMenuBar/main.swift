//
//  main.swift — 入口
//

import Cocoa

MainActor.assumeIsolated {
  if CommandLine.arguments.count == 4, ["--render-panel", "--render-defaults"].contains(CommandLine.arguments[1]) {
    _ = NSApplication.shared
    do {
      let app = AppDelegate()
      let dark = CommandLine.arguments[2] == "dark"
      let url = URL(fileURLWithPath: CommandLine.arguments[3])
      if CommandLine.arguments[1] == "--render-defaults" {
        try app.renderEditor(dark: dark, to: url)
      } else { try app.renderPanel(dark: dark, to: url) }
      exit(0)
    } catch {
      print(error.localizedDescription)
      exit(1)
    }
  }
  if let check = CommandLine.arguments.dropFirst().first,
     check == "--inspect-activation" || check == "--inspect-helper" {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    Task { @MainActor in
      do {
        if check == "--inspect-helper" { try await DisplayHelper.inspect() }
        else { try await ActivationFlow.inspect() }
        exit(0)
      } catch {
        print(error.localizedDescription)
        exit(1)
      }
    }
    RunLoop.main.run()
    exit(1)
  }
  if CommandLine.arguments.dropFirst().first == "--inspect-menu" {
    _ = NSApplication.shared
    AppDelegate().inspectMenu()
    exit(0)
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
