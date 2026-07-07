import Foundation
import IbudoCore

public enum LocalPortMetadataEnricher {
  public static func enrich(
    _ listeners: [LocalPortListener],
    psOutput: Data?,
    psFailureMessage: String? = nil
  ) -> LocalPortMetadataEnrichment {
    if let psFailureMessage {
      return LocalPortMetadataEnrichment(
        listeners: listeners.map { listener in
          enriched(listener, metadata: nil, fallbackQuality: .partial)
        },
        diagnostics: [partialDiagnostic(psFailureMessage)]
      )
    }

    guard let psOutput else {
      return LocalPortMetadataEnrichment(
        listeners: listeners.map { enriched($0, metadata: nil, fallbackQuality: .partial) },
        diagnostics: [partialDiagnostic("ps metadata unavailable")]
      )
    }

    switch LocalPortPSParser.parse(psOutput) {
    case .success(let metadataByPID):
      return LocalPortMetadataEnrichment(
        listeners: listeners.map { listener in
          enriched(
            listener,
            metadata: listener.process.pid.flatMap { metadataByPID[$0] },
            fallbackQuality: .partial
          )
        },
        diagnostics: []
      )
    case .failure(let error):
      return LocalPortMetadataEnrichment(
        listeners: listeners.map { enriched($0, metadata: nil, fallbackQuality: .partial) },
        diagnostics: [partialDiagnostic(error.message)]
      )
    }
  }

  private static func enriched(
    _ listener: LocalPortListener,
    metadata: LocalPortPSMetadata?,
    fallbackQuality: LocalPortMetadataQuality
  ) -> LocalPortListener {
    let process = LocalPortProcessMetadata(
      pid: listener.process.pid,
      lsofCommandName: listener.process.lsofCommandName,
      executableLabel: metadata?.executableLabel ?? listener.process.executableLabel,
      commandSummary: metadata?.commandSummary ?? listener.process.commandSummary,
      quality: metadata == nil ? resolvedFallbackQuality(for: listener, default: fallbackQuality) : .complete
    )

    return LocalPortListener(
      transport: listener.transport,
      port: listener.port,
      endpoints: listener.endpoints,
      process: process,
      firstSeenAt: listener.firstSeenAt,
      lastSeenAt: listener.lastSeenAt,
      freshness: listener.freshness
    )
  }

  private static func resolvedFallbackQuality(
    for listener: LocalPortListener,
    default fallbackQuality: LocalPortMetadataQuality
  ) -> LocalPortMetadataQuality {
    guard listener.process.pid == nil,
      listener.process.lsofCommandName == nil,
      listener.process.executableLabel == nil,
      listener.process.commandSummary == nil
    else {
      return fallbackQuality
    }
    return .unavailable
  }

  private static func partialDiagnostic(_ message: String) -> LocalPortDiagnostic {
    LocalPortDiagnostic(
      code: .portsMetadataPartial,
      message: LocalPortProcessMetadata.boundedRedactedSummary(message)
    )
  }
}

public struct LocalPortMetadataEnrichment: Equatable {
  public let listeners: [LocalPortListener]
  public let diagnostics: [LocalPortDiagnostic]

  public init(listeners: [LocalPortListener], diagnostics: [LocalPortDiagnostic]) {
    self.listeners = listeners
    self.diagnostics = diagnostics
  }
}

public enum LocalPortPSParser {
  public static func parse(_ data: Data) -> Result<[Int: LocalPortPSMetadata], LocalPortPSParseError> {
    guard let output = String(data: data, encoding: .utf8) else {
      return .failure(LocalPortPSParseError(message: "ps output is not valid UTF-8."))
    }

    var metadataByPID: [Int: LocalPortPSMetadata] = [:]
    for line in output.split(whereSeparator: \.isNewline).map(String.init) {
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard trimmed.isEmpty == false else {
        continue
      }

      let fields = trimmed.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true).map(String.init)
      guard fields.count == 3, let pid = Int(fields[0]), pid > 0 else {
        return .failure(LocalPortPSParseError(message: "ps metadata row is malformed."))
      }

      metadataByPID[pid] = LocalPortPSMetadata(
        pid: pid,
        executableLabel: executableLabel(from: fields[1]),
        commandSummary: fields[2]
      )
    }

    return .success(metadataByPID)
  }

  private static func executableLabel(from comm: String) -> String? {
    let trimmed = comm.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.isEmpty == false else {
      return nil
    }
    return URL(fileURLWithPath: trimmed).lastPathComponent
  }
}

public struct LocalPortPSMetadata: Equatable {
  public let pid: Int
  public let executableLabel: String?
  public let commandSummary: String?

  public init(pid: Int, executableLabel: String?, commandSummary: String?) {
    self.pid = pid
    self.executableLabel = executableLabel
    self.commandSummary = LocalPortProcessMetadata.boundedRedactedSummary(commandSummary)
  }
}

public struct LocalPortPSParseError: Error, Equatable, CustomStringConvertible {
  public let message: String

  public var description: String {
    message
  }

  public init(message: String) {
    self.message = message
  }
}
