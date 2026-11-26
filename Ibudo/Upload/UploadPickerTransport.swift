import Foundation
import IbudoAppShell
import IbudoCore
import IbudoTerminalRuntime

/// Browsing sessions are independent from the immutable captures retained by a copy batch.
@MainActor
final class UploadPickerTransport {
  typealias CopyFile = @MainActor (
    SSHFileCopySource, SSHFileCopyDestination, UUID, SSHFileUploadCollisionPolicy,
    @escaping @Sendable (Int64) async -> Void, @escaping @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult

  private let registry: TerminalRuntimeRegistry
  private let forwarded: ForwardedUploadPickerTarget?
  private let forwardedHome: String?
  private var forwardedDirectory: String?
  private var forwardedDirectoryIdentity: HostFileUpload.DestinationIdentity?
  private let copyFile: CopyFile
  private let files = UploadPickerLocalFiles()
  private var sessions: [UploadPickerSide: SSHCapturedUploadSession] = [:]
  private var sources: [String: SSHFileCopySource] = [:]
  private var destination: SSHFileCopyDestination?
  init(
    registry: TerminalRuntimeRegistry, copyFile: CopyFile? = nil,
    forwarded: ForwardedUploadPickerTarget? = nil, forwardedHome: String? = nil
  ) {
    self.registry = registry
    self.copyFile = copyFile ?? registry.copyFile
    self.forwarded = forwarded
    self.forwardedHome = forwardedHome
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
    destination = nil
    forwardedDirectory = nil
    forwardedDirectoryIdentity = nil
    await files.reset()
  }
  func home(
    _ side: UploadPickerSide, endpoint: UploadPickerEndpoint,
    capturedSession: SSHCapturedUploadSession? = nil
  ) async throws -> String {
    if case .forwarded = endpoint {
      guard let forwarded, endpoint == forwarded.endpoint, side == .destination,
        forwarded.isCurrent(), let forwardedHome
      else { throw SSHFileUploadError.staleSession }
      return forwardedHome
    }
    guard case .remote(let pane) = endpoint else {
      return FileManager.default.homeDirectoryForCurrentUser.path
    }
    let session: SSHCapturedUploadSession
    do { session = try capturedSession ?? registry.captureUploadSession(pane) } catch SSHFileUploadError
      .helperUnavailable
    {
      _ = registry.retrySSHRemoteCapability(for: pane)
      throw SSHFileUploadError.helperUnavailable
    }
    sessions[side] = session
    return try await registry.uploadRemoteHome(session)
  }
  func list(_ side: UploadPickerSide, endpoint: UploadPickerEndpoint, path: String) async throws
    -> [UploadPickerEntry]
  {
    if case .forwarded = endpoint {
      guard let forwarded, endpoint == forwarded.endpoint, side == .destination
      else { throw SSHFileUploadError.staleSession }
      return try await forwarded.list(path)
    }
    guard case .remote(let pane) = endpoint else { return try await files.list(path) }
    guard let session = sessions[side], session.option.paneContentID == pane else {
      throw SSHFileUploadError.staleSession
    }
    let response = try await registry.listUploadRemoteFolder(path, session: session)
    guard case .list(let entries) = response else { throw SSHFileUploadError.protocolFailure }
    return entries.filter { $0.kind == .directory || $0.kind == .file }.map {
      UploadPickerEntry(
        path: (path as NSString).appendingPathComponent($0.name),
        name: $0.name, isDirectory: $0.kind == .directory, size: $0.size)
    }
  }
  func prepare(
    source: UploadPickerEndpoint, destination endpoint: UploadPickerEndpoint,
    path: String, entries: [UploadPickerEntry]
  ) async -> [String: SSHFileUploadError] {
    sources = [:]
    destination = nil
    forwardedDirectory = nil
    forwardedDirectoryIdentity = nil
    let sourceSession = sessions[.source]
    let targetSession = sessions[.destination]
    do {
      if let forwarded, endpoint != forwarded.endpoint || source != .local {
        throw SSHFileUploadError.staleSession
      }
      switch endpoint {
      case .forwarded:
        guard let forwarded, forwarded.isCurrent() else { throw SSHFileUploadError.staleSession }
        forwardedDirectory = path
      case .local:
        destination = .local(try SSHLocalCopyFolder.capture(URL(fileURLWithPath: path)))
      case .remote:
        guard let targetSession, targetSession.option.paneContentID == endpoint.paneID else {
          throw SSHFileUploadError.staleSession
        }
        try registry.validateUploadSession(targetSession)
        destination = .remote(path: path, session: targetSession)
      }
    } catch { return Dictionary(uniqueKeysWithValues: entries.map { ($0.path, normalize(error)) }) }
    var failures: [String: SSHFileUploadError] = [:]
    // Capture every selected revision before publishing any destination file.
    for entry in entries {
      do {
        try Task.checkCancellation()
        let captured: SSHFileCopySource
        switch source {
        case .forwarded: throw SSHFileUploadError.staleSession
        case .local: captured = .local(try await files.source(entry.path))
        case .remote:
          guard let sourceSession, sourceSession.option.paneContentID == source.paneID else {
            throw SSHFileUploadError.staleSession
          }
          captured = .remote(
            try await registry.captureRemoteCopyFile(entry.path, session: sourceSession))
        }
        guard captured.size == entry.size else { throw SSHFileUploadError.sourceChanged }
        sources[entry.path] = captured
      } catch { failures[entry.path] = normalize(error) }
    }
    return failures
  }
  func copy(
    _ entry: UploadPickerEntry, attempt: UUID, policy: SSHFileUploadCollisionPolicy,
    progress: @escaping @Sendable (Int64) async -> Void,
    finalizing: @escaping @Sendable () async -> Void
  ) async throws -> SSHFileUploadResult {
    guard let source = sources[entry.path] else { throw SSHFileUploadError.sourceUnavailable }
    let gate = UploadPickerProgressGate(deliver: progress)
    if let forwarded {
      guard let directory = forwardedDirectory, case .local(let file) = source else {
        throw SSHFileUploadError.staleSession
      }
      return try await forwarded.upload.upload(
        file, to: directory, policy: policy, destinationIdentity: forwardedDirectoryIdentity,
        onBegin: { identity in
          if self.forwardedDirectoryIdentity == nil { self.forwardedDirectoryIdentity = identity }
        }, isCurrent: forwarded.isCurrent,
        progress: { await gate.update($0) }, finalizing: finalizing)
    }
    guard let destination else { throw SSHFileUploadError.sourceUnavailable }
    return try await copyFile(source, destination, attempt, policy, { await gate.update($0) }, finalizing)
  }
  private func normalize(_ error: Error) -> SSHFileUploadError {
    error as? SSHFileUploadError ?? (Task.isCancelled ? .cancelled : .sourceUnavailable)
  }
}

actor UploadPickerLocalFiles {
  private var captured: [String: SSHLocalUploadFile] = [:]
  func reset() { captured = [:] }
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

  func list(_ path: String) throws -> [UploadPickerEntry] {
    let urls = try FileManager.default.contentsOfDirectory(
      at: URL(fileURLWithPath: path),
      includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
      options: [])
    return urls.compactMap { url in
      guard
        let values = try? url.resourceValues(forKeys: [
          .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
        ]),
        values.isSymbolicLink != true
      else { return nil }
      if values.isDirectory == true {
        return UploadPickerEntry(
          path: url.path, name: url.lastPathComponent, isDirectory: true, size: 0)
      }
      guard values.isRegularFile == true, let file = try? SSHLocalUploadFile.capture(url) else {
        return nil
      }
      // Preserve metadata already selected/listed so a changed source cannot be silently accepted.
      if captured[url.path] == nil { captured[url.path] = file }
      return UploadPickerEntry(
        path: url.path, name: file.basename, isDirectory: false, size: file.size)
    }.sorted { lhs, rhs in
      if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
      return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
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
