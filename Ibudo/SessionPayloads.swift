import AppKit
import Foundation
import IbudoCore
import IbudoPaneRuntime

struct SessionWindowMetadata: Equatable {
  var frame: SessionWindowFramePayloadV1?
  var isMiniaturized: Bool
  var isFullscreen: Bool

  init(
    frame: SessionWindowFramePayloadV1? = nil,
    isMiniaturized: Bool = false,
    isFullscreen: Bool = false
  ) {
    self.frame = frame
    self.isMiniaturized = isMiniaturized
    self.isFullscreen = isFullscreen
  }

  @MainActor init(nsWindow: NSWindow?) {
    guard let nsWindow else {
      self.init()
      return
    }
    let frame = nsWindow.frame
    self.init(
      frame: SessionWindowFramePayloadV1(
        x: frame.origin.x,
        y: frame.origin.y,
        width: frame.size.width,
        height: frame.size.height
      ),
      isMiniaturized: nsWindow.isMiniaturized,
      isFullscreen: nsWindow.styleMask.contains(.fullScreen)
    )
  }
}

@MainActor
final class SessionWindowMetadataCache {
  private var observedMetadata: SessionWindowMetadata?

  func recordObservedWindow(_ window: NSWindow) {
    observedMetadata = SessionWindowMetadata(nsWindow: window)
  }

  func recordObservedMetadata(_ metadata: SessionWindowMetadata) {
    observedMetadata = metadata
  }

  func snapshot(fallback: @MainActor () -> SessionWindowMetadata?) -> SessionWindowMetadata? {
    observedMetadata ?? fallback()
  }
}

struct SessionWindowPayloadV1: Codable, Equatable {
  var version: Int
  var workspaceID: String
  var selectedWorkspaceTabID: String?
  var windowFrame: SessionWindowFramePayloadV1?
  var isMiniaturized: Bool
  var isFullscreen: Bool
  var updatedAt: Date

  init(
    version: Int = 1,
    workspaceID: String,
    selectedWorkspaceTabID: String?,
    windowFrame: SessionWindowFramePayloadV1?,
    isMiniaturized: Bool,
    isFullscreen: Bool,
    updatedAt: Date
  ) {
    self.version = version
    self.workspaceID = workspaceID
    self.selectedWorkspaceTabID = selectedWorkspaceTabID
    self.windowFrame = windowFrame
    self.isMiniaturized = isMiniaturized
    self.isFullscreen = isFullscreen
    self.updatedAt = updatedAt
  }
}

struct SessionWorkspacePayloadV1: Codable, Equatable {
  var version: Int
  var workspaceID: String
  var name: String
  var isDefault: Bool
  var selectedWorkspaceTabID: String?
  var createdAt: Date
  var updatedAt: Date

  init(
    version: Int = 1,
    workspaceID: String,
    name: String,
    isDefault: Bool,
    selectedWorkspaceTabID: String?,
    createdAt: Date,
    updatedAt: Date
  ) {
    self.version = version
    self.workspaceID = workspaceID
    self.name = name
    self.isDefault = isDefault
    self.selectedWorkspaceTabID = selectedWorkspaceTabID
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }
}

struct SessionWindowPayloadV2: Codable, Equatable {
  var version: Int
  var selectedWorkspaceID: String
  var windowFrame: SessionWindowFramePayloadV1?
  var isMiniaturized: Bool
  var isFullscreen: Bool
  var updatedAt: Date

  init(
    version: Int = 2,
    selectedWorkspaceID: String,
    windowFrame: SessionWindowFramePayloadV1?,
    isMiniaturized: Bool,
    isFullscreen: Bool,
    updatedAt: Date
  ) {
    self.version = version
    self.selectedWorkspaceID = selectedWorkspaceID
    self.windowFrame = windowFrame
    self.isMiniaturized = isMiniaturized
    self.isFullscreen = isFullscreen
    self.updatedAt = updatedAt
  }
}

struct SessionWindowFramePayloadV1: Codable, Equatable {
  var x: Double
  var y: Double
  var width: Double
  var height: Double
}

