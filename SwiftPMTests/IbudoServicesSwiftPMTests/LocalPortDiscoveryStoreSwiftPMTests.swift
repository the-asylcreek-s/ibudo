import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import Testing

@Suite("LocalPortDiscoveryStoreSwiftPMTests")
struct LocalPortDiscoveryStoreSwiftPMTests {
  @Test
  func idleRefreshStartsOneScanAndPublishesReadySnapshot() async throws {
    let scanner = ControlledLocalPortScanner()
    let store = LocalPortDiscoveryStore(
      scanner: scanner,
      requestIDGenerator: TestLocalPortRequestIDs(["scan-1"]).next,
      now: { Date(timeIntervalSince1970: 10) }
    )

    let refresh = Task {
      await store.refresh(reason: .manual)
    }
    let invocation = try await scanner.nextInvocation()
    #expect(invocation.requestID == LocalPortRequestID("scan-1"))
    #expect(invocation.generation == 1)
    #expect(await store.status() == .refreshing)

    await scanner.complete(
      .snapshot(
        requestID: invocation.requestID,
        generation: invocation.generation,
        status: .ready,
        listeners: [.listener(port: 5173)]
      )
    )

    let outcome = await refresh.value
    #expect(outcome.kind == .completed)
    #expect(outcome.snapshot.status == .ready)
    #expect(outcome.snapshot.listeners.map(\.port) == [5173])
    #expect(await store.snapshot()?.status == .ready)
    #expect(await store.status() == .ready)
    #expect(scanner.invocationCount == 1)
  }

  @Test
  func nonForcedRefreshCoalescesOntoActiveScanAndRecordsLatestContext() async throws {
    let scanner = ControlledLocalPortScanner()
    let store = LocalPortDiscoveryStore(
      scanner: scanner,
      requestIDGenerator: TestLocalPortRequestIDs(["active"]).next
    )

    let first = Task {
      await store.refresh(reason: .manual)
    }
    let invocation = try await scanner.nextInvocation()

    let context = LocalPortRequestContext(
      workspaceID: WorkspaceID("workspace-2"),
      workspaceTabID: WorkspaceTabID("tab-2"),
      paneContentID: PaneContentID("pane-2"),
      localCWD: "/Users/example/project",
      remoteContextState: LocalPortRemoteContextState(
        processState: .running,
        capabilityState: .unavailable
      )
    )
    let second = Task {
      await store.refresh(reason: .contextChanged, context: context)
    }

    await Self.waitUntil {
      await store.pendingRefresh()?.coalescedRefreshCount == 1
    }
    let pending = try #require(await store.pendingRefresh())
    #expect(pending.coalescedRefreshCount == 1)
    #expect(pending.latestCoalescedReason == .contextChanged)
    #expect(pending.latestCoalescedContext == context)

    await scanner.complete(.snapshot(requestID: invocation.requestID, generation: invocation.generation, status: .empty))

    #expect((await first.value).kind == .completed)
    #expect((await second.value).kind == .coalesced)
    #expect(scanner.invocationCount == 1)
  }

  @Test
  func forcedRefreshCancelsActiveScanAndStartsNewGeneration() async throws {
    let scanner = ControlledLocalPortScanner()
    let store = LocalPortDiscoveryStore(
      scanner: scanner,
      requestIDGenerator: TestLocalPortRequestIDs(["old", "new"]).next
    )

    let oldRefresh = Task {
      await store.refresh(reason: .manual)
    }
    let oldInvocation = try await scanner.nextInvocation()

    let newRefresh = Task {
      await store.refresh(reason: .retry, force: true)
    }
    let newInvocation = try await scanner.nextInvocation()

    #expect(oldInvocation.requestID == LocalPortRequestID("old"))
    #expect(oldInvocation.generation == 1)
    #expect(newInvocation.requestID == LocalPortRequestID("new"))
    #expect(newInvocation.generation == 2)
    #expect(scanner.cancelledRequestIDs.contains(LocalPortRequestID("old")))

    await scanner.complete(
      .snapshot(requestID: newInvocation.requestID, generation: newInvocation.generation, status: .ready, listeners: [.listener(port: 3000)])
    )

    #expect((await newRefresh.value).snapshot.listeners.map(\.port) == [3000])
    #expect((await oldRefresh.value).kind == .cancelled)
    #expect(await store.snapshot()?.requestID == LocalPortRequestID("new"))
  }

