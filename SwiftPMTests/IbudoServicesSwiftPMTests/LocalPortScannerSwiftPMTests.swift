import Darwin
import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("LocalPortScannerSwiftPMTests")
struct LocalPortScannerSwiftPMTests {
  @Test
  func scanRunsExactLsofProbeArguments() async throws {
    let runner = RecordingLocalPortProcessRunner(results: [
      .success(stdout: Self.lsofData(["p101", "cServer", "n127.0.0.1:8101"])),
      .success(stdout: Data("101 /usr/bin/server server --port 8101\n".utf8)),
    ])
    let scanner = LocalPortScanner(processRunner: runner, now: { Date(timeIntervalSince1970: 100) })

    let snapshot = await scanner.scan(requestID: LocalPortRequestID("scan-1"), generation: 7)

    let invocation = try #require(await runner.invocations.first)
    #expect(invocation.executablePath == "/usr/sbin/lsof")
    #expect(invocation.arguments == ["-b", "-w", "-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"])
    #expect(invocation.timeout == 5)
    #expect(invocation.stdoutLimit == 1_048_576)
    #expect(invocation.stderrLimit == 65_536)
    #expect(snapshot.status == .ready)
    #expect(snapshot.requestID == LocalPortRequestID("scan-1"))
    #expect(snapshot.generation == 7)
    #expect(snapshot.listeners.map(\.port) == [8101])
  }

  @Test
  func scanRunsProcessExecutionOffTheMainActor() async throws {
    let runner = MainThreadRecordingLocalPortProcessRunner(results: [
      .success(stdout: Self.lsofData(["n127.0.0.1:8102"]))
    ])
    let scanner = LocalPortScanner(processRunner: runner)

    let snapshot = await MainActor.run {
      Task {
        await scanner.scan(requestID: LocalPortRequestID("main-actor"), generation: 1)
      }
    }.value

    #expect(snapshot.status == .ready)
    #expect(await runner.ranOnMainThread == [false])
  }

