import Dispatch
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum HelperRunner {
  private static let requestLimit = 4096

  /// 面板和助手必须来自同一目录且名称配对。SwiftPM 开发版仅允许预览，禁止发起重连。
  public static func acceptsHost(_ menu: URL, bundleID: String?, helper: URL, preview: Bool) -> Bool {
    let host = menu.resolvingSymlinksInPath()
    let tool = helper.resolvingSymlinksInPath()
    guard host.deletingLastPathComponent().path == tool.deletingLastPathComponent().path else {
      return false
    }
    switch (host.lastPathComponent, tool.lastPathComponent) {
    case ("hidpi", "hidpi-cli"): return bundleID == "pro.local.hidpi.air"
    case ("HiDPIMenuBar", "hidpi"): return preview
    default: return false
    }
  }

  /// 调用方先设置超时。读到超出上限的第一个字节就停止接收。
  public static func readRequest<T: Decodable>(_ type: T.Type,
                                                from source: FileHandle = .standardInput) throws -> T {
    var data = Data()
    while let next = try source.read(upToCount: requestLimit + 1 - data.count), !next.isEmpty {
      data.append(next)
      guard data.count <= requestLimit else { throw DisplayFailure("显示请求过长。") }
    }
    do { return try JSONDecoder().decode(type, from: data) }
    catch is DecodingError {
      // 升级后仍在运行的旧版面板可能没有发送显示器身份字段。
      throw DisplayFailure("显示请求格式无效。若刚升级，请退出并重新打开 HiDPI。")
    }
  }

  public struct Result: Sendable {
    /// 仅正常退出时提供退出码，避免把 SIGINT 等信号编号误作退出码。
    public let exitCode: Int32?
    public let diagnostic: String
    public let timedOut: Bool
  }

  /// 取消等待任务不能中断屏幕重连。调用方提供的时限必须覆盖助手自身的恢复时限。
  public static func run(executable: URL, arguments: [String], input: Data? = nil,
                         timeout: TimeInterval) async throws -> Result {
    guard timeout.isFinite, timeout > 0 else { throw DisplayFailure("辅助进程超时时间无效。") }
    // 请求会在启动子进程前写入管道，必须限制长度以免写满后阻塞。
    guard (input?.count ?? 0) <= requestLimit else { throw DisplayFailure("显示请求过长。") }
    let monitor = Monitor()
    return try await withCheckedThrowingContinuation { completion in
      monitor.queue.async {
        monitor.start(executable, arguments, input, timeout, completion)
      }
    }
  }

  /// 启动、超时、管道读取与完成回调均在同一串行队列执行。
  private final class Monitor: @unchecked Sendable {
    let queue = DispatchQueue(label: "HiDPI.helper")
    private let process = Process()
    private let errors = Pipe()
    private var reader: DispatchSourceRead?
    private var timer: DispatchSourceTimer?
    private var diagnostic = Data()
    private var timedOut = false
    private var completion: CheckedContinuation<Result, Error>?

    func start(_ url: URL, _ arguments: [String], _ input: Data?, _ timeout: TimeInterval,
               _ completion: CheckedContinuation<Result, Error>) {
      self.completion = completion
      do {
        process.executableURL = url
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        if let input {
          let pipe = Pipe()
          try pipe.fileHandleForWriting.write(contentsOf: input)
          try pipe.fileHandleForWriting.close()
          process.standardInput = pipe
        } else {
          process.standardInput = FileHandle.nullDevice
        }
        let handle = errors.fileHandleForReading
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        // 退出回调持有监视器直至 finish，覆盖子进程在 run 返回前就已退出的情形。
        // 读事件和计时器只保留弱引用。
        process.terminationHandler = { [self] _ in queue.async { self.finish() } }
        try process.run()

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        reader = source
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { try? handle.close() }
        source.activate()

        let watchdog = DispatchSource.makeTimerSource(queue: queue)
        timer = watchdog
        watchdog.setEventHandler { [weak self] in
          guard let self, self.process.isRunning else { return }
          let pid = self.process.processIdentifier
          if pid > 0, kill(pid, SIGKILL) == 0 { self.timedOut = true }
        }
        watchdog.schedule(deadline: .now() + timeout)
        watchdog.activate()
      } catch {
        process.terminationHandler = nil
        self.completion = nil
        completion.resume(throwing: error)
      }
    }

    private func drain() {
      guard let reader, !reader.isCancelled else { return }
      let fd = errors.fileHandleForReading.fileDescriptor
      var buffer = [UInt8](repeating: 0, count: 8192)
      // 每轮限制读取次数，让超时检查有机会执行。诊断信息已满时继续排空管道，避免阻塞子进程。
      for _ in 0..<8 {
        let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress!, $0.count) }
        if n < 0 && errno == EINTR { continue }
        if n < 0 && errno == EAGAIN { return }
        guard n > 0 else { reader.cancel(); return }
        let room = 16 * 1024 - diagnostic.count
        if room > 0 { diagnostic.append(contentsOf: buffer.prefix(min(room, n))) }
      }
    }

    private func finish() {
      guard let completion else { return }
      self.completion = nil
      process.terminationHandler = nil
      timer?.cancel()
      // 子进程可能先于首次读取回调退出。补读已到达的数据，避免等待仍由后代进程持有的管道关闭。
      drain()
      reader?.cancel()
      let message = String(decoding: diagnostic, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let code = !timedOut && process.terminationReason == .exit ? process.terminationStatus : nil
      completion.resume(returning: Result(exitCode: code, diagnostic: message, timedOut: timedOut))
    }
  }
}
