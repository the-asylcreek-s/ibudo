import Foundation
import IbudoCore

/// Binds Files reads to the installation reached through the configured socket.
/// Epochs are refreshed between operations, never in the middle of a download.
public actor ServerFilesService {
  public static let maximumReadBytes = 1 << 20
  private static let legacyReadBytes = 64 << 10
  public let client: ServerServiceClient
  private var serverID: String?
  private var readLimit: (identity: ServerIdentity, bytes: Int)?

  public init(client: ServerServiceClient) { self.client = client }

  /// `reusingVerified` skips `server.info` while no failed call has cast doubt on the server run,
  /// for loops that would otherwise handshake every round.
  public func identity(reusingVerified: Bool = false) async throws -> ServerIdentity {
    let handshake =
      reusingVerified
      ? try await client.verifiedHandshake(expectedServerID: serverID)
      : try await client.handshake(expectedServerID: serverID)
    if let serverID, handshake.cursor.identity.serverID != serverID {
      throw ServerServiceError.staleIdentity
    }
    serverID = handshake.cursor.identity.serverID
    return handshake.cursor.identity
  }

  public struct Metadata: Decodable, Sendable {
    public let kind: String
    public let size: Int
  }
  public struct Chunk: Decodable, Sendable {
    public let kind: String
    public let size: Int
    public let offset: Int
    public let data: Data
    public let revision: String
    public let hasMore: Bool
  }
  public struct Resolved: Decodable, Sendable {
    public let path: String
    public let kind: String
  }
  struct ResolveRequest: Encodable, Sendable {
    let path: String
  }
  struct PathRequest: Encodable, Sendable {
    let root: String
    let path: String
  }
  struct ReadRequest: Encodable, Sendable {
    let root: String
    let path: String
    let offset: Int
    let max_bytes: Int
    let encoding = "base64"
    let expected_revision: String?
  }
  public func stat(
    root: String, path: String, identity: ServerIdentity, timeout: TimeInterval = 5
  ) async throws -> Metadata {
    try await client.execute(
      method: "files.stat", payload: PathRequest(root: root, path: path),
      identity: identity, timeout: timeout, returning: Metadata.self
    ).value
  }
  /// Follows every symlink of `path` on the owner, wherever it leads.
  public func resolve(
    path: String, identity: ServerIdentity, timeout: TimeInterval = 5
  ) async throws -> Resolved {
    try await client.execute(
      method: "files.resolve", payload: ResolveRequest(path: path),
      identity: identity, timeout: timeout, returning: Resolved.self
    ).value
  }
  public func transferChunkSize(identity: ServerIdentity) async throws -> Int {
    if let readLimit, readLimit.identity == identity { return readLimit.bytes }
    let bytes = try await client.supportsLargeFileChunks(for: identity)
      ? Self.maximumReadBytes : Self.legacyReadBytes
    readLimit = (identity, bytes)
    return bytes
  }

  public func read(
    root: String, path: String, offset: Int, revision: String? = nil,
    identity: ServerIdentity, limit: Int = 65_536
  ) async throws -> Chunk {
    guard limit <= Self.maximumReadBytes else { throw ServerServiceError.tooLarge }
    let readBytes = limit > Self.legacyReadBytes
      ? min(limit, try await transferChunkSize(identity: identity)) : limit
    let chunk = try await client.execute(
      method: "files.read",
      payload: ReadRequest(
        root: root, path: path, offset: offset,
        max_bytes: readBytes, expected_revision: revision), identity: identity, returning: Chunk.self
    ).value
    guard chunk.kind == "file", chunk.offset == offset, chunk.size >= offset,
      chunk.data.count <= readBytes, chunk.data.count <= chunk.size - offset,
      chunk.hasMore == (offset + chunk.data.count < chunk.size),
      !chunk.data.isEmpty || !chunk.hasMore,
      revision == nil || chunk.revision == revision
    else { throw ServerServiceError.invalidResponse }
    return chunk
  }

  public func list(
    _ request: LocalFileTreeListRequest, owner expectedOwner: ServerIdentity? = nil
  ) async -> LocalFileTreeListResult {
    let identity = try? FileTreeRequestIdentity(
      workspaceID: request.workspaceID,
      workspaceTabID: request.workspaceTabID, panelMode: request.panelMode,
      rootPath: request.rootPath, directoryPath: request.directoryPath,
      sourcePaneContentID: request.sourcePaneContentID,
      contextGeneration: request.contextGeneration, requestID: request.requestID)
    var listing = FileTreePolicy.cappedListing([])
    var loaded = false
    var state: FileTreeDirectoryState = .unavailable(.invalidPath)
    do {
      guard let identity else { throw ServerServiceError.invalidResponse }
      let owner: ServerIdentity
      if let expectedOwner { owner = expectedOwner } else { owner = try await self.identity() }
      listing = try await list(
        root: identity.rootPath, path: identity.directoryPath, filters: request.filters, owner: owner)
      state = .loaded(listing, identity)
      loaded = true
    } catch ServerServiceError.remote(let code, _) {
      let reason: FileTreeUnavailableReason
      switch code {
      case "not_found": reason = .missing
      case "permission_denied": reason = .unreadable
      case "not_directory": reason = .notDirectory
      case "invalid_path": reason = .outsideRoot
      default: reason = .remoteUnavailable
      }
      state = .unavailable(reason)
    } catch {
      state = identity.map { .failed(.failedListing, $0) } ?? .unavailable(.invalidPath)
    }
    return LocalFileTreeListResult(
      identity: identity, state: state,
      diagnostics: LocalFileTreeDiagnostics(
        request: request, returnedRowCount: listing.entries.count,
        totalEntryCount: listing.totalEntryCount, rowLimit: listing.rowLimit,
        isLimited: listing.isLimited,
        resultState: loaded ? .loaded : .failed, executedOnMainThread: false))
  }

  public func list(
    root rawRoot: String, path rawPath: String, filters: FileTreeFilters, owner: ServerIdentity,
    isCurrent: @escaping @Sendable () async -> Bool = { true }
  ) async throws -> FileTreeDirectoryListing {
    struct Payload: Encodable, Sendable {
      let root: String
      let path: String
      let showHidden: Bool
      let showNoise: Bool
    }
    struct Entry: Decodable, Sendable {
      let name: String
      let kind: String
      let size: Int
      let modified: Double?
    }
    struct Listing: Decodable, Sendable {
      let entries: [Entry]
      let limited: Bool
      let token: String
      let pages: Int
    }
    let root = try FileTreePolicy.validateLocalAbsolutePath(rawRoot)
    let path = try FileTreePolicy.validateLocalAbsolutePath(rawPath)
    guard try FileTreePolicy.isLexicallyContained(path: path, root: root)
    else { throw FileTreePathValidationError.outsideRoot }
    guard await isCurrent() else { throw ServerServiceError.staleIdentity }
    let reply = try await client.execute(
      method: "files.list",
      payload: Payload(
        root: root, path: path,
        showHidden: filters.showHiddenDotfiles, showNoise: filters.showStaticNoise
      ),
      identity: owner, returning: Listing.self
    ).value
    guard reply.pages >= 0, reply.pages <= 124 else { throw ServerServiceError.invalidResponse }
    let pages: [[Entry]] = try await fetchPages(
      token: reply.token, pages: reply.pages, root: root, owner: owner
    ) { guard await isCurrent() else { throw ServerServiceError.staleIdentity } }
    guard await isCurrent() else { throw ServerServiceError.staleIdentity }
    let entries = try (reply.entries + pages.joined()).map { entry in
      try FileTreeEntry(
        rootPath: root,
        absolutePath: (path as NSString).appendingPathComponent(entry.name),
        kind: Self.entryKind(entry.kind, path: entry.name),
        byteSize: entry.kind == "file" ? entry.size : nil,
        modificationDate: entry.modified.map { Date(timeIntervalSince1970: $0) })
    }
    var listing = FileTreePolicy.prepareListing(entries: entries, filters: filters)
    listing.isLimited = listing.isLimited || reply.limited
    if reply.limited {
      listing.totalEntryCount = max(listing.totalEntryCount, listing.rowLimit + 1)
    }
    return listing
  }

  static func entryKind(_ kind: String, path: String) -> FileTreeEntryKind {
    if kind == "directory" {
      return ["app", "bundle", "framework", "playground", "xcworkspace", "xcodeproj"].contains(
        (path as NSString).pathExtension.lowercased()) ? .package : .directory
    }
    return FileTreeEntryKind(rawValue: kind) ?? .unknown
  }
}
