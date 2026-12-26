import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices
import IbudoTerminalRuntime

@MainActor
struct UploadPickerServer {
  nonisolated static let browseMethods: Set<String> = ["files.list", "files.page"]

  struct Writer {
    let upload: HostFileUpload
    let isCurrent: @MainActor @Sendable () -> Bool
  }

  struct Terminal {
    let id: PaneContentID
    let upload: HostFileUpload
    let isCurrent: @MainActor @Sendable () -> Bool
  }

  let client: ServerServiceClient
  let identity: ServerIdentity
  let label: String
  let home: String
  let files: ServerFilesService
  let methods: Set<String>
  let terminal: Terminal?
  let managedSSHInventory: ManagedSSHCopyInventory
  let isCurrent: @MainActor @Sendable () -> Bool

  var endpoint: CopyPickerEndpoint { .server(identity.serverID) }

  private static let updateRequired = "Update ibùdó on this server to copy files."

  private var supportsBrowsing: Bool { Self.browseMethods.isSubset(of: methods) }
  private var supportsReading: Bool { supportsBrowsing && methods.contains("files.read") }

  static func foldersDisabledReason(_ methods: some Sequence<String>) -> String? {
    methods.contains("files.mkdir") ? nil : "Update ibùdó on this server to create folders."
  }

  var option: CopyPickerEndpointOption {
    CopyPickerEndpointOption(
      id: endpoint, label: label, disabledReason: supportsBrowsing ? nil : Self.updateRequired,
      sourceDisabledReason: supportsReading ? nil : Self.updateRequired,
      destinationDisabledReason: writer == nil ? Self.updateRequired : nil,
      foldersDisabledReason: Self.foldersDisabledReason(methods))
  }

  var writer: Writer? {
    guard supportsBrowsing else { return nil }
    if let upload = try? HostFileUpload(client: client, identity: identity, advertisedMethods: methods) {
      return Writer(upload: upload, isCurrent: isCurrent)
    }
    guard HostFileUpload.methods.isSubset(of: methods), let terminal
    else { return nil }
    return Writer(upload: terminal.upload, isCurrent: terminal.isCurrent)
  }

  func createFolder(_ path: String) async throws {
    guard isCurrent() else { throw SSHFileUploadError.staleSession }
    guard let writer else { throw SSHFileUploadError.destinationUnavailable }
    do {
      try await writer.upload.createFolder(path)
    } catch {
      guard isCurrent() else { throw SSHFileUploadError.staleSession }
      throw error
    }
    guard isCurrent() else { throw SSHFileUploadError.staleSession }
  }

  func capture(_ path: String) async throws -> SSHFileCopyReader {
    guard supportsReading else { throw SSHFileUploadError.sourceUnavailable }
    return try await HostFileCopySource.capture(
      client: client, identity: identity, path: path, isCurrent: isCurrent)
  }

  func destination(for pane: PaneContentID?) async throws -> HostFileUpload.Destination? {
    guard isCurrent() else { throw SSHFileUploadError.staleSession }
    guard let terminal, terminal.id == pane, terminal.isCurrent(),
      methods.contains("files.upload.destination")
    else { return nil }
    let destination = try await terminal.upload.destination()
    guard terminal.isCurrent() else { throw SSHFileUploadError.staleSession }
    return destination
  }

  func list(_ path: String) async throws -> UploadPickerListing {
    guard isCurrent() else { throw SSHFileUploadError.staleSession }
    guard supportsBrowsing else {
      throw SSHFileUploadError.destinationUnavailable
    }
    let listing: FileTreeDirectoryListing
    do {
      listing = try await files.list(
        root: "/", path: path,
        filters: FileTreeFilters(showHiddenDotfiles: true, showStaticNoise: true), owner: identity,
        isCurrent: isCurrent)
    } catch ServerServiceError.staleIdentity {
      throw SSHFileUploadError.staleSession
    } catch {
      guard isCurrent() else { throw SSHFileUploadError.staleSession }
      throw SSHRemoteFilesError.readFailure(.internalError)
    }
    guard isCurrent() else { throw SSHFileUploadError.staleSession }
    let entries: [UploadPickerEntry] = listing.entries.compactMap { entry in
      guard entry.kind == .file || entry.kind == .directory || entry.kind == .package
      else { return nil }
      return UploadPickerEntry(
        path: entry.absolutePath, name: entry.name, isDirectory: entry.kind != .file,
        size: Int64(entry.byteSize ?? 0))
    }
    return UploadPickerListing(
      entries, links: listing.entries.filter { $0.kind == .symlink }.map(\.name),
      omitted: listing.omitted,
      limitedTotal: listing.isLimited ? listing.totalEntryCount : nil)
  }
}

