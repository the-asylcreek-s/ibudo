import CryptoKit
import Foundation
import IbudoCore

public final class GitChangesDiffService: @unchecked Sendable {
  public static let defaultRenderPolicy = DiffRenderPolicy(
    boundedFallbackBytes: 262_144
  )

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
    renderPolicy: DiffRenderPolicy = GitChangesDiffService.defaultRenderPolicy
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
    else { throw GitChangesDiffError.commandFailed }
  }

  public func acquire(_ request: GitChangesDiffRequest) async throws -> GitChangesDiffSnapshot {
    try validate(request.repositoryID)
    guard !Task.isCancelled else { throw GitChangesDiffError.cancelled }
    var files: [DiffFile] = []
    if request.sourceMode == .staged {
      let stagedBase = try await resolveStagedBase(request)
      files += try await acquireLane(.staged, stagedBase: stagedBase, request: request)
    }
    if request.sourceMode == .workingTree {
      files += try await acquireLane(.unstaged, stagedBase: nil, request: request)
      files += try await loadUntrackedFiles(request)
    }
    files = addStatusFallbacks(to: files, request: request).map(stableFileIdentity)
    guard !Task.isCancelled else { throw GitChangesDiffError.cancelled }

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
      sourceKey: "git-changes:\(request.sourceMode.rawValue)",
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
    return GitChangesDiffSnapshot(
      repoRoot: request.repoRoot, repositoryID: request.repositoryID,
      sourceMode: request.sourceMode,
      requestID: request.requestID,
      statusIdentity: request.statusIdentity,
      classification: .complete,
      document: document,
      fileActionsByID: railAndActions.actions
    )
  }

  public func acquireMetadata(_ request: GitChangesDiffRequest) async throws
    -> GitChangesDiffSnapshot
  {
    try validate(request.repositoryID)
    let statsByPath = try await acquireMetadataStats(request)
    let files = request.workingTree.changedFiles.compactMap { status in
      metadataFile(
        status: status,
        stats: statsByPath[status.path] ?? DiffStats(additions: 0, deletions: 0),
        request: request)
    }
    let railAndActions = try buildFileRail(request: request, files: files)
    let summary = DiffDocumentSummary(
      filesChanged: railAndActions.rail.rows.count,
      additions: files.reduce(0) { $0 + $1.stats.additions },
      deletions: files.reduce(0) { $0 + $1.stats.deletions }
    )
    let document = DiffDocument(
      documentID: request.documentID,
      sourceKey: "git-changes:\(request.sourceMode.rawValue)",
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
    return GitChangesDiffSnapshot(
      repoRoot: request.repoRoot, repositoryID: request.repositoryID,
      sourceMode: request.sourceMode,
      requestID: request.requestID,
      statusIdentity: request.statusIdentity,
      classification: .complete,
      document: document,
      fileActionsByID: railAndActions.actions
    )
  }

  // The sidebar previews the net HEAD-to-worktree change. It does not create
  // comment provenance or reuse the staged/unstaged document lanes.
  public func acquireSidebarStatistics(_ request: GitChangesDiffRequest) async throws
    -> [String: DiffStats]
  {
    try validate(request.repositoryID)
    let base = try await resolveStagedBase(request)
    var args = statisticsArguments(for: .unstaged, stagedBase: nil)
    args.insert(base, at: args.count - 1)
    let result = try await runSidebarRead(args, request: request, limit: 2 * 1_024 * 1_024)
    guard !result.stdoutTruncated else { throw GitChangesDiffError.commandFailed }
    var stats = parseNumstat(result.stdout)
    for status in request.workingTree.changedFiles where status.status == .untracked {
      if status.stagedState == .deleted {
        // An untracked replacement is absent from the index. Compare the HEAD blob directly.
        var replacementArgs = statisticsArguments(for: .unstaged, stagedBase: nil)
        replacementArgs.insert(base + ":" + status.path, at: replacementArgs.count - 1)
        replacementArgs.append(":(literal)" + status.path)
        let replacement = try await runSidebarRead(replacementArgs, request: request, limit: 2 * 1_024 * 1_024)
        guard !replacement.stdoutTruncated else { throw GitChangesDiffError.commandFailed }
        stats[status.path] = parseNumstat(replacement.stdout)[status.path] ?? DiffStats(additions: 0, deletions: 0)
      } else {
        stats[status.path] = try await untrackedLoader.statistics(
          repositoryID: request.repositoryID, path: status.path, byteLimit: 2 * 1_024 * 1_024)
      }
    }
    return stats
  }

  public func acquireSidebarFile(
    _ request: GitChangesDiffRequest, path: RepositoryRelativePath
  ) async throws -> DiffFile {
    try validate(request.repositoryID)
    guard let status = request.workingTree.changedFiles.first(where: { $0.path == path.rawValue })
    else { throw GitChangesDiffError.invalidFileRail }
    let loaded: DiffFile
    if status.status == .untracked, status.stagedState != .deleted {
      loaded = try await untrackedLoader.load(
        repositoryID: request.repositoryID, path: status.path,
        generation: request.generation, fileIndex: 0, byteLimit: 2 * 1_024 * 1_024, lineLimit: 10_000)
    } else {
      let base = try await resolveStagedBase(request)
      let paths = [status.oldPath, status.path].compactMap { $0 }.map { ":(literal)" + $0 }
      var args = arguments(for: .unstaged, stagedBase: nil, paths: paths)
      let comparison = status.status == .untracked && status.stagedState == .deleted
        ? base + ":" + status.path : base
      args.insert(comparison, at: args.firstIndex(of: "--")!)
      let result = try await runSidebarRead(args, request: request, limit: 2 * 1_024 * 1_024)
      if result.stdoutTruncated || sidebarPatchExceedsLineLimit(result.stdout) {
        loaded = fallbackFile(status: status, lane: .unstaged, generation: request.generation,
          index: 0, reason: "sidebar_preview_limit")
      } else {
        let parsed = parser.parse(result.stdout, lane: .unstaged,
          generation: request.generation, renderPolicy: renderPolicy)
        loaded = parsed.files.first(where: { $0.displayPath == status.path || $0.oldDisplayPath == status.path })
          ?? fallbackFile(status: status, lane: .unstaged, generation: request.generation,
            index: 0, reason: result.stdout.isEmpty ? "no_net_change" : "unavailable")
      }
    }
    let stable = stableFileIdentity(loaded)
    return DiffFile(fileID: "sidebar:" + path.rawValue, displayPath: loaded.displayPath,
      oldDisplayPath: loaded.oldDisplayPath, status: loaded.status, stats: loaded.stats,
      language: nil, isBinary: loaded.isBinary, isGenerated: loaded.isGenerated,
      sizeClass: loaded.sizeClass, sizeReasons: loaded.sizeReasons,
      hunks: stable.hunks, fallback: loaded.fallback)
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
    _ arguments: [String], request: GitChangesDiffRequest, limit: Int
  ) async throws -> GitCommandResult {
    let result = await commandRunner.run(GitCommandRequest(
      repoRoot: request.repoRoot, repositoryID: request.repositoryID, arguments: arguments,
      timeout: timeout, requestID: request.requestID, stdoutLimit: limit, stderrLimit: 4_096))
    if Task.isCancelled || result.cancelled { throw CancellationError() }
    if result.timedOut { throw GitChangesDiffError.timeout }
    guard result.succeeded else { throw GitChangesDiffError.commandFailed }
    return result
  }

  public func acquireFile(
    _ request: GitChangesDiffRequest,
    path: RepositoryRelativePath
  ) async throws -> DiffFile {
    try validate(request.repositoryID)
    guard
      let status = request.workingTree.changedFiles.first(where: { changedFile in
        shouldInclude(changedFile, mode: request.sourceMode)
          && (changedFile.path == path.rawValue || changedFile.oldPath == path.rawValue)
      })
    else {
      throw GitChangesDiffError.invalidFileRail
    }

    if status.status == .untracked || status.unstagedState == .untracked {
      return stableFileIdentity(try await untrackedLoader.load(
        repositoryID: request.repositoryID,
        path: status.path,
        generation: request.generation,
        fileIndex: request.workingTree.changedFiles.firstIndex(of: status) ?? 0
      ))
    }

    let lane: DiffLaneIdentity = request.sourceMode == .staged ? .staged : .unstaged
    let stagedBase = lane == .staged ? try await resolveStagedBase(request) : nil
    let paths = [status.oldPath, status.path].compactMap { $0 }
    let files = try await acquireLane(
      lane,
      stagedBase: stagedBase,
      request: request,
      paths: Array(Set(paths)).sorted()
    )
    if let file = files.first(where: {
      $0.displayPath == status.path || $0.oldDisplayPath == status.path
        || $0.displayPath == status.oldPath || $0.oldDisplayPath == status.oldPath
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

  private func acquireLane(
    _ lane: DiffLaneIdentity,
    stagedBase: String?,
    request: GitChangesDiffRequest,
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
    if Task.isCancelled || result.cancelled { throw GitChangesDiffError.cancelled }
    if result.timedOut { throw GitChangesDiffError.timeout }
    guard result.succeeded else { throw GitChangesDiffError.commandFailed }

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
    paths: [String] = []
  ) -> [String] {
    var arguments = [
      "diff",
      "--no-ext-diff",
      "--no-textconv",
      "--no-color",
      "--full-index",
      "--find-renames",
      "--find-copies-harder",
      "--unified=3",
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

  private func metadataFile(
    status: GitChangedFile,
    stats: DiffStats,
    request: GitChangesDiffRequest
  ) -> DiffFile? {
    guard shouldInclude(status, mode: request.sourceMode),
      RepositoryRelativePath(rawValue: status.path) != nil
    else { return nil }
    let lane: DiffLaneIdentity = request.sourceMode == .staged ? .staged : .unstaged
    return DiffFile(
      fileID: stableFileID(lane: lane, path: status.path),
      displayPath: status.path,
      oldDisplayPath: status.oldPath,
      status: diffStatus(status.status),
      stats: stats,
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

  private func stableFileID(lane: DiffLaneIdentity, path: String) -> String {
    "\(lane.rawValue):\(identityDigest([path]))"
  }

  private func stableFileIdentity(_ file: DiffFile) -> DiffFile {
    guard let lane = file.lane else { return file }
    let fileID = stableFileID(lane: lane, path: file.displayPath)
    let hunks = file.hunks?.map { hunk in
      let fields = [file.oldDisplayPath ?? "", hunk.header] + hunk.lines.flatMap { line in
        [line.kind.rawValue, line.oldLineNumber.map(String.init) ?? "",
          line.newLineNumber.map(String.init) ?? "", line.content]
      }
      let hunkID = "\(fileID):hunk:\(identityDigest(fields))"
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
    var digest = SHA256()
    for field in fields {
      digest.update(data: Data("\(field.utf8.count):".utf8))
      digest.update(data: Data(field.utf8))
    }
    return digest.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private func acquireMetadataStats(
    _ request: GitChangesDiffRequest
  ) async throws -> [String: DiffStats] {
    let includedStatuses = request.workingTree.changedFiles.filter {
      shouldInclude($0, mode: request.sourceMode)
    }
    let trackedStatuses = includedStatuses.filter {
      $0.status != .untracked && $0.unstagedState != .untracked
    }
    var statsByPath: [String: DiffStats] = [:]

    if !trackedStatuses.isEmpty {
      let lane: DiffLaneIdentity = request.sourceMode == .staged ? .staged : .unstaged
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
      if Task.isCancelled || result.cancelled { throw GitChangesDiffError.cancelled }
      if result.timedOut { throw GitChangesDiffError.timeout }
      guard result.succeeded else { throw GitChangesDiffError.commandFailed }
      statsByPath = parseNumstat(result.stdout)
    }

    if request.sourceMode == .workingTree {
      for status in includedStatuses
      where status.status == .untracked || status.unstagedState == .untracked {
        statsByPath[status.path] = try await untrackedLoader.statistics(
          repositoryID: request.repositoryID,
          path: status.path)
      }
    }
    return statsByPath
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
      "--find-copies-harder",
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

  private func resolveStagedBase(_ request: GitChangesDiffRequest) async throws -> String {
    let head = await commandRunner.run(
      GitCommandRequest(
        repoRoot: request.repoRoot, repositoryID: request.repositoryID,
        arguments: ["rev-parse", "--verify", "HEAD^{commit}"],
        timeout: timeout,
        requestID: request.requestID,
        stdoutLimit: 256,
        stderrLimit: 4_096
      ))
    if Task.isCancelled || head.cancelled { throw GitChangesDiffError.cancelled }
    if head.timedOut { throw GitChangesDiffError.timeout }
    if head.succeeded, let value = boundedObjectID(head.stdout) { return value }
    guard !head.succeeded else { throw GitChangesDiffError.commandFailed }

    let symbolicHead = await commandRunner.run(
      GitCommandRequest(
        repoRoot: request.repoRoot, repositoryID: request.repositoryID,
        arguments: ["symbolic-ref", "-q", "HEAD"],
        timeout: timeout,
        requestID: request.requestID,
        stdoutLimit: 1_024,
        stderrLimit: 4_096
      ))
    if Task.isCancelled || symbolicHead.cancelled { throw GitChangesDiffError.cancelled }
    if symbolicHead.timedOut { throw GitChangesDiffError.timeout }
    guard symbolicHead.succeeded, let reference = boundedReference(symbolicHead.stdout) else {
      throw GitChangesDiffError.commandFailed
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
    if Task.isCancelled || referenceState.cancelled { throw GitChangesDiffError.cancelled }
    if referenceState.timedOut { throw GitChangesDiffError.timeout }
    guard referenceState.exitCode == 1 else { throw GitChangesDiffError.commandFailed }

    let emptyTree = await commandRunner.run(
      GitCommandRequest(
        repoRoot: request.repoRoot, repositoryID: request.repositoryID,
        arguments: ["hash-object", "-t", "tree", "/dev/null"],
        timeout: timeout,
        requestID: request.requestID,
        stdoutLimit: 256,
        stderrLimit: 4_096
      ))
    if Task.isCancelled || emptyTree.cancelled { throw GitChangesDiffError.cancelled }
    if emptyTree.timedOut { throw GitChangesDiffError.timeout }
    guard emptyTree.succeeded, let value = boundedObjectID(emptyTree.stdout) else {
      throw GitChangesDiffError.commandFailed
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

  private func loadUntrackedFiles(_ request: GitChangesDiffRequest) async throws -> [DiffFile] {
    var files: [DiffFile] = []
    for (index, status) in request.workingTree.changedFiles.enumerated() {
      guard status.status == .untracked || status.unstagedState == .untracked else { continue }
      guard !Task.isCancelled else { throw GitChangesDiffError.cancelled }
      files.append(
        try await untrackedLoader.load(
          repositoryID: request.repositoryID,
          path: status.path,
          generation: request.generation,
          fileIndex: index))
    }
    return files
  }

  private func addStatusFallbacks(
    to files: [DiffFile],
    request: GitChangesDiffRequest
  ) -> [DiffFile] {
    var result = files.filter { file in
      file.fallback == .metadataOnly(reason: "invalid_path")
        || request.workingTree.changedFiles.contains { status in
          matches(file, status: status, mode: request.sourceMode)
        }
    }
    for (index, status) in request.workingTree.changedFiles.enumerated() {
      guard shouldInclude(status, mode: request.sourceMode),
        status.status != .untracked,
        status.unstagedState != .untracked
      else { continue }
      for lane in expectedLanes(for: status, mode: request.sourceMode) {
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

  private func matches(
    _ file: DiffFile,
    status: GitChangedFile,
    mode: GitChangesDiffSourceMode
  ) -> Bool {
    guard shouldInclude(status, mode: mode),
      let lane = file.lane,
      expectedLanes(for: status, mode: mode).contains(lane)
    else { return false }
    let statusPaths = [status.path, status.oldPath].compactMap { $0 }
    return statusPaths.contains(file.displayPath)
      || file.oldDisplayPath.map(statusPaths.contains) == true
  }

  private func fallbackFiles(
    for lane: DiffLaneIdentity,
    request: GitChangesDiffRequest,
    reason: String
  ) -> [DiffFile] {
    request.workingTree.changedFiles.enumerated().compactMap { index, status in
      guard applies(status, to: lane) else { return nil }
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
    request: GitChangesDiffRequest,
    files: [DiffFile],
    forceFallbackContent: Bool = false
  ) throws -> (rail: DiffFileRailSnapshot, actions: [DiffOpaqueActionID: GitChangesFileAction]) {
    let filesByPath = Dictionary(grouping: files, by: \.displayPath)
    var rows: [DiffFileRailRow] = []
    var actions: [DiffOpaqueActionID: GitChangesFileAction] = [:]
    for (index, status) in request.workingTree.changedFiles.enumerated() {
      guard shouldInclude(status, mode: request.sourceMode),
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
      throw GitChangesDiffError.invalidFileRail
    }
  }

  private func makeAction(
    id: DiffOpaqueActionID,
    operation: GitChangesFileActionOperation,
    request: GitChangesDiffRequest,
    path: RepositoryRelativePath,
    relatedPaths: [RepositoryRelativePath],
    status: GitChangedFile,
    pendingOperation: GitChangesPendingFileOperation?
  ) -> GitChangesFileAction {
    GitChangesFileAction(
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

  private func shouldInclude(_ status: GitChangedFile, mode: GitChangesDiffSourceMode) -> Bool {
    guard !isIgnored(status) else { return false }
    switch mode {
    case .workingTree:
      return status.unstagedState != .none || status.conflict != nil
    case .staged:
      return status.stagedState != .none || status.conflict != nil
    }
  }

  private func applies(_ status: GitChangedFile, to lane: DiffLaneIdentity) -> Bool {
    guard !isIgnored(status) else { return false }
    return lane == .staged ? status.stagedState != .none : status.unstagedState != .none
  }

  private func isIgnored(_ status: GitChangedFile) -> Bool {
    status.status == .ignored || status.stagedState == .ignored || status.unstagedState == .ignored
  }

  private func expectedLanes(
    for status: GitChangedFile,
    mode: GitChangesDiffSourceMode
  ) -> [DiffLaneIdentity] {
    switch mode {
    case .workingTree:
      return applies(status, to: .unstaged) ? [.unstaged] : []
    case .staged:
      return applies(status, to: .staged) ? [.staged] : []
    }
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