  @Test
  func staleResultCannotOverwriteNewerSnapshotAndIsTraced() async throws {
    let scanner = ControlledLocalPortScanner()
    let sink = InMemoryLocalPortTraceLineSink()
    let store = LocalPortDiscoveryStore(
      scanner: scanner,
      traceRecorder: AsyncServiceTraceRecorder(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)),
      diagnostics: LocalPortDiagnostics(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)),
      requestIDGenerator: TestLocalPortRequestIDs(["old", "new"]).next
    )

    let oldRefresh = Task {
      await store.refresh(reason: .manual)
    }
    let oldInvocation = try await scanner.nextInvocation()

    let newRefresh = Task {
      await store.refresh(reason: .retry, force: true)
    }
    let newInvocation = try await scanner.nextInvocation()

    await scanner.complete(
      .snapshot(requestID: newInvocation.requestID, generation: newInvocation.generation, status: .ready, listeners: [.listener(port: 4000)])
    )
    await scanner.complete(
      .snapshot(requestID: oldInvocation.requestID, generation: oldInvocation.generation, status: .ready, listeners: [.listener(port: 9000)])
    )

    #expect((await newRefresh.value).kind == .completed)
    #expect((await oldRefresh.value).kind == .cancelled)
    #expect(await store.snapshot()?.listeners.map(\.port) == [4000])
    #expect(try Self.traceEventNames(in: sink).contains("ports.scan.stale_result_discarded"))
    #expect(try Self.traceEventNames(in: sink).contains("async_service.stale_result_discarded"))
  }

  @Test
  func duplicateCompletionIsDiscardedAndTracedAsStale() async throws {
    let scanner = ImmediateLocalPortScanner(snapshots: [
      .snapshot(requestID: LocalPortRequestID("dup"), generation: 1, status: .ready, listeners: [.listener(port: 7000)])
    ])
    let sink = InMemoryLocalPortTraceLineSink()
    let store = LocalPortDiscoveryStore(
      scanner: scanner,
      traceRecorder: AsyncServiceTraceRecorder(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)),
      diagnostics: LocalPortDiagnostics(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)),
      requestIDGenerator: TestLocalPortRequestIDs(["dup"]).next
    )

    let outcome = await store.refresh(reason: .manual)
    let duplicate = await store.completeForTesting(
      .snapshot(requestID: LocalPortRequestID("dup"), generation: 1, status: .ready, listeners: [.listener(port: 9000)])
    )

    #expect(outcome.snapshot.listeners.map(\.port) == [7000])
    #expect(duplicate.kind == .stale)
    #expect(await store.snapshot()?.listeners.map(\.port) == [7000])
    #expect(try Self.traceEventNames(in: sink).contains("ports.scan.stale_result_discarded"))
  }

  @Test
  func snapshotAndStatusReadsDoNotStartScan() async {
    let scanner = ControlledLocalPortScanner()
    let store = LocalPortDiscoveryStore(scanner: scanner)

    #expect(await store.snapshot() == nil)
    #expect(await store.status() == .idle)
    #expect(scanner.invocationCount == 0)
  }

  @Test
  func emptyScanPublishesEmptyStatus() async {
    let scanner = ImmediateLocalPortScanner(snapshots: [
      .snapshot(requestID: LocalPortRequestID("empty"), generation: 1, status: .empty)
    ])
    let store = LocalPortDiscoveryStore(
      scanner: scanner,
      requestIDGenerator: TestLocalPortRequestIDs(["empty"]).next
    )

    let outcome = await store.refresh(reason: .manual)

    #expect(outcome.snapshot.status == .empty)
    #expect(await store.status() == .empty)
  }

  @Test
  func partialMetadataPublishesPartialStatusAndTraceEvent() async throws {
    let sink = InMemoryLocalPortTraceLineSink()
    let scanner = ImmediateLocalPortScanner(snapshots: [
      .snapshot(
        requestID: LocalPortRequestID("partial"),
        generation: 1,
        status: .partial,
        listeners: [.listener(port: 8080)],
        diagnostics: [LocalPortDiagnostic(code: .portsMetadataPartial, message: "ps failed")]
      )
    ])
    let store = LocalPortDiscoveryStore(
      scanner: scanner,
      diagnostics: LocalPortDiagnostics(traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)),
      requestIDGenerator: TestLocalPortRequestIDs(["partial"]).next
    )

    let outcome = await store.refresh(reason: .manual)

    #expect(outcome.snapshot.status == .partial)
    #expect(await store.status() == .partial)
    #expect(try Self.traceEventNames(in: sink).contains("ports.scan.metadata_partial"))
  }

  @Test
  func unavailableBeforeAnySnapshotPublishesUnavailable() async {
    let scanner = ImmediateLocalPortScanner(snapshots: [
      .snapshot(
        requestID: LocalPortRequestID("unavailable"),
        generation: 1,
        status: .unavailable,
        diagnostics: [LocalPortDiagnostic(code: .portsScanUnavailable, message: "missing lsof")]
      )
    ])
    let store = LocalPortDiscoveryStore(
      scanner: scanner,
      requestIDGenerator: TestLocalPortRequestIDs(["unavailable"]).next
    )

    let outcome = await store.refresh(reason: .manual)

    #expect(outcome.snapshot.status == .unavailable)
    #expect(await store.snapshot()?.status == .unavailable)
  }

  @Test
  func safeFailuresPublishStatusAndPreserveLastAcceptedSnapshot() async {
    let scanner = ImmediateLocalPortScanner(snapshots: [
      .snapshot(requestID: LocalPortRequestID("ready"), generation: 1, status: .ready, listeners: [.listener(port: 6100)]),
      .snapshot(
        requestID: LocalPortRequestID("failed"),
        generation: 2,
        status: .failed,
        diagnostics: [LocalPortDiagnostic(code: .portsScanCommandFailed, message: "permission denied")]
      ),
      .snapshot(
        requestID: LocalPortRequestID("unavailable"),
        generation: 3,
        status: .unavailable,
        diagnostics: [LocalPortDiagnostic(code: .portsScanUnavailable, message: "missing lsof")]
      ),
      .snapshot(
        requestID: LocalPortRequestID("cancelled"),
        generation: 4,
        status: .cancelled,
        diagnostics: [LocalPortDiagnostic(code: .portsScanCancelled, message: "cancelled")]
      ),
    ])
    let store = LocalPortDiscoveryStore(
      scanner: scanner,
      requestIDGenerator: TestLocalPortRequestIDs(["ready", "failed", "unavailable", "cancelled"]).next
    )

    let ready = await store.refresh(reason: .manual)
    let failed = await store.refresh(reason: .manual)
    let unavailable = await store.refresh(reason: .manual)
    let cancelled = await store.refresh(reason: .manual)

    #expect(ready.snapshot.status == .ready)
    #expect(failed.snapshot.status == .failed)
    #expect(failed.snapshot.listeners.map(\.port) == [6100])
    #expect(failed.snapshot.diagnostics.map(\.code) == [.portsScanCommandFailed])
    #expect(failed.scannerSnapshot.status == .failed)
    #expect(unavailable.snapshot.status == .unavailable)
    #expect(unavailable.snapshot.listeners.map(\.port) == [6100])
    #expect(cancelled.snapshot.status == .cancelled)
    #expect(cancelled.snapshot.listeners.map(\.port) == [6100])
    #expect(await store.snapshot()?.listeners.map(\.port) == [6100])
    #expect(await store.status() == .cancelled)
    #expect(await store.lastAcceptedSnapshot()?.status == .ready)
  }

  private static func waitUntil(
    timeout: Duration = .seconds(2),
    condition: @escaping @Sendable () async -> Bool
  ) async {
    let start = ContinuousClock.now
    while await !condition(), start.duration(to: .now) < timeout {
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  private static func traceEventNames(in sink: InMemoryLocalPortTraceLineSink) throws -> [String] {
    try traceObjects(in: sink).flatMap { object in
      ((object["events"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
    }
  }

  private static func traceObjects(in sink: InMemoryLocalPortTraceLineSink) throws -> [[String: Any]] {
    try sink.lines.map { line in
      try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }
  }
}

private final class ControlledLocalPortScanner: LocalPortScanning, @unchecked Sendable {
  private struct Pending {
    let requestID: LocalPortRequestID
    let generation: Int
    let continuation: CheckedContinuation<LocalPortSnapshot, Never>
  }

  private let queue = DispatchQueue(label: "ibudo.tests.local-port.controlled-scanner")
  private var pending: [Pending] = []
  private var undeliveredInvocations: [(requestID: LocalPortRequestID, generation: Int)] = []
  private var invocationContinuations: [CheckedContinuation<(requestID: LocalPortRequestID, generation: Int), Never>] = []
  private var storedCancelledRequestIDs: [LocalPortRequestID] = []
  private var storedInvocationCount = 0

  var invocationCount: Int {
    queue.sync { storedInvocationCount }
  }

  var cancelledRequestIDs: [LocalPortRequestID] {
    queue.sync { storedCancelledRequestIDs }
  }

  func scan(requestID: LocalPortRequestID?, generation: Int) async -> LocalPortSnapshot {
    let requestID = requestID ?? LocalPortRequestID("")
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let invocation = (requestID: requestID, generation: generation)
        let waiters = queue.sync {
          storedInvocationCount += 1
          pending.append(Pending(requestID: requestID, generation: generation, continuation: continuation))
          let waiters = invocationContinuations
          invocationContinuations.removeAll()
          if waiters.isEmpty {
            undeliveredInvocations.append(invocation)
          }
          return waiters
        }
        waiters.forEach { $0.resume(returning: invocation) }
      }
    } onCancel: {
      queue.sync {
        storedCancelledRequestIDs.append(requestID)
      }
    }
  }

  func nextInvocation() async throws -> (requestID: LocalPortRequestID, generation: Int) {
    if let invocation = queue.sync(execute: { undeliveredInvocations.isEmpty ? nil : undeliveredInvocations.removeFirst() }) {
      return invocation
    }
    return await withCheckedContinuation { continuation in
      queue.sync {
        invocationContinuations.append(continuation)
      }
    }
  }

  func complete(_ snapshot: LocalPortSnapshot) async {
    let next: Pending? = queue.sync {
      let index = pending.firstIndex {
        $0.requestID == snapshot.requestID && $0.generation == snapshot.generation
      }
      guard let index else {
        return nil
      }
      return pending.remove(at: index)
    }
    next?.continuation.resume(returning: snapshot)
  }
}

private final class ImmediateLocalPortScanner: LocalPortScanning, @unchecked Sendable {
  private let queue = DispatchQueue(label: "ibudo.tests.local-port.immediate-scanner")
  private var snapshots: [LocalPortSnapshot]
  private var storedInvocationCount = 0

  init(snapshots: [LocalPortSnapshot]) {
    self.snapshots = snapshots
  }

  var invocationCount: Int {
    queue.sync { storedInvocationCount }
  }

  func scan(requestID: LocalPortRequestID?, generation: Int) async -> LocalPortSnapshot {
    let snapshot = queue.sync {
      storedInvocationCount += 1
      return snapshots.removeFirst()
    }
    return LocalPortSnapshot(
      requestID: requestID,
      generation: generation,
      status: snapshot.status,
      scannedAt: snapshot.scannedAt,
      listeners: snapshot.listeners,
      freshness: snapshot.freshness,
      diagnostics: snapshot.diagnostics
    )
  }
}

private final class TestLocalPortRequestIDs: @unchecked Sendable {
  private var ids: [LocalPortRequestID]
  private let lock = NSLock()

  init(_ ids: [String]) {
    self.ids = ids.map(LocalPortRequestID.init)
  }

  func next() -> LocalPortRequestID {
    lock.lock()
    defer { lock.unlock() }
    return ids.removeFirst()
  }
}

private final class InMemoryLocalPortTraceLineSink: @unchecked Sendable {
  private var storedLines: [String] = []
  private let lock = NSLock()

  func enqueue(_ line: String) {
    lock.lock()
    storedLines.append(line)
    lock.unlock()
  }

  var lines: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storedLines
  }
}

private extension LocalPortSnapshot {
  static func snapshot(
    requestID: LocalPortRequestID,
    generation: Int,
    status: LocalPortScanStatus,
    listeners: [LocalPortListener] = [],
    diagnostics: [LocalPortDiagnostic] = []
  ) -> LocalPortSnapshot {
    LocalPortSnapshot(
      requestID: requestID,
      generation: generation,
      status: status,
      scannedAt: Date(timeIntervalSince1970: 20),
      listeners: listeners,
      freshness: status == .ready || status == .empty || status == .partial
        ? LocalPortFreshness(refreshedAt: Date(timeIntervalSince1970: 20), staleAfter: 5)
        : nil,
      diagnostics: diagnostics
    )
  }
}

private extension LocalPortListener {
  static func listener(port: Int) -> LocalPortListener {
    LocalPortListener(
      port: port,
      endpoints: [LocalPortEndpoint(address: "127.0.0.1", scope: .loopback)],
      process: LocalPortProcessMetadata(pid: port, lsofCommandName: "server")
    )
  }
}
