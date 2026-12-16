import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

final class ComposerRuntimeTraceLines: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []

  var values: [String] {
    lock.withLock { lines }
  }

  func append(_ line: String) {
    lock.withLock { lines.append(line) }
  }

  func removeAll() {
    lock.withLock { lines.removeAll() }
  }
}

final class ComposerRuntimeLifecycleRecorder: AppLifecycleRecording {
  func record(_: LifecycleEvent) {}
}

enum RuntimeDraftMutation: String, CaseIterable {
  case body
  case addComment
  case updateComment
  case deleteComment
  case removeAllComments

  func applying(to draft: ComposerDraft) throws -> ComposerDraft {
    var result = draft
    switch self {
    case .body:
      result.bodyText = "new body"
    case .addComment:
      result.sourceComments.append(try Self.newComment())
    case .updateComment:
      result.sourceComments[0] = try result.sourceComments[0].updatingCommentText("updated")
    case .deleteComment, .removeAllComments:
      result.sourceComments.removeAll()
    }
    return result
  }

  static func newComment() throws -> ComposerSourceComment {
    try ComposerSourceComment(
      id: ComposerSourceCommentID("new-comment"),
      location: LocalFileLocation(path: "/repo/New.swift", rootPath: "/repo"),
      lineRange: ComposerSourceLineRange(startLine: 1, endLine: 1),
      selectedText: "new source",
      commentText: "new comment"
    )
  }
}

@MainActor
final class ComposerRuntimeHarness: @unchecked Sendable {
  let store: WorkspaceTabStore
  let adapter: ComposerRuntimeTerminalAdapter
  let pasteboard = ComposerRuntimePasteboard()
  let traceLines = ComposerRuntimeTraceLines()
  let tabID: WorkspaceTabID
  let paneID: PaneContentID
  let context: ActionContextSnapshot
  lazy var traceRecorder = RuntimeTraceRecorder(lineSink: traceLines.append)
  private var handlers: ComposerActionHandlers?
  var focusedPaneIDs: [PaneContentID] = []
  var refreshCount = 0
  var sendFailureMessages: [String] = []

  init(
    draft: ComposerDraft,
    pasteSucceeds: Bool = true,
    rejectExplicitContextStore: Bool = false,
    claimComposerFocus: @escaping @MainActor (
      WorkspaceTabID, ActionContextSnapshot, FocusTransitionReason
    ) -> FocusRestorationHandle? = { _, _, _ in nil },
    finishComposerFocusRestoration: @escaping @MainActor (
      WorkspaceTabID, FocusRestorationHandle, FocusTransitionReason
    ) -> Bool = { _, _, _ in false },
    composerHoldsKeyboard: @escaping @MainActor () -> Bool = { false }
  ) throws {
    store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/repo"
    )
    tabID = store.selectedTabID
    paneID = try XCTUnwrap(store.selectedTab?.paneContents.first?.id)
    _ = store.clearComposerDraft(for: tabID)
    _ = store.updateComposerDraftBody(draft.bodyText, for: tabID)
    for comment in draft.sourceComments {
      _ = store.addComposerSourceComment(comment, for: tabID)
    }
    var presentation = try XCTUnwrap(store.selectedTab?.composerState.presentation)
    presentation.isVisible = false
    presentation.sendError = .deliveryUnavailable(diagnosticCode: .terminalPasteNotRunning)
    _ = store.updateComposerPresentation(presentation, for: tabID)

