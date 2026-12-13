import Foundation
import IbudoCore

public enum GitParseFormat {
  public static let fieldSeparator = "\u{1F}"
  public static let recordSeparator = "\u{1E}"
  public static let historyPrettyFormat = "%H%x00%P%x00%an%x00%ae%x00%aI%x00%s"
  public static let latestCommitPrettyFormat = historyPrettyFormat + "%x00%b"
  public static let stashPrettyFormat = "%gd%x00%H%x00%gs%x00%aI"
  /// Callers must run this with `LC_ALL=C`: `upstream:track` is translated by Git.
  public static let branchForEachRefFormat =
    "%(refname)%00%(objectname)%00%(upstream)%00%(HEAD)%00%(symref)%00%(worktreepath)%00"
    + "%(upstream:track,nobracket)%00"
  /// The branch list plus the configured upstream remote and ref of each branch, so a refresh reads
  /// the current branch's upstream identity without another Git call.
  public static let branchRefreshForEachRefFormat =
    branchForEachRefFormat + "%(upstream:remotename)%00%(upstream:remoteref)%00"
}

/// What `branch.<name>.remote` and `.merge` resolve to, by full ref name of the local branch.
public struct GitBranchUpstreamConfig: Sendable, Equatable {
  public let remoteName: String
  public let remoteRef: String
}

public struct GitBranchListing: Sendable {
  public let entries: [GitBranchEntry]
  /// Nil when the output carried no upstream config fields.
  public let upstreamConfigs: [String: GitBranchUpstreamConfig]?
}

public enum GitStatusParser {
  public static func parseStatus(
    _ data: Data,
    repoRoot: String?,
    truncated: Bool = false
  ) -> Result<(branch: GitBranchSnapshot, workingTree: GitWorkingTreeSnapshot), GitContractError> {
    do {
      // Trim before decoding in case the bound bisects a UTF-8 character.
      let records = truncated ? data.lastIndex(of: 0).map { data[...$0] } ?? Data() : data
      var state = try GitStatusParseState(data: records, truncated: truncated)
      return .success(try state.parse())
    } catch let error as GitContractError {
      return .failure(error)
    } catch {
      return .failure(
        GitErrorClassifier.parseFailure(
          repoRoot: repoRoot,
          operationFamily: .status,
          diagnosticCode: "git_status_parse_failed",
          message: String(describing: error)
        )
      )
    }
  }
}

public enum GitHistoryParser {
  public static func parseHistory(
    _ data: Data,
    repoRoot: String?,
    maximumCount: Int = 50,
    includesBody: Bool = false
  ) -> Result<[GitHistoryEntry], GitContractError> {
    let fieldsPerRecord = includesBody ? 7 : 6
    guard let fields = nulFields(data, fieldsPerRecord: fieldsPerRecord) else {
      return .failure(
        parseFailure(repoRoot: repoRoot, message: "History output is not valid UTF-8."))
    }
    guard !fields.isEmpty else {
      return .success([])
    }
    guard fields.count / fieldsPerRecord <= maximumCount else {
      return .failure(
        parseFailure(repoRoot: repoRoot, message: "History output exceeds its bound."))
    }

    var entries: [GitHistoryEntry] = []
    for offset in stride(from: 0, to: fields.count, by: fieldsPerRecord) {
      let record = Array(fields[offset..<(offset + fieldsPerRecord)])
      guard record[0].isEmpty == false, record[2].isEmpty == false else {
        return .failure(
          parseFailure(repoRoot: repoRoot, message: "History record is missing required fields."))
      }
      guard !containsReservedSeparator(record) else {
        return .failure(
          parseFailure(
            repoRoot: repoRoot, message: "History subject contains a reserved separator."))
      }
      guard let authoredAt = parseAuthoredAt(record[4]) else {
        return .failure(
          parseFailure(repoRoot: repoRoot, message: "History authored timestamp is malformed."))
      }
      guard let objectID = try? GitObjectID(record[0]) else {
        return .failure(
          parseFailure(repoRoot: repoRoot, message: "History object ID is malformed."))
      }

      entries.append(
        GitHistoryEntry(
          objectID: objectID,
          parents: record[1].split(separator: " ").map(String.init),
          shortHash: String(record[0].prefix(7)),
          authorName: record[2],
          authorEmail: record[3].isEmpty ? nil : record[3],
          authoredAt: authoredAt,
          subject: record[5],
          body: includesBody ? record[6].trimmingCharacters(in: .newlines).nilIfEmpty : nil
        )
      )
    }
    return .success(entries)
  }