struct SessionWorkspaceTabPayloadV1: Codable, Equatable {
  var version: Int
  var workspaceID: String
  var workspaceTabID: String
  var generatedTitle: String
  var titleOverride: String?
  var lastProgramTitle: String?
  var selectedPaneContentID: String?
  var lastFocusedTerminalLikePaneContentID: String?
  var focusHistory: [String]
  var sidebarState: SessionRightSidebarPayloadV1
  var createdAt: Date
  var updatedAt: Date

  private enum CodingKeys: String, CodingKey {
    case version
    case workspaceID
    case workspaceTabID
    case generatedTitle
    case titleOverride
    case lastProgramTitle
    case selectedPaneContentID
    case legacyFocusedPaneContentID = "focusedPaneContentID"
    case lastFocusedTerminalLikePaneContentID
    case focusHistory
    case sidebarState
    case createdAt
    case updatedAt
  }

  init(
    version: Int = 1,
    workspaceID: String,
    workspaceTabID: String,
    generatedTitle: String,
    titleOverride: String? = nil,
    lastProgramTitle: String?,
    selectedPaneContentID: String?,
    lastFocusedTerminalLikePaneContentID: String?,
    focusHistory: [String],
    sidebarState: SessionRightSidebarPayloadV1,
    createdAt: Date,
    updatedAt: Date
  ) {
    self.version = version
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.generatedTitle = generatedTitle
    self.titleOverride = titleOverride
    self.lastProgramTitle = lastProgramTitle
    self.selectedPaneContentID = selectedPaneContentID
    self.lastFocusedTerminalLikePaneContentID = lastFocusedTerminalLikePaneContentID
    self.focusHistory = focusHistory
    self.sidebarState = sidebarState
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }

  init(tab: WorkspaceTabRecord, workspaceID: String = "default") {
    self.init(
      workspaceID: workspaceID,
      workspaceTabID: tab.id.rawValue,
      generatedTitle: tab.fallbackTitle,
      titleOverride: tab.userTitleOverride,
      lastProgramTitle: tab.paneContents.first { $0.id == tab.focusState.selectedPaneContentID }?
        .terminalContext?.titleMetadata.programTitle,
      selectedPaneContentID: tab.focusState.selectedPaneContentID?.rawValue,
      lastFocusedTerminalLikePaneContentID: tab.focusState.lastFocusedTerminalLikePaneContentID?
        .rawValue,
      focusHistory: tab.focusState.focusHistory.map(\.rawValue),
      sidebarState: SessionRightSidebarPayloadV1(tab.sidebarState),
      createdAt: tab.createdAt,
      updatedAt: tab.updatedAt
    )
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    version = try container.decode(Int.self, forKey: .version)
    workspaceID = try container.decode(String.self, forKey: .workspaceID)
    workspaceTabID = try container.decode(String.self, forKey: .workspaceTabID)
    generatedTitle = try container.decode(String.self, forKey: .generatedTitle)
    titleOverride = try container.decodeIfPresent(String.self, forKey: .titleOverride)
    lastProgramTitle = try container.decodeIfPresent(String.self, forKey: .lastProgramTitle)
    selectedPaneContentID =
      try container.decodeIfPresent(String.self, forKey: .selectedPaneContentID)
      ?? container.decodeIfPresent(String.self, forKey: .legacyFocusedPaneContentID)
    lastFocusedTerminalLikePaneContentID = try container.decodeIfPresent(
      String.self,
      forKey: .lastFocusedTerminalLikePaneContentID
    )
    focusHistory = try container.decode([String].self, forKey: .focusHistory)
    sidebarState = try container.decode(SessionRightSidebarPayloadV1.self, forKey: .sidebarState)
    createdAt = try container.decode(Date.self, forKey: .createdAt)
    updatedAt = try container.decode(Date.self, forKey: .updatedAt)
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(version, forKey: .version)
    try container.encode(workspaceID, forKey: .workspaceID)
    try container.encode(workspaceTabID, forKey: .workspaceTabID)
    try container.encode(generatedTitle, forKey: .generatedTitle)
    try container.encodeIfPresent(titleOverride, forKey: .titleOverride)
    try container.encodeIfPresent(lastProgramTitle, forKey: .lastProgramTitle)
    try container.encodeIfPresent(selectedPaneContentID, forKey: .selectedPaneContentID)
    try container.encodeIfPresent(
      lastFocusedTerminalLikePaneContentID,
      forKey: .lastFocusedTerminalLikePaneContentID
    )
    try container.encode(focusHistory, forKey: .focusHistory)
    try container.encode(sidebarState, forKey: .sidebarState)
    try container.encode(createdAt, forKey: .createdAt)
    try container.encode(updatedAt, forKey: .updatedAt)
  }
}

