import Foundation
import IbudoCommands
import IbudoCore

extension IbudoRuntime {
  func addRemoteNvimComment(_ wire: RemoteNvimCommentRequest) -> RemoteNvimCommentResult {
    let paneID = PaneContentID(wire.address.paneContentID)
    guard !Task.isCancelled,
      let owner = terminalToolRuntimeCoordinator.paneOwner(for: paneID),
      let tab = owner.tabStore.tabs.first(where: { $0.id == owner.workspaceTabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID }),
      let launch = pane.sshTerminalContext?.launchIdentity,
      let source = refreshedTerminalLikeContext(paneID: paneID, tabID: tab.id)?
        .resolvedTerminalContext,
      let registration = source.selectedRemoteTool, wire.matches(registration),
      registration.currentFile == wire.comment.path
        || registration.buffers.contains(wire.comment.path),
      let root = source.contextTarget.path,
      let remoteRuntime = filePreviewRuntimeStore.remoteRuntime
    else { return .rejected("stale_tool_context") }
    do {
      let request = try NvimAddCommentRequest(payload: wire.comment.actionPayload)
      let target = source.contextTarget
      let location = try RemoteFileLocation(
        sourcePaneContentID: paneID, launchIdentity: launch, rootPath: root, path: request.path)
      _ = try terminalRuntimeRegistry.captureRemotePreviewSource(target: target)
      try remoteRuntime.capture(location, target: target)
      guard let capturedTarget = remoteRuntime.commentTarget(for: location) else {
        return .rejected("stale_tool_context")
      }
      let comment = try ComposerSourceComment(
        id: request.id, location: .remote(location), lineRange: request.lineRange,
        selectedText: request.selectedText, commentText: request.commentText,
        remoteTarget: capturedTarget)
      if let existing = tab.composerState.composerDraft.sourceComments.first(where: {
        $0.id == comment.id
      }) {
        guard existing == comment else { return .rejected("nvim_comment_id_collision") }
      }
      if !tab.composerState.composerDraft.sourceComments.contains(where: { $0.id == comment.id }) {
        owner.tabStore.addComposerSourceComment(comment, for: tab.id)
        workspaceProjectionInvalidationObserver?()
      }
      return .accepted
    } catch { return .rejected("invalid_nvim_comment") }
  }
}
