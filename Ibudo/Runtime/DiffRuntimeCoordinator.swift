import AppKit
import Combine
import IbudoAppShell
import IbudoCore
import IbudoDiffRuntime
import IbudoPaneRuntime
import SwiftUI

@MainActor
final class DiffRuntimePaneModel: ObservableObject {
  enum State: Equatable {
    case loading
    case unavailable
    case ready
    case recovering
    case degraded
  }

  @Published private(set) var state: State = .loading
  @Published private(set) var hostView: NSView?
  let handle: DiffRendererRuntimeHandle
  private let request: DiffDocumentRequest
  private let persistedRestoreState: ChangesPaneRendererRestoreState
  private var loadTask: Task<Void, Never>?
  private var retryTask: Task<Void, Never>?
  private var retryOperationID: UUID?
  private var stateObservation: DiffRendererRuntimeStateObservation?

  init(
    handle: DiffRendererRuntimeHandle,
    request: DiffDocumentRequest,
    persistedRestoreState: ChangesPaneRendererRestoreState
  ) {
    self.handle = handle
    self.request = request
    self.persistedRestoreState = persistedRestoreState
    stateObservation = handle.observeState { [weak self] state in
      guard let self else { return }
      switch state {
      case .degraded:
        self.state = .degraded
      case .ready, .hidden:
        self.hostView = handle.hostView
        self.state = .ready
      case .recovering:
        self.hostView = handle.hostView
        self.state = .recovering
      case .released:
        self.state = .unavailable
      case .idle:
        break
      }
    }
  }

  func load() {
    guard loadTask == nil else { return }
    loadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        try await handle.render(
          request: request,
          persistedRestoreState: persistedRestoreState
        )
        guard !Task.isCancelled else { return }
        hostView = handle.hostView
        state = .ready
      } catch is CancellationError {
      } catch {
        guard !Task.isCancelled else { return }
        state = .degraded
      }
    }
  }

  func retry() {
    guard retryTask == nil else { return }
    let operationID = UUID()
    retryOperationID = operationID
    state = .recovering
    let handle = handle
    retryTask = Task { @MainActor [weak self] in
      do {
        try await handle.retry()
        guard let self, self.ownsRetry(operationID) else { return }
        self.hostView = handle.hostView
        self.state = .ready
      } catch {
        guard let self, self.ownsRetry(operationID) else { return }
        if self.state != .degraded { self.state = .degraded }
      }
      self?.finishRetry(operationID)
    }
  }

  func cancel() {
    loadTask?.cancel()
    loadTask = nil
    retryOperationID = nil
    retryTask?.cancel()
    retryTask = nil
    handle.cancelDocumentRequest()
    stateObservation?.cancel()
    stateObservation = nil
  }

  deinit {
    loadTask?.cancel()
    loadTask = nil
    retryTask?.cancel()
    retryTask = nil
    retryOperationID = nil
  }

  private func ownsRetry(_ operationID: UUID) -> Bool {
    !Task.isCancelled && retryOperationID == operationID
  }

  private func finishRetry(_ operationID: UUID) {
    guard retryOperationID == operationID else { return }
    retryOperationID = nil
    retryTask = nil
  }
}

@MainActor
final class DiffRuntimeCoordinator {
  typealias DocumentProviderFactory =
    @MainActor (ChangesPaneContext) -> any DiffDocumentProviding

  private let workspaceStore: WorkspaceStore
  private let runtimeStore: DiffRendererRuntimeStore
  private let documentProviderFactory: DocumentProviderFactory
  private var models: [PaneContentID: DiffRuntimePaneModel] = [:]
  private var isTerminating = false

  init(
    workspaceStore: WorkspaceStore,
    runtimeStore: DiffRendererRuntimeStore,
    documentProviderFactory: @escaping DocumentProviderFactory
  ) {
    self.workspaceStore = workspaceStore
    self.runtimeStore = runtimeStore
    self.documentProviderFactory = documentProviderFactory
  }

  convenience init(
    workspaceStore: WorkspaceStore,
    runtimeStore: DiffRendererRuntimeStore,
    documentProvider: any DiffDocumentProviding
  ) {
    self.init(
      workspaceStore: workspaceStore,
      runtimeStore: runtimeStore,
      documentProviderFactory: { _ in documentProvider })
  }

  func paneContentRenderer(
    claimPaneFocus: @escaping @MainActor (PaneContentID) -> Bool
  ) -> (PaneContentRenderRequest) -> AnyView {
    { [weak self] request in
      guard let self, let context = request.paneContent.changesContext else {
        return AnyView(DiffRendererUnavailableView())
      }
      guard !self.isTerminating else { return AnyView(DiffRendererUnavailableView()) }
      let model = self.model(for: request.paneContentID, context: context)
      model.handle.setPaneFocusClaim { claimPaneFocus(request.paneContentID) }
      model.handle.setVisible(request.isVisible)
      model.load()
      return AnyView(
        DiffRuntimePaneBridge(
          model: model,
          isVisible: request.isVisible,
          isKeyboardFocused: request.isKeyboardFocused,
          claimPaneFocus: { claimPaneFocus(request.paneContentID) }
        ))
    }
  }

  func releaseRuntime(for paneID: PaneContentID) {
    models.removeValue(forKey: paneID)?.cancel()
    Task { @MainActor in await runtimeStore.releaseHandle(for: paneID.rawValue) }
  }

  func scheduleReconcile() {
    Task { @MainActor [weak self] in await self?.reconcile() }
  }

  func releaseAll() async {
    models.values.forEach { $0.cancel() }
    models.removeAll()
    await runtimeStore.releaseAll()
  }

