import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import Observation

struct FilePreviewRuntimeWorkspaceSnapshot: Sendable {
  var workspaceID: WorkspaceID
  var tabs: [WorkspaceTabRecord]
}

struct FilePreviewRuntimeContextUpdate: Equatable, Sendable {
  var workspaceID: WorkspaceID
  var tabID: WorkspaceTabID
  var paneID: PaneContentID
  var context: FilePreviewPaneContext
}

@MainActor
@Observable
final class FilePreviewRuntimeStore {
  private var models: [PaneContentID: FilePreviewRuntimeModel] = [:]
  @ObservationIgnored private let loader: FilePreviewRuntimeLoader
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored private let contextUpdateHandler:
    @MainActor (FilePreviewRuntimeContextUpdate) -> Void

  init(
    service: LocalFilePreviewService = LocalFilePreviewService(),
    traceRecorder: RuntimeTraceRecorder?,
    contextUpdateHandler: @escaping @MainActor (FilePreviewRuntimeContextUpdate) -> Void = { _ in }
  ) {
    self.loader = { request in
      await service.load(request)
    }
    self.traceRecorder = traceRecorder
    self.contextUpdateHandler = contextUpdateHandler
  }

  init(
    loader: @escaping FilePreviewRuntimeLoader,
    traceRecorder: RuntimeTraceRecorder?,
    contextUpdateHandler: @escaping @MainActor (FilePreviewRuntimeContextUpdate) -> Void = { _ in }
  ) {
    self.loader = loader
    self.traceRecorder = traceRecorder
    self.contextUpdateHandler = contextUpdateHandler
  }

  func model(for paneID: PaneContentID) -> FilePreviewRuntimeModel? {
    models[paneID]
  }

  func reconcile(workspaces: [FilePreviewRuntimeWorkspaceSnapshot]) async {
    var livePaneIDs = Set<PaneContentID>()
    var modelsToLoad: [FilePreviewRuntimeModel] = []

    for workspace in workspaces {
      for tab in workspace.tabs {
        for pane in tab.paneContents where pane.kind == .filePreview {
          guard let context = pane.filePreviewContext else {
            continue
          }
          livePaneIDs.insert(pane.id)
          if let model = models[pane.id] {
            if model.contextAffectsLoad(context) {
              model.replaceContext(context)
              modelsToLoad.append(model)
            } else {
              model.updateContextWithoutReload(context)
            }
          } else {
            let model = FilePreviewRuntimeModel(
              workspaceID: workspace.workspaceID,
              tabID: tab.id,
              paneID: pane.id,
              context: context,
              loader: loader,
              traceRecorder: traceRecorder
            )
            models[pane.id] = model
            modelsToLoad.append(model)
          }
        }
      }
    }

    for paneID in models.keys where !livePaneIDs.contains(paneID) {
      models[paneID]?.close()
      models[paneID] = nil
    }

    for model in modelsToLoad {
      if await model.load() {
        emitContextUpdate(for: model)
      }
    }
  }

  @discardableResult
  func refresh(paneID: PaneContentID) async -> Bool {
    guard let model = models[paneID] else {
      return false
    }
    guard await model.refresh() else {
      return false
    }
    emitContextUpdate(for: model)
    return true
  }

  private func emitContextUpdate(for model: FilePreviewRuntimeModel) {
    contextUpdateHandler(
      FilePreviewRuntimeContextUpdate(
        workspaceID: model.workspaceID,
        tabID: model.tabID,
        paneID: model.paneID,
        context: model.context
      )
    )
  }
}
