import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime
import os

/// Opens file paths cmd-clicked in a terminal as previews on the terminal's own host,
/// through the same open path Neovim uses so the preview splits next to the terminal.
@MainActor
enum TerminalLinkOpen {
  static let timeout: Duration = .seconds(10)
  private static let logger = Logger(subsystem: "com.ibudo.app", category: "TerminalLink")

  /// Whether anything is at the path once symlinks are followed; a dangling link is not.
  static func exists(_ path: String) -> Bool {
    guard let resolved = realpath(path, nil) else { return false }
    free(resolved)
    return true
  }

  static func seconds(until deadline: ContinuousClock.Instant) -> TimeInterval {
    let remaining = (deadline - .now).components
    return max(0, Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18)
  }

  /// What a click in an SSH pane does: open, open nothing because the path is no file on the SSH
  /// host, or follow a symlink to its target. `.open` also covers a host that cannot be asked.
  /// The pane's session only accepts its reported cwd as a root, so the reads go through it;
  /// the helper's stat does not follow links and its reads refuse anything but a regular file.
  static func sshCheck(
    of request: ServerToolOpenService.Request, in pane: PaneContentRecord,
    workspaceID: WorkspaceID, tabID: WorkspaceTabID, cwd: String?,
    registry: TerminalRuntimeRegistry, until deadline: ContinuousClock.Instant
  ) async -> SSHLinkCheck {
    guard let cwd, let resource = request.sshResource,
      let identity = pane.sshTerminalContext?.launchIdentity,
      let location = try? RemoteFileLocation(
        sourcePaneContentID: pane.id, launchIdentity: identity, rootPath: cwd, path: cwd),
      let target = registry.managedSSHPreviewContext(
        location, resource: resource, workspaceID: workspaceID, tabID: tabID)?.contextTarget
    else { return .open }
    return await SSHLinkCheck.inspect(
      path: request.path, root: request.rootPath, sessionRoot: cwd, until: deadline
    ) { try await registry.readRemoteFiles(target: target, request: $0) }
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
    link rawPath: String, line: Int?, in pane: PaneContentRecord, tabID: WorkspaceTabID,
    cwd: String?, home: String?, sshSessionID: String?,
    following target: (path: String, root: String)? = nil
  ) -> ServerToolOpenService.Request? {
    guard let written = TerminalLinkPath.resolve(rawPath, cwd: cwd, home: home) else { return nil }
    let path = target?.path ?? written
    var resource: ServerSSHConnectionResource?
    if pane.kind == .sshTerminal {
      guard let sshResource = pane.sshTerminalContext?.serverResource, sshSessionID != nil else {
        return nil
      }
      resource = sshResource
    }
    return ServerToolOpenService.Request(
      id: UUID().uuidString, workspaceTabID: tabID.rawValue, paneContentID: pane.id.rawValue,
      path: path, rootPath: target?.root ?? TerminalLinkPath.root(for: path, cwd: cwd),
      sshResource: resource, sshSessionID: sshSessionID, line: line)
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
    guard case .file(let rawPath, let line, _)? = TerminalLinkTarget(text),
      let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      let tabID = owner.workspaceTabID,
      let pane = owner.tabStore.tabs.first(where: { $0.id == tabID })?.paneContents
        .first(where: { $0.id == paneID }),
      let terminal = refreshedTerminalLikeContext(paneID: paneID, tabID: tabID)
    else { return false }
    let isSSH = pane.kind == .sshTerminal
    guard isSSH || pane.kind == .terminal else { return false }
    let cwd = isSSH ? terminal.remoteCWD : terminal.localCWD
    var symlinkTarget: (path: String, root: String)?
    if !isSSH {
      // Ghostty also matches text like `github.com/foo/bar`, so only a file that exists is a
      // link; anything else keeps the opener it had before. The path itself stays as written,
      // symlinks included, so it names and matches previews opened from the Files tree.
      guard let path = TerminalLinkPath.resolve(rawPath, cwd: cwd, home: NSHomeDirectory())
      else {
        TerminalLinkOpen.logFailure("unresolved", pane: paneID)
        return true
      }
      guard TerminalLinkOpen.exists(path), !localFilePreviewPathIsDirectory(path) else {
        return false
      }
      symlinkTarget = FilePreviewSymlinkTarget.escaping(
        path: path, root: TerminalLinkPath.root(for: path, cwd: cwd))
    }
    let makeRequest = { (target: (path: String, root: String)?) in
      TerminalLinkOpen.request(
        link: rawPath, line: line, in: pane, tabID: tabID, cwd: cwd,
        home: isSSH ? nil : NSHomeDirectory(),
        sshSessionID: self.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID,
        following: target)
    }
    guard var request = makeRequest(symlinkTarget) else {
      TerminalLinkOpen.logFailure("unresolved", pane: paneID)
      return true
    }
    Task {
      // The stat and the open share one budget.
      let deadline = ContinuousClock.now + TerminalLinkOpen.timeout
      if isSSH {
        switch await TerminalLinkOpen.sshCheck(
          of: request, in: pane, workspaceID: owner.workspaceID, tabID: tabID, cwd: cwd,
          registry: terminalRuntimeRegistry, until: deadline)
        {
        case .open: break
        case .reject(let reason):
          TerminalLinkOpen.logFailure(reason, pane: paneID)
          return
        case .abandoned:
          TerminalLinkOpen.logFailure("the SSH context changed", pane: paneID)
          return
        case .follow(let path, let root):
          guard let followed = makeRequest((path, root)) else {
            TerminalLinkOpen.logFailure("unresolved", pane: paneID)
            return
          }
          request = followed
        }
      }
      let failure = await openToolPreview(request, deadline: deadline)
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
    terminalRuntimeRegistry.bindOpenURLRewriteHandler { [weak self] pane, text in
      self?.relayedTerminalLink(text, in: pane)
    }
  }

  func openTerminalLink(_ text: String, in paneID: PaneContentID) -> Bool {
    guard case .file(let rawPath, let line, _)? = TerminalLinkTarget(text),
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
    let makeRequest = { (target: (path: String, root: String)?) in
      TerminalLinkOpen.request(
        link: rawPath, line: line, in: pane, tabID: tabID, cwd: cwd,
        home: pane.kind == .terminal ? self.handshake.info.home : nil,
        sshSessionID: self.terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: paneID)?.sessionID,
        following: target)
    }
    guard var request = makeRequest(nil) else {
      TerminalLinkOpen.logFailure("unresolved", pane: paneID)
      return true
    }
    Task {
      // The stat and the open share one budget.
      let deadline = ContinuousClock.now + TerminalLinkOpen.timeout
      var rejection: String?
      if pane.kind == .terminal {
        switch await ownerCheck(of: request, until: deadline) {
        case .open: break
        case .reject(let reason): rejection = reason
        case .follow(let target):
          if let followed = makeRequest(target) { request = followed } else { rejection = "unresolved" }
        }
      } else {
        switch await TerminalLinkOpen.sshCheck(
          of: request, in: pane, workspaceID: owner.workspaceID, tabID: tabID, cwd: cwd,
          registry: terminalRuntimeRegistry, until: deadline)
        {
        case .open: break
        case .reject(let reason): rejection = reason
        case .abandoned: rejection = "the SSH context changed"
        case .follow(let path, let root):
          if let followed = makeRequest((path, root)) { request = followed } else { rejection = "unresolved" }
        }
      }
      if let rejection {
        TerminalLinkOpen.logFailure(rejection, pane: paneID)
        return
      }
      let failure = await openToolPreview(request, deadline: deadline)
      TerminalLinkOpen.logFailure(failure, pane: paneID)
    }
    return true
  }

