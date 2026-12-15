import CryptoKit
import Foundation
import IbudoCore

public final class GitWorkingTreeDiffService: @unchecked Sendable {
  public static let defaultRenderPolicy = DiffRenderPolicy(
    boundedFallbackBytes: 262_144
  )

  /// Untracked files counted per sidebar pass. Each costs a stat (a round trip over SSH) on every
  /// status refresh and the pass restarts on each one, so thousands of build outputs would never
  /// settle; rows past the limit show no counts.
  static let sidebarUntrackedStatisticsLimit = 128

  private let commandRunner: any GitCommandRunning
  private let parser: GitUnifiedPatchParser
  private let untrackedLoader: GitUntrackedDiffLoader
  private let timeout: TimeInterval
  private let renderPolicy: DiffRenderPolicy

  public init(
    commandRunner: any GitCommandRunning = GitProcessCommandRunner(),
    parser: GitUnifiedPatchParser = GitUnifiedPatchParser(),
    untrackedLoader: GitUntrackedDiffLoader = GitUntrackedDiffLoader(),
    timeout: TimeInterval = 10,
    renderPolicy: DiffRenderPolicy = GitWorkingTreeDiffService.defaultRenderPolicy
  ) {
    self.commandRunner = commandRunner
    self.parser = parser
    self.untrackedLoader = untrackedLoader
    self.timeout = timeout
    self.renderPolicy = renderPolicy
  }

  private func validate(_ repositoryID: GitRepositoryID) throws {
    guard commandRunner.boundRepositoryID == nil
      ? repositoryID.endpoint == .local
      : commandRunner.boundRepositoryID == repositoryID
    else { throw GitWorkingTreeDiffError.commandFailed }
  }

  public func acquire(_ request: GitWorkingTreeDiffRequest) async throws -> GitWorkingTreeDiffSnapshot {
    try validate(request.repositoryID)
    guard !Task.isCancelled else { throw GitWorkingTreeDiffError.cancelled }
    // Skip lanes the status says are empty, so a clean index costs no extra git processes.
    let lanes = Set(request.workingTree.changedFiles.flatMap(\.uncommittedLanes))
    var files: [DiffFile] = []
    if lanes.contains(.staged) {
      let stagedBase = try await resolveStagedBase(request)
      files += try await acquireLane(.staged, stagedBase: stagedBase, request: request)
    }
    if lanes.contains(.unstaged) {
      files += try await acquireLane(.unstaged, stagedBase: nil, request: request)
      files += try await loadUntrackedFiles(request)
    }
    files = addStatusFallbacks(to: files, request: request).map(stableFileIdentity)
    guard !Task.isCancelled else { throw GitWorkingTreeDiffError.cancelled }

    let statusFiles = files
    let railAndActions = try buildFileRail(
      request: request, files: statusFiles
    )
    let summary = DiffDocumentSummary(
      filesChanged: railAndActions.rail.rows.count,
      additions: statusFiles.reduce(0) { $0 + $1.stats.additions },
      deletions: statusFiles.reduce(0) { $0 + $1.stats.deletions }
    )
    let document = DiffDocument(
      documentID: request.documentID,
      sourceKey: CapturedDiffSource.uncommittedDocumentSourceKey,
      generation: request.generation,
      files: files,
      summary: summary,
      renderPolicy: renderPolicy,
      capabilities: DiffRendererCapabilities(
        navigation: true,
        copy: true,
        fileAction: true,
        discardHunk: false,
        commentChip: true
      ),
      fileRail: railAndActions.rail
    )
    return GitWorkingTreeDiffSnapshot(
      repoRoot: request.repoRoot, repositoryID: request.repositoryID,
      requestID: request.requestID,
      statusIdentity: request.statusIdentity,
      classification: .complete,
      document: document,
      fileActionsByID: railAndActions.actions
    )
  }

  public func acquireMetadata(_ request: GitWorkingTreeDiffRequest) async throws
    -> GitWorkingTreeDiffSnapshot
  {
    try validate(request.repositoryID)
    let statsByLane = try await acquireMetadataStats(request)
    return try projectMetadata(request, statsByLane: statsByLane)
  }