struct SessionWorkspaceTabPayloadV2: Codable, Equatable {
  var version: Int
  var workspaceID: String
  var workspaceTabID: String
  var generatedTitle: String
  var titleOverride: String?
  var lastProgramTitle: String?
  var selectedPaneContentID: String?
  var lastFocusedTerminalLikePaneContentID: String?
  var focusHistory: [String]
  var sidebarState: SessionRightSidebarPayloadV1
  var createdAt: Date
  var updatedAt: Date

  private enum CodingKeys: String, CodingKey {
    case version
    case workspaceID
    case workspaceTabID
    case generatedTitle
    case titleOverride
    case lastProgramTitle
    case selectedPaneContentID
    case legacyFocusedPaneContentID = "focusedPaneContentID"
    case lastFocusedTerminalLikePaneContentID
    case focusHistory
    case sidebarState
    case createdAt
    case updatedAt
  }

  init(
    version: Int = 2,
    workspaceID: String,
    workspaceTabID: String,
    generatedTitle: String,
    titleOverride: String? = nil,
    lastProgramTitle: String?,
    selectedPaneContentID: String?,
    lastFocusedTerminalLikePaneContentID: String?,
    focusHistory: [String],
    sidebarState: SessionRightSidebarPayloadV1,
    createdAt: Date,
    updatedAt: Date
  ) {
    self.version = version
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.generatedTitle = generatedTitle
    self.titleOverride = titleOverride
    self.lastProgramTitle = lastProgramTitle
    self.selectedPaneContentID = selectedPaneContentID
    self.lastFocusedTerminalLikePaneContentID = lastFocusedTerminalLikePaneContentID
    self.focusHistory = focusHistory
    self.sidebarState = sidebarState
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }

  init(_ payload: SessionWorkspaceTabPayloadV1, workspaceID: String) {
    self.init(
      workspaceID: workspaceID,
      workspaceTabID: payload.workspaceTabID,
      generatedTitle: payload.generatedTitle,
      titleOverride: payload.titleOverride,
      lastProgramTitle: payload.lastProgramTitle,
      selectedPaneContentID: payload.selectedPaneContentID,
      lastFocusedTerminalLikePaneContentID: payload.lastFocusedTerminalLikePaneContentID,
      focusHistory: payload.focusHistory,
      sidebarState: payload.sidebarState,
      createdAt: payload.createdAt,
      updatedAt: payload.updatedAt
    )
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    version = try container.decode(Int.self, forKey: .version)
    workspaceID = try container.decode(String.self, forKey: .workspaceID)
    workspaceTabID = try container.decode(String.self, forKey: .workspaceTabID)
    generatedTitle = try container.decode(String.self, forKey: .generatedTitle)
    titleOverride = try container.decodeIfPresent(String.self, forKey: .titleOverride)
    lastProgramTitle = try container.decodeIfPresent(String.self, forKey: .lastProgramTitle)
    selectedPaneContentID =
      try container.decodeIfPresent(String.self, forKey: .selectedPaneContentID)
      ?? container.decodeIfPresent(String.self, forKey: .legacyFocusedPaneContentID)
    lastFocusedTerminalLikePaneContentID = try container.decodeIfPresent(
      String.self,
      forKey: .lastFocusedTerminalLikePaneContentID
    )
    focusHistory = try container.decode([String].self, forKey: .focusHistory)
    sidebarState = try container.decode(SessionRightSidebarPayloadV1.self, forKey: .sidebarState)
    createdAt = try container.decode(Date.self, forKey: .createdAt)
    updatedAt = try container.decode(Date.self, forKey: .updatedAt)
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(version, forKey: .version)
    try container.encode(workspaceID, forKey: .workspaceID)
    try container.encode(workspaceTabID, forKey: .workspaceTabID)
    try container.encode(generatedTitle, forKey: .generatedTitle)
    try container.encodeIfPresent(titleOverride, forKey: .titleOverride)
    try container.encodeIfPresent(lastProgramTitle, forKey: .lastProgramTitle)
    try container.encodeIfPresent(selectedPaneContentID, forKey: .selectedPaneContentID)
    try container.encodeIfPresent(
      lastFocusedTerminalLikePaneContentID,
      forKey: .lastFocusedTerminalLikePaneContentID
    )
    try container.encode(focusHistory, forKey: .focusHistory)
    try container.encode(sidebarState, forKey: .sidebarState)
    try container.encode(createdAt, forKey: .createdAt)
    try container.encode(updatedAt, forKey: .updatedAt)
  }
}

