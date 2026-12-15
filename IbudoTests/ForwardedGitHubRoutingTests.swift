import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class ForwardedGitHubRoutingTests: XCTestCase {
  func testSSHRepositoryUsesOnlyTheViewersSSHBackend() async throws {
    let profile = try SSHProfileEditableDraft(displayName: "fixture", address: "routing.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let id = GitRepositoryID(
      root: "/work/repo", endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)))
    let calls = await route(id)
    XCTAssertEqual(calls, ["ssh"])
  }

  func testLocalRepositoryUsesOnlyTheOwner() async {
    let calls = await route(GitRepositoryID(root: "/work/repo"))
    XCTAssertEqual(calls, ["owner"])
  }

  private func route(_ id: GitRepositoryID) async -> [String] {
    var calls: [String] = []
    _ = await ForwardedGitHubRuntime.routedBackend(
      repositoryID: id,
      owner: {
        calls.append("owner")
        return nil
      },
      ssh: {
        calls.append("ssh")
        return nil
      })
    return calls
  }
}
