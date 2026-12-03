import Foundation
import IbudoCore

/// A captured diff too large to read whole: each file's status, old path and counts, without hunks.
/// Files are `.unloaded`; a path-scoped read of the same comparison fills one in.
enum GitCapturedDiffListing {
  /// `git diff --raw --numstat -z <base> [<target>] --`, pairing renames and copies as the patch read does.
  /// One read, so a working-tree comparison can't change between the statuses and the counts.
  static func arguments(base: String, target: String?) -> [String] {
    ["diff", "--no-ext-diff", "--no-textconv", "--raw", "--numstat", "-z", "--find-renames",
     "--find-copies-harder", base] + (target.map { [$0] } ?? []) + ["--"]
  }

  private struct Entry {
    let status: DiffFileStatus
    let path: String
    let oldPath: String?
  }

  /// Git emits every raw record, then every numstat record, in the same order. Each pair must name the
  /// same paths; anything else, including truncated output, is a parse failure.
  static func files(_ output: Data, generation: Int) throws -> [DiffFile] {
    var fields = try fields(output)[...]
    func next() throws -> String {
      guard let field = fields.popFirst() else { throw GitCapturedDiffError.parseFailure }
      return field
    }
    var entries: [Entry] = []
    var stats: [(counts: DiffStats, path: String, oldPath: String?)] = []
    while let field = fields.popFirst() {
      if field.hasPrefix(":") {
        // `:<old mode> <new mode> <old id> <new id> <status>\0<path>\0`, plus `<new path>\0` for R and C.
        guard let letter = field.split(separator: " ").last?.first else { throw GitCapturedDiffError.parseFailure }
        let path = try next()
        if letter == "R" || letter == "C" {
          entries.append(Entry(status: letter == "R" ? .renamed : .copied, path: try next(), oldPath: path))
        } else {
          entries.append(Entry(status: status(letter), path: path, oldPath: nil))
        }
      } else {
        // `<add>\t<del>\t<path>\0`, or `<add>\t<del>\t\0<old>\0<new>\0`; binary counts are `-`.
        let parts = field.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw GitCapturedDiffError.parseFailure }
        let counts = DiffStats(additions: Int(parts[0]) ?? 0, deletions: Int(parts[1]) ?? 0)
        if parts[2].isEmpty {
          let oldPath = try next()
          stats.append((counts, try next(), oldPath))
        } else {
          stats.append((counts, String(parts[2]), nil))
        }
      }
    }
    guard entries.count == stats.count else { throw GitCapturedDiffError.parseFailure }
    return try zip(entries, stats).enumerated().map { index, pair in
      let (entry, counted) = pair
      guard counted.path == entry.path, counted.oldPath == entry.oldPath else { throw GitCapturedDiffError.parseFailure }
      return DiffFile(
        fileID: "captured:\(generation):listed:\(index)", displayPath: entry.path, oldDisplayPath: entry.oldPath,
        status: entry.status, stats: counted.counts, language: nil, isBinary: false, isGenerated: false,
        sizeClass: .renderable, sizeReasons: [], hunks: nil, fallback: nil, lane: .unstaged, loadState: .unloaded)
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
