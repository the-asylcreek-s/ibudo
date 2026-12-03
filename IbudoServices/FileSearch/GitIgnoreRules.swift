import Foundation

// Matches git's ignore semantics for the file search scanner. The Go scanner has the same
// rules in RemoteHelpers/ibudo-remote/internal/remotefs/gitignore.go; both are tested against
// the cases in testdata/gitignore/cases.json, which `git ls-files -o --exclude-standard` produced.
//
// Not supported: case-insensitive matching (core.ignorecase), POSIX classes such as
// `[[:alpha:]]`, tracked files (the git index is not read), and a custom core.excludesFile.

/// Rules from one source (a `.gitignore`, `info/exclude`, or the global file). Patterns are
/// relative to the directory `baseDepth` components below the repository top.
struct GitIgnoreRuleSet: Sendable {
  let baseDepth: Int
  private let rules: [GitIgnoreRule]

  init(text: String, baseDepth: Int) {
    self.baseDepth = baseDepth
    rules = text.split(whereSeparator: \.isNewline).compactMap { GitIgnoreRule(line: Substring($0)) }
  }

  /// `true` when ignored, `false` when re-included by `!`, `nil` when no rule matches.
  /// The last matching rule wins.
  func decision(for path: ArraySlice<[UInt8]>, isDirectory: Bool) -> Bool? {
    rules.last { $0.matches(path, isDirectory: isDirectory) }.map { !$0.isNegated }
  }
}

/// The rule sources that apply to one directory, lowest priority first. Only entries inside a
/// git work tree have a stack; a nested repository starts a new one.
struct GitIgnoreStack: Sendable {
  private var sets: [GitIgnoreRuleSet]
  private var directory: [[UInt8]]

  /// Rules for the work tree whose top is `top`: global excludes, then `.git/info/exclude`.
  static func repository(
    at top: String, global: GitIgnoreRuleSet?, read: (String) -> String?
  ) -> GitIgnoreStack {
    var sets = [GitIgnoreRuleSet]()
    if let global { sets.append(global) }
    if let exclude = read(join(top, ".git/info/exclude")) {
      sets.append(GitIgnoreRuleSet(text: exclude, baseDepth: 0))
    }
    return GitIgnoreStack(sets: sets, directory: [])
  }

  /// The stack for `root` when it sits inside a work tree, including the `.gitignore` files of
  /// the directories above it. `nil` when no ancestor (or root itself) has a `.git`.
  /// `root`'s own `.gitignore` is not included; add it with `adding(gitignore:)`.
  static func containing(
    root: String, global: GitIgnoreRuleSet?, exists: (String) -> Bool, read: (String) -> String?
  ) -> GitIgnoreStack? {
    var top = root
    var names = [String]()
    while !exists(join(top, ".git")) {
      let parent = (top as NSString).deletingLastPathComponent
      guard !parent.isEmpty, parent != top else { return nil }
      names.append((top as NSString).lastPathComponent)
      top = parent
    }
    var stack = repository(at: top, global: global, read: read)
    var directory = top
    for name in names.reversed() {
      stack = stack.adding(gitignore: read(join(directory, ".gitignore"))).entering(name)
      directory = join(directory, name)
    }
    return stack
  }

  func adding(gitignore text: String?) -> GitIgnoreStack {
    guard let text else { return self }
    var copy = self
    copy.sets.append(GitIgnoreRuleSet(text: text, baseDepth: directory.count))
    return copy
  }

  func entering(_ name: String) -> GitIgnoreStack {
    var copy = self
    copy.directory.append(Array(name.utf8))
    return copy
  }

  func isIgnored(_ name: String, isDirectory: Bool) -> Bool {
    let path = directory + [Array(name.utf8)]
    for set in sets.reversed() {
      if let decision = set.decision(for: path.dropFirst(set.baseDepth), isDirectory: isDirectory) {
        return decision
      }
    }
    return false
  }

  private static func join(_ directory: String, _ name: String) -> String {
    (directory as NSString).appendingPathComponent(name)
  }
}

private struct GitIgnoreRule: Sendable {
  private enum Segment: Sendable {
    case anyDirectories
    case glob([UInt8])
  }

