import AppKit
import IbudoCore

struct Entry {
  var paneContentID: PaneContentID
  var state: TerminalRuntimeState
  var workspaceTabID: WorkspaceTabID?
  var requestedCWD: String?
  var failureCode: TerminalRuntimeFailureCode?
  var closeResult: TerminalClosePolicyResult?
  var pendingConfirmationPrompt: ActionConfirmationPrompt?
  var pendingConfirmationPromptBeforeClose: ActionConfirmationPrompt?
  var stateBeforeClose: TerminalRuntimeState?
  var prepareResult: TerminalPrepareResult
  var metadataSnapshot: TerminalMetadataSnapshot
  var runtimeMetadataSnapshot: TerminalRuntimeMetadataSnapshot
  var titleSourceOverride: TerminalTitleSource?
  var hasUserTitleOverride: Bool
  var lastProcessExitSource: TerminalProcessExitReportSource?
  var lastProcessExitStatus: TerminalProcessExitStatus?
  var lastProcessExitRuntimeDurationNanos: UInt64?
  var isSSH: Bool
  var userClosePreflightAccepted: Bool
  var userClosePreflightWasConfirmed: Bool
  var userClosePreflightIdentity: UserClosePreflightIdentity?

  init(
    paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    workspaceTabID: WorkspaceTabID? = nil,
    requestedCWD: String? = nil,
    failureCode: TerminalRuntimeFailureCode? = nil,
    closeResult: TerminalClosePolicyResult? = nil,
    pendingConfirmationPrompt: ActionConfirmationPrompt? = nil,
    pendingConfirmationPromptBeforeClose: ActionConfirmationPrompt? = nil,
    stateBeforeClose: TerminalRuntimeState? = nil,
    prepareResult: TerminalPrepareResult? = nil,
    metadataSnapshot: TerminalMetadataSnapshot = TerminalMetadataSnapshot(),
    runtimeMetadataSnapshot: TerminalRuntimeMetadataSnapshot = TerminalRuntimeMetadataSnapshot(),
    titleSourceOverride: TerminalTitleSource? = nil,
    hasUserTitleOverride: Bool = false,
    lastProcessExitSource: TerminalProcessExitReportSource? = nil,
    lastProcessExitStatus: TerminalProcessExitStatus? = nil,
    lastProcessExitRuntimeDurationNanos: UInt64? = nil,
    isSSH: Bool = false,
    userClosePreflightAccepted: Bool = false,
    userClosePreflightWasConfirmed: Bool = false,
    userClosePreflightIdentity: UserClosePreflightIdentity? = nil
  ) {
    self.paneContentID = paneContentID
    self.state = state
    self.workspaceTabID = workspaceTabID
    self.requestedCWD = requestedCWD
    self.failureCode = failureCode
    self.closeResult = closeResult
    self.pendingConfirmationPrompt = pendingConfirmationPrompt
    self.pendingConfirmationPromptBeforeClose = pendingConfirmationPromptBeforeClose
    self.stateBeforeClose = stateBeforeClose
    self.metadataSnapshot = metadataSnapshot
    if self.metadataSnapshot.requestedCWD.isEmpty, let requestedCWD {
      self.metadataSnapshot.requestedCWD = requestedCWD
    }
    self.runtimeMetadataSnapshot = runtimeMetadataSnapshot
    self.titleSourceOverride = titleSourceOverride
    self.hasUserTitleOverride = hasUserTitleOverride
    self.lastProcessExitSource = lastProcessExitSource
    self.lastProcessExitStatus = lastProcessExitStatus
    self.lastProcessExitRuntimeDurationNanos = lastProcessExitRuntimeDurationNanos
    self.isSSH = isSSH
    self.userClosePreflightAccepted = userClosePreflightAccepted
    self.userClosePreflightWasConfirmed = userClosePreflightWasConfirmed
    self.userClosePreflightIdentity = userClosePreflightIdentity
    self.prepareResult =
      prepareResult
      ?? TerminalPrepareResult(
        handleID: paneContentID,
        paneContentID: paneContentID,
        state: state,
        failureCode: failureCode
      )
  }