  private static func parseFailure(repoRoot: String?, message: String) -> GitContractError {
    GitErrorClassifier.parseFailure(
      repoRoot: repoRoot,
      operationFamily: .history,
      diagnosticCode: "git_history_parse_failed",
      message: message
    )
  }

  private static func parseAuthoredAt(_ value: String) -> Date? {
    guard value.isEmpty == false else {
      return nil
    }
    return GitISO8601DateParser.date(from: value)
  }
}

public enum GitStashParser {
  public static func parseStash(
    _ data: Data,
    repoRoot: String?,
    maximumCount: Int? = nil
  ) -> Result<[GitStashEntry], GitContractError> {
    guard let fields = nulFields(data, fieldsPerRecord: 4) else {
      return .failure(parseFailure(repoRoot: repoRoot, message: "Stash output is not valid UTF-8."))
    }
    guard !fields.isEmpty else {
      return .success([])
    }
    if let maximumCount, fields.count / 4 > maximumCount {
      return .failure(parseFailure(repoRoot: repoRoot, message: "Stash output exceeds its bound."))
    }

    var entries: [GitStashEntry] = []
    for offset in stride(from: 0, to: fields.count, by: 4) {
      let record = Array(fields[offset..<(offset + 4)])
      guard !containsReservedSeparator(record) else {
        return .failure(
          parseFailure(repoRoot: repoRoot, message: "Stash subject contains a reserved separator."))
      }
      guard let index = stashIndex(from: record[0]) else {
        return .failure(parseFailure(repoRoot: repoRoot, message: "Stash ref is malformed."))
      }
      guard let objectID = try? GitObjectID(record[1]) else {
        return .failure(parseFailure(repoRoot: repoRoot, message: "Stash object ID is malformed."))
      }
      let createdAt: Date?
      if record[3].isEmpty {
        createdAt = nil
      } else if let date = GitISO8601DateParser.date(from: record[3]) {
        createdAt = date
      } else {
        return .failure(parseFailure(repoRoot: repoRoot, message: "Stash timestamp is malformed."))
      }
      entries.append(
        GitStashEntry(
          ref: record[0],
          index: index,
          objectID: objectID,
          subject: record[2],
          branchName: branchName(from: record[2]),
          createdAt: createdAt
        )
      )
    }
    return .success(entries)
  }

  private static func stashIndex(from ref: String) -> Int? {
    guard ref.hasPrefix("stash@{"), ref.hasSuffix("}") else {
      return nil
    }
    let digits = ref.dropFirst("stash@{".count).dropLast()
    guard !digits.isEmpty, digits.allSatisfy(\.isNumber),
      let index = Int(digits), String(index) == digits
    else {
      return nil
    }
    return index
  }

  private static func branchName(from subject: String) -> String? {
    let prefixes = ["WIP on ", "On "]
    guard let prefix = prefixes.first(where: subject.hasPrefix),
      let separator = subject.dropFirst(prefix.count).firstIndex(of: ":")
    else {
      return nil
    }
    let branch = subject.dropFirst(prefix.count)[..<separator]
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return branch.isEmpty ? nil : branch
  }

  private static func parseFailure(repoRoot: String?, message: String) -> GitContractError {
    GitErrorClassifier.parseFailure(
      repoRoot: repoRoot,
      operationFamily: .stash,
      diagnosticCode: "git_stash_parse_failed",
      message: message
    )
  }
}

public enum GitBranchParser {
  public static func parseBranches(
    _ data: Data,
    repoRoot: String?,
    configuredRemoteNames: [String] = [],
    maximumCount: Int = 10_000
  ) -> Result<[GitBranchEntry], GitContractError> {
    parseBranchListing(
      data, repoRoot: repoRoot, configuredRemoteNames: configuredRemoteNames,
      maximumCount: maximumCount
    ).map(\.entries)
  }

