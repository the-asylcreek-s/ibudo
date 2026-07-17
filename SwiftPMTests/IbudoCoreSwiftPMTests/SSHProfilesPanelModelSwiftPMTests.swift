import Foundation
import IbudoCore
import Testing

@Suite("SSHProfilesPanelModelSwiftPMTests")
struct SSHProfilesPanelModelSwiftPMTests {
  private let timestamp = Date(timeIntervalSince1970: 1_700_000_000)

  @Test
  func matchingCoversSharedProfileFieldsCaseInsensitively() throws {
    let profile = try makeProfile(
      displayName: "Production API",
      address: "api.example.com",
      username: "Deploy",
      tags: ["Critical"],
      importedAlias: "prod-api"
    )

    for query in ["production", "EXAMPLE", "deploy", "critical", "PROD-API"] {
      #expect(SSHProfileMatching.matches(profile, query: query))
    }
    #expect(!SSHProfileMatching.matches(profile, query: "staging"))

    let wildcard = try makeProfile(displayName: "Other", importedAlias: "prod-*")
    #expect(!SSHProfileMatching.matches(wildcard, query: "prod-*"))
  }

  @Test
  func searchProjectionContainsOnlySharedMatchingFields() throws {
    let profile = try makeProfile(
      displayName: "Production API",
      address: "api.example.com",
      username: "Deploy",
      tags: ["Critical"],
      importedAlias: "prod-api"
    )
    let projection = SSHProfileSearchProjection(profile: profile)

    #expect(projection.displayName == "Production API")
    #expect(projection.address == "api.example.com")
    #expect(projection.username == "Deploy")
    #expect(projection.literalImportedAlias == "prod-api")
    #expect(projection.tags == ["Critical"])
    for query in ["production", "EXAMPLE", "deploy", "critical", "PROD-API"] {
      #expect(SSHProfileMatching.matches(projection, query: query))
      #expect(
        SSHProfileMatching.matches(profile, query: query)
          == SSHProfileMatching.matches(projection, query: query)
      )
    }

