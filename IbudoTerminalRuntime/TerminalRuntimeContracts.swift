import AppKit
import CoreGraphics
import Foundation
import IbudoCore

public struct LocalTerminalLaunchRequest: Equatable, Sendable {
  public var workspaceID: WorkspaceID?
  public var environmentOverrides: [String: String]
  public var workspaceTabID: WorkspaceTabID
  public var paneContentID: PaneContentID
  public var paneIndex: Int
  public var requestedCWD: String
  /// Set only when the directory comes from the installation owning the forwarded pane.
  public var remoteCWD: String?
  public var environment: [String: String]
  public var profileID: String?
  public var effectiveConfiguration: EffectiveTerminalConfiguration?

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneIndex: Int,
    requestedCWD: String,
    environment: [String: String] = [:],
    profileID: String? = nil,
    effectiveConfiguration: EffectiveTerminalConfiguration? = nil,
    remoteCWD: String? = nil,
    workspaceID: WorkspaceID? = nil,
    environmentOverrides: [String: String] = [:]
  ) {
    self.workspaceID = workspaceID
    self.environmentOverrides = environmentOverrides
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.paneIndex = paneIndex
    self.requestedCWD = requestedCWD
    self.remoteCWD = remoteCWD
    self.environment = environment
    self.profileID = profileID
    self.effectiveConfiguration = effectiveConfiguration
  }
}

/// A forwarded pane can have a renderer while its remote terminal is unavailable.
public enum ForwardedTerminalStatus: Equatable, Sendable {
  case offline
  case updateRequired
  case launchFailed(String)
  case snapshotTooLarge
}

public struct SSHTerminalPreparationRequest: Equatable, Sendable {
  public let workspaceTabID: WorkspaceTabID
  public let paneContentID: PaneContentID
  public let paneIndex: Int
  public let launchIdentity: SSHPaneLaunchIdentity
  public let argv: SSHInvocation
  public let environment: [String: String]
  public let profileID: String?
  public let effectiveConfiguration: EffectiveTerminalConfiguration?

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneIndex: Int,
    launchIdentity: SSHPaneLaunchIdentity,
    argv: SSHInvocation,
    environment: [String: String] = [:],
    profileID: String? = nil,
    effectiveConfiguration: EffectiveTerminalConfiguration? = nil
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.paneIndex = paneIndex
    self.launchIdentity = launchIdentity
    self.argv = argv
    self.environment = environment
    self.profileID = profileID
    self.effectiveConfiguration = effectiveConfiguration
  }
}

public struct SSHTerminalLaunchRequest: Equatable, Sendable, CustomStringConvertible,
  CustomDebugStringConvertible, CustomReflectable
{
  public let workspaceTabID: WorkspaceTabID
  public let paneContentID: PaneContentID
  public let paneIndex: Int
  public let launchIdentity: SSHPaneLaunchIdentity
  public let argv: SSHInvocation
  public let environment: [String: String]
  let childEnvironment: [String: String]
  var ownedConnection: SSHOwnedConnection?
  public let profileID: String?
  public let effectiveConfiguration: EffectiveTerminalConfiguration?
  public let generation: SSHProcessGeneration

  init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneIndex: Int,
    launchIdentity: SSHPaneLaunchIdentity,
    argv: SSHInvocation,
    environment: [String: String] = [:],
    childEnvironment: [String: String]? = nil,
    profileID: String? = nil,
    effectiveConfiguration: EffectiveTerminalConfiguration? = nil,
    generation: SSHProcessGeneration
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.paneIndex = paneIndex
    self.launchIdentity = launchIdentity
    self.argv = argv
    self.environment = environment
    self.childEnvironment = childEnvironment ?? environment
    self.profileID = profileID
    self.effectiveConfiguration = effectiveConfiguration
    self.generation = generation
  }

  init(
    preparation: SSHTerminalPreparationRequest,
    generation: SSHProcessGeneration,
    remoteCWDChannel: SSHRemoteCWDChannel,
    ownedConnection: SSHOwnedConnection? = nil,
    helperDigests: [String] = []
  ) {
    let environment = Self.environmentWithoutRemoteCWDChannel(preparation.environment)
    let childEnvironment = environment
    var argv = preparation.argv
    argv = SSHSessionLauncher.invocation(
      argv, locator: remoteCWDChannel.locator, helperDigests: helperDigests)
    if let ownedConnection { argv = ownedConnection.invocation(session: argv) }
    self.init(
      workspaceTabID: preparation.workspaceTabID,
      paneContentID: preparation.paneContentID,
      paneIndex: preparation.paneIndex,
      launchIdentity: preparation.launchIdentity,
      argv: argv,
      environment: environment,
      childEnvironment: childEnvironment,
      profileID: preparation.profileID,
      effectiveConfiguration: preparation.effectiveConfiguration,
      generation: generation
    )
    self.ownedConnection = ownedConnection
  }

  static func environmentWithoutRemoteCWDChannel(
    _ environment: [String: String]
  ) -> [String: String] {
    var environment = environment
    environment[SSHRemoteCWDChannel.environmentName] = nil
    return environment
  }

  public var description: String {
    "SSHTerminalLaunchRequest(paneContentID: \(paneContentID), paneIndex: \(paneIndex), generation: \(generation))"
  }

  public var debugDescription: String { description }

  public var customMirror: Mirror {
    Mirror(
      self,
      children: [
        "paneContentID": paneContentID,
        "paneIndex": paneIndex,
        "generation": generation,
      ],
      displayStyle: .struct
    )
  }
}

