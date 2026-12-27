import Foundation
import IbudoCore
import IbudoServices

actor GitHubPresentationRefreshGitRunner: GitCommandRunning {
  let fullRef: String
  let objectID: GitObjectID
  private let address: String
  private let pushAddress: String
  private let forkAddress: String?
  private var requests = 0
  // The sheet starts several validations that park on the same command, so each keeps its own
  // continuation; a single slot would drop all but the last.
  private var refreshContinuations: [CheckedContinuation<Void, Never>] = []
  private var refreshIsPaused = true
  private var remoteListingContinuations: [CheckedContinuation<Void, Never>] = []
  private var remoteListingIsPaused: Bool

  init(
    fullRef: String, objectID: GitObjectID, pausesRemoteListing: Bool = false,
    address: String = "git@github.com:owner/repository.git", pushAddress: String? = nil,
    forkAddress: String? = nil
  ) {
    self.forkAddress = forkAddress
    self.address = address
    self.pushAddress = pushAddress ?? address
    self.fullRef = fullRef
    self.objectID = objectID
    remoteListingIsPaused = pausesRemoteListing
  }

  func refreshIsParked() -> Bool { !refreshContinuations.isEmpty }

  func waitUntilWaitingForRemoteListing(
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    try await waitForGitTest("remote listing to pause", file: file, line: line) {
      !remoteListingContinuations.isEmpty
    }
  }

  func resumeRemoteListing() {
    remoteListingIsPaused = false
    let waiters = remoteListingContinuations
    remoteListingContinuations.removeAll()
    for waiter in waiters { waiter.resume() }
  }

  func requestCount() -> Int { requests }

  func resumeRefresh() {
    refreshIsPaused = false
    let waiters = refreshContinuations
    refreshContinuations.removeAll()
    for waiter in waiters { waiter.resume() }
  }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    requests += 1
    if refreshIsPaused,
      request.arguments == [
        "rev-parse", "--verify", "refs/remotes/team/main^{commit}",
      ]
    {
      await withCheckedContinuation { refreshContinuations.append($0) }
    }
    if remoteListingIsPaused, request.arguments == ["remote"] {
      await withCheckedContinuation { remoteListingContinuations.append($0) }
    }
    switch request.arguments {
    case [
      "log", "-z", "--max-count=2", "--format=%s%x00%b",
      "\(String(repeating: "a", count: 40))..\(objectID.rawValue)",
    ]:
      return .succeeded(
        stdout: Data("Feature title\0Detailed body\0".utf8), stderr: Data())
    case ["remote"]:
      let remotes = forkAddress == nil ? "team" : "fork\nteam"
      return .succeeded(stdout: Data(remotes.utf8), stderr: Data())
    case ["remote", "get-url", "--", "fork"], ["remote", "get-url", "--push", "--all", "--", "fork"]:
      return .succeeded(stdout: Data((forkAddress ?? "").utf8), stderr: Data())
    case ["remote", "get-url", "--", "team"]:
      return .succeeded(stdout: Data(address.utf8), stderr: Data())
    case ["remote", "get-url", "--push", "--all", "--", "team"]:
      return .succeeded(stdout: Data(pushAddress.utf8), stderr: Data())
    case ["rev-parse", "--verify", "refs/remotes/team/main^{commit}"]:
      return .succeeded(
        stdout: Data(String(repeating: "a", count: 40).utf8), stderr: Data())
    case ["rev-parse", "--verify", "refs/heads/topic^{commit}"],
      ["rev-parse", "--verify", "refs/heads/topic"]:
      return .succeeded(stdout: Data(objectID.rawValue.utf8), stderr: Data())
    case [
      "rev-list", "--left-right", "--count",
      "refs/remotes/team/main...refs/heads/topic",
    ]:
      return .succeeded(stdout: Data("0 1".utf8), stderr: Data())
    case ["rev-parse", "--verify", "refs/remotes/team/topic"],
      ["rev-parse", "--verify", "refs/remotes/fork/topic"]:
      return .failed(exitCode: 128, stdout: Data(), stderr: Data())
    case ["symbolic-ref", "--quiet", "HEAD"]:
      return .succeeded(stdout: Data(fullRef.utf8), stderr: Data())
    case ["rev-parse", "--verify", "HEAD"]:
      return .succeeded(stdout: Data(objectID.rawValue.utf8), stderr: Data())
    case ["rev-parse", "--symbolic-full-name", "@{upstream}"]:
      return .failed(exitCode: 128, stdout: Data(), stderr: Data())
    case ["rev-parse", "--verify", "refs/remotes/team/main"]:
      return .succeeded(stdout: Data(objectID.rawValue.utf8), stderr: Data())
    default:
      return .failed(
        exitCode: 1, stdout: Data(),
        stderr: Data("unexpected \(request.arguments)".utf8))
    }
  }
}
