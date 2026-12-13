import Darwin
import Foundation
import IbudoCore

public struct GitRepositoryFileInfo: Sendable, Equatable {
  public enum Kind: Sendable { case regular, symlink, directory, missing, unavailable }
  public let kind: Kind
  public let size: Int64
  /// Nanoseconds since the epoch, when the backend reports it. Cache keys need it; nil disables caching.
  public let modTimeNS: Int64?

  public init(kind: Kind, size: Int64 = 0, modTimeNS: Int64? = nil) {
    self.kind = kind
    self.size = size
    self.modTimeNS = modTimeNS
  }
}

public protocol GitRepositoryFiles: Sendable {
  func stat(repositoryID: GitRepositoryID, path: String) async throws -> GitRepositoryFileInfo
  func read(repositoryID: GitRepositoryID, path: String, offset: Int64, maxBytes: Int) async throws -> Data
  func markerExists(
    repositoryID: GitRepositoryID, marker: GitRemoteAdministrativeMarker, requestID: GitRequestID
  ) async throws -> Bool
  /// Feeds a regular file to `body` in `GitRemoteLimits.chunkBytes` pieces until it returns `false`
  /// or the file ends.
  func streamChunks(
    repositoryID: GitRepositoryID, path: String, _ body: (Data) throws -> Bool
  ) async throws
  /// Same as `streamChunks`, but a caller that already statted the file passes its size so a
  /// remote backend can keep several reads in flight instead of paying one round trip per chunk.
  func streamChunks(
    repositoryID: GitRepositoryID, path: String, expectedSize: Int64?, _ body: (Data) throws -> Bool
  ) async throws
}

extension GitRepositoryFiles {
  public func streamChunks(
    repositoryID: GitRepositoryID, path: String, _ body: (Data) throws -> Bool
  ) async throws {
    try await streamSequentially(
      repositoryID: repositoryID, path: path, from: 0, body)
  }

  public func streamChunks(
    repositoryID: GitRepositoryID, path: String, expectedSize: Int64?, _ body: (Data) throws -> Bool
  ) async throws {
    let chunkSize = Int64(GitRemoteLimits.chunkBytes)
    guard let expectedSize, expectedSize > chunkSize else {
      return try await streamChunks(repositoryID: repositoryID, path: path, body)
    }
    let offsets = Array(stride(from: Int64(0), to: expectedSize, by: GitRemoteLimits.chunkBytes))
    let depth = 4
    var position: Int64 = 0
    var diverged = false
    try await withThrowingTaskGroup(of: (Int, Data).self) { group in
      var ready: [Int: Data] = [:]
      var dispatched = 0
      var consumed = 0
      while consumed < offsets.count {
        while dispatched < offsets.count, dispatched - consumed < depth {
          let index = dispatched
          let offset = offsets[index]
          group.addTask {
            (index, try await self.read(
              repositoryID: repositoryID, path: path, offset: offset,
              maxBytes: GitRemoteLimits.chunkBytes))
          }
          dispatched += 1
        }
        while ready[consumed] == nil, let (index, data) = try await group.next() {
          ready[index] = data
        }
        guard let chunk = ready.removeValue(forKey: consumed) else { break }
        if chunk.isEmpty { group.cancelAll(); return }
        if try !body(chunk) { group.cancelAll(); return }
        position += Int64(chunk.count)
        consumed += 1
        // A short chunk before the end means the file changed since the stat. Stop trusting the
        // precomputed offsets and finish one chunk at a time from the real position.
        if chunk.count < GitRemoteLimits.chunkBytes, consumed < offsets.count {
          diverged = true
          group.cancelAll()
          return
        }
      }
    }
    guard diverged else { return }
    try await streamSequentially(
      repositoryID: repositoryID, path: path, from: position, body)
  }

  private func streamSequentially(
    repositoryID: GitRepositoryID, path: String, from start: Int64, _ body: (Data) throws -> Bool
  ) async throws {
    var offset = start
    while true {
      let chunk = try await read(
        repositoryID: repositoryID, path: path, offset: offset, maxBytes: GitRemoteLimits.chunkBytes)
      if chunk.isEmpty { return }
      if try !body(chunk) { return }
      offset += Int64(chunk.count)
    }
  }
}

public struct GitLocalRepositoryFiles: GitRepositoryFiles {
  private let commandRunner: any GitCommandRunning

  public init(commandRunner: any GitCommandRunning = GitProcessCommandRunner()) {
    self.commandRunner = commandRunner
  }

  public func stat(repositoryID: GitRepositoryID, path: String) async throws -> GitRepositoryFileInfo {
    try info(of: try fileURL(repositoryID: repositoryID, path: path))
  }

  private func info(of url: URL) throws -> GitRepositoryFileInfo {
    do {
      let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
      var st = Darwin.stat()
      let modTimeNS: Int64? =
        Darwin.lstat(url.path, &st) == 0
        ? Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        : values.contentModificationDate.map { Int64($0.timeIntervalSince1970 * 1_000_000_000) }
      return GitRepositoryFileInfo(
        kind: values.isSymbolicLink == true ? .symlink : values.isDirectory == true ? .directory
          : values.isRegularFile == true ? .regular : .unavailable,
        size: Int64(values.fileSize ?? 0),
        modTimeNS: modTimeNS)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return GitRepositoryFileInfo(kind: .missing)
    }
  }