extension ForwardedWorkspaceGraph {
  func uploadPickerOrigin(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) -> UploadPickerOrigin? {
    let focused = context.commandDeliveryTargetPane ?? context.selectedPane
    let owner = CopyPickerOwner.server(serverID)
    if request.payload.isEmpty {
      return UploadPickerOrigin(
        owner: owner, pane: focused, folder: focused?.reportedSSHFolder)
    }
    guard case .string(let rawID) = request.payload["pane_id"], !rawID.isEmpty
    else { return nil }
    let paneID = PaneContentID(rawID)
    guard let location = workspaceStore.workspace(containingPaneContentID: paneID),
      location.workspaceID == context.workspace?.id, location.workspaceTabID == context.workspaceTab?.id,
      let pane = location.tabStore.tabs.first(where: { $0.id == location.workspaceTabID })?
        .paneContents.first(where: { $0.id == paneID })
    else { return nil }
    if pane.kind == .sshTerminal {
      guard let target = UploadPickerTarget(request: request),
        managedSSHCopyInventory.matches(paneID, profileID: target.profileID)
      else { return nil }
      return UploadPickerOrigin(
        owner: owner, pane: focused?.id == paneID ? focused : nil,
        explicitPane: paneID, profileID: target.profileID,
        folder: target.destination ?? (focused?.id == paneID ? focused?.reportedSSHFolder : nil))
    }
    guard pane.kind == .terminal, request.payload["profile_id"] == nil else { return nil }
    return UploadPickerOrigin(
      owner: owner, pane: PaneActionContext(id: paneID, index: 0, kind: .terminal, title: ""),
      explicitPane: paneID, folder: UploadPickerTarget.folder(in: request))
  }

  func copyPickerServer(
    origin: UploadPickerOrigin, label: String? = nil,
    isCurrent: @escaping @MainActor @Sendable () -> Bool
  ) -> UploadPickerServer {
    let identity = handshake.cursor.identity
    // A server picked before a disconnect takes nothing after it.
    let connection = connectionID
    let isCurrent: @MainActor @Sendable () -> Bool = { [weak self] in
      self?.connectionID == connection && isCurrent()
    }
    let preferred = origin.owner == .server(serverID) && origin.pane?.kind == .terminal
      ? origin.pane?.id : nil
    let panes = workspaceStore.workspaces.flatMap { workspace in
      workspace.tabStore.tabs.flatMap { $0.paneContents.filter { $0.kind == .terminal }.map(\.id) }
    }
    let candidates = (preferred.map { [$0] } ?? []) + panes
    var terminal: UploadPickerServer.Terminal?
    for pane in candidates {
      guard let attachment = terminalRuntimeRegistry.forwardedUploadAttachment(pane) else { continue }
      terminal = UploadPickerServer.Terminal(
        id: pane, upload: HostFileUpload(client: serviceClient, identity: identity, terminalID: pane.rawValue),
        isCurrent: { [weak self] in
          isCurrent() && self?.terminalRuntimeRegistry.forwardedUploadAttachment(pane) == attachment
        })
      break
    }
    var inventory = managedSSHCopyInventory
    inventory.isCurrent = isCurrent
    return UploadPickerServer(
      client: serviceClient, identity: identity, label: label ?? handshake.info.hostname,
      home: handshake.info.home,
      files: ServerFilesService(client: serviceClient), methods: Set(handshake.info.methods),
      terminal: terminal, managedSSHInventory: inventory, isCurrent: isCurrent)
  }
}