enum SessionSSHTerminalContextSanitizer {
  static func sanitized(_ context: SSHTerminalPaneContext) -> SSHTerminalPaneContext {
    SSHTerminalPaneContext(
      launchIdentity: context.launchIdentity,
      resolvedDisplayLabel: context.resolvedDisplayLabel,
      requestedRemoteCWD: context.requestedRemoteCWD,
      titleMetadata: context.titleMetadata,
      startupIntent: context.startupIntent,
      serverResource: context.serverResource,
      pendingServerConnection: context.pendingServerConnection,
      closePending: context.closePending
    )
  }
}

private struct SessionSSHTerminalContextPayloadV1: Codable, Equatable {
  let closePending: Bool
  let pendingServerConnection: ServerSSHPendingConnection?
  let serverResource: ServerSSHConnectionResource?
  let launchIdentity: SSHPaneLaunchIdentity
  let resolvedDisplayLabel: String
  let requestedRemoteCWD: RemoteLocation?
  let titleMetadata: TerminalTitleMetadata
  let startupIntent: SSHStartupIntent

  init(_ context: SSHTerminalPaneContext) {
    let sanitized = SessionSSHTerminalContextSanitizer.sanitized(context)
    pendingServerConnection = sanitized.pendingServerConnection
    serverResource = sanitized.serverResource
    closePending = sanitized.closePending
    launchIdentity = sanitized.launchIdentity
    resolvedDisplayLabel = sanitized.resolvedDisplayLabel
    requestedRemoteCWD = sanitized.requestedRemoteCWD
    titleMetadata = sanitized.titleMetadata
    startupIntent = sanitized.startupIntent
  }

  private enum CodingKeys: String, CodingKey {
    case pendingServerConnection
    case serverResource
    case closePending
    case launchIdentity
    case resolvedDisplayLabel
    case requestedRemoteCWD
    case titleMetadata
    case startupIntent
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    pendingServerConnection = try container.decodeIfPresent(
      ServerSSHPendingConnection.self, forKey: .pendingServerConnection)
    serverResource = try container.decodeIfPresent(
      ServerSSHConnectionResource.self, forKey: .serverResource)
    closePending = try container.decodeIfPresent(Bool.self, forKey: .closePending) ?? false
    launchIdentity = try container.decode(SSHPaneLaunchIdentity.self, forKey: .launchIdentity)
    resolvedDisplayLabel =
      try container.decodeIfPresent(String.self, forKey: .resolvedDisplayLabel)
      ?? launchIdentity.displayLabel
    requestedRemoteCWD = try container.decodeIfPresent(
      RemoteLocation.self,
      forKey: .requestedRemoteCWD
    )
    titleMetadata =
      try container.decodeIfPresent(TerminalTitleMetadata.self, forKey: .titleMetadata)
      ?? TerminalTitleMetadata()
    startupIntent =
      try container.decodeIfPresent(SSHStartupIntent.self, forKey: .startupIntent)
      ?? .sshSession
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(launchIdentity, forKey: .launchIdentity)
    try container.encode(resolvedDisplayLabel, forKey: .resolvedDisplayLabel)
    try container.encodeIfPresent(requestedRemoteCWD, forKey: .requestedRemoteCWD)
    try container.encode(titleMetadata, forKey: .titleMetadata)
    try container.encode(startupIntent, forKey: .startupIntent)
  }