  /// Projects an accepted status without reading Git; counts and file contents can arrive separately.
  /// Each path gets one unloaded file per uncommitted lane, staged first.
  public func projectMetadata(
    _ request: GitWorkingTreeDiffRequest, statsByLane: [DiffLaneIdentity: [String: DiffStats]] = [:]
  ) throws -> GitWorkingTreeDiffSnapshot {
    let files = request.workingTree.changedFiles.flatMap { status in
      metadataFiles(status: status, statsByLane: statsByLane)
    }
    let railAndActions = try buildFileRail(request: request, files: files)
    let summary = DiffDocumentSummary(
      filesChanged: railAndActions.rail.rows.count,
      additions: files.reduce(0) { $0 + $1.stats.additions },
      deletions: files.reduce(0) { $0 + $1.stats.deletions }
    )
    let document = DiffDocument(
      documentID: request.documentID,
      sourceKey: CapturedDiffSource.uncommittedDocumentSourceKey,
      generation: request.generation,
      files: files,
      summary: summary,
      renderPolicy: renderPolicy,
      capabilities: DiffRendererCapabilities(
        navigation: true,
        copy: true,
        fileAction: true,
        discardHunk: false,
        commentChip: true
      ),
      fileRail: railAndActions.rail
    )
    return GitWorkingTreeDiffSnapshot(
      repoRoot: request.repoRoot, repositoryID: request.repositoryID,
      requestID: request.requestID,
      statusIdentity: request.statusIdentity,
      classification: .complete,
      document: document,
      fileActionsByID: railAndActions.actions
    )
  }

  // Sidebar acquisition uses the Changes pane's lanes, with bounded native previews.
  /// Per-path counts summed over the staged and unstaged lanes.
  public func acquireSidebarStatistics(_ request: GitWorkingTreeDiffRequest) async throws
    -> [String: DiffStats]
  {
    try validate(request.repositoryID)
    let lanes = Self.trackedLanes(request)
    let untrackedPaths = request.workingTree.changedFiles
      .filter { $0.isInUncommittedScope && Self.isUntracked($0) }.map(\.path)
      .prefix(Self.sidebarUntrackedStatisticsLimit).map { $0 }
    let loader = untrackedLoader
    async let stagedStats: [String: DiffStats] =
      lanes.contains(.staged) ? sidebarLaneStatistics(.staged, request: request) : [:]
    async let unstagedStats: [String: DiffStats] =
      lanes.contains(.unstaged) ? sidebarLaneStatistics(.unstaged, request: request) : [:]
    async let untrackedStats: [DiffStats?] = {
      do {
        return try await boundedOrderedMap(untrackedPaths, limit: 4) { path in
          try await loader.statistics(
            repositoryID: request.repositoryID, path: path, byteLimit: 2 * 1_024 * 1_024)
        }
      } catch is CancellationError {
        throw GitWorkingTreeDiffError.cancelled
      }
    }()
    var stats = try await stagedStats
    stats.merge(try await unstagedStats, uniquingKeysWith: Self.sum)
    for (path, untracked) in zip(untrackedPaths, try await untrackedStats) {
      guard let untracked else { continue }
      stats[path] = stats[path].map { Self.sum($0, untracked) } ?? untracked
    }
    return stats
  }

  private func sidebarLaneStatistics(
    _ lane: DiffLaneIdentity, request: GitWorkingTreeDiffRequest
  ) async throws -> [String: DiffStats] {
    let base = lane == .staged ? try await resolveStagedBase(request) : nil
    let args = statisticsArguments(for: lane, stagedBase: base)
    let result = try await runSidebarRead(args, request: request, limit: 2 * 1_024 * 1_024)
    guard !result.stdoutTruncated else { throw GitWorkingTreeDiffError.commandFailed }
    return parseNumstat(result.stdout)
  }

  static func isUntracked(_ status: GitChangedFile) -> Bool {
    status.status == .untracked || status.unstagedState == .untracked
  }

  /// Lanes `git diff` must read. Untracked files are read from disk, but an untracked path can
  /// still carry a staged change, such as a deletion staged with `git rm --cached`.
  static func trackedLanes(_ request: GitWorkingTreeDiffRequest) -> [DiffLaneIdentity] {
    let files = request.workingTree.changedFiles
    return [DiffLaneIdentity.staged, .unstaged].filter { lane in
      files.contains { $0.uncommittedLanes.contains(lane) && (lane == .staged || !isUntracked($0)) }
    }
  }

  static func sum(_ lhs: DiffStats, _ rhs: DiffStats) -> DiffStats {
    DiffStats(additions: lhs.additions + rhs.additions, deletions: lhs.deletions + rhs.deletions)
  }

