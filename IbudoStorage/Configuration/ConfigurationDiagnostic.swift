import Foundation
import IbudoCore

public struct ConfigurationDiagnostic: Equatable, Sendable {
  public let domain: DiagnosticDomain
  public let severity: DiagnosticSeverity
  public let recovery: RecoveryKind
  public let sourcePath: String
  public let location: String?
  public let summary: String

  public init(
    domain: DiagnosticDomain,
    severity: DiagnosticSeverity,
    recovery: RecoveryKind,
    sourcePath: String,
    location: String?,
    summary: String
  ) {
    self.domain = domain
    self.severity = severity
    self.recovery = recovery
    self.sourcePath = sourcePath
    self.location = location
    self.summary = summary
  }
}
