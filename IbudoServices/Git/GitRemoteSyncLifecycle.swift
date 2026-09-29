import Foundation
import IbudoCore

public struct GitRemoteSyncLifecycleEvent: Sendable {
  public enum Phase: String, Sendable {
    case preflightStarted = "preflight_started"
    case preflightCompleted = "preflight_completed"
    case preflightRejected = "preflight_rejected"
    case commandStarted = "command_started"
    case commandCompleted = "command_completed"
    case commandFailed = "command_failed"
    case reconciliationStarted = "reconciliation_started"
    case reconciliationCompleted = "reconciliation_completed"
    case operationCompleted = "operation_completed"
  }

  public enum Command: String, Sendable {
    case observation, fetch, pull, push, readback
  }

  public enum ProcessOutcome: String, Sendable {
    case succeeded, failed, cancelled
    case timedOut = "timed_out"
  }

  public let phase: Phase
  public let startedAt: Date
  public let command: Command?
  public let commandStartDisposition: GitRemoteSyncCommandStartDisposition?
  public let processOutcome: ProcessOutcome?
  public let outcome: GitRemoteSyncOutcome?
  public let diagnosticCode: String?

  public init(
    phase: Phase, startedAt: Date = Date(), command: Command? = nil,
    commandStartDisposition: GitRemoteSyncCommandStartDisposition? = nil,
    processOutcome: ProcessOutcome? = nil, outcome: GitRemoteSyncOutcome? = nil,
    diagnosticCode: String? = nil
  ) {
    self.phase = phase
    self.startedAt = startedAt
    self.command = command
    self.commandStartDisposition = commandStartDisposition
    self.processOutcome = processOutcome
    self.outcome = outcome
    self.diagnosticCode = diagnosticCode
  }
}

public typealias GitRemoteSyncLifecycleObserver = @Sendable (GitRemoteSyncLifecycleEvent) -> Void

struct GitRemoteSyncLifecycle: Sendable {
  let observer: GitRemoteSyncLifecycleObserver?

  func emit(
    _ phase: GitRemoteSyncLifecycleEvent.Phase, since startedAt: Date = Date(),
    result: GitRemoteSyncServiceResult? = nil
  ) {
    observer?(
      .init(
        phase: phase, startedAt: startedAt,
        commandStartDisposition: result?.commandStartDisposition
          ?? (phase == .reconciliationStarted ? .started : .notStarted),
        outcome: result?.outcome, diagnosticCode: result?.diagnosticCode))
  }

  func commandStarted(_ command: GitRemoteSyncLifecycleEvent.Command) {
    observer?(.init(phase: .commandStarted, command: command, commandStartDisposition: .started))
  }

  func commandCompleted(
    _ command: GitRemoteSyncLifecycleEvent.Command, since startedAt: Date,
    result: GitCommandResult
  ) {
    let outcome: GitRemoteSyncLifecycleEvent.ProcessOutcome =
      result.cancelled
      ? .cancelled : result.timedOut ? .timedOut : result.succeeded ? .succeeded : .failed
    observer?(
      .init(
        phase: result.succeeded ? .commandCompleted : .commandFailed,
        startedAt: startedAt, command: command,
        commandStartDisposition: result.didStart ? .started : result.outcomeUncertain ? .possiblyDispatched : .notStarted,
        processOutcome: outcome,
        diagnosticCode: result.outcomeUncertain ? "git_remote_outcome_uncertain" : result.didStart
          ? "git_remote_process_\(outcome.rawValue)" : "git_remote_process_not_started"))
  }
}
