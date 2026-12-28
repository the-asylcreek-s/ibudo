import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import SwiftUI

private final class MainWindowReference {
  weak var window: NSWindow?

  init(_ window: NSWindow) {
    self.window = window
  }
}

public struct MainWindowView: View {
  private let commandPaletteController: CommandPaletteController?
  private let paneAttention: PaneAttentionInputs?
  private let serverNotice: () -> LocalServerOutdatedToastOverlay?
  private let imagePastePresentation: ImagePastePresentation?
  private let leaderKey: (String?) -> LeaderKeyPresentation?
  let sidebarActionContext: () -> ActionContextSnapshot
  private let currentActionContext: () -> ActionContextSnapshot
  private let composerProjection: () -> WorkspaceTabComposerProjection?
  private let updateComposerDraft: (String) -> Void
  private let removeComposerSourceComment: (WorkspaceTabID, ComposerSourceCommentID) -> Void
  private let openComposerSourceComment: (WorkspaceTabID, ComposerSourceCommentID) -> Void
  private let removeAllComposerSourceComments: (WorkspaceTabID) -> Void
  private let dispatchComposerAction: (ActionRequest) -> ActionDispatchResult
  private let recordComposerFocusTrace: ComposerFocusTraceRecorder
  private let currentBonsplitSurface: (NSWindow?) -> BonsplitWorkspaceTabSurface?
  private let workspaceGraphID: UUID?
  private let workspaceNavigation: WorkspaceNavigationInputs?
  private let workspaceActionsAvailable: Bool
  private let workspacePanelOwner: AnyHashable?
  private let workspaceConnection: AnyHashable?
  private let unavailableWorkspacePanels: Set<PanelModeID>
  private let unavailableWorkspacePanelActions: Set<ActionID>
  private let workspaceActivityController: ActivityDiagnosticsPanelController?
  private let workspaceTabStripModel: () -> WorkspaceTabStripModel
  private let rightSidebarState: () -> RightSidebarPresentationState
  private let fileTreePanelPresentation: () -> FileTreePanelPresentation
  private let gitSidebarDiffProvider: GitSidebarDiffProvider
  private let gitPanelState: () -> GitFocusedRepoPanelState
  private let gitPanelTransientState: () -> GitPanelTransientState
  private let updateGitCommitDraft: (String) -> Void
  private let updateGitPanelInteraction: (GitPanelInteraction) -> Void
  private let selectFileTreeEntry: (FileTreeEntryID?) -> Void
  private let updateFileTreeSearchQuery: (FileTreePanelSearchIdentity, FileSearchQuery) -> Void
  private let snippets: () -> [Snippet]
  private let snippetsLoadState: () -> SnippetsPanelLoadState
  private let sshProfilesSnapshot: () -> SSHProfilesRuntimeSnapshot
  private let sshProfilesProjection: () -> SSHProfilesPanelProjection?
  private let sshProfilesInvalidationState: SSHProfilesRuntimeInvalidationState
  private let sshProfilesPanelState: SSHProfilesPanelState
  private let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult
  private let dispatchGitBranchAction: GitBranchPickerDispatch
  private let dispatchAsyncSnippetAction: SnippetsPanelAsyncActionDispatch?
  private let dispatchSnippetAction:
    (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) -> ActionDispatchResult
  private let dispatchSSHAction:
    (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) -> ActionDispatchResult
  private let dispatchAsyncSSHAction: SSHProfilesPanelAsyncActionDispatch
  private let authorizeSSHCredentialSave:
    @MainActor (
      SSHProfileEditorCredentialSaveRequest,
      SSHProfileEditableDraft?
    ) -> SSHCredentialSaveAuthorizationResult<SSHProfileEditorCredentialSaveRequest>
  private let confirmSSHCredentialSave:
    @MainActor (
      SSHCredentialSaveAuthorizationSnapshot,
      ActionConfirmationID
    ) -> SSHProfileEditorCredentialSaveRequest?
  private let coordinateSSHCredentialSave:
    @MainActor @Sendable (
      SSHProfileEditorCredentialSaveRequest
    ) async -> SSHProfileEditorCredentialSaveResult
  private let cancelSSHCredentialSaveAuthorization: @MainActor () -> Void
  private let loadConfiguredSSHCredentials:
    (UUID) async throws ->
      [SSHCredentialPurpose: SSHCredentialPresentation]
  private let focusTransitionCoordinator: FocusTransitionCoordinator?
  private let sidebarFocusRequest: SidebarFocusRequest?
  private let snippetEditIntentState: SnippetsPanelEditIntentState?
  private let sshProfileActionPresentationState: SSHProfileActionPresentationState?
  private let sshImportPreviewState: SSHImportPreviewState
  private let cancelSSHImport: () -> Void
  private let confirmSSHImport: SSHImportConfirmation
  private let refreshSSHProfiles: () -> Void
  private let makeDiagnosticsControllerForWindow: ((String) -> ActivityDiagnosticsPanelController)?
  private let makeDiagnosticsController: () -> ActivityDiagnosticsPanelController
  private let portsPanelController: PortsPanelController
  private let refreshTitlebarTitleVisibility: (NSWindow?) -> Void
  private let onWindowResolved: (NSWindow) -> Void
  @State private var resolvedWindow: MainWindowReference?
  @State private var workspaceTabLeadingInset = AppChromeStyle.windowControlsReservedWidth
  @State private var composerFocusRequests = ComposerFocusRequestTracker()
  /// Written only when the clamped sidebar maximum changes, so resizing a window does not rebuild
  /// the shell on every frame the way a window-wide `GeometryReader` did.
  @State private var rightSidebarMaximumWidth: CGFloat?