struct SSHRemoteCWDProcessBinding: Sendable {
  let processGeneration: SSHProcessGeneration
  let channel: SSHRemoteCWDChannel?
  let launchIdentity: SSHPaneLaunchIdentity
  let capabilityEnvironment: [String: String]
  var ownedConnection: SSHOwnedConnection? = nil
  var managedResource: ServerSSHConnectionResource? = nil
}

public enum TerminalAdapterPrepareResult: Equatable, Sendable {
  case running(PaneContentID)
  case prepared(PaneContentID, state: TerminalRuntimeState)
  case failed(TerminalRuntimeFailure)

  public var isRunning: Bool {
    switch self {
    case .running:
      true
    case .prepared(_, let state):
      state == .running
    case .failed:
      false
    }
  }
}

public struct TerminalPrepareResult: Equatable, Sendable {
  public var handleID: PaneContentID
  public var paneContentID: PaneContentID
  public var state: TerminalRuntimeState
  public var failureCode: TerminalRuntimeFailureCode?

  public init(
    handleID: PaneContentID,
    paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    failureCode: TerminalRuntimeFailureCode? = nil
  ) {
    self.handleID = handleID
    self.paneContentID = paneContentID
    self.state = state
    self.failureCode = failureCode
  }

  public var isRunning: Bool {
    state == .running
  }
}

public struct TerminalRuntimeFailure: Equatable, Sendable {
  public var code: TerminalRuntimeFailureCode
  public var paneContentID: PaneContentID

  public init(code: TerminalRuntimeFailureCode, paneContentID: PaneContentID) {
    self.code = code
    self.paneContentID = paneContentID
  }
}

public enum TerminalRuntimeFailureCode: String, Equatable, Sendable {
  case terminalRuntimeUnavailable
  case terminalHandleMismatch
  case terminalSurfaceCreationFailed
}

public enum TerminalCloseReason: Equatable, Sendable {
  case userRequested
  case userConfirmed(ActionConfirmationID)
  case paneDestroyed
  case runtimeFailed(TerminalRuntimeFailureCode)
}

public enum TerminalClosePolicyResult: Equatable, Sendable {
  case closed(PaneContentID)
  case notRunning(PaneContentID)
  case requiresConfirmation(ActionConfirmationPrompt)
  case failed(TerminalRuntimeFailure)
}

public enum TerminalPasteDeliveryResult: Equatable, Sendable {
  case delivered(PaneContentID)
  case deliveredWithPasteboardRestoreFailure(PaneContentID, message: String, diagnosticCode: String)
  case unavailable(PaneContentID, reason: String, diagnosticCode: String)
  case failed(PaneContentID, message: String, diagnosticCode: String)

  var didDeliver: Bool {
    switch self {
    case .delivered, .deliveredWithPasteboardRestoreFailure: true
    case .unavailable, .failed: false
    }
  }
}

public enum TerminalKeyDeliveryResult: Equatable, Sendable {
  case delivered(PaneContentID)
  case unavailable(PaneContentID, reason: String, diagnosticCode: String)
  case unsupportedKey(PaneContentID, key: InputKeyStroke, diagnosticCode: String)
  case failed(PaneContentID, message: String, diagnosticCode: String)
}

