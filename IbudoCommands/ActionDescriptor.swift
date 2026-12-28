import Foundation
import IbudoCore

public enum ActionCategory: String, CaseIterable, Sendable {
  case commandPalette = "Command Palette"
  case settings = "Settings"
  case workspace = "Workspace"
  case workspaceTab = "Tab"
  case composer = "Composer"
  case pane = "Pane"
  case terminal = "Terminal"
  case ssh = "SSH"
  case browser = "Browser"
  case filePreview = "File Preview"
  case fileTree = "Files"
  case snippets = "Snippets"
  case git = "Git"
  case diagnostics = "Diagnostics"
  case system = "System"
}

public typealias ActionContext = KeymapContext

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
  case scalar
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
  /// The user has been told or can see why, so the palette does not say it again.
  public var isAlreadyTold = false

  public var isRemoteWorkspaceRefusal: Bool {
    switch diagnosticCode {
    case "remote_workspace_offline", "remote_workspace_unsupported",
      "remote_workspace_update_required", "remote_workspace_git_unavailable",
      "workspace_panel_unavailable", "workspace_files_unavailable":
      true
    default:
      false
    }
  }

  public init(reason: String, diagnosticCode: String) {
    self.reason = reason
    self.diagnosticCode = diagnosticCode
  }
}

public struct ActionDispatchReceipt: Equatable, Sendable {
  public let actionID: ActionID

  public let details: [String: LocalControlJSONValue]

  public init(actionID: ActionID, details: [String: LocalControlJSONValue] = [:]) {
    self.actionID = actionID
    self.details = details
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
  /// As on `ActionUnavailable`.
  public var isAlreadyTold = false

  public init(message: String, diagnostic: ActionDispatchDiagnostic) {
    self.message = message
    self.diagnostic = diagnostic
  }
}

public enum ActionDispatchResult: Equatable, Sendable {
  case succeeded(ActionDispatchReceipt)
  case unavailable(ActionUnavailable)
  case requiresConfirmation(ActionConfirmationPrompt)
  case failed(ActionDispatchFailure)
}

public typealias ActionAvailabilityEvaluator =
  @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability
public typealias ActionHandler =
  @Sendable (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) ->
  ActionDispatchResult
public typealias ActionDispatchOperation = @MainActor @Sendable () -> ActionDispatchResult
public typealias ActionDispatchExecutor =
  @MainActor @Sendable (@escaping ActionDispatchOperation) -> ActionDispatchResult
public typealias AsyncActionHandler =
  @MainActor @Sendable (
    ActionRequest,
    ActionContextSnapshot,
    ActionDispatchConfirmation,
    ActionDispatchExecutor
  ) async throws -> ActionDispatchResult

/// One extra way to run an action, offered in the palette's ⌘K menu on the action's row.
public struct ActionPaletteVariant: Sendable, Equatable {
  public let title: String
  public let request: ActionRequest

  public init(title: String, request: ActionRequest) {
    self.title = title
    self.request = request
  }
}

public struct ActionPaletteOptions: Sendable, Equatable {
  /// Set when the plain action cannot run until a variant is chosen; the row shows it instead.
  public let primaryDisabledReason: String?
  public let variants: [ActionPaletteVariant]

  public static let none = ActionPaletteOptions(primaryDisabledReason: nil, variants: [])

  public init(primaryDisabledReason: String?, variants: [ActionPaletteVariant]) {
    self.primaryDisabledReason = primaryDisabledReason
    self.variants = variants
  }
}

public struct ActionDescriptor: Sendable {
  public let id: ActionID
  public let title: String
  /// Extra words the palette matches, for names a user might type that the title does not use.
  public let keywords: [String]
  public let category: ActionCategory
  public let context: ActionContext
  public let payloadSchema: ActionPayloadSchema
  public let sideEffects: ActionSideEffects
  public let requiresConfirmation: Bool
  public let confirmationPrompt: ActionConfirmationPrompt?
  public let recordsActivity: Bool
  public let handlesUnavailableAsyncDispatch: Bool
  public let availability: ActionAvailabilityEvaluator
  /// Extra ⌘K entries for this action's palette row. Nil for actions with none.
  public let paletteOptions: (@Sendable (ActionContextSnapshot) -> ActionPaletteOptions)?
  /// False for variants that live only in another row's ⌘K options; shortcuts and dispatch by ID still work.
  public let listsInPaletteRoot: Bool
  public let asyncHandler: AsyncActionHandler?
  public let handler: ActionHandler

  public init(
    id: ActionID,
    title: String,
    keywords: [String] = [],
    category: ActionCategory,
    context: ActionContext,
    payloadSchema: ActionPayloadSchema,
    sideEffects: ActionSideEffects,
    requiresConfirmation: Bool,
    confirmationPrompt: ActionConfirmationPrompt? = nil,
    recordsActivity: Bool,
    handlesUnavailableAsyncDispatch: Bool = false,
    availability: @escaping ActionAvailabilityEvaluator,
    paletteOptions: (@Sendable (ActionContextSnapshot) -> ActionPaletteOptions)? = nil,
    listsInPaletteRoot: Bool = true,
    asyncHandler: AsyncActionHandler? = nil,
    handler: @escaping ActionHandler
  ) {
    self.id = id
    self.title = title
    self.keywords = keywords
    self.category = category
    self.context = context
    self.payloadSchema = payloadSchema
    self.sideEffects = sideEffects
    self.requiresConfirmation = requiresConfirmation
    self.confirmationPrompt = confirmationPrompt
    self.recordsActivity = recordsActivity
    self.handlesUnavailableAsyncDispatch = handlesUnavailableAsyncDispatch
    self.availability = availability
    self.paletteOptions = paletteOptions
    self.listsInPaletteRoot = listsInPaletteRoot
    self.asyncHandler = asyncHandler
    self.handler = handler
  }
}

extension ActionDescriptor {
  /// What to say after the palette ran a copy, which changes nothing on screen.
  public var copiedWords: String? {
    // The id too: `ssh.upload_files` is titled "Copy files…" and only opens a picker.
    guard id.rawValue.split(separator: ".").last?.hasPrefix("copy") == true,
      title.hasPrefix("Copy ")
    else { return nil }
    // All-capital words, such as URL and ID, stay as they are.
    return "Copied "
      + title.dropFirst("Copy ".count).split(separator: " ")
      .map { $0 == $0.uppercased() ? String($0) : $0.lowercased() }
      .joined(separator: " ")
  }
}
