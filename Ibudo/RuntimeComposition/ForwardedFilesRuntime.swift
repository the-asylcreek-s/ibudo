import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import Observation
import SwiftUI

@MainActor @Observable
final class ForwardedFilesRuntime {
  static let treeMethods: Set<String> = ["files.list", "files.page"]
  static let searchMethods: Set<String> = ["files.search", "files.page"]
  static let watchMethods: Set<String> = ["files.watch"]
  static let treeActionIDs: Set<ActionID> = [
    "file_tree.open_preview", "file_tree.refresh", "file_tree.copy_path",
    "file_tree.copy_relative_path",
    "file_tree.toggle_dotfiles", "file_tree.toggle_noise",
  ]
  static let sidebarAction: ActionID = "workspace_tab.toggle_files_sidebar"
  static let previewMethods: Set<String> = ["files.stat", "files.read"]
  static let previewActionIDs: Set<ActionID> = [
    "file_preview.open", "file_preview.refresh", "file_preview.copy_path",
    "file_preview.copy_selection",
  ]
  static let unavailable = ActionUnavailable(
    reason: "Files are unavailable on the owning server.",
    diagnosticCode: "workspace_files_unavailable")

  private weak var graph: ForwardedWorkspaceGraph?
  let tree: ForwardedFilesTree
  let previews: FilePreviewRuntimeStore
  private(set) var presentationGeneration = UUID()
  @ObservationIgnored private var previewTask: Task<Void, Never>?
  private var previewTabID: WorkspaceTabID?
  private var previewPanes: [PaneContentRecord] = []

  init(graph: ForwardedWorkspaceGraph) {
    self.graph = graph
    let files = ServerFilesService(client: graph.serviceClient)
    tree = ForwardedFilesTree(graph: graph, service: files)
    let service = ServerFilePreviewService(service: files)
    previews = FilePreviewRuntimeStore(
      loader: { await service.load($0) }, traceRecorder: nil)
  }

  func supports(_ methods: Set<String>) -> Bool {
    _ = presentationGeneration
    guard let graph, graph.isDisplayed, graph.servicesAvailable else { return false }
    return methods.isSubset(of: graph.handshake.info.methods)
  }

  func actionRefusal(_ id: ActionID) -> ActionUnavailable? {
    if Self.previewActionIDs.contains(id), !supports(Self.previewMethods) {
      return Self.unavailable
    }
    switch id {
    case "file_tree.copy_path", "file_tree.copy_relative_path":
      return supports(Self.treeMethods) || supports(Self.searchMethods) ? nil : Self.unavailable
    default:
      return (id == Self.sidebarAction || Self.treeActionIDs.contains(id))
        && !supports(Self.treeMethods) ? Self.unavailable : nil
    }
  }

  func reconcile() {
    tree.reconcile()
    guard let graph, supports(Self.previewMethods),
      let tab = graph.workspaceStore.selectedTabStore.selectedTab
    else {
      clearPreviews()
      return
    }
    if previewTabID != tab.id { clearPreviews() }
    let panes = tab.paneContents.filter { $0.kind == .filePreview }
    guard panes != previewPanes else { return }
    previewTabID = tab.id
    previewPanes = panes
    let snapshot = FilePreviewRuntimeWorkspaceSnapshot(
      workspaceID: graph.workspaceStore.selectedWorkspaceID, tabs: [tab])
    previewTask?.cancel()
    previewTask = Task { [previews] in
      guard !Task.isCancelled else { return }
      await previews.reconcile(workspaces: [snapshot], reloadInterrupted: true)
    }
  }

  func invalidate() {
    presentationGeneration = UUID()
    tree.invalidate()
    clearPreviews()
  }

  private func clearPreviews() {
    previewPanes = []
    previewTask?.cancel()
    previewTask = nil
    previewTabID = nil
    previews.removeAll()
  }

  func renderPreview(_ request: PaneContentRenderRequest) -> AnyView {
    guard let graph else { return AnyView(EmptyView()) }
    return AnyView(ForwardedFilePreviewPane(graph: graph, request: request))
  }

