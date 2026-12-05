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

  /// The canonical path of an existing file or folder, nil when nothing is there.
  static func canonicalPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
  }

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
    var link = rawPath
    var cwd = isSSH ? terminal.remoteCWD : terminal.localCWD
    if !isSSH {
      // Ghostty also matches text like `github.com/foo/bar`, so only a file that exists is a
      // link; anything else keeps the opener it had before. The canonical path, with symlinks
      // such as /tmp resolved, is what an already-open preview was opened under.
      guard let path = TerminalLinkPath.resolve(rawPath, cwd: cwd, home: NSHomeDirectory())
      else {
        TerminalLinkOpen.logFailure("unresolved", pane: paneID)
        return true
      }
      guard let canonical = TerminalLinkOpen.canonicalPath(path),
        !localFilePreviewPathIsDirectory(canonical)
      else { return false }
      link = canonical
      cwd = cwd.flatMap(TerminalLinkOpen.canonicalPath) ?? cwd
    }
    guard
      let request = TerminalLinkOpen.request(
        link: link, in: pane, tabID: tabID, cwd: cwd, home: isSSH ? nil : NSHomeDirectory(),
        sshSessionID: terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID)
    else {
      TerminalLinkOpen.logFailure("unresolved", pane: paneID)
      return true
    }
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
    // `~` expands for the owner's own shells only, to the owner's home. A remote SSH
    // host's home is unknown. The owner's disk cannot be checked from here: a path that does
    // not exist opens the preview's missing state.
    guard
      let request = TerminalLinkOpen.request(
        link: rawPath, in: pane, tabID: tabID, cwd: cwd,
        home: pane.kind == .terminal ? handshake.info.home : nil,
        sshSessionID: terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID)
    else {
      TerminalLinkOpen.logFailure("unresolved", pane: paneID)
      return true
    }
    Task {
      if pane.kind == .terminal, let rejection = await ownerRejection(of: request) {
        TerminalLinkOpen.logFailure(rejection, pane: paneID)
        return
      }
      let failure = await openToolPreview(request, deadline: .now + TerminalLinkOpen.timeout)
      TerminalLinkOpen.logFailure(failure, pane: paneID)
    }
    return true
  }

  /// A click on the owner opens nothing for text that is no file, such as `github.com/foo/bar`.
  /// The owner's disk is only reachable through `files.stat`, so ask it before opening a pane.
  /// Other stat failures fall through to the preview, which shows them.
  private func ownerRejection(of request: ServerToolOpenService.Request) async -> String? {
    guard handshake.info.methods.contains("files.stat") else { return nil }
    do {
      let stat = try await ServerFilesService(client: serviceClient).stat(
        root: request.rootPath, path: request.path, identity: handshake.cursor.identity)
      return stat.kind == "directory" ? "the path is a directory on the owner" : nil
    } catch ServerServiceError.remote("not_found", _) {
      return "the path does not exist on the owner"
    } catch {
      return nil
    }
  }
}