  func runtimeContext() -> SSHTerminalPaneContext {
    SessionSSHTerminalContextSanitizer.sanitized(
      SSHTerminalPaneContext(
        launchIdentity: launchIdentity,
        resolvedDisplayLabel: resolvedDisplayLabel,
        requestedRemoteCWD: requestedRemoteCWD,
        titleMetadata: titleMetadata,
        startupIntent: startupIntent,
        serverResource: serverResource,
        pendingServerConnection: pendingServerConnection,
        closePending: closePending
      )
    )
  }
}

struct SessionPanePayloadV1: Codable, Equatable {
  var version: Int
  var workspaceTabID: String
  var paneContentID: String
  var kind: String
  var generatedTitle: String
  var titleOverride: String?
  var lastProgramTitle: String?
  var terminalContext: TerminalPaneContext?
  var sshTerminalContext: SSHTerminalPaneContext?
  var sshTerminalContextDecodeFailed: Bool
  var sanitizedEnvironmentOverrides: [String: String]
  var browserContext: SessionBrowserPaneContextPayloadV1?
  var browserContextDecodeFailed: Bool
  var filePreviewContext: FilePreviewPaneContext?
  var changesContext: ChangesPaneContext?
  var capturedPanelContext: EmptySessionPaneContextPayloadV1?
  var createdAt: Date
  var updatedAt: Date

  init(
    version: Int = 1,
    workspaceTabID: String,
    paneContentID: String,
    kind: String,
    generatedTitle: String,
    titleOverride: String? = nil,
    lastProgramTitle: String?,
    terminalContext: TerminalPaneContext?,
    sshTerminalContext: SSHTerminalPaneContext? = nil,
    sanitizedEnvironmentOverrides: [String: String],
    browserContext: SessionBrowserPaneContextPayloadV1?,
    filePreviewContext: FilePreviewPaneContext?,
    changesContext: ChangesPaneContext?,
    capturedPanelContext: EmptySessionPaneContextPayloadV1?,
    createdAt: Date,
    updatedAt: Date
  ) {
    self.version = version
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.kind = kind
    self.generatedTitle = generatedTitle
    self.titleOverride = titleOverride
    self.lastProgramTitle = lastProgramTitle
    self.terminalContext = terminalContext
    self.sshTerminalContext = sshTerminalContext
    sshTerminalContextDecodeFailed = false
    self.sanitizedEnvironmentOverrides = sanitizedEnvironmentOverrides
    self.browserContext = browserContext
    browserContextDecodeFailed = false
    self.filePreviewContext = filePreviewContext
    self.changesContext = changesContext
    self.capturedPanelContext = capturedPanelContext
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }

  init(tabID: WorkspaceTabID, pane: PaneContentRecord) {
    var terminalContext = pane.kind == .terminal ? pane.terminalContext : nil
    let sshTerminalContext =
      pane.kind == .sshTerminal
      ? pane.sshTerminalContext.map(SessionSSHTerminalContextSanitizer.sanitized)
      : nil
    let sanitizedEnvironmentOverrides =
      terminalContext
      .map { SessionEnvironmentSanitizer.sanitized($0.environmentOverrides) } ?? [:]
    terminalContext?.environmentOverrides = [:]

    self.init(
      workspaceTabID: tabID.rawValue,
      paneContentID: pane.id.rawValue,
      kind: pane.kind.rawValue,
      generatedTitle: pane.fallbackTitle,
      titleOverride: pane.titleOverride,
      lastProgramTitle: pane.terminalContext?.titleMetadata.programTitle
        ?? pane.sshTerminalContext?.titleMetadata.programTitle,
      terminalContext: terminalContext,
      sshTerminalContext: sshTerminalContext,
      sanitizedEnvironmentOverrides: sanitizedEnvironmentOverrides,
      browserContext: pane.kind == .browser
        ? pane.browserContext.map(SessionBrowserPaneContextPayloadV1.init)
        : nil,
      filePreviewContext: pane.kind == .filePreview
        ? pane.filePreviewContext.map(FilePreviewSessionContextSanitizer.sanitized)
        : nil,
      changesContext: pane.kind == .diff ? pane.changesContext : nil,
      capturedPanelContext: nil,
      createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 0)
    )
  }

  private enum CodingKeys: String, CodingKey {
    case version
    case workspaceTabID
    case paneContentID
    case kind
    case generatedTitle
    case titleOverride
    case lastProgramTitle
    case terminalContext
    case sshTerminalContext
    case sanitizedEnvironmentOverrides
    case browserContext
    case filePreviewContext
    case changesContext = "diffContext"
    case capturedPanelContext
    case createdAt
    case updatedAt
  }

  /// Sessions saved before IBD-361 store the Diff pane context under its old name.
  private enum LegacyCodingKeys: String, CodingKey {
    case changesContext
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    version = try container.decode(Int.self, forKey: .version)
    workspaceTabID = try container.decode(String.self, forKey: .workspaceTabID)
    paneContentID = try container.decode(String.self, forKey: .paneContentID)
    kind = try container.decode(String.self, forKey: .kind)
    generatedTitle = try container.decode(String.self, forKey: .generatedTitle)
    titleOverride = try container.decodeIfPresent(String.self, forKey: .titleOverride)
    lastProgramTitle = try container.decodeIfPresent(String.self, forKey: .lastProgramTitle)
    terminalContext = try container.decodeIfPresent(
      TerminalPaneContext.self,
      forKey: .terminalContext
    )
    if container.contains(.sshTerminalContext),
      !(try container.decodeNil(forKey: .sshTerminalContext))
    {
      do {
        sshTerminalContext = try container.decode(
          SessionSSHTerminalContextPayloadV1.self,
          forKey: .sshTerminalContext
        ).runtimeContext()
        sshTerminalContextDecodeFailed = false
      } catch {
        sshTerminalContext = nil
        sshTerminalContextDecodeFailed = true
      }
    } else {
      sshTerminalContext = nil
      sshTerminalContextDecodeFailed = false
    }
    sanitizedEnvironmentOverrides =
      try container.decodeIfPresent([String: String].self, forKey: .sanitizedEnvironmentOverrides)
      ?? [:]
    if container.contains(.browserContext),
      !(try container.decodeNil(forKey: .browserContext))
    {
      do {
        browserContext = try container.decode(
          SessionBrowserPaneContextPayloadV1.self,
          forKey: .browserContext
        )
        browserContextDecodeFailed = false
      } catch {
        browserContext = nil
        browserContextDecodeFailed = true
      }
    } else {
      browserContext = nil
      browserContextDecodeFailed = false
    }
    filePreviewContext = try container.decodeIfPresent(
      FilePreviewPaneContext.self,
      forKey: .filePreviewContext
    )
    changesContext =
      try Self.decodeChangesContext(from: container, forKey: .changesContext)
      ?? Self.decodeChangesContext(
        from: decoder.container(keyedBy: LegacyCodingKeys.self), forKey: .changesContext)
    capturedPanelContext = try container.decodeIfPresent(
      EmptySessionPaneContextPayloadV1.self,
      forKey: .capturedPanelContext
    )
    createdAt = try container.decode(Date.self, forKey: .createdAt)
    updatedAt = try container.decode(Date.self, forKey: .updatedAt)
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(version, forKey: .version)
    try container.encode(workspaceTabID, forKey: .workspaceTabID)
    try container.encode(paneContentID, forKey: .paneContentID)
    try container.encode(kind, forKey: .kind)
    try container.encode(generatedTitle, forKey: .generatedTitle)
    try container.encodeIfPresent(titleOverride, forKey: .titleOverride)
    try container.encodeIfPresent(lastProgramTitle, forKey: .lastProgramTitle)
    try container.encodeIfPresent(terminalContext, forKey: .terminalContext)
    try container.encodeIfPresent(
      sshTerminalContext.map(SessionSSHTerminalContextPayloadV1.init),
      forKey: .sshTerminalContext
    )
    try container.encode(sanitizedEnvironmentOverrides, forKey: .sanitizedEnvironmentOverrides)
    try container.encodeIfPresent(browserContext, forKey: .browserContext)
    try container.encodeIfPresent(filePreviewContext, forKey: .filePreviewContext)
    try container.encodeIfPresent(changesContext, forKey: .changesContext)
    try container.encodeIfPresent(capturedPanelContext, forKey: .capturedPanelContext)
    try container.encode(createdAt, forKey: .createdAt)
    try container.encode(updatedAt, forKey: .updatedAt)
  }

  private static func decodeChangesContext<Key: CodingKey>(
    from container: KeyedDecodingContainer<Key>, forKey key: Key
  ) throws -> ChangesPaneContext? {
    guard container.contains(key),
      !(try container.decodeNil(forKey: key))
    else {
      return nil
    }
    guard
      let legacyContainer = try? container.nestedContainer(
        keyedBy: EmptyCheckCodingKey.self,
        forKey: key
      )
    else {
      return nil
    }
    guard !legacyContainer.allKeys.isEmpty else {
      return nil
    }
    return try? container.decode(ChangesPaneContext.self, forKey: key)
  }
}