  public func acquireSidebarFile(
    _ request: GitWorkingTreeDiffRequest, path: RepositoryRelativePath, lane: DiffLaneIdentity,
    contextLines: Int = 3
  ) async throws -> DiffFile {
    try validate(request.repositoryID)
    guard let status = request.workingTree.changedFiles.first(where: {
      $0.path == path.rawValue && $0.uncommittedLanes.contains(lane)
    })
    else { throw GitWorkingTreeDiffError.invalidFileRail }
    let loaded: DiffFile
    if lane == .unstaged, Self.isUntracked(status) {
      loaded = try await untrackedLoader.load(
        repositoryID: request.repositoryID, path: status.path,
        generation: request.generation, fileIndex: 0, byteLimit: 2 * 1_024 * 1_024, lineLimit: 10_000)
    } else {
      let base = lane == .staged ? try await resolveStagedBase(request) : nil
      let paths = [status.oldPath, status.path].compactMap { $0 }.map { ":(literal)" + $0 }
      let args = arguments(for: lane, stagedBase: base, paths: paths, contextLines: contextLines)
      let result = try await runSidebarRead(args, request: request, limit: 2 * 1_024 * 1_024)
      if result.stdoutTruncated || sidebarPatchExceedsLineLimit(result.stdout) {
        loaded = fallbackFile(status: status, lane: lane, generation: request.generation,
          index: 0, reason: "sidebar_preview_limit")
      } else {
        let parsed = parser.parse(result.stdout, lane: lane,
          generation: request.generation, renderPolicy: renderPolicy)
        loaded = parsed.files.first(where: { $0.displayPath == status.path || $0.oldDisplayPath == status.path })
          ?? fallbackFile(status: status, lane: lane, generation: request.generation,
            index: 0, reason: result.stdout.isEmpty ? "no_changes" : "unavailable")
      }
    }
    let stable = stableFileIdentity(loaded)
    return DiffFile(fileID: "sidebar:\(lane.rawValue):" + path.rawValue, displayPath: loaded.displayPath,
      oldDisplayPath: loaded.oldDisplayPath, status: loaded.status, stats: loaded.stats,
      language: loaded.language, isBinary: loaded.isBinary, isGenerated: loaded.isGenerated,
      sizeClass: loaded.sizeClass, sizeReasons: loaded.sizeReasons,
      hunks: stable.hunks, fallback: loaded.fallback, lane: lane)
  }

  // Count hunk rows before allocating parsed lines and stable identities.
  private func sidebarPatchExceedsLineLimit(_ patch: Data) -> Bool {
    var atLineStart = true
    var inHunk = false
    var count = 0
    for byte in patch {
      if atLineStart {
        if byte == 64 { inHunk = true } // @@ hunk header
        if byte == 100 { inHunk = false } // diff --git file header
        if inHunk, byte == 32 || byte == 43 || byte == 45 {
          count += 1
          if count > 10_000 { return true }
        }
      }
      atLineStart = byte == 10
    }
    return false
  }

  private func runSidebarRead(
    _ arguments: [String], request: GitWorkingTreeDiffRequest, limit: Int
  ) async throws -> GitCommandResult {
    let result = await commandRunner.run(GitCommandRequest(
      repoRoot: request.repoRoot, repositoryID: request.repositoryID, arguments: arguments,
      timeout: timeout, requestID: request.requestID, stdoutLimit: limit, stderrLimit: 4_096))
    if Task.isCancelled || result.cancelled { throw CancellationError() }
    if result.timedOut { throw GitWorkingTreeDiffError.timeout }
    guard result.succeeded else { throw GitWorkingTreeDiffError.commandFailed }
    return result
  }

  /// Every uncommitted lane of one path, staged first.
  public func acquireFiles(
    _ request: GitWorkingTreeDiffRequest,
    path: RepositoryRelativePath
  ) async throws -> [DiffFile] {
    guard let status = uncommittedStatus(request, path: path) else {
      throw GitWorkingTreeDiffError.invalidFileRail
    }
    var files: [DiffFile] = []
    for lane in status.uncommittedLanes {
      files.append(try await acquireFile(request, path: path, lane: lane))
    }
    return files
  }