    let wildcard = SSHProfileSearchProjection(
      displayName: "Other",
      address: "host.example.com",
      username: nil,
      literalImportedAlias: nil,
      tags: []
    )
    #expect(!SSHProfileMatching.matches(wildcard, query: "prod-*"))
  }

  @Test
  func favoriteAndSelectedTagsAreAndedWithQuery() throws {
    let profiles = [
      try makeProfile(displayName: "Alpha", tags: ["prod"], isFavorite: true),
      try makeProfile(displayName: "Beta", tags: ["prod"], isFavorite: false),
      try makeProfile(displayName: "Alpha QA", tags: ["qa"], isFavorite: true),
    ]
    let filter = SSHProfilePanelFilter(favoritesOnly: true, selectedTags: ["PROD", "other"])

    let matches = SSHProfilesPanelProjection.filteredAndOrderedProfiles(
      profiles,
      query: "alpha",
      filter: filter
    )

    #expect(matches.map(\.displayName) == ["Alpha"])
  }

  @Test
  func explicitLocaleControlsCaseInsensitiveMatchingAndTagFiltering() throws {
    let profile = try makeProfile(displayName: "İSTANBUL", tags: ["İŞ"])
    let turkish = Locale(identifier: "tr_TR")
    let invariantEnglish = Locale(identifier: "en_US_POSIX")

    #expect(SSHProfileMatching.matches(profile, query: "istanbul", locale: turkish))
    #expect(!SSHProfileMatching.matches(profile, query: "istanbul", locale: invariantEnglish))

    let filter = SSHProfilePanelFilter(selectedTags: ["iş"])
    #expect(
      SSHProfilesPanelProjection.filteredAndOrderedProfiles(
        [profile], filter: filter, locale: turkish
      ).map(\.id) == [profile.id]
    )
    #expect(
      SSHProfilesPanelProjection.filteredAndOrderedProfiles(
        [profile], filter: filter, locale: invariantEnglish
      ).isEmpty
    )
  }

  @Test
  func explicitLocaleOrdersNonASCIINamesAndKeepsUUIDAsFinalTieBreak() throws {
    let turkish = Locale(identifier: "tr_TR")
    let isparta = try makeProfile(displayName: "Isparta")
    let izmir = try makeProfile(displayName: "İzmir")

    #expect(
      SSHProfilesPanelProjection.filteredAndOrderedProfiles(
        [izmir, isparta], locale: turkish
      ).map(\.displayName) == ["Isparta", "İzmir"]
    )

    let lowerID = try makeProfile(
      id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001")),
      displayName: "Éclair"
    )
    let higherID = try makeProfile(
      id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002")),
      displayName: "éCLAIR"
    )
    #expect(
      SSHProfilesPanelProjection.filteredAndOrderedProfiles(
        [higherID, lowerID], locale: Locale(identifier: "fr_FR")
      ).map(\.id) == [lowerID.id, higherID.id]
    )
  }

  @Test
  func orderingUsesFavoriteThenLaunchAttemptThenLocalizedNameThenUUID() throws {
    let oldestFavorite = try makeProfile(
      id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000004")),
      displayName: "Zulu",
      isFavorite: true,
      lastLaunchAttemptAt: Date(timeIntervalSince1970: 10)
    )
    let newestFavorite = try makeProfile(
      id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000003")),
      displayName: "Bravo",
      isFavorite: true,
      lastLaunchAttemptAt: Date(timeIntervalSince1970: 20)
    )
    let dated = try makeProfile(
      id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002")),
      displayName: "Zulu",
      lastLaunchAttemptAt: Date(timeIntervalSince1970: 30)
    )
    let alphabetical = try makeProfile(
      id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001")),
      displayName: "alpha"
    )
    let tieBreak = try makeProfile(
      id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000005")),
      displayName: "Alpha"
    )

    let ordered = SSHProfilesPanelProjection.filteredAndOrderedProfiles(
      [tieBreak, oldestFavorite, dated, alphabetical, newestFavorite]
    )

    #expect(ordered.map(\.id) == [
      newestFavorite.id,
      oldestFavorite.id,
      dated.id,
      alphabetical.id,
      tieBreak.id,
    ])
  }

  @Test
  func refreshFailureRetainsOptionalLastSafeLoadedSnapshot() throws {
    let loaded = SSHProfilesLoadedSnapshot(
      validProfiles: [try makeProfile(displayName: "Host")],
      invalidProfiles: [
        try SSHProfilesInvalidRowInput(
          profileID: UUID(),
          reasonCodes: [.emptyAddress]
        )
      ]
    )
    let state = SSHProfilesRuntimeSnapshot.refreshFailed(
      failure: .loadFailed,
      lastSafeSnapshot: loaded
    )

    guard case .refreshFailed(let failure, let cached) = state else {
      Issue.record("Expected refresh failure")
      return
    }
    #expect(failure == .loadFailed)
    #expect(cached == loaded)
  }

  @Test
  func paneAggregationCountsAllSixStatesAndIgnoresManualPanes() throws {
    let profileID = try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
    let otherID = try #require(UUID(uuidString: "22222222-2222-2222-2222-222222222222"))
    let panes: [SSHProfilePaneProjectionInput] = [
      .manual(processState: .running),
      .profile(profileID: profileID, processState: .notStarted),
      .profile(profileID: profileID, processState: .launching),
      .profile(profileID: profileID, processState: .running),
      .profile(profileID: profileID, processState: .running),
      .profile(profileID: profileID, processState: .exited),
      .profile(profileID: profileID, processState: .cancelled),
      .profile(profileID: profileID, processState: .launchFailed),
      .profile(profileID: otherID, processState: .running),
    ]

    let counts = SSHProfilePaneAggregation.countsByProfile(panes)[profileID]
    #expect(counts?.count(for: .notStarted) == 1)
    #expect(counts?.count(for: .launching) == 1)
    #expect(counts?.count(for: .running) == 2)
    #expect(counts?.count(for: .exited) == 1)
    #expect(counts?.count(for: .cancelled) == 1)
    #expect(counts?.count(for: .launchFailed) == 1)
    #expect(counts?.totalCount == 7)
  }

  @Test
  func validAndRecoverableInvalidRowsReceiveIdenticalCounts() throws {
    let profileID = UUID()
    let loaded = SSHProfilesLoadedSnapshot(
      validProfiles: [try makeProfile(id: profileID, displayName: "Host")],
      invalidProfiles: [
        try SSHProfilesInvalidRowInput(profileID: profileID, reasonCodes: [.emptyAddress]),
        try SSHProfilesInvalidRowInput(profileID: nil, reasonCodes: [.invalidSourceIdentity]),
      ]
    )
    let projection = SSHProfilesPanelProjection.make(
      loadedSnapshot: loaded,
      panes: [.profile(profileID: profileID, processState: .running)]
    )

    #expect(projection.validRows.first?.processCounts == projection.invalidRows.first?.processCounts)
    #expect(projection.invalidRows.last?.processCounts.totalCount == 0)
    #expect(projection.validRows.count == 1)
    #expect(projection.invalidRows.count == 2)
  }

  @Test
  func presentationUsesOnlyTruthfulLocalProcessLanguage() {
    let counts = SSHProfileProcessCounts(
      notStarted: 1,
      launching: 1,
      running: 1,
      exited: 1,
      cancelled: 1,
      launchFailed: 1
    )
    let labels = counts.presentationFacts.map(\.label)

    #expect(labels.contains("Launching"))
    #expect(labels.contains("Process running"))
    #expect(labels.contains("Exited"))
    #expect(labels.contains("Cancelled"))
    #expect(labels.contains("Launch failed"))
    #expect(labels.allSatisfy { !$0.localizedCaseInsensitiveContains("connected") })
    #expect(labels.allSatisfy { !$0.localizedCaseInsensitiveContains("authenticated") })
    #expect(labels.allSatisfy { !$0.localizedCaseInsensitiveContains("trusted") })
    #expect(labels.allSatisfy { !$0.localizedCaseInsensitiveContains("ready") })
    #expect(SSHProfileProcessCounts.zero.presentationFacts.map(\.label) == ["No open panes"])
  }

  private func makeProfile(
    id: UUID = UUID(),
    displayName: String,
    address: String = "host.example.com",
    username: String? = nil,
    tags: [String] = [],
    isFavorite: Bool = false,
    importedAlias: String? = nil,
    lastLaunchAttemptAt: Date? = nil
  ) throws -> SSHProfile {
    let provenance = try importedAlias.map {
      try SSHProfileSourceProvenance(
        sourceID: "user-config",
        hostSelector: $0,
        declaration: SSHSourceSpan(sourceID: "user-config", startLine: 1, endLine: 2),
        importerVersion: 1
      )
    }
    return try SSHProfile(
      id: id,
      displayName: displayName,
      address: address,
      username: username,
      tags: tags,
      isFavorite: isFavorite,
      sourceProvenance: provenance,
      createdAt: timestamp,
      updatedAt: timestamp,
      lastLaunchAttemptAt: lastLaunchAttemptAt
    )
  }
}
