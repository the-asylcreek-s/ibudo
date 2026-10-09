import Foundation
import IbudoCommands
import IbudoCore

extension TerminalToolRuntimeCoordinator {
  func addCommentFromRegisteredNvim(
    _ request: NvimAddCommentRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    let target: NvimRuntimeTarget
    switch nvimTarget(paneID: nil, context: context) {
    case .success(let resolved): target = resolved
    case .failure(let unavailable): return .unavailable(unavailable)
    }
    guard let owner = paneOwner(for: target.paneID),
      owner.workspaceID == target.workspaceID, owner.workspaceTabID == target.workspaceTabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == target.workspaceTabID })
    else { return .unavailable(nvimActionUnavailable("nvim_instance_missing")) }
    let policy = NvimTrustedFilePolicy(
      registeredCWD: target.provider.workingDirectory,
      acceptedWorkspaceRoots: context.repo.map { [$0.root] } ?? [],
      currentFilePath: target.provider.currentFilePath,
      bufferFilePaths: target.provider.bufferFilePaths
    )
    guard let location = try? LocalFileLocation(path: request.path), policy.accepts(location.path) else {
      return nvimCommentFailure("nvim_path_outside_trusted_context")
    }
    guard let comment = try? ComposerSourceComment(
      id: request.id, location: location, lineRange: request.lineRange,
      selectedText: request.selectedText, commentText: request.commentText
    ) else { return nvimCommentFailure("invalid_nvim_comment") }
    if let existing = tab.composerState.composerDraft.sourceComments.first(where: { $0.id == comment.id }) {
      guard existing == comment else { return nvimCommentFailure("nvim_comment_id_collision") }
    } else {
      owner.tabStore.addComposerSourceComment(comment, for: target.workspaceTabID)
    }
    return .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.add_comment"))
  }

  private func nvimCommentFailure(_ code: String) -> ActionDispatchResult {
    let message = "Nvim source comment rejected: \(code)."
    return .failed(ActionDispatchFailure(message: message, diagnostic: ActionDispatchDiagnostic(
      actionID: "tool.nvim.add_comment", domain: .terminal, severity: .error,
      recovery: .needsUserAction, message: message, diagnosticCode: code
    )))
  }
}
