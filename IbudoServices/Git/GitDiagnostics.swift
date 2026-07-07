import Foundation
import IbudoCore
import IbudoDiagnostics

public struct GitDiagnostics: Sendable {
  private let externalOperationRecorder: ExternalOperationTraceRecorder

  public init(traceRecorder: RuntimeTraceRecorder) {
    self.externalOperationRecorder = ExternalOperationTraceRecorder(traceRecorder: traceRecorder)
  }

  public init(externalOperationRecorder: ExternalOperationTraceRecorder) {
    self.externalOperationRecorder = externalOperationRecorder
  }

  public func recordCommandFailure(
    _ error: GitContractError,
    parent: RuntimeTraceContext? = nil
  ) {
    let operationFamily = error.operationFamily ?? .refresh
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "git.error_code": .string(error.code.rawValue),
      "git.operation_family": .string(operationFamily.rawValue),
      "git.retry_suitability": .string(error.retrySuitability.rawValue),
    ]
    if let commandSummary = GitDiagnosticText.commandSummary(error.redactedCommandSummary) {
      attributes["git.command_summary"] = .string(commandSummary)
    }

    externalOperationRecorder.recordFailure(
      operation: "git.\(operationFamily.rawValue)",
      category: .git,
      scopeID: GitDiagnosticText.scopeID(for: error),
      diagnosticCode: error.diagnosticCode,
      message: GitDiagnosticText.domainMessage(error.message),
      parent: parent,
      additionalAttributes: attributes
    )
  }
}

public enum GitDiagnosticText {
  public static func domainMessage(_ message: String) -> String {
    redaction.sanitizeNotificationText(message, maxLength: GitContractError.maxMessageLength)
  }

  public static func commandSummary(_ summary: String?) -> String? {
    guard let summary else { return nil }
    if let gitSummary = gitCommandSummary(from: summary) {
      return gitSummary
    }
    return redact(summary, maxLength: GitCommandResult.maxPreviewLength)
  }

  public static func commandSummary(
    repoRoot: String,
    arguments: [String],
    secrets: [String]
  ) -> String {
    let family = commandFamily(in: arguments) ?? "unknown"
    let scope = repoScope(from: repoRoot)
    return commandText("git \(family) repo=\(scope)", secrets: secrets, maxLength: GitCommandResult.maxPreviewLength)
  }

  public static func commandPreview(_ preview: String) -> String {
    redact(preview, maxLength: GitCommandResult.maxPreviewLength)
  }

  public static func commandText(
    _ text: String,
    secrets: [String],
    maxLength: Int
  ) -> String {
    let explicitSecretRedacted = secrets.reduce(text) { partial, secret in
      secret.isEmpty ? partial : partial.replacingOccurrences(of: secret, with: redaction.replacement)
    }
    return redact(explicitSecretRedacted, maxLength: maxLength)
  }

  public static func scopeID(for error: GitContractError) -> String {
    repoScope(from: error.repoRoot ?? error.originalPath)
  }

  private static func redact(_ text: String, maxLength: Int) -> String {
    redaction.sanitizeNotificationText(text, maxLength: maxLength)
  }

  private static func gitCommandSummary(from text: String) -> String? {
    let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
    guard tokens.first == "git", tokens.dropFirst().first != "operation" else {
      return nil
    }
    let repoRoot = repoRoot(in: tokens)
    let repoLabel = repoLabel(in: tokens)
    let family = commandFamily(in: Array(tokens.dropFirst()))
    guard repoRoot != nil || repoLabel != nil || family != nil else {
      return nil
    }

    let scopeSegment = (repoLabel ?? repoRoot.map(repoScope(from:))).map { " repo=\($0)" } ?? ""
    return redact("git \(family ?? "unknown")\(scopeSegment)", maxLength: GitCommandResult.maxPreviewLength)
  }

  private static func repoRoot(in tokens: [String]) -> String? {
    guard let index = tokens.firstIndex(of: "-C") else {
      return nil
    }
    let pathIndex = tokens.index(after: index)
    guard pathIndex < tokens.endIndex else {
      return nil
    }
    return tokens[pathIndex]
  }

  private static func repoLabel(in tokens: [String]) -> String? {
    guard let token = tokens.first(where: { $0.hasPrefix("repo=") }) else {
      return nil
    }
    return repoScope(from: String(token.dropFirst("repo=".count)))
  }

  private static func commandFamily(in arguments: [String]) -> String? {
    var skipNext = false
    for argument in arguments {
      if skipNext {
        skipNext = false
        continue
      }
      if argument == "-C" || argument == "-c" {
        skipNext = true
        continue
      }
      if argument.hasPrefix("-") {
        continue
      }
      return redaction.sanitizeNotificationText(argument, maxLength: 80)
    }
    return nil
  }

  private static func repoScope(from path: String?) -> String {
    guard let path, path.isEmpty == false else {
      return "unknown"
    }
    let component = URL(fileURLWithPath: path).lastPathComponent
    let scope = component.isEmpty ? "root" : component
    return redaction.sanitizeNotificationText(scope, maxLength: 80)
  }

  private static let redaction = SensitiveDataRedaction()
}