  public static func parseBranchListing(
    _ data: Data,
    repoRoot: String?,
    configuredRemoteNames: [String] = [],
    maximumCount: Int = 10_000
  ) -> Result<GitBranchListing, GitContractError> {
    guard data.isEmpty == false else {
      return .success(GitBranchListing(entries: [], upstreamConfigs: nil))
    }
    guard let records = records(from: data) else {
      return .failure(parseFailure(repoRoot: repoRoot, message: "Branch output is malformed."))
    }
    guard records.count <= maximumCount else {
      return .failure(parseFailure(repoRoot: repoRoot, message: "Branch output exceeds its bound."))
    }

    // `refs/remotes/<remote>/HEAD` is a symref to the remote's default branch.
    let remoteDefaults = Set(
      records.compactMap { record in
        record[0].hasPrefix("refs/remotes/") && record[4].hasPrefix("refs/remotes/")
          ? record[4] : nil
      })
    var entries: [GitBranchEntry] = []
    var configs: [String: GitBranchUpstreamConfig]? = records.allSatisfy { $0.count == 9 } ? [:] : nil
    for record in records {
      if configs != nil, record[0].hasPrefix("refs/heads/") {
        configs?[record[0]] = GitBranchUpstreamConfig(remoteName: record[7], remoteRef: record[8])
      }
      guard let objectID = try? GitObjectID(record[1]), record[3] == "*" || record[3] == " " else {
        return .failure(parseFailure(repoRoot: repoRoot, message: "Branch record is malformed."))
      }
      // Remote configuration can disappear before its tracking refs do. These
      // refs have no actionable remote identity and must not disable local branches.
      if record[0].hasPrefix("refs/remotes/"),
        !record[0].dropFirst("refs/remotes/".count).isEmpty,
        configuredRemoteNames.allSatisfy({ !record[0].hasPrefix("refs/remotes/\($0)/") })
      {
        continue
      }
      guard let identity = identity(
        for: record[0],
        configuredRemoteNames: configuredRemoteNames
      )
      else {
        return .failure(parseFailure(repoRoot: repoRoot, message: "Branch record is malformed."))
      }
      if identity.kind == .remoteTracking, record[4].isEmpty == false {
        continue
      }
      entries.append(
        GitBranchEntry(
          fullRefName: record[0],
          displayName: identity.displayName,
          kind: identity.kind,
          objectID: objectID,
          remoteName: identity.remoteName,
          upstreamFullRefName: record[2].nilIfEmpty,
          upstreamDisplayName: displayName(for: record[2]),
          upstreamTrack: record[2].isEmpty ? nil : upstreamTrack(record[6]),
          isCurrent: record[3] == "*",
          checkedOutWorktreePath: record[5].nilIfEmpty,
          isRemoteDefault: remoteDefaults.contains(record[0])
        )
      )
    }
    return .success(GitBranchListing(entries: entries, upstreamConfigs: configs))
  }

  /// Parses `%(upstream:track,nobracket)`: empty, `gone`, `ahead N`, `behind N` or `ahead N, behind M`.
  /// Unrecognised text yields nil so a future Git wording cannot fail the whole branch list.
  static func upstreamTrack(_ text: String) -> GitBranchUpstreamTrack? {
    switch text {
    case "":
      return .upToDate
    case "gone":
      return .gone
    default:
      break
    }
    var ahead: Int?
    var behind: Int?
    for part in text.split(separator: ",", omittingEmptySubsequences: false) {
      let words = part.split(separator: " ")
      guard words.count == 2, let count = Int(words[1]), count > 0 else { return nil }
      switch words[0] {
      case "ahead" where ahead == nil:
        ahead = count
      case "behind" where behind == nil:
        behind = count
      default:
        return nil
      }
    }
    switch (ahead, behind) {
    case (let ahead?, let behind?): return .diverged(ahead: ahead, behind: behind)
    case (let ahead?, nil): return .ahead(ahead)
    case (nil, let behind?): return .behind(behind)
    case (nil, nil): return nil
    }
  }

  private static func records(from data: Data) -> [[String]]? {
    var records: [[String]] = []
    var cursor = data.startIndex
    while cursor < data.endIndex {
      var fields: [String] = []
      // Seven fields, or nine when the refresh format adds the upstream remote and ref.
      var fieldCount = 7
      while fields.count < fieldCount {
        guard let separator = data[cursor...].firstIndex(of: 0),
          let field = String(data: data[cursor..<separator], encoding: .utf8)
        else {
          return nil
        }
        fields.append(field)
        cursor = data.index(after: separator)
        if fields.count == 7, cursor < data.endIndex, data[cursor] != 0x0A { fieldCount = 9 }
      }
      guard cursor < data.endIndex, data[cursor] == 0x0A else {
        return nil
      }
      cursor = data.index(after: cursor)
      records.append(fields)
    }
    return records
  }