  @Test
  func unavailableExecutableProducesUnavailableSnapshot() async {
    let scanner = LocalPortScanner(
      processRunner: RecordingLocalPortProcessRunner(results: [.unavailable(message: "missing lsof")])
    )

    let snapshot = await scanner.scan()

    #expect(snapshot.status == .unavailable)
    #expect(snapshot.listeners.isEmpty)
    #expect(snapshot.diagnostics == [
      LocalPortDiagnostic(code: .portsScanUnavailable, message: "missing lsof")
    ])
  }

  @Test
  func spawnFailureProducesSpawnFailedSnapshot() async {
    let scanner = LocalPortScanner(
      processRunner: RecordingLocalPortProcessRunner(results: [.spawnFailed(message: "posix spawn failed")])
    )

    let snapshot = await scanner.scan()

    #expect(snapshot.status == .failed)
    #expect(snapshot.diagnostics == [
      LocalPortDiagnostic(code: .portsScanSpawnFailed, message: "posix spawn failed")
    ])
  }

  @Test
  func realNonZeroLsofFailureProducesCommandFailedSnapshot() async {
    let scanner = LocalPortScanner(
      processRunner: RecordingLocalPortProcessRunner(results: [
        .exit(code: 1, stdout: Data(), stderr: Data("lsof: permission denied".utf8))
      ])
    )

    let snapshot = await scanner.scan()

    #expect(snapshot.status == .failed)
    #expect(snapshot.diagnostics == [
      LocalPortDiagnostic(code: .portsScanCommandFailed, message: "lsof: permission denied")
    ])
  }

  @Test
  func nonZeroLsofWithEmptyOutputAndNoActionableStderrIsSuccessfulEmptyScan() async {
    let scanner = LocalPortScanner(
      processRunner: RecordingLocalPortProcessRunner(results: [
        .exit(code: 1, stdout: Data(), stderr: Data())
      ])
    )

    let snapshot = await scanner.scan()

    #expect(snapshot.status == .empty)
    #expect(snapshot.listeners.isEmpty)
    #expect(!snapshot.diagnostics.contains { $0.code == .portsScanCommandFailed })
  }

  @Test
  func timeoutProducesTimeoutSnapshot() async {
    let scanner = LocalPortScanner(
      processRunner: RecordingLocalPortProcessRunner(results: [.timeout(stderr: Data("slow lsof".utf8))])
    )

    let snapshot = await scanner.scan()

    #expect(snapshot.status == .failed)
    #expect(snapshot.diagnostics == [
      LocalPortDiagnostic(code: .portsScanTimeout, message: "slow lsof")
    ])
  }

  @Test
  func cancellationProducesCancelledSnapshot() async {
    let scanner = LocalPortScanner(
      processRunner: RecordingLocalPortProcessRunner(results: [.cancelled(stderr: Data("cancelled".utf8))])
    )

    let snapshot = await scanner.scan()

    #expect(snapshot.status == .cancelled)
    #expect(snapshot.diagnostics == [
      LocalPortDiagnostic(code: .portsScanCancelled, message: "cancelled")
    ])
  }

  @Test
  func stdoutLimitFailureProducesOutputLimitSnapshot() async {
    let scanner = LocalPortScanner(
      processRunner: RecordingLocalPortProcessRunner(results: [
        .exit(code: 0, stdout: Data("p1\ncnode\nn127.0.0.1:1\n".utf8), stderr: Data(), stdoutLimitExceeded: true)
      ])
    )

    let snapshot = await scanner.scan()

    #expect(snapshot.status == .failed)
    #expect(snapshot.diagnostics == [
      LocalPortDiagnostic(code: .portsScanOutputLimit, message: "lsof stdout exceeded output limit")
    ])
  }

  @Test
  func stderrLimitFailureProducesOutputLimitSnapshot() async {
    let scanner = LocalPortScanner(
      processRunner: RecordingLocalPortProcessRunner(results: [
        .exit(code: 1, stdout: Data(), stderr: Data("too much".utf8), stderrLimitExceeded: true)
      ])
    )

    let snapshot = await scanner.scan()

    #expect(snapshot.status == .failed)
    #expect(snapshot.diagnostics == [
      LocalPortDiagnostic(code: .portsScanOutputLimit, message: "lsof stderr exceeded output limit")
    ])
  }

  @Test
  func parseFailureProducesParseFailedSnapshot() async {
    let scanner = LocalPortScanner(
      processRunner: RecordingLocalPortProcessRunner(results: [
        .success(stdout: Self.lsofData(["p202", "cBroken", "nnot-an-endpoint"]))
      ])
    )

    let snapshot = await scanner.scan()

    #expect(snapshot.status == .failed)
    #expect(snapshot.listeners.isEmpty)
    #expect(snapshot.diagnostics == [
      LocalPortDiagnostic(
        code: .portsScanParseFailed,
        message: "lsof output did not contain valid listener endpoints."
      )
    ])
  }

  @Test
  func psRunsOnlyForLsofProducedPIDsAndPartialFailurePreservesListeners() async throws {
    let runner = RecordingLocalPortProcessRunner(results: [
      .success(stdout: Self.lsofData(["p303", "cServer", "n127.0.0.1:8303"])),
      .exit(code: 1, stdout: Data(), stderr: Data("ps failed".utf8)),
    ])
    let scanner = LocalPortScanner(processRunner: runner)

    let snapshot = await scanner.scan()

    let invocations = await runner.invocations
    #expect(invocations.count == 2)
    #expect(invocations[1].executablePath == "/bin/ps")
    #expect(invocations[1].arguments == ["-p", "303", "-o", "pid=", "-o", "comm=", "-o", "command="])
    #expect(invocations[1].stdoutLimit == 1_048_576)
    #expect(snapshot.status == .partial)
    #expect(snapshot.listeners.map(\.port) == [8303])
    #expect(snapshot.listeners.first?.process.pid == 303)
    #expect(snapshot.diagnostics == [
      LocalPortDiagnostic(code: .portsMetadataPartial, message: "ps failed")
    ])
  }

  @Test
  func psCancellationProducesCancelledSnapshot() async {
    let runner = RecordingLocalPortProcessRunner(results: [
      .success(stdout: Self.lsofData(["p304", "cServer", "n127.0.0.1:8305"])),
      .cancelled(stderr: Data("ps cancelled".utf8)),
    ])
    let scanner = LocalPortScanner(processRunner: runner)

    let snapshot = await scanner.scan()

    #expect(snapshot.status == .cancelled)
    #expect(snapshot.listeners.isEmpty)
    #expect(snapshot.diagnostics == [
      LocalPortDiagnostic(code: .portsScanCancelled, message: "ps cancelled")
    ])
  }

  @Test
  func psIsSkippedWhenLsofProducesNoPIDs() async {
    let runner = RecordingLocalPortProcessRunner(results: [
      .success(stdout: Self.lsofData(["n127.0.0.1:8304"]))
    ])
    let scanner = LocalPortScanner(processRunner: runner)

    let snapshot = await scanner.scan()

    #expect(snapshot.status == .ready)
    #expect(await runner.invocations.count == 1)
    #expect(snapshot.listeners.first?.process.quality == .unavailable)
  }

  @Test
  func scannerDoesNotFallbackToCommonPortAllowlist() async {
    let runner = RecordingLocalPortProcessRunner(results: [
      .exit(code: 1, stdout: Data(), stderr: Data())
    ])
    let scanner = LocalPortScanner(processRunner: runner)

    let snapshot = await scanner.scan()

    #expect(snapshot.status == .empty)
    #expect(snapshot.listeners.isEmpty)
    #expect(!snapshot.listeners.contains { [3000, 5173, 8000, 8080].contains($0.port) })
  }

  @Test
  func successfulPsMetadataCompletesListenerProcessMetadata() async throws {
    let runner = RecordingLocalPortProcessRunner(results: [
      .success(stdout: Self.lsofData(["p404", "cServer", "n127.0.0.1:8404"])),
      .success(stdout: Data("404 /usr/bin/swift swift run server --port 8404\n".utf8)),
    ])
    let scanner = LocalPortScanner(processRunner: runner)

    let snapshot = await scanner.scan()

    let listener = try #require(snapshot.listeners.first)
    #expect(snapshot.status == .ready)
    #expect(listener.process.executableLabel == "swift")
    #expect(listener.process.commandSummary == "swift run server --port 8404")
    #expect(listener.process.quality == .complete)
  }

  @Test
  func realMacOSScannerFindsAndDropsLoopbackListener() async throws {
    let listener = try LoopbackTCPListener()
    defer { listener.close() }
    let scanner = LocalPortScanner()

    let first = await scanner.scan()

    let found = try #require(first.listeners.first { $0.port == listener.port })
    #expect(found.endpoints.contains { $0.scope == .loopback })
    if found.process.pid != nil {
      #expect(found.process.quality == .complete || found.process.quality == .partial)
    }

    listener.close()

    let second = await scanner.scan()
    #expect(!second.listeners.contains { $0.port == listener.port })
  }

  private static func lsofData(_ records: [String]) -> Data {
    Data(records.joined(separator: "\n").utf8)
  }
}

