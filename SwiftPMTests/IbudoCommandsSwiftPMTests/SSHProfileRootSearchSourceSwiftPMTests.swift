import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct SSHProfileRootSearchSourceSwiftPMTests {
  @Test
  func profileBecomesDirectConnectRowWithExactCopyAndPayloadIdentity() throws {
    let profile = try Self.profile()

    let row = try #require(
      SSHProfileRootSearchSource(profiles: [profile]).rows(context: .empty).first
    )

    #expect(row.id == "ssh-profile:\(profile.id.uuidString)")
    #expect(row.kind == .ssh)
    #expect(row.title == "Connect to #Production")
    #expect(row.subtitle == "deploy@prod.example.com")
    #expect(row.typeLabel == "SSH")
    #expect(row.actionID == nil)
    #expect(row.primaryAction.title == "Connect")
    #expect(row.primaryAction.actionID == "ssh.connect_profile")
    #expect(
      row.primaryAction.payload == [
        "profile_id": .string(profile.id.uuidString),
        "expected_revision": .string(String(profile.profileRevision)),
      ])
    #expect(row.secondaryActions.map(\.actionID) == ["ssh.edit_profile", "ssh.delete_profile"])
    #expect(row.secondaryActions.map(\.enabled) == [true, true])
    #expect(
      row.secondaryActions[1].payload == [
        "profile_id": .string(profile.id.uuidString),
        "expected_revision": .string(String(profile.profileRevision)),
      ])

    let refused = try #require(
      SSHProfileRootSearchSource(
        profiles: [profile],
        connectRefusal: ActionUnavailable(reason: "Offline.", diagnosticCode: "x"),
        editRefusal: ActionUnavailable(reason: "Update the server.", diagnosticCode: "y"),
        deleteRefusal: ActionUnavailable(reason: "Update the server.", diagnosticCode: "y")
      ).rows(context: .empty).first)
    #expect(refused.primaryAction.enabled == false)
    #expect(refused.primaryAction.unavailableReason == "Offline.")
    #expect(refused.secondaryActions.map(\.enabled) == [false, false])
    #expect(refused.secondaryActions.map(\.unavailableReason) == ["Update the server.", "Update the server."])
  }

  @Test
  func subtitleOmitsUsernameAndUsesStoredPort() throws {
    let row = try #require(
      SSHProfileRootSearchSource(
        profiles: [try Self.profile(username: nil, port: 2222)]
      ).rows(context: .empty).first
    )

    #expect(row.subtitle == "prod.example.com:2222")
  }

  @Test
  func rowsMatchAllProfileSearchFieldsWithoutHiddenActionMatches() throws {
    let profile = try Self.profile(
      displayName: "Production",
      address: "prod.example.com",
      username: "deploy",
      port: 2222,
      importedAlias: "prod-alias",
      tags: ["critical", "europe"]
    )
    let rows = SSHProfileRootSearchSource(profiles: [profile]).rows(context: .empty)
    let engine = RootSearchEngine()

    for query in ["Production", "deploy", "prod.example.com", "2222", "prod-alias", "critical", "europe"] {
      #expect(Self.ids(engine.search(RootSearchQuery(query), rows: rows, usage: [:], context: .empty, limit: 10)) == [
        "ssh-profile:\(profile.id.uuidString)"
      ])
    }
    for query in ["ssh.connect_profile"] {
      #expect(Self.ids(engine.search(RootSearchQuery(query), rows: rows, usage: [:], context: .empty, limit: 10)).isEmpty)
    }
  }

  @Test
  func wildcardImportedAliasDoesNotBecomeSearchableWhilePortStillDoes() throws {
    let profile = try Self.profile(port: 2200, importedAlias: "prod-*")
    let rows = SSHProfileRootSearchSource(profiles: [profile]).rows(context: .empty)
    let engine = RootSearchEngine()

    #expect(
      Self.ids(
        engine.search(RootSearchQuery("prod-*"), rows: rows, usage: [:], context: .empty, limit: 10)
      ).isEmpty
    )
    #expect(
      Self.ids(
        engine.search(RootSearchQuery("2200"), rows: rows, usage: [:], context: .empty, limit: 10)
      ) == ["ssh-profile:\(profile.id.uuidString)"]
    )
  }

  private static func ids(_ result: RootSearchResult) -> [String] {
    result.sections.flatMap(\.rows).map(\.id)
  }

  private static func profile(
    displayName: String = "Production",
    address: String = "prod.example.com",
    username: String? = "deploy",
    port: UInt16? = nil,
    importedAlias: String? = nil,
    tags: [String] = []
  ) throws -> SSHProfile {
    let provenance = try importedAlias.map {
      try SSHProfileSourceProvenance(
        sourceID: "openssh-config",
        hostSelector: $0,
        declaration: try SSHSourceSpan(sourceID: "openssh-config", startLine: 1, endLine: 1),
        importerVersion: 1
      )
    }
    return try SSHProfile(
      id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
      displayName: displayName,
      address: address,
      username: username,
      port: port,
      tags: tags,
      sourceProvenance: provenance,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
  }
}