enum SessionEnvironmentSanitizer {
  private static let allowedKeys = Set<String>()
  private static let deniedKeys: Set<String> = [
    "PATH",
    "HOME",
    "SHELL",
    "IBUDO_WORKSPACE_ID",
    "IBUDO_WORKSPACE_TAB_ID",
    "IBUDO_PANE_ID",
    "IBUDO_PANE_INDEX",
    "IBUDO_SOCKET_PATH",
    "IBUDO_APP_BOOT_ID",
  ]
  private static let secretFragments = ["TOKEN", "SECRET", "PASSWORD", "KEY", "CREDENTIAL"]

  static func sanitized(_ environment: [String: String]) -> [String: String] {
    environment.filter { key, _ in
      let normalizedKey = key.uppercased()
      return allowedKeys.contains(key)
        && !deniedKeys.contains(normalizedKey)
        && !secretFragments.contains { normalizedKey.contains($0) }
    }
  }
}

struct EmptySessionPaneContextPayloadV1: Codable, Equatable {
}

private struct EmptyCheckCodingKey: CodingKey {
  var stringValue: String
  var intValue: Int?

  init?(stringValue: String) {
    self.stringValue = stringValue
    intValue = nil
  }

  init?(intValue: Int) {
    stringValue = String(intValue)
    self.intValue = intValue
  }
}

struct SessionBrowserPaneContextPayloadV1: Codable, Equatable {
  static let maximumURLLength = 2_048

  var currentURL: URL?
  var profileID: String?
  var title: String?
  var lastCommittedURL: URL?
  // An empty new pane saves no URL; a saved URL dropped by bounds is still invalid.
  private(set) var droppedCurrentURL = false

  private enum CodingKeys: String, CodingKey {
    case currentURL
    case profileID
    case title
    case lastCommittedURL
    case droppedCurrentURL
  }

