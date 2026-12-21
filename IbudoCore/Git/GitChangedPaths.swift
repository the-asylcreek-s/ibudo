import Foundation

/// The working tree files a refresh must re-read: everything, or the repository-relative paths a
/// watcher named. Any signal that cannot name its paths means `.all`.
public enum GitChangedPaths: Sendable, Hashable {
  case all
  case paths(Set<String>)

  public func union(_ other: Self) -> Self {
    switch (self, other) {
    case (.paths(let lhs), .paths(let rhs)): .paths(lhs.union(rhs))
    default: .all
    }
  }

  /// True for `path` itself, for anything under a changed directory, and for a submodule or
  /// untracked directory row above a changed file.
  public func contains(_ path: String) -> Bool {
    guard case .paths(let changed) = self else { return true }
    let path = Self.normalized(path)
    return changed.contains { changedPath in
      let changedPath = Self.normalized(changedPath)
      return path == changedPath || path.hasPrefix(changedPath + "/")
        || changedPath.hasPrefix(path + "/")
    }
  }

  /// Unicode-normalised, without the trailing slash git gives an untracked directory.
  static func normalized(_ path: String) -> String {
    let path = path.precomposedStringWithCanonicalMapping
    return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
  }
}

/// Which working tree changes a repository's consumers have seen, so each can re-read only the files
/// changed since it last read them. A reader notes `version` when it starts and re-reads when
/// `lastChange(of:)` is newer.
public struct GitContentChangeLog: Sendable, Codable, Equatable {
  /// Past this many distinct names the log stops naming files and treats the change as everything.
  static let maxNamedPaths = 512

  public private(set) var version = 0
  private var allVersion = 0
  private var named: [String: Int] = [:]

  public init() {}

  public mutating func record(_ changes: GitChangedPaths) {
    version += 1
    switch changes {
    case .all:
      allVersion = version
      named.removeAll()
    case .paths(let paths):
      for path in paths {
        named[GitChangedPaths.normalized(path)] = version
      }
      if named.count > Self.maxNamedPaths {
        allVersion = version
        named.removeAll()
      }
    }
  }

  /// The newest change that can have touched `path`: a change to everything, to the path, to a
  /// directory above it, or to a file under it (a submodule or untracked directory row).
  public func lastChange(of path: String) -> Int {
    var candidate = GitChangedPaths.normalized(path)
    let below = candidate + "/"
    var latest = named.reduce(allVersion) { $1.key.hasPrefix(below) ? max($0, $1.value) : $0 }
    while true {
      latest = max(latest, named[candidate] ?? 0)
      guard let slash = candidate.lastIndex(of: "/") else { return latest }
      candidate = String(candidate[..<slash])
    }
  }
}
