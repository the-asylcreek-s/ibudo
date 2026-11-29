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
    previews.remoteRuntime = RemoteFilePreviewRuntime(
      capture: { [weak self] location, target in
        guard let self, let graph = self.graph,
          let resource = graph.terminalRuntimeRegistry.managedSSHResource(
            for: location.sourcePaneContentID),
          let sessionID = target.remoteCapabilitySessionID
        else { throw SSHRemoteFilesError.staleContext }
        let current: @MainActor @Sendable () -> Bool = { [weak self] in
          guard let self, let binding = self.sshPreviewTarget(location), let graph = self.graph
          else { return false }
          return graph.terminalRuntimeRegistry.managedSSHResource(for: location.sourcePaneContentID)
            == resource
            && binding.remoteCapabilitySessionID == sessionID
            && binding.remoteConnectionGeneration == target.remoteConnectionGeneration
        }
        let service = graph.managedSSHService
        return RemoteFilePreviewRuntime.Binding(
          reader: { _, request in
            guard current() else { throw SSHRemoteFilesError.staleContext }
            let frame = try await service.filesRequest(
              JSONEncoder().encode(request), resource: resource, sessionID: sessionID)
            guard current() else { throw SSHRemoteFilesError.staleContext }
            return try SSHRemoteFilesResponse.decode(frame: frame, for: request)
          },
          isCurrent: current)
      },
      restoredShellTarget: { [weak self] location in self?.sshPreviewTarget(location) })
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
    let root =
      location.rootPath
      ?? graph.flatMap { ForwardedFilesTree.rootTarget(graph: $0, context: context)?.rootPath }
    guard let root, let ownedLocation = try? LocalFileLocation(path: location.path, rootPath: root)
    else { return .unavailable(Self.unavailable) }
    return openPreview(.local(ownedLocation), context: context)
  }

  func openSSHPreview(
    _ request: ServerToolOpenService.Request, source: PaneContentRecord,
    resource: ServerSSHConnectionResource, sessionID: String, context: ActionContextSnapshot
  ) -> FilePreviewActionResult {
    guard let graph, let identity = source.sshTerminalContext?.launchIdentity,
      graph.terminalRuntimeRegistry.managedSSHResource(for: source.id) == resource,
      let location = try? RemoteFileLocation(
        sourcePaneContentID: source.id, launchIdentity: identity,
        rootPath: request.rootPath, path: request.path),
      let target = sshPreviewTarget(location), target.remoteCapabilitySessionID == sessionID,
      let runtime = previews.remoteRuntime
    else { return .unavailable(Self.unavailable) }
    do {
      try runtime.capture(location, target: target)
      guard runtime.isCurrent(location) else { return .unavailable(Self.unavailable) }
    } catch {
      return .unavailable(Self.unavailable)
    }
    return openPreview(.remote(location), context: context)
  }

  private func sshPreviewTarget(_ location: RemoteFileLocation) -> TerminalContextTarget? {
    guard let graph, graph.isDisplayed, graph.servicesAvailable,
      let tab = graph.workspaceStore.selectedTabStore.selectedTab,
      let pane = tab.paneContents.first(where: { $0.id == location.sourcePaneContentID }),
      let ssh = pane.sshTerminalContext, ssh.launchIdentity == location.launchIdentity,
      let resource = ssh.serverResource, resource.owner == graph.handshake.cursor.identity,
      graph.terminalRuntimeRegistry.managedSSHResource(for: pane.id) == resource,
      let capability = graph.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: pane.id),
      capability.state == .ready
    else { return nil }
    return ResolvedTerminalContextSnapshot(
      workspaceID: graph.workspaceStore.selectedWorkspaceID, workspaceTabID: tab.id,
      paneContentID: pane.id, paneKind: .sshTerminal, resolvedAt: Date(),
      remoteConnectionGeneration: capability.generation,
      remoteCapabilitySessionID: capability.sessionID, cwdSource: .sshRemote
    ).contextTarget
  }

  private func openPreview(
    _ location: FilePreviewLocation, context: ActionContextSnapshot
  ) -> FilePreviewActionResult {
    guard let graph, supports(Self.previewMethods),
      let tabID = context.workspaceTab?.id,
      let workspaceID = context.workspace?.id,
      workspaceID == graph.workspaceStore.selectedWorkspaceID,
      let tab = graph.workspaceStore.selectedTabStore.selectedTab, tab.id == tabID
    else { return .unavailable(Self.unavailable) }
    let store = graph.workspaceStore.selectedTabStore
    let previewContext = FilePreviewPaneContext(location: location)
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
