import Foundation
import IbudoServices
import Testing

@Suite("GitHubCredentialResolverSwiftPMTests")
struct GitHubCredentialResolverSwiftPMTests {
  @Test(arguments: ["github.com", "company.ghe.com", "github.localhost"])
  func cloudTokenPrecedenceAndEmptyFallback(_ host: String) async throws {
    let values = [
      "GH_TOKEN": "preferred", "GITHUB_TOKEN": "secondary", "GH_ENTERPRISE_TOKEN": "wrong",
    ]
    #expect(
      GitHubCredentialResolver.environmentToken(host: host, environment: values) == "preferred")
    #expect(
      GitHubCredentialResolver.environmentToken(
        host: host, environment: ["GH_TOKEN": "", "GITHUB_TOKEN": "secondary"]) == "secondary")
    #expect(
      try await GitHubCredentialResolver().token(host: host, root: "/repo", environment: values)
        == "preferred")
  }

  @Test(arguments: ["git.example.test", "ghe.com", "github.com.attacker.test"])
  func enterpriseHostsUseOnlyEnterpriseVariables(_ host: String) {
    #expect(
      GitHubCredentialResolver.environmentToken(
        host: host,
        environment: ["GH_TOKEN": "wrong", "GH_ENTERPRISE_TOKEN": "enterprise"]) == "enterprise")
    #expect(
      GitHubCredentialResolver.environmentToken(host: host, environment: ["GH_TOKEN": "wrong"])
        == nil)
  }

  @Test func tokenWorksWithoutGHAndMissingLoginHasDistinctFailure() async throws {
    let resolver = GitHubCredentialResolver()
    #expect(
      try await resolver.token(
        host: "github.com", root: "/repo",
        environment: ["PATH": "/missing-tools", "GH_TOKEN": "fixture"]) == "fixture")
    await #expect(throws: GitHubHTTPFailure.credentialExecutableMissing) {
      try await resolver.token(
        host: "github.com", root: "/repo", environment: ["PATH": "/missing-tools"])
    }
  }

  @Test func credentialAdapterPreservesConfigAndNeverPutsTokenInArguments() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("gh")
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let executor = RecordingGitHubProcessExecutor(
      .init(stdout: Data("fixture-token\n".utf8), stderr: Data(), exitCode: 0, timedOut: false))
    let token = try await GitHubCredentialResolver(executor: executor).token(
      host: "github.com", root: "/repo",
      environment: [
        "PATH": directory.path, "HOME": "/custom-home", "GH_CONFIG_DIR": "/custom-gh",
        "XDG_CONFIG_HOME": "/custom-xdg", "GH_DEBUG": "api",
      ])
    #expect(token == "fixture-token")
    let invocation = try #require(await executor.invocations.first)
    #expect(invocation.arguments == ["auth", "token", "--hostname", "github.com"])
    #expect(invocation.environment["HOME"] == "/custom-home")
    #expect(invocation.environment["GH_CONFIG_DIR"] == "/custom-gh")
    #expect(invocation.environment["XDG_CONFIG_HOME"] == "/custom-xdg")
    #expect(invocation.environment["GH_DEBUG"] == nil)
    #expect(invocation.environment["GH_PROMPT_DISABLED"] == "1")
  }
}
