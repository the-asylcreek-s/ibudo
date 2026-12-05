import Foundation
import IbudoCore

public enum LocalControlReadPayload: Equatable, Sendable {
  case gitStatus
  /// `scope` is a palette scope id; only `files` is accepted.
  case searchQuery(query: String, limit: Int, scope: String?)

  static func decode(
    from decoder: Decoder, intent: LocalControlIntent, address: LocalControlAddress?
  ) throws -> Self? {
    typealias Keys = LocalControlIntent.CodingKeys
    switch intent {
    case .endpoint(.gitStatus):
      let container = try decoder.container(keyedBy: Keys.self)
      let payload =
        try container.decodeIfPresent([String: LocalControlJSONValue].self, forKey: .payload) ?? [:]
      guard payload.isEmpty, address?.workspaceTab != nil, address?.pane == nil else {
        throw LocalControlRequestError(code: .invalidRequest)
      }
      return .gitStatus
    case .endpoint(.searchQuery):
      let container = try decoder.container(keyedBy: Keys.self)
      let payload = try container.decode([String: LocalControlJSONValue].self, forKey: .payload)
      guard address?.workspaceTab != nil, case .string(let query) = payload["query"],
        query.utf8.count <= 512,
        payload.keys.allSatisfy({ ["query", "limit", "scope"].contains($0) }),
        case .number(let limit) = payload["limit"] ?? .number(20),
        (1...50).contains(limit), let count = Int(exactly: limit)
      else {
        throw LocalControlRequestError(code: .invalidRequest)
      }
      var scope: String?
      if let value = payload["scope"] {
        guard case .string("files") = value else {
          throw LocalControlRequestError(code: .invalidRequest)
        }
        scope = "files"
      }
      return .searchQuery(query: query, limit: count, scope: scope)
    default:
      return nil
    }
  }
}

public enum LocalControlReadProjection {
  public static func gitUnavailable(reason: String) -> [String: LocalControlJSONValue] {
    ["available": .bool(false), "reason": .string(reason)]
  }

  public static func gitStatus(
    repositoryID: GitRepositoryID, branch: GitBranchSnapshot, workingTree: GitWorkingTreeSnapshot
  ) -> [String: LocalControlJSONValue] {
    let files = workingTree.changedFiles
    let staged = files.filter { $0.stagedState != .none && $0.stagedState != .conflicted }
    let unstaged = files.filter {
      $0.unstagedState != .none && $0.status != .untracked && $0.status != .ignored
        && $0.status != .conflicted
    }
    return [
      "available": .bool(true),
      "truncated": .bool(workingTree.isTruncated),
      "repo_root": .string(repositoryID.root),
      "repository_id": .string(repositoryID.root),
      "branch": optionalString(branch.currentName),
      "branch_full_ref_name": optionalString(branch.currentName.map { "refs/heads/" + $0 }),
      "upstream": optionalString(branch.isDetached ? nil : branch.upstreamName),
      "ahead": .number(Double(branch.isDetached ? 0 : branch.aheadCount)),
      "behind": .number(Double(branch.isDetached ? 0 : branch.behindCount)),
      "detached": .bool(branch.isDetached),
      "staged": .array(staged.map { file($0, status: $0.stagedState.rawValue) }),
      "unstaged": .array(unstaged.map { file($0, status: $0.unstagedState.rawValue) }),
      "untracked": .array(
        files.filter { $0.status == .untracked }.map { file($0, status: $0.status.rawValue) }),
      "conflicted": .array(
        files.filter { $0.status == .conflicted }.map { file($0, status: $0.status.rawValue) }),
    ]
  }

  public static func searchResults(
    _ rows: [RootSearchRow], registry: ActionRegistry,
    replayAddress: (ActionID) -> [String: LocalControlJSONValue]?
  ) -> [String: LocalControlJSONValue] {
    [
      "results": .array(
        rows.map { row in
          var result: [String: LocalControlJSONValue] = [
            "id": .string(row.id),
            "type": .string(row.kind.typeLabel),
            "title": .string(row.title),
            "subtitle": optionalString(row.subtitle),
          ]
          if let id = row.primaryAction.actionID, row.primaryAction.enabled,
            LocalControlActionAllowlist.allows(actionID: id, registry: registry),
            !LocalControlActionAllowlist.requiresConfirmation(actionID: id, registry: registry),
            let address = replayAddress(id)
          {
            result["request"] = .object([
              "address": .object(address),
              "kind": .string("action.run"),
              "action_id": .string(id.rawValue),
              "payload": .object((row.primaryAction.payload ?? [:]).mapValues(payloadValue)),
            ])
            result["enabled"] = .bool(true)
          } else {
            result["replayable"] = .bool(false)
          }
          return .object(result)
        })
    ]
  }

  private static func file(_ file: GitChangedFile, status: String) -> LocalControlJSONValue {
    var entry: [String: LocalControlJSONValue] = [
      "path": .string(file.path), "status": .string(status),
    ]
    if let oldPath = file.oldPath { entry["old_path"] = .string(oldPath) }
    return .object(entry)
  }

  private static func optionalString(_ value: String?) -> LocalControlJSONValue {
    value.map(LocalControlJSONValue.string) ?? .null
  }

  private static func payloadValue(_ value: ActionPayload) -> LocalControlJSONValue {
    switch value {
    case .string(let value): .string(value)
    case .number(let value): .number(value)
    case .bool(let value): .bool(value)
    case .null: .null
    }
  }
}
