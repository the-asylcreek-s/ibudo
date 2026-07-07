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
  var lastProgramTitle: String?
  var focusedPaneContentID: String?
  var lastFocusedTerminalLikePaneContentID: String?
  var focusHistory: [String]
  var sidebarState: SessionRightSidebarPayloadV1
  var createdAt: Date
  var updatedAt: Date

  init(
    version: Int = 1,
    workspaceID: String,
    workspaceTabID: String,
    generatedTitle: String,
    lastProgramTitle: String?,
    focusedPaneContentID: String?,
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
    self.lastProgramTitle = lastProgramTitle
    self.focusedPaneContentID = focusedPaneContentID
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
      lastProgramTitle: tab.paneContents.first { $0.id == tab.focusState.selectedPaneContentID }?
        .terminalContext?.titleMetadata.programTitle,
      focusedPaneContentID: tab.focusState.selectedPaneContentID?.rawValue,
      lastFocusedTerminalLikePaneContentID: tab.focusState.lastFocusedTerminalLikePaneContentID?
        .rawValue,
      focusHistory: tab.focusState.focusHistory.map(\.rawValue),
      sidebarState: SessionRightSidebarPayloadV1(tab.sidebarState),
      createdAt: tab.createdAt,
      updatedAt: tab.updatedAt
    )
  }
}

struct SessionWorkspaceTabPayloadV2: Codable, Equatable {
  var version: Int
  var workspaceID: String
  var workspaceTabID: String
  var generatedTitle: String
  var lastProgramTitle: String?
  var focusedPaneContentID: String?
  var lastFocusedTerminalLikePaneContentID: String?
  var focusHistory: [String]
  var sidebarState: SessionRightSidebarPayloadV1
  var createdAt: Date
  var updatedAt: Date

  init(
    version: Int = 2,
    workspaceID: String,
    workspaceTabID: String,
    generatedTitle: String,
    lastProgramTitle: String?,
    focusedPaneContentID: String?,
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
    self.lastProgramTitle = lastProgramTitle
    self.focusedPaneContentID = focusedPaneContentID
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
      lastProgramTitle: payload.lastProgramTitle,
      focusedPaneContentID: payload.focusedPaneContentID,
      lastFocusedTerminalLikePaneContentID: payload.lastFocusedTerminalLikePaneContentID,
      focusHistory: payload.focusHistory,
      sidebarState: payload.sidebarState,
      createdAt: payload.createdAt,
      updatedAt: payload.updatedAt
    )
  }
}

struct SessionPanePayloadV1: Codable, Equatable {
  var version: Int
  var workspaceTabID: String
  var paneContentID: String
  var kind: String
  var generatedTitle: String
  var lastProgramTitle: String?
  var terminalContext: TerminalPaneContext?
  var sshTerminalContext: SSHTerminalPaneContext?
  var sanitizedEnvironmentOverrides: [String: String]
  var browserContext: EmptySessionPaneContextPayloadV1?
  var filePreviewContext: FilePreviewPaneContext?
  var changesContext: EmptySessionPaneContextPayloadV1?
  var capturedPanelContext: EmptySessionPaneContextPayloadV1?
  var createdAt: Date
  var updatedAt: Date

  init(
    version: Int = 1,
    workspaceTabID: String,
    paneContentID: String,
    kind: String,
    generatedTitle: String,
    lastProgramTitle: String?,
    terminalContext: TerminalPaneContext?,
    sshTerminalContext: SSHTerminalPaneContext? = nil,
    sanitizedEnvironmentOverrides: [String: String],
    browserContext: EmptySessionPaneContextPayloadV1?,
    filePreviewContext: FilePreviewPaneContext?,
    changesContext: EmptySessionPaneContextPayloadV1?,
    capturedPanelContext: EmptySessionPaneContextPayloadV1?,
    createdAt: Date,
    updatedAt: Date
  ) {
    self.version = version
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.kind = kind
    self.generatedTitle = generatedTitle
    self.lastProgramTitle = lastProgramTitle
    self.terminalContext = terminalContext
    self.sshTerminalContext = sshTerminalContext
    self.sanitizedEnvironmentOverrides = sanitizedEnvironmentOverrides
    self.browserContext = browserContext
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
      ? pane.sshTerminalContext.map(Self.freshSSHTerminalContext)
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
      lastProgramTitle: pane.terminalContext?.titleMetadata.programTitle
        ?? pane.sshTerminalContext?.titleMetadata.programTitle,
      terminalContext: terminalContext,
      sshTerminalContext: sshTerminalContext,
      sanitizedEnvironmentOverrides: sanitizedEnvironmentOverrides,
      browserContext: nil,
      filePreviewContext: pane.kind == .filePreview
        ? pane.filePreviewContext.map(FilePreviewSessionContextSanitizer.sanitized)
        : nil,
      changesContext: nil,
      capturedPanelContext: nil,
      createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 0)
    )
  }

  private static func freshSSHTerminalContext(
    _ context: SSHTerminalPaneContext
  ) -> SSHTerminalPaneContext {
    SSHTerminalPaneContext(
      hostIntent: context.hostIntent,
      resolvedDisplayLabel: context.resolvedDisplayLabel,
      requestedRemoteCWD: context.requestedRemoteCWD,
      titleMetadata: context.titleMetadata,
      startupIntent: context.startupIntent
    )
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
