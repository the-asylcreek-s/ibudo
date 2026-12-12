import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import SwiftUI

struct AppShellView: View {
  private let workspaceGraphID: UUID?
  private let workspaceActionsAvailable: Bool
  private let workspacePanelOwner: AnyHashable?
  private let unavailableWorkspacePanels: Set<PanelModeID>
  private let unavailableWorkspacePanelActions: Set<ActionID>
  private let workspaceActivityController: ActivityDiagnosticsPanelController?
  private let sidebarModes = RightSidebarModeDescriptor.defaultModes
  private let composerProjection: () -> WorkspaceTabComposerProjection?
  private let updateComposerDraft: (String) -> Void
  private let removeComposerSourceComment: (WorkspaceTabID, ComposerSourceCommentID) -> Void
  private let openComposerSourceComment: (WorkspaceTabID, ComposerSourceCommentID) -> Void
  private let removeAllComposerSourceComments: (WorkspaceTabID) -> Void
  private let dispatchComposerAction: (ActionRequest) -> ActionDispatchResult
  private let recordComposerFocusTrace: ComposerFocusTraceRecorder
  private let consumeImagePasteActivityEvent: (ImagePasteActivityRequest) -> Void
  private let imagePasteActivityEvent: () -> ImagePasteActivityRequest?
  private let workspaceNavigation: () -> StatusBarWorkspaceNavigationView?
  private let leaderKey: () -> LeaderKeyPresentation?
  let sidebarActionContext: () -> ActionContextSnapshot
  private let currentActionContext: () -> ActionContextSnapshot
  private let currentBonsplitSurface: () -> BonsplitWorkspaceTabSurface?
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
      SSHProfileEditorCredentialSaveRequest, SSHProfileEditableDraft?
    ) -> SSHCredentialSaveAuthorizationResult<SSHProfileEditorCredentialSaveRequest>
  private let confirmSSHCredentialSave:
    @MainActor (
      SSHCredentialSaveAuthorizationSnapshot, ActionConfirmationID
    ) -> SSHProfileEditorCredentialSaveRequest?
  private let coordinateSSHCredentialSave:
    @MainActor @Sendable (
      SSHProfileEditorCredentialSaveRequest
    ) async -> SSHProfileEditorCredentialSaveResult
  private let cancelSSHCredentialSaveAuthorization: @MainActor () -> Void
  private let loadConfiguredSSHCredentials:
    (UUID) async throws -> [SSHCredentialPurpose: SSHCredentialPresentation]
  private let focusTransitionCoordinator: FocusTransitionCoordinator?
  private let snippetEditIntentState: SnippetsPanelEditIntentState?
  private let sshProfileActionPresentationState: SSHProfileActionPresentationState?
  private let sshImportPreviewState: SSHImportPreviewState
  private let cancelSSHImport: () -> Void
  private let confirmSSHImport: SSHImportConfirmation
  private let refreshSnippets: () -> Void
  private let refreshSSHProfiles: () -> Void
  private let makeDiagnosticsController: () -> ActivityDiagnosticsPanelController
  private let portsPanelController: PortsPanelController
  private let onSidebarPresentationChanged: () -> Void
  private let workspaceTabLeadingInset: CGFloat
  private let showsWorkspaceTabStrip: Bool
  private let rightSidebarMaximumWidthBudget: CGFloat?
  private let composerFocusRequests: ComposerFocusRequestTracker
  @State private var fileTreePanelViewState = FileTreePanelViewState()
  @State private var forwardedFileTreePanelViewState = FileTreePanelViewState()
  @State private var snippetsPanelState = SnippetsPanelState()
  @State private var sidebarPresentationRevision = 0
  @State private var rightSidebarWasPresented = false
  @State private var rightSidebarOpenedContext: ActionContextSnapshot?
  @State private var rightSidebarSplitController = AppShellRightSidebarSplitController()
  private let commandPaletteController: CommandPaletteController?
  private let paneAttention: PaneAttentionInputs?

  init(commandPaletteController: CommandPaletteController? = nil) {
    self.composerProjection = { nil }
    self.updateComposerDraft = { _ in }
    self.removeComposerSourceComment = { _, _ in }
    self.openComposerSourceComment = { _, _ in }
    self.removeAllComposerSourceComments = { _ in }
    self.dispatchComposerAction = { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    }
    self.recordComposerFocusTrace = { _, _ in }
    self.sidebarActionContext = { ActionContextSnapshot() }
    self.currentActionContext = { ActionContextSnapshot() }
    self.imagePasteActivityEvent = { nil }
    self.consumeImagePasteActivityEvent = { _ in }
    self.workspaceNavigation = { nil }
    self.leaderKey = { nil }
    self.currentBonsplitSurface = { nil }
    self.workspaceGraphID = nil
    self.workspaceActionsAvailable = true
    self.workspacePanelOwner = nil
    self.unavailableWorkspacePanels = []
    self.unavailableWorkspacePanelActions = []
    self.workspaceActivityController = nil
    self.workspaceTabStripModel = { .placeholder }
    self.rightSidebarState = { RightSidebarPresentationState() }
    self.fileTreePanelPresentation = { .unavailable }
    self.gitSidebarDiffProvider = .unavailable
    self.gitPanelState = {
      .unavailable(GitFocusedRepoUnavailableState(reason: .noTerminalContext))
    }
    self.gitPanelTransientState = { GitPanelTransientState() }
    self.updateGitCommitDraft = { _ in }
    self.updateGitPanelInteraction = { _ in }
    self.selectFileTreeEntry = { _ in }
    self.updateFileTreeSearchQuery = { _, _ in }
    self.snippets = { [] }
    self.snippetsLoadState = { .idle }
    self.sshProfilesSnapshot = { .initialLoading }
    self.sshProfilesProjection = { nil }
    self.sshProfilesInvalidationState = SSHProfilesRuntimeInvalidationState()
    self.sshProfilesPanelState = SSHProfilesPanelState()
    self.dispatchWorkspaceTabAction = { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    }
    self.dispatchGitBranchAction = { _, _, _, completion in
      completion(
        .unavailable(
          ActionUnavailable(
            reason: "Action dispatch unavailable",
            diagnosticCode: "dispatch_unavailable"
          )
        )
      )
    }
    self.dispatchAsyncSnippetAction = nil
    self.dispatchSnippetAction = { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    }
    self.dispatchSSHAction = { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    }
    self.dispatchAsyncSSHAction = { _, _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    }
    self.authorizeSSHCredentialSave = { _, _ in .rejected }
    self.confirmSSHCredentialSave = { _, _ in nil }
    self.coordinateSSHCredentialSave = { _ in .failedWithoutProfileMutation() }
    self.cancelSSHCredentialSaveAuthorization = {}
    self.loadConfiguredSSHCredentials = { _ in [:] }
    self.focusTransitionCoordinator = nil
    self.snippetEditIntentState = nil
    self.sshProfileActionPresentationState = nil
    self.sshImportPreviewState = SSHImportPreviewState()
    self.cancelSSHImport = {}
    self.confirmSSHImport = { _ in .failure(.confirmationFailed) }
    self.refreshSnippets = {}
    self.refreshSSHProfiles = {}
    self.makeDiagnosticsController = { ActivityDiagnosticsPanelController() }
    self.portsPanelController = PortsPanelController()
    self.onSidebarPresentationChanged = {}
    self.workspaceTabLeadingInset = AppChromeStyle.windowControlsReservedWidth
    self.showsWorkspaceTabStrip = true
    self.rightSidebarMaximumWidthBudget = nil
    self.composerFocusRequests = ComposerFocusRequestTracker()
    self.commandPaletteController = commandPaletteController
    self.paneAttention = nil
  }

  init(
    currentActionContext: @escaping () -> ActionContextSnapshot,
    sidebarActionContext: (() -> ActionContextSnapshot)? = nil,
    imagePasteActivityEvent: @escaping () -> ImagePasteActivityRequest? = { nil },
    consumeImagePasteActivityEvent: @escaping (ImagePasteActivityRequest) -> Void = { _ in },
    workspaceNavigation: @escaping () -> StatusBarWorkspaceNavigationView? = { nil },
    leaderKey: @escaping () -> LeaderKeyPresentation? = { nil },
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
    currentBonsplitSurface: @escaping () -> BonsplitWorkspaceTabSurface? = { nil },
    workspaceGraphID: UUID? = nil,
    workspaceActionsAvailable: Bool = true,
    workspacePanelOwner: AnyHashable? = nil,
    unavailableWorkspacePanels: Set<PanelModeID> = [],
    unavailableWorkspacePanelActions: Set<ActionID> = [],
    workspaceActivityController: ActivityDiagnosticsPanelController? = nil,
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
        SSHProfileEditorCredentialSaveRequest, SSHProfileEditableDraft?
      ) -> SSHCredentialSaveAuthorizationResult<SSHProfileEditorCredentialSaveRequest> = {
        _, _ in .rejected
      },
    confirmSSHCredentialSave:
      @escaping @MainActor (
        SSHCredentialSaveAuthorizationSnapshot, ActionConfirmationID
      ) -> SSHProfileEditorCredentialSaveRequest? = { _, _ in nil },
    coordinateSSHCredentialSave:
      @escaping @MainActor @Sendable (
        SSHProfileEditorCredentialSaveRequest
      ) async -> SSHProfileEditorCredentialSaveResult = { _ in .failedWithoutProfileMutation() },
    cancelSSHCredentialSaveAuthorization: @escaping @MainActor () -> Void = {},
    loadConfiguredSSHCredentials:
      @escaping (UUID) async throws -> [SSHCredentialPurpose: SSHCredentialPresentation] = { _ in [:] },
    focusTransitionCoordinator: FocusTransitionCoordinator? = nil,
    snippetEditIntentState: SnippetsPanelEditIntentState? = nil,
    sshProfileActionPresentationState: SSHProfileActionPresentationState? = nil,
    sshImportPreviewState: SSHImportPreviewState = SSHImportPreviewState(),
    cancelSSHImport: @escaping () -> Void = {},
    confirmSSHImport: @escaping SSHImportConfirmation = { _ in .failure(.confirmationFailed) },
    refreshSnippets: @escaping () -> Void = {},
    refreshSSHProfiles: @escaping () -> Void = {},
    portsPanelController: PortsPanelController = PortsPanelController(),
    makeDiagnosticsController: @escaping () -> ActivityDiagnosticsPanelController = {
      ActivityDiagnosticsPanelController()
    },
    onSidebarPresentationChanged: @escaping () -> Void = {},
    fileTreePanelViewState: FileTreePanelViewState = FileTreePanelViewState(),
    snippetsPanelState: SnippetsPanelState = SnippetsPanelState(),
    workspaceTabLeadingInset: CGFloat = AppChromeStyle.windowControlsReservedWidth,
    showsWorkspaceTabStrip: Bool = true,
    rightSidebarMaximumWidthBudget: CGFloat? = nil,
    composerFocusRequests: ComposerFocusRequestTracker = ComposerFocusRequestTracker(),
    commandPaletteController: CommandPaletteController? = nil,
    paneAttention: PaneAttentionInputs? = nil
  ) {
    self.sidebarActionContext = sidebarActionContext ?? currentActionContext
    self.currentActionContext = currentActionContext
    self.imagePasteActivityEvent = imagePasteActivityEvent
    self.consumeImagePasteActivityEvent = consumeImagePasteActivityEvent
    self.workspaceNavigation = workspaceNavigation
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
    self.workspaceActionsAvailable = workspaceActionsAvailable
    self.workspacePanelOwner = workspacePanelOwner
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
    self.snippetEditIntentState = snippetEditIntentState
    self.sshProfileActionPresentationState = sshProfileActionPresentationState
    self.sshImportPreviewState = sshImportPreviewState
    self.cancelSSHImport = cancelSSHImport
    self.confirmSSHImport = confirmSSHImport
    self.refreshSnippets = refreshSnippets
    self.refreshSSHProfiles = refreshSSHProfiles
    self.makeDiagnosticsController = makeDiagnosticsController
    self.portsPanelController = portsPanelController
    self.onSidebarPresentationChanged = onSidebarPresentationChanged
    _fileTreePanelViewState = State(initialValue: fileTreePanelViewState)
    _snippetsPanelState = State(initialValue: snippetsPanelState)
    self.workspaceTabLeadingInset = workspaceTabLeadingInset
    self.showsWorkspaceTabStrip = showsWorkspaceTabStrip
    self.rightSidebarMaximumWidthBudget = rightSidebarMaximumWidthBudget
    self.composerFocusRequests = composerFocusRequests
    self.commandPaletteController = commandPaletteController
    self.paneAttention = paneAttention
    sshProfilesPanelState.configureCredentialSaveAuthorizationInvalidation(
      cancelSSHCredentialSaveAuthorization)
  }

  var body: some View {
    ZStack(alignment: .top) {
      shell

      if let commandPaletteController {
        CommandPaletteOverlay(controller: commandPaletteController)
      }
    }
    .sheet(isPresented: snippetsEditorPresented) {
      snippetsEditorSheet
    }
    .sheet(isPresented: sshImportPresented) {
      SSHImportPreviewView(
        state: sshImportPreviewState,
        cancel: cancelSSHImportPreview,
        confirm: confirmSSHImport
      )
      .interactiveDismissDisabled(sshImportPreviewState.isConfirming)
    }
    .sheet(isPresented: sshProfileEditorPresented) {
      sshProfileEditorSheet
    }
    .confirmationDialog(
      snippetsDeleteConfirmationPrompt?.title ?? "",
      isPresented: snippetsDeleteConfirmationPresented,
      titleVisibility: .visible,
      presenting: snippetsDeleteConfirmationPrompt
    ) { _ in
      Button("Delete", role: .destructive) {
        snippetsPanelState.confirmDelete(
          dispatch: dispatchSnippetActionFromPanel,
          refresh: refreshSnippets
        )
      }
      Button("Cancel", role: .cancel) {
        snippetsPanelState.pendingDeleteConfirmation = nil
      }
    } message: { prompt in
      Text(prompt.message)
    }
    .sshProfileConfirmationDialog(
      state: sshProfilesPanelState,
      presentsForEditor: false,
      context: currentActionContext,
      dispatch: dispatchSSHAction,
      dispatchAsync: dispatchAsyncSSHAction
    )
    .alert("Invalid SSH profile", isPresented: sshInvalidProfileReviewPresented) {
      Button("Delete", role: .destructive, action: deleteInvalidSSHProfile)
      Button("Re-import") {
        sshProfilesPanelState.invalidProfileReview = nil
        sshProfilesPanelState.dispatch(
          ActionRequest(id: "ssh.import_openssh_config"),
          context: currentActionContext(),
          using: dispatchSSHAction
        )
      }
      Button("Cancel", role: .cancel) {
        sshProfilesPanelState.invalidProfileReview = nil
      }
    } message: {
      Text("This row cannot be edited safely. Delete it or re-import your OpenSSH config.")
    }
  }

  private var shell: some View {
    AppShellRightSidebarSplitView(
      minimumSidebarWidth: rightSidebarSizing.minimumWidth,
      idealSidebarWidth: rightSidebarSizing.idealWidth,
      maximumSidebarWidth: rightSidebarSizing.maximumWidth,
      controller: rightSidebarSplitController,
      isSidebarPresented: isRightSidebarPresented,
      presentationScope: AnyHashable(
        [workspacePanelOwner, AnyHashable(workspaceTabStripModel().selectedTabID)])
    ) {
      leadingShellContent
    } sidebar: {
      rightSidebarColumn
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .foregroundStyle(IbudoTheme.foreground)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task {
      AppShellRouteContextProvider.currentActionContext = shellActionContext
      syncRightSidebarPresentationForSelectedTab()
    }
    .onChange(of: workspacePanelOwner) { _, _ in
      snippetsPanelState = SnippetsPanelState()
      forwardedFileTreePanelViewState = FileTreePanelViewState()
    }
    .onChange(of: currentActionContext().workspace?.id) { _, _ in
      if !workspaceActionsAvailable {
        snippetsPanelState = SnippetsPanelState()
        sshProfilesPanelState.invalidatePresentation()
      }
    }
    .onChange(of: snippetsPanelState.selectedSnippetID) { _, _ in
      AppShellRouteContextProvider.currentActionContext = shellActionContext
    }
    .onChange(of: workspaceTabStripModel().selectedTabID) { _, _ in
      syncRightSidebarPresentationForSelectedTab()
    }
    .onChange(of: rightSidebarState()) { _, _ in
      recordRightSidebarPresentation(isRightSidebarPresented)
    }
    .onChange(of: snippetEditIntentState?.editor) { _, editor in
      guard let editor else {
        return
      }
      snippetsPanelState.openEditor(editor)
      snippetEditIntentState?.clear()
    }
    .task(id: sshProfileActionPresentationState?.request) {
      guard let request = sshProfileActionPresentationState?.request else { return }
      await sshProfilesPanelState.presentLoadingConfiguredCredentials(
        request,
        matching: matchingSSHProfile(for: request),
        load: loadConfiguredSSHCredentials)
      if !Task.isCancelled { sshProfileActionPresentationState?.clear() }
    }
  }

  private var leadingShellContent: some View {
    VStack(spacing: 0) {
      if showsWorkspaceTabStrip {
        WorkspaceTabStripView(
          model: workspaceTabStripModel(),
          dispatchAction: dispatchWorkspaceTabAction,
          leadingInset: workspaceTabLeadingInset
        )
        .id(workspaceGraphID)
      }

      CenterShellView(
        composerModel: composerModel,
        currentBonsplitSurface: currentBonsplitSurface,
        updateComposerDraft: updateComposerDraft,
        removeComposerSourceComment: removeComposerSourceComment,
        openComposerSourceComment: openComposerSourceComment,
        removeAllComposerSourceComments: removeAllComposerSourceComments,
        dispatchComposerAction: dispatchComposerAction,
        recordComposerFocusTrace: recordComposerFocusTrace,
        focusRequests: composerFocusRequests
      )
      .id(workspaceGraphID)
      .overlay(alignment: .bottom) {
        // Only the floating bar fades; the docked bar's height changes the panes, so it stays instant.
        ZStack(alignment: .bottom) {
          if BottomBarPreferences.shared.isFloating {
            FloatingBottomBar(content: bottomBarContent)
              .padding(.bottom, composerModel?.isVisible == true ? composerModel?.drawerHeight ?? 0 : 0)
              .chromeAnimation(
                .easeOut(duration: 0.2),
                value: composerModel?.isVisible == true ? composerModel?.drawerHeight : nil
              )
              .transition(.opacity)
          }
        }
        .chromeAnimation(.easeOut(duration: 0.3), value: BottomBarPreferences.shared.isFloating)
      }
      .overlay(alignment: .bottom) {
        if let leaderKey = leaderKey() {
          LeaderKeyOverlay(presentation: leaderKey)
            .transition(ChromeMotion.fade)
        }
      }

      if !BottomBarPreferences.shared.isFloating {
        StatusBarView(content: bottomBarContent)
          .frame(height: AppChromeStyle.statusBarHeight)
          .modifier(FadeInOnAppear())
      }
    }
    .onChange(of: imagePasteActivityEvent(), initial: true) { _, eventID in
      guard let eventID else { return }
      guard
        case .succeeded = dispatchWorkspaceTabAction(
          ActionRequest(id: "workspace_tab.show_activity_sidebar"))
      else { return }
      rightSidebarSplitController.restoreSidebar()
      sidebarPresentationRevision += 1
      makeDiagnosticsController().revealEvent(id: eventID.eventID)
      consumeImagePasteActivityEvent(eventID)
      recordRightSidebarPresentation(isRightSidebarPresented)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var bottomBarContent: BottomBarContent {
    BottomBarContent(
      workspaceNavigation: workspaceNavigation(),
      modes: sidebarModes.filter { !unavailableWorkspacePanels.contains($0.id) },
      activeMode: statusBarActiveMode,
      selectMode: selectSidebarMode,
      isComposerVisible: composerProjection()?.presentation.isVisible ?? false,
      sourceCommentCount: composerProjection()?.composerDraft.sourceComments.count ?? 0,
      toggleComposer: composerProjection() == nil
        ? nil : { _ = dispatchComposerAction(ActionRequest(id: "composer.toggle")) },
      paneAttention: paneAttention
    )
  }

  private var rightSidebarColumn: some View {
    RightSidebarView(
      modes: sidebarModes,
      activeMode: presentedSidebarMode,
      sidebarPresentation: rightSidebarState(),
      isInspectorPresented: isRightSidebarPresented,
      fileTreeModel: FileTreePanelModel(presentation: fileTreePanelPresentation()),
      fileTreeState: workspaceActionsAvailable
        ? $fileTreePanelViewState : $forwardedFileTreePanelViewState,
      selectFileTreeEntry: selectFileTreeEntry,
      updateFileTreeSearchQuery: updateFileTreeSearchQuery,
      gitState: gitPanelState(),
      gitSidebarDiffProvider: gitSidebarDiffProvider,
      sourceComments: composerProjection()?.composerDraft.sourceComments ?? [],
      gitTransient: gitPanelTransientState(),
      snippetsModel: SnippetsPanelModel(snippets: snippets(), loadState: snippetsLoadState()),
      sshModel: sshProfilesModel,
      sshState: sshProfilesPanelState,
      currentActionContext: currentActionContext,
      snippetsState: $snippetsPanelState,
      dispatchFileTreeAction: dispatchWorkspaceTabAction,
      dispatchGitAction: dispatchWorkspaceTabAction,
      dispatchGitBranchAction: dispatchGitBranchAction,
      updateGitCommitDraft: updateGitCommitDraft,
      updateGitPanelInteraction: updateGitPanelInteraction,
      dispatchSnippetAction: dispatchSnippetActionFromPanel,
      refreshSnippets: refreshSnippets,
      dispatchSSHAction: dispatchSSHAction,
      dispatchAsyncSSHAction: dispatchAsyncSSHAction,
      refreshSSHProfiles: refreshSSHProfiles,
      portsPanelController: portsPanelController,
      makeDiagnosticsController: makeDiagnosticsController,
      unavailable: unavailableWorkspacePanels.contains(presentedSidebarMode.id),
      unavailableActions: unavailableWorkspacePanelActions,
      allowsViewerActions: workspaceActionsAvailable,
      workspaceActivityController: workspaceActivityController
    )
    .id(workspacePanelOwner)
    .frame(maxHeight: .infinity)
    .background(AppChromeStyle.regionSunkenFill)
    .overlay(alignment: .leading) {
      SeparatorLine(axis: .vertical)
    }
  }

  var sshProfilesModel: SSHProfilesPanelModel {
    _ = sshProfilesInvalidationState.revision
    return SSHProfilesPanelModel(
      snapshot: sshProfilesSnapshot(),
      projection: sshProfilesProjection(),
      state: sshProfilesPanelState
    )
  }

  private var snippetsEditorPresented: Binding<Bool> {
    Binding {
      snippetsPanelState.editor != nil
    } set: { isPresented in
      if !isPresented {
        snippetsPanelState.cancelEditor()
      }
    }
  }

  private var snippetsDeleteConfirmationPresented: Binding<Bool> {
    Binding {
      snippetsPanelState.pendingDeleteConfirmation != nil
    } set: { isPresented in
      if !isPresented, !snippetsPanelState.isDispatching {
        snippetsPanelState.pendingDeleteConfirmation = nil
      }
    }
  }

  private var snippetsDeleteConfirmationPrompt: ActionConfirmationPrompt? {
    snippetsPanelState.pendingDeleteConfirmation?.prompt
  }

  private var sshProfileEditorPresented: Binding<Bool> {
    Binding {
      sshProfilesPanelState.editor != nil
    } set: { isPresented in
      if !isPresented { sshProfilesPanelState.dismissEditor() }
    }
  }

  private var sshInvalidProfileReviewPresented: Binding<Bool> {
    Binding {
      sshProfilesPanelState.invalidProfileReview != nil
    } set: { isPresented in
      if !isPresented { sshProfilesPanelState.invalidProfileReview = nil }
    }
  }

  @ViewBuilder
  private var sshProfileEditorSheet: some View {
    if let editor = sshProfilesPanelState.editor {
      SSHProfileEditorView(
        editor: editor,
        save: { request in _ = saveSSHProfile(request, editor: editor) },
        cancel: {
          sshProfilesPanelState.cancelEditor()
        },
        saveDisabled: sshProfilesPanelState.mutationPending
      )
      .confirmationDialog(
        sshProfilesPanelState.pendingCredentialSaveConfirmation?.prompt.title ?? "",
        isPresented: sshCredentialSaveConfirmationPresented,
        titleVisibility: .visible,
        presenting: sshProfilesPanelState.pendingCredentialSaveConfirmation
      ) { pending in
        Button("Confirm") { confirmPendingSSHCredentialSave(pending) }
        Button("Cancel", role: .cancel) {
          sshProfilesPanelState.cancelCredentialSaveConfirmation()
        }
      } message: { pending in
        Text(pending.prompt.message)
      }
      .id(ObjectIdentifier(editor))
      .sshProfileConfirmationDialog(
        state: sshProfilesPanelState,
        presentsForEditor: true,
        context: currentActionContext,
        dispatch: dispatchSSHAction,
        dispatchAsync: dispatchAsyncSSHAction
      )
    }
  }
  func saveSSHProfile(
    _ request: ActionRequest, editor: SSHProfileEditorState
  ) -> Task<Void, Never>? {
    if let credentialRequest = try? editor.credentialSaveRequest() {
      beginSSHCredentialSave(
        credentialRequest, currentDraft: editor.authorizationCurrentDraft,
        submission: editor.submission)
      return nil
    }
    return Task { @MainActor in
      try? await sshProfilesPanelState.dispatchAsync(
        request, context: currentActionContext(), using: dispatchAsyncSSHAction)
    }
  }

  private var sshCredentialSaveConfirmationPresented: Binding<Bool> {
    Binding {
      sshProfilesPanelState.pendingCredentialSaveConfirmation != nil
    } set: { isPresented in
      if !isPresented {
        sshProfilesPanelState.cancelCredentialSaveConfirmation()
      }
    }
  }

  private func beginSSHCredentialSave(
    _ request: SSHProfileEditorCredentialSaveRequest,
    currentDraft: SSHProfileEditableDraft?,
    submission: SSHProfileEditorState.Submission
  ) {
    guard !sshProfilesPanelState.mutationPending else { return }
    switch authorizeSSHCredentialSave(request, currentDraft) {
    case .authorized(let authorized):
      Task {
        await sshProfilesPanelState.performCredentialSave(
          authorized,
          submission: submission,
          using: coordinateSSHCredentialSave)
      }
    case .requiresConfirmation(let prompt):
      sshProfilesPanelState.requireCredentialSaveConfirmation(
        snapshot: request.authorizationSnapshot,
        prompt: prompt,
        submission: submission)
    case .rejected:
      sshProfilesPanelState.editor?.failureMessage = "SSH profile save authorization failed."
    }
  }
  private func confirmPendingSSHCredentialSave(
    _ pending: SSHCredentialSavePendingConfirmation
  ) {
    sshProfilesPanelState.pendingCredentialSaveConfirmation = nil
    guard let request = confirmSSHCredentialSave(pending.snapshot, pending.prompt.id) else {
      sshProfilesPanelState.editor?.failureMessage = "SSH profile save authorization failed."
      return
    }
    Task {
      await sshProfilesPanelState.performCredentialSave(
        request,
        submission: pending.submission,
        using: coordinateSSHCredentialSave)
    }
  }
  private func deleteInvalidSSHProfile() {
    guard let review = sshProfilesPanelState.invalidProfileReview else { return }
    sshProfilesPanelState.invalidProfileReview = nil
    Task { @MainActor in
      try? await sshProfilesPanelState.dispatchAsync(
        SSHProfilesPanelActionRequests.deleteInvalid(
          profileID: review.profileID,
          token: review.deletionToken
        ),
        context: currentActionContext(),
        using: dispatchAsyncSSHAction
      )
    }
  }

  private func matchingSSHProfile(
    for request: SSHProfileActionPresentationRequest
  ) -> SSHProfile? {
    let profileID: UUID?
    switch request {
    case .create, .recovery:
      profileID = nil
    case .edit(let id, _, _), .deleteOrReimport(let id, _):
      profileID = id
    }
    return sshProfilesProjection()?.validRows.first { $0.profile.id == profileID }?.profile
  }

  private var composerModel: AppShellComposerModel? {
    composerProjection().map(AppShellComposerModel.init(projection:))
  }

  private var sshImportPresented: Binding<Bool> {
    Binding(
      get: { sshImportPreviewState.isPresented },
      set: {
        if !$0, !sshImportPreviewState.isConfirming {
          cancelSSHImportPreview()
        }
      }
    )
  }

  private func cancelSSHImportPreview() {
    sshImportPreviewState.dismiss()
    cancelSSHImport()
  }

  @ViewBuilder
  private var snippetsEditorSheet: some View {
    if let editor = snippetsPanelState.editor {
      SnippetsPanelEditorView(
        editor: editor,
        failureMessage: snippetsPanelState.failureMessage,
        updateDraft: { snippetsPanelState.updateDraft(title: $0, body: $1) },
        save: {
          snippetsPanelState.save(
            model: SnippetsPanelModel(snippets: snippets(), loadState: snippetsLoadState()),
            dispatch: dispatchSnippetActionFromPanel,
            refresh: refreshSnippets
          )
        },
        cancel: { snippetsPanelState.cancelEditor() }
      )
      .disabled(snippetsPanelState.isDispatching)
      .interactiveDismissDisabled(snippetsPanelState.isDispatching)
      .id(editor.identity)
    }
  }

  private var isRightSidebarPresented: Bool {
    _ = sidebarPresentationRevision
    return rightSidebarState().isVisible
  }

  private var presentedSidebarMode: RightSidebarModeDescriptor {
    _ = sidebarPresentationRevision
    return sidebarModes.first { $0.id == rightSidebarState().activeMode }
      ?? RightSidebarModeDescriptor.defaultMode
  }

  private var statusBarActiveMode: RightSidebarModeDescriptor? {
    _ = sidebarPresentationRevision
    return sidebarModes.statusBarActiveMode(sidebarPresentation: rightSidebarState())
  }

  private func selectSidebarMode(_ mode: RightSidebarModeDescriptor) {
    let closesSidebar = statusBarActiveMode?.id == mode.id && mode.closesWhenReselected
    if !closesSidebar {
      rightSidebarSplitController.restoreSidebar()
    }
    let collapsed = closesSidebar && rightSidebarSplitController.collapseSidebar()
    performSidebarModeSelection(mode)
    let presentationSucceeded =
      closesSidebar
      ? statusBarActiveMode == nil
      : statusBarActiveMode?.id == mode.id
    if collapsed && !presentationSucceeded {
      rightSidebarSplitController.restoreSidebar()
    }
  }

  private func performSidebarModeSelection(_ mode: RightSidebarModeDescriptor) {
    let actionID: ActionID
    switch mode.id {
    case .files: actionID = "workspace_tab.toggle_files_sidebar"
    case .git: actionID = "workspace_tab.toggle_git_sidebar"
    case .snippets: actionID = "workspace_tab.toggle_snippets_sidebar"
    case .ports: actionID = "workspace_tab.toggle_ports_sidebar"
    case .activity: actionID = "workspace_tab.toggle_activity_sidebar"
    case .ssh: actionID = "workspace_tab.toggle_ssh_sidebar"
    }
    _ = dispatchWorkspaceTabAction(ActionRequest(id: actionID))
    sidebarPresentationRevision += 1
    recordRightSidebarPresentation(isRightSidebarPresented)
  }

  private func syncRightSidebarPresentationForSelectedTab() {
    let isPresented = isRightSidebarPresented
    rightSidebarWasPresented = isPresented
    rightSidebarOpenedContext = isPresented ? sidebarActionContext() : nil
  }

  private func recordRightSidebarPresentation(_ isPresented: Bool) {
    if isPresented && !rightSidebarWasPresented {
      rightSidebarOpenedContext = sidebarActionContext()
    } else if !isPresented && rightSidebarWasPresented {
      let openedContext = rightSidebarOpenedContext
      let currentContext = sidebarActionContext()
      rightSidebarOpenedContext = nil
      if let openedContext {
        rightSidebarFocusRestorer.restorePaneFocusAfterSidebarClose(
          openedContext: openedContext,
          currentContext: currentContext,
          commandPaletteIsOpen: commandPaletteController?.isOpen == true,
          preserveCurrentResponder: rightSidebarSplitController.leadingContentOwnsKeyboardFocus
        )
      }
    }

    rightSidebarWasPresented = isPresented
    onSidebarPresentationChanged()
  }

  private var rightSidebarFocusRestorer: AppShellRightSidebarFocusRestorer {
    AppShellRightSidebarFocusRestorer(
      focusTransitionCoordinator: focusTransitionCoordinator,
      dispatchWorkspaceTabAction: dispatchWorkspaceTabAction
    )
  }

  private func shellActionContext() -> ActionContextSnapshot {
    snippetsPanelState.applyingSelection(to: currentActionContext())
  }

  private func dispatchSnippetActionFromPanel(
    _ request: ActionRequest,
    _ confirmation: ActionDispatchConfirmation
  ) -> ActionDispatchResult {
    if let dispatchAsyncSnippetAction {
      let pending = ActionDispatchResult.unavailable(
        ActionUnavailable(
          reason: "Snippet action is in progress.", diagnosticCode: "snippet_action_pending"))
      guard !snippetsPanelState.isDispatching else { return pending }
      snippetsPanelState.isDispatching = true
      let context = snippetsPanelState.applyingSelection(to: currentActionContext())
      dispatchAsyncSnippetAction(request, context, confirmation) { result in
        snippetsPanelState.finishAsyncDispatch(request, result: result, refresh: refreshSnippets)
      }
      return pending
    }
    return snippetsPanelState.dispatchingSelection(
      request,
      confirmation: confirmation,
      baseContext: currentActionContext(),
      dispatch: dispatchSnippetAction
    )
  }

  private var rightSidebarSizing: AppShellRightSidebarSizing {
    AppShellRightSidebarSizing(maximumBudget: rightSidebarMaximumWidthBudget)
  }
}
