import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

/// One Mac's side of `diff.open`: it records what the opener sends and does, and plays the server.
/// A server reply names a pane, and the pane is in the store before the reply, as a batch that
/// arrives ahead of its reply puts it there.
@MainActor
final class DiffOpenDevice {
  var hasSender = true
  var mayFocus = true
  /// The server's answer. Nil lets `store` play the server.
  var reply: Result<DiffOpenResult, Error>?
  var store: ((DiffPaneOpenRequest) -> DiffOpenResult?)?
  var isPresent: (PaneContentID, WorkspaceTabID) -> Bool = { _, _ in false }
  /// What a real Mac does after the opener recorded it.
  var onFocus: (PaneContentID, WorkspaceTabID) -> Void = { _, _ in }
  var onRegister: (PaneContentID, CapturedDiffUserReadIntent) -> Void = { _, _ in }
  var onActivate: (PaneContentID, String) -> Void = { _, _ in }
  private(set) var requests: [DiffPaneOpenRequest] = []
  private(set) var focused: [PaneContentID] = []
  private(set) var activated: [String] = []
  private(set) var registered: [PaneContentID] = []
  /// The guard being made and the command being sent, in order.
  private(set) var steps: [String] = []

  func opener() -> DiffPaneOpener {
    DiffPaneOpener(
      sender: { [self] in
        guard hasSender else { return nil }
        return { [self] request in
          steps.append("send")
          requests.append(request)
          if let reply { return try reply.get() }
          if let result = store?(request) { return result }
          throw ServerServiceError.remote(code: "unplayed", message: "")
        }
      },
      isPresent: { [self] pane, tab in isPresent(pane, tab) },
      focusGuard: { [self] _ in
        steps.append("guard")
        return { [self] in mayFocus }
      },
      focus: { [self] pane, tab in
        focused.append(pane)
        onFocus(pane, tab)
      },
      registerUserReadIntent: { [self] pane, intent in
        registered.append(pane)
        onRegister(pane, intent)
      },
      activateFile: { [self] pane, file in
        activated.append(file)
        onActivate(pane, file)
      },
      paneWait: .milliseconds(300), pollInterval: .milliseconds(5))
  }

  /// Plays the server over one workspace tab store: the diff pane for a state is created once and
  /// found again after.
  static func serving(
    _ tabStore: WorkspaceTabStore,
    append: @escaping @MainActor (PaneContentRecord, WorkspaceTabID) -> Bool = { _, _ in false }
  ) -> DiffOpenDevice {
    let device = DiffOpenDevice()
    device.isPresent = { pane, tab in
      tabStore.tabs.first { $0.id == tab }?.paneContents.contains { $0.id == pane } == true
    }
    device.store = { request in
      let tab = request.tabID
      if let existing = tabStore.preferredDiffPane(matching: request.context, in: tab) {
        return DiffOpenResult(paneID: existing.id.rawValue, slotID: "slot", reused: true)
      }
      if let content = tabStore.reserveDiffPaneContent(context: request.context, in: tab),
        append(content, tab)
      {
        return DiffOpenResult(paneID: content.id.rawValue, slotID: "slot", reused: false)
      }
      guard case .created(let paneID) = tabStore.createOrFocusDiffPane(context: request.context, in: tab)
      else { return nil }
      return DiffOpenResult(paneID: paneID.rawValue, slotID: "slot", reused: false)
    }
    return device
  }

  /// Plays the server over a runtime's store and the Bonsplit surface that shows it, and lets the
  /// runtime take the focus and the read intent as a Mac that asked does.
  static func serving(_ runtime: IbudoRuntime) -> DiffOpenDevice {
    let device = serving(
      runtime.workspaceTabStore,
      append: { content, tab in
        runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(for: tab)?
          .performAppendPaneContent(content) == .succeeded
      })
    device.onFocus = { [weak runtime] pane, tab in
      guard let runtime else { return }
      _ = runtime.focusPaneKeyboardOwner(
        pane, tabID: tab, context: runtime.currentActionContext(), reason: .paneFocusAction)
    }
    device.onRegister = { [weak runtime] pane, intent in
      runtime?.diffRuntimeCoordinator.registerCapturedUserReadIntent(intent, for: pane)
    }
    device.onActivate = { [weak runtime] pane, file in
      runtime?.diffRuntimeCoordinator.activateDiffFile(file, for: pane)
    }
    return device
  }
}

extension IbudoRuntime {
  /// Plays the server over this runtime's own store for every Diff open it makes.
  @discardableResult
  func serveDiffOpens() -> DiffOpenDevice {
    let device = DiffOpenDevice.serving(self)
    diffPaneOpenerOverride = device.opener()
    return device
  }

  /// `openNativeGitDiff` with a server that is played over this runtime's own store.
  func openServedNativeGitDiff(
    actionContext: ActionContextSnapshot, targetID: String, stash: Bool
  ) async -> GitActionResult {
    await openNativeGitDiff(
      actionContext: actionContext, targetID: targetID, stash: stash,
      opener: DiffOpenDevice.serving(self).opener())
  }
}

/// The Diff pane a click on this Mac opens arrives after the server answers, not with the click.
@MainActor
func awaitDiffPane(in store: WorkspaceTabStore) async throws -> PaneContentRecord {
  for _ in 0..<400 {
    if let pane = store.selectedTab?.paneContents.first(where: { $0.kind == .diff }) { return pane }
    try await Task.sleep(for: .milliseconds(5))
  }
  throw XCTSkip("The Diff pane never arrived")
}

@MainActor
func awaitDiffPane(in runtime: IbudoRuntime) async throws -> PaneContentRecord {
  try await awaitDiffPane(in: runtime.workspaceTabStore)
}

extension ForwardedWorkspaceGraph {
  /// Plays the server over this viewer's store for every Diff open it makes.
  @discardableResult
  func serveDiffOpens() -> DiffOpenDevice {
    let tabStore = workspaceStore.selectedTabStore
    let device = DiffOpenDevice.serving(tabStore)
    // The stream's batch also lands in the surface that shows the tab.
    let playServer = device.store
    device.store = { [weak self] request in
      let result = playServer?(request)
      if let tab = tabStore.tabs.first(where: { $0.id == request.tabID }) {
        self?.surfaceRegistry.surface(for: request.tabID)?.installRestoredTab(tab)
      }
      return result
    }
    device.onFocus = { [weak self] pane, tab in _ = self?.claimFocus(pane, in: tab) }
    diffPaneOpenerOverride = device.opener()
    return device
  }
}