public struct TerminalKeyDeliveryRecord: Equatable, Sendable {
  public var paneContentID: PaneContentID
  public var key: InputKeyStroke
  public var input: TerminalKeyInputEvent

  public init(paneContentID: PaneContentID, key: InputKeyStroke, input: TerminalKeyInputEvent) {
    self.paneContentID = paneContentID
    self.key = key
    self.input = input
  }
}

public struct TerminalKeyInputModifiers: OptionSet, Equatable, Sendable {
  public let rawValue: UInt8

  public init(rawValue: UInt8) {
    self.rawValue = rawValue
  }

  public static let shift = TerminalKeyInputModifiers(rawValue: 1 << 0)
  public static let control = TerminalKeyInputModifiers(rawValue: 1 << 1)
  public static let option = TerminalKeyInputModifiers(rawValue: 1 << 2)
  public static let command = TerminalKeyInputModifiers(rawValue: 1 << 3)
}

public struct TerminalKeyInputEvent: Equatable, Sendable {
  public var keyCode: UInt16
  public var modifiers: TerminalKeyInputModifiers

  public init(keyCode: UInt16, modifiers: TerminalKeyInputModifiers = []) {
    self.keyCode = keyCode
    self.modifiers = modifiers
  }
}

enum TerminalKeyInputResolver {
  static func event(for key: InputKeyStroke) -> TerminalKeyInputEvent? {
    guard let keyCode = keyCode(for: key.key) else {
      return nil
    }

    return TerminalKeyInputEvent(keyCode: keyCode, modifiers: terminalModifiers(for: key.modifiers))
  }

  private static func terminalModifiers(for modifiers: [String]) -> TerminalKeyInputModifiers {
    var terminalModifiers = TerminalKeyInputModifiers()
    for modifier in modifiers {
      switch modifier {
      case ShortcutModifierName.shift:
        terminalModifiers.insert(.shift)
      case ShortcutModifierName.control:
        terminalModifiers.insert(.control)
      case ShortcutModifierName.option:
        terminalModifiers.insert(.option)
      case ShortcutModifierName.command:
        terminalModifiers.insert(.command)
      default:
        break
      }
    }
    return terminalModifiers
  }

  private static func keyCode(for key: String) -> UInt16? {
    keyCodesByName[key]
  }

  private static let keyCodesByName: [String: UInt16] = {
    var keyCodes: [String: UInt16] = [:]
    for (keyCode, keyName) in ShortcutKeyName.baseKeyNamesByKeyCode {
      keyCodes[keyName] = min(keyCode, keyCodes[keyName] ?? keyCode)
    }
    for (keyCode, keyName) in ShortcutKeyName.keyNamesByKeyCode {
      keyCodes[keyName] = min(keyCode, keyCodes[keyName] ?? keyCode)
    }
    keyCodes[InputKeyName.home] = 0x73
    keyCodes[InputKeyName.end] = 0x77
    keyCodes[InputKeyName.pageUp] = 0x74
    keyCodes[InputKeyName.pageDown] = 0x79
    return keyCodes
  }()
}

extension TerminalKeyInputEvent {
  public static func resolve(_ key: InputKeyStroke) -> TerminalKeyInputEvent? {
    TerminalKeyInputResolver.event(for: key)
  }
}

enum TerminalKeyInputDelivery {
  static func availability(
    _ key: InputKeyStroke,
    to paneContentID: PaneContentID
  ) -> TerminalKeyDeliveryResult {
    guard TerminalKeyInputResolver.event(for: key) != nil else {
      return .unsupportedKey(
        paneContentID,
        key: key,
        diagnosticCode: "terminal_key_unsupported"
      )
    }

    return .delivered(paneContentID)
  }

  @MainActor
  static func deliver(
    _ key: InputKeyStroke,
    to paneContentID: PaneContentID,
    sendKeyEvent: (TerminalKeyInputEvent) -> Bool
  ) -> TerminalKeyDeliveryResult {
    guard let event = TerminalKeyInputResolver.event(for: key) else {
      return .unsupportedKey(
        paneContentID,
        key: key,
        diagnosticCode: "terminal_key_unsupported"
      )
    }

    guard sendKeyEvent(event) else {
      return .failed(
        paneContentID,
        message: "Terminal key delivery failed.",
        diagnosticCode: "terminal_key_delivery_failed"
      )
    }

    return .delivered(paneContentID)
  }
}

public struct TerminalPasteboardSnapshot: Equatable, Sendable {
  public var string: String?
  var items: [TerminalPasteboardItemSnapshot]