  func openPreview(
    _ location: LocalFileLocation, context: ActionContextSnapshot
  ) -> FilePreviewActionResult {
    guard let graph, supports(Self.previewMethods),
      let tabID = context.workspaceTab?.id,
      let workspaceID = context.workspace?.id,
      workspaceID == graph.workspaceStore.selectedWorkspaceID,
      let tab = graph.workspaceStore.selectedTabStore.selectedTab, tab.id == tabID
    else { return .unavailable(Self.unavailable) }

    let root =
      location.rootPath ?? ForwardedFilesTree.rootTarget(graph: graph, context: context)?.rootPath
    guard let root, let ownedLocation = try? LocalFileLocation(path: location.path, rootPath: root)
    else { return .unavailable(Self.unavailable) }

    let store = graph.workspaceStore.selectedTabStore
    let previewContext = FilePreviewPaneContext(location: .local(ownedLocation))
    let paneID: PaneContentID
    if let existing = tab.paneContents.first(where: {
      $0.filePreviewContext?.location.matchesSameFile(previewContext.location) == true
    }) {
      paneID = existing.id
    } else if let surface = graph.surfaceRegistry.surface(for: tabID) {
      guard let pane = store.reserveLocalFilePreviewPaneContent(context: previewContext, in: tabID),
        case .succeeded = surface.performAppendPaneContent(pane)
      else { return .unavailable(Self.unavailable) }
      paneID = pane.id
    } else {
      guard
        case .created(let id) = store.createOrFocusLocalFilePreviewPane(
          context: previewContext, in: tabID)
      else { return .unavailable(Self.unavailable) }
      paneID = id
    }
    _ = graph.claimFocus(paneID, in: tabID)
    return .succeeded
  }

  func previewActions() -> FilePreviewActionHandlers {
    let external = FilePreviewExternalActions(
      modelLookup: previews.model(for:), allowsViewerPaths: false)
    return FilePreviewActionHandlers(
      openChooser: { _ in .unavailable(Self.unavailable) },
      createOrFocusPreview: { [weak self] location, context in
        self?.openPreview(location, context: context) ?? .unavailable(Self.unavailable)
      },
      refresh: { [weak self] target in
        guard let self, supports(Self.previewMethods) else { return .unavailable(Self.unavailable) }
        let id = PaneContentID(target.paneID)
        guard let model = previews.model(for: id) else { return .unavailable(Self.unavailable) }
        Task { [weak self] in
          guard let self, previews.model(for: id) === model else { return }
          _ = await previews.refresh(paneID: id)
        }
        return .succeeded
      },
      copyPath: external.copyPath,
      copySelectionAvailability: external.copySelectionAvailability,
      copySelection: external.copySelection,
      localActionAvailability: external.localActionAvailability,
      revealInFinder: external.reveal,
      openExternally: external.open)
  }
}

private struct ForwardedFilePreviewPane: View {
  let graph: ForwardedWorkspaceGraph
  let request: PaneContentRenderRequest

  var body: some View {
    if graph.sessionWriter.acceptsStructuralActions,
      graph.files.supports(ForwardedFilesRuntime.previewMethods)
    {
      FilePreviewRuntimePaneBridge(
        request: request, runtimeStore: graph.files.previews,
        composerProjection: { _ in nil }, sourceCommentActions: .unavailable,
        allowsViewerPaths: false,
        dispatch: { graph.dispatch($0) })
    } else {
      ContentUnavailableView("Preview unavailable", systemImage: "doc")
        .font(IbudoTheme.swiftUIFont(size: 12))
    }
  }
}

extension IbudoRuntime {
  var paletteWorkspaceIdentity: AnyHashable {
    guard case .forwarded(let graph) = workspaceServices else { return workspaceServicesIdentity }
    return AnyHashable([
      AnyHashable(graph.id), AnyHashable(graph.files.presentationGeneration),
      AnyHashable(graph.workspaceStore.selectedWorkspaceID),
      AnyHashable(graph.tabStripModel.selectedTabID),
    ])
  }

  var forwardedFiles: ForwardedFilesRuntime? {
    guard case .forwarded(let graph) = workspaceServices, remoteServers.isCurrent(graph) else {
      return nil
    }
    return graph.files
  }
}

extension ForwardedFilesRuntime {
  static var unavailablePresentation: FileTreePanelPresentation {
    var presentation = FileTreePanelPresentation(
      state: FileTreePanelState(directoryState: .unavailable(.remoteUnavailable)),
      searchSnapshot: nil, isRefreshing: false, compactFailure: nil)
    presentation.allowsViewerPaths = false
    return presentation
  }
}
