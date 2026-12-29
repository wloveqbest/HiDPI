import Foundation
import Testing
@testable import HiDPICore

struct HelperRunnerTests {
  private let shell = URL(fileURLWithPath: "/bin/sh")

  @Test func capturesFinalDiagnosticAndNormalExitCode() async throws {
    let result = try await HelperRunner.run(executable: shell,
      arguments: ["-c", "printf '  已取消  ' >&2; exit 2"], timeout: 5)
    #expect(result.exitCode == 2)
    #expect(result.diagnostic == "已取消")
    #expect(!result.timedOut)
  }

  @Test func interruptIsNotCancellationExitCode() async throws {
    #if os(Linux)
    // Noninteractive shells can inherit a blocked or ignored SIGINT from
    // the test runner. Explicitly restore its disposition and signal mask.
    let result = try await HelperRunner.run(executable: URL(fileURLWithPath: "/usr/bin/python3"),
      arguments: ["-c", """
        import os, signal
        signal.signal(signal.SIGINT, signal.SIG_DFL)
        signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGINT})
        os.kill(os.getpid(), signal.SIGINT)
        """], timeout: 5)
    #else
    let result = try await HelperRunner.run(executable: shell,
      arguments: ["-c", "kill -INT $$"], timeout: 5)
    #endif
    #expect(result.exitCode == nil)
    #expect(!result.timedOut)
  }

  @Test func deliversWholeRequestAndEOF() async throws {
    let input = Data(repeating: 65, count: 4096)
    let result = try await HelperRunner.run(executable: shell,
      arguments: ["-c", "exec /bin/cat >&2"], input: input, timeout: 5)
    #expect(result.exitCode == 0)
    #expect(Data(result.diagnostic.utf8) == input)
    #expect(!result.timedOut)
  }

  @Test func drainsLargeStderrWhileLimitingDiagnostic() async throws {
    let result = try await HelperRunner.run(executable: shell,
      arguments: ["-c", "exec /usr/bin/awk 'BEGIN { for (i=0; i<262144; ++i) printf \"x\" }' >&2"],
      timeout: 5)
    #expect(result.exitCode == 0)
    #expect(!result.timedOut)
    #expect(result.diagnostic == String(repeating: "x", count: 16 * 1024))
  }

  @Test func watchdogWaitsForSignalTermination() async throws {
    let result = try await HelperRunner.run(executable: URL(fileURLWithPath: "/bin/sleep"),
      arguments: ["5"], timeout: 0.1)
    #expect(result.timedOut)
    #expect(result.exitCode == nil)
  }

  @Test func launchFailureAndInvalidRequestsThrow() async {
    await #expect(throws: (any Error).self) {
      try await HelperRunner.run(executable: URL(fileURLWithPath: "/dev/null/missing-helper"),
                                 arguments: [], timeout: 1)
    }
    await #expect(throws: DisplayFailure.self) {
      try await HelperRunner.run(executable: shell, arguments: ["-c", "exit 0"],
                                 input: Data(count: 4097), timeout: 1)
    }
    await #expect(throws: DisplayFailure.self) {
      try await HelperRunner.run(executable: shell, arguments: ["-c", "exit 0"], timeout: .nan)
    }
  }
}
