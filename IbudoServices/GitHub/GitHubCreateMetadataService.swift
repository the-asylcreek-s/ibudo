import Foundation
import IbudoCore

public struct GitHubCreateMetadataService: Sendable {
  private let commandRunner: GitHubCommandRunning
  private let timeout: TimeInterval

  public init(
    commandRunner: GitHubCommandRunning = GitHubProcessCommandRunner(),
    timeout: TimeInterval = 15
  ) {
    self.commandRunner = commandRunner
    self.timeout = timeout
  }

  public func search(
    repository: GitHubRepositoryID, field: GitHubCreateMetadataField, query: String
  ) async throws -> [GitHubCreateMetadataOption] {
    let parts = repository.nameWithOwner.split(separator: "/", maxSplits: 1).map(String.init)
    guard parts.count == 2 else { throw GitHubServiceError.repositoryUnresolved }
    let input = try requestInput(
      graphQL: graphQL(for: field), owner: parts[0], name: parts[1], query: query)
    let result = await commandRunner.run(
      GitHubCommandRequest(
        currentDirectory: "/",
        arguments: ["api", "graphql", "--hostname", repository.host, "--input", "-"],
        standardInput: input, timeout: timeout))
    try validate(result)

    do {
      switch field {
      case .reviewer:
        return try reviewerOptions(from: result.stdout, owner: parts[0])
      case .assignee:
        return try actorOptions(from: result.stdout)
      case .label:
        return try labelOptions(from: result.stdout)
      }
    } catch let error as GitHubServiceError {
      throw error
    } catch {
      throw GitHubServiceError.malformedOutput
    }
  }

  private func validate(_ result: GitHubCommandResult) throws {
    guard result.didStart else {
      if result.startFailure == .environmentUnavailable { throw GitHubServiceError.environmentUnavailable }
      if result.startFailure == .executableMissing { throw GitHubServiceError.executableMissing }
      throw GitHubServiceError.commandFailed
    }
    if result.cancelled { throw GitHubServiceError.cancelled }
    if result.timedOut { throw GitHubServiceError.timeout }
    if result.stdoutTruncated || result.stderrTruncated {
      throw GitHubServiceError.malformedOutput
    }
    guard result.exitCode == 0 else { throw GitHubServiceError.commandFailed }
  }

  private func requestInput(
    graphQL: String, owner: String, name: String, query: String
  ) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "query": graphQL,
      "variables": ["owner": owner, "name": name, "query": query],
    ])
  }

  private func graphQL(for field: GitHubCreateMetadataField) -> String {
    switch field {
    case .reviewer:
      return """
        query($owner:String!,$name:String!,$query:String) {
          viewer { login }
          repository(owner:$owner,name:$name) {
            collaborators(first:10,query:$query) { nodes { login name } }
            owner {
              __typename
              ... on Organization { teams(first:10,query:$query) { nodes { slug name } } }
            }
          }
        }
        """
    case .assignee:
      return """
        query($owner:String!,$name:String!,$query:String) {
          repository(owner:$owner,name:$name) {
            suggestedActors(first:10,query:$query,capabilities:CAN_BE_ASSIGNED) {
              nodes { __typename login ... on User { name } }
            }
          }
        }
        """
    case .label:
      return """
        query($owner:String!,$name:String!,$query:String) {
          repository(owner:$owner,name:$name) {
            labels(first:20,query:$query,orderBy:{field:NAME,direction:ASC}) { nodes { name } }
          }
        }
        """
    }
  }

  private func reviewerOptions(from data: Data, owner: String) throws
    -> [GitHubCreateMetadataOption]
  {
    let response = try JSONDecoder().decode(ReviewerResponse.self, from: data)
    guard let repository = response.data.repository else {
      throw GitHubServiceError.repositoryUnresolved
    }
    let viewer = response.data.viewer.login.lowercased()
    let collaborators: [GitHubCreateMetadataOption] =
      repository.collaborators.nodes.compactMap { actor in
        guard actor.login.lowercased() != viewer else { return nil }
        return GitHubCreateMetadataOption(
          value: actor.login, displayName: actor.name?.nonEmpty ?? actor.login)
      }
    let teams: [GitHubCreateMetadataOption] =
      repository.owner.teams?.nodes.map { team in
        let handle = "\(owner)/\(team.slug)"
        return GitHubCreateMetadataOption(
          value: handle, displayName: "\(team.name.nonEmpty ?? team.slug) (\(handle))")
      } ?? []
    return collaborators + teams
  }

  private func actorOptions(from data: Data) throws -> [GitHubCreateMetadataOption] {
    let response = try JSONDecoder().decode(ActorResponse.self, from: data)
    guard let repository = response.data.repository else {
      throw GitHubServiceError.repositoryUnresolved
    }
    return repository.suggestedActors.nodes.map { actor in
      GitHubCreateMetadataOption(
        value: actor.login, displayName: actor.name?.nonEmpty ?? actor.login)
    }
  }

  private func labelOptions(from data: Data) throws -> [GitHubCreateMetadataOption] {
    let response = try JSONDecoder().decode(LabelResponse.self, from: data)
    guard let repository = response.data.repository else {
      throw GitHubServiceError.repositoryUnresolved
    }
    return repository.labels.nodes.map {
      GitHubCreateMetadataOption(value: $0.name, displayName: $0.name)
    }
  }
}

private struct ReviewerResponse: Decodable {
  let data: DataValue

  struct DataValue: Decodable {
    let viewer: Actor
    let repository: Repository?
  }

  struct Repository: Decodable {
    let collaborators: Nodes<Actor>
    let owner: Owner
  }

  struct Owner: Decodable {
    let teams: Nodes<Team>?
  }
}

private struct ActorResponse: Decodable {
  let data: DataValue

  struct DataValue: Decodable { let repository: Repository? }
  struct Repository: Decodable { let suggestedActors: Nodes<Actor> }
}

private struct LabelResponse: Decodable {
  let data: DataValue

  struct DataValue: Decodable { let repository: Repository? }
  struct Repository: Decodable { let labels: Nodes<Label> }
}

private struct Nodes<Value: Decodable>: Decodable { let nodes: [Value] }
private struct Actor: Decodable {
  let login: String
  let name: String?
}
private struct Team: Decodable {
  let slug: String
  let name: String
}
private struct Label: Decodable { let name: String }

extension String {
  fileprivate var nonEmpty: String? { isEmpty ? nil : self }
}
