import Foundation
import IbudoCore

public final class GitCapturedDiffService: @unchecked Sendable {
  public static let defaultPatchLimit = 8_388_608

  private let commandRunner: any GitCommandRunning
  private let files: any GitRepositoryFiles
  private let parser: GitUnifiedPatchParser
  private let timeout: TimeInterval
  private let patchLimit: Int
  private let renderPolicy: DiffRenderPolicy

  public init(
    commandRunner: any GitCommandRunning = GitProcessCommandRunner(),
    files: (any GitRepositoryFiles)? = nil,
    parser: GitUnifiedPatchParser = GitUnifiedPatchParser(),
    timeout: TimeInterval = 10,
    patchLimit: Int = GitCapturedDiffService.defaultPatchLimit,
    renderPolicy: DiffRenderPolicy = GitWorkingTreeDiffService.defaultRenderPolicy
  ) {
    self.commandRunner = commandRunner
    // Only the branch scope reads files (untracked content).
    self.files = files ?? GitLocalRepositoryFiles(commandRunner: commandRunner)
    self.parser = parser
    self.timeout = timeout
    self.patchLimit = max(1, patchLimit)
    self.renderPolicy = renderPolicy
  }

  public func acquire(_ request: GitCapturedDiffRequest) async throws
    -> GitCapturedDiffSnapshot
  {
    guard commandRunner.boundRepositoryID == nil
      ? request.repositoryID.endpoint == .local
      : commandRunner.boundRepositoryID == request.repositoryID
    else { throw GitCapturedDiffError.objectUnavailable }
    guard !Task.isCancelled else { throw GitCapturedDiffError.cancelled }
    if case .branch(let refs, let direct) = request.source {
      return try await acquireBranch(request, refs: refs, direct: direct)
    }
    guard let sourceObjectID = request.source.objectID else { throw GitCapturedDiffError.objectUnavailable }
    let parents = try await validatedParents(
      repoRoot: request.repoRoot,
      objectID: sourceObjectID,
      requestID: request.requestID
    )
    let patch: Data
    switch request.source {
    case .commit(let objectID):
      let base = parents.first ?? emptyTreeObjectID(for: objectID)
      do {
        patch = try await readPatch(
          repoRoot: request.repoRoot,
          base: base,
          target: objectID.rawValue,
          request: request
        )
      } catch GitCapturedDiffError.outputBound where request.path == nil {
        let listed = try await listFiles(base: base, target: objectID.rawValue, request: request)
        return try snapshot(request, patch: Data(), listed: listed)
      }
    case .stash(let objectID):
      guard parents.count == 2 || parents.count == 3 else {
        throw GitCapturedDiffError.objectUnavailable
      }
      var data = try await readPatch(
        repoRoot: request.repoRoot,
        base: parents[0],
        target: objectID.rawValue,
        request: request
      )
      if parents.count == 3 {
        let remainingLimit = max(0, patchLimit - data.count - (data.isEmpty ? 0 : 1))
        let untracked = try await readPatch(
          repoRoot: request.repoRoot,
          base: emptyTreeObjectID(for: objectID),
          target: parents[2],
          request: request,
          stdoutLimit: remainingLimit
        )
        let separatorCount = data.isEmpty || untracked.isEmpty ? 0 : 1
        guard data.count <= patchLimit - untracked.count - separatorCount else {
          throw GitCapturedDiffError.outputBound
        }
        if !data.isEmpty, !untracked.isEmpty { data.append(0x0A) }
        data.append(untracked)
      }
      patch = data
    case .branch:
      throw GitCapturedDiffError.objectUnavailable
    }
    return try snapshot(request, patch: patch)
  }

  private func acquireBranch(
    _ request: GitCapturedDiffRequest, refs: GitBranchScopeRefs, direct: Bool
  ) async throws -> GitCapturedDiffSnapshot {
    let output = try await GitBranchDiffReader(
      runner: commandRunner, files: files, timeout: timeout, patchLimit: patchLimit
    ).read(
      refs: refs, direct: direct, repositoryID: request.repositoryID, requestID: request.requestID,
      generation: request.generation, contextLines: request.contextLines, pathspecs: request.pathspecs)
    return try snapshot(
      request, patch: output.patch, listed: output.listed, untracked: output.untracked, branch: output.resolution)
  }

  /// Reads one listed file of `request`'s source (`request.path`), carrying `visible`'s identity.
  /// A file whose own patch is over the bound shows the too-large fallback instead.
  public func acquireFile(_ request: GitCapturedDiffRequest, visible: DiffFile) async throws -> DiffFile {
    do {
      return try await acquire(request).contextFile(for: visible)
    } catch GitCapturedDiffError.outputBound {
      return DiffFile(
        fileID: visible.fileID, displayPath: visible.displayPath, oldDisplayPath: visible.oldDisplayPath,
        status: visible.status, stats: visible.stats, language: visible.language, isBinary: visible.isBinary,
        isGenerated: visible.isGenerated, sizeClass: .unrenderable, sizeReasons: visible.sizeReasons, hunks: nil,
        fallback: .metadataOnly(reason: "sidebar_preview_limit"), lane: visible.lane)
    }
  }

