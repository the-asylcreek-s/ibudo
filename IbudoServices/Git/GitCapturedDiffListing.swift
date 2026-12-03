import Foundation
import IbudoCore

/// A captured diff too large to read whole: each file's status, old path and counts, without hunks.
/// Files are `.unloaded`; a path-scoped read of the same comparison fills one in.
enum GitCapturedDiffListing {
  /// `git diff <format> -z <base> [<target>] --`, pairing renames and copies as the patch read does.
  static func arguments(format: String, base: String, target: String?) -> [String] {
    ["diff", "--no-ext-diff", "--no-textconv", format, "-z", "--find-renames", "--find-copies-harder", base]
      + (target.map { [$0] } ?? []) + ["--"]
  }

  static let formats = ["--name-status", "--numstat"]

  /// Git emits both formats in the same order; a mismatch is a parse failure.
  static func files(nameStatus: Data, numstat: Data, generation: Int) throws -> [DiffFile] {
    let entries = try parseNameStatus(nameStatus)
    let stats = try parseNumstat(numstat)
    guard entries.count == stats.count else { throw GitCapturedDiffError.parseFailure }
    return zip(entries, stats).enumerated().map { index, pair in
      DiffFile(
        fileID: "captured:\(generation):listed:\(index)", displayPath: pair.0.path,
        oldDisplayPath: pair.0.oldPath, status: pair.0.status, stats: pair.1, language: nil,
        isBinary: false, isGenerated: false, sizeClass: .renderable, sizeReasons: [], hunks: nil,
        fallback: nil, lane: .unstaged, loadState: .unloaded)
    }
  }

  private static func fields(_ data: Data) throws -> [String] {
    var fields = data.split(separator: 0, omittingEmptySubsequences: false)
    if fields.last?.isEmpty == true { fields.removeLast() }
    return try fields.map {
      guard let value = String(data: Data($0), encoding: .utf8) else { throw GitCapturedDiffError.parseFailure }
      return value
    }
  }

  /// `<status>\0<path>\0`, or `R<score>\0<old>\0<new>\0` for renames and copies.
  private static func parseNameStatus(_ data: Data) throws
    -> [(status: DiffFileStatus, path: String, oldPath: String?)]
  {
    let fields = try fields(data)
    var entries: [(DiffFileStatus, String, String?)] = []
    var index = 0
    while index < fields.count {
      guard let letter = fields[index].first, index + 1 < fields.count else {
        throw GitCapturedDiffError.parseFailure
      }
      if letter == "R" || letter == "C" {
        guard index + 2 < fields.count else { throw GitCapturedDiffError.parseFailure }
        entries.append((letter == "R" ? .renamed : .copied, fields[index + 2], fields[index + 1]))
        index += 3
      } else {
        entries.append((status(letter), fields[index + 1], nil))
        index += 2
      }
    }
    return entries
  }

  /// `<add>\t<del>\t<path>\0`, or `<add>\t<del>\t\0<old>\0<new>\0`; binary counts are `-`.
  private static func parseNumstat(_ data: Data) throws -> [DiffStats] {
    let fields = try fields(data)
    var stats: [DiffStats] = []
    var index = 0
    while index < fields.count {
      let parts = fields[index].split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
      guard parts.count == 3 else { throw GitCapturedDiffError.parseFailure }
      stats.append(DiffStats(additions: Int(parts[0]) ?? 0, deletions: Int(parts[1]) ?? 0))
      index += parts[2].isEmpty ? 3 : 1
    }
    return stats
  }

  private static func status(_ letter: Character) -> DiffFileStatus {
    switch letter {
    case "A": .added
    case "M": .modified
    case "D": .deleted
    case "T": .typeChanged
    case "U": .unmerged
    default: .unknown
    }
  }
}
