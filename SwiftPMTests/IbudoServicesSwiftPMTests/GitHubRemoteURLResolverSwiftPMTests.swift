import Foundation
import IbudoCore
@testable import IbudoServices
import Testing

struct GitHubRemoteURLResolverSwiftPMTests {
  @Test(arguments: ["git@github-work:owner/repo.git", "ssh://git@github-work:2222/owner/repo.git"])
  func translatesAliasWithoutConnecting(remote: String) async throws {
    let process = AliasSSHProcess()
    let result = try await GitHubRemoteURLResolver(executor: process).resolve(
      remote, root: "/repo", environment: ["PATH": "/usr/bin"])
    let expected = try GitHubRepositoryID(host: "github.com", nameWithOwner: "owner/repo")
    #expect(result == expected)
    let invocation = try #require(await process.invocations.first)
    #expect(invocation.arguments.first == "-G")
    #expect(invocation.arguments.suffix(2) == ["--", "github-work"])
    #expect(invocation.arguments.contains("git"))
    #expect(invocation.arguments.contains("2222") == remote.contains("2222"))
  }

  @Test(arguments: ["", "rel", ":rel"])
  func ignoresEmptyAndRelativePathEntries(path: String) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("rel"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for directory in [root, root.appendingPathComponent("rel")] {
      let ssh = directory.appendingPathComponent("ssh")
      try Data("#!/bin/sh\nexit 0\n".utf8).write(to: ssh)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ssh.path)
    }
    let process = AliasSSHProcess()
    await #expect(throws: GitHubServiceError.repositoryUnresolved) {
      try await GitHubRemoteURLResolver(executor: process).resolve(
        "git@github-work:owner/repo.git", root: root.path, environment: ["PATH": path])
    }
    #expect(await process.invocations.isEmpty)
  }
}

private actor AliasSSHProcess: GitProcessExecuting {
  var invocations: [GitProcessInvocation] = []
  func run(_ invocation: GitProcessInvocation) async -> GitProcessExecutionResult {
    invocations.append(invocation)
    return .init(
      stdout: Data("hostname github.com\n".utf8), stderr: Data(), exitCode: 0, timedOut: false)
  }
}
