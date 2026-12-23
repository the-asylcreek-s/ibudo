import Foundation
import IbudoCore
import IbudoServices
import Testing

@Suite("GitRepositoryDiscoverySwiftPMTests")
struct GitRepositoryDiscoverySwiftPMTests {
  @Test
  func directChildrenSortSelectAndExcludeGrandchildren() async throws {
    let fixture = try DiscoveryFixture()
    defer { fixture.remove() }
    try fixture.git("init", "zulu")
    try fixture.git("init", "alpha")
    try fixture.git("init", "nested/grandchild")
    let service = GitRepositoryDiscoveryService()
    let context = GitRepositoryDiscoveryContext(path: fixture.root.path)
    let first = try await service.discover(in: context, requestID: GitRequestID("first"))
    let alpha = GitRepositoryID(root: fixture.root.appendingPathComponent("alpha").path)
    let zulu = GitRepositoryID(root: fixture.root.appendingPathComponent("zulu").path)
    #expect(first.repositories == [alpha, zulu])
    #expect(first.selectedRepositoryID == alpha)
    let selection = GitRepositoryDiscoverySelection(context: context, repositoryID: zulu)
    let retained = try await service.discover(
      in: context, selection: selection, requestID: GitRequestID("retained"))
    #expect(retained.selectedRepositoryID == zulu)
    try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("zulu"))
    let removed = try await service.discover(
      in: context, selection: selection, requestID: GitRequestID("removed"))
    #expect(removed.selectedRepositoryID == alpha)
  }

  @Test(arguments: ["logical", "physical", "symlinked"])
  func childrenAreFoundWhicheverWayTheFolderIsSpelled(spelling: String) async throws {
    let fixture = try DiscoveryFixture()
    defer { fixture.remove() }
    try fixture.git("init", "folder/repo")
    let folder = fixture.root.appendingPathComponent("folder")
    let link = fixture.root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    // The temporary directory is itself behind the /var link to /private/var.
    let path =
      switch spelling {
      case "physical": "/private" + GitRepositoryPath.canonicalRoot(folder.path)
      case "symlinked": link.path
      default: folder.path
      }
    // A server path keeps its spelling; `init(path:)` would resolve it first.
    let result = try await GitRepositoryDiscoveryService().discover(
      in: GitRepositoryDiscoveryContext(serverPath: path), requestID: GitRequestID(spelling))
    let repo = GitRepositoryID(root: folder.appendingPathComponent("repo").path)
    #expect(result.repositories == [repo])
  }

  @Test
  func localDiscoveryOnlyConsidersChildrenWithAGitEntry() async throws {
    let fixture = try DiscoveryFixture()
    defer { fixture.remove() }
    let files = FileManager.default
    for index in 0..<20 {
      try files.createDirectory(
        at: fixture.root.appendingPathComponent("plain-\(index)"), withIntermediateDirectories: false)
    }
    try files.createDirectory(
      at: fixture.root.appendingPathComponent("with-git-file"), withIntermediateDirectories: false)
    try "gitdir: elsewhere\n".write(
      to: fixture.root.appendingPathComponent("with-git-file/.git"), atomically: true, encoding: .utf8)
    try fixture.git("init", "repo")
    let context = GitRepositoryDiscoveryContext(path: fixture.root.path)

    let children = try await GitLocalRepositoryDiscoveryBackend().directChildDirectories(in: context)
    #expect(Set(children.map { URL(fileURLWithPath: $0).lastPathComponent }) == ["repo", "with-git-file"])

    let result = try await GitRepositoryDiscoveryService().discover(
      in: context, requestID: GitRequestID("git-entry"))
    #expect(result.repositories == [GitRepositoryID(root: fixture.root.appendingPathComponent("repo").path)])
  }

  @Test
  func enclosingRepositoryWinsOverNestedRepositories() async throws {
    let fixture = try DiscoveryFixture()
    defer { fixture.remove() }
    try fixture.git("init", ".")
    try fixture.git("init", "child")
    try FileManager.default.createDirectory(
      at: fixture.root.appendingPathComponent("src"), withIntermediateDirectories: false)
    let result = try await GitRepositoryDiscoveryService().discover(
      in: GitRepositoryDiscoveryContext(path: fixture.root.appendingPathComponent("src").path),
      requestID: GitRequestID("enclosing"))
    #expect(result.repositories == [GitRepositoryID(root: fixture.root.path)])
  }

  @Test
  func worktreeGitFilesAreRecognizedAndAliasesDeduplicated() async throws {
    let fixture = try DiscoveryFixture()
    defer { fixture.remove() }
    try fixture.git("init", "main")
    try fixture.git("-C", "main", "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                    "commit", "--allow-empty", "-m", "initial")
    try fixture.git("-C", "main", "worktree", "add", "../linked", "-b", "linked")
    let main = fixture.root.appendingPathComponent("main")
    try FileManager.default.createSymbolicLink(
      at: fixture.root.appendingPathComponent("alias"), withDestinationURL: main)
    let result = try await GitRepositoryDiscoveryService().discover(
      in: GitRepositoryDiscoveryContext(path: fixture.root.path), requestID: GitRequestID("worktree"))
    #expect(result.repositories == [
      GitRepositoryID(root: fixture.root.appendingPathComponent("linked").path),
      GitRepositoryID(root: main.path),
    ])
    #expect(try String(contentsOf: fixture.root.appendingPathComponent("linked/.git"), encoding: .utf8)
      .hasPrefix("gitdir:"))
  }

  @Test
  func remoteBackendCannotReturnGrandchildrenOrOtherEndpoints() async throws {
    let profile = try SSHProfileEditableDraft(displayName: "remote", address: "remote.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let endpoint = GitRepositoryEndpoint.ssh(try SSHPaneLaunchIdentity(profile: profile))
    let context = GitRepositoryDiscoveryContext(path: "/projects", endpoint: endpoint)
    let backend = RemoteDiscoveryFixture(endpoint: endpoint)
    let service = GitRepositoryDiscoveryService(backend: backend)
    let stale = GitRepositoryDiscoverySelection(
      context: GitRepositoryDiscoveryContext(path: "/other", endpoint: endpoint),
      repositoryID: GitRepositoryID(root: "/projects/zulu", endpoint: endpoint))
    let result = try await service.discover(in: context, selection: stale, requestID: GitRequestID("remote"))
    #expect(result.repositories.map(\.root) == ["/projects/alpha", "/projects/zulu"])
    #expect(result.selectedRepositoryID?.root == "/projects/alpha")
    #expect(result.repositories.allSatisfy { $0.endpoint == endpoint })
  }
}

private struct RemoteDiscoveryFixture: GitRepositoryDiscoveryBackend {
  let endpoint: GitRepositoryEndpoint

  func resolve(path: String, endpoint: GitRepositoryEndpoint, requestID: GitRequestID) async
    -> GitRepositoryResolution
  {
    if path == "/projects" {
      return .unavailable(error: GitContractError(
        code: .notARepository, diagnosticCode: "not_repository", retrySuitability: .retryable,
        message: "Not a repository"))
    }
    return .resolved(root: path, endpoint: path.hasSuffix("wrong") ? .local : endpoint)
  }

  func directChildDirectories(in context: GitRepositoryDiscoveryContext) async throws -> [String] {
    ["/projects/zulu", "/projects/nested/grandchild", "/projects/alpha", "/projects/wrong", "/projects/alpha"]
  }
}

private struct DiscoveryFixture {
  let root: URL

  init() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-discovery-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  func remove() { try? FileManager.default.removeItem(at: root) }

  func git(_ arguments: String...) throws {
    let process = Process()
    process.executableURL = SwiftPMTestGitBinary.url
    process.arguments = ["-C", root.path] + arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
  }
}
