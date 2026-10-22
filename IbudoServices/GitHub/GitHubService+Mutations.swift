import Foundation
import IbudoCore

public struct GitHubAPICreateResult: Sendable {
  public let response: GitHubHTTPResult
  public let created: Bool
  public let metadataComplete: Bool
}

extension GitHubService {
  public func createPullRequest(
    repository: GitHubRepositoryID, base: String, head: String,
    title: String, body: Data, draft: Bool, metadata: GitHubCreatePullRequestMetadata = .empty
  ) async -> GitHubAPICreateResult {
    guard let text = String(data: body, encoding: .utf8) else {
      return .init(
        response: .init(outcome: .notDispatched, failure: .invalidRequest), created: false,
        metadataComplete: false)
    }
    let response = await sendMutation(
      repository: repository, path: "pulls", method: .post,
      payload: ["base": base, "head": head, "title": title, "body": text, "draft": draft])
    guard response.succeeded,
      let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
      let number = object["number"] as? Int, number > 0
    else { return .init(response: response, created: false, metadataComplete: false) }
    var complete = true
    var issue: [String: Any] = [:]
    if !metadata.assigneeLogins.isEmpty {
      var assignees = metadata.assigneeLogins
      if assignees.contains("@me") {
        let viewer = await executor.execute(
          GitHubHTTPRequest(host: repository.host, path: "user", timeout: timeout))
        if viewer.succeeded,
          let object = try? JSONSerialization.jsonObject(with: viewer.body) as? [String: Any],
          let login = object["login"] as? String, !login.isEmpty
        {
          assignees = assignees.map { $0 == "@me" ? login : $0 }
        } else {
          complete = false
          assignees.removeAll { $0 == "@me" }
        }
      }
      if !assignees.isEmpty { issue["assignees"] = assignees }
    }
    if !metadata.labelNames.isEmpty { issue["labels"] = metadata.labelNames }
    if !issue.isEmpty {
      let update = await sendMutation(
        repository: repository, path: "issues/\(number)", method: .patch, payload: issue)
      complete = complete && update.succeeded
    }
    if !metadata.reviewerHandles.isEmpty {
      let reviewers = metadata.reviewerHandles.filter { !$0.contains("/") }
      let owner = String(repository.nameWithOwner.split(separator: "/")[0])
      let teamHandles = metadata.reviewerHandles.filter { $0.contains("/") }
      let validTeams = teamHandles.filter {
        $0.split(separator: "/").first?.lowercased() == owner.lowercased()
      }
      if validTeams.count != teamHandles.count { complete = false }
      let teams = validTeams.map { String($0.split(separator: "/").last!) }
      if !reviewers.isEmpty || !teams.isEmpty {
        let update = await sendMutation(
          repository: repository, path: "pulls/\(number)/requested_reviewers",
          method: .post, payload: ["reviewers": reviewers, "team_reviewers": teams])
        complete = complete && update.succeeded
      }
    }
    return .init(response: response, created: true, metadataComplete: complete)
  }

  public func closePullRequest(_ id: GitHubPullRequestID) async -> GitHubHTTPResult {
    await sendMutation(
      repository: id.repositoryID, path: "pulls/\(id.number)", method: .patch,
      payload: ["state": "closed"])
  }

  public func mergePullRequest(
    _ id: GitHubPullRequestID, headObjectID: GitObjectID,
    authorization: GitHubMergeAuthorization
  ) async -> GitHubHTTPResult {
    let lookup = await executor.execute(
      GitHubHTTPRequest(
        host: id.repositoryID.host,
        path: "repos/\(id.repositoryID.nameWithOwner)/pulls/\(id.number)", timeout: timeout))
    guard lookup.succeeded,
      let object = try? JSONSerialization.jsonObject(with: lookup.body) as? [String: Any],
      let nodeID = object["node_id"] as? String, !nodeID.isEmpty
    else { return .init(outcome: .notDispatched, failure: lookup.failure ?? .invalidRequest) }
    let operation: String
    let inputType: String
    let method: GitHubMergeMethod
    switch authorization {
    case .ordinary(let selected):
      operation = "mergePullRequest"
      inputType = "MergePullRequestInput"
      method = selected
    case .queueRequired(let selected):
      operation = "enablePullRequestAutoMerge"
      inputType = "EnablePullRequestAutoMergeInput"
      method = selected
    }
    let mergeMethod: String
    switch method {
    case .mergeCommit: mergeMethod = "MERGE"
    case .squash: mergeMethod = "SQUASH"
    case .rebase: mergeMethod = "REBASE"
    }
    let payload: [String: Any] = [
      "query": "mutation($input:\(inputType)!){\(operation)(input:$input){pullRequest{id}}}",
      "variables": [
        "input": [
          "pullRequestId": nodeID, "expectedHeadOid": headObjectID.rawValue,
          "mergeMethod": mergeMethod,
        ]
      ],
    ]
    guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
      return .init(outcome: .notDispatched, failure: .invalidRequest)
    }
    return await executor.execute(
      GitHubHTTPRequest(
        host: id.repositoryID.host, path: "graphql",
        method: .post, semantics: .mutation, body: body, timeout: timeout))
  }

  public func deleteRemoteHead(repository: GitHubRepositoryID, fullRef: String) async
    -> GitHubHTTPResult
  {
    guard fullRef.hasPrefix("refs/heads/"), fullRef.count > "refs/heads/".count else {
      return .init(outcome: .notDispatched, failure: .invalidRequest)
    }
    let ref = String(fullRef.dropFirst("refs/".count))
    return await executor.execute(
      GitHubHTTPRequest(
        host: repository.host,
        path: endpoint(repository: repository, prefix: "git/refs", ref: ref), method: .delete,
        semantics: .mutation, timeout: timeout))
  }

  private func sendMutation(
    repository: GitHubRepositoryID, path: String, method: GitHubHTTPMethod,
    payload: [String: Any]
  ) async -> GitHubHTTPResult {
    guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
      return .init(outcome: .notDispatched, failure: .invalidRequest)
    }
    return await executor.execute(
      GitHubHTTPRequest(
        host: repository.host,
        path: "repos/\(repository.nameWithOwner)/\(path)", method: method, semantics: .mutation,
        body: body, timeout: timeout))
  }
}
