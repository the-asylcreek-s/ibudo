import Foundation
import IbudoCore

public enum GitParseFormat {
  public static let fieldSeparator = "\u{1F}"
  public static let recordSeparator = "\u{1E}"
  public static let historyPrettyFormat = "%H%x00%P%x00%an%x00%ae%x00%aI%x00%s"
  public static let stashPrettyFormat = "%gd%x00%H%x00%gs%x00%aI"
}

public enum GitStatusParser {
  public static func parseStatus(
    _ data: Data,
    repoRoot: String?
  ) -> Result<(branch: GitBranchSnapshot, workingTree: GitWorkingTreeSnapshot), GitContractError> {
    do {
      var state = try GitStatusParseState(data: data)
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
    maximumCount: Int = 50
  ) -> Result<[GitHistoryEntry], GitContractError> {
    guard let fields = nulFields(data, fieldsPerRecord: 6) else {
      return .failure(parseFailure(repoRoot: repoRoot, message: "History output is not valid UTF-8."))
    }
    guard !fields.isEmpty else {
      return .success([])
    }
    guard fields.count / 6 <= maximumCount else {
      return .failure(parseFailure(repoRoot: repoRoot, message: "History output exceeds its bound."))
    }

    var entries: [GitHistoryEntry] = []
    for offset in stride(from: 0, to: fields.count, by: 6) {
      let record = Array(fields[offset..<(offset + 6)])
      guard record[0].isEmpty == false, record[2].isEmpty == false else {
        return .failure(parseFailure(repoRoot: repoRoot, message: "History record is missing required fields."))
      }
      guard !containsReservedSeparator(record) else {
        return .failure(parseFailure(repoRoot: repoRoot, message: "History subject contains a reserved separator."))
      }
      guard let authoredAt = parseAuthoredAt(record[4]) else {
        return .failure(parseFailure(repoRoot: repoRoot, message: "History authored timestamp is malformed."))
      }
      guard let objectID = try? GitObjectID(record[0]) else {
        return .failure(parseFailure(repoRoot: repoRoot, message: "History object ID is malformed."))
      }

      entries.append(
        GitHistoryEntry(
          objectID: objectID,
          parents: record[1].split(separator: " ").map(String.init),
          shortHash: String(record[0].prefix(7)),
          authorName: record[2],
          authorEmail: record[3].isEmpty ? nil : record[3],
          authoredAt: authoredAt,
          subject: record[5]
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
    maximumCount: Int = 20
  ) -> Result<[GitStashEntry], GitContractError> {
    guard let fields = nulFields(data, fieldsPerRecord: 4) else {
      return .failure(parseFailure(repoRoot: repoRoot, message: "Stash output is not valid UTF-8."))
    }
    guard !fields.isEmpty else {
      return .success([])
    }
    guard fields.count / 4 <= maximumCount else {
      return .failure(parseFailure(repoRoot: repoRoot, message: "Stash output exceeds its bound."))
    }

    var entries: [GitStashEntry] = []
    for offset in stride(from: 0, to: fields.count, by: 4) {
      let record = Array(fields[offset..<(offset + 4)])
      guard !containsReservedSeparator(record) else {
        return .failure(parseFailure(repoRoot: repoRoot, message: "Stash subject contains a reserved separator."))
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

private func containsReservedSeparator(_ fields: [String]) -> Bool {
  fields.contains {
    $0.contains(GitParseFormat.fieldSeparator)
      || $0.contains(GitParseFormat.recordSeparator)
  }
}

private struct GitStatusParseState {
  let records: [String]
  var branchName: String?
  var branchOID: String?
  var upstreamName: String?
  var aheadCount = 0
  var behindCount = 0
  var detached = false
  var filesByPath: [String: GitChangedFile] = [:]
  var orderedPaths: [String] = []

  init(data: Data) throws {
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
      GitWorkingTreeSnapshot(statusBuckets: buckets, changedFiles: files)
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
    let bucket = staged != .none && unstaged != .none ? GitStatusBucket.partiallyStaged : right.bucket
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
    let fields = record.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false).map(String.init)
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
    let fields = record.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false).map(String.init)
    guard fields.count == 10, fields[0] == "2", fields[1].count == 2 else {
      throw GitStatusParseError("Rename status record is malformed.")
    }
    let staged = try changeState(fields[1].first!)
    let unstaged = try changeState(fields[1].last!)
    try validateRenameScore(fields[8], staged: staged, unstaged: unstaged)
    return changedFile(path: fields[9], oldPath: oldPath, staged: staged, unstaged: unstaged)
  }

  private func unmergedFile(_ record: String) throws -> GitChangedFile {
    let fields = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false).map(String.init)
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
    return GitChangedFile(path: String(record.dropFirst(2)), status: status, unstagedState: state, bucket: bucket)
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
