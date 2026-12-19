import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices

extension GitFocusedRepoRuntimeModel {
  func matches(_ receipt: GitSidebarRefreshReceipt) -> Bool {
    guard let context = state.resolvedContext else { return false }
    return sidebarReceipt(for: context) == receipt
  }

  /// A local target is the folder, whichever pane shows it, so its receipts keep the pane that
  /// started the target. Focus moving between panes of the folder is not a new consumer.
  func sidebarReceipt(for context: GitFocusedRepoContext) -> GitSidebarRefreshReceipt? {
    let origin = context.belongsToSourcePane ? nil : receiptOrigin
    return try? GitSidebarRefreshReceipt(
      workspaceID: context.workspaceID,
      workspaceTabID: context.workspaceTabID,
      sourcePaneContentID: origin?.pane ?? context.sourcePaneContentID,
      resolvedContextGeneration: context.contextGeneration,
      terminalProviderGeneration: origin == nil
        ? context.terminalProviderGeneration : origin?.providerGeneration,
      repositoryID: context.repositoryID,
      repoRoot: context.repoRoot
    )
  }

  func publishCoordinatedRefresh(
    _ outcome: GitRepositoryRefreshOutcome,
    receipt: GitSidebarRefreshReceipt,
    effect: GitRepositoryRefreshEffect,
    slices: Set<GitRepositoryRefreshSlice>
  ) {
    guard matches(receipt) else { return }
    let userAction: RefreshKind
    if effect.triggers.contains(.manual) {
      userAction = .manual
    } else if effect.triggers.contains(.mutation), let operationID = effect.operationIDs.first {
      userAction = .mutation(operationID)
    } else {
      userAction = .automatic
    }
    applyRefreshOutcome(
      outcome,
      contextGeneration: receipt.resolvedContextGeneration,
      userAction: userAction,
      slices: slices,
      changedPaths: effect.diffContentPaths
    )
  }

  /// Notes a working tree change in the context's log, even for a failed or stale refresh, so the
  /// next good reload re-reads what this one named. Returns the updated context.
  @discardableResult
  func recordContentChange(
    _ changedPaths: GitChangedPaths, slices: Set<GitRepositoryRefreshSlice>
  ) -> GitFocusedRepoContext? {
    guard slices.contains(.workingTree), var context = state.resolvedContext,
      var changes = context.contentChanges
    else { return state.resolvedContext }
    changes.record(changedPaths)
    context.contentChanges = changes
    if case .refreshFailed(_, let error) = state {
      state = .refreshFailed(context: context, error: error)
    } else {
      state = .resolved(context)
    }
    return context
  }

  func requestCoordinatedRefresh(
    effect: GitRepositoryRefreshEffect,
    originatingPresentationGeneration: Int? = nil,
    originatingReceipt: GitSidebarRefreshReceipt? = nil,
    onResolvedSlices: @escaping GitFocusedRepoRefreshResolution = { _ in }
  ) async -> GitFocusedRepoRefreshAcceptance {
    guard let coordinatedRefresh else {
      return .unavailable
    }
    let receipt: GitSidebarRefreshReceipt
    if let originatingReceipt {
      receipt = originatingReceipt
    } else if let context = state.resolvedContext, let currentReceipt = sidebarReceipt(for: context)
    {
      receipt = currentReceipt
    } else {
      return .unavailable
    }
    let originatingPresentationWasCurrent =
      originatingPresentationGeneration.map { nativePresentation.generation == $0 } ?? true
    let originatingReceiptWasCurrent = matches(receipt)
    let resolveSlicesIfCurrent: GitFocusedRepoRefreshResolution = { [weak self] slices in
      guard self?.matches(receipt) == true else { return }
      onResolvedSlices(slices)
    }
    let acceptance = await coordinatedRefresh(
      receipt.repositoryID,
      effect,
      receipt,
      resolveSlicesIfCurrent
    )
    guard originatingPresentationWasCurrent, originatingReceiptWasCurrent else {
      return .superseded
    }
    return acceptance
  }
}