  public func read(
    repositoryID: GitRepositoryID, path: String, offset: Int64, maxBytes: Int
  ) async throws -> Data {
    guard offset >= 0, maxBytes > 0 else { throw GitRemoteTransportError.invalidRepository }
    let handle = try openRegularFile(repositoryID: repositoryID, path: path)
    defer { try? handle.close() }
    try handle.seek(toOffset: UInt64(offset))
    return try handle.read(upToCount: min(maxBytes, GitRemoteLimits.chunkBytes)) ?? Data()
  }

  /// Resolves containment and the file kind once, then streams the file over one handle.
  public func streamChunks(
    repositoryID: GitRepositoryID, path: String, _ body: (Data) throws -> Bool
  ) async throws {
    let handle = try openRegularFile(repositoryID: repositoryID, path: path)
    defer { try? handle.close() }
    while let chunk = try handle.read(upToCount: GitRemoteLimits.chunkBytes), !chunk.isEmpty {
      if try !body(chunk) { return }
    }
  }

  public func streamChunks(
    repositoryID: GitRepositoryID, path: String, expectedSize: Int64?, _ body: (Data) throws -> Bool
  ) async throws {
    try await streamChunks(repositoryID: repositoryID, path: path, body)
  }

  private func openRegularFile(repositoryID: GitRepositoryID, path: String) throws -> FileHandle {
    let url = try fileURL(repositoryID: repositoryID, path: path)
    guard try info(of: url).kind == .regular else { throw GitRemoteTransportError.invalidRepository }
    return try FileHandle(forReadingFrom: url)
  }

  public func markerExists(
    repositoryID: GitRepositoryID, marker: GitRemoteAdministrativeMarker, requestID: GitRequestID
  ) async throws -> Bool {
    try validate(repositoryID)
    let result = await commandRunner.run(GitCommandRequest(
      repoRoot: repositoryID.root, repositoryID: repositoryID,
      arguments: ["rev-parse", "--git-path", marker.rawValue], standardInput: .closed,
      timeout: 5, requestID: requestID))
    guard result.succeeded, !result.stdoutTruncated,
      let output = String(data: result.stdout, encoding: .utf8)
    else { throw GitRemoteTransportError.unavailable }
    let path = output.trimmingCharacters(in: .newlines)
    guard !path.isEmpty, !path.contains("\n"), !path.contains("\0") else {
      throw GitRemoteTransportError.invalidRepository
    }
    let url = URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: repositoryID.root, isDirectory: true))
    return FileManager.default.fileExists(atPath: url.standardized.path)
  }

  private func validate(_ repositoryID: GitRepositoryID) throws {
    guard repositoryID.endpoint == .local,
      commandRunner.boundRepositoryID == nil || commandRunner.boundRepositoryID == repositoryID
    else { throw GitRemoteTransportError.invalidRepository }
  }

  private func fileURL(repositoryID: GitRepositoryID, path: String) throws -> URL {
    try validate(repositoryID)
    guard let relative = RepositoryRelativePath(rawValue: path) else {
      throw GitRemoteTransportError.invalidRepository
    }
    let root = URL(fileURLWithPath: repositoryID.root).resolvingSymlinksInPath().standardizedFileURL
    let candidate = root.appendingPathComponent(relative.value).standardizedFileURL
    let resolvedParent = candidate.deletingLastPathComponent().resolvingSymlinksInPath()
    guard resolvedParent.path == root.path || resolvedParent.path.hasPrefix(root.path + "/") else {
      throw GitRemoteTransportError.invalidRepository
    }
    return candidate
  }
}

extension GitRemoteRepositoryFiles: GitRepositoryFiles {
  public func stat(repositoryID: GitRepositoryID, path: String) async throws -> GitRepositoryFileInfo {
    try validate(repositoryID)
    let result = try await stat(path: path)
    return GitRepositoryFileInfo(
      kind: result.kind == "file" ? .regular : result.kind == "symlink" ? .symlink
        : result.kind == "directory" ? .directory : result.kind == "missing" ? .missing : .unavailable,
      size: result.size ?? 0, modTimeNS: result.modTimeNS)
  }

  public func read(
    repositoryID: GitRepositoryID, path: String, offset: Int64, maxBytes: Int
  ) async throws -> Data {
    try validate(repositoryID)
    return try await read(path: path, offset: offset, maxBytes: maxBytes).data ?? Data()
  }

  public func markerExists(
    repositoryID: GitRepositoryID, marker: GitRemoteAdministrativeMarker, requestID: GitRequestID
  ) async throws -> Bool {
    try validate(repositoryID)
    return try await markerExists(marker)
  }

  private func validate(_ identity: GitRepositoryID) throws {
    guard identity == repositoryID else { throw GitRemoteTransportError.invalidRepository }
  }
}
