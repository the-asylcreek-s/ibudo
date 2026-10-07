import Foundation
import Observation
import IbudoAppShell
import IbudoCore
import IbudoPaneRuntime

@MainActor
final class ComposerPaletteObservation {
  private weak var controller: CommandPaletteController?
  private let runtimeReference: RuntimeReference
  private weak var store: WorkspaceTabStore?
  private var token: UUID?
  private var pendingRefresh = false

  init(controller: CommandPaletteController, runtimeReference: RuntimeReference) {
    self.controller = controller
    self.runtimeReference = runtimeReference
  }

  func start() { trackChanges() }

  private func trackChanges() {
    if let token { store?.removeComposerDraftObserver(token) }
    token = nil
    store = nil
    if let controller, controller.isOpen, let tabID = controller.openedContext?.workspaceTab?.id,
      let store = runtimeReference.runtime?.tabStore(containing: tabID) {
      self.store = store
      token = store.observeComposerDraft { [weak self] changedTabID in
        guard changedTabID == tabID else { return }
        self?.scheduleRefresh(tabID: tabID)
      }
    }
    withObservationTracking {
      _ = controller?.isOpen
      _ = controller?.openedContext
    } onChange: {
      Task { @MainActor [self] in trackChanges() }
    }
  }

  private func scheduleRefresh(tabID: WorkspaceTabID) {
    guard !pendingRefresh else { return }
    pendingRefresh = true
    Task { @MainActor [weak self] in
      guard let self else { return }
      pendingRefresh = false
      guard controller?.isOpen == true, controller?.openedContext?.workspaceTab?.id == tabID else { return }
      controller?.refreshResultsIfOpen()
    }
  }
}
