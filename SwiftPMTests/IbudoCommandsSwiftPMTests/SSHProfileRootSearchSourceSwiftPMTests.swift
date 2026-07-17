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
    #expect(row.subtitle == "deploy@prod.example.com:22")
    #expect(row.typeLabel == "SSH")
    #expect(row.actionID == nil)
    #expect(row.primaryAction.title == "Connect")
    #expect(row.primaryAction.actionID == "ssh.connect_profile")
    #expect(row.primaryAction.payload == ["profile_id": .string(profile.id.uuidString)])
    #expect(row.secondaryActions.isEmpty)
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

  @Test
  func profileActionVocabularyRemainsSearchableWithoutFuzzyMetadataMatches() throws {
    let profile = try Self.profile()
    let rows = SSHProfileRootSearchSource(profiles: [profile]).rows(context: .empty)
    let engine = RootSearchEngine()

    for query in ["connect", "connect to", "ssh", "ssh profile"] {
      #expect(
        Self.ids(
          engine.search(
            RootSearchQuery(query), rows: rows, usage: [:], context: .empty, limit: 10
          )
        ) == ["ssh-profile:\(profile.id.uuidString)"]
      )
    }
    for query in ["ctp", "prdctn"] {
      #expect(
        Self.ids(
          engine.search(
            RootSearchQuery(query), rows: rows, usage: [:], context: .empty, limit: 10
          )
        ).isEmpty
      )
    }
  }

  @Test
  func genericNonSSHRowsRetainFuzzySubsequenceMatching() {
    let row = RootSearchRow(
      id: "generic-row",
      kind: .action,
      title: "Create Production Tab",
      subtitle: nil,
      category: "Test",
      typeLabel: "Command",
      actionID: "workspace_tab.create",
      shortcutLabel: nil,
      primaryAction: RootSearchAction(
        title: "Run", actionID: "workspace_tab.create", enabled: true
      ),
      secondaryActions: []
    )

    #expect(
      Self.ids(
        RootSearchEngine().search(
          RootSearchQuery("cpt"), rows: [row], usage: [:], context: .empty, limit: 10
        )
      ) == ["generic-row"]
    )
  }

  @Test
  func rowPolicyRetainsOnlySanitizedSearchProjection() throws {
    let firstProfile = try Self.profile(importedAlias: "prod-alias", sensitiveVariant: 1)
    let secondProfile = try Self.profile(importedAlias: "prod-alias", sensitiveVariant: 2)
    let firstRow = try #require(
      SSHProfileRootSearchSource(profiles: [firstProfile]).rows(context: .empty).first
    )
    let secondRow = try #require(
      SSHProfileRootSearchSource(profiles: [secondProfile]).rows(context: .empty).first
    )
    let reflected = String(reflecting: firstRow)
    let sensitiveValues = [
      "/private/sensitive-identity-1",
      "SECRET_ENV_1",
      "sensitive-env-value-1",
      "sensitive-local-command-1",
      "sensitive-source-1",
      "10000000-0000-0000-0000-000000000001",
      "1700000101",
    ]

    #expect(firstRow == secondRow)
    #expect(sensitiveValues.allSatisfy { !reflected.contains($0) })
    let rows = [firstRow]
    let engine = RootSearchEngine()
    for query in sensitiveValues {
      #expect(
        Self.ids(
          engine.search(
            RootSearchQuery(query), rows: rows, usage: [:], context: .empty, limit: 10
          )
        ).isEmpty
      )
    }
    for query in ["Production", "prod.example.com", "deploy", "prod-alias", "22"] {
      #expect(
        Self.ids(
          engine.search(
            RootSearchQuery(query), rows: rows, usage: [:], context: .empty, limit: 10
          )
        ) == [firstRow.id]
      )
    }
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
    tags: [String] = [],
    sensitiveVariant: Int? = nil
  ) throws -> SSHProfile {
    let sourceID = sensitiveVariant.map { "sensitive-source-\($0)" } ?? "openssh-config"
    let provenance = try importedAlias.map {
      try SSHProfileSourceProvenance(
        sourceID: sourceID,
        hostSelector: $0,
        declaration: try SSHSourceSpan(sourceID: sourceID, startLine: 1, endLine: 1),
        importerVersion: 1
      )
    }
    let identityFileReferences = try sensitiveVariant.map {
      [try SSHIdentityFileReference(path: "/private/sensitive-identity-\($0)")]
    } ?? []
    let options = try sensitiveVariant.map {
      try SSHProfileOptions(
        setEnv: [
          try SSHEnvironmentAssignment(
            name: "SECRET_ENV_\($0)",
            value: "sensitive-env-value-\($0)"
          )
        ],
        permitLocalCommand: .yes,
        localCommand: "sensitive-local-command-\($0)"
      )
    } ?? .empty
    let credentialLinks = sensitiveVariant.map {
      [
        SSHProfileCredentialLink(
          credentialID: SSHCredentialID(
            UUID(uuidString: "10000000-0000-0000-0000-00000000000\($0)")!
          )
        )
      ]
    } ?? []
    let createdAt = Date(timeIntervalSince1970: TimeInterval(1_700_000_100 + (sensitiveVariant ?? 0)))
    return try SSHProfile(
      id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
      displayName: displayName,
      address: address,
      username: username,
      port: port,
      authenticationMode: identityFileReferences.isEmpty ? .agentOrDefault : .identityFile,
      identityFileReferences: identityFileReferences,
      supportedOptions: options,
      credentialLinks: credentialLinks,
      tags: tags,
      sourceProvenance: provenance,
      createdAt: createdAt,
      updatedAt: createdAt.addingTimeInterval(1),
      lastSuccessfulConnectionAt: sensitiveVariant.map {
        Date(timeIntervalSince1970: TimeInterval(1_700_000_200 + $0))
      },
      lastLaunchAttemptAt: sensitiveVariant.map {
        Date(timeIntervalSince1970: TimeInterval(1_700_000_300 + $0))
      }
    )
  }
}