  /// Status and counts of `git diff <base> [<target>]`, for a patch over the bound.
  private func listFiles(base: String, target: String?, request: GitCapturedDiffRequest) async throws -> [DiffFile] {
    var outputs: [Data] = []
    for format in GitCapturedDiffListing.formats {
      outputs.append(try await run(
        repoRoot: request.repoRoot,
        arguments: GitCapturedDiffListing.arguments(format: format, base: base, target: target),
        requestID: request.requestID, stdoutLimit: patchLimit, objectRead: false))
    }
    return try GitCapturedDiffListing.files(nameStatus: outputs[0], numstat: outputs[1], generation: request.generation)
  }

  private func snapshot(
    _ request: GitCapturedDiffRequest, patch: Data, listed: [DiffFile] = [], untracked: [DiffFile] = [],
    branch: GitBranchDiffResolution? = nil
  ) throws -> GitCapturedDiffSnapshot {
    guard !Task.isCancelled else { throw GitCapturedDiffError.cancelled }

    let parsed = parser.parse(
      patch,
      lane: .unstaged,
      generation: request.generation,
      renderPolicy: renderPolicy
    )
    if !patch.isEmpty, parsed.files.isEmpty {
      throw GitCapturedDiffError.parseFailure
    }
    // A path git reports as deleted can still be on disk untracked; the patch keeps it once.
    let tracked = parsed.files + listed
    let patchPaths = Set(tracked.map(\.displayPath))
    let files = tracked + untracked.filter { !patchPaths.contains($0.displayPath) }
    let rail = try makeFileRail(files: files, generation: request.generation)
    let summary = DiffDocumentSummary(
      filesChanged: rail.rows.count,
      additions: files.reduce(0) { $0 + $1.stats.additions },
      deletions: files.reduce(0) { $0 + $1.stats.deletions }
    )
    let document = DiffDocument(
      documentID: request.documentID,
      sourceKey: "git-captured:\(fingerprint(request.source))",
      generation: request.generation,
      files: files,
      summary: summary,
      renderPolicy: renderPolicy,
      capabilities: DiffRendererCapabilities(navigation: true, copy: true, commentChip: true),
      fileRail: rail
    )
    return GitCapturedDiffSnapshot(
      repoRoot: request.repoRoot, repositoryID: request.repositoryID,
      requestID: request.requestID,
      source: request.source,
      classification: parsed.classification,
      document: document,
      branch: branch
    )
  }

  public func resolveStashObjectID(
    repoRoot: String,
    selector: String,
    requestID: GitRequestID
  ) async throws -> GitObjectID {
    guard Self.isValidStashSelector(selector) else {
      throw GitCapturedDiffError.objectUnavailable
    }
    let output = try await run(
      repoRoot: commandRunner.repositoryID(forRoot: repoRoot).root,
      arguments: ["rev-parse", "--verify", "\(selector)^{commit}"],
      requestID: requestID,
      stdoutLimit: 128,
      objectRead: true
    )
    guard
      let value = String(data: output, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines),
      let objectID = try? GitObjectID(value)
    else {
      throw GitCapturedDiffError.objectUnavailable
    }
    return objectID
  }

  public func currentStashEntry(
    repoRoot: String,
    objectID: GitObjectID,
    requestID: GitRequestID
  ) async throws -> GitStashEntry? {
    let canonicalRoot = commandRunner.repositoryID(forRoot: repoRoot).root
    let output = try await run(
      repoRoot: canonicalRoot,
      arguments: [
        "stash",
        "list",
        "-z",
        "--format=\(GitParseFormat.stashPrettyFormat)",
      ],
      requestID: requestID,
      stdoutLimit: 262_144,
      objectRead: false
    )
    switch GitStashParser.parseStash(
      output,
      repoRoot: canonicalRoot
    ) {
    case .success(let entries):
      return entries.first { $0.objectID == objectID }
    case .failure:
      throw GitCapturedDiffError.parseFailure
    }
  }