  private static func identity(
    for fullRefName: String,
    configuredRemoteNames: [String]
  ) -> (displayName: String, kind: GitBranchKind, remoteName: String?)? {
    let localPrefix = "refs/heads/"
    if fullRefName.hasPrefix(localPrefix) {
      let name = String(fullRefName.dropFirst(localPrefix.count))
      return name.isEmpty ? nil : (name, .local, nil)
    }
    let remotePrefix = "refs/remotes/"
    guard fullRefName.hasPrefix(remotePrefix) else {
      return nil
    }
    let name = String(fullRefName.dropFirst(remotePrefix.count))
    guard let remoteIdentity = remoteIdentity(
      for: fullRefName,
      configuredRemoteNames: configuredRemoteNames
    ) else {
      return nil
    }
    return (name, .remoteTracking, remoteIdentity.remoteName)
  }

  public static func remoteIdentity(
    for fullRefName: String,
    configuredRemoteNames: [String]
  ) -> (remoteName: String, localName: String)? {
    let prefix = "refs/remotes/"
    guard fullRefName.hasPrefix(prefix) else {
      return nil
    }
    let name = String(fullRefName.dropFirst(prefix.count))
    let matches = Set(configuredRemoteNames).compactMap { remoteName -> String? in
      let remotePrefix = "\(remoteName)/"
      guard !remoteName.isEmpty, name.hasPrefix(remotePrefix) else {
        return nil
      }
      let localName = String(name.dropFirst(remotePrefix.count))
      return localName.isEmpty ? nil : remoteName
    }
    guard matches.count == 1, let remoteName = matches.first else {
      return nil
    }
    return (
      remoteName: remoteName,
      localName: String(name.dropFirst(remoteName.count + 1))
    )
  }

  private static func displayName(for fullRefName: String) -> String? {
    guard fullRefName.isEmpty == false else {
      return nil
    }
    for prefix in ["refs/heads/", "refs/remotes/"] where fullRefName.hasPrefix(prefix) {
      return String(fullRefName.dropFirst(prefix.count))
    }
    return fullRefName
  }

  private static func parseFailure(repoRoot: String?, message: String) -> GitContractError {
    GitErrorClassifier.parseFailure(
      repoRoot: repoRoot,
      operationFamily: .branch,
      diagnosticCode: "git_branch_parse_failed",
      message: message
    )
  }
}

private func nulFields(_ data: Data, fieldsPerRecord: Int) -> [String]? {
  guard !data.isEmpty else { return [] }
  guard data.last == 0, let string = String(data: data, encoding: .utf8) else {
    return nil
  }
  var fields = string.split(separator: "\0", omittingEmptySubsequences: false)
    .map(String.init)
  guard fields.last == "" else { return nil }
  fields.removeLast()
  guard fields.count.isMultiple(of: fieldsPerRecord) else { return nil }
  return fields
}

extension String {
  fileprivate var nilIfEmpty: String? {
    isEmpty ? nil : self
  }
}

private func containsReservedSeparator(_ fields: [String]) -> Bool {
  fields.contains {
    $0.contains(GitParseFormat.fieldSeparator)
      || $0.contains(GitParseFormat.recordSeparator)
  }
}

private struct GitStatusParseState {
  let records: [String]
  let truncated: Bool
  var branchName: String?
  var branchOID: String?
  var upstreamName: String?
  var aheadCount = 0
  var behindCount = 0
  var detached = false
  var filesByPath: [String: GitChangedFile] = [:]
  var orderedPaths: [String] = []

  init(data: Data, truncated: Bool) throws {
    self.truncated = truncated
    guard let string = String(data: data, encoding: .utf8) else {
      throw GitStatusParseError("Status output is not valid UTF-8.")
    }
    records = string.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
  }

