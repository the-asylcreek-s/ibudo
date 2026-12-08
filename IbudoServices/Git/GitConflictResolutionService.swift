import Foundation
import IbudoCore

public struct GitConflictResolutionService: Sendable {
  public typealias ContextMatches = @Sendable () async -> Bool
  public let repositoryID: GitRepositoryID
  private let runner: any GitCommandRunning
  private let access: any GitConflictFileAccess
  private let queue: GitOperationQueue

  public init(repositoryID: GitRepositoryID, commandRunner: any GitCommandRunning,
    files: any GitRepositoryFiles, operationQueue: GitOperationQueue) {
    self.repositoryID = repositoryID
    self.runner = commandRunner
    self.queue = operationQueue
    self.access = (files as? any GitConflictFileAccess)
      ?? GitLocalConflictFileAccess(runner: commandRunner)
  }

  public func load(path: String) async throws -> GitConflictFileSnapshot {
    try validate(path)
    let capture = try await access.capture(repositoryID: repositoryID, path: path)
    return try await snapshot(path: path, capture: capture)
  }

  public func accept(_ snapshot: GitConflictFileSnapshot, regionID: Int,
    action: GitConflictResolutionAction, contextMatches: @escaping ContextMatches) async throws -> GitConflictFileSnapshot {
    let data = try snapshot.document.replacing(regionID: regionID, with: action)
    return try await restore(expectedSnapshot: snapshot, data: data, contextMatches: contextMatches)
  }

  public func restore(expectedSnapshot: GitConflictFileSnapshot, data: Data,
    contextMatches: @escaping ContextMatches) async throws -> GitConflictFileSnapshot {
    try validate(expectedSnapshot.path)
    guard expectedSnapshot.repositoryID == repositoryID else { throw GitConflictServiceError.contextChanged }
    _ = try parse(data, width: expectedSnapshot.markerWidth)
    return try await queued(family: .resolve, contextMatches: contextMatches) {
      let capture = try await access.replace(repositoryID: repositoryID, path: expectedSnapshot.path,
        expected: expectedSnapshot.capture, data: data, contextMatches: contextMatches)
      guard capture.data == data, capture.indexState == expectedSnapshot.indexState,
        capture.operationIdentity == expectedSnapshot.operationIdentity,
        capture.markerWidth == expectedSnapshot.markerWidth else { throw GitConflictServiceError.outcomeUncertain }
      // Never manufacture authorship from matching bytes after a lost acknowledgement.
      do { return try await snapshot(path: expectedSnapshot.path, capture: capture) }
      catch { throw GitConflictServiceError.outcomeUncertain }
    }
  }

  public func stage(_ snapshot: GitConflictFileSnapshot,
    contextMatches: @escaping ContextMatches) async throws {
    try validate(snapshot.path)
    guard snapshot.repositoryID == repositoryID else { throw GitConflictServiceError.contextChanged }
    guard try parse(snapshot.document.data, width: snapshot.markerWidth).regions.isEmpty else {
      throw GitConflictServiceError.unsupported("Resolve every conflict marker before staging this file.")
    }
    let _: Bool = try await queued(family: .stage, contextMatches: contextMatches) {
      try await access.stage(repositoryID: repositoryID, path: snapshot.path, expected: snapshot.capture, contextMatches: contextMatches)
      return true
    }
  }

  // Called inside the mutation queue, immediately before Stage All writes the index.
  func validateStageAll() async throws {
    let paths = try await unmergedPaths()
    // Repository-wide git reads are the same for every file in a pass, so each pass reads them once
    // (and not at all when nothing is unmerged, e.g. Stage All in a repository without commits).
    let shared = paths.isEmpty ? nil : try await access.repositoryState(repositoryID: repositoryID)
    var captures: [(String, GitConflictFileCapture)] = []
    for path in paths {
      try validate(path)
      let capture = try await access.capture(repositoryID: repositoryID, path: path, sharing: shared)
      guard try parse(capture.data, width: capture.markerWidth).regions.isEmpty else {
        throw GitConflictServiceError.unsupported("Resolve every conflict marker before staging all files.")
      }
      captures.append((path, capture))
    }
    guard try await unmergedPaths() == paths else { throw GitConflictServiceError.staleSnapshot }
    let fresh = captures.isEmpty ? nil : try await access.repositoryState(repositoryID: repositoryID)
    for (path, capture) in captures {
      guard try await access.capture(repositoryID: repositoryID, path: path, sharing: fresh) == capture else {
        throw GitConflictServiceError.staleSnapshot
      }
    }
    // The captures above reused `fresh`, so read it again to catch HEAD or git-dir moves during them.
    if !captures.isEmpty, try await access.repositoryState(repositoryID: repositoryID) != fresh {
      throw GitConflictServiceError.staleSnapshot
    }
  }

  private func unmergedPaths() async throws -> [String] {
    let result = await runner.run(GitCommandRequest(repoRoot: repositoryID.root, repositoryID: repositoryID,
      arguments: ["diff", "--name-only", "--diff-filter=U", "-z"], standardInput: .closed,
      timeout: 15, requestID: GitRequestID(UUID().uuidString)))
    guard result.succeeded, !result.stdoutTruncated else {
      throw GitConflictServiceError.unavailable("Git could not validate conflicts before staging all files.")
    }
    return try result.stdout.split(separator: 0).map { bytes in
      guard let path = String(data: Data(bytes), encoding: .utf8) else {
        throw GitConflictServiceError.unsupported("The conflict path is not valid UTF-8.")
      }
      return path
    }
  }

