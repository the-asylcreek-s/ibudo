import Foundation
import IbudoCore

public enum TerminalMetadataCWDDecision: Equatable, Sendable {
  case accepted(String)
  case ignored(reason: String)
}

public struct TerminalTitlePolicyContext: Equatable, Sendable {
  public var requestedCWD: String?
  public var reportedCWD: String?
  public var currentProgramTitle: String?

  public init(
    requestedCWD: String?,
    reportedCWD: String?,
    currentProgramTitle: String?
  ) {
    self.requestedCWD = requestedCWD
    self.reportedCWD = reportedCWD
    self.currentProgramTitle = currentProgramTitle
  }
}

public enum TerminalMetadataTitleDecision: Equatable, Sendable {
  case accepted(String)
  case ignored(reason: String)
}

public struct TerminalMetadataPolicy {
  private let fileManager: FileManager
  private let homeDirectory: String
  private let redaction: SensitiveDataRedaction

  public init(
    fileManager: FileManager = .default,
    homeDirectory: String = NSHomeDirectory(),
    redaction: SensitiveDataRedaction = SensitiveDataRedaction()
  ) {
    self.fileManager = fileManager
    self.homeDirectory = homeDirectory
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

  public func acceptTitle(
    _ rawValue: String,
    context: TerminalTitlePolicyContext
  ) -> TerminalMetadataTitleDecision {
    let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return .ignored(reason: "empty")
    }
    guard !pathLikeTitles(context: context).contains(trimmed) else {
      return .ignored(reason: "path")
    }

    let candidate = String(trimmed.prefix(TerminalTitleMetadata.maxTitleCharacters))
    guard candidate != context.currentProgramTitle else {
      return .ignored(reason: "unchanged")
    }

    return .accepted(candidate)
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

  private func pathLikeTitles(context: TerminalTitlePolicyContext) -> Set<String> {
    Set([context.requestedCWD, context.reportedCWD].compactMap { $0 }.flatMap { path in
      [path, homeRelative(path)]
    })
  }

  private func homeRelative(_ path: String) -> String {
    guard path == homeDirectory || path.hasPrefix(homeDirectory + "/") else {
      return path
    }

    if path == homeDirectory {
      return "~"
    }

    return "~/" + path.dropFirst(homeDirectory.count + 1)
  }
}