  public init(string: String?) {
    self.string = string
    items = []
  }

  init(string: String?, items: [TerminalPasteboardItemSnapshot]) {
    self.string = string
    self.items = items
  }
}

struct TerminalPasteboardItemSnapshot: Equatable, Sendable {
  var typeNames: [String]
  var types: [String: Data]

  static func snapshot(_ item: TerminalPasteboardItemReading) -> Self? {
    var types: [String: Data] = [:]
    for typeName in item.pasteboardTypeNames {
      guard let data = item.data(forTypeName: typeName) else {
        return nil
      }
      types[typeName] = data
    }
    return Self(typeNames: item.pasteboardTypeNames, types: types)
  }

  func restore(to item: TerminalPasteboardItemWriting) -> Bool {
    for typeName in typeNames {
      guard let data = types[typeName] else {
        return false
      }
      guard item.setData(data, forTypeName: typeName) else {
        return false
      }
    }
    return true
  }
}

protocol TerminalPasteboardItemReading {
  var pasteboardTypeNames: [String] { get }
  func data(forTypeName typeName: String) -> Data?
}

protocol TerminalPasteboardItemWriting {
  func setData(_ data: Data, forTypeName typeName: String) -> Bool
}

public enum TerminalProcessExitStatus: Equatable, Sendable {
  case exited(code: Int32)
  case signaled(signal: Int32)
  case unknown
}

public enum TerminalProcessExitReportSource: String, Equatable, Sendable {
  case runtimeStatusOnly = "runtime.status_only"
  case ghosttyChildExited = "ghostty.child_exited"
  case ghosttyCloseWithoutExitMetadata = "ghostty.close_without_exit_metadata"
}

public struct TerminalProcessExitReport: Equatable, Sendable {
  public struct OwnerContext: Equatable, Sendable {
    public let cwd: String?
    public let policy: TerminalLastPaneExitPolicy

    public init(cwd: String?, policy: TerminalLastPaneExitPolicy) {
      self.cwd = cwd
      self.policy = policy
    }
  }

  public var status: TerminalProcessExitStatus
  public var runtimeDurationNanos: UInt64?
  public var source: TerminalProcessExitReportSource
  public var ownerContext: OwnerContext?

  public init(
    status: TerminalProcessExitStatus,
    runtimeDurationNanos: UInt64? = nil,
    source: TerminalProcessExitReportSource, ownerContext: OwnerContext? = nil
  ) {
    self.status = status
    self.runtimeDurationNanos = runtimeDurationNanos
    self.source = source
    self.ownerContext = ownerContext
  }

  public static func statusOnly(_ status: TerminalProcessExitStatus) -> Self {
    Self(status: status, source: .runtimeStatusOnly)
  }

  public static func ghosttyChildExited(code: Int32, runtimeMilliseconds: UInt64) -> Self {
    Self(
      status: .exited(code: code),
      runtimeDurationNanos: runtimeMilliseconds * 1_000_000,
      source: .ghosttyChildExited
    )
  }

  public static func unknown(source: TerminalProcessExitReportSource) -> Self {
    Self(status: .unknown, source: source)
  }
}

public enum SSHProcessEvidence: Equatable, Sendable {
  case execSucceeded
  case launchFailed(SSHProcessLaunchFailureCode)
  case exited(status: TerminalProcessExitStatus, runtimeDurationNanos: UInt64?)
}

public typealias SSHProcessEvidenceHandler =
  @MainActor (PaneContentID, SSHProcessGeneration, SSHProcessEvidence) -> Void
public typealias SSHProcessTransitionHandler =
  @MainActor (PaneContentID, SSHProcessLifecycleSnapshot) -> Void

public struct TerminalCommandFinishedReport: Equatable, Sendable {
  public var exitCode: Int?
  public var durationNanos: UInt64

  public init(exitCode: Int?, durationNanos: UInt64) {
    self.exitCode = exitCode
    self.durationNanos = durationNanos
  }
}

public struct TerminalDesktopNotificationReport: Equatable, Sendable {
  public var title: String
  public var body: String

  public init(title: String, body: String) {
    self.title = title
    self.body = body
  }
}

public enum TerminalMetadataSignal: Equatable, Sendable {
  case workingDirectory(String)
  case title(String)
  case progress(TerminalProgressMetadata)
  case desktopNotification(TerminalDesktopNotificationReport)
  case commandFinished(TerminalCommandFinishedReport)
  case shellIntegrationStatus(TerminalShellIntegrationStatus)

