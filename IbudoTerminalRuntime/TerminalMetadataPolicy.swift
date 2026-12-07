import Foundation
import IbudoCore

public enum TerminalMetadataCWDDecision: Equatable, Sendable {
  case accepted(String)
  case ignored(reason: String)
}

public struct TerminalMetadataPolicy {
  private let fileManager: FileManager
  private let redaction: SensitiveDataRedaction

  public init(
    fileManager: FileManager = .default,
    redaction: SensitiveDataRedaction = SensitiveDataRedaction()
  ) {
    self.fileManager = fileManager
    self.redaction = redaction
  }

  public func acceptWorkingDirectory(_ rawValue: String) -> TerminalMetadataCWDDecision {
    let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return .ignored(reason: "empty")
    }
    guard !isRemotePath(trimmed) else {
      return .ignored(reason: "remote")
    }
    guard trimmed.hasPrefix("/") else {
      return .ignored(reason: "relative")
    }

    var isDirectory = ObjCBool(false)
    guard fileManager.fileExists(atPath: trimmed, isDirectory: &isDirectory) else {
      return .ignored(reason: "missing")
    }
    guard isDirectory.boolValue else {
      return .ignored(reason: "not_directory")
    }

    return .accepted(trimmed)
  }

  public func normalizeProgress(
    state: TerminalMetadataProgressState,
    percent: Int?,
    updatedAt: Date = Date()
  ) -> TerminalProgressMetadata {
    switch state {
    case .set:
      return TerminalProgressMetadata(state: state, percent: percent, updatedAt: updatedAt)
    case .none, .indeterminate, .paused, .error:
      return TerminalProgressMetadata(state: state, percent: nil, updatedAt: updatedAt)
    }
  }

  public func sanitizeNotificationText(_ value: String) -> String {
    redaction.sanitizeNotificationText(
      value.trimmingCharacters(in: .whitespacesAndNewlines),
      maxLength: TerminalNotificationMetadata.maxSummaryCharacters
    )
  }

  private func isRemotePath(_ value: String) -> Bool {
    value.contains("://") || value.hasPrefix("ssh:")
  }
}