  private func validatedParents(
    repoRoot: String,
    objectID: GitObjectID,
    requestID: GitRequestID
  ) async throws -> [String] {
    let type = try await run(
      repoRoot: repoRoot,
      arguments: ["cat-file", "-t", objectID.rawValue],
      requestID: requestID,
      stdoutLimit: 32,
      objectRead: true
    )
    guard
      String(data: type, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines) == "commit"
    else {
      throw GitCapturedDiffError.objectUnavailable
    }
    let output = try await run(
      repoRoot: repoRoot,
      arguments: ["rev-list", "--parents", "-n", "1", objectID.rawValue, "--"],
      requestID: requestID,
      stdoutLimit: 512,
      objectRead: true
    )
    guard
      let line = String(data: output, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
    else {
      throw GitCapturedDiffError.objectUnavailable
    }
    let values = line.split(separator: " ").map(String.init)
    guard values.first == objectID.rawValue,
      values.allSatisfy({ (try? GitObjectID($0)) != nil })
    else {
      throw GitCapturedDiffError.objectUnavailable
    }
    return Array(values.dropFirst())
  }

  private func readPatch(
    repoRoot: String,
    base: String,
    target: String,
    request: GitCapturedDiffRequest,
    stdoutLimit: Int? = nil
  ) async throws -> Data {
    try await run(
      repoRoot: repoRoot,
      arguments: Self.patchArguments(
        base: base, target: target, contextLines: request.contextLines, pathspecs: request.pathspecs),
      requestID: request.requestID,
      stdoutLimit: stdoutLimit ?? patchLimit,
      objectRead: false
    )
  }

  /// `git diff <base> [<target>] -- [<path>...]`; without a target git diffs the working tree.
  /// Paths are literal, so names with pathspec magic match only themselves.
  static func patchArguments(
    base: String, target: String?, contextLines: Int? = nil, pathspecs: [String] = []
  ) -> [String] {
    (pathspecs.isEmpty ? [] : ["--literal-pathspecs"]) + [
      "diff", "--no-ext-diff", "--no-textconv", "--no-color", "--full-index",
      "--find-renames", "--find-copies-harder", "--unified=\(max(0, contextLines ?? 3))",
      "--src-prefix=a/", "--dst-prefix=b/", base,
    ] + (target.map { [$0] } ?? []) + ["--"] + pathspecs
  }

  private func run(
    repoRoot: String,
    arguments: [String],
    requestID: GitRequestID,
    stdoutLimit: Int,
    objectRead: Bool
  ) async throws -> Data {
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: repoRoot, repositoryID: commandRunner.repositoryID(forRoot: repoRoot),
        arguments: arguments,
        timeout: timeout,
        requestID: requestID,
        stdoutLimit: stdoutLimit,
        stderrLimit: 65_536
      )
    )
    if Task.isCancelled || result.cancelled { throw GitCapturedDiffError.cancelled }
    if result.timedOut { throw GitCapturedDiffError.timeout }
    if result.exitCode == 127 { throw GitCapturedDiffError.gitUnavailable }
    if result.stdoutTruncated { throw GitCapturedDiffError.outputBound }
    guard result.succeeded else {
      throw objectRead
        ? GitCapturedDiffError.objectUnavailable
        : GitCapturedDiffError.commandFailure
    }
    return result.stdout
  }

  private func makeFileRail(files: [DiffFile], generation: Int) throws -> DiffFileRailSnapshot {
    do {
      let rows = try files.enumerated().map { index, file in
        guard let path = RepositoryRelativePath(rawValue: file.displayPath) else {
          throw GitCapturedDiffError.parseFailure
        }
        return try DiffFileRailRow(
          rowID: "captured:\(generation):\(index)",
          path: path,
          status: file.status,
          stagedState: .unstaged,
          additions: file.stats.additions,
          deletions: file.stats.deletions,
          isConflicted: file.status == .unmerged,
          isPending: false,
          contentState: file.fallback == nil ? .current : .fallback,
          stageActionID: nil,
          unstageActionID: nil
        )
      }
      return try DiffFileRailSnapshot(rows: rows)
    } catch let error as GitCapturedDiffError {
      throw error
    } catch {
      throw GitCapturedDiffError.invalidFileRail
    }
  }

  private func emptyTreeObjectID(for objectID: GitObjectID) -> String {
    if objectID.rawValue.count == 64 {
      return "6ef19b41225c5369f1c104d45d8d85efa9b057b53b14b4b9b939dd74decc5321"
    }
    return "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
  }

  private func fingerprint(_ source: GitCapturedDiffSource) -> String {
    var value: UInt64 = 14_695_981_039_346_656_037
    let prefix = sourceTag(source)
    for byte in (prefix + sourceIdentity(source)).utf8 {
      value ^= UInt64(byte)
      value &*= 1_099_511_628_211
    }
    return String(value, radix: 16)
  }

  private func sourceTag(_ source: GitCapturedDiffSource) -> String {
    switch source {
    case .commit:
      "commit:"
    case .stash:
      "stash:"
    case .branch:
      "branch:"
    }
  }

  private func sourceIdentity(_ source: GitCapturedDiffSource) -> String {
    switch source {
    case .commit(let objectID), .stash(let objectID): objectID.rawValue
    case .branch(let refs, let direct): "\(refs.base ?? "")\u{0}\(refs.against ?? "")\u{0}\(direct)"
    }
  }

  private static func isValidStashSelector(_ selector: String) -> Bool {
    guard selector.hasPrefix("stash@{"), selector.hasSuffix("}") else { return false }
    let digits = selector.dropFirst("stash@{".count).dropLast()
    guard !digits.isEmpty, digits.allSatisfy(\.isNumber), let index = Int(digits) else {
      return false
    }
    return String(index) == digits
  }
}
