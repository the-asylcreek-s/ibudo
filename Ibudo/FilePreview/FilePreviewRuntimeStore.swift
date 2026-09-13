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
  @ObservationIgnored var remoteRuntime: RemoteFilePreviewRuntime?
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
    let remoteLocations = Set(
      workspaces.flatMap { $0.tabs }.flatMap { $0.paneContents }
        .compactMap { $0.filePreviewContext?.location.remote })
    remoteRuntime?.retainLocations(remoteLocations)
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
              if let location = context.location.remote,
                remoteRuntime?.hasInvalidBinding(location) == true
              {
                model.invalidateRemoteContext()
              }
            }
          } else {
            let model = FilePreviewRuntimeModel(
              workspaceID: workspace.workspaceID,
              tabID: tab.id,
              paneID: pane.id,
              context: context,
              loader: { [weak self] request in
                guard let self else {
                  return FilePreviewRuntimeLoadResult(
                    request: request, resolution: .remoteUnavailable,
                    metadata: FilePreviewPersistedMetadata(
                      displayName: "File", detectedType: .unsupported), content: .empty)
                }
                return await self.load(request)
              },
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
    if let location = model.context.location.remote { remoteRuntime?.prepareRecovery(location) }
    guard await model.refresh() else {
      return false
    }
    emitContextUpdate(for: model)
    return true
  }

  private func load(_ request: FilePreviewRuntimeLoadRequest) async -> FilePreviewRuntimeLoadResult
  {
    if request.identity.location.remote != nil {
      if let remoteRuntime { return await remoteRuntime.load(request) }
      return FilePreviewRuntimeLoadResult(
        request: request, resolution: .remoteUnavailable,
        metadata: FilePreviewPersistedMetadata(
          displayName: "Remote file", detectedType: .unsupported),
        content: .empty)
    }
    return await loader(request)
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
