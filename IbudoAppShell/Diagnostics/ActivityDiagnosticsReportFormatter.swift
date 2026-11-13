import Foundation
import IbudoCommands
import IbudoCore

public enum ActivityDiagnosticsReportFormatter {
  public struct Section {
    public let title: String
    public let lines: [String]
  }

  public static func format(_ report: ActivityDiagnosticsSnapshot) -> String {
    (["Ibudo diagnostics", "Captured: \(timestamp(report.capturedAt))"]
      + sections(report).map {
        "\n\($0.title)\n\($0.lines.joined(separator: "\n"))"
      }).joined(separator: "\n")
  }

  public static func sections(_ report: ActivityDiagnosticsSnapshot) -> [Section] {
    [
      Section(
        title: "Context and terminal",
        lines: ShellActionContextFormatter.format(report.context)
          .components(separatedBy: "\n")),
      Section(title: "Database", lines: database(report.database)),
      Section(title: "Recent failures", lines: failures(report.failures)),
      Section(title: "Owner recording", lines: ownerRecording(report.ownerRecording)),
      Section(title: "Services and writer", lines: services(report)),
      Section(title: "Restore", lines: restore(report.restore)),
      Section(title: "Remote lifecycle", lines: lifecycle(report.remoteLifecycle)),
    ]
  }

  private static func database(_ read: DiagnosticsRead<DatabaseDiagnosticsReport>) -> [String] {
    switch read {
    case .unknown: return ["Database: unknown"]
    case .failed: return ["Database: read failed"]
    case .available(let value):
      return [
        "Schema version: \(value.schemaVersion)", "Recovery: \(value.recoveryState.rawValue)",
        "Applied migrations: \(value.appliedMigrationVersions.map(String.init).joined(separator: ", "))",
        "Pending migrations: \(value.pendingMigrationVersions.map { $0.isEmpty ? "none" : $0.map(String.init).joined(separator: ", ") } ?? "unknown")",
      ]
        + value.rowCounts.keys.sorted().map { "\($0): \(value.rowCounts[$0] ?? 0) rows" }
    }
  }

  private static func failures(_ read: DiagnosticsRead<[FailedActivityDiagnosticsReport]>)
    -> [String]
  {
    switch read {
    case .unknown: return ["Recent failures: unknown"]
    case .failed: return ["Recent failures: read failed"]
    case .available(let values):
      guard !values.isEmpty else { return ["No recent failures."] }
      return values.prefix(FailedActivityDiagnosticsReport.maximumCount).map {
        "\(timestamp($0.occurredAt)) \($0.category.rawValue) \($0.severity.rawValue) \($0.status.rawValue) attention=\($0.attentionState.rawValue) code=\($0.diagnosticCode ?? "none")"
      }
    }
  }

  private static func ownerRecording(_ read: DiagnosticsRead<OwnerActivityRecordingHealth>)
    -> [String]
  {
    switch read {
    case .unknown: return ["Owner recording: unknown"]
    case .failed: return ["Owner recording: read failed"]
    case .available(let health):
      return [
        "Owner activity recording failures: \(health.failureCount)",
        "Owner pending events: \(health.pendingCount)",
        "Owner dropped events: \(health.droppedCount)",
        "Owner historical recording failure: \(health.lastFailure?.rawValue ?? "none")",
        "Owner trace write failures: \(health.traceFailureCount)",
      ]
    }
  }

  private static func services(_ report: ActivityDiagnosticsSnapshot) -> [String] {
    let value = report.services
    var lines = [
      "Workspaces: \(value.workspaceCount), tabs: \(value.tabCount)",
      "Terminals: \(counts(value.terminalStates))",
      "SSH processes: \(counts(value.sshProcessStates))",
      "SSH capabilities: \(counts(value.sshCapabilityStates))",
      "Remote bridges: \(counts(value.remoteBridgeStates))",
      "Registered tools: \(value.registeredToolCount)",
      "Connection generations present: \(value.connectionGenerationCount)",
      "Helper sessions present: \(value.helperSessionCount)",
      "File search: \(counts(value.fileSearchStates))",
      "Git: \(counts(value.gitStates))", "Ports: \(value.portsState?.rawValue ?? "unknown")",
      "Port listeners: \(value.portListenerCount), refresh pending: \(value.portsRefreshPending)",
    ]
    if let writer = report.writer {
      lines += [
        "Trace writer current state: \(writer.writeState.rawValue)",
        "Pending lines: \(writer.pendingLineCount), flush scheduled: \(writer.flushScheduled)",
        "Cumulative dropped lines: \(writer.cumulativeDroppedLineCount)",
        "Historical writer failure: \(writer.lastFailure?.rawValue ?? "none")",
      ]
    } else {
      lines.append("Trace writer: unknown")
    }
    return lines
  }

  private static func restore(_ value: ActivityDiagnosticsRestore?) -> [String] {
    guard let value else { return ["Restore: unknown"] }
    return [
      "Mode: \(value.mode.rawValue)",
      "Workspaces: \(value.workspaceCount), tabs: \(value.tabCount)",
      "Terminals: \(value.terminalCount), SSH terminals: \(value.sshTerminalCount)",
      "Warnings: \(value.warningCount)",
      "Warning reasons: \(value.warnings.map(\.rawValue).joined(separator: ", "))",
      "Restored SSH panes with live identity: \(value.sshPanesWithLiveIdentity)",
      "Restored SSH panes with registrations: \(value.sshPanesWithRegistrations)",
    ]
  }

  private static func lifecycle(_ values: [RemoteToolDiagnosticHistory.Entry]) -> [String] {
    guard !values.isEmpty else { return ["No remote lifecycle evidence recorded."] }
    return values.suffix(RemoteToolDiagnosticHistory.maximumCount).reversed().map {
      "\(timestamp($0.occurredAt)) \($0.operation.rawValue) \($0.result.rawValue) reason=\($0.reason?.rawValue ?? "none") tool=\($0.toolKind?.rawValue ?? "none") count=\($0.count.map(String.init) ?? "unknown") duration_ms=\($0.durationMilliseconds.map(String.init) ?? "unknown") active_generations=\($0.activeConnectionGenerationCount.map(String.init) ?? "unknown")"
    }
  }

  private static func counts<State: RawRepresentable>(_ values: [State: Int]) -> String
  where State.RawValue == String {
    values.isEmpty
      ? "none observed"
      : values.map { ($0.key.rawValue, $0.value) }
        .sorted { $0.0 < $1.0 }.map { "\($0.0)=\($0.1)" }.joined(separator: ", ")
  }

  private static func timestamp(_ date: Date) -> String {
    ISO8601DateFormatter().string(from: date)
  }
}
