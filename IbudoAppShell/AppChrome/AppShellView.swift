import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import SwiftUI

struct AppShellView: View {
  private let sidebarModes = RightSidebarModeDescriptor.defaultModes
  private let composerProjection: () -> WorkspaceTabComposerProjection?
  private let updateComposerDraft: (String) -> Void
  private let removeAllComposerSourceComments: (WorkspaceTabID) -> Void
  private let dispatchComposerAction: (ActionRequest) -> ActionDispatchResult
  private let recordComposerFocusTrace: ComposerFocusTraceRecorder
  private let currentActionContext: () -> ActionContextSnapshot
  private let currentBonsplitSurface: () -> BonsplitWorkspaceTabSurface?
  private let workspaceTabStripModel: () -> WorkspaceTabStripModel
  private let rightSidebarState: () -> RightSidebarPresentationState
  private let fileTreePanelPresentation: () -> FileTreePanelPresentation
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
  private let dispatchGitRemoteSyncAction: GitPanelRemoteSyncDispatch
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
    (UUID) throws -> [SSHCredentialPurpose: SSHCredentialPresentation]
  private let focusTransitionCoordinator: FocusTransitionCoordinator?
  private let snippetEditIntentState: SnippetsPanelEditIntentState?
  private let sshPickerIntentState: SSHPickerIntentState?
  private let sshProfileActionPresentationState: SSHProfileActionPresentationState?
  private let sshImportPreviewState: SSHImportPreviewState
  private let cancelSSHImport: () -> Void
  private let confirmSSHImport: SSHImportConfirmation
  private let refreshSnippets: () -> Void
  private let refreshSSHProfiles: () -> Void
  private let onSidebarPresentationChanged: () -> Void
  private let workspaceTabLeadingInset: CGFloat
  private let showsWorkspaceTabStrip: Bool
  private let rightSidebarMaximumWidthBudget: CGFloat?
  private let composerFocusRequests: ComposerFocusRequestTracker
  @State private var inspectorPresented = false
  @State private var activeSidebarMode = RightSidebarModeDescriptor.defaultMode
  @State private var fileTreePanelViewState = FileTreePanelViewState()
  @State private var snippetsPanelState = SnippetsPanelState()
  @State private var sshPickerState = SSHPickerState()
  @State private var isSSHPickerPresented = false
  @State private var sidebarPresentationRevision = 0
  @State private var rightSidebarWasPresented = false
  @State private var rightSidebarOpenedContext: ActionContextSnapshot?
  @State private var rightSidebarSplitController = AppShellRightSidebarSplitController()
  private let commandPaletteController: CommandPaletteController?

  init(commandPaletteController: CommandPaletteController? = nil) {
    self.composerProjection = { nil }
    self.updateComposerDraft = { _ in }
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
    self.currentActionContext = { ActionContextSnapshot() }
    self.currentBonsplitSurface = { nil }
    self.workspaceTabStripModel = { .placeholder }
    self.rightSidebarState = { RightSidebarPresentationState() }
    self.fileTreePanelPresentation = { .unavailable }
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
    self.dispatchGitRemoteSyncAction = { _, _, completion in
      completion(
        .unavailable(
          ActionUnavailable(
            reason: "Action dispatch unavailable",
            diagnosticCode: "dispatch_unavailable")))
    }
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
    self.sshPickerIntentState = nil
    self.sshProfileActionPresentationState = nil
    self.sshImportPreviewState = SSHImportPreviewState()
    self.cancelSSHImport = {}
    self.confirmSSHImport = { _ in .failure(.confirmationFailed) }
    self.refreshSnippets = {}
    self.refreshSSHProfiles = {}
    self.onSidebarPresentationChanged = {}
    self.workspaceTabLeadingInset = AppChromeStyle.windowControlsReservedWidth
    self.showsWorkspaceTabStrip = true
    self.rightSidebarMaximumWidthBudget = nil
    self.composerFocusRequests = ComposerFocusRequestTracker()
    self.commandPaletteController = commandPaletteController
  }