  var isLive: Bool {
    switch state {
    case .recorded, .pendingSurface, .waitingForWindow, .waitingForSize, .running:
      true
    case .closing, .destroyed, .failed:
      false
    }
  }

  var canClose: Bool {
    switch state {
    case .recorded, .pendingSurface, .waitingForWindow, .waitingForSize, .running:
      true
    case .closing, .destroyed, .failed:
      false
    }
  }

  mutating func resetUserClosePreflight() {
    pendingConfirmationPrompt = nil
    userClosePreflightAccepted = false
    userClosePreflightWasConfirmed = false
    userClosePreflightIdentity = nil
  }
}

struct UserClosePreflightIdentity: Equatable {
  let runtimeState: TerminalRuntimeState
  let sshGeneration: SSHProcessGeneration?
  let sshProcessState: SSHProcessState?
}

@MainActor
final class AppKitTerminalPasteboard: TerminalPasteboard {
  private let pasteboard: NSPasteboard
  private let itemFactory: () -> NSPasteboardItem

  init(
    pasteboard: NSPasteboard = .general,
    itemFactory: @escaping () -> NSPasteboardItem = { NSPasteboardItem() }
  ) {
    self.pasteboard = pasteboard
    self.itemFactory = itemFactory
  }

  func snapshot() -> TerminalPasteboardSnapshot? {
    let itemSnapshots = pasteboard.pasteboardItems?.map(TerminalPasteboardItemSnapshot.snapshot)
    guard itemSnapshots?.contains(nil) != true else {
      return nil
    }

    return TerminalPasteboardSnapshot(
      string: pasteboard.string(forType: .string),
      items: itemSnapshots?.compactMap(\.self) ?? []
    )
  }

  func writeString(_ string: String) -> Bool {
    pasteboard.clearContents()
    return pasteboard.setString(string, forType: .string)
  }

  func canRestore(_ snapshot: TerminalPasteboardSnapshot) -> Bool {
    guard !snapshot.items.isEmpty else {
      return true
    }

    for snapshotItem in snapshot.items {
      let item = itemFactory()
      guard snapshotItem.restore(to: item) else {
        return false
      }
    }
    return true
  }

  func restore(_ snapshot: TerminalPasteboardSnapshot) -> Bool {
    guard !snapshot.items.isEmpty else {
      guard let string = snapshot.string else {
        pasteboard.clearContents()
        return true
      }
      pasteboard.clearContents()
      return pasteboard.setString(string, forType: .string)
    }

    var items: [NSPasteboardItem] = []
    for snapshotItem in snapshot.items {
      let item = itemFactory()
      guard snapshotItem.restore(to: item) else {
        return false
      }
      items.append(item)
    }

    pasteboard.clearContents()
    return pasteboard.writeObjects(items)
  }
}

extension NSPasteboardItem: TerminalPasteboardItemReading, TerminalPasteboardItemWriting {
  var pasteboardTypeNames: [String] {
    types.map(\.rawValue)
  }

  func data(forTypeName typeName: String) -> Data? {
    data(forType: NSPasteboard.PasteboardType(typeName))
  }

  func setData(_ data: Data, forTypeName typeName: String) -> Bool {
    setData(data, forType: NSPasteboard.PasteboardType(typeName))
  }
}

extension TerminalRuntimeRegistry {
  public func forwardedUploadAttachment(
    _ paneID: PaneContentID, requireInput: Bool = false
  ) -> SSHProcessGeneration? {
    (adapter as? GhosttyTerminalRuntimeAdapter)?.forwardedUploadAttachment(
      paneID, requireInput: requireInput)
  }

  /// The server is reachable again: terminals waiting to retry connect now.
  public func reconnectForwardedTerminals() {
    (adapter as? GhosttyTerminalRuntimeAdapter)?.reconnectForwardedTerminals()
  }
}
