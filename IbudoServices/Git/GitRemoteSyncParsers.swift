import Foundation
import IbudoCore

public enum GitRemoteRefReadOutcome: Sendable, Equatable {
  case present(action: GitRemoteSyncAction, objectID: GitObjectID)
  case absent(action: GitRemoteSyncAction)
  case unreadable(action: GitRemoteSyncAction)
}

enum GitRemoteHeadSymref: Equatable {
  case branch(GitFullRef)
  /// The remote advertises no HEAD symref.
  case none
  case unreadable
}

public enum GitPushPorcelainOutcome: Sendable, Equatable {
  case updated
  case upToDate
  case rejected
  case nonFastForward
  case malformed
}

public struct GitPullContinuationObservation: Sendable, Equatable {
  public let mergeInProgress: Bool
  public let rebaseInProgress: Bool
  public let hasConflicts: Bool

  public init(mergeInProgress: Bool, rebaseInProgress: Bool, hasConflicts: Bool) {
    self.mergeInProgress = mergeInProgress
    self.rebaseInProgress = rebaseInProgress
    self.hasConflicts = hasConflicts
  }

  public var needsUserAction: Bool {
    mergeInProgress || rebaseInProgress || hasConflicts
  }
}

public enum GitRemoteSyncParser {
  public static let maximumOutputBytes = 65_536
  public static let maximumRecordCount = 1_000
  public static let maximumNameLength = 256
  public static let maximumRefLength = 1_024
  /// Activity keeps this much; the notice is shorter.
  static let maximumReasonLength = 2_000

  public static func isAuthenticationFailure(_ result: GitCommandResult) -> Bool {
    let text = String(data: result.stderr, encoding: .utf8)?.lowercased() ?? ""
    return [
      "authentication failed", "could not read username", "permission denied (",
      "terminal prompts disabled", "authentication required", "too many authentication failures",
    ].contains(where: text.contains)
  }

  /// Git signed in and then gave up on the push, so any sign-in error above is a hook's own.
  static func gaveUpAfterSigningIn(_ result: GitCommandResult) -> Bool {
    String(decoding: result.stderr, as: UTF8.self).split(whereSeparator: \.isNewline)
      .contains { $0.hasPrefix("error: failed to push some refs") }
  }

  /// Git never connected, so nothing was sent. Only the last error counts: a hook can print the
  /// same words about a server of its own before Git goes on.
  static func isUnreachable(_ result: GitCommandResult) -> Bool {
    let last = String(decoding: result.stderr, as: UTF8.self).lowercased()
      .split(whereSeparator: \.isNewline)
      .last {
        ["fatal:", "error:", "ssh:"].contains(where: $0.hasPrefix)
          && !$0.hasPrefix("fatal: could not read from remote repository")
      }
    guard let last else { return false }
    if last.hasPrefix("ssh: connect to host") || last.hasPrefix("ssh: could not resolve hostname") {
      return true
    }
    return last.hasPrefix("fatal: unable to access")
      && ["could not resolve host", "failed to connect to", "couldn't connect to server"]
        .contains(where: last.contains)
  }

