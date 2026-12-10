import Foundation
import IbudoCore
import IbudoServices
import Testing

struct GitRemoteURLReaderSwiftPMTests {
  @Test
  func redactionRemovesURLCredentials() {
    let cases: [(String, String)] = [
      ("https://user:secret@github.com/o/r.git", "https://github.com/o/r.git"),
      ("https://ghp_token@github.com/o/r.git", "https://github.com/o/r.git"),
      ("HTTP://user:p%40ss@host:8080/o/r", "HTTP://host:8080/o/r"),
      // A second `@` in the password still belongs to the userinfo.
      ("https://user:p@ss@host/o/r", "https://host/o/r"),
      // An `@` after the authority belongs to the path.
      ("https://host/o/r@v1", "https://host/o/r@v1"),
      ("https://host/o/r?next=a@b", "https://host/o/r?next=a@b"),
      ("https://github.com/o/r.git", "https://github.com/o/r.git"),
      // scp-style stays as it is; other schemes keep the user and lose only the password.
      ("git@github.com:o/r.git", "git@github.com:o/r.git"),
      ("ssh://git@github.com/o/r.git", "ssh://git@github.com/o/r.git"),
      ("ssh://user:token@host/o/r.git", "ssh://user@host/o/r.git"),
      ("git+ssh://user:p@ss@host/o/r", "git+ssh://user@host/o/r"),
      ("/srv/repos/r.git", "/srv/repos/r.git"),
    ]
    for (url, expected) in cases {
      #expect(GitRemoteURLReader.redactingUserinfo(url) == expected, "\(url)")
    }
  }

  @Test
  func readsTheRemoteThroughTheBoundRunnerAndRedactsIt() async throws {
    let runner = FakeRunner(stdout: "https://token@example.com/o/r.git\n")
    let id = GitRepositoryID(root: "/repo")

    let url = await GitRemoteURLReader(runner: runner)
      .read(remote: try GitRemoteName("origin"), repositoryID: id)

    #expect(url == "https://example.com/o/r.git")
    #expect(runner.requests.map(\.arguments) == [["remote", "get-url", "--", "origin"]])
    #expect(runner.requests.first?.repositoryID == id)
  }

  @Test
  func aFailedOrEmptyReadYieldsNoURL() async throws {
    let id = GitRepositoryID(root: "/repo")
    let origin = try GitRemoteName("origin")
    for runner in [
      FakeRunner(stdout: "", exitCode: 2), FakeRunner(stdout: "\n"),
      FakeRunner(stdout: "https://a/b", didStart: false),
    ] {
      #expect(await GitRemoteURLReader(runner: runner).read(remote: origin, repositoryID: id) == nil)
    }
  }
}

private final class FakeRunner: GitCommandRunning, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [GitCommandRequest] = []
  private let result: GitCommandResult

  init(stdout: String, exitCode: Int32 = 0, didStart: Bool = true) {
    result = GitCommandResult(
      stdout: Data(stdout.utf8), stderr: Data(), exitCode: exitCode, commandSummary: "git",
      didStart: didStart)
  }

  var requests: [GitCommandRequest] { lock.withLock { recorded } }

  func run(_ request: GitCommandRequest) async -> GitCommandResult {
    lock.withLock { recorded.append(request) }
    return result
  }
}
