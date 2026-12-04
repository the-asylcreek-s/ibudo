import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import os

/// Opens file paths cmd-clicked in a terminal as previews on the terminal's own host,
/// through the same open path Neovim uses so the preview splits next to the terminal.
@MainActor
enum TerminalLinkOpen {
  static let timeout: Duration = .seconds(10)
  private static let logger = Logger(subsystem: "com.ibudo.app", category: "TerminalLink")

  /// A click has no UI to report a refused open to, so the reason goes to the log.
  static func logFailure(_ failure: String?, pane: PaneContentID) {
    guard let failure else { return }
    logger.notice(
      "terminal_link.open_failed pane=\(pane.rawValue.prefix(8), privacy: .public) reason=\(failure, privacy: .public)"
    )
  }

  /// nil when the text has no known path on this host (the click is dropped).
  /// Pass `home` for local panes only. SSH panes need their resource and capability session.
  static func request(
    link rawPath: String, in pane: PaneContentRecord, tabID: WorkspaceTabID,
    cwd: String?, home: String?, sshSessionID: String?
  ) -> ServerToolOpenService.Request? {
    guard let path = TerminalLinkPath.resolve(rawPath, cwd: cwd, home: home) else { return nil }
    var resource: ServerSSHConnectionResource?
    if pane.kind == .sshTerminal {
      guard let sshResource = pane.sshTerminalContext?.serverResource, sshSessionID != nil else {
        return nil
      }
      resource = sshResource
    }
    return ServerToolOpenService.Request(
      id: UUID().uuidString, workspaceTabID: tabID.rawValue, paneContentID: pane.id.rawValue,
      path: path, rootPath: TerminalLinkPath.root(for: path, cwd: cwd),
      sshResource: resource, sshSessionID: sshSessionID)
  }
}

extension IbudoRuntime {
  func bindTerminalLinkOpening() {
    terminalRuntimeRegistry.bindOpenPathHandler { [weak self] pane, text in
      self?.openTerminalLink(text, in: pane) ?? false
    }
  }

  /// False sends the link to the external opener: local directories and unroutable panes.
  func openTerminalLink(_ text: String, in paneID: PaneContentID) -> Bool {
    guard case .file(let rawPath, _, _)? = TerminalLinkTarget(text),
      let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      let tabID = owner.workspaceTabID,
      let pane = owner.tabStore.tabs.first(where: { $0.id == tabID })?.paneContents
        .first(where: { $0.id == paneID }),
      let terminal = refreshedTerminalLikeContext(paneID: paneID, tabID: tabID)
    else { return false }
    let isSSH = pane.kind == .sshTerminal
    guard isSSH || pane.kind == .terminal else { return false }
    guard
      let request = TerminalLinkOpen.request(
        link: rawPath, in: pane, tabID: tabID,
        cwd: isSSH ? terminal.remoteCWD : terminal.localCWD,
        home: isSSH ? nil : NSHomeDirectory(),
        sshSessionID: terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID)
    else { return true }
    if !isSSH, localFilePreviewPathIsDirectory(request.path) { return false }
    Task {
      let failure = await openToolPreview(request, deadline: .now + TerminalLinkOpen.timeout)
      TerminalLinkOpen.logFailure(failure, pane: paneID)
    }
    return true
  }
}

extension ForwardedWorkspaceGraph {
  func bindTerminalLinkOpening() {
    terminalRuntimeRegistry.bindOpenPathHandler { [weak self] pane, text in
      self?.openTerminalLink(text, in: pane) ?? false
    }
  }

  func openTerminalLink(_ text: String, in paneID: PaneContentID) -> Bool {
    guard case .file(let rawPath, _, _)? = TerminalLinkTarget(text),
      let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      let tabID = owner.workspaceTabID,
      let pane = owner.tabStore.tabs.first(where: { $0.id == tabID })?.paneContents
        .first(where: { $0.id == paneID })
    else { return false }
    let cwd: String?
    switch pane.kind {
    case .terminal: cwd = ownerDirectory(for: pane)?.path
    case .sshTerminal: cwd = terminalRuntimeRegistry.sshRemoteCWDSnapshot(for: paneID)?.location.path
    default: return false
    }
    // `~` expands for local panes only; `handshake.info.home` stays a cwd fallback.
    guard
      let request = TerminalLinkOpen.request(
        link: rawPath, in: pane, tabID: tabID, cwd: cwd, home: nil,
        sshSessionID: terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID)
    else { return true }
    Task {
      let failure = await openToolPreview(request, deadline: .now + TerminalLinkOpen.timeout)
      TerminalLinkOpen.logFailure(failure, pane: paneID)
    }
    return true
  }
}
