import Foundation
import IbudoCore

public struct ServerGitRepositoryFiles: GitRepositoryFiles {
  private let server: ServerGitService
  public init(server: ServerGitService) { self.server = server }

  public func stat(repositoryID: GitRepositoryID, path: String) async throws
    -> GitRepositoryFileInfo
  {
    let files = try await files(repositoryID)
    return try await files.stat(repositoryID: repositoryID, path: path)
  }
  public func read(repositoryID: GitRepositoryID, path: String, offset: Int64, maxBytes: Int)
    async throws -> Data
  {
    let files = try await files(repositoryID)
    return try await files.read(
      repositoryID: repositoryID, path: path, offset: offset, maxBytes: maxBytes)
  }
  public func markerExists(
    repositoryID: GitRepositoryID, marker: GitRemoteAdministrativeMarker,
    requestID: GitRequestID
  ) async throws -> Bool {
    let files = try await files(repositoryID)
    return try await files.markerExists(
      repositoryID: repositoryID, marker: marker, requestID: requestID)
  }
  private func files(_ repositoryID: GitRepositoryID) async throws -> GitRemoteRepositoryFiles {
    try await GitRemoteRepositoryFiles(server: server, binding: server.binding(for: repositoryID))
  }
}

extension ServerGitService {
  public func resolve(path: String) async -> GitRepositoryResolution {
    do {
      guard let binding = try await discover(path: path).first else {
        return .unavailable(
          error: GitContractError(
            code: .notARepository,
            diagnosticCode: "server_git_not_repository", retrySuitability: .retryable,
            message: "No Git repository was found."), originalPath: path)
      }
      return GitRepositoryResolution(
        repositoryID: binding.repositoryID,
        repoRoot: binding.repository.root, originalPath: path,
        availability: GitRepositoryAvailability(state: .available), error: nil)
    } catch {
      return .unavailable(
        error: GitContractError(
          code: .remoteGitUnavailable,
          diagnosticCode: "server_git_unavailable", retrySuitability: .retryAfterUserAction,
          message: "The owning Git server is unavailable."), originalPath: path)
    }
  }
}
