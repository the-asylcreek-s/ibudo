import Foundation
import IbudoCore

extension GitHubEnvironmentScope.Snapshot {
  func inspect(host: String, remoteURL: String? = nil) async throws -> GitHubRemoteResult {
    let context = try await remoteContext()
    guard let remoteBackend else { throw GitHubHTTPFailure.environmentUnavailable }
    var request = GitHubRemoteRequest(method: .inspect)
    request.context = context
    request.host = host
    request.timeoutMS = 5_000
    let isSSH =
      remoteURL.map { $0.hasPrefix("ssh://") || (!$0.contains("://") && $0.contains("@")) } ?? false
    request.resolveSSH = isSSH
    if let remoteURL, isSSH {
      if let url = URLComponents(string: remoteURL), url.scheme == "ssh" {
        request.sshUser = url.user
        request.sshPort = url.port
      } else if let at = remoteURL.firstIndex(of: "@") {
        request.sshUser = String(remoteURL[..<at])
      }
    }
    let response = try await remoteBackend.perform(request)
    guard response.result.failure == nil, response.result.hostname != nil else {
      throw GitHubServiceError.repositoryUnresolved
    }
    return response.result
  }
}
