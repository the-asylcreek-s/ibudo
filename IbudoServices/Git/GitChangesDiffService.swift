import Foundation
import IbudoCore

public final class GitChangesDiffService: @unchecked Sendable {
  public static let defaultRenderPolicy = DiffRenderPolicy(
    budget: DiffRenderBudget(
      normalSourceBytes: 1_048_576,
      normalFileCount: 100,
      normalLineCount: 20_000,
      normalMaximumLineBytes: 16_384,
      highlightSourceBytes: 524_288,
      hardSourceBytes: 8_388_608,
      hardFileCount: 500,
      hardLineCount: 100_000,
      hardMaximumLineBytes: 65_536
    ),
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

  public func acquire(_ request: GitChangesDiffRequest) async throws -> GitChangesDiffSnapshot {
    guard !Task.isCancelled else { throw GitChangesDiffError.cancelled }
    var files: [DiffFile] = []
    var forcedBoundReasons: [DiffSizeReason] = []
    if request.sourceMode == .workingTreeCombined || request.sourceMode == .staged {
      let stagedBase = try await resolveStagedBase(request)
      files += try await acquireLane(.staged, stagedBase: stagedBase, request: request)
    }
    if request.sourceMode == .workingTreeCombined || request.sourceMode == .workingTree {
      files += try await acquireLane(.unstaged, stagedBase: nil, request: request)
      let untracked = try loadUntrackedFiles(request, existingFiles: files)
      files += untracked.files
      forcedBoundReasons += untracked.boundReasons
    }
    files = addStatusFallbacks(to: files, request: request)
    guard !Task.isCancelled else { throw GitChangesDiffError.cancelled }

    let statusFiles = files
    let aggregate = boundAggregate(
      files, generation: request.generation, forcedReasons: forcedBoundReasons)
    files = aggregate.files

    let railAndActions = try buildFileRail(
      request: request,
      files: statusFiles,
      forceFallbackContent: aggregate.classification.isBounded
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
        commentChip: false
      ),
      fileRail: railAndActions.rail
    )
    return GitChangesDiffSnapshot(
      repoRoot: request.repoRoot,
      sourceMode: request.sourceMode,
      requestID: request.requestID,
      statusIdentity: request.statusIdentity,
      classification: aggregate.classification,
      document: document,
      fileActionsByID: railAndActions.actions
    )
  }

