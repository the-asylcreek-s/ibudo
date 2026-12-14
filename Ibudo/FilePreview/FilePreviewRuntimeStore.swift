import AppKit
import Foundation
import IbudoCore
import IbudoAppShell
import IbudoCommands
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
  /// One-off scroll requests from opened links. Not persisted, so a restored session never jumps.
  private(set) var reveals: [PaneContentID: FilePreviewRevealRequest] = [:]
  @ObservationIgnored private var revealNonce: UInt64 = 0
  @ObservationIgnored let textContainers = FilePreviewTextContainerCache()
  @ObservationIgnored var openCapturedComment:
    (@MainActor @Sendable (FilePreviewLocation, ActionContextSnapshot) -> FilePreviewActionResult)?
  @ObservationIgnored var openCapturedCommentAsync:
    (@MainActor @Sendable (FilePreviewLocation, ActionContextSnapshot) async -> FilePreviewActionResult)?
  @ObservationIgnored var remoteRuntime: RemoteFilePreviewRuntime?
  @ObservationIgnored var recoveryContextUpdateHandler:
    @MainActor (FilePreviewRuntimeContextUpdate, FilePreviewLocation) -> Bool = { _, _ in false }
  @ObservationIgnored private let loader: FilePreviewRuntimeLoader
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored var contextUpdateHandler:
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

  func requestReveal(line: Int, in paneID: PaneContentID) {
    revealNonce &+= 1
    reveals[paneID] = FilePreviewRevealRequest(line: line, nonce: revealNonce)
  }

  func removeAll() {
    reveals.removeAll()
    for model in models.values {
      model.close()
      textContainers.discard(model.paneID)
    }
    models.removeAll()
  }

  func reconcile(workspaceStore: WorkspaceStore) async {
    await reconcile(
      workspaces: workspaceStore.workspaces.map {
        FilePreviewRuntimeWorkspaceSnapshot(workspaceID: $0.id, tabs: $0.tabStore.tabs)
      },
      canLoadRemotePreview: { paneID in
        workspaceStore.selectedWorkspace?.tabStore.selectedTab?.isPaneVisible(paneID) == true
      })
  }

  func reconcile(
    workspaces: [FilePreviewRuntimeWorkspaceSnapshot], reloadInterrupted: Bool = false,
    canLoadRemotePreview: (PaneContentID) -> Bool = { _ in true }
  ) async {
    LinkTiming.log("preview_task_start")
    var livePaneIDs = Set<PaneContentID>()
    let remoteLocations = Set(
      workspaces.flatMap { $0.tabs }.flatMap { $0.paneContents }
        .compactMap { $0.filePreviewContext?.location.remote })
    let commentLocations = Set(workspaces.flatMap { $0.tabs }.flatMap {
      $0.composerState.composerDraft.sourceComments.compactMap { $0.location.remote }
    })
    remoteRuntime?.retainLocations(remoteLocations.union(commentLocations))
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
              switch model.state {
              case .idle: modelsToLoad.append(model)
              case .loading where reloadInterrupted: modelsToLoad.append(model)
              default: break
              }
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

    for paneID in reveals.keys where !livePaneIDs.contains(paneID) {
      reveals[paneID] = nil
    }
    for paneID in models.keys where !livePaneIDs.contains(paneID) {
      models[paneID]?.close()
      models[paneID] = nil
      textContainers.discard(paneID)
    }

    for model in modelsToLoad {
      guard !model.isClosed, !Task.isCancelled, reloadInterrupted || model.state == .idle
      else { continue }
      if model.context.location.remote != nil, !canLoadRemotePreview(model.paneID) { continue }
      model.skipNextWatchAttachRefresh = true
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
    if let location = model.context.location.remote, let remoteRuntime {
      let recovery = remoteRuntime.prepareRecovery(location)
      switch recovery {
      case .matched(let recovered):
        if recovered != location {
          var context = model.context
          context.location = .remote(recovered)
          let update = FilePreviewRuntimeContextUpdate(
            workspaceID: model.workspaceID, tabID: model.tabID, paneID: model.paneID,
            context: context)
          let submitted = recoveryContextUpdateHandler(update, .remote(location))
          traceRecovery(submitted ? "matched" : "stale_context")
          return submitted
        }
        traceRecovery("matched")
      case .unavailable:
        traceRecovery("unavailable")
        model.invalidateRemoteContext()
        emitContextUpdate(for: model)
        return true
      }
    }
    guard await model.refresh() else {
      return false
    }
    emitContextUpdate(for: model)
    return true
  }

  /// Loads an image that the markdown preview in `paneID` links to, on the preview's own host.
  /// Viewer-disk previews never come here: they read their images from this Mac directly.
  func loadLinkedImage(path: String, paneID: PaneContentID, allowsViewerPaths: Bool) async -> NSImage? {
    // Only extensions the preview policy treats as images, so both loaders stop at the image
    // size limit. Anything else (PDF, archives, logs) would stream far more and be discarded.
    guard Self.isLinkedImagePath(path), let model = models[paneID],
      let requestID = model.currentRequestID, let identity = model.currentIdentity
    else { return nil }
    let request = FilePreviewRuntimeLoadRequest(requestID: requestID, identity: identity)
    let image: NSImage?
    switch identity.location {
    case .remote:
      image = await remoteRuntime?.loadLinkedImage(path: path, for: request)
    case .local(let markdown):
      guard !allowsViewerPaths, let sibling = try? LocalFileLocation(path: path, rootPath: markdown.rootPath)
      else { return nil }
      let result = await loader(
        FilePreviewRuntimeLoadRequest(
          requestID: requestID, identity: identity.withLocation(.local(sibling))))
      image = result.content.decodedLinkedImage
    }
    return model.accepts(request) ? image : nil
  }

  private static func isLinkedImagePath(_ path: String) -> Bool {
    let resolution = FilePreviewPolicy(readLimit: .bytes(Int.max)).resolve(
      metadata: .file(
        byteCount: 0, isReadable: true, pathExtension: (path as NSString).pathExtension),
      sniff: .empty)
    if case .image = resolution { return true }
    return false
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

  private func traceRecovery(_ outcome: String) {
    traceRecorder?.startSpan(
      name: "file.preview.remote_recovery", category: .asyncService,
      attributes: ["outcome": .string(outcome)]
    )
    .finish(status: .succeeded)
  }

  private func emitContextUpdate(for model: FilePreviewRuntimeModel) {
    // An unavailable connection supplies a local placeholder for the preview.
    switch model.state {
    case .failed(.remoteUnavailable, _), .failed(.remoteError, _):
      return
    default:
      break
    }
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

extension LocalFilePreviewContent {
  /// Decodes eagerly so the temp file behind the image's lease can go away on return.
  var decodedLinkedImage: NSImage? {
    guard case .image(let content) = self, let data = try? Data(contentsOf: content.url) else {
      return nil
    }
    return NSImage(data: data)
  }
}