  public func acquireFile(
    _ request: GitWorkingTreeDiffRequest,
    path: RepositoryRelativePath,
    lane: DiffLaneIdentity
  ) async throws -> DiffFile {
    try validate(request.repositoryID)
    if request.contextLines > 3 {
      return stableFileIdentity(try await acquireSidebarFile(
        request, path: path, lane: lane, contextLines: request.contextLines))
    }
    guard let status = uncommittedStatus(request, path: path), status.uncommittedLanes.contains(lane)
    else {
      throw GitWorkingTreeDiffError.invalidFileRail
    }

    if lane == .unstaged, Self.isUntracked(status) {
      return stableFileIdentity(try await untrackedLoader.load(
        repositoryID: request.repositoryID,
        path: status.path,
        generation: request.generation,
        fileIndex: request.workingTree.changedFiles.firstIndex(of: status) ?? 0
      ))
    }

    let stagedBase = lane == .staged ? try await resolveStagedBase(request) : nil
    let paths = [status.oldPath, status.path].compactMap { $0 }.map { ":(literal)" + $0 }
    let files = try await acquireLane(
      lane,
      stagedBase: stagedBase,
      request: request,
      paths: Array(Set(paths)).sorted()
    )
    if let file = files.first(where: {
      $0.lane == lane && ($0.displayPath == status.path || $0.oldDisplayPath == status.path
        || $0.displayPath == status.oldPath || $0.oldDisplayPath == status.oldPath)
    }) {
      return stableFileIdentity(file)
    }
    return stableFileIdentity(fallbackFile(
      status: status,
      lane: lane,
      generation: request.generation,
      index: request.workingTree.changedFiles.firstIndex(of: status) ?? 0,
      reason: status.status == .conflicted || status.conflict != nil ? "conflict" : "parse_failed"
    ))
  }

  private func uncommittedStatus(
    _ request: GitWorkingTreeDiffRequest, path: RepositoryRelativePath
  ) -> GitChangedFile? {
    request.workingTree.changedFiles.first { changedFile in
      changedFile.isInUncommittedScope
        && (changedFile.path == path.rawValue || changedFile.oldPath == path.rawValue)
    }
  }