  public init(
    commandPaletteController: CommandPaletteController? = nil,
    paneAttention: PaneAttentionInputs? = nil,
    serverNotice: @escaping () -> LocalServerOutdatedToastOverlay? = { nil },
    currentActionContext: @escaping () -> ActionContextSnapshot = { ActionContextSnapshot() },
    sidebarActionContext: (() -> ActionContextSnapshot)? = nil,
    imagePastePresentation: ImagePastePresentation? = nil,
    workspaceGraphID: UUID? = nil,
    workspaceNavigation: WorkspaceNavigationInputs? = nil,
    workspaceActionsAvailable: Bool = true,
    workspacePanelOwner: AnyHashable? = nil,
    workspaceConnection: AnyHashable? = nil,
    unavailableWorkspacePanels: Set<PanelModeID> = [],
    unavailableWorkspacePanelActions: Set<ActionID> = [],
    workspaceActivityController: ActivityDiagnosticsPanelController? = nil,
    leaderKey: @escaping (String?) -> LeaderKeyPresentation? = { _ in nil },
    composerProjection: @escaping () -> WorkspaceTabComposerProjection? = { nil },
    updateComposerDraft: @escaping (String) -> Void = { _ in },
    removeComposerSourceComment: @escaping (WorkspaceTabID, ComposerSourceCommentID) -> Void = {
      _, _ in
    },
    openComposerSourceComment: @escaping (WorkspaceTabID, ComposerSourceCommentID) -> Void = {
      _, _ in
    },
    removeAllComposerSourceComments: @escaping (WorkspaceTabID) -> Void = { _ in },
    dispatchComposerAction: @escaping (ActionRequest) -> ActionDispatchResult = { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    },
    recordComposerFocusTrace: @escaping ComposerFocusTraceRecorder = { _, _ in },
    currentBonsplitSurface: @escaping (NSWindow?) -> BonsplitWorkspaceTabSurface? = { _ in nil },
    workspaceTabStripModel: @escaping () -> WorkspaceTabStripModel = { .placeholder },
    rightSidebarState: @escaping () -> RightSidebarPresentationState = {
      RightSidebarPresentationState()
    },
    fileTreePanelPresentation: @escaping () -> FileTreePanelPresentation = { .unavailable },
    gitPanelState: @escaping () -> GitFocusedRepoPanelState = {
      .unavailable(GitFocusedRepoUnavailableState(reason: .noTerminalContext))
    },
    gitSidebarDiffProvider: GitSidebarDiffProvider = .unavailable,
    gitPanelTransientState: @escaping () -> GitPanelTransientState = { GitPanelTransientState() },
    updateGitCommitDraft: @escaping (String) -> Void = { _ in },
    updateGitPanelInteraction: @escaping (GitPanelInteraction) -> Void = { _ in },
    selectFileTreeEntry: @escaping (FileTreeEntryID?) -> Void = { _ in },
    updateFileTreeSearchQuery: @escaping (FileTreePanelSearchIdentity, FileSearchQuery) -> Void = {
      _, _ in
    },
    snippets: @escaping () -> [Snippet] = { [] },
    snippetsLoadState: @escaping () -> SnippetsPanelLoadState = { .idle },
    sshProfilesSnapshot: @escaping () -> SSHProfilesRuntimeSnapshot = { .initialLoading },
    sshProfilesProjection: @escaping () -> SSHProfilesPanelProjection? = { nil },
    sshProfilesInvalidationState: SSHProfilesRuntimeInvalidationState =
      SSHProfilesRuntimeInvalidationState(),
    sshProfilesPanelState: SSHProfilesPanelState = SSHProfilesPanelState(),
    dispatchWorkspaceTabAction: @escaping (ActionRequest) -> ActionDispatchResult = { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    },
    dispatchGitBranchAction: @escaping GitBranchPickerDispatch = { _, _, _, completion in
      completion(
        .unavailable(
          ActionUnavailable(
            reason: "Action dispatch unavailable",
            diagnosticCode: "dispatch_unavailable"
          )
        )
      )
    },
    dispatchAsyncSnippetAction: SnippetsPanelAsyncActionDispatch? = nil,
    dispatchSnippetAction:
      @escaping (
        ActionRequest,
        ActionContextSnapshot,
        ActionDispatchConfirmation
      ) -> ActionDispatchResult = { _, _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action dispatch unavailable",
            diagnosticCode: "dispatch_unavailable"
          )
        )
      },
    dispatchSSHAction:
      @escaping (
        ActionRequest,
        ActionContextSnapshot,
        ActionDispatchConfirmation
      ) -> ActionDispatchResult = { _, _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action dispatch unavailable",
            diagnosticCode: "dispatch_unavailable"
          )
        )
      },
    dispatchAsyncSSHAction: @escaping SSHProfilesPanelAsyncActionDispatch = { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    },
    authorizeSSHCredentialSave:
      @escaping @MainActor (
        SSHProfileEditorCredentialSaveRequest,
        SSHProfileEditableDraft?
      ) -> SSHCredentialSaveAuthorizationResult<SSHProfileEditorCredentialSaveRequest> = {
        _, _ in .rejected
      },
    confirmSSHCredentialSave:
      @escaping @MainActor (
        SSHCredentialSaveAuthorizationSnapshot,
        ActionConfirmationID
      ) -> SSHProfileEditorCredentialSaveRequest? = { _, _ in nil },
    coordinateSSHCredentialSave:
      @escaping @MainActor @Sendable (
        SSHProfileEditorCredentialSaveRequest
      ) async -> SSHProfileEditorCredentialSaveResult = { _ in
        .failedWithoutProfileMutation()
      },
    cancelSSHCredentialSaveAuthorization: @escaping @MainActor () -> Void = {},
    loadConfiguredSSHCredentials:
      @escaping (UUID) async throws ->
      [SSHCredentialPurpose: SSHCredentialPresentation] = { _ in [:] },
    focusTransitionCoordinator: FocusTransitionCoordinator? = nil,
    sidebarFocusRequest: SidebarFocusRequest? = nil,
    snippetEditIntentState: SnippetsPanelEditIntentState? = nil,
    sshProfileActionPresentationState: SSHProfileActionPresentationState? = nil,
    sshImportPreviewState: SSHImportPreviewState = SSHImportPreviewState(),
    cancelSSHImport: @escaping () -> Void = {},
    confirmSSHImport: @escaping SSHImportConfirmation = { _ in .failure(.confirmationFailed) },
    refreshSSHProfiles: @escaping () -> Void = {},
    portsPanelController: PortsPanelController = PortsPanelController(),
    makeDiagnosticsController: @escaping () -> ActivityDiagnosticsPanelController = {
      ActivityDiagnosticsPanelController()
    },
    makeDiagnosticsControllerForWindow: ((String) -> ActivityDiagnosticsPanelController)? = nil,
    refreshTitlebarTitleVisibility: @escaping (NSWindow?) -> Void = { _ in },
    onWindowResolved: @escaping (NSWindow) -> Void
  ) {
    self.commandPaletteController = commandPaletteController
    self.paneAttention = paneAttention
    self.serverNotice = serverNotice
    self.sidebarActionContext = sidebarActionContext ?? currentActionContext
    self.currentActionContext = currentActionContext
    self.imagePastePresentation = imagePastePresentation
    self.leaderKey = leaderKey
    self.composerProjection = composerProjection
    self.updateComposerDraft = updateComposerDraft
    self.removeComposerSourceComment = removeComposerSourceComment
    self.openComposerSourceComment = openComposerSourceComment
    self.removeAllComposerSourceComments = removeAllComposerSourceComments
    self.dispatchComposerAction = dispatchComposerAction
    self.recordComposerFocusTrace = recordComposerFocusTrace
    self.currentBonsplitSurface = currentBonsplitSurface
    self.workspaceGraphID = workspaceGraphID
    self.workspaceNavigation = workspaceNavigation
    self.workspaceActionsAvailable = workspaceActionsAvailable
    self.workspacePanelOwner = workspacePanelOwner
    self.workspaceConnection = workspaceConnection
    self.unavailableWorkspacePanels = unavailableWorkspacePanels
    self.unavailableWorkspacePanelActions = unavailableWorkspacePanelActions
    self.workspaceActivityController = workspaceActivityController
    self.workspaceTabStripModel = workspaceTabStripModel
    self.rightSidebarState = rightSidebarState
    self.fileTreePanelPresentation = fileTreePanelPresentation
    self.gitSidebarDiffProvider = gitSidebarDiffProvider
    self.gitPanelState = gitPanelState
    self.gitPanelTransientState = gitPanelTransientState
    self.updateGitCommitDraft = updateGitCommitDraft
    self.updateGitPanelInteraction = updateGitPanelInteraction
    self.selectFileTreeEntry = selectFileTreeEntry
    self.updateFileTreeSearchQuery = updateFileTreeSearchQuery
    self.snippets = snippets
    self.snippetsLoadState = snippetsLoadState
    self.sshProfilesSnapshot = sshProfilesSnapshot
    self.sshProfilesProjection = sshProfilesProjection
    self.sshProfilesInvalidationState = sshProfilesInvalidationState
    self.sshProfilesPanelState = sshProfilesPanelState
    self.dispatchWorkspaceTabAction = dispatchWorkspaceTabAction
    self.dispatchGitBranchAction = dispatchGitBranchAction
    self.dispatchAsyncSnippetAction = dispatchAsyncSnippetAction
    self.dispatchSnippetAction = dispatchSnippetAction
    self.dispatchSSHAction = dispatchSSHAction
    self.dispatchAsyncSSHAction = dispatchAsyncSSHAction
    self.authorizeSSHCredentialSave = authorizeSSHCredentialSave
    self.confirmSSHCredentialSave = confirmSSHCredentialSave
    self.coordinateSSHCredentialSave = coordinateSSHCredentialSave
    self.cancelSSHCredentialSaveAuthorization = cancelSSHCredentialSaveAuthorization
    self.loadConfiguredSSHCredentials = loadConfiguredSSHCredentials
    self.focusTransitionCoordinator = focusTransitionCoordinator
    self.sidebarFocusRequest = sidebarFocusRequest
    self.snippetEditIntentState = snippetEditIntentState
    self.sshProfileActionPresentationState = sshProfileActionPresentationState
    self.sshImportPreviewState = sshImportPreviewState
    self.cancelSSHImport = cancelSSHImport
    self.confirmSSHImport = confirmSSHImport
    self.refreshSSHProfiles = refreshSSHProfiles
    self.makeDiagnosticsControllerForWindow = makeDiagnosticsControllerForWindow
    self.makeDiagnosticsController = makeDiagnosticsController
    self.portsPanelController = portsPanelController
    self.refreshTitlebarTitleVisibility = refreshTitlebarTitleVisibility
    self.onWindowResolved = onWindowResolved
  }

  private var imagePasteWindowID: String {
    resolvedWindow?.window.map { String($0.windowNumber) } ?? ""
  }

  public var body: some View {
    ZStack {
      WindowGlassBackground()
        .ignoresSafeArea()

      AppShellView(
        currentActionContext: currentActionContext,
        sidebarActionContext: sidebarActionContext,
        imagePasteActivityEvent: { imagePastePresentation?.activityEvent[imagePasteWindowID] },
        consumeImagePasteActivityEvent: {
          imagePastePresentation?.consumeActivityRequest($0, windowID: imagePasteWindowID)
        },
        workspaceNavigation: {
          workspaceNavigation.map {
            StatusBarWorkspaceNavigationView(
              workspaceSwitcherModel: $0.switcherModel(),
              workspaceTabStripModel: workspaceTabStripModel(),
              dispatchWorkspaceAction: $0.dispatchWorkspaceAction,
              dispatchWorkspaceTabAction: dispatchWorkspaceTabAction,
              workspaceGraphID: workspaceGraphID,
              dispatchRemoteWorkspaceAction: $0.dispatchRemoteWorkspaceAction,
              onDragCancelled: $0.onTabDragCancelled,
              renameIntent: $0.renameIntent,
              onSwitcherClosed: $0.onSwitcherClosed,
              isCommandPaletteOpen: commandPaletteController?.isOpen == true)
          }
        },
        leaderKey: {
          leaderKey(FocusResponderAdapter.windowID(for: resolvedWindow?.window))
        },
        composerProjection: composerProjection,
        updateComposerDraft: updateComposerDraft,
        removeComposerSourceComment: removeComposerSourceComment,
        openComposerSourceComment: openComposerSourceComment,
        removeAllComposerSourceComments: removeAllComposerSourceComments,
        dispatchComposerAction: dispatchComposerAction,
        recordComposerFocusTrace: recordComposerFocusTrace,
        currentBonsplitSurface: { currentBonsplitSurface(resolvedWindow?.window) },
        workspaceGraphID: workspaceGraphID,
        workspaceActionsAvailable: workspaceActionsAvailable,
        workspacePanelOwner: workspacePanelOwner,
        workspaceConnection: workspaceConnection,
        unavailableWorkspacePanels: unavailableWorkspacePanels,
        unavailableWorkspacePanelActions: unavailableWorkspacePanelActions,
        workspaceActivityController: workspaceActivityController,
        workspaceTabStripModel: workspaceTabStripModel,
        rightSidebarState: rightSidebarState,
        fileTreePanelPresentation: fileTreePanelPresentation,
        gitPanelState: gitPanelState,
        gitSidebarDiffProvider: gitSidebarDiffProvider,
        gitPanelTransientState: gitPanelTransientState,
        updateGitCommitDraft: updateGitCommitDraft,
        updateGitPanelInteraction: updateGitPanelInteraction,
        selectFileTreeEntry: selectFileTreeEntry,
        updateFileTreeSearchQuery: updateFileTreeSearchQuery,
        snippets: snippets,
        snippetsLoadState: snippetsLoadState,
        sshProfilesSnapshot: sshProfilesSnapshot,
        sshProfilesProjection: sshProfilesProjection,
        sshProfilesInvalidationState: sshProfilesInvalidationState,
        sshProfilesPanelState: sshProfilesPanelState,
        dispatchWorkspaceTabAction: dispatchWorkspaceTabAction,
        dispatchGitBranchAction: dispatchGitBranchAction,
        dispatchAsyncSnippetAction: dispatchAsyncSnippetAction,
        dispatchSnippetAction: dispatchSnippetAction,
        dispatchSSHAction: dispatchSSHAction,
        dispatchAsyncSSHAction: dispatchAsyncSSHAction,
        authorizeSSHCredentialSave: authorizeSSHCredentialSave,
        confirmSSHCredentialSave: confirmSSHCredentialSave,
        coordinateSSHCredentialSave: coordinateSSHCredentialSave,
        cancelSSHCredentialSaveAuthorization: cancelSSHCredentialSaveAuthorization,
        loadConfiguredSSHCredentials: loadConfiguredSSHCredentials,
        focusTransitionCoordinator: focusTransitionCoordinator,
        sidebarFocusRequest: sidebarFocusRequest,
        snippetEditIntentState: snippetEditIntentState,
        sshProfileActionPresentationState: sshProfileActionPresentationState,
        sshImportPreviewState: sshImportPreviewState,
        cancelSSHImport: cancelSSHImport,
        confirmSSHImport: confirmSSHImport,
        refreshSSHProfiles: refreshSSHProfiles,
        portsPanelController: portsPanelController,
        makeDiagnosticsController: {
          makeDiagnosticsControllerForWindow?(imagePasteWindowID) ?? makeDiagnosticsController()
        },
        onSidebarPresentationChanged: scheduleTitlebarTitleVisibilityRefresh,
        workspaceTabLeadingInset: workspaceTabLeadingInset,
        showsWorkspaceTabStrip: false,
        rightSidebarMaximumWidthBudget: rightSidebarMaximumWidth,
        composerFocusRequests: composerFocusRequests,
        commandPaletteController: commandPaletteController,
        paneAttention: paneAttention,
        serverNotice: serverNotice
      )
    }
    .onGeometryChange(for: CGFloat.self) {
      AppChromeStyle.rightSidebarMaximumWidth(
        maximumBudget: AppChromeStyle.rightSidebarMaximumWidthBudget(windowWidth: $0.size.width))
    } action: {
      rightSidebarMaximumWidth = $0
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .toolbar(removing: .title)
    // Keep SwiftUI from mirroring scroll content behind our app-managed titlebar.
    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    .containerBackground(.clear, for: .window)
    .background {
      WindowAccessor(onAttach: { window in
        WindowAppearanceController.prepareAppManagedTitlebar(for: window)
      }) { window in
        resolvedWindow = MainWindowReference(window)
        workspaceTabLeadingInset = AppChromeStyle.workspaceTabLeadingInset(for: window)
        onWindowResolved(window)
      }
      FocusPresentationSyncView(
        window: resolvedWindow?.window,
        actionContext: currentActionContext,
        focusTransitionCoordinator: focusTransitionCoordinator
      )
    }
  }

  private func scheduleTitlebarTitleVisibilityRefresh() {
    guard let window = resolvedWindow?.window else { return }
    DispatchQueue.main.async { [weak window, refreshTitlebarTitleVisibility] in
      refreshTitlebarTitleVisibility(window)
    }
  }
}
