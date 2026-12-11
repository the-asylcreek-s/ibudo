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

  public static func isAuthenticationFailure(_ result: GitCommandResult) -> Bool {
    let text = String(data: result.stderr, encoding: .utf8)?.lowercased() ?? ""
    return [
      "authentication failed", "could not read username", "permission denied",
      "terminal prompts disabled", "authentication required",
    ].contains(where: text.contains)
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