  mutating func parse() throws -> (branch: GitBranchSnapshot, workingTree: GitWorkingTreeSnapshot) {
    var index = 0
    while index < records.count {
      let record = records[index]
      if record.hasPrefix("# ") {
        try parseHeader(record)
      } else if record.hasPrefix("1 ") {
        try upsert(ordinaryFile(record))
      } else if record.hasPrefix("2 ") {
        guard index + 1 < records.count else {
          if truncated { break }
          throw GitStatusParseError("Rename record is missing an old path.")
        }
        try upsert(renamedFile(record, oldPath: records[index + 1]))
        index += 1
      } else if record.hasPrefix("u ") {
        try upsert(unmergedFile(record))
      } else if record.hasPrefix("? ") {
        try upsert(pathOnlyFile(record, status: .untracked, state: .untracked, bucket: .untracked))
      } else if record.hasPrefix("! ") {
        try upsert(pathOnlyFile(record, status: .ignored, state: .ignored, bucket: .ignored))
      } else {
        throw GitStatusParseError("Unknown status record type.")
      }
      index += 1
    }

    let files = orderedPaths.compactMap { filesByPath[$0] }
    let buckets = GitStatusBucket.allCases.filter { bucket in
      files.contains { $0.bucket == bucket }
    }
    return (
      GitBranchSnapshot(
        currentName: detached ? nil : branchName,
        upstreamName: upstreamName,
        aheadCount: aheadCount,
        behindCount: behindCount,
        isDetached: detached,
        detachedHeadOID: detached ? branchOID : nil
      ),
      GitWorkingTreeSnapshot(statusBuckets: buckets, changedFiles: files, isTruncated: truncated)
    )
  }

  private mutating func parseHeader(_ record: String) throws {
    if record.hasPrefix("# branch.head ") {
      let value = String(record.dropFirst("# branch.head ".count))
      detached = value == "(detached)"
      branchName = detached ? nil : value
    } else if record.hasPrefix("# branch.oid ") {
      branchOID = String(record.dropFirst("# branch.oid ".count))
    } else if record.hasPrefix("# branch.upstream ") {
      upstreamName = String(record.dropFirst("# branch.upstream ".count))
    } else if record.hasPrefix("# branch.ab ") {
      let fields = record.split(separator: " ")
      guard fields.count == 4,
        fields[2].hasPrefix("+"),
        fields[3].hasPrefix("-"),
        let ahead = Int(fields[2].dropFirst()),
        let behind = Int(fields[3].dropFirst())
      else {
        throw GitStatusParseError("Branch ahead/behind header is malformed.")
      }
      aheadCount = ahead
      behindCount = behind
    }
  }

  private mutating func upsert(_ file: GitChangedFile) {
    if let existing = filesByPath[file.path] {
      filesByPath[file.path] = merge(existing, file)
      return
    }
    orderedPaths.append(file.path)
    filesByPath[file.path] = file
  }

  private func merge(_ left: GitChangedFile, _ right: GitChangedFile) -> GitChangedFile {
    let staged = left.stagedState == .none ? right.stagedState : left.stagedState
    let unstaged = left.unstagedState == .none ? right.unstagedState : left.unstagedState
    let bucket =
      staged != .none && unstaged != .none ? GitStatusBucket.partiallyStaged : right.bucket
    return GitChangedFile(
      path: left.path,
      oldPath: left.oldPath ?? right.oldPath,
      status: status(staged: staged, unstaged: unstaged, preferred: right.status),
      stagedState: staged,
      unstagedState: unstaged,
      bucket: bucket,
      conflict: left.conflict ?? right.conflict,
      additions: nil,
      deletions: nil
    )
  }

