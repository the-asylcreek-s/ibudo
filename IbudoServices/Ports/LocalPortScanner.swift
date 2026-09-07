import Foundation
import IbudoCore

public final class LocalPortScanner: Sendable {
  public static let defaultTimeout: TimeInterval = 5
  public static let stdoutLimit = 1_048_576
  public static let stderrLimit = 65_536
  public static let staleAfter: TimeInterval = 5

  private let processRunner: any LocalPortProcessRunning
  private let now: @Sendable () -> Date

  public init(
    processRunner: any LocalPortProcessRunning = LocalPortFoundationProcessRunner(),
    now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.processRunner = processRunner
    self.now = now
  }

  public func scan(
    requestID: LocalPortRequestID? = nil,
    generation: Int = 0
  ) async -> LocalPortSnapshot {
    let scannedAt = now()
    let lsofResult = await runOffMainActor(lsofInvocation())
    return await snapshot(
      from: lsofResult,
      requestID: requestID,
      generation: generation,
      scannedAt: scannedAt
    )
  }

  private func snapshot(
    from lsofResult: LocalPortProcessResult,
    requestID: LocalPortRequestID?,
    generation: Int,
    scannedAt: Date
  ) async -> LocalPortSnapshot {
    if let failure = classifiedFailure(lsofResult, commandLabel: "lsof") {
      if lsofResult.exitCode != 0,
        lsofResult.stdout.isEmpty,
        !hasActionableStderr(lsofResult.stderr),
        lsofResult.unavailable == false,
        lsofResult.spawnFailed == false,
        lsofResult.timedOut == false,
        lsofResult.cancelled == false,
        lsofResult.stdoutLimitExceeded == false,
        lsofResult.stderrLimitExceeded == false
      {
        return emptySnapshot(requestID: requestID, generation: generation, scannedAt: scannedAt)
      }
      return failureSnapshot(
        requestID: requestID,
        generation: generation,
        scannedAt: scannedAt,
        status: failure.status,
        diagnostic: failure.diagnostic
      )
    }

    guard !lsofResult.stdout.isEmpty else {
      return emptySnapshot(requestID: requestID, generation: generation, scannedAt: scannedAt)
    }

    let listeners: [LocalPortListener]
    switch LocalPortLsofParser.parse(lsofResult.stdout) {
    case .success(let parsedListeners):
      listeners = parsedListeners
    case .failure(let error):
      return failureSnapshot(
        requestID: requestID,
        generation: generation,
        scannedAt: scannedAt,
        status: .failed,
        diagnostic: LocalPortDiagnostic(code: .portsScanParseFailed, message: error.message)
      )
    }

    guard !listeners.isEmpty else {
      return emptySnapshot(requestID: requestID, generation: generation, scannedAt: scannedAt)
    }

    let enrichment = await metadataEnrichment(for: listeners)
    if let cancellation = enrichment.diagnostics.first(where: { $0.code == .portsScanCancelled }) {
      return failureSnapshot(
        requestID: requestID,
        generation: generation,
        scannedAt: scannedAt,
        status: .cancelled,
        diagnostic: cancellation
      )
    }
    let status: LocalPortScanStatus = enrichment.diagnostics.isEmpty ? .ready : .partial
    return successSnapshot(
      listeners: enrichment.listeners,
      diagnostics: enrichment.diagnostics,
      status: status,
      requestID: requestID,
      generation: generation,
      scannedAt: scannedAt
    )
  }

  private func metadataEnrichment(for listeners: [LocalPortListener]) async -> LocalPortMetadataEnrichment {
    let pids = Array(Set(listeners.compactMap(\.process.pid)).sorted().prefix(LocalPortContractLimits.maxListCount))
    guard !pids.isEmpty else {
      return LocalPortMetadataEnrichment(listeners: listeners, diagnostics: [])
    }

    let psResult = await runOffMainActor(psInvocation(pids: pids))
    if let failure = classifiedFailure(psResult, commandLabel: "ps") {
      if failure.status == .cancelled {
        return LocalPortMetadataEnrichment(listeners: [], diagnostics: [failure.diagnostic])
      }
      return LocalPortMetadataEnricher.enrich(
        listeners,
        psOutput: nil,
        psFailureMessage: failure.diagnostic.message
      )
    }

    guard psResult.exitCode == 0 else {
      return LocalPortMetadataEnricher.enrich(
        listeners,
        psOutput: nil,
        psFailureMessage: processMessage(psResult, fallback: "ps exited \(psResult.exitCode)")
      )
    }

    return LocalPortMetadataEnricher.enrich(listeners, psOutput: psResult.stdout)
  }