  /// A click on the owner opens nothing for text that is no file, such as `github.com/foo/bar`.
  /// The owner's disk is only reachable through `files.stat`, so ask it before opening a pane.
  /// A link whose target is outside its root fails the stat with `invalid_path`; it is followed
  /// once, to the target the owner resolves. Other stat failures fall through to the preview,
  /// which shows them.
  private func ownerCheck(
    of request: ServerToolOpenService.Request, until deadline: ContinuousClock.Instant
  ) async -> OwnerLinkCheck {
    guard handshake.info.methods.contains("files.stat") else { return .open }
    let files = ServerFilesService(client: serviceClient)
    let identity = handshake.cursor.identity
    do {
      let stat = try await files.stat(
        root: request.rootPath, path: request.path, identity: identity,
        timeout: TerminalLinkOpen.seconds(until: deadline))
      return stat.kind == "directory" ? .reject("the path is a directory on the owner") : .open
    } catch ServerServiceError.remote("not_found", _) {
      return .reject("the path does not exist on the owner")
    } catch ServerServiceError.remote("invalid_path", _) {
      guard
        let target = try? await files.resolve(
          path: request.path, identity: identity,
          timeout: TerminalLinkOpen.seconds(until: deadline))
      else { return .reject("the owner could not resolve the link") }
      return target.kind == "directory"
        ? .reject("the path is a directory on the owner")
        : .follow(
          path: target.path, root: FilePreviewSymlinkTarget.containingFolder(of: target.path))
    } catch {
      return .open
    }
  }
}

enum OwnerLinkCheck {
  case open
  case reject(String)
  case follow(path: String, root: String)
}