    adapter = ComposerRuntimeTerminalAdapter(pasteSucceeds: pasteSucceeds)
    let registry = TerminalRuntimeRegistry(adapter: adapter, pasteboard: pasteboard)
    _ = registry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: tabID,
        paneContentID: paneID,
        paneIndex: 0,
        requestedCWD: "/repo"
      )
    )
    context = store.actionContext(tabID: tabID)
    let contextStoreProvider: WorkspaceTabStoreForActionContextProvider?
    if rejectExplicitContextStore {
      contextStoreProvider = { _ in nil }
    } else {
      contextStoreProvider = nil
    }
    handlers = ComposerActionHandlers.storeBacked(
      storeProvider: { self.store },
      storeProviderForContext: contextStoreProvider,
      storeProviderForTabID: { $0 == self.tabID ? self.store : nil },
      terminalRuntimeRegistry: registry,
      runtimeTraceRecorder: traceRecorder,
      refreshActionProjection: { [weak self] in self?.refreshCount += 1 },
      notifySendFailure: { [weak self] in self?.sendFailureMessages.append($0) },
      claimComposerFocus: claimComposerFocus,
      finishComposerFocusRestoration: finishComposerFocusRestoration,
      focusPaneKeyboardOwner: { [weak self] _, paneID, _, _ in
        self?.focusedPaneIDs.append(paneID)
        return Self.success("pane.focus")
      },
      composerHoldsKeyboard: composerHoldsKeyboard
    )
  }

  var currentDraft: ComposerDraft {
    store.selectedTabComposerState?.composerDraft ?? ComposerDraft()
  }

  var currentPresentation: ComposerPresentationState {
    store.selectedTabComposerState?.presentation ?? ComposerPresentationState()
  }

  var traceText: String {
    traceLines.values.joined(separator: "\n")
  }

  func send() -> ActionDispatchResult {
    handlers!.send(ActionRequest(id: "composer.send"), context, .none)
  }

  func clear() -> ActionDispatchResult {
    handlers!.clear(ActionRequest(id: "composer.clear"), context, .none)
  }

  func dispatch(_ actionID: ActionID, context: ActionContextSnapshot) -> ActionDispatchResult {
    let request = ActionRequest(id: actionID)
    switch actionID.rawValue {
    case "composer.send":
      return handlers!.send(request, context, .none)
    case "composer.clear":
      return handlers!.clear(request, context, .none)
    case "composer.toggle":
      return handlers!.toggle(request, context, .none)
    case "composer.expand":
      return handlers!.expand(request, context, .none)
    case "composer.compact":
      return handlers!.compact(request, context, .none)
    default:
      return .unavailable(
        ActionUnavailable(reason: "Unknown test action.", diagnosticCode: "unknown")
      )
    }
  }

  func apply(_ mutation: RuntimeDraftMutation) throws {
    switch mutation {
    case .body:
      _ = store.updateComposerDraftBody("new body", for: tabID)
    case .addComment:
      _ = store.addComposerSourceComment(try RuntimeDraftMutation.newComment(), for: tabID)
    case .updateComment:
      _ = store.updateComposerSourceComment(
        try XCTUnwrap(currentDraft.sourceComments.first?.id),
        commentText: "updated",
        for: tabID
      )
    case .deleteComment:
      _ = store.removeComposerSourceComment(
        try XCTUnwrap(currentDraft.sourceComments.first?.id),
        for: tabID
      )
    case .removeAllComments:
      _ = store.removeAllComposerSourceComments(for: tabID)
    }
  }

  func assertPrivateValuesAbsentFromTraces(draft: ComposerDraft) {
    for value in [
      draft.bodyText,
      draft.sourceComments.first?.commentText ?? "",
      draft.sourceComments.first?.selectedText ?? "",
      draft.sourceComments.first?.location.path ?? "",
    ] where !value.isEmpty {
      XCTAssertFalse(traceText.contains(value), value)
    }
  }

  private static func success(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }
}

@MainActor
final class ComposerRuntimeTerminalAdapter: TerminalRuntimeAdapter,
  TerminalClipboardPasteDeliveringAdapter
{
  private let pasteSucceeds: Bool
  var onPaste: (() -> Void)?

  init(pasteSucceeds: Bool) {
    self.pasteSucceeds = pasteSucceeds
  }

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    .running(request.paneContentID)
  }

  func hostView(for _: PaneContentID) -> NSView { NSView() }
  func focus(_: PaneContentID) {}
  func blur(_: PaneContentID) {}
  func resize(_: PaneContentID, to _: CGSize, scale _: CGFloat) {}
  func close(_ paneContentID: PaneContentID, reason _: TerminalCloseReason)
    -> TerminalClosePolicyResult
  {
    .closed(paneContentID)
  }
  func destroy(_: PaneContentID) {}
  func debugSnapshot(for _: PaneContentID) -> TerminalRuntimeDebugSnapshot? { nil }

  func pasteFromClipboard(to _: PaneContentID) -> Bool {
    onPaste?()
    return pasteSucceeds
  }
}

@MainActor
final class ComposerRuntimePasteboard: TerminalPasteboard {
  private(set) var writtenStrings: [String] = []
  var restoreSucceeds = true

  func snapshot() -> TerminalPasteboardSnapshot? { TerminalPasteboardSnapshot(string: "before") }
  func canRestore(_: TerminalPasteboardSnapshot) -> Bool { true }
  func writeString(_ string: String) -> Bool {
    writtenStrings.append(string)
    return true
  }
  func restore(_: TerminalPasteboardSnapshot) -> Bool { restoreSucceeds }
}
