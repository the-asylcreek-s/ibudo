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
  private let currentActionContext: () -> ActionContextSnapshot
  private let composerProjection: () -> WorkspaceTabComposerProjection?
  private let updateComposerDraft: (String) -> Void
  private let dispatchComposerAction: (ActionRequest) -> ActionDispatchResult
  private let recordComposerFocusTrace: ComposerFocusTraceRecorder
  private let currentBonsplitSurface: (NSWindow?) -> BonsplitWorkspaceTabSurface?
  private let workspaceTabStripModel: () -> WorkspaceTabStripModel
  private let rightSidebarState: () -> RightSidebarPresentationState
  private let fileTreePanelState: () -> FileTreePanelState
  private let fileTreePanelSearchSnapshot: () -> FileTreePanelSearchSnapshot?
  private let gitPanelState: () -> GitFocusedRepoPanelState
  private let gitPanelTransientState: () -> GitPanelTransientState
  private let updateGitCommitDraft: (String) -> Void
  private let updateGitPanelInteraction: (GitPanelInteraction) -> Void
  private let selectFileTreeEntry: (FileTreeEntryID?) -> Void
  private let updateFileTreeSearchQuery: (FileSearchQuery) -> Void
  private let snippets: () -> [Snippet]
  private let snippetsLoadState: () -> SnippetsPanelLoadState
  private let dispatchWorkspaceTabAction: (ActionRequest) -> ActionDispatchResult
  private let dispatchSnippetAction:
    (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) -> ActionDispatchResult
  private let dispatchSSHAction: (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult
  private let focusTransitionCoordinator: FocusTransitionCoordinator?
  private let snippetEditIntentState: SnippetsPanelEditIntentState?
  private let sshPickerIntentState: SSHPickerIntentState?
  private let refreshSnippets: () -> Void
  private let refreshTitlebarTitleVisibility: (NSWindow?) -> Void
  private let onWindowResolved: (NSWindow) -> Void
  @State private var resolvedWindow: MainWindowReference?
  @State private var workspaceTabLeadingInset = AppChromeStyle.windowControlsReservedWidth
  @State private var composerFocusRequests = ComposerFocusRequestTracker()

  public init(
    commandPaletteController: CommandPaletteController? = nil,
    currentActionContext: @escaping () -> ActionContextSnapshot = { ActionContextSnapshot() },
    composerProjection: @escaping () -> WorkspaceTabComposerProjection? = { nil },
    updateComposerDraft: @escaping (String) -> Void = { _ in },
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
    fileTreePanelState: @escaping () -> FileTreePanelState = {
      FileTreePanelState(directoryState: .unavailable(.noTerminalContext))
    },
    fileTreePanelSearchSnapshot: @escaping () -> FileTreePanelSearchSnapshot? = { nil },
    gitPanelState: @escaping () -> GitFocusedRepoPanelState = {
      .unavailable(GitFocusedRepoUnavailableState(reason: .noTerminalContext))
    },
    gitPanelTransientState: @escaping () -> GitPanelTransientState = { GitPanelTransientState() },
    updateGitCommitDraft: @escaping (String) -> Void = { _ in },
    updateGitPanelInteraction: @escaping (GitPanelInteraction) -> Void = { _ in },
    selectFileTreeEntry: @escaping (FileTreeEntryID?) -> Void = { _ in },
    updateFileTreeSearchQuery: @escaping (FileSearchQuery) -> Void = { _ in },
    snippets: @escaping () -> [Snippet] = { [] },
    snippetsLoadState: @escaping () -> SnippetsPanelLoadState = { .idle },
    dispatchWorkspaceTabAction: @escaping (ActionRequest) -> ActionDispatchResult = { _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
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
    dispatchSSHAction: @escaping (ActionRequest, ActionContextSnapshot) -> ActionDispatchResult = {
      _, _ in
      .unavailable(
        ActionUnavailable(
          reason: "Action dispatch unavailable",
          diagnosticCode: "dispatch_unavailable"
        )
      )
    },
    focusTransitionCoordinator: FocusTransitionCoordinator? = nil,
    snippetEditIntentState: SnippetsPanelEditIntentState? = nil,
    sshPickerIntentState: SSHPickerIntentState? = nil,
    refreshSnippets: @escaping () -> Void = {},
    refreshTitlebarTitleVisibility: @escaping (NSWindow?) -> Void = { _ in },
    onWindowResolved: @escaping (NSWindow) -> Void
  ) {
    self.commandPaletteController = commandPaletteController
    self.currentActionContext = currentActionContext
    self.composerProjection = composerProjection
    self.updateComposerDraft = updateComposerDraft
    self.dispatchComposerAction = dispatchComposerAction
    self.recordComposerFocusTrace = recordComposerFocusTrace
    self.currentBonsplitSurface = currentBonsplitSurface
    self.workspaceTabStripModel = workspaceTabStripModel
    self.rightSidebarState = rightSidebarState
    self.fileTreePanelState = fileTreePanelState
    self.fileTreePanelSearchSnapshot = fileTreePanelSearchSnapshot
    self.gitPanelState = gitPanelState
    self.gitPanelTransientState = gitPanelTransientState
    self.updateGitCommitDraft = updateGitCommitDraft
    self.updateGitPanelInteraction = updateGitPanelInteraction
    self.selectFileTreeEntry = selectFileTreeEntry
    self.updateFileTreeSearchQuery = updateFileTreeSearchQuery
    self.snippets = snippets
    self.snippetsLoadState = snippetsLoadState
    self.dispatchWorkspaceTabAction = dispatchWorkspaceTabAction
    self.dispatchSnippetAction = dispatchSnippetAction
    self.dispatchSSHAction = dispatchSSHAction
    self.focusTransitionCoordinator = focusTransitionCoordinator
    self.snippetEditIntentState = snippetEditIntentState
    self.sshPickerIntentState = sshPickerIntentState
    self.refreshSnippets = refreshSnippets
    self.refreshTitlebarTitleVisibility = refreshTitlebarTitleVisibility
    self.onWindowResolved = onWindowResolved
  }

  public var body: some View {
    GeometryReader { geometry in
      ZStack {
        WindowGlassBackground()
          .ignoresSafeArea()

        AppShellView(
          currentActionContext: currentActionContext,
          composerProjection: composerProjection,
          updateComposerDraft: updateComposerDraft,
          dispatchComposerAction: dispatchComposerAction,
          recordComposerFocusTrace: recordComposerFocusTrace,
          currentBonsplitSurface: { currentBonsplitSurface(resolvedWindow?.window) },
          workspaceTabStripModel: workspaceTabStripModel,
          rightSidebarState: rightSidebarState,
          fileTreePanelState: fileTreePanelState,
          fileTreePanelSearchSnapshot: fileTreePanelSearchSnapshot,
          gitPanelState: gitPanelState,
          gitPanelTransientState: gitPanelTransientState,
          updateGitCommitDraft: updateGitCommitDraft,
          updateGitPanelInteraction: updateGitPanelInteraction,
          selectFileTreeEntry: selectFileTreeEntry,
          updateFileTreeSearchQuery: updateFileTreeSearchQuery,
          snippets: snippets,
          snippetsLoadState: snippetsLoadState,
          dispatchWorkspaceTabAction: dispatchWorkspaceTabAction,
          dispatchSnippetAction: dispatchSnippetAction,
          dispatchSSHAction: dispatchSSHAction,
          focusTransitionCoordinator: focusTransitionCoordinator,
          snippetEditIntentState: snippetEditIntentState,
          sshPickerIntentState: sshPickerIntentState,
          refreshSnippets: refreshSnippets,
          onSidebarPresentationChanged: scheduleTitlebarTitleVisibilityRefresh,
          workspaceTabLeadingInset: workspaceTabLeadingInset,
          showsWorkspaceTabStrip: false,
          rightSidebarMaximumWidthBudget: AppChromeStyle.rightSidebarMaximumWidthBudget(
            windowWidth: geometry.size.width
          ),
          composerFocusRequests: composerFocusRequests,
          commandPaletteController: commandPaletteController
        )
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .toolbar(removing: .title)
    .containerBackground(.clear, for: .window)
    .background {
      WindowAccessor { window in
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