  let isNegated: Bool
  private let directoriesOnly: Bool
  private let segments: [Segment]

  init?(line: Substring) {
    var text = line
    while text.hasSuffix(" "), !text.hasSuffix("\\ ") { text.removeLast() }
    guard !text.isEmpty, !text.hasPrefix("#") else { return nil }
    let negated = text.hasPrefix("!")
    if negated { text.removeFirst() }
    let directoriesOnly = text.hasSuffix("/")
    if directoriesOnly { text.removeLast() }
    guard !text.isEmpty else { return nil }

    var parts = text.split(separator: "/", omittingEmptySubsequences: false)
    if parts.count == 1 {
      parts.insert("**", at: 0)  // no slash: matches at any depth
    } else if parts[0].isEmpty {
      parts.removeFirst()  // leading slash: anchored to the .gitignore's directory
    }
    isNegated = negated
    self.directoriesOnly = directoriesOnly
    segments = parts.map { $0 == "**" ? .anyDirectories : .glob(Array($0.utf8)) }
  }

  func matches(_ path: ArraySlice<[UInt8]>, isDirectory: Bool) -> Bool {
    (isDirectory || !directoriesOnly) && Self.match(segments[...], path)
  }

  private static func match(_ pattern: ArraySlice<Segment>, _ path: ArraySlice<[UInt8]>) -> Bool {
    guard let head = pattern.first else { return path.isEmpty }
    switch head {
    case .anyDirectories:
      let rest = pattern.dropFirst()
      if rest.isEmpty { return !path.isEmpty }  // a trailing `**` matches what is inside
      return (0...path.count).contains { match(rest, path.dropFirst($0)) }
    case .glob(let glob):
      guard let name = path.first, GitGlob.matches(glob, name) else { return false }
      return match(pattern.dropFirst(), path.dropFirst())
    }
  }
}

/// git's wildmatch for one path segment, byte by byte: `*`, `?`, `[...]` and `\` escapes.
private enum GitGlob {
  static func matches(_ pattern: [UInt8], _ text: [UInt8]) -> Bool {
    match(pattern, 0, text, 0)
  }

  private static func match(_ pattern: [UInt8], _ start: Int, _ text: [UInt8], _ from: Int) -> Bool {
    var index = start
    var position = from
    while index < pattern.count {
      let byte = pattern[index]
      if byte == UInt8(ascii: "*") {
        return (position...text.count).contains { match(pattern, index + 1, text, $0) }
      }
      guard position < text.count else { return false }
      if byte == UInt8(ascii: "?") {
        index += 1
      } else if byte == UInt8(ascii: "["), let (isMatch, end) = bracket(pattern, index, text[position]) {
        guard isMatch else { return false }
        index = end
      } else {
        var literal = byte
        if byte == UInt8(ascii: "\\"), index + 1 < pattern.count {
          index += 1
          literal = pattern[index]
        }
        guard text[position] == literal else { return false }
        index += 1
      }
      position += 1
    }
    return position == text.count
  }

  /// Whether `byte` is in the class starting at `start`, and the index after its `]`.
  /// `nil` when the class is unterminated, which makes `[` a literal.
  private static func bracket(_ pattern: [UInt8], _ start: Int, _ byte: UInt8) -> (Bool, Int)? {
    var index = start + 1
    let negated = index < pattern.count && (pattern[index] == UInt8(ascii: "!") || pattern[index] == UInt8(ascii: "^"))
    if negated { index += 1 }
    var matched = false
    var isFirst = true
    while index < pattern.count {
      if pattern[index] == UInt8(ascii: "]"), !isFirst { return (matched != negated, index + 1) }
      isFirst = false
      var low = pattern[index]
      if low == UInt8(ascii: "\\"), index + 1 < pattern.count {
        index += 1
        low = pattern[index]
      }
      var high = low
      if index + 2 < pattern.count, pattern[index + 1] == UInt8(ascii: "-"), pattern[index + 2] != UInt8(ascii: "]") {
        high = pattern[index + 2]
        index += 2
      }
      if low <= byte, byte <= high { matched = true }
      index += 1
    }
    return nil
  }
}