  private func ordinaryFile(_ record: String) throws -> GitChangedFile {
    let fields = record.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false).map(
      String.init)
    guard fields.count == 9, fields[0] == "1", fields[1].count == 2 else {
      throw GitStatusParseError("Ordinary status record is malformed.")
    }
    let staged = try changeState(fields[1].first!)
    let unstaged = try changeState(fields[1].last!)
    guard staged != .none || unstaged != .none else {
      throw GitStatusParseError("Ordinary status record has no changes.")
    }
    return changedFile(path: fields[8], oldPath: nil, staged: staged, unstaged: unstaged)
  }

  private func renamedFile(_ record: String, oldPath: String) throws -> GitChangedFile {
    let fields = record.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false).map(
      String.init)
    guard fields.count == 10, fields[0] == "2", fields[1].count == 2 else {
      throw GitStatusParseError("Rename status record is malformed.")
    }
    let staged = try changeState(fields[1].first!)
    let unstaged = try changeState(fields[1].last!)
    try validateRenameScore(fields[8], staged: staged, unstaged: unstaged)
    return changedFile(path: fields[9], oldPath: oldPath, staged: staged, unstaged: unstaged)
  }

  private func unmergedFile(_ record: String) throws -> GitChangedFile {
    let fields = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false).map(
      String.init)
    guard fields.count == 11, fields[0] == "u", fields[1].count == 2 else {
      throw GitStatusParseError("Unmerged status record is malformed.")
    }
    let kind = try conflictKind(fields[1])
    return GitChangedFile(
      path: fields[10],
      status: .conflicted,
      stagedState: .conflicted,
      unstagedState: .conflicted,
      bucket: .conflicted,
      conflict: GitFileConflict(kind: kind)
    )
  }

  private func pathOnlyFile(
    _ record: String,
    status: GitFileStatus,
    state: GitFileChangeState,
    bucket: GitStatusBucket
  ) throws -> GitChangedFile {
    guard record.count > 2 else {
      throw GitStatusParseError("Path-only status record is malformed.")
    }
    return GitChangedFile(
      path: String(record.dropFirst(2)), status: status, unstagedState: state, bucket: bucket)
  }

  private func changedFile(
    path: String,
    oldPath: String?,
    staged: GitFileChangeState,
    unstaged: GitFileChangeState
  ) -> GitChangedFile {
    GitChangedFile(
      path: path,
      oldPath: oldPath,
      status: status(staged: staged, unstaged: unstaged, preferred: nil),
      stagedState: staged,
      unstagedState: unstaged,
      bucket: bucket(staged: staged, unstaged: unstaged)
    )
  }

  private func bucket(staged: GitFileChangeState, unstaged: GitFileChangeState) -> GitStatusBucket {
    if staged != .none && unstaged != .none {
      return .partiallyStaged
    }
    if staged == .renamed || staged == .copied || unstaged == .renamed || unstaged == .copied {
      return .renamed
    }
    if staged == .deleted || unstaged == .deleted {
      return .deleted
    }
    if staged != .none {
      return .staged
    }
    return .unstaged
  }

  private func status(
    staged: GitFileChangeState,
    unstaged: GitFileChangeState,
    preferred: GitFileStatus?
  ) -> GitFileStatus {
    if let preferred {
      return preferred
    }
    let state = unstaged != .none ? unstaged : staged
    switch state {
    case .added:
      return .added
    case .modified, .none:
      return .modified
    case .deleted:
      return .deleted
    case .renamed:
      return .renamed
    case .copied:
      return .copied
    case .untracked:
      return .untracked
    case .ignored:
      return .ignored
    case .conflicted:
      return .conflicted
    }
  }

  private func changeState(_ code: Character) throws -> GitFileChangeState {
    switch code {
    case ".":
      return .none
    case "A":
      return .added
    case "M":
      return .modified
    case "D":
      return .deleted
    case "R":
      return .renamed
    case "C":
      return .copied
    case "U":
      return .conflicted
    default:
      throw GitStatusParseError("Unknown status change code.")
    }
  }

  private func validateRenameScore(
    _ score: String,
    staged: GitFileChangeState,
    unstaged: GitFileChangeState
  ) throws {
    guard let family = score.first else {
      throw GitStatusParseError("Rename score is malformed.")
    }
    let digits = score.dropFirst()
    guard digits.isEmpty == false, digits.allSatisfy(\.isNumber), Int(digits) != nil else {
      throw GitStatusParseError("Rename score is malformed.")
    }
    switch family {
    case "R" where staged == .renamed || unstaged == .renamed:
      return
    case "C" where staged == .copied || unstaged == .copied:
      return
    default:
      throw GitStatusParseError("Rename score does not match status.")
    }
  }

  private func conflictKind(_ xy: String) throws -> GitFileConflictKind {
    switch xy {
    case "AA":
      return .bothAdded
    case "DD":
      return .bothDeleted
    case "UU":
      return .bothModified
    case "DU":
      return .deletedByUs
    case "UD":
      return .deletedByThem
    case "AU":
      return .addedByUs
    case "UA":
      return .addedByThem
    default:
      throw GitStatusParseError("Unknown unmerged status code.")
    }
  }
}

private struct GitStatusParseError: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = description
  }
}

private enum GitISO8601DateParser {
  private static let format = Date.ISO8601FormatStyle()

  static func date(from value: String) -> Date? {
    try? format.parse(value)
  }
}
