import Foundation
import IbudoAppShell
import IbudoCore
import IbudoTerminalRuntime

@MainActor
struct UploadPickerManagedSession {
  // Home, listing, reads and upload begin are carried by the SSH exchange.
  private static let readMethods: Set<String> = [
    "ssh.connections.read", "ssh.exchange.begin", "ssh.exchange.append", "ssh.exchange.submit",
    "ssh.exchange.status", "ssh.exchange.page", "ssh.exchange.release",
  ]
  private static let writeMethods = readMethods.union([
    "ssh.upload.status", "ssh.upload.append", "ssh.upload.commit",
    "ssh.upload.cancel", "ssh.upload.release",
  ])

  let option: CopyPickerEndpointOption
  let inventory: ManagedSSHCopyInventory
  let entry: ManagedSSHCopyInventory.Endpoint

  static func load(
    from inventory: ManagedSSHCopyInventory, owner: CopyPickerOwner, methods: Set<String>? = nil
  ) async throws -> [Self] {
    let entries = try await inventory.endpoints()
    guard !entries.isEmpty else { return [] }
    let foldersDisabledReason = UploadPickerServer.foldersDisabledReason(
      try await inventory.advertisedMethods())
    let update = "Update ibùdó on this server to copy files through SSH."
    let canRead = methods.map { readMethods.isSubset(of: $0) } ?? true
    let canWrite = methods.map { writeMethods.isSubset(of: $0) } ?? true
    return entries.map { entry in
      let option = CopyPickerEndpointOption(
        id: .ssh(owner, entry.paneID), label: entry.label, profileID: entry.profileID,
        disabledReason: canRead ? nil : update,
        destinationDisabledReason: canWrite ? nil : update,
        foldersDisabledReason: foldersDisabledReason)
      return Self(option: option, inventory: inventory, entry: entry)
    }
  }

  /// Follows the pane's current connection, which may have replaced the one this entry was listed with.
  func capture(onReconnect: (@MainActor () -> Void)? = nil) async throws -> SSHManagedCopyEndpoint {
    try await inventory.capture(entry.paneID, onReconnect: onReconnect)
  }
}