private actor RecordingLocalPortProcessRunner: LocalPortProcessRunning {
  private var results: [LocalPortProcessResult]
  private(set) var invocations: [LocalPortProcessInvocation] = []
  private(set) var ranOnMainThread: [Bool] = []

  init(results: [LocalPortProcessResult]) {
    self.results = results
  }

  func run(_ invocation: LocalPortProcessInvocation) async -> LocalPortProcessResult {
    invocations.append(invocation)
    ranOnMainThread.append(pthread_main_np() == 1)
    if results.isEmpty {
      return .spawnFailed(message: "no fake result")
    }
    return results.removeFirst()
  }
}

private actor MainThreadRecordingLocalPortProcessRunner: LocalPortProcessRunning {
  private var results: [LocalPortProcessResult]
  private(set) var ranOnMainThread: [Bool] = []

  init(results: [LocalPortProcessResult]) {
    self.results = results
  }

  func run(_ invocation: LocalPortProcessInvocation) async -> LocalPortProcessResult {
    ranOnMainThread.append(pthread_main_np() == 1)
    let result = results.isEmpty ? .spawnFailed(message: "no fake result") : results.removeFirst()
    return result
  }
}

private final class LoopbackTCPListener {
  private(set) var port: Int = 0
  private var descriptor: Int32 = -1

  init() throws {
    let socketDescriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard socketDescriptor >= 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    var reuse: Int32 = 1
    setsockopt(socketDescriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

    let bindResult = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(socketDescriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bindResult == 0 else {
      let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      Darwin.close(socketDescriptor)
      throw error
    }

    guard listen(socketDescriptor, SOMAXCONN) == 0 else {
      let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      Darwin.close(socketDescriptor)
      throw error
    }

    var bound = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let nameResult = withUnsafeMutablePointer(to: &bound) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(socketDescriptor, $0, &length)
      }
    }
    guard nameResult == 0 else {
      let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      Darwin.close(socketDescriptor)
      throw error
    }

    port = Int(UInt16(bigEndian: bound.sin_port))
    descriptor = socketDescriptor
  }

  func close() {
    guard descriptor >= 0 else {
      return
    }
    Darwin.close(descriptor)
    descriptor = -1
  }

  deinit {
    close()
  }
}
