import Foundation
import IbudoCore
import Testing

@Suite("GitRepositoryIdentitySwiftPMTests")
struct GitRepositoryIdentitySwiftPMTests {
  @Test
  func sameNamedFoldersShowOnlyAsManyParentsAsTellThemApart() {
    let paths = ["/src/a/app", "/src/b/app", "/src/a/tools", "/old/x/api", "/new/x/api"]
    let names = paths.map { GitRepositoryPath.distinctName($0, among: paths) }

    #expect(names == ["a/app", "b/app", "tools", "old/x/api", "new/x/api"])
    #expect(GitRepositoryPath.distinctName("/a/app", among: ["/a/app", "/x/a/app"]) == "a/app")
  }

  @Test
  func endpointsSeparateSamePathsAndRoundTrip() throws {
    let first = try endpoint(address: "one.invalid")
    let second = try endpoint(address: "two.invalid")
    let identities = [
      GitRepositoryID(root: "/home/coder/project"),
      GitRepositoryID(root: "/home/coder/project", endpoint: first),
      GitRepositoryID(root: "/home/coder/project", endpoint: second),
    ]
    #expect(Set(identities).count == 3)
    for identity in identities {
      let data = try JSONEncoder().encode(identity)
      #expect(try JSONDecoder().decode(GitRepositoryID.self, from: data) == identity)
    }
  }

  @Test
  func owningInstallationSeparatesEqualRootsIncludingNestedSSH() throws {
    let root = "/home/coder/project"
    let repositories = [
      GitRepositoryID(serverCanonicalRoot: root),
      GitRepositoryID(root: root, endpoint: try endpoint()),
    ]
    for repository in repositories {
      let keys = ["viewer", "owner"].map {
        GitRepositoryKey(installationID: $0, repositoryID: repository)
      }
      #expect(Set(keys).count == 2)
    }
  }

  @Test
  func immutableLaunchDestinationSurvivesProfileEdits() throws {
    let profileID = UUID()
    let first = try endpoint(address: "one.invalid", profileID: profileID)
    let second = try endpoint(address: "two.invalid", profileID: profileID)
    #expect(first != second)
    #expect(Set([first, second]).count == 2)
    #expect(first == (try endpoint(address: "one.invalid", profileID: profileID)))
  }

  @Test
  func legacyIdentityAndOperationDecodeAsLocal() throws {
    let identity = try JSONDecoder().decode(
      GitRepositoryID.self, from: Data(#"{"root":"/workspace/project"}"#.utf8))
    #expect(identity.endpoint == .local)
    #expect(identity.root == "/workspace/project")
    let request = GitRefreshRequest(
      repoRoot: identity.root, requestID: GitRequestID("legacy"), refreshGeneration: 1)
    let data = try JSONEncoder().encode(request)
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    object.removeValue(forKey: "repositoryID")
    let legacy = try JSONDecoder().decode(
      GitRefreshRequest.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(legacy.repositoryID == identity)
  }

  @Test
  func localResolvesSymlinksWhileRemoteUsesOnlyLexicalPaths() throws {
    let parent = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Documents/ibudo-identity-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    let actual = parent.appendingPathComponent("actual")
    let alias = parent.appendingPathComponent("alias")
    try FileManager.default.createDirectory(at: actual, withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: actual)
    #expect(GitRepositoryID(root: alias.path).root == actual.path)
    let remote = GitRepositoryID(root: alias.path + "/./child/..", endpoint: try endpoint())
    #expect(remote.root == alias.path)
  }

  @Test
  func changesCopiesPreserveEndpointAndStableIdentity() throws {
    let identity = GitRepositoryID(root: "/workspace/project", endpoint: try endpoint())
    let context = DiffPaneContext(
      repoRoot: identity.root, repositoryID: identity,
      sourceWorkspaceID: WorkspaceID("workspace"), sourceWorkspaceTabID: WorkspaceTabID("tab"),
      sourcePaneContentID: PaneContentID("pane"))
    #expect(context.replacingSelectedFile("file.swift").repositoryID == identity)
    #expect(context.replacingFileRailState(.default).repositoryID == identity)
    let decoded = try JSONDecoder().decode(DiffPaneContext.self, from: JSONEncoder().encode(context))
    #expect(decoded.hasSameStableIdentity(as: context))
    let local = DiffPaneContext(
      repoRoot: identity.root, sourceWorkspaceID: WorkspaceID("workspace"),
      sourceWorkspaceTabID: WorkspaceTabID("tab"), sourcePaneContentID: PaneContentID("pane"))
    #expect(!context.hasSameStableIdentity(as: local))
  }

  private func endpoint(
    address: String = "host.invalid", profileID: UUID = UUID()
  ) throws -> GitRepositoryEndpoint {
    let profile = try SSHProfileEditableDraft(displayName: "test", address: address)
      .makeProfile(id: profileID, createdAt: .distantPast, updatedAt: .distantPast)
    return .ssh(try SSHPaneLaunchIdentity(profile: profile))
  }
}