  init(
    currentURL: URL?,
    profileID: String?,
    title: String?,
    lastCommittedURL: URL?
  ) {
    self.currentURL = Self.bounded(currentURL, limit: Self.maximumURLLength)
    self.droppedCurrentURL = currentURL != nil && self.currentURL == nil
    self.profileID = profileID?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.title = Self.bounded(title, limit: BrowserPaneContext.maximumTitleLength)
    self.lastCommittedURL = Self.sanitizedLastCommittedURL(lastCommittedURL)
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      currentURL: try container.decodeIfPresent(URL.self, forKey: .currentURL),
      profileID: try container.decodeIfPresent(String.self, forKey: .profileID),
      title: try container.decodeIfPresent(String.self, forKey: .title),
      lastCommittedURL: try container.decodeIfPresent(URL.self, forKey: .lastCommittedURL)
    )
    let savedDroppedCurrentURL =
      try container.decodeIfPresent(Bool.self, forKey: .droppedCurrentURL) ?? false
    droppedCurrentURL = droppedCurrentURL || savedDroppedCurrentURL
  }

  init(_ context: BrowserPaneContext) {
    self.init(
      currentURL: context.currentURL,
      profileID: context.profileID.rawValue,
      title: context.title,
      lastCommittedURL: context.lastCommittedURL
    )
  }

  private static func bounded(_ value: String?, limit: Int) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
      !trimmed.isEmpty
    else {
      return nil
    }
    return String(trimmed.prefix(limit))
  }

  private static func bounded(_ url: URL?, limit: Int) -> URL? {
    guard let url, url.absoluteString.count <= limit else {
      return nil
    }
    return url
  }

  private static func sanitizedLastCommittedURL(_ url: URL?) -> URL? {
    guard let url, url.absoluteString.count <= maximumURLLength else {
      return nil
    }

    let resolvedURL = BrowserURLPolicy.resolve(
      url.absoluteString,
      isEmptyNewPane: url.absoluteString == "about:blank"
    )
    switch resolvedURL {
    case .embeddedLoad(let normalizedURL, _):
      return normalizedURL
    case .emptyNewPane:
      return url
    case .externalHandoff, .denied:
      return nil
    }
  }
}

enum FilePreviewSessionContextSanitizer {
  static let maxDisplayNameLength = 256
  static let maxContentTypeIdentifierLength = 128

  static func sanitized(_ context: FilePreviewPaneContext) -> FilePreviewPaneContext {
    var context = context
    context.metadata = context.metadata.map(sanitized)
    return context
  }

  private static func sanitized(
    _ metadata: FilePreviewPersistedMetadata
  ) -> FilePreviewPersistedMetadata {
    FilePreviewPersistedMetadata(
      displayName: bounded(metadata.displayName, maxLength: maxDisplayNameLength),
      detectedType: metadata.detectedType,
      byteCount: metadata.byteCount,
      contentTypeIdentifier: metadata.contentTypeIdentifier.map {
        bounded($0, maxLength: maxContentTypeIdentifierLength)
      }
    )
  }

  private static func bounded(_ value: String, maxLength: Int) -> String {
    value.count <= maxLength ? value : String(value.prefix(maxLength))
  }
}

struct SessionLayoutPayloadV1: Codable, Equatable {
  var version: Int
  var workspaceTabID: String
  var layoutState: WorkspaceTabLayoutState
}

struct SessionRightSidebarPayloadV1: Codable, Equatable {
  var activeMode: String
  var isVisible: Bool
  var modeWidths: [String: Double]

  init(activeMode: String, isVisible: Bool, modeWidths: [String: Double]) {
    self.activeMode = activeMode
    self.isVisible = isVisible
    self.modeWidths = modeWidths
  }

  init(_ state: RightSidebarTabState) {
    activeMode = state.activeMode.rawValue
    isVisible = state.isVisible
    modeWidths = Dictionary(
      uniqueKeysWithValues: state.modeWidths.map { ($0.key.rawValue, $0.value) })
  }

  func runtimeState() -> RightSidebarTabState {
    RightSidebarTabState(
      activeMode: PanelModeID(rawValue: activeMode) ?? .files,
      isVisible: isVisible,
      modeWidths: Dictionary(
        uniqueKeysWithValues: modeWidths.compactMap { key, width in
          PanelModeID(rawValue: key).map { ($0, width) }
        }
      )
    )
  }
}