  public var traceName: String {
    switch self {
    case .workingDirectory:
      "working_directory"
    case .title:
      "title"
    case .progress:
      "progress"
    case .desktopNotification:
      "desktop_notification"
    case .commandFinished:
      "command_finished"
    case .shellIntegrationStatus:
      "shell_integration_status"
    }
  }

  public var isPrepareScoped: Bool {
    switch self {
    case .shellIntegrationStatus:
      true
    case .workingDirectory, .title, .progress, .desktopNotification, .commandFinished:
      false
    }
  }
}

public struct TerminalRuntimeTraceEvent: Equatable, Sendable {
  public var name: String
  public var workspaceTabID: WorkspaceTabID?
  public var paneContentID: PaneContentID
  public var requestedCWD: String?
  public var reportedCWD: String?
  public var effectiveCWD: String?
  public var state: TerminalRuntimeState
  public var failureCode: TerminalRuntimeFailureCode?
  public var configFingerprint: String?
  public var configLayerNames: [String]
  public var reloadSource: TerminalConfigReloadSource?
  public var reloadFailureDiagnosticCode: String?
  public var metadataAttributes: [String: String]

  public init(
    name: String,
    workspaceTabID: WorkspaceTabID? = nil,
    paneContentID: PaneContentID,
    requestedCWD: String? = nil,
    reportedCWD: String? = nil,
    effectiveCWD: String? = nil,
    state: TerminalRuntimeState,
    failureCode: TerminalRuntimeFailureCode? = nil,
    configFingerprint: String? = nil,
    configLayerNames: [String] = [],
    reloadSource: TerminalConfigReloadSource? = nil,
    reloadFailureDiagnosticCode: String? = nil,
    metadataAttributes: [String: String] = [:]
  ) {
    self.name = name
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.requestedCWD = requestedCWD
    self.reportedCWD = reportedCWD
    self.effectiveCWD = effectiveCWD
    self.state = state
    self.failureCode = failureCode
    self.configFingerprint = configFingerprint
    self.configLayerNames = configLayerNames
    self.reloadSource = reloadSource
    self.reloadFailureDiagnosticCode = reloadFailureDiagnosticCode
    self.metadataAttributes = metadataAttributes
  }

  public var attributes: [String: String] {
    var attributes = [
      "pane_content_id": paneContentID.rawValue,
      "terminal_state": state.rawValue,
    ]
    if let workspaceTabID {
      attributes["workspace_tab_id"] = workspaceTabID.rawValue
    }
    if let requestedCWD {
      attributes["requested_cwd"] = requestedCWD
    }
    if let reportedCWD {
      attributes["reported_cwd"] = reportedCWD
    }
    if let effectiveCWD {
      attributes["effective_cwd"] = effectiveCWD
    }
    if let reloadFailureDiagnosticCode {
      attributes["diagnostic.code"] = reloadFailureDiagnosticCode
    } else if let failureCode {
      attributes["diagnostic.code"] = failureCode.rawValue
    }
    if let configFingerprint {
      attributes["terminal_config_fingerprint"] = configFingerprint
    }
    if !configLayerNames.isEmpty {
      attributes["terminal_config_layers"] = configLayerNames.joined(separator: ",")
    }
    if let reloadSource {
      attributes["terminal_config_reload_source"] = reloadSource.rawValue
    }
    for (key, value) in metadataAttributes {
      attributes[key] = value
    }
    return attributes
  }
}

public enum SSHRemoteCWDDiagnosticOperation: String, CaseIterable, Sendable {
  case reportTransition = "report_transition"
  case availabilityTransition = "availability_transition"
}

public enum SSHRemoteCWDDiagnosticResult: String, CaseIterable, Sendable {
  case available
  case unavailable
}

public enum SSHRemoteCWDDiagnosticCode: String, CaseIterable, Sendable {
  case accepted
  case configurationFailed = "configuration_failed"
  case currentInvalid = "current_invalid"
  case ingressUnavailable = "ingress_unavailable"
  case staleInput = "stale_input"
  case cleared
}

public enum SSHRemoteCWDShellCategory: String, CaseIterable, Sendable {
  case bash
  case zsh
  case unknown
}

public enum SSHRemoteCWDDiagnosticLimits {
  public static let maximumCount = 64
  public static let maximumDurationMilliseconds = 60_000
}

