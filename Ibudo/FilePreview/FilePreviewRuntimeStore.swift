import AppKit
import Foundation
import IbudoCore
import IbudoAppShell
import IbudoCommands
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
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
  /// The viewing Mac's `files.*` settings, where a new preview starts from.
  @ObservationIgnored var filesSettings: @MainActor () -> IbudoConfig.Files = {
    IbudoConfig.Files()
  }
  @ObservationIgnored var recoveryContextUpdateHandler:
    @MainActor (FilePreviewRuntimeContextUpdate, FilePreviewLocation) -> Bool = { _, _ in false }
  @ObservationIgnored private let loader: FilePreviewRuntimeLoader
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored var contextUpdateHandler:
    @MainActor (FilePreviewRuntimeContextUpdate) -> Void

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

  /// The pane view can appear before its model does, so a pane without a model answers with the
  /// settings.
  func textPresentation(
    for paneID: PaneContentID, path: String
  ) -> (mode: FilePreviewTextPresentationMode, wrapsLines: Bool) {
    if let model = models[paneID] { return (model.textPresentationMode, model.wrapsTextLines) }
    let settings = filesSettings()
    // A revealed line exists only in the source.
    let renders =
      settings.previewMarkdown == .rendered && reveals[paneID] == nil
      && path.markdownPathExtension != nil
    return (renders ? .renderedMarkdown : .source, settings.previewWrapLines)
  }

  func requestReveal(line: Int, in paneID: PaneContentID) {
    // A line lives in the source text; rendered Markdown has no lines to scroll to.
    models[paneID]?.textPresentationMode = .source
    revealNonce &+= 1
    reveals[paneID] = FilePreviewRevealRequest(line: line, nonce: revealNonce)
  }

  func textToggleAvailability(_ target: FilePreviewPaneActionTarget) -> ActionAvailability {
    let paneID = PaneContentID(target.paneID)
    guard let model = models[paneID],
      case .ready(.text(let content)) = FilePreviewRuntimePaneStateAdapter(runtimeStore: self)
        .state(for: paneID)
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "This preview shows no text.", diagnosticCode: "file_preview_not_text"))
    }
    if target.actionID == "file_preview.toggle_markdown",
      !content.isCompleteMarkdown(at: model.context.location.path)
    {
      return .unavailable(
        ActionUnavailable(
          reason: "This preview is not a complete Markdown file.",
          diagnosticCode: "file_preview_not_markdown"))
    }
    return .available
  }

  func toggleText(_ target: FilePreviewPaneActionTarget) -> FilePreviewActionResult {
    if case .unavailable(let reason) = textToggleAvailability(target) {
      return .unavailable(reason)
    }
    let model = models[PaneContentID(target.paneID)]
    if target.actionID == "file_preview.toggle_markdown" {
      model?.textPresentationMode =
        model?.textPresentationMode == .renderedMarkdown ? .source : .renderedMarkdown
    } else {
      model?.wrapsTextLines.toggle()
    }
    return .succeeded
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
      isPaneVisible: { paneID in
        workspaceStore.selectedWorkspace?.tabStore.selectedTab?.isPaneVisible(paneID) == true
      })
  }

  func reconcile(
    workspaces: [FilePreviewRuntimeWorkspaceSnapshot], reloadInterrupted: Bool = false,
    loadsOnlyPanes: Set<PaneContentID>? = nil,
    isPaneVisible: (PaneContentID) -> Bool = { _ in true }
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
    var rebound = Set<RemoteFileLocation>()

    for workspace in workspaces {
      for tab in workspace.tabs {
        for pane in tab.paneContents where pane.kind == .filePreview {
          guard let context = pane.filePreviewContext else {
            continue
          }
          livePaneIDs.insert(pane.id)
          if let model = models[pane.id] {
            // A preview opened from the floating pane moves to the tab behind it.
            model.tabID = tab.id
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
              if let location = context.location.remote, let remoteRuntime {
                if remoteRuntime.hasInvalidBinding(location) { model.invalidateRemoteContext() }
                if model.state != .idle, !model.isLoading, isPaneVisible(pane.id),
                  rebound.contains(location) || remoteRuntime.rebind(location)
                {
                  rebound.insert(location)
                  modelsToLoad.append(model)
                }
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
            let presentation = textPresentation(for: pane.id, path: context.location.path)
            model.textPresentationMode = presentation.mode
            model.wrapsTextLines = presentation.wrapsLines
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
      let isRebound = model.context.location.remote.map(rebound.contains) ?? false
      guard !model.isClosed, !Task.isCancelled,
        reloadInterrupted || isRebound || model.state == .idle
      else { continue }
      if let loadsOnlyPanes, !loadsOnlyPanes.contains(model.paneID) { continue }
      if model.context.location.remote != nil, !isPaneVisible(model.paneID) { continue }
      // A hidden pane's watch attaches only when its tab is first shown, long after this load.
      model.skipNextWatchAttachRefresh = !isRebound && isPaneVisible(model.paneID)
      if await model.load() {
        emitContextUpdate(for: model)
      }
    }
  }

  @discardableResult
  func refresh(paneID: PaneContentID, isUserAction: Bool = false) async -> Bool {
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
        model.invalidateRemoteContext(refreshFailed: isUserAction)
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
    var request = FilePreviewRuntimeLoadRequest(requestID: requestID, identity: identity)
    request.isLinkedImage = true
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