  /// Why Git or the remote refused, in their own words.
  static func failureReason(_ result: GitCommandResult) -> String? {
    var lines = String(decoding: result.stderr, as: UTF8.self).split(whereSeparator: \.isNewline)
      .filter { !$0.allSatisfy(\.isWhitespace) }
    // Over SSH this line only follows the real reason, which has no prefix of its own.
    if let generic = lines.firstIndex(where: { $0.hasPrefix("fatal: Could not read from remote repository") }),
      generic > 0
    {
      lines = Array(lines[..<generic])
    }
    func texts(after prefix: String) -> [String] {
      lines.filter { $0.hasPrefix(prefix) }
        .map { $0.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces) }
        .map { $0.hasPrefix("error: ") ? String($0.dropFirst("error: ".count)) : $0 }
        .filter { !$0.isEmpty && !$0.hasPrefix("failed to push some refs") }
    }
    let reasons = [
      texts(after: "remote:"), texts(after: "fatal:"),
      blockedFiles(lines) ?? texts(after: "error:"),
    ]
    let reason = reasons.first { !$0.isEmpty }?.joined(separator: " ")
      ?? refusedRefReason(result) ?? lastPlainLine(lines) ?? lastHookOutput(result)
    return reason.map {
      SensitiveDataRedaction().sanitizeActivityContext($0, maxLength: maximumReasonLength)
    }
  }

  /// The remotes a `fetch --all` could not fetch.
  static func unfetchedRemotes(_ result: GitCommandResult) -> [String] {
    // A parallel fetch prints the line without "error: ".
    String(decoding: result.stderr, as: UTF8.self).split(whereSeparator: \.isNewline)
      .map { $0.hasPrefix("error: ") ? $0.dropFirst("error: ".count) : $0 }
      .filter { $0.hasPrefix("could not fetch ") }
      .compactMap { $0.dropFirst("could not fetch ".count).split(separator: " ").first }
      .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
  }

  /// A pull that would overwrite local files names them, and says what to do, below its error.
  private static func blockedFiles(_ lines: [Substring]) -> [String]? {
    var reasons: [String] = []
    // "would be overwritten" or "would lose": a hook's own errors can end in a colon too.
    for (index, line) in lines.enumerated()
    where line.hasPrefix("error: ") && line.contains(" would ") && line.hasSuffix(":") {
      let below = lines[(index + 1)...].prefix { line in
        !["error:", "Aborting", "Merge with strategy"].contains { line.hasPrefix($0) }
      }
      let isFile = { (line: Substring) in line.first?.isWhitespace == true }
      let files = below.filter(isFile).map { $0.trimmingCharacters(in: .whitespaces) }
      guard !files.isEmpty else { continue }
      let named = "\(line.dropFirst("error: ".count)) \(files.joined(separator: ", "))."
      reasons.append(([named] + below.filter { !isFile($0) }.map(String.init)).joined(separator: " "))
    }
    return reasons.isEmpty ? nil : reasons
  }

  /// What a local hook or SSH printed without a prefix.
  private static func lastPlainLine(_ lines: [Substring]) -> String? {
    lines.last { !$0.hasPrefix("error: failed to push some refs") && !$0.hasPrefix("hint:") }
      .map { $0.hasPrefix("ERROR: ") ? String($0.dropFirst("ERROR: ".count)) : String($0) }
  }

  /// Git passes a hook's standard output through beside its own porcelain lines.
  private static func lastHookOutput(_ result: GitCommandResult) -> String? {
    String(decoding: result.stdout, as: UTF8.self).split(whereSeparator: \.isNewline)
      .last {
        !$0.allSatisfy(\.isWhitespace) && !$0.contains("\t") && !$0.hasPrefix("To ") && $0 != "Done"
      }
      .map(String.init)
  }

  /// The text in brackets on a refused ref, such as `pre-receive hook declined`.
  private static func refusedRefReason(_ result: GitCommandResult) -> String? {
    let refused = String(decoding: result.stdout, as: UTF8.self)
      .split(whereSeparator: \.isNewline).first { $0.hasPrefix("!\t") }
    guard let refused, refused.hasSuffix(")"), let open = refused.lastIndex(of: "(") else { return nil }
    return String(refused[refused.index(after: open)...].dropLast())
  }

  public static func remoteRefObservation(
    result: GitCommandResult,
    action: GitRemoteSyncAction,
    expectedRef: GitFullRef
  ) -> GitRemoteRefReadOutcome {
    guard result.succeeded, !result.stdoutTruncated,
      result.stdout.count <= maximumOutputBytes,
      expectedRef.rawValue.utf8.count <= maximumRefLength,
      let output = String(data: result.stdout, encoding: .utf8)
    else { return .unreadable(action: action) }
    guard result.stdout.isEmpty || !output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return .unreadable(action: action) }
    let lines = output.split(whereSeparator: \.isNewline)
    guard lines.count <= maximumRecordCount else { return .unreadable(action: action) }
    if lines.isEmpty { return .absent(action: action) }
    guard lines.count == 1 else { return .unreadable(action: action) }
    let fields = lines[0].split(separator: "\t", omittingEmptySubsequences: false)
    guard fields.count == 2,
      fields[1] == Substring(expectedRef.rawValue),
      let objectID = try? GitObjectID(String(fields[0]))
    else { return .unreadable(action: action) }
    return .present(action: action, objectID: objectID)
  }

  /// Reads the branch a remote's HEAD points at from `ls-remote --symref -- <remote> HEAD`.
  static func remoteHeadSymref(result: GitCommandResult) -> GitRemoteHeadSymref {
    guard result.succeeded, !result.stdoutTruncated,
      result.stdout.count <= maximumOutputBytes,
      let output = String(data: result.stdout, encoding: .utf8)
    else { return .unreadable }
    let lines = output.split(whereSeparator: \.isNewline)
    guard lines.count <= maximumRecordCount else { return .unreadable }
    // A non-bare remote with a detached HEAD can also print `ref: …\trefs/remotes/origin/HEAD`.
    for line in lines where line.hasPrefix("ref: ") && line.hasSuffix("\tHEAD") {
      let fields = line.dropFirst("ref: ".count).split(separator: "\t", omittingEmptySubsequences: false)
      guard fields.count == 2, fields[1] == "HEAD", fields[0].utf8.count <= maximumRefLength,
        let target = try? GitFullRef(String(fields[0]))
      else { return .unreadable }
      return .branch(target)
    }
    return .none
  }

  public static func pushPorcelain(
    _ data: Data,
    source: GitFullRef,
    destination: GitFullRef
  ) -> GitPushPorcelainOutcome {
    guard data.count <= maximumOutputBytes,
      source.rawValue.utf8.count <= maximumRefLength,
      destination.rawValue.utf8.count <= maximumRefLength,
      let output = String(data: data, encoding: .utf8)
    else { return .malformed }
    let lines = output.split(whereSeparator: \.isNewline)
    guard lines.count <= maximumRecordCount else { return .malformed }
    let exact = "\(source.rawValue):\(destination.rawValue)"
    var matches: [(flag: Character, summary: Substring)] = []
    for line in lines {
      let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
      guard fields.count >= 2, fields[1] == Substring(exact) else { continue }
      guard fields.count == 3, fields[0].count == 1,
        let flag = fields[0].first, ["=", " ", "+", "*", "!"].contains(flag),
        !fields[2].isEmpty, fields[2].utf8.count <= maximumRefLength
      else { return .malformed }
      matches.append((flag, fields[2]))
    }
    guard matches.count == 1, let match = matches.first else { return .malformed }
    switch match.flag {
    case "=": return .upToDate
    case " ", "+", "*": return .updated
    case "!":
      switch match.summary {
      case "[rejected] (non-fast-forward)", "[rejected] (fetch first)":
        return .nonFastForward
      default:
        return .rejected
      }
    default: return .malformed
    }
  }

  static func configuredRemoteNames(_ data: Data) -> [GitRemoteName]? {
    guard data.count <= maximumOutputBytes,
      let output = String(data: data, encoding: .utf8)
    else { return nil }
    let names = output.split(whereSeparator: \.isNewline).map(String.init)
    guard names.count <= maximumRecordCount,
      names.allSatisfy({ !$0.isEmpty && $0.utf8.count <= maximumNameLength })
    else { return nil }
    return Array(Set(names)).sorted().compactMap { try? GitRemoteName($0) }
  }

  static func upstream(_ data: Data) -> (
    localRef: GitFullRef, localObjectID: GitObjectID, trackingRef: GitFullRef?,
    remoteName: GitRemoteName?, remoteRef: GitFullRef?
  )? {
    guard data.count <= maximumOutputBytes else { return nil }
    let record = data.last == 0x0A ? Data(data.dropLast()) : data
    guard record.last == 0,
      let output = String(data: record, encoding: .utf8)
    else { return nil }
    var fields = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
    guard fields.last == "" else { return nil }
    fields.removeLast()
    guard fields.count == 5,
      fields.allSatisfy({ $0.utf8.count <= maximumRefLength }),
      let localRef = try? GitFullRef(fields[0]),
      let localObjectID = try? GitObjectID(fields[1])
    else { return nil }
    let upstreamFields = fields[2...4]
    if upstreamFields.allSatisfy(\.isEmpty) {
      return (localRef, localObjectID, nil, nil, nil)
    }
    guard upstreamFields.allSatisfy({ !$0.isEmpty }),
      let trackingRef = try? GitFullRef(fields[2]),
      fields[3].utf8.count <= maximumNameLength,
      let remoteName = try? GitRemoteName(fields[3]),
      let remoteRef = try? GitFullRef(fields[4])
    else { return nil }
    return (localRef, localObjectID, trackingRef, remoteName, remoteRef)
  }
}
