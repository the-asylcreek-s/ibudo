import Foundation
import IbudoCore
import IbudoServices

enum ChangesPaneRuntimeDiagnosticPhase: String, Sendable, Equatable {
  case fileDelivery = "file_delivery"
  case acquisition
  case sharedStatus = "shared_status"
  case parsingFallback = "parsing_fallback"
  case refresh
  case fileAction = "file_action"
  case cleanup
}

extension GitChangesDiffSnapshot {
  var changesPaneDiagnosticCode: String {
    let fallbacks = document.files.compactMap(\.fallback)
    if fallbacks.contains(where: { fallback in
      if case .metadataOnly(reason: "parse_failed") = fallback { return true }
      if case .unavailable(reason: "parse_failed") = fallback { return true }
      return false
    }) {
      return "git_changes_diff_parse_failed"
    }
    if !fallbacks.isEmpty { return "git_changes_diff_fallback" }
    return "git_changes_diff_complete"
  }
}

enum ChangesPaneRuntimeDiagnosticResult: String, Sendable, Equatable {
  case started
  case succeeded
  case failed
  case cancelled
}

struct ChangesPaneRuntimeDiagnostic: Sendable, Equatable, CustomStringConvertible {
  let phase: ChangesPaneRuntimeDiagnosticPhase
  let result: ChangesPaneRuntimeDiagnosticResult
  let paneID: String
  let repositoryIdentity: String
  let sourceMode: ChangesPaneDiffMode
  let requestID: String?
  let documentID: String?
  let generation: Int
  let operationFamily: GitOperationFamily?
  let diagnosticCode: String?
  let fileIdentity: String?

  init(
    phase: ChangesPaneRuntimeDiagnosticPhase,
    result: ChangesPaneRuntimeDiagnosticResult,
    paneID: PaneContentID,
    repoRoot: String,
    sourceMode: ChangesPaneDiffMode,
    requestID: GitRequestID?,
    documentID: String?,
    generation: Int,
    operationFamily: GitOperationFamily? = nil,
    diagnosticCode: String? = nil,
    fileIdentity: String? = nil
  ) {
    self.phase = phase
    self.result = result
    self.paneID = paneID.rawValue
    repositoryIdentity = Self.repositoryIdentity(for: repoRoot)
    self.sourceMode = sourceMode
    self.requestID = requestID?.rawValue
    self.documentID = documentID
    self.generation = generation
    self.operationFamily = operationFamily
    self.diagnosticCode = diagnosticCode
    self.fileIdentity = fileIdentity
  }

  var description: String {
    [
      phase.rawValue, result.rawValue, paneID, repositoryIdentity, sourceMode.rawValue,
      requestID ?? "", documentID ?? "", String(generation), operationFamily?.rawValue ?? "",
      diagnosticCode ?? "",
    ].joined(separator: "|")
  }

  static func repositoryIdentity(for repoRoot: String) -> String {
    let bytes = GitRepositoryPath.canonicalRoot(repoRoot).utf8
    let hash = bytes.reduce(UInt64(14_695_981_039_346_656_037)) { value, byte in
      (value ^ UInt64(byte)) &* 1_099_511_628_211
    }
    return String(hash, radix: 16)
  }
}