  private func snapshot(path: String, capture: GitConflictFileCapture) async throws -> GitConflictFileSnapshot {
    let document = try parse(capture.data, width: capture.markerWidth)
    let diff = try await diff(path: path, document: document)
    guard try await access.capture(repositoryID: repositoryID, path: path) == capture else {
      throw GitConflictServiceError.staleSnapshot
    }
    return GitConflictFileSnapshot(repositoryID: repositoryID, path: path, document: document,
      markerWidth: capture.markerWidth, indexState: capture.indexState,
      operationIdentity: capture.operationIdentity, fileIdentity: capture.fileIdentity,
      currentLabel: document.regions.first?.currentLabel ?? "Current",
      incomingLabel: document.regions.first?.incomingLabel ?? "Incoming", diff: diff)
  }

  private func diff(path: String, document: GitConflictDocument) async throws -> DiffFile {
    let result = await runner.run(GitCommandRequest(repoRoot: repositoryID.root, repositoryID: repositoryID,
      arguments: ["diff", "--ours", "--no-ext-diff", "--no-textconv", "--no-color", "--full-index",
        "--unified=100000000", "--src-prefix=a/", "--dst-prefix=b/", "--", ":(literal)" + path],
      standardInput: .closed, timeout: 15, requestID: GitRequestID(UUID().uuidString), stdoutLimit: 32 * 1024 * 1024))
    guard result.succeeded, !result.stdoutTruncated else {
      throw GitConflictServiceError.unavailable("Git could not load the complete conflict diff.")
    }
    let parsed = GitUnifiedPatchParser().parse(result.stdout, lane: .unstaged, generation: 0,
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0))
    if let file = parsed.files.first(where: { $0.displayPath == path }), file.fallback == nil, !file.isBinary,
      let hunks = file.hunks, !hunks.isEmpty { return file }
    if parsed.files.contains(where: { $0.isBinary }) {
      throw GitConflictServiceError.unsupported("Binary conflicts must be resolved with Git or an external editor.")
    }
    var lines = String(decoding: document.data, as: UTF8.self).components(separatedBy: "\n")
    if lines.last == "" { lines.removeLast() }
    let diffLines = lines.enumerated().map { index, line in
      DiffLine(lineID: "conflict:\(index)", kind: .context, oldLineNumber: index + 1,
        newLineNumber: index + 1, content: line.hasSuffix("\r") ? String(line.dropLast()) : line)
    }
    return DiffFile(fileID: "conflict:" + path, displayPath: path, oldDisplayPath: nil,
      status: .unmerged, stats: DiffStats(additions: 0, deletions: 0), language: nil, isBinary: false,
      isGenerated: false, sizeClass: .renderable, sizeReasons: [],
      hunks: [DiffHunk(hunkID: "conflict:context", header: "Working file",
        oldRange: DiffRange(start: 1, count: lines.count), newRange: DiffRange(start: 1, count: lines.count),
        lines: diffLines)], fallback: nil, lane: .unstaged)
  }

  private func parse(_ data: Data, width: Int) throws -> GitConflictDocument {
    guard data.reduce(0, { $0 + ($1 == 10 ? 1 : 0) }) <= 20_000 else {
      throw GitConflictServiceError.unsupported("This file exceeds the 20,000-line conflict editor limit. Resolve it in an editor.")
    }
    do { return try GitConflictDocument.parse(data, byteLimit: GitConflictFileCapture.byteLimit, expectedMarkerWidth: width) }
    catch GitConflictDocumentError.malformedMarkers(let line) {
      throw GitConflictServiceError.unsupported("Conflict markers are malformed near line \(line). Repair them in an editor and refresh.")
    } catch {
      throw GitConflictServiceError.unsupported("Only UTF-8 text conflicts up to 4 MiB with valid conflict markers are supported.")
    }
  }

  private func validate(_ path: String) throws {
    guard RepositoryRelativePath(rawValue: path) != nil,
      runner.boundRepositoryID == nil || runner.boundRepositoryID == repositoryID else {
      throw GitConflictServiceError.contextChanged
    }
    guard repositoryID.endpoint == .local || access is GitRemoteRepositoryFiles else {
      throw GitConflictServiceError.unavailable("Remote conflict resolution is unavailable for this connection.")
    }
  }

  private func queued<Value: Sendable>(family: GitOperationFamily,
    contextMatches: @escaping ContextMatches, body: @escaping @Sendable () async throws -> Value) async throws -> Value {
    let result = GitConflictOperationResult<Value>()
    _ = try await queue.enqueue(GitOperationRequest(operationID: GitOperationID(UUID().uuidString),
      family: family, repoRoot: repositoryID.root, repositoryID: repositoryID)) { _ in
      do {
        guard await contextMatches() else { throw GitConflictServiceError.contextChanged }
        try Task.checkCancellation()
        await result.set(.success(try await body()))
        return GitOperationCompletion(refreshDomains: [.status], commandStartedDisposition: .succeeded)
      } catch {
        await result.set(.failure(error))
        return GitOperationCompletion(refreshDomains: [.status],
          outcomeUncertain: (error as? GitConflictServiceError) == .outcomeUncertain)
      }
    }
    return try await result.get()
  }
}

private actor GitConflictOperationResult<Value: Sendable> {
  var result: Result<Value, any Error>?
  func set(_ value: Result<Value, any Error>) { result = value }
  func get() throws -> Value {
    guard let result else { throw GitConflictServiceError.outcomeUncertain }
    return try result.get()
  }
}
