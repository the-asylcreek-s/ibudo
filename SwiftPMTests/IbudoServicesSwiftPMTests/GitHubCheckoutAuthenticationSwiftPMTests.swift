import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

@Suite("GitHubCheckoutAuthenticationSwiftPMTests")
struct GitHubCheckoutAuthenticationSwiftPMTests {
  @Test(arguments: [false, true])
  func selectedCredentialIsPrivateAndFetchScoped(storedLogin: Bool) async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/private")
    let base = CheckoutAuthenticationGitRecorder([
      .succeeded(stdout: Data("https://github.com/acme/private.git".utf8), stderr: Data()),
      .succeeded(stdout: Data(), stderr: Data()),
    ])
    let credentials = CheckoutFixtureCredential()
    let values = storedLogin ? [:] : ["GH_TOKEN": "fixture-token"]
    let runner = GitHubCheckoutEnvironmentGitRunner(
      base: base,
      environment: values.merging([
        "GIT_TRACE": "1", "GIT_TRACE_CURL": "1", "GIT_CURL_VERBOSE": "1",
      ]) { a, _ in a },
      repositories: [repository],
      credentialResolver: storedLogin ? credentials : GitHubCredentialResolver())
    let result = await GitHubEnvironmentScope.withRoot("/repo") {
      await runner.run(
        .init(
          repoRoot: "/repo",
          arguments: [
            "fetch", "--no-tags", "--", "https://github.com/acme/private.git", "refs/heads/topic",
          ],
          timeout: 5, requestID: GitRequestID("fetch")))
    }
    #expect(result.succeeded)
    let request = try #require(await base.requests.last)
    let environment = try #require(request.environmentSnapshot)
    #expect(environment["GIT_TRACE"] == nil)
    #expect(environment["GIT_TRACE_CURL"] == nil)
    #expect(environment["GIT_CURL_VERBOSE"] == nil)
    #expect(
      environment["GIT_CONFIG_KEY_0"] == "http.https://github.com/acme/private.git.extraHeader")
    #expect(environment["GIT_CONFIG_VALUE_0"] == "")
    #expect(
      environment["GIT_CONFIG_VALUE_1"] == "Authorization: Basic "
        + Data("x-access-token:fixture-token".utf8).base64EncodedString())
    #expect(environment["GIT_CONFIG_VALUE_2"] == "false")
    #expect(environment["GIT_CONFIG_KEY_3"] == "credential.helper")
    #expect(environment["GIT_CONFIG_VALUE_3"] == "")
    #expect(!request.arguments.joined().contains("fixture-token"))
    #expect(await credentials.calls == (storedLogin ? 1 : 0))
  }

  @Test func rewrittenUnrelatedHTTPSHostReceivesNeitherCredentialNorFetch() async throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/private")
    let base = CheckoutAuthenticationGitRecorder([
      .succeeded(stdout: Data("https://elsewhere.test/acme/private.git".utf8), stderr: Data())
    ])
    let credentials = CheckoutFixtureCredential()
    let runner = GitHubCheckoutEnvironmentGitRunner(
      base: base, environment: [:], repositories: [repository], credentialResolver: credentials)
    let result = await GitHubEnvironmentScope.withRoot("/repo") {
      await runner.run(
        .init(
          repoRoot: "/repo", arguments: ["fetch", "--", "origin", "refs/heads/topic"], timeout: 5,
          requestID: GitRequestID("fetch")))
    }
    #expect(!result.didStart)
    #expect(await credentials.calls == 0)
    #expect(await base.requests.map(\.arguments) == [["ls-remote", "--get-url", "--", "origin"]])
  }
}

private actor CheckoutFixtureCredential: GitHubCredentialResolving {
  var calls = 0
  func token(host: String, root: String, environment: [String: String]) -> String {
    calls += 1
    return "fixture-token"
  }
}

private actor CheckoutAuthenticationGitRecorder: GitCommandRunning {
  private(set) var requests: [GitCommandRequest] = []
  private var results: [GitCommandResult]
  init(_ results: [GitCommandResult]) { self.results = results }
  func run(_ request: GitCommandRequest) -> GitCommandResult {
    requests.append(request)
    return results.removeFirst()
  }
}