  func commitRestoreHints() async {
    for (paneID, model) in models {
      guard let hints = await model.handle.validatedRestoreHints(),
        let owner = workspaceStore.workspace(containingPaneContentID: paneID),
        let tabID = owner.workspaceTabID,
        let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
        let pane = tab.paneContents.first(where: { $0.id == paneID }),
        let context = pane.changesContext
      else { continue }
      var updatedPane = pane
      updatedPane.changesContext = context.replacingRendererRestoreState(
        ChangesPaneRendererRestoreState(values: Self.values(from: hints)))
      _ = owner.tabStore.replacePaneContent(paneID, with: updatedPane, in: tabID)
    }
  }

  func beginTermination() {
    guard !isTerminating else { return }
    isTerminating = true
    models.values.forEach { $0.cancel() }
  }

  func state(for paneID: PaneContentID) -> DiffRuntimePaneModel.State? {
    models[paneID]?.state
  }

  var runtimeCount: Int { runtimeStore.count }

  private func model(
    for paneID: PaneContentID,
    context: ChangesPaneContext
  ) -> DiffRuntimePaneModel {
    if let existing = models[paneID] { return existing }
    let provider = documentProviderFactory(context)
    let handle = runtimeStore.prepareHandle(
      for: paneID.rawValue,
      documentProvider: provider)
    let request = DiffDocumentRequest(
      requestID: UUID().uuidString,
      paneID: paneID.rawValue,
      documentID: "diff-document:\(paneID.rawValue)",
      generation: 0
    )
    let model = DiffRuntimePaneModel(
      handle: handle,
      request: request,
      persistedRestoreState: context.rendererRestoreState
    )
    models[paneID] = model
    return model
  }

  private func reconcile() async {
    let livePaneIDs = Set(
      workspaceStore.workspaces.flatMap { workspace in
        workspace.tabStore.tabs.flatMap { tab in
          tab.paneContents.compactMap { pane in
            pane.kind == .changes ? pane.id : nil
          }
        }
      })
    for paneID in Set(models.keys).subtracting(livePaneIDs) {
      models.removeValue(forKey: paneID)?.cancel()
    }
    await runtimeStore.reconcile(livePaneIDs: Set(livePaneIDs.map(\.rawValue)))
  }

  private static func values(from hints: DiffRestoreHints) -> [String: String] {
    var values: [String: String] = [:]
    if let focused = hints.focusedTarget {
      values["focused_file"] = focused.fileID
      values["focused_hunk"] = focused.hunkID
      values["focused_line"] = focused.lineID
    }
    if let selection = hints.selection {
      values["selection_start_file"] = selection.start.fileID
      values["selection_start_line"] = selection.start.lineID
      values["selection_start_side"] = selection.start.side.rawValue
      values["selection_start_offset"] = String(selection.start.offset)
      values["selection_end_file"] = selection.end.fileID
      values["selection_end_line"] = selection.end.lineID
      values["selection_end_side"] = selection.end.side.rawValue
      values["selection_end_offset"] = String(selection.end.offset)
    }
    return values
  }
}

extension ChangesPaneContext {
  fileprivate func replacingRendererRestoreState(
    _ rendererRestoreState: ChangesPaneRendererRestoreState
  ) -> ChangesPaneContext {
    ChangesPaneContext(
      repoRoot: repoRoot,
      sourceWorkspaceID: sourceWorkspaceID,
      sourceWorkspaceTabID: sourceWorkspaceTabID,
      sourcePaneContentID: sourcePaneContentID,
      openedFromPanelMode: openedFromPanelMode,
      selectedFile: selectedFile,
      diffMode: diffMode,
      displayMode: displayMode,
      rendererRestoreState: rendererRestoreState
    )
  }
}

@MainActor
private struct DiffRuntimePaneBridge: View {
  @ObservedObject var model: DiffRuntimePaneModel
  let isVisible: Bool
  let isKeyboardFocused: Bool
  let claimPaneFocus: @MainActor () -> Bool

  var body: some View {
    Group {
      switch model.state {
      case .loading:
        ProgressView("Preparing Changes…")
      case .unavailable:
        DiffRendererUnavailableView()
      case .degraded:
        VStack(spacing: 8) {
          Text("Changes renderer is unavailable.")
          Button("Retry") { model.retry() }
        }
      case .ready, .recovering:
        DiffRendererNativeHost(
          runtimeView: model.hostView,
          isVisible: isVisible,
          isKeyboardFocused: isKeyboardFocused,
          claimPaneFocus: claimPaneFocus,
          setRuntimeVisible: model.handle.setVisible,
          focusRuntime: { _ = model.handle.focus() },
          attachmentDidChange: model.handle.attachmentDidChange
        )
      }
    }
    .onAppear { model.handle.setVisible(isVisible) }
    .onDisappear { model.handle.setVisible(false) }
  }
}

private struct DiffRendererUnavailableView: View {
  var body: some View {
    ContentUnavailableView(
      "Changes Unavailable",
      systemImage: "arrow.left.arrow.right",
      description: Text("Repository diff content will be provided by the next Git workflow.")
    )
  }
}

extension IbudoRuntime {
  func diffPaneContentRenderer() -> (PaneContentRenderRequest) -> AnyView {
    diffRuntimeCoordinator.paneContentRenderer { [weak self] paneID in
      guard let self else { return false }
      let result = focusPaneKeyboardOwner(
        paneID,
        context: currentActionContext(),
        reason: .paneFocusAction
      )
      if case .succeeded = result { return true }
      return false
    }
  }

  func releaseDiffRuntime(for paneID: PaneContentID) {
    diffRuntimeCoordinator.releaseRuntime(for: paneID)
  }

  func scheduleDiffRuntimeReconcile() {
    diffRuntimeCoordinator.scheduleReconcile()
  }
}
