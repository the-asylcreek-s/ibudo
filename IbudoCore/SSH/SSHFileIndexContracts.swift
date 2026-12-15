import Foundation

/// One request for a remote folder's file index, served by the SSH helper through the owning
/// server: `open` takes the snapshot, `page` reads a page of it, `refresh` brings a held index up to
/// date from a cursor, and `changes` waits for the next change of a folder the helper watches (the
/// open reply's `watching`). A folder the helper cannot watch is refreshed when the client wants it
/// current.
public enum SSHFileIndexRequest: Sendable, Equatable {
  case open(root: String)
  case page(root: String, token: String, page: Int)
  case refresh(root: String, indexGeneration: String, cursor: UInt64)
  case changes(root: String, indexGeneration: String, cursor: UInt64)

  public var root: String {
    switch self {
    case .open(let root), .page(let root, _, _), .refresh(let root, _, _), .changes(let root, _, _):
      root
    }
  }
}

/// A snapshot record: the path below the folder, its kind, size and modification time.
public struct SSHFileIndexRecord: Decodable, Sendable, Equatable {
  public let p: String
  public let k: String
  public let s: Int
  public let m: Double?

  public init(p: String, k: String, s: Int = 0, m: Double? = nil) {
    self.p = p
    self.k = k
    self.s = s
    self.m = m
  }
}

public struct SSHFileIndexOpened: Decodable, Sendable, Equatable {
  public let generation: String
  public let cursor: UInt64
  /// Names the snapshot's pages; empty when the folder holds nothing.
  public let token: String
  public let pages: Int
  public let total: Int
  public let limited: [FileSearchLimitReason]
  public let skipped: Int
  public let depth: Int
  public let elapsed: Int
  /// The helper keeps the index current from a watch: follow it with `changes`. Absent from a helper
  /// that does not watch, and false for a folder it could not watch.
  public let watching: Bool

  public init(
    generation: String, cursor: UInt64, token: String, pages: Int, total: Int,
    limited: [FileSearchLimitReason] = [], skipped: Int = 0, depth: Int = 0, elapsed: Int = 0,
    watching: Bool = false
  ) {
    self.generation = generation
    self.cursor = cursor
    self.token = token
    self.pages = pages
    self.total = total
    self.limited = limited
    self.skipped = skipped
    self.depth = depth
    self.elapsed = elapsed
    self.watching = watching
  }

  private enum CodingKeys: String, CodingKey {
    case generation, cursor, token, pages, total, limited, skipped, depth, elapsed, watching
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    generation = try values.decode(String.self, forKey: .generation)
    cursor = try values.decode(UInt64.self, forKey: .cursor)
    token = try values.decode(String.self, forKey: .token)
    pages = try values.decode(Int.self, forKey: .pages)
    total = try values.decode(Int.self, forKey: .total)
    limited = try values.decode([FileSearchLimitReason].self, forKey: .limited)
    skipped = try values.decode(Int.self, forKey: .skipped)
    depth = try values.decode(Int.self, forKey: .depth)
    elapsed = try values.decode(Int.self, forKey: .elapsed)
    watching = try values.decodeIfPresent(Bool.self, forKey: .watching) ?? false
  }
}

/// What changed after a cursor, from `refresh` or `changes`. `reset` says the index cannot be continued from
/// it: open it again.
public struct SSHFileIndexChanges: Decodable, Sendable, Equatable {
  public let generation: String
  public let cursor: UInt64
  public let reset: Bool
  public let upserts: [SSHFileIndexRecord]
  public let removes: [String]
  public let limited: [FileSearchLimitReason]

  public init(
    generation: String, cursor: UInt64, reset: Bool = false, upserts: [SSHFileIndexRecord] = [],
    removes: [String] = [], limited: [FileSearchLimitReason] = []
  ) {
    self.generation = generation
    self.cursor = cursor
    self.reset = reset
    self.upserts = upserts
    self.removes = removes
    self.limited = limited
  }
}

public enum SSHFileIndexResponse: Sendable, Equatable {
  case opened(SSHFileIndexOpened)
  case page([SSHFileIndexRecord])
  case refreshed(SSHFileIndexChanges)
}