  private func acquireLane(
    _ lane: DiffLaneIdentity,
    stagedBase: String?,
    request: GitChangesDiffRequest
  ) async throws -> [DiffFile] {
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: request.repoRoot,
        arguments: arguments(for: lane, stagedBase: stagedBase),
        timeout: timeout,
        requestID: request.requestID,
        stdoutLimit: renderPolicy.budget.hardSourceBytes,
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

  private func arguments(for lane: DiffLaneIdentity, stagedBase: String?) -> [String] {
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
    return arguments
  }

  private func resolveStagedBase(_ request: GitChangesDiffRequest) async throws -> String {
    let head = await commandRunner.run(
      GitCommandRequest(
        repoRoot: request.repoRoot,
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
        repoRoot: request.repoRoot,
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
        repoRoot: request.repoRoot,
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
        repoRoot: request.repoRoot,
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

  private func loadUntrackedFiles(
    _ request: GitChangesDiffRequest,
    existingFiles: [DiffFile]
  ) throws -> (files: [DiffFile], boundReasons: [DiffSizeReason]) {
    var files: [DiffFile] = []
    var reasons: [DiffSizeReason] = []
    var measurements = aggregateMeasurements(existingFiles)
    for (index, status) in request.workingTree.changedFiles.enumerated() {
      guard status.status == .untracked || status.unstagedState == .untracked else { continue }
      guard !Task.isCancelled else { throw GitChangesDiffError.cancelled }
      let reason: DiffSizeReason? =
        if measurements.fileCount + 1 > renderPolicy.budget.hardFileCount {
          .fileCount
        } else {
          reasons.first
        }
      let file: DiffFile
      if let reason {
        let stats = try untrackedLoader.statistics(repoRoot: request.repoRoot, path: status.path)
        file = untrackedLoader.boundedFallback(
          path: status.path,
          generation: request.generation,
          fileIndex: index,
          reason: reason,
          stats: stats
        )
        appendUnique(reason, to: &reasons)
      } else {
        file = try untrackedLoader.load(
          repoRoot: request.repoRoot,
          path: status.path,
          generation: request.generation,
          fileIndex: index,
          renderPolicy: renderPolicy,
          sourceByteLimit: renderPolicy.budget.hardSourceBytes - measurements.sourceBytes,
          lineLimit: renderPolicy.budget.hardLineCount - measurements.lineCount,
          maximumLineBytes: renderPolicy.budget.hardMaximumLineBytes
        )
        for boundReason in file.sizeReasons where file.sizeClass == .unrenderable {
          appendUnique(boundReason, to: &reasons)
        }
      }
      files.append(file)
      measurements = aggregateMeasurements(existingFiles + files)
    }
    return (files, reasons)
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
      sizeReasons: [.sourceBytes],
      hunks: nil,
      fallback: .metadataOnly(reason: reason),
      lane: lane
    )
  }

  private func boundAggregate(
    _ files: [DiffFile],
    generation: Int,
    forcedReasons: [DiffSizeReason] = []
  ) -> (files: [DiffFile], classification: GitChangesDiffSnapshotClassification) {
    let measurements = aggregateMeasurements(files)
    let classification = renderPolicy.budget.classify(measurements)
    var reasons = classification.reasons
    for reason in forcedReasons { appendUnique(reason, to: &reasons) }
    if !forcedReasons.isEmpty {
      return (
        boundedFiles(files, generation: generation, reasons: reasons),
        .bounded(reasons)
      )
    }
    switch classification.sizeClass {
    case .normal:
      return (files, .complete)
    case .large:
      return (
        files.map { promoteToLarge($0, reasons: classification.reasons) },
        .large(classification.reasons)
      )
    case .unrenderable:
      return (
        boundedFiles(files, generation: generation, reasons: classification.reasons),
        .bounded(classification.reasons)
      )
    }
  }

  private func boundedFiles(
    _ files: [DiffFile],
    generation: Int,
    reasons: [DiffSizeReason]
  ) -> [DiffFile] {
    guard !reasons.contains(.fileCount), !files.isEmpty else {
      return [aggregateFallback(generation: generation, reasons: reasons)]
    }
    return files.map { file in
      DiffFile(
        fileID: file.fileID,
        displayPath: file.displayPath,
        oldDisplayPath: file.oldDisplayPath,
        status: file.status,
        stats: file.stats,
        language: file.language,
        isBinary: file.isBinary,
        isGenerated: file.isGenerated,
        sizeClass: .unrenderable,
        sizeReasons: reasons,
        hunks: nil,
        fallback: .metadataOnly(reason: "aggregate_bound"),
        lane: file.lane
      )
    }
  }

  private func aggregateMeasurements(_ files: [DiffFile]) -> DiffDocumentMeasurements {
    var sourceBytes = 0
    var lineBytes: [Int] = []
    for file in files {
      for line in (file.hunks ?? []).flatMap(\.lines) {
        let bytes = line.content.utf8.count
        sourceBytes += bytes
        lineBytes.append(bytes)
      }
      guard case .boundedRawPatch(let content, _, _, _)? = file.fallback else { continue }
      sourceBytes += content.utf8.count
      if !content.isEmpty {
        lineBytes += content.split(separator: "\n", omittingEmptySubsequences: false).map {
          $0.utf8.count
        }
      }
    }
    return DiffDocumentMeasurements(
      sourceBytes: sourceBytes,
      fileCount: files.count,
      lineCount: lineBytes.count,
      maximumLineBytes: lineBytes.max() ?? 0
    )
  }

  private func promoteToLarge(_ file: DiffFile, reasons: [DiffSizeReason]) -> DiffFile {
    guard file.sizeClass == .normal else { return file }
    let combinedReasons = (file.sizeReasons + reasons).reduce(into: [DiffSizeReason]()) {
      if !$0.contains($1) { $0.append($1) }
    }
    return DiffFile(
      fileID: file.fileID,
      displayPath: file.displayPath,
      oldDisplayPath: file.oldDisplayPath,
      status: file.status,
      stats: file.stats,
      language: file.language,
      isBinary: file.isBinary,
      isGenerated: file.isGenerated,
      sizeClass: .large,
      sizeReasons: combinedReasons,
      hunks: file.hunks,
      fallback: file.fallback,
      lane: file.lane
    )
  }

  private func aggregateFallback(
    generation: Int,
    reasons: [DiffSizeReason]
  ) -> DiffFile {
    DiffFile(
      fileID: "aggregate:\(generation)",
      displayPath: "changes",
      oldDisplayPath: nil,
      status: .unknown,
      stats: DiffStats(additions: 0, deletions: 0),
      language: nil,
      isBinary: false,
      isGenerated: false,
      sizeClass: .unrenderable,
      sizeReasons: reasons,
      hunks: nil,
      fallback: .metadataOnly(reason: "aggregate_bound"),
      lane: nil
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
      repoRoot: request.repoRoot,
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
    case .workingTreeCombined:
      return status.stagedState != .none || status.unstagedState != .none || status.conflict != nil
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
    case .workingTreeCombined:
      return DiffLaneIdentity.allCases.filter { applies(status, to: $0) }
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

  private func appendUnique(_ reason: DiffSizeReason, to reasons: inout [DiffSizeReason]) {
    if !reasons.contains(reason) { reasons.append(reason) }
  }
}

extension GitChangesDiffSnapshotClassification {
  fileprivate var isBounded: Bool {
    if case .bounded = self { return true }
    return false
  }
}