  private func acquireLane(
    _ lane: DiffLaneIdentity,
    stagedBase: String?,
    request: GitWorkingTreeDiffRequest,
    paths: [String] = []
  ) async throws -> [DiffFile] {
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: request.repoRoot, repositoryID: request.repositoryID,
        arguments: arguments(for: lane, stagedBase: stagedBase, paths: paths),
        timeout: timeout,
        requestID: request.requestID,
        stdoutLimit: .max,
        stderrLimit: 65_536
      ))
    if Task.isCancelled || result.cancelled { throw GitWorkingTreeDiffError.cancelled }
    if result.timedOut { throw GitWorkingTreeDiffError.timeout }
    guard result.succeeded else { throw GitWorkingTreeDiffError.commandFailed }

    let parsed = parser.parse(
      result.stdout,
      lane: lane,
      generation: request.generation,
      isTruncated: result.stdoutTruncated,
      renderPolicy: renderPolicy
    )
    if parsed.classification == .truncated {
      return fallbackFiles(for: lane, request: request, reason: "truncated")
    }
    return parsed.files
  }

  private func arguments(
    for lane: DiffLaneIdentity,
    stagedBase: String?,
    paths: [String] = [],
    contextLines: Int = 3
  ) -> [String] {
    var arguments = [
      "diff",
      "--no-ext-diff",
      "--no-textconv",
      "--no-color",
      "--full-index",
      "--find-renames",
      "--unified=\(min(10_000, max(3, contextLines)))",
      "--src-prefix=a/",
      "--dst-prefix=b/",
    ]
    if lane == .staged {
      arguments.append("--cached")
      if let stagedBase { arguments.append(stagedBase) }
    }
    arguments.append("--")
    arguments.append(contentsOf: paths)
    return arguments
  }

  private func metadataFiles(
    status: GitChangedFile,
    statsByLane: [DiffLaneIdentity: [String: DiffStats]]
  ) -> [DiffFile] {
    guard RepositoryRelativePath(rawValue: status.path) != nil else { return [] }
    return status.uncommittedLanes.map { lane in
      DiffFile(
        fileID: stableFileID(lane: lane, path: status.path),
        displayPath: status.path,
        oldDisplayPath: status.oldPath,
        status: diffStatus(status.status),
        stats: statsByLane[lane]?[status.path] ?? DiffStats(additions: 0, deletions: 0),
        language: nil,
        isBinary: false,
        isGenerated: false,
        sizeClass: .renderable,
        sizeReasons: [],
        hunks: nil,
        fallback: nil,
        lane: lane,
        loadState: .unloaded
      )
    }
  }

  private func stableFileID(lane: DiffLaneIdentity, path: String) -> String {
    "\(lane.rawValue):\(identityDigest([path]))"
  }

  private func stableFileIdentity(_ file: DiffFile) -> DiffFile {
    guard let lane = file.lane else { return file }
    let fileID = stableFileID(lane: lane, path: file.displayPath)
    let hunks = file.hunks?.map { hunk in
      var digest = IdentityDigest()
      digest.add(file.oldDisplayPath ?? "")
      digest.add(hunk.header)
      for line in hunk.lines {
        digest.add(line.kind.rawValue)
        digest.add(line.oldLineNumber)
        digest.add(line.newLineNumber)
        digest.add(line.content)
      }
      let hunkID = "\(fileID):hunk:\(digest.finalize())"
      return DiffHunk(
        hunkID: hunkID, header: hunk.header, oldRange: hunk.oldRange, newRange: hunk.newRange,
        lines: hunk.lines.enumerated().map { index, line in
          DiffLine(
            lineID: "\(hunkID):line:\(index)", kind: line.kind,
            oldLineNumber: line.oldLineNumber, newLineNumber: line.newLineNumber,
            content: line.content)
        })
    }
    return DiffFile(
      fileID: fileID, displayPath: file.displayPath, oldDisplayPath: file.oldDisplayPath,
      status: file.status, stats: file.stats, language: file.language,
      isBinary: file.isBinary, isGenerated: file.isGenerated, sizeClass: file.sizeClass,
      sizeReasons: file.sizeReasons, hunks: hunks, fallback: file.fallback,
      lane: file.lane, loadState: file.loadState)
  }

  private func identityDigest(_ fields: [String]) -> String {
    var digest = IdentityDigest()
    for field in fields { digest.add(field) }
    return digest.finalize()
  }

  /// Hashes `<utf8 length>:<utf8 bytes>` per field without per-field temporaries.
  private struct IdentityDigest {
    private var sha = SHA256()

    mutating func add(_ field: String) {
      addDecimal(field.utf8.count)
      addColon()
      var field = field
      field.withUTF8 { sha.update(bufferPointer: UnsafeRawBufferPointer($0)) }
    }

    /// An absent number hashes as the empty string, matching `String(number)` fields.
    mutating func add(_ number: Int?) {
      guard let number else { return add("") }
      addDecimal(Self.decimalLength(number))
      addColon()
      addDecimal(number)
    }

    private mutating func addColon() {
      withUnsafeBytes(of: UInt8(ascii: ":")) { sha.update(bufferPointer: $0) }
    }

    private mutating func addDecimal(_ value: Int) {
      withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 24) { buffer in
        var end = buffer.count
        var magnitude = value.magnitude
        repeat {
          end -= 1
          buffer[end] = UInt8(ascii: "0") + UInt8(magnitude % 10)
          magnitude /= 10
        } while magnitude > 0
        if value < 0 {
          end -= 1
          buffer[end] = UInt8(ascii: "-")
        }
        sha.update(
          bufferPointer: UnsafeRawBufferPointer(start: buffer.baseAddress! + end, count: buffer.count - end))
      }
    }

    private static func decimalLength(_ value: Int) -> Int {
      var magnitude = value.magnitude
      var length = value < 0 ? 2 : 1
      while magnitude >= 10 {
        magnitude /= 10
        length += 1
      }
      return length
    }

    mutating func finalize() -> String {
      sha.finalize().map { String(format: "%02x", $0) }.joined()
    }
  }

  private func acquireMetadataStats(
    _ request: GitWorkingTreeDiffRequest
  ) async throws -> [DiffLaneIdentity: [String: DiffStats]] {
    let includedStatuses = request.workingTree.changedFiles.filter(\.isInUncommittedScope)
    let lanes = Self.trackedLanes(request)
    let untrackedPaths = includedStatuses.filter(Self.isUntracked).map(\.path)
    let loader = untrackedLoader
    async let stagedStats: [String: DiffStats]? =
      lanes.contains(.staged) ? metadataLaneStatistics(.staged, request: request) : nil
    async let unstagedStats: [String: DiffStats]? =
      lanes.contains(.unstaged) ? metadataLaneStatistics(.unstaged, request: request) : nil
    // Counting an untracked file's lines reads it in full, so read several at once.
    async let untrackedStats: [DiffStats] = {
      do {
        return try await boundedOrderedMap(untrackedPaths, limit: 4) { path in
          try await loader.statistics(repositoryID: request.repositoryID, path: path)
        }
      } catch is CancellationError {
        throw GitWorkingTreeDiffError.cancelled
      }
    }()
    var statsByLane: [DiffLaneIdentity: [String: DiffStats]] = [:]
    if let staged = try await stagedStats { statsByLane[.staged] = staged }
    if let unstaged = try await unstagedStats { statsByLane[.unstaged] = unstaged }
    for (path, stats) in zip(untrackedPaths, try await untrackedStats) {
      statsByLane[.unstaged, default: [:]][path] = stats
    }
    return statsByLane
  }

  private func metadataLaneStatistics(
    _ lane: DiffLaneIdentity, request: GitWorkingTreeDiffRequest
  ) async throws -> [String: DiffStats] {
    let stagedBase = lane == .staged ? try await resolveStagedBase(request) : nil
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: request.repoRoot, repositoryID: request.repositoryID,
        arguments: statisticsArguments(for: lane, stagedBase: stagedBase),
        timeout: timeout,
        requestID: request.requestID,
        stdoutLimit: .max,
        stderrLimit: 65_536
      ))
    if Task.isCancelled || result.cancelled { throw GitWorkingTreeDiffError.cancelled }
    if result.timedOut { throw GitWorkingTreeDiffError.timeout }
    guard result.succeeded else { throw GitWorkingTreeDiffError.commandFailed }
    return parseNumstat(result.stdout)
  }

  private func statisticsArguments(
    for lane: DiffLaneIdentity,
    stagedBase: String?
  ) -> [String] {
    var arguments = [
      "diff",
      "--no-ext-diff",
      "--no-textconv",
      "--numstat",
      "-z",
      "--find-renames",
    ]
    if lane == .staged {
      arguments.append("--cached")
      if let stagedBase { arguments.append(stagedBase) }
    }
    arguments.append("--")
    return arguments
  }

  private func parseNumstat(_ data: Data) -> [String: DiffStats] {
    let records = data.split(separator: 0, omittingEmptySubsequences: false)
    var statsByPath: [String: DiffStats] = [:]
    var index = 0
    while index < records.count {
      guard let record = String(data: records[index], encoding: .utf8), !record.isEmpty else {
        index += 1
        continue
      }
      let fields = record.split(
        separator: "\t",
        maxSplits: 2,
        omittingEmptySubsequences: false)
      guard fields.count == 3,
        let additions = statistic(fields[0]),
        let deletions = statistic(fields[1])
      else {
        index += 1
        continue
      }

      let path: String?
      if fields[2].isEmpty {
        guard index + 2 < records.count else { break }
        path = String(data: records[index + 2], encoding: .utf8)
        index += 3
      } else {
        path = String(fields[2])
        index += 1
      }
      if let path {
        statsByPath[path] = DiffStats(additions: additions, deletions: deletions)
      }
    }
    return statsByPath
  }

  private func statistic(_ value: Substring) -> Int? {
    value == "-" ? 0 : Int(value)
  }

  private func resolveStagedBase(_ request: GitWorkingTreeDiffRequest) async throws -> String {
    let head = await commandRunner.run(
      GitCommandRequest(
        repoRoot: request.repoRoot, repositoryID: request.repositoryID,
        arguments: ["rev-parse", "--verify", "HEAD^{commit}"],
        timeout: timeout,
        requestID: request.requestID,
        stdoutLimit: 256,
        stderrLimit: 4_096
      ))
    if Task.isCancelled || head.cancelled { throw GitWorkingTreeDiffError.cancelled }
    if head.timedOut { throw GitWorkingTreeDiffError.timeout }
    if head.succeeded, let value = boundedObjectID(head.stdout) { return value }
    guard !head.succeeded else { throw GitWorkingTreeDiffError.commandFailed }

    let symbolicHead = await commandRunner.run(
      GitCommandRequest(
        repoRoot: request.repoRoot, repositoryID: request.repositoryID,
        arguments: ["symbolic-ref", "-q", "HEAD"],
        timeout: timeout,
        requestID: request.requestID,
        stdoutLimit: 1_024,
        stderrLimit: 4_096
      ))
    if Task.isCancelled || symbolicHead.cancelled { throw GitWorkingTreeDiffError.cancelled }
    if symbolicHead.timedOut { throw GitWorkingTreeDiffError.timeout }
    guard symbolicHead.succeeded, let reference = boundedReference(symbolicHead.stdout) else {
      throw GitWorkingTreeDiffError.commandFailed
    }

    let referenceState = await commandRunner.run(
      GitCommandRequest(
        repoRoot: request.repoRoot, repositoryID: request.repositoryID,
        arguments: ["show-ref", "--verify", "--quiet", reference],
        timeout: timeout,
        requestID: request.requestID,
        stdoutLimit: 256,
        stderrLimit: 4_096
      ))
    if Task.isCancelled || referenceState.cancelled { throw GitWorkingTreeDiffError.cancelled }
    if referenceState.timedOut { throw GitWorkingTreeDiffError.timeout }
    guard referenceState.exitCode == 1 else { throw GitWorkingTreeDiffError.commandFailed }

    let emptyTree = await commandRunner.run(
      GitCommandRequest(
        repoRoot: request.repoRoot, repositoryID: request.repositoryID,
        arguments: ["hash-object", "-t", "tree", "/dev/null"],
        timeout: timeout,
        requestID: request.requestID,
        stdoutLimit: 256,
        stderrLimit: 4_096
      ))
    if Task.isCancelled || emptyTree.cancelled { throw GitWorkingTreeDiffError.cancelled }
    if emptyTree.timedOut { throw GitWorkingTreeDiffError.timeout }
    guard emptyTree.succeeded, let value = boundedObjectID(emptyTree.stdout) else {
      throw GitWorkingTreeDiffError.commandFailed
    }
    return value
  }

  private func boundedObjectID(_ data: Data) -> String? {
    guard
      let value = String(data: data, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines),
      !value.isEmpty,
      value.count <= 128,
      value.allSatisfy({ $0.isHexDigit })
    else { return nil }
    return value
  }

  private func boundedReference(_ data: Data) -> String? {
    guard
      let value = String(data: data, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines),
      value.hasPrefix("refs/"),
      value.count <= 1_024,
      !value.contains("..")
    else { return nil }
    return value
  }

  private func loadUntrackedFiles(_ request: GitWorkingTreeDiffRequest) async throws -> [DiffFile] {
    let untracked = request.workingTree.changedFiles.enumerated()
      .filter { Self.isUntracked($0.element) }.map { (index: $0.offset, path: $0.element.path) }
    let loader = untrackedLoader
    do {
      return try await boundedOrderedMap(untracked, limit: 4) { entry in
        try await loader.load(
          repositoryID: request.repositoryID,
          path: entry.path,
          generation: request.generation,
          fileIndex: entry.index)
      }
    } catch is CancellationError {
      throw GitWorkingTreeDiffError.cancelled
    }
  }

  private func addStatusFallbacks(
    to files: [DiffFile],
    request: GitWorkingTreeDiffRequest
  ) -> [DiffFile] {
    var result = files.filter { file in
      file.fallback == .metadataOnly(reason: "invalid_path")
        || request.workingTree.changedFiles.contains { status in
          matches(file, status: status)
        }
    }
    for (index, status) in request.workingTree.changedFiles.enumerated() {
      guard status.status != .untracked, status.unstagedState != .untracked else { continue }
      for lane in status.uncommittedLanes {
        let hasLaneFile = result.contains {
          $0.lane == lane && ($0.displayPath == status.path || $0.oldDisplayPath == status.path)
        }
        guard !hasLaneFile else { continue }
        result.append(
          fallbackFile(
            status: status,
            lane: lane,
            generation: request.generation,
            index: index,
            reason: status.status == .conflicted || status.conflict != nil
              ? "conflict" : "parse_failed"
          ))
      }
    }
    return result
  }

  private func matches(_ file: DiffFile, status: GitChangedFile) -> Bool {
    guard let lane = file.lane, status.uncommittedLanes.contains(lane) else { return false }
    let statusPaths = [status.path, status.oldPath].compactMap { $0 }
    return statusPaths.contains(file.displayPath)
      || file.oldDisplayPath.map(statusPaths.contains) == true
  }

  private func fallbackFiles(
    for lane: DiffLaneIdentity,
    request: GitWorkingTreeDiffRequest,
    reason: String
  ) -> [DiffFile] {
    request.workingTree.changedFiles.enumerated().compactMap { index, status in
      guard status.uncommittedLanes.contains(lane) else { return nil }
      return fallbackFile(
        status: status,
        lane: lane,
        generation: request.generation,
        index: index,
        reason: reason
      )
    }
  }

  private func fallbackFile(
    status: GitChangedFile,
    lane: DiffLaneIdentity,
    generation: Int,
    index: Int,
    reason: String
  ) -> DiffFile {
    DiffFile(
      fileID: "\(lane.rawValue):\(generation):fallback:\(index)",
      displayPath: status.path,
      oldDisplayPath: status.oldPath,
      status: diffStatus(status.status),
      stats: DiffStats(additions: status.additions ?? 0, deletions: status.deletions ?? 0),
      language: nil,
      isBinary: false,
      isGenerated: false,
      sizeClass: .unrenderable,
      sizeReasons: [],
      hunks: nil,
      fallback: .metadataOnly(reason: reason),
      lane: lane
    )
  }

  private func buildFileRail(
    request: GitWorkingTreeDiffRequest,
    files: [DiffFile],
    forceFallbackContent: Bool = false
  ) throws -> (rail: DiffFileRailSnapshot, actions: [DiffOpaqueActionID: GitWorkingTreeFileAction]) {
    let filesByPath = Dictionary(grouping: files, by: \.displayPath)
    var rows: [DiffFileRailRow] = []
    var actions: [DiffOpaqueActionID: GitWorkingTreeFileAction] = [:]
    for (index, status) in request.workingTree.changedFiles.enumerated() {
      guard status.isInUncommittedScope,
        let path = RepositoryRelativePath(rawValue: status.path)
      else { continue }
      let rendered = filesByPath[status.path] ?? []
      let relatedPaths = [status.oldPath, status.path].compactMap { value in
        value.flatMap(RepositoryRelativePath.init(rawValue:))
      }
      let pendingOperation = request.pendingOperations.first { operation in
        operation.paths.contains(path) || operation.paths.contains { relatedPaths.contains($0) }
      }
      let stageID =
        isStageEligible(status)
        ? try DiffOpaqueActionID("file:\(request.generation):\(index):stage") : nil
      let unstageID =
        isUnstageEligible(status)
        ? try DiffOpaqueActionID("file:\(request.generation):\(index):unstage") : nil
      if let stageID {
        actions[stageID] = makeAction(
          id: stageID,
          operation: .stage,
          request: request,
          path: path,
          relatedPaths: relatedPaths,
          status: status,
          pendingOperation: pendingOperation
        )
      }
      if let unstageID {
        actions[unstageID] = makeAction(
          id: unstageID,
          operation: .unstage,
          request: request,
          path: path,
          relatedPaths: relatedPaths,
          status: status,
          pendingOperation: pendingOperation
        )
      }
      rows.append(
        try DiffFileRailRow(
          rowID: "file:\(request.generation):\(index)",
          path: path,
          status: diffStatus(status.status),
          stagedState: stagedState(status),
          additions: rendered.isEmpty
            ? status.additions ?? 0 : rendered.reduce(0) { $0 + $1.stats.additions },
          deletions: rendered.isEmpty
            ? status.deletions ?? 0 : rendered.reduce(0) { $0 + $1.stats.deletions },
          isConflicted: status.status == .conflicted || status.conflict != nil,
          isPending: pendingOperation != nil,
          contentState: forceFallbackContent || rendered.contains { $0.fallback != nil }
            ? .fallback : .current,
          stageActionID: stageID,
          unstageActionID: unstageID
        ))
    }
    do {
      return (try DiffFileRailSnapshot(rows: rows), actions)
    } catch {
      throw GitWorkingTreeDiffError.invalidFileRail
    }
  }

  private func makeAction(
    id: DiffOpaqueActionID,
    operation: GitWorkingTreeFileActionOperation,
    request: GitWorkingTreeDiffRequest,
    path: RepositoryRelativePath,
    relatedPaths: [RepositoryRelativePath],
    status: GitChangedFile,
    pendingOperation: GitWorkingTreePendingFileOperation?
  ) -> GitWorkingTreeFileAction {
    GitWorkingTreeFileAction(
      actionID: id,
      operation: operation,
      repoRoot: request.repoRoot, repositoryID: request.repositoryID,
      paneContentID: request.paneContentID,
      documentID: request.documentID,
      generation: request.generation,
      path: path,
      relatedPaths: relatedPaths,
      status: status,
      pendingOperationID: pendingOperation?.operationID,
      isPending: pendingOperation != nil,
      isEligible: pendingOperation == nil
    )
  }

  private func isStageEligible(_ status: GitChangedFile) -> Bool {
    status.unstagedState != .none && status.unstagedState != .ignored
  }

  private func isUnstageEligible(_ status: GitChangedFile) -> Bool {
    status.stagedState != .none && status.stagedState != .ignored
      && status.stagedState != .conflicted
  }

  private func stagedState(_ status: GitChangedFile) -> DiffFileRailStagedState {
    if status.stagedState != .none, status.unstagedState != .none { return .partial }
    return status.stagedState != .none ? .staged : .unstaged
  }

  private func diffStatus(_ status: GitFileStatus) -> DiffFileStatus {
    switch status {
    case .added, .untracked: .added
    case .modified: .modified
    case .deleted: .deleted
    case .renamed: .renamed
    case .copied: .copied
    case .conflicted: .unmerged
    case .ignored: .unknown
    }
  }

}