public typealias TerminalRuntimeTraceRecorder = @MainActor (TerminalRuntimeTraceEvent) -> Void
public typealias TerminalObservedFocusHandler = @MainActor (PaneContentID, Bool) -> Void
public typealias TerminalWorkingDirectoryHandler = @MainActor (PaneContentID, String) -> Void
public typealias TerminalMetadataHandler =
  @MainActor (PaneContentID, TerminalMetadataSignal) -> Void

public protocol TerminalRuntimeAdapter: AnyObject {
  @MainActor func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult
  @MainActor func hostView(for paneContentID: PaneContentID) -> NSView
  @MainActor func focus(_ paneContentID: PaneContentID)
  @MainActor func blur(_ paneContentID: PaneContentID)
  @MainActor func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat)
  @MainActor func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult
  @MainActor func destroy(_ paneContentID: PaneContentID)
  @MainActor func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot?
}

@MainActor
protocol TerminalFocusRealizingAdapter: AnyObject {
  func realizeFocus(_ paneContentID: PaneContentID) -> Bool
}

@MainActor
public protocol SSHTerminalRuntimeAdapter: AnyObject {
  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult
}

@MainActor
public protocol TerminalPasteboard: AnyObject {
  func snapshot() -> TerminalPasteboardSnapshot?
  func canRestore(_ snapshot: TerminalPasteboardSnapshot) -> Bool
  func writeString(_ string: String) -> Bool
  func restore(_ snapshot: TerminalPasteboardSnapshot) -> Bool
}

@MainActor
public protocol TerminalClipboardPasteDeliveringAdapter: AnyObject {
  func pasteFromClipboard(to paneContentID: PaneContentID) -> Bool
}

public enum TerminalPasteAcknowledgement: Sendable {
  case delivered
  case outcomeUnknown
  case tooLarge
}

@MainActor
public protocol TerminalAcknowledgedClipboardPasteDeliveringAdapter:
  TerminalClipboardPasteDeliveringAdapter
{
  func canAcknowledgeClipboardPaste(to paneContentID: PaneContentID) -> Bool
  func pasteFromClipboard(
    to paneContentID: PaneContentID, onTimeout: @escaping () -> Void,
    acknowledge: @escaping (TerminalPasteAcknowledgement) -> Void
  ) -> Bool
}

@MainActor
public protocol TerminalKeyInputDeliveringAdapter: AnyObject {
  func sendKey(_ key: InputKeyStroke, to paneContentID: PaneContentID) -> TerminalKeyDeliveryResult
}

@MainActor
public protocol TerminalRenderingVisibilityAdapter: AnyObject {
  func setRenderingVisible(_ visible: Bool, for paneContentID: PaneContentID)
}

@MainActor
public protocol TerminalObservedFocusReportingAdapter: AnyObject {
  var observedFocusHandler: TerminalObservedFocusHandler? { get set }
}

@MainActor
public protocol TerminalProcessExitReportingAdapter: AnyObject {
  var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)? {
    get set
  }
}

@MainActor
public protocol TerminalLifecycleReportingAdapter: AnyObject {
  var lifecycleHandler:
    (@MainActor (PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?) -> Void)?
  {
    get set
  }
}

@MainActor
public protocol SSHProcessEvidenceReportingAdapter: AnyObject {
  var sshProcessEvidenceHandler: SSHProcessEvidenceHandler? { get set }
}

@MainActor
public protocol TerminalClosePreflightingAdapter: AnyObject {
  func preservesSessionOnApplicationExit(_ paneContentID: PaneContentID) -> Bool
  func preflightClose(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult
}

extension TerminalClosePreflightingAdapter {
  public func preservesSessionOnApplicationExit(_ paneContentID: PaneContentID) -> Bool { false }
}

@MainActor
public protocol TerminalChildTerminatingAdapter: AnyObject {
  func terminateChild(_ paneContentID: PaneContentID)
}

@MainActor
public protocol TerminalWorkingDirectoryReportingAdapter: AnyObject {
  var workingDirectoryHandler: TerminalWorkingDirectoryHandler? { get set }
}

@MainActor
public protocol TerminalMetadataReportingAdapter: AnyObject {
  var metadataHandler: TerminalMetadataHandler? { get set }
}

@MainActor
public protocol TerminalCloseCancellationAdapter: AnyObject {
  func cancelClose(_ paneContentID: PaneContentID)
}