  init(
    currentActionContext: @escaping () -> ActionContextSnapshot,
    composerProjection: @escaping () -> WorkspaceTabComposerProjection? = { nil },
    updateComposerDraft: @escaping (String) -> Void = { _ in },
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
    workspaceTabStripModel: @escaping () -> WorkspaceTabStripModel = { .placeholder },
    rightSidebarState: @escaping () -> RightSidebarPresentationState = {
      RightSidebarPresentationState()
    },
    fileTreePanelPresentation: @escaping () -> FileTreePanelPresentation = { .unavailable },
    gitPanelState: @escaping () -> GitFocusedRepoPanelState = {
      .unavailable(GitFocusedRepoUnavailableState(reason: .noTerminalContext))
    },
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
    dispatchGitRemoteSyncAction: @escaping GitPanelRemoteSyncDispatch = {
      _, _, completion in
      completion(
        .unavailable(
          ActionUnavailable(
            reason: "Action dispatch unavailable",
            diagnosticCode: "dispatch_unavailable")))
    },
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
      @escaping (UUID) throws -> [SSHCredentialPurpose: SSHCredentialPresentation] = { _ in [:] },
    focusTransitionCoordinator: FocusTransitionCoordinator? = nil,
    snippetEditIntentState: SnippetsPanelEditIntentState? = nil,
    sshPickerIntentState: SSHPickerIntentState? = nil,
    sshProfileActionPresentationState: SSHProfileActionPresentationState? = nil,
    sshImportPreviewState: SSHImportPreviewState = SSHImportPreviewState(),
    cancelSSHImport: @escaping () -> Void = {},
    confirmSSHImport: @escaping SSHImportConfirmation = { _ in .failure(.confirmationFailed) },
    refreshSnippets: @escaping () -> Void = {},
    refreshSSHProfiles: @escaping () -> Void = {},
    onSidebarPresentationChanged: @escaping () -> Void = {},
    fileTreePanelViewState: FileTreePanelViewState = FileTreePanelViewState(),
    snippetsPanelState: SnippetsPanelState = SnippetsPanelState(),
    workspaceTabLeadingInset: CGFloat = AppChromeStyle.windowControlsReservedWidth,
    showsWorkspaceTabStrip: Bool = true,
    rightSidebarMaximumWidthBudget: CGFloat? = nil,
    composerFocusRequests: ComposerFocusRequestTracker = ComposerFocusRequestTracker(),
    commandPaletteController: CommandPaletteController? = nil
  ) {
    self.currentActionContext = currentActionContext
    self.composerProjection = composerProjection
    self.updateComposerDraft = updateComposerDraft
    self.removeAllComposerSourceComments = removeAllComposerSourceComments
    self.dispatchComposerAction = dispatchComposerAction
    self.recordComposerFocusTrace = recordComposerFocusTrace
    self.currentBonsplitSurface = currentBonsplitSurface
    self.workspaceTabStripModel = workspaceTabStripModel
    self.rightSidebarState = rightSidebarState
    self.fileTreePanelPresentation = fileTreePanelPresentation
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
    self.dispatchGitRemoteSyncAction = dispatchGitRemoteSyncAction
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
    self.sshPickerIntentState = sshPickerIntentState
    self.sshProfileActionPresentationState = sshProfileActionPresentationState
    self.sshImportPreviewState = sshImportPreviewState
    self.cancelSSHImport = cancelSSHImport
    self.confirmSSHImport = confirmSSHImport
    self.refreshSnippets = refreshSnippets
    self.refreshSSHProfiles = refreshSSHProfiles
    self.onSidebarPresentationChanged = onSidebarPresentationChanged
    _fileTreePanelViewState = State(initialValue: fileTreePanelViewState)
    _snippetsPanelState = State(initialValue: snippetsPanelState)
    self.workspaceTabLeadingInset = workspaceTabLeadingInset
    self.showsWorkspaceTabStrip = showsWorkspaceTabStrip
    self.rightSidebarMaximumWidthBudget = rightSidebarMaximumWidthBudget
    self.composerFocusRequests = composerFocusRequests
    self.commandPaletteController = commandPaletteController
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
    .sheet(isPresented: $isSSHPickerPresented) {
      SSHPickerView(
        state: $sshPickerState,
        submit: submitSSHPicker,
        cancel: closeSSHPicker
      )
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
    .sheet(isPresented: sshRemoteCWDSetupGuidePresented) {
      if let guide = sshProfilesPanelState.remoteCWDSetupGuide {
        SSHRemoteCWDSetupGuideView(
          content: guide,
          dismiss: { sshProfilesPanelState.remoteCWDSetupGuide = nil }
        )
      }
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
    Group {
      if isRightSidebarPresented {
        AppShellRightSidebarSplitView(
          minimumSidebarWidth: rightSidebarSizing.minimumWidth,
          idealSidebarWidth: rightSidebarSizing.idealWidth,
          maximumSidebarWidth: rightSidebarSizing.maximumWidth,
          controller: rightSidebarSplitController
        ) {
          leadingShellContent
        } sidebar: {
          rightSidebarColumn
        }
      } else {
        leadingShellContent
      }
    }
    .foregroundStyle(IbudoTheme.foreground)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task {
      AppShellRouteContextProvider.currentActionContext = shellActionContext
      syncRightSidebarPresentationForSelectedTab()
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
    .onChange(of: sshPickerIntentState?.isPresented) { _, isPresented in
      guard isPresented == true else {
        return
      }
      sshPickerState = SSHPickerState()
      sshPickerIntentState?.clear()
      isSSHPickerPresented = true
    }
    .onChange(of: sshProfileActionPresentationState?.request) { _, request in
      guard let request else { return }
      sshProfilesPanelState.presentLoadingConfiguredCredentials(
        request,
        matching: matchingSSHProfile(for: request),
        load: loadConfiguredSSHCredentials)
      sshProfileActionPresentationState?.clear()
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
      }

      CenterShellView(
        composerModel: composerModel,
        currentBonsplitSurface: currentBonsplitSurface,
        updateComposerDraft: updateComposerDraft,
        removeAllComposerSourceComments: removeAllComposerSourceComments,
        dispatchComposerAction: dispatchComposerAction,
        recordComposerFocusTrace: recordComposerFocusTrace,
        focusRequests: composerFocusRequests
      )

      StatusBarView(
        modes: sidebarModes,
        activeMode: statusBarActiveMode,
        selectMode: selectSidebarMode
      )
      .frame(height: AppChromeStyle.statusBarHeight)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var rightSidebarColumn: some View {
    RightSidebarView(
      modes: sidebarModes,
      activeMode: presentedSidebarMode,
      sidebarPresentation: rightSidebarState(),
      fileTreeModel: FileTreePanelModel(presentation: fileTreePanelPresentation()),
      fileTreeState: $fileTreePanelViewState,
      selectFileTreeEntry: selectFileTreeEntry,
      updateFileTreeSearchQuery: updateFileTreeSearchQuery,
      gitState: gitPanelState(),
      gitTransient: gitPanelTransientState(),
      snippetsModel: SnippetsPanelModel(snippets: snippets(), loadState: snippetsLoadState()),
      sshModel: sshProfilesModel,
      sshState: sshProfilesPanelState,
      currentActionContext: currentActionContext,
      snippetsState: $snippetsPanelState,
      dispatchFileTreeAction: dispatchWorkspaceTabAction,
      dispatchGitAction: dispatchWorkspaceTabAction,
      dispatchGitBranchAction: dispatchGitBranchAction,
      dispatchGitRemoteSyncAction: dispatchGitRemoteSyncAction,
      updateGitCommitDraft: updateGitCommitDraft,
      updateGitPanelInteraction: updateGitPanelInteraction,
      dispatchSnippetAction: dispatchSnippetActionFromPanel,
      refreshSnippets: refreshSnippets,
      dispatchSSHAction: dispatchSSHAction,
      dispatchAsyncSSHAction: dispatchAsyncSSHAction,
      refreshSSHProfiles: refreshSSHProfiles
    )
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
      if !isPresented {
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
        save: { request in
          if let credentialRequest = try? editor.credentialSaveRequest() {
            beginSSHCredentialSave(
              credentialRequest,
              currentDraft: editor.authorizationCurrentDraft,
              submission: editor.submission)
            return
          }
          sshProfilesPanelState.dispatch(
            request,
            context: currentActionContext(),
            using: dispatchSSHAction
          )
        },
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
        dispatch: dispatchSSHAction
      )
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

  private var sshRemoteCWDSetupGuidePresented: Binding<Bool> {
    Binding {
      sshProfilesPanelState.remoteCWDSetupGuide != nil
    } set: { isPresented in
      if !isPresented { sshProfilesPanelState.remoteCWDSetupGuide = nil }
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
    sshProfilesPanelState.dispatch(
      SSHProfilesPanelActionRequests.deleteInvalid(
        profileID: review.profileID,
        token: review.deletionToken
      ),
      context: currentActionContext(),
      using: dispatchSSHAction
    )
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
    case .remoteCWDSetup(let profile):
      profileID = profile.profileID
    }
    return sshProfilesProjection()?.validRows.first { $0.profile.id == profileID }?.profile
  }

  private var composerModel: AppShellComposerModel? {
    composerProjection().map(AppShellComposerModel.init(projection:))
  }

  private func submitSSHPicker() {
    sshPickerState.submit(
      dispatch: { request in dispatchSSHAction(request, currentActionContext(), .none) },
      close: closeSSHPicker
    )
  }

  private func closeSSHPicker() {
    sshPickerIntentState?.clear()
    isSSHPickerPresented = false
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
      .id(editor.identity)
    }
  }

  private var isRightSidebarPresented: Bool {
    _ = sidebarPresentationRevision
    return rightSidebarState().isInspectorPresented(
      localInspectorPresented: inspectorPresented,
      localMode: activeSidebarMode.id
    )
  }

  private var presentedSidebarMode: RightSidebarModeDescriptor {
    _ = sidebarPresentationRevision
    if let presentedModeID = rightSidebarState().presentedMode(
      localMode: activeSidebarMode.id,
      localInspectorPresented: inspectorPresented
    ),
      let mode = sidebarModes.first(where: { $0.id == presentedModeID })
    {
      return mode
    }
    return activeSidebarMode
  }

  private var statusBarActiveMode: RightSidebarModeDescriptor? {
    _ = sidebarPresentationRevision
    return sidebarModes.statusBarActiveMode(
      sidebarPresentation: rightSidebarState(),
      localMode: activeSidebarMode.id,
      localInspectorPresented: inspectorPresented
    )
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
    if mode.id == .files {
      let transition = rightSidebarState().filesSelectionTransition(
        localMode: activeSidebarMode.id,
        localInspectorPresented: inspectorPresented
      )
      if transition.dispatchesRuntimeToggle {
        FilesSidebarEntrypoint().toggle(dispatch: dispatchWorkspaceTabAction)
      }
      activeSidebarMode = sidebarModes.first(where: { $0.id == transition.localMode }) ?? mode
      inspectorPresented = transition.localInspectorPresented
      sidebarPresentationRevision += 1
      recordRightSidebarPresentation(isRightSidebarPresented)
      return
    }

    if mode.id == .snippets {
      let transition = rightSidebarState().snippetsSelectionTransition(
        localMode: activeSidebarMode.id,
        localInspectorPresented: inspectorPresented
      )
      if transition.dispatchesRuntimeToggle {
        SnippetsSidebarEntrypoint().toggle(dispatch: dispatchWorkspaceTabAction)
      }
      activeSidebarMode = sidebarModes.first(where: { $0.id == transition.localMode }) ?? mode
      inspectorPresented = transition.localInspectorPresented
      sidebarPresentationRevision += 1
      recordRightSidebarPresentation(isRightSidebarPresented)
      return
    }

    if mode.id == .git || mode.id == .ssh {
      let transition = rightSidebarState().runtimeModeSelectionTransition(
        for: mode.id,
        localMode: activeSidebarMode.id,
        localInspectorPresented: inspectorPresented
      )
      if transition.dispatchesRuntimeToggle {
        if mode.id == .git {
          GitSidebarEntrypoint().toggle(dispatch: dispatchWorkspaceTabAction)
        } else {
          SSHSidebarEntrypoint().toggle(dispatch: dispatchWorkspaceTabAction)
        }
      }
      activeSidebarMode = sidebarModes.first(where: { $0.id == transition.localMode }) ?? mode
      inspectorPresented = transition.localInspectorPresented
      sidebarPresentationRevision += 1
      recordRightSidebarPresentation(isRightSidebarPresented)
      return
    }

    activeSidebarMode = mode
    inspectorPresented = true
    sidebarPresentationRevision += 1
    recordRightSidebarPresentation(isRightSidebarPresented)
  }

  private func syncRightSidebarPresentationForSelectedTab() {
    let isPresented = isRightSidebarPresented
    rightSidebarWasPresented = isPresented
    rightSidebarOpenedContext = isPresented ? currentActionContext() : nil
  }

  private func recordRightSidebarPresentation(_ isPresented: Bool) {
    if isPresented && !rightSidebarWasPresented {
      rightSidebarOpenedContext = currentActionContext()
    } else if !isPresented && rightSidebarWasPresented {
      let openedContext = rightSidebarOpenedContext
      let currentContext = currentActionContext()
      rightSidebarOpenedContext = nil
      if let openedContext {
        rightSidebarFocusRestorer.restorePaneFocusAfterSidebarClose(
          openedContext: openedContext,
          currentContext: currentContext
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
    snippetsPanelState.dispatchingSelection(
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

struct CenterShellView: View {
  let composerModel: AppShellComposerModel?
  let currentBonsplitSurface: () -> BonsplitWorkspaceTabSurface?
  let updateComposerDraft: (String) -> Void
  let removeAllComposerSourceComments: (WorkspaceTabID) -> Void
  let dispatchComposerAction: (ActionRequest) -> ActionDispatchResult
  let recordComposerFocusTrace: ComposerFocusTraceRecorder
  let focusRequests: ComposerFocusRequestTracker

  private var visibleComposerModel: AppShellComposerModel? {
    guard let composerModel, composerModel.isVisible else {
      return nil
    }
    return composerModel
  }

  var body: some View {
    ZStack(alignment: .bottom) {
      PaneCanvasView(
        surface: currentBonsplitSurface(),
        composerReservedHeight: visibleComposerModel?.drawerHeight ?? 0
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      if let visibleComposerModel {
        ComposerDrawerView(
          model: visibleComposerModel,
          updateDraftBody: updateComposerDraft,
          removeAllSourceComments: removeAllComposerSourceComments,
          dispatchAction: dispatchComposerAction,
          recordFocusTrace: recordComposerFocusTrace,
          focusRequests: focusRequests
        )
        .frame(height: visibleComposerModel.drawerHeight)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(AppChromeStyle.regionSunkenFill)
  }
}