/// Browsing sessions are independent from the immutable captures retained by a copy batch.
@MainActor
final class UploadPickerTransport {
  typealias CopyFile = @MainActor (
    SSHFileCopySource, SSHFileCopyDestination, SSHFileUploadCollisionPolicy,
    @escaping @Sendable (Int64) async -> Void, @escaping @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult

  private enum Source {
    case localOrSSH(SSHFileCopySource)
    case server(SSHFileCopyReader)
    case managed(SSHManagedCopyFile)

    var size: Int64 {
      switch self {
      case .localOrSSH(let source): source.size
      case .server(let reader): reader.size
      case .managed(let file): file.size
      }
    }
  }

  private enum Destination {
    case localOrSSH(SSHFileCopyDestination)
    case server(UploadPickerServer.Writer)
    case managed(SSHManagedCopyEndpoint)
  }

  private let registry: TerminalRuntimeRegistry
  private let servers: [CopyPickerEndpoint: UploadPickerServer]
  private let managed: [CopyPickerEndpoint: UploadPickerManagedSession]
  private var managedCaptures: [UploadPickerSide: (CopyPickerEndpoint, SSHManagedCopyEndpoint)] = [:]
  private var homeRequests: [UploadPickerSide: UUID] = [:]
  private var lookedAt: Set<CopyPickerEndpoint> = []
  private var serverDirectoryIdentities: [String: HostFileUpload.DestinationIdentity] = [:]
  private var copying = 0
  private let copyFile: CopyFile
  private let files = UploadPickerLocalFiles()
  private var sessions: [UploadPickerSide: SSHCapturedUploadSession] = [:]
  private var sources: [String: Source] = [:]
  /// Captures one file of a ticked folder from the batch's source.
  private var captureFolderFile: (@MainActor (String) async throws -> Source)?
  private var destination: Destination?
  init(
    registry: TerminalRuntimeRegistry, copyFile: CopyFile? = nil,
    servers: [UploadPickerServer] = [], managedSSH: [UploadPickerManagedSession] = []
  ) {
    self.registry = registry
    self.copyFile = copyFile ?? registry.copyFile
    self.servers = Dictionary(servers.map { ($0.endpoint, $0) }, uniquingKeysWith: { first, _ in first })
    managed = Dictionary(
      managedSSH.map { ($0.option.id, $0) }, uniquingKeysWith: { first, _ in first })
  }

  func captureLocalSources(_ paths: [String]) async throws -> [UploadPickerEntry] {
    try await files.capture(paths)
  }

  func captureAndApproveLocalSources(
    _ paths: [String], approve: ([UploadPickerEntry]) async throws -> Void
  ) async throws -> [UploadPickerEntry] {
    let entries = try await captureLocalSources(paths)
    try await approve(entries)
    try await files.validateCapturedSources(paths)
    return entries
  }

  func reset() async {
    sources = [:]
    captureFolderFile = nil
    destination = nil
    serverDirectoryIdentities = [:]
    await files.reset()
  }
  func home(
    _ side: UploadPickerSide, endpoint: UploadPickerEndpoint, profileID: UUID? = nil,
    capturedSession: SSHCapturedUploadSession? = nil,
    progress: @escaping @MainActor (String) -> Void = { _ in }
  ) async throws -> String {
    let request = UUID()
    homeRequests[side] = request
    if let managed = managed[endpoint] {
      // Opening the picker on a pane whose connection is down only reports it; trying again reconnects.
      let firstLook = lookedAt.insert(endpoint).inserted
      var reconnecting: (@MainActor () -> Void)?
      if !firstLook {
        reconnecting = { [weak self] in
          if self?.homeRequests[side] == request { progress("Reconnecting…") }
        }
      }
      let capture = try await managed.capture(onReconnect: reconnecting)
      let path = try await capture.home()
      guard homeRequests[side] == request else { throw SSHFileUploadError.staleSession }
      managedCaptures[side] = (endpoint, capture)
      return path
    }
    switch endpoint {
    case .local:
      return FileManager.default.homeDirectoryForCurrentUser.path
    case .server:
      guard let server = servers[endpoint], server.isCurrent()
      else { throw SSHFileUploadError.staleSession }
      return server.home
    case .ssh(.server, _):
      throw SSHFileUploadError.destinationUnavailable
    case .ssh(.local, _):
      break
    }
    guard let pane = endpoint.paneID else { throw SSHFileUploadError.staleSession }
    let session: SSHCapturedUploadSession
    do { session = try capturedSession ?? registry.captureUploadSession(pane) } catch SSHFileUploadError
      .helperUnavailable
    {
      _ = registry.retrySSHRemoteCapability(for: pane)
      throw SSHFileUploadError.helperUnavailable
    }
    guard profileID == nil || session.option.profileID == profileID
    else { throw SSHFileUploadError.staleSession }
    sessions[side] = session
    return try await registry.uploadRemoteHome(session)
  }
  func list(_ side: UploadPickerSide, endpoint: UploadPickerEndpoint, path: String) async throws
    -> UploadPickerListing
  {
    if case .server = endpoint {
      guard let server = servers[endpoint]
      else { throw SSHFileUploadError.staleSession }
      return try await server.list(path)
    }
    if endpoint == .local { return try await files.list(path) }
    if managed[endpoint] != nil {
      guard let capture = managedCapture(side, endpoint: endpoint)
      else { throw SSHFileUploadError.staleSession }
      return try entries(from: await capture.list(path), at: path)
    }
    guard case .ssh(.local, let pane) = endpoint else { throw SSHFileUploadError.staleSession }
    guard let session = sessions[side], session.option.paneContentID == pane else {
      throw SSHFileUploadError.staleSession
    }
    return try entries(from: await registry.listUploadRemoteFolder(path, session: session), at: path)
  }

  func createFolder(endpoint: UploadPickerEndpoint, path: String) async throws {
    switch endpoint {
    case .local:
      try await files.createFolder(path)
    case .server:
      guard let server = servers[endpoint] else { throw SSHFileUploadError.staleSession }
      try await server.createFolder(path)
    case .ssh:
      guard let capture = managedCapture(.destination, endpoint: endpoint)
      else { throw SSHFileUploadError.staleSession }
      try await capture.createFolder(path)
    }
  }

  private func managedCapture(
    _ side: UploadPickerSide, endpoint: CopyPickerEndpoint
  ) -> SSHManagedCopyEndpoint? {
    guard let (key, capture) = managedCaptures[side], key == endpoint else { return nil }
    return capture
  }

  private func entries(from response: SSHRemoteFilesResponse, at path: String) throws
    -> UploadPickerListing
  {
    let entries: [SSHRemoteFileEntry]
    var omitted: [String] = []
    var limitedTotal: Int?
    switch response {
    case .list(let listed, let names): (entries, omitted) = (listed, names)
    case .truncatedList(let listed, let total): (entries, limitedTotal) = (listed, total)
    default: throw SSHFileUploadError.protocolFailure
    }
    let shown = entries.filter { $0.kind == .directory || $0.kind == .file }.map {
      UploadPickerEntry(
        path: (path as NSString).appendingPathComponent($0.name),
        name: $0.name, isDirectory: $0.kind == .directory, size: $0.size)
    }
    return UploadPickerListing(
      shown, links: entries.filter { $0.kind == .symlink }.map(\.name), omitted: omitted,
      limitedTotal: limitedTotal)
  }
  func prepare(
    source: UploadPickerEndpoint, destination endpoint: UploadPickerEndpoint,
    path: String, entries: [UploadPickerEntry]
  ) async -> [String: SSHFileUploadError] {
    sources = [:]
    destination = nil
    serverDirectoryIdentities = [:]
    let sourceSession = sessions[.source]
    let managedSource = managedCapture(.source, endpoint: source)
    captureFolderFile = { [weak self, files] path in
      guard let self else { throw SSHFileUploadError.staleSession }
      if source == .local { return .localOrSSH(.local(try await files.current(path))) }
      return try await self.captureSource(
        source, path: path, session: sourceSession, managed: managedSource)
    }
    do {
      destination = try await captureDestination(endpoint, path: path)
    } catch { return Dictionary(uniqueKeysWithValues: entries.map { ($0.path, normalize(error)) }) }
    var failures: [String: SSHFileUploadError] = [:]
    // Capture every selected revision before publishing any destination file.
    for entry in entries where !entry.isDirectory {
      do {
        try Task.checkCancellation()
        let captured = try await captureSource(
          source, path: entry.path, session: sourceSession, managed: managedSource)
        guard captured.size == entry.size else { throw SSHFileUploadError.sourceChanged }
        sources[entry.path] = captured
      } catch { failures[entry.path] = normalize(error) }
    }
    return failures
  }

  private func captureDestination(
    _ endpoint: UploadPickerEndpoint, path: String
  ) async throws -> Destination {
    switch endpoint {
    case .server:
      guard let server = servers[endpoint], server.isCurrent()
      else { throw SSHFileUploadError.staleSession }
      guard let writer = server.writer else { throw SSHFileUploadError.destinationUnavailable }
      guard writer.isCurrent() else { throw SSHFileUploadError.staleSession }
      return .server(writer)
    case .ssh where managed[endpoint] != nil:
      guard let capture = managedCapture(.destination, endpoint: endpoint)
      else { throw SSHFileUploadError.staleSession }
      try await capture.validate()
      return .managed(capture)
    case .ssh(.server, _):
      throw SSHFileUploadError.staleSession
    case .local:
      return .localOrSSH(.local(try SSHLocalCopyFolder.capture(URL(fileURLWithPath: path))))
    case .ssh(.local, _):
      guard let session = sessions[.destination], session.option.paneContentID == endpoint.paneID
      else { throw SSHFileUploadError.staleSession }
      try registry.validateUploadSession(session)
      return .localOrSSH(.remote(path: path, session: session))
    }
  }

  private func captureSource(
    _ source: UploadPickerEndpoint, path: String,
    session: SSHCapturedUploadSession?, managed managedSource: SSHManagedCopyEndpoint?
  ) async throws -> Source {
    switch source {
    case .server:
      guard let server = servers[source] else { throw SSHFileUploadError.staleSession }
      return .server(try await server.capture(path))
    case .ssh where managed[source] != nil:
      guard let managedSource else { throw SSHFileUploadError.staleSession }
      return .managed(try await managedSource.captureCopyFile(path: path))
    case .ssh(.server, _): throw SSHFileUploadError.staleSession
    case .local: return .localOrSSH(.local(try await files.source(path)))
    case .ssh(.local, _):
      guard let session, session.option.paneContentID == source.paneID
      else { throw SSHFileUploadError.staleSession }
      return .localOrSSH(.remote(try await registry.captureRemoteCopyFile(path, session: session)))
    }
  }
  func copy(
    _ entry: UploadPickerEntry, to directory: String, inFolder: Bool,
    policy: SSHFileUploadCollisionPolicy,
    progress: @escaping @Sendable (Int64) async -> Void,
    finalizing: @escaping @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    copying += 1
    defer { copying -= 1 }
    // Unlike ticked files, a folder's files are captured only now, so they are copied as they are.
    let source: Source
    if inFolder {
      guard let captureFolderFile else { throw SSHFileUploadError.sourceUnavailable }
      do { source = try await captureFolderFile(entry.path) } catch { throw normalize(error) }
    } else {
      guard let captured = sources[entry.path] else { throw SSHFileUploadError.sourceUnavailable }
      source = captured
    }
    guard var destination else { throw SSHFileUploadError.destinationUnavailable }
    if inFolder, case .localOrSSH(.local) = destination {
      destination = .localOrSSH(
        .local(try SSHLocalCopyFolder.capture(URL(fileURLWithPath: directory))))
    }
    let gate = UploadPickerProgressGate(deliver: progress)
    let report: @Sendable (Int64) async -> Void = { await gate.update($0) }
    switch (source, destination) {
    case (.localOrSSH(let source), .localOrSSH(let destination)):
      return try await copyFile(source, destination, policy, report, finalizing)
    case (.managed(let file), .managed(let endpoint)):
      return try await endpoint.copy(
        file, to: directory, policy: policy, quiet: inFolder, progress: report,
        finalizing: finalizing)
    case (_, .managed(let endpoint)):
      return try await endpoint.upload(
        reader(for: source), to: directory, policy: policy, quiet: inFolder, progress: report,
        finalizing: finalizing)
    case (_, .localOrSSH(.local(let folder))):
      return try await SSHFileDownloadTransfer.copy(
        reader(for: source), to: folder, collisionPolicy: policy,
        progress: report, finalizing: finalizing)
    case (_, .localOrSSH(.remote(let path, let session))):
      return try await registry.uploadCopyReader(
        reader(for: source), to: path, session: session, collisionPolicy: policy,
        progress: report, finalizing: finalizing)
    case (_, .server(let writer)):
      return try await upload(reader(for: source), to: directory, writer: writer, policy: policy,
        progress: report, finalizing: finalizing)
    }
  }

  private func reader(for source: Source) -> SSHFileCopyReader {
    var reader = switch source {
    case .localOrSSH(let existing): registry.copyReader(existing)
    case .managed(let file): file.reader
    case .server(let reader): reader
    }
    // On a slow link to another Mac, the health check waits behind every file in turn, and closes the
    // link after five seconds. Half as much at once keeps that wait as short as for one file.
    reader.share = { [weak self] in
      let copying = self?.copying ?? 1
      return SSHFileCopyReader.maximumChunkSize / (copying > 1 ? 2 * copying : 1)
    }
    return reader
  }

  private func upload(
    _ reader: SSHFileCopyReader, to directory: String, writer: UploadPickerServer.Writer,
    policy: SSHFileUploadCollisionPolicy, progress: @escaping @Sendable (Int64) async -> Void,
    finalizing: @escaping @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    try await writer.upload.upload(
      reader, to: directory, policy: policy,
      destinationIdentity: serverDirectoryIdentities[directory],
      onBegin: { identity in
        // Files copied at once can all begin before the folder's identity is known.
        guard self.serverDirectoryIdentities[directory, default: identity] == identity
        else { throw SSHFileUploadError.staleDestination }
        self.serverDirectoryIdentities[directory] = identity
      }, isCurrent: writer.isCurrent, progress: progress, finalizing: finalizing)
  }

  private func normalize(_ error: Error) -> SSHFileUploadError {
    error as? SSHFileUploadError ?? (Task.isCancelled ? .cancelled : .sourceUnavailable)
  }
}

actor UploadPickerLocalFiles {
  private var captured: [String: SSHLocalUploadFile] = [:]
  func reset() { captured = [:] }
  /// The file as it is now, whatever a listing saw.
  func current(_ path: String) throws -> SSHLocalUploadFile {
    try SSHLocalUploadFile.capture(URL(fileURLWithPath: path))
  }
  func createFolder(_ path: String) throws {
    try SSHLocalCopyFolder.create(URL(fileURLWithPath: path))
  }
  func capture(_ paths: [String]) throws -> [UploadPickerEntry] {
    let files = try paths.map { path in
      try Task.checkCancellation()
      return try SSHLocalUploadFile.capture(URL(fileURLWithPath: path))
    }
    return zip(paths, files).map { path, file in
      captured[path] = file
      return UploadPickerEntry(path: path, name: file.basename, isDirectory: false, size: file.size)
    }
  }

  func list(_ path: String) throws -> UploadPickerListing {
    let urls = try FileManager.default.contentsOfDirectory(
      at: URL(fileURLWithPath: path),
      includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
      options: [])
    var links: [String] = []
    var omitted: [String] = []
    let entries: [UploadPickerEntry] = urls.compactMap { url in
      guard SSHRemoteFilesRequest.isValidPath("/" + url.lastPathComponent) else {
        omitted.append(url.lastPathComponent)
        return nil
      }
      guard
        let values = try? url.resourceValues(forKeys: [
          .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
        ])
      else { return nil }
      if values.isSymbolicLink == true {
        links.append(url.lastPathComponent)
        return nil
      }
      // Entries extend the requested path, not the URL's resolved one (`/tmp` lists as `/private/tmp`),
      // so that they match the paths the picker builds, such as a folder it has just created.
      let entryPath = (path as NSString).appendingPathComponent(url.lastPathComponent)
      if values.isDirectory == true {
        return UploadPickerEntry(
          path: entryPath, name: url.lastPathComponent, isDirectory: true, size: 0)
      }
      guard values.isRegularFile == true else { return nil }
      // A file that cannot be opened stays listed and uncaptured, so that copying it fails.
      let file = try? SSHLocalUploadFile.capture(url)
      // Preserve metadata already selected/listed so a changed source cannot be silently accepted.
      if captured[entryPath] == nil { captured[entryPath] = file }
      return UploadPickerEntry(
        path: entryPath, name: url.lastPathComponent, isDirectory: false,
        size: file?.size ?? Int64(values.fileSize ?? 0))
    }.sorted { lhs, rhs in
      if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
      return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
    return UploadPickerListing(entries, links: links, omitted: omitted)
  }
  func validateCapturedSources(_ paths: [String]) throws {
    for path in paths {
      try Task.checkCancellation()
      do {
        try source(path).validateIdentity()
      } catch is SSHFileUploadError {
        throw SSHFileUploadError.sourceChanged
      }
    }
  }

  func source(_ path: String) throws -> SSHLocalUploadFile {
    guard let source = captured[path] else { throw SSHFileUploadError.sourceUnavailable }
    return source
  }
}

private actor UploadPickerProgressGate {
  private var lastUpdate = Date.distantPast
  private let deliver: @Sendable (Int64) async -> Void
  init(deliver: @escaping @Sendable (Int64) async -> Void) { self.deliver = deliver }
  func update(_ bytes: Int64) async {
    let now = Date()
    guard now.timeIntervalSince(lastUpdate) >= 0.1 else { return }
    lastUpdate = now
    await deliver(bytes)
  }
}