  private func runOffMainActor(_ invocation: LocalPortProcessInvocation) async -> LocalPortProcessResult {
    let task = Task.detached(priority: .utility) {
      await self.processRunner.run(invocation)
    }
    return await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private func classifiedFailure(
    _ result: LocalPortProcessResult,
    commandLabel: String
  ) -> (status: LocalPortScanStatus, diagnostic: LocalPortDiagnostic)? {
    if result.cancelled {
      return (.cancelled, diagnostic(.portsScanCancelled, result, fallback: "\(commandLabel) cancelled"))
    }
    if result.timedOut {
      return (.failed, diagnostic(.portsScanTimeout, result, fallback: "\(commandLabel) timed out"))
    }
    if result.unavailable {
      return (.unavailable, diagnostic(.portsScanUnavailable, result, fallback: "\(commandLabel) unavailable"))
    }
    if result.spawnFailed {
      return (.failed, diagnostic(.portsScanSpawnFailed, result, fallback: "\(commandLabel) failed to start"))
    }
    if result.stdoutLimitExceeded {
      return (.failed, LocalPortDiagnostic(code: .portsScanOutputLimit, message: "\(commandLabel) stdout exceeded output limit"))
    }
    if result.stderrLimitExceeded {
      return (.failed, LocalPortDiagnostic(code: .portsScanOutputLimit, message: "\(commandLabel) stderr exceeded output limit"))
    }
    if result.exitCode != 0 {
      return (.failed, diagnostic(.portsScanCommandFailed, result, fallback: "\(commandLabel) exited \(result.exitCode)"))
    }
    return nil
  }

  private func diagnostic(
    _ code: LocalPortDiagnosticCode,
    _ result: LocalPortProcessResult,
    fallback: String
  ) -> LocalPortDiagnostic {
    LocalPortDiagnostic(code: code, message: processMessage(result, fallback: fallback))
  }

  private func processMessage(_ result: LocalPortProcessResult, fallback: String) -> String {
    let stderr = String(data: result.stderr, encoding: .utf8)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let stdout = String(data: result.stdout, encoding: .utf8)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let candidates: [String?] = [stderr, stdout, fallback]
    let message = candidates.compactMap { value -> String? in
      guard let value, !value.isEmpty else {
        return nil
      }
      return value
    }.first
    return LocalPortProcessMetadata.boundedRedactedSummary(message) ?? fallback
  }

  private func hasActionableStderr(_ stderr: Data) -> Bool {
    guard let value = String(data: stderr, encoding: .utf8) else {
      return !stderr.isEmpty
    }
    return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func emptySnapshot(
    requestID: LocalPortRequestID?,
    generation: Int,
    scannedAt: Date
  ) -> LocalPortSnapshot {
    LocalPortSnapshot(
      requestID: requestID,
      generation: generation,
      status: .empty,
      scannedAt: scannedAt,
      listeners: [],
      freshness: LocalPortFreshness(refreshedAt: scannedAt, staleAfter: Self.staleAfter),
      diagnostics: []
    )
  }

  private func failureSnapshot(
    requestID: LocalPortRequestID?,
    generation: Int,
    scannedAt: Date,
    status: LocalPortScanStatus,
    diagnostic: LocalPortDiagnostic
  ) -> LocalPortSnapshot {
    LocalPortSnapshot(
      requestID: requestID,
      generation: generation,
      status: status,
      scannedAt: scannedAt,
      listeners: [],
      freshness: nil,
      diagnostics: [diagnostic]
    )
  }

  private func successSnapshot(
    listeners: [LocalPortListener],
    diagnostics: [LocalPortDiagnostic],
    status: LocalPortScanStatus,
    requestID: LocalPortRequestID?,
    generation: Int,
    scannedAt: Date
  ) -> LocalPortSnapshot {
    let freshness = LocalPortFreshness(refreshedAt: scannedAt, staleAfter: Self.staleAfter)
    return LocalPortSnapshot(
      requestID: requestID,
      generation: generation,
      status: status,
      scannedAt: scannedAt,
      listeners: listeners.map { listener in
        LocalPortListener(
          transport: listener.transport,
          port: listener.port,
          endpoints: listener.endpoints,
          process: listener.process,
          firstSeenAt: listener.firstSeenAt ?? scannedAt,
          lastSeenAt: scannedAt,
          freshness: freshness
        )
      },
      freshness: freshness,
      diagnostics: diagnostics
    )
  }

  private func lsofInvocation() -> LocalPortProcessInvocation {
    LocalPortProcessInvocation(
      executablePath: "/usr/sbin/lsof",
      arguments: ["-b", "-w", "-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcnt"],
      timeout: Self.defaultTimeout,
      stdoutLimit: Self.stdoutLimit,
      stderrLimit: Self.stderrLimit
    )
  }

  private func psInvocation(pids: [Int]) -> LocalPortProcessInvocation {
    LocalPortProcessInvocation(
      executablePath: "/bin/ps",
      arguments: ["-p", pids.map(String.init).joined(separator: ","), "-o", "pid=", "-o", "comm=", "-o", "command="],
      timeout: Self.defaultTimeout,
      stdoutLimit: Self.stdoutLimit,
      stderrLimit: Self.stderrLimit
    )
  }
}
