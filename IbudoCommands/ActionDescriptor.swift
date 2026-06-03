import Foundation
import IbudoCore

public enum ActionCategory: String, CaseIterable, Sendable {
  case commandPalette = "Command Palette"
  case settings = "Settings"
  case pane = "Pane"
  case terminal = "Terminal"
  case git = "Git"
  case diagnostics = "Diagnostics"
  case system = "System"
}

public enum ActionContext: String, CaseIterable, Sendable {
  case workspace = "Workspace"
  case workspaceTab = "WorkspaceTab"
  case terminalPane = "TerminalPane"
  case sshPane = "SshPane"
  case filePreviewPane = "FilePreviewPane"
  case changesPane = "ChangesPane"
  case gitPanel = "GitPanel"
  case fileTreePanel = "FileTreePanel"
  case snippetsPanel = "SnippetsPanel"
  case composer = "Composer"
  case settings = "Settings"
  case commandPalette = "CommandPalette"
}

public struct ActionPayloadSchema: Equatable, Sendable {
  public let fields: [String: ActionPayloadField]
  public let allowsUnknownFields: Bool

  public init(fields: [String: ActionPayloadField], allowsUnknownFields: Bool = false) {
    self.fields = fields
    self.allowsUnknownFields = allowsUnknownFields
  }

  public static let empty = ActionPayloadSchema(fields: [:])
}

public struct ActionPayloadField: Equatable, Sendable {
  public let valueType: ActionPayloadValueType
  public let isRequired: Bool

  public init(_ valueType: ActionPayloadValueType, required: Bool = true) {
    self.valueType = valueType
    self.isRequired = required
  }
}

public enum ActionPayloadValueType: Equatable, Sendable {
  case string
  case number
  case bool
  case null
}

public struct ActionSideEffects: OptionSet, Sendable {
  public let rawValue: Int

  public init(rawValue: Int) {
    self.rawValue = rawValue
  }

  public static let mutatesSession = ActionSideEffects(rawValue: 1 << 0)
  public static let mutatesConfig = ActionSideEffects(rawValue: 1 << 1)
  public static let mutatesExternalState = ActionSideEffects(rawValue: 1 << 2)
}

public enum ActionAvailability: Equatable, Sendable {
  case available
  case unavailable(ActionUnavailable)
  case hidden(ActionUnavailable)
}

public struct ActionUnavailable: Equatable, Sendable {
  public let reason: String
  public let diagnosticCode: String

  public init(reason: String, diagnosticCode: String) {
    self.reason = reason
    self.diagnosticCode = diagnosticCode
  }
}

public struct ActionDispatchReceipt: Equatable, Sendable {
  public let actionID: ActionID

  public init(actionID: ActionID) {
    self.actionID = actionID
  }
}

public struct ActionDispatchDiagnostic: Equatable, Sendable {
  public let actionID: ActionID
  public let domain: DiagnosticDomain
  public let severity: DiagnosticSeverity
  public let recovery: RecoveryKind
  public let message: String
  public let diagnosticCode: String

  public init(
    actionID: ActionID,
    domain: DiagnosticDomain,
    severity: DiagnosticSeverity,
    recovery: RecoveryKind,
    message: String,
    diagnosticCode: String
  ) {
    self.actionID = actionID
    self.domain = domain
    self.severity = severity
    self.recovery = recovery
    self.message = message
    self.diagnosticCode = diagnosticCode
  }
}

public struct ActionDispatchFailure: Equatable, Sendable {
  public let message: String
  public let diagnostic: ActionDispatchDiagnostic

  public init(message: String, diagnostic: ActionDispatchDiagnostic) {
    self.message = message
    self.diagnostic = diagnostic
  }
}

public struct ActionConfirmationPrompt: Equatable, Sendable {
  public let title: String
  public let message: String
  public let destructive: Bool

  public init(title: String, message: String, destructive: Bool) {
    self.title = title
    self.message = message
    self.destructive = destructive
  }
}

public enum ActionDispatchResult: Equatable, Sendable {
  case succeeded(ActionDispatchReceipt)
  case unavailable(ActionUnavailable)
  case requiresConfirmation(ActionConfirmationPrompt)
  case failed(ActionDispatchFailure)
}

public typealias ActionAvailabilityEvaluator = @Sendable (ActionContextSnapshot) -> ActionAvailability
public typealias ActionHandler = @Sendable (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult

public struct ActionDescriptor: Sendable {
  public let id: ActionID
  public let title: String
  public let category: ActionCategory
  public let context: ActionContext
  public let payloadSchema: ActionPayloadSchema
  public let sideEffects: ActionSideEffects
  public let requiresConfirmation: Bool
  public let confirmationPrompt: ActionConfirmationPrompt?
  public let recordsActivity: Bool
  public let availability: ActionAvailabilityEvaluator
  public let handler: ActionHandler

  public init(
    id: ActionID,
    title: String,
    category: ActionCategory,
    context: ActionContext,
    payloadSchema: ActionPayloadSchema,
    sideEffects: ActionSideEffects,
    requiresConfirmation: Bool,
    confirmationPrompt: ActionConfirmationPrompt? = nil,
    recordsActivity: Bool,
    availability: @escaping ActionAvailabilityEvaluator,
    handler: @escaping ActionHandler
  ) {
    self.id = id
    self.title = title
    self.category = category
    self.context = context
    self.payloadSchema = payloadSchema
    self.sideEffects = sideEffects
    self.requiresConfirmation = requiresConfirmation
    self.confirmationPrompt = confirmationPrompt
    self.recordsActivity = recordsActivity
    self.availability = availability
    self.handler = handler
  }
}
