import Foundation
import IbudoCore

public enum GitRepositoryResolvedPathKind: String, Sendable, Codable, Equatable, CaseIterable {
  case repositoryRoot = "repository_root"
  case directory
  case file
}

public struct GitRepositoryResolution: Sendable, Equatable {
  public let repositoryID: GitRepositoryID?
  public let repoRoot: String?
  public let originalPath: String?
  public let pathKind: GitRepositoryResolvedPathKind?
  public let availability: GitRepositoryAvailability
  public let error: GitContractError?

  public var unavailableReason: GitAvailabilityReason? {
    availability.reason
  }

  public init(
    repositoryID: GitRepositoryID?,
    repoRoot: String? = nil,
    originalPath: String? = nil,
    pathKind: GitRepositoryResolvedPathKind? = nil,
    availability: GitRepositoryAvailability,
    error: GitContractError?
  ) {
    self.repositoryID = repositoryID
    self.repoRoot = repoRoot
    self.originalPath = originalPath
    self.pathKind = pathKind
    self.availability = availability
    self.error = error
  }

  public static func resolved(
    root: String,
    originalPath: String? = nil,
    pathKind: GitRepositoryResolvedPathKind? = nil,
    endpoint: GitRepositoryEndpoint = .local
  ) -> GitRepositoryResolution {
    let identity = GitRepositoryID(root: root, endpoint: endpoint)
    let canonicalRoot = identity.root
    return GitRepositoryResolution(
      repositoryID: identity,
      repoRoot: canonicalRoot,
      originalPath: originalPath,
      pathKind: pathKind,
      availability: GitRepositoryAvailability(state: .available),
      error: nil
    )
  }

  public static func resolved(
    repositoryID: GitRepositoryID, originalPath: String? = nil,
    pathKind: GitRepositoryResolvedPathKind? = nil
  ) -> GitRepositoryResolution {
    GitRepositoryResolution(
      repositoryID: repositoryID, repoRoot: repositoryID.root,
      originalPath: originalPath, pathKind: pathKind,
      availability: GitRepositoryAvailability(state: .available), error: nil)
  }

  public static func unavailable(
    error: GitContractError,
    originalPath: String? = nil,
    pathKind: GitRepositoryResolvedPathKind? = nil
  ) -> GitRepositoryResolution {
    GitRepositoryResolution(
      repositoryID: nil,
      originalPath: originalPath,
      pathKind: pathKind,
      availability: GitRepositoryAvailability(
        state: .unavailable,
        reason: GitErrorClassifier.availabilityReason(for: error)
      ),
      error: error
    )
  }
}

public final class GitRepositoryResolver: @unchecked Sendable {
  private let commandRunner: GitCommandRunning
  private let fileManager: FileManager
  private let timeout: TimeInterval

  public init(
    commandRunner: GitCommandRunning = GitProcessCommandRunner(),
    fileManager: FileManager = .default,
    timeout: TimeInterval = 3
  ) {
    self.commandRunner = commandRunner
    self.fileManager = fileManager
    self.timeout = timeout
  }

  public func resolve(path originalPath: String, requestID: GitRequestID) async
    -> GitRepositoryResolution
  {
    if Self.isRemoteLike(originalPath) {
      return .unavailable(
        error: GitErrorClassifier.remoteGitUnavailable(originalPath: originalPath),
        originalPath: originalPath
      )
    }

    guard originalPath.hasPrefix("/") else {
      return .unavailable(
        error: GitErrorClassifier.pathNotAbsolute(originalPath: originalPath),
        originalPath: originalPath
      )
    }

    let inputURL = URL(fileURLWithPath: originalPath)
    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: inputURL.path, isDirectory: &isDirectory) else {
      return .unavailable(
        error: GitErrorClassifier.pathMissing(originalPath: originalPath),
        originalPath: originalPath
      )
    }

    let preliminaryPathKind: GitRepositoryResolvedPathKind =
      isDirectory.boolValue ? .directory : .file
    let candidateDirectory = candidateDirectory(for: inputURL, isDirectory: isDirectory.boolValue)
    let result = await commandRunner.run(
      GitCommandRequest(
        repoRoot: candidateDirectory.path,
        arguments: ["rev-parse", "--path-format=absolute", "--show-toplevel"],
        timeout: timeout,
        requestID: requestID
      )
    )

    guard result.succeeded, let root = Self.repositoryRoot(from: result.stdout) else {
      return .unavailable(
        error: GitErrorClassifier.resolutionFailure(
          originalPath: originalPath,
          candidateDirectory: candidateDirectory.path,
          result: result
        ),
        originalPath: originalPath,
        pathKind: preliminaryPathKind
      )
    }

    let canonicalRoot = Self.canonicalPath(root)
    return .resolved(
      root: canonicalRoot,
      originalPath: originalPath,
      pathKind: Self.resolvedPathKind(
        inputURL: inputURL,
        isDirectory: isDirectory.boolValue,
        repoRoot: canonicalRoot
      )
    )
  }

  private func candidateDirectory(for url: URL, isDirectory: Bool) -> URL {
    let directory = isDirectory ? url : url.deletingLastPathComponent()
    return directory.resolvingSymlinksInPath().standardizedFileURL
  }

  private static func repositoryRoot(from stdout: Data) -> String? {
    let output = String(data: stdout, encoding: .utf8)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard let output, output.isEmpty == false else {
      return nil
    }
    return output
  }

  private static func canonicalPath(_ path: String) -> String {
    GitRepositoryPath.canonicalRoot(path)
  }

  private static func resolvedPathKind(
    inputURL: URL,
    isDirectory: Bool,
    repoRoot: String
  ) -> GitRepositoryResolvedPathKind {
    if isDirectory == false {
      return .file
    }
    let inputPath = inputURL.resolvingSymlinksInPath().standardizedFileURL.path
    return inputPath == repoRoot ? .repositoryRoot : .directory
  }

  private static func isRemoteLike(_ path: String) -> Bool {
    if path.hasPrefix("ssh://") || path.hasPrefix("git://") || path.hasPrefix("https://") {
      return true
    }
    if path.hasPrefix("/") == false && path.contains(":") {
      return true
    }
    return false
  }
}
