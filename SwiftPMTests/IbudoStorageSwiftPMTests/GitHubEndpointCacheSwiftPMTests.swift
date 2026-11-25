import Foundation
import IbudoCore
import IbudoStorage
import Testing

@Suite("GitHubEndpointCacheSwiftPMTests")
struct GitHubEndpointCacheSwiftPMTests {
  @Test func samePathsOnDifferentEndpointsAndRevisionsHaveIsolatedCaches() throws {
    let store = GitHubCacheStore(database: try StorageTestFixture.migratedDatabase(), installationID: "owner", ttl: 60)
    let id = UUID()
    func remote(_ host: String, revision: Int) throws -> GitRepositoryID {
      let profile = try SSHProfile(id: id, profileRevision: UInt64(revision), displayName: "Remote",
        address: host, createdAt: .distantPast, updatedAt: .distantPast)
      return GitRepositoryID(root: "/repo", endpoint: .ssh(try .init(profile: profile)))
    }
    let first = try remote("one.test", revision: 1)
    let second = try remote("two.test", revision: 1)
    let revised = try remote("one.test", revision: 2)
    try store.saveQuery("first", for: .binding(localRepositoryID: first))
    #expect(try store.loadQuery(String.self, for: .binding(localRepositoryID: first))?.value == "first")
    for other in [second, revised, GitRepositoryID(root: "/repo")] {
      #expect(try store.loadQuery(String.self, for: .binding(localRepositoryID: other)) == nil)
    }
    #expect(GitHubCacheQueryKey.binding(localRepositoryRoot: "/repo")
      == GitHubCacheQueryKey.binding(localRepositoryID: GitRepositoryID(serverCanonicalRoot: "/repo")))
  }
}
