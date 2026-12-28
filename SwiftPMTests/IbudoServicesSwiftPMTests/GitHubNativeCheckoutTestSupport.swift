import Foundation
import IbudoCore
import IbudoServices

actor RecordingNativeCheckoutRunner: GitCommandRunning {
  private(set) var requests: [GitCommandRequest] = []
  let result: GitCommandResult
  let fetchedOID: String
  let existingOID: String?
  let worktree: String
  init(
    _ results: [GitCommandResult], fetchedOID: String = "0123456789012345678901234567890123456789",
    existingOID: String? = nil, worktree: String = ""
  ) {
    self.worktree = worktree
    result = results.first ?? .failed(exitCode: 1, stdout: Data(), stderr: Data())
    self.fetchedOID = fetchedOID
    self.existingOID = existingOID
  }
  func run(_ request: GitCommandRequest) -> GitCommandResult {
    requests.append(request)
    switch request.arguments.first {
    case "remote":
      if request.arguments.contains("get-url") {
        return .succeeded(stdout: Data("https://github.com/fork/widgets.git".utf8), stderr: Data())
      }
      return .succeeded(stdout: Data(), stderr: Data())
    case "ls-remote":
      return .succeeded(stdout: Data("https://github.com/fork/widgets.git".utf8), stderr: Data())
    case "fetch": return .succeeded(stdout: Data(), stderr: Data())
    case "for-each-ref": return .succeeded(stdout: Data(worktree.utf8), stderr: Data())
    case "rev-parse"
    where request.arguments.last == "FETCH_HEAD"
      || request.arguments.last?.hasPrefix("refs/remotes/") == true:
      return .succeeded(stdout: Data(fetchedOID.utf8), stderr: Data())
    case "rev-parse":
      if let existingOID { return .succeeded(stdout: Data(existingOID.utf8), stderr: Data()) }
      return .failed(exitCode: 1, stdout: Data(), stderr: Data())
    default: return result
    }
  }
}

actor LocalCheckoutGitHubRunner: GitCommandRunning {
  let repository: BranchMutationRepository
  let branch: String
  init(repository: BranchMutationRepository, branch: String) {
    self.repository = repository
    self.branch = branch
  }
  func run(_ request: GitCommandRequest) -> GitCommandResult {
    if request.arguments.first == "ls-remote" {
      return .succeeded(stdout: Data("/local-mirror".utf8), stderr: Data())
    }
    // The fixture supplies a fetched PR head while real Git owns working-tree changes.
    if request.arguments.first == "remote" || request.arguments.first == "fetch" {
      return .success()
    }
    if request.arguments.first == "rev-parse" || request.arguments.first == "show-ref" {
      return .succeeded(
        stdout: Data("0123456789012345678901234567890123456789".utf8), stderr: Data())
    }
    let result = repository.gitResult(["switch", branch])
    return .init(
      stdout: Data(result.stdout.utf8), stderr: Data(result.stderr.utf8), exitCode: result.status,
      commandSummary: "git", stderrPreview: result.stderr)
  }
}

extension GitCommandResult {
  static func success() -> Self { .succeeded(stdout: Data(), stderr: Data()) }
  static func failure(exitCode: Int32, stderr: String = "") -> Self {
    .failed(exitCode: exitCode, stdout: Data(), stderr: Data(stderr.utf8))
  }
}
