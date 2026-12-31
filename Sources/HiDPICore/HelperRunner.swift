import Dispatch
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum HelperRunner {
  private static let requestLimit = 4096

  /// Keep the installed app and the SwiftPM build as separate sibling pairs.
  /// The unbundled development build may preview but never cycle a connection.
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

  /// Stop after the first excess byte. The caller arms an alarm before reading.
  public static func readRequest<T: Decodable>(_ type: T.Type,
                                                from source: FileHandle = .standardInput) throws -> T {
    var data = Data()
    while let next = try source.read(upToCount: requestLimit + 1 - data.count), !next.isEmpty {
      data.append(next)
      guard data.count <= requestLimit else { throw DisplayFailure("显示请求过长。") }
    }
    do { return try JSONDecoder().decode(type, from: data) }
    catch is DecodingError {
      // A running menu from a previous install can lack display identity fields.
      throw DisplayFailure("显示请求格式无效。若刚升级，请退出并重新打开 HiDPI。")
    }
  }

  public struct Result: Sendable {
    /// A signal number (notably SIGINT) must never be interpreted as an exit code.
    public let exitCode: Int32?
    public let diagnostic: String
    public let timedOut: Bool
  }

  /// Runs a single bundled helper. Task cancellation must not interrupt a display
  /// reconnect. Set the deadline beyond the helper's own recovery alarm.
  public static func run(executable: URL, arguments: [String], input: Data? = nil,
                         timeout: TimeInterval) async throws -> Result {
    guard timeout.isFinite, timeout > 0 else { throw DisplayFailure("辅助进程超时时间无效。") }
    // Both display protocols are small enough to preload the pipe.
    guard (input?.count ?? 0) <= requestLimit else { throw DisplayFailure("显示请求过长。") }
    let monitor = Monitor()
    return try await withCheckedThrowingContinuation { completion in
      monitor.queue.async {
        monitor.start(executable, arguments, input, timeout, completion)
      }
    }
  }

  /// Launch, timeout, pipe reads and completion are serialized on this queue.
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

        // This handler owns the monitor until finish(), including for a child
        // that exits before run() returns. Neither dispatch source retains it.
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
      // Bound each turn so continuous writes cannot starve the watchdog. Keep
      // draining after the diagnostic is full or the child can block on write.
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
      // A fast exit can precede the first read callback. Never wait for EOF
      // from a descriptor that might also have been inherited by a grandchild.
      drain()
      reader?.cancel()
      let message = String(decoding: diagnostic, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let code = !timedOut && process.terminationReason == .exit ? process.terminationStatus : nil
      completion.resume(returning: Result(exitCode: code, diagnostic: message, timedOut: timedOut))
    }
  }
}
