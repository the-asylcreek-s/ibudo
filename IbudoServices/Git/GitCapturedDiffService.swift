import Foundation
import IbudoCore

public final class GitCapturedDiffService: @unchecked Sendable {
  public static let defaultPatchLimit = 8_388_608
  public static let defaultStashListLimit = 20

  private let commandRunner: any GitCommandRunning
  private let parser: GitUnifiedPatchParser
  private let timeout: TimeInterval
  private let patchLimit: Int
  private let renderPolicy: DiffRenderPolicy

  public init(
    commandRunner: any GitCommandRunning = GitProcessCommandRunner(),
    parser: GitUnifiedPatchParser = GitUnifiedPatchParser(),
    timeout: TimeInterval = 10,
    patchLimit: Int = GitCapturedDiffService.defaultPatchLimit,
    renderPolicy: DiffRenderPolicy = GitChangesDiffService.defaultRenderPolicy
  ) {
    self.commandRunner = commandRunner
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
    let parents = try await validatedParents(
      repoRoot: request.repoRoot,
      objectID: request.source.objectID,
      requestID: request.requestID
    )
    let patch: Data
    switch request.source {
    case .commit(let objectID):
      let base = parents.first ?? emptyTreeObjectID(for: objectID)
      patch = try await readPatch(
        repoRoot: request.repoRoot,
        base: base,
        target: objectID.rawValue,
        requestID: request.requestID
      )
    case .stash(let objectID):
      guard parents.count == 2 || parents.count == 3 else {
        throw GitCapturedDiffError.objectUnavailable
      }
      var data = try await readPatch(
        repoRoot: request.repoRoot,
        base: parents[0],
        target: objectID.rawValue,
        requestID: request.requestID
      )
      if parents.count == 3 {
        let remainingLimit = max(0, patchLimit - data.count - (data.isEmpty ? 0 : 1))
        let untracked = try await readPatch(
          repoRoot: request.repoRoot,
          base: emptyTreeObjectID(for: objectID),
          target: parents[2],
          requestID: request.requestID,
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
    }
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
    let rail = try makeFileRail(files: parsed.files, generation: request.generation)
    let summary = DiffDocumentSummary(
      filesChanged: rail.rows.count,
      additions: parsed.files.reduce(0) { $0 + $1.stats.additions },
      deletions: parsed.files.reduce(0) { $0 + $1.stats.deletions }
    )
    let document = DiffDocument(
      documentID: request.documentID,
      sourceKey: "git-captured:\(fingerprint(request.source))",
      generation: request.generation,
      files: parsed.files,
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
      document: document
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
        "--max-count=\(Self.defaultStashListLimit)",
      ],
      requestID: requestID,
      stdoutLimit: 262_144,
      objectRead: false
    )
    switch GitStashParser.parseStash(
      output,
      repoRoot: canonicalRoot,
      maximumCount: Self.defaultStashListLimit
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
    requestID: GitRequestID,
    stdoutLimit: Int? = nil
  ) async throws -> Data {
    try await run(
      repoRoot: repoRoot,
      arguments: [
        "diff", "--no-ext-diff", "--no-textconv", "--no-color", "--full-index",
        "--find-renames", "--find-copies-harder", "--unified=3",
        "--src-prefix=a/", "--dst-prefix=b/", base, target, "--",
      ],
      requestID: requestID,
      stdoutLimit: stdoutLimit ?? patchLimit,
      objectRead: false
    )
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
    for byte in (prefix + source.objectID.rawValue).utf8 {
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
